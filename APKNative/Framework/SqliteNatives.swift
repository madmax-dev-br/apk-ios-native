import Foundation
import SQLite3

/// android.database.sqlite on iOS's own SQLite: the natives of SQLiteConnection (open, prepare, bind, step) and of
/// CursorWindow (the row buffer queries fill), so the framework's Java SQLiteDatabase, Room and WorkManager run as on
/// Android. Handles are small integers standing for a sqlite3*, a sqlite3_stmt* or a window.
enum SqliteNatives {
    private final class Connection {
        let db: OpaquePointer
        let path: String
        init(db: OpaquePointer, path: String) { self.db = db; self.path = path }
    }

    enum Cell { case null, long(Int64), double(Double), string(String), blob([UInt8]) }

    final class Window {
        let name: String
        let capacity: Int
        var columns = 0
        var rows: [[Cell]] = []
        var used = 0
        init(name: String, capacity: Int) { self.name = name; self.capacity = capacity }
        static func size(_ c: Cell) -> Int {
            switch c {
            case .null: return 12
            case .long, .double: return 20
            case .string(let s): return 12 + s.utf8.count + 1
            case .blob(let b): return 12 + b.count
            }
        }
        /// false when the window is full (the caller frees the row and starts a new window).
        func put(_ c: Cell, _ row: Int, _ col: Int) -> Bool {
            guard row < rows.count, col < columns else { return false }
            let delta = Self.size(c) - Self.size(rows[row][col])
            if used + delta > capacity { return false }
            used += delta
            rows[row][col] = c
            return true
        }
        func allocRow() -> Bool {
            let size = columns * Self.size(.null) + 8
            if used + size > capacity { return false }
            used += size
            rows.append(Array(repeating: .null, count: columns))
            return true
        }
        func freeLastRow() {
            guard let last = rows.popLast() else { return }
            used -= last.reduce(8) { $0 + Self.size($1) }
        }
        func clear() { rows = []; used = 0; columns = 0 }
    }

    private static var connections: [Int64: Connection] = [:]
    private static var statements: [Int64: OpaquePointer] = [:]
    private static var windows: [Int64: Window] = [:]
    private static var nextHandle: Int64 = 1
    private static func handle() -> Int64 { defer { nextHandle += 1 }; return nextHandle }

    private static let TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    // MARK: errors

    static func exception(_ vm: VM, code: Int32, message: String?) throws -> JavaException {
        let P = "Landroid/database/sqlite/"
        let cls: String
        switch code & 0xff {
        case SQLITE_CONSTRAINT: cls = P + "SQLiteConstraintException;"
        case SQLITE_BUSY, SQLITE_LOCKED: cls = P + "SQLiteDatabaseLockedException;"
        case SQLITE_CANTOPEN: cls = P + "SQLiteCantOpenDatabaseException;"
        case SQLITE_FULL: cls = P + "SQLiteFullException;"
        case SQLITE_CORRUPT, SQLITE_NOTADB: cls = P + "SQLiteDatabaseCorruptException;"
        case SQLITE_READONLY: cls = P + "SQLiteReadOnlyDatabaseException;"
        case SQLITE_MISUSE: cls = P + "SQLiteMisuseException;"
        case SQLITE_DONE: cls = P + "SQLiteDoneException;"
        case SQLITE_INTERRUPT: cls = "Landroid/os/OperationCanceledException;"
        case SQLITE_ABORT: cls = P + "SQLiteAbortException;"
        case SQLITE_IOERR: cls = P + "SQLiteDiskIOException;"
        case SQLITE_TOOBIG: cls = P + "SQLiteBlobTooBigException;"
        default: cls = P + "SQLiteException;"
        }
        let name = String(cString: sqlite3_errstr(code))
        return try vm.javaException(cls, "\(message ?? name) (code \(code) \(name))")
    }

    private static func dbError(_ vm: VM, _ db: OpaquePointer, _ code: Int32? = nil) throws -> JavaException {
        let c = code ?? sqlite3_extended_errcode(db)
        let msg = c == SQLITE_DONE || c == SQLITE_ROW ? nil : String(cString: sqlite3_errmsg(db))
        return try exception(vm, code: c, message: msg)
    }

    private static func conn(_ vm: VM, _ v: Value) throws -> Connection {
        guard let c = connections[v.long] else { throw try exception(vm, code: SQLITE_MISUSE, message: "conexão SQLite fechada") }
        return c
    }
    private static func stmt(_ vm: VM, _ v: Value) throws -> OpaquePointer {
        guard let s = statements[v.long] else { throw try exception(vm, code: SQLITE_MISUSE, message: "statement SQLite finalizado") }
        return s
    }
    private static func window(_ vm: VM, _ v: Value) throws -> Window {
        guard let w = windows[v.long] else { throw try vm.javaException("Ljava/lang/IllegalStateException;", "CursorWindow fechada") }
        return w
    }

    /// sqlite3_step, waiting briefly on a busy database as Android's busy handler does.
    private static func step(_ s: OpaquePointer) -> Int32 {
        var tries = 0
        while true {
            let r = sqlite3_step(s)
            if (r == SQLITE_BUSY || r == SQLITE_LOCKED) && tries < 50 { tries += 1; usleep(20_000); sqlite3_reset(s); continue }
            return r
        }
    }

    private static func columnText(_ s: OpaquePointer, _ i: Int32) -> String? {
        guard let p = sqlite3_column_text(s, i) else { return nil }
        let n = Int(sqlite3_column_bytes(s, i))
        return String(decoding: UnsafeBufferPointer(start: p, count: n), as: UTF8.self)
    }

    private static func cell(_ s: OpaquePointer, _ i: Int32) -> Cell {
        switch sqlite3_column_type(s, i) {
        case SQLITE_INTEGER: return .long(sqlite3_column_int64(s, i))
        case SQLITE_FLOAT: return .double(sqlite3_column_double(s, i))
        case SQLITE_TEXT: return .string(columnText(s, i) ?? "")
        case SQLITE_BLOB:
            let n = Int(sqlite3_column_bytes(s, i))
            guard n > 0, let p = sqlite3_column_blob(s, i) else { return .blob([]) }
            return .blob(Array(UnsafeRawBufferPointer(start: p, count: n)))
        default: return .null
        }
    }

    /// Collation callback for LOCALIZED / UNICODE: Foundation's locale-aware comparison.
    private static let localizedCompare: @convention(c) (UnsafeMutableRawPointer?, Int32, UnsafeRawPointer?, Int32, UnsafeRawPointer?) -> Int32 = { _, n1, p1, n2, p2 in
        let a = p1.map { String(decoding: UnsafeRawBufferPointer(start: $0, count: Int(n1)), as: UTF8.self) } ?? ""
        let b = p2.map { String(decoding: UnsafeRawBufferPointer(start: $0, count: Int(n2)), as: UTF8.self) } ?? ""
        switch a.localizedCompare(b) { case .orderedAscending: return -1; case .orderedDescending: return 1; case .orderedSame: return 0 }
    }

    // MARK: natives

    static func natives() -> [String: NativeMethods.Impl] {
        let C = "Landroid/database/sqlite/SQLiteConnection;.", W = "Landroid/database/CursorWindow;.", S = "Ljava/lang/String;"

        /// A statement that must not return rows (pragmas may: their rows are skipped).
        func executeNonQuery(_ vm: VM, _ c: Connection, _ s: OpaquePointer, pragma: Bool = false) throws {
            var r = step(s)
            if pragma { while r == SQLITE_ROW { r = step(s) } }
            if r == SQLITE_ROW {
                throw try exception(vm, code: SQLITE_ERROR, message: "Queries can be performed using SQLiteDatabase query or rawQuery methods only.")
            }
            if r != SQLITE_DONE { throw try dbError(vm, c.db, r) }
        }
        func oneRow(_ vm: VM, _ c: Connection, _ s: OpaquePointer) throws -> Bool {
            let r = step(s)
            if r != SQLITE_ROW { throw try dbError(vm, c.db, r) }
            return sqlite3_column_count(s) >= 1
        }
        func bind(_ vm: VM, _ c: Connection, _ r: Int32) throws { if r != SQLITE_OK { throw try dbError(vm, c.db, r) } }

        var t: [String: NativeMethods.Impl] = [
            C + "nativeOpen(\(S)I\(S)ZZII)J": { vm, a in
                let path = vm.str(a[0]) ?? ":memory:", openFlags = a[1].int
                var flags = openFlags & 1 != 0 ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE
                if openFlags & 0x1000_0000 != 0 { flags |= SQLITE_OPEN_CREATE }
                flags |= SQLITE_OPEN_FULLMUTEX
                var db: OpaquePointer?
                let r = sqlite3_open_v2(path, &db, flags, nil)
                guard r == SQLITE_OK, let db else {
                    let e = try exception(vm, code: r, message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "Could not open database")
                    if let db { sqlite3_close_v2(db) }
                    throw e
                }
                sqlite3_extended_result_codes(db, 1)
                sqlite3_busy_timeout(db, 2500)
                for name in ["LOCALIZED", "UNICODE"] { sqlite3_create_collation_v2(db, name, SQLITE_UTF8, nil, localizedCompare, nil) }
                let h = handle(); connections[h] = Connection(db: db, path: path)
                return .j(h)
            },
            C + "nativeClose(J)V": { _, a in
                if let c = connections.removeValue(forKey: a[0].long) { sqlite3_close_v2(c.db) }
                return .void
            },
            C + "nativePrepareStatement(J\(S))J": { vm, a in
                let c = try conn(vm, a[0])
                var s: OpaquePointer?
                let r = sqlite3_prepare_v2(c.db, vm.str(a[1]) ?? "", -1, &s, nil)
                guard r == SQLITE_OK, let s else {
                    throw try exception(vm, code: r, message: "\(String(cString: sqlite3_errmsg(c.db))), while compiling: \(vm.str(a[1]) ?? "")")
                }
                let h = handle(); statements[h] = s
                return .j(h)
            },
            C + "nativeFinalizeStatement(JJ)V": { _, a in
                if let s = statements.removeValue(forKey: a[1].long) { sqlite3_finalize(s) }
                return .void
            },
            C + "nativeGetParameterCount(JJ)I": { vm, a in .i(sqlite3_bind_parameter_count(try stmt(vm, a[1]))) },
            C + "nativeIsReadOnly(JJ)Z": { vm, a in .z(sqlite3_stmt_readonly(try stmt(vm, a[1])) != 0) },
            C + "nativeGetColumnCount(JJ)I": { vm, a in .i(sqlite3_column_count(try stmt(vm, a[1]))) },
            C + "nativeGetColumnName(JJI)\(S)": { vm, a in
                guard let p = sqlite3_column_name(try stmt(vm, a[1]), a[2].int) else { return .null }
                return vm.jstr(String(cString: p))
            },
            C + "nativeBindNull(JJI)V": { vm, a in try bind(vm, try conn(vm, a[0]), sqlite3_bind_null(try stmt(vm, a[1]), a[2].int)); return .void },
            C + "nativeBindLong(JJIJ)V": { vm, a in
                try bind(vm, try conn(vm, a[0]), sqlite3_bind_int64(try stmt(vm, a[1]), a[2].int, a[3].long)); return .void
            },
            C + "nativeBindDouble(JJID)V": { vm, a in
                try bind(vm, try conn(vm, a[0]), sqlite3_bind_double(try stmt(vm, a[1]), a[2].int, a[3].double)); return .void
            },
            C + "nativeBindString(JJI\(S))V": { vm, a in
                try bind(vm, try conn(vm, a[0]), sqlite3_bind_text(try stmt(vm, a[1]), a[2].int, vm.str(a[3]) ?? "", -1, TRANSIENT))
                return .void
            },
            C + "nativeBindBlob(JJI[B)V": { vm, a in
                let bytes = ((a[3].obj as? JArray)?.prims ?? []).map { UInt8(truncatingIfNeeded: $0) }
                let st = try stmt(vm, a[1])
                let r = bytes.isEmpty ? sqlite3_bind_zeroblob(st, a[2].int, 0)
                    : bytes.withUnsafeBytes { sqlite3_bind_blob(st, a[2].int, $0.baseAddress, Int32(bytes.count), TRANSIENT) }
                try bind(vm, try conn(vm, a[0]), r); return .void
            },
            C + "nativeResetStatementAndClearBindings(JJ)V": { vm, a in
                let s = try stmt(vm, a[1])
                sqlite3_reset(s); sqlite3_clear_bindings(s)
                return .void
            },
            C + "nativeExecute(JJZ)V": { vm, a in
                try executeNonQuery(vm, try conn(vm, a[0]), try stmt(vm, a[1]), pragma: a[2].bool); return .void
            },
            C + "nativeExecuteForChangedRowCount(JJ)I": { vm, a in
                let c = try conn(vm, a[0])
                try executeNonQuery(vm, c, try stmt(vm, a[1]))
                return .i(sqlite3_changes(c.db))
            },
            C + "nativeExecuteForLastInsertedRowId(JJ)J": { vm, a in
                let c = try conn(vm, a[0])
                try executeNonQuery(vm, c, try stmt(vm, a[1]))
                return .j(sqlite3_changes(c.db) > 0 ? sqlite3_last_insert_rowid(c.db) : -1)
            },
            C + "nativeExecuteForLong(JJ)J": { vm, a in
                let c = try conn(vm, a[0]), s = try stmt(vm, a[1])
                return .j(try oneRow(vm, c, s) ? sqlite3_column_int64(s, 0) : -1)
            },
            C + "nativeExecuteForString(JJ)\(S)": { vm, a in
                let c = try conn(vm, a[0]), s = try stmt(vm, a[1])
                guard try oneRow(vm, c, s), let text = columnText(s, 0) else { return .null }
                return vm.jstr(text)
            },
            C + "nativeExecuteForBlobFileDescriptor(JJ)I": { vm, _ in
                throw try exception(vm, code: SQLITE_ERROR, message: "blob file descriptors (ashmem) não existem no APK Native")
            },
            // fills the window from startPos; returns startPos << 32 | rows counted
            C + "nativeExecuteForCursorWindow(JJJIIZ)J": { vm, a in
                let c = try conn(vm, a[0]), s = try stmt(vm, a[1]), w = try window(vm, a[2])
                var startPos = Int(a[3].int)
                let requiredPos = Int(a[4].int), countAllRows = a[5].bool
                let n = Int(sqlite3_column_count(s))
                w.clear(); w.columns = n
                var totalRows = 0, added = 0, full = false
                func copyRow() -> Bool {
                    guard w.allocRow() else { return false }
                    for i in 0..<n where !w.put(cell(s, Int32(i)), w.rows.count - 1, i) { w.freeLastRow(); return false }
                    return true
                }
                defer { sqlite3_reset(s) }
                loop: while !full || countAllRows {
                    let r = step(s)
                    switch r {
                    case SQLITE_ROW:
                        totalRows += 1
                        if startPos >= totalRows || full { continue }
                        var ok = copyRow()
                        if !ok && added > 0 && startPos + added <= requiredPos {
                            // the required row lies further on: restart the window at this row
                            w.clear(); w.columns = n
                            startPos += added; added = 0
                            ok = copyRow()
                        }
                        if ok { added += 1 } else { full = true }
                    case SQLITE_DONE: break loop
                    default: throw try dbError(vm, c.db, r)
                    }
                }
                return .j(Int64(startPos) << 32 | Int64(totalRows))
            },
            C + "nativeGetDbLookaside(J)I": { _, _ in .i(0) },
            C + "nativeCancel(J)V": { _, a in if let c = connections[a[0].long] { sqlite3_interrupt(c.db) }; return .void },
            C + "nativeResetCancel(JZ)V": { _, _ in .void },
            C + "nativeRegisterLocalizedCollators(J\(S))V": { _, _ in .void },   // LOCALIZED is registered at open
            C + "nativeRegisterCustomScalarFunction(J\(S)Ljava/util/function/UnaryOperator;)V": { vm, _ in
                throw try exception(vm, code: SQLITE_ERROR, message: "funções SQL customizadas não suportadas no APK Native")
            },
            C + "nativeRegisterCustomAggregateFunction(J\(S)Ljava/util/function/BinaryOperator;)V": { vm, _ in
                throw try exception(vm, code: SQLITE_ERROR, message: "funções SQL customizadas não suportadas no APK Native")
            },
            "Landroid/database/sqlite/SQLiteGlobal;.nativeReleaseMemory()I": { _, _ in .i(sqlite3_release_memory(Int32.max)) },
            "Landroid/database/sqlite/SQLiteDebug;.nativeGetPagerStats(Landroid/database/sqlite/SQLiteDebug$PagerStats;)V": { _, _ in .void },
        ]

        // MARK: CursorWindow
        func cellAt(_ vm: VM, _ a: [Value]) throws -> Cell {
            let w = try window(vm, a[0]), row = Int(a[1].int), col = Int(a[2].int)
            guard row >= 0, row < w.rows.count, col >= 0, col < w.columns else {
                throw try vm.javaException("Ljava/lang/IllegalStateException;",
                    "Couldn't read row \(row), col \(col) from CursorWindow.  Make sure the Cursor is initialized correctly before accessing data from it.")
            }
            return w.rows[row][col]
        }
        func leadingNumber(_ s: String) -> Double { Double(s.trimmingCharacters(in: .whitespaces).prefix { "+-.0123456789eE".contains($0) }) ?? 0 }
        func conversion(_ vm: VM, _ from: String, _ to: String) throws -> JavaException {
            try vm.javaException("Landroid/database/sqlite/SQLiteException;", "Unable to convert \(from) to \(to)")
        }
        t[W + "nativeCreate(\(S)I)J"] = { vm, a in
            let h = handle(); windows[h] = Window(name: vm.str(a[0]) ?? "<unnamed>", capacity: max(Int(a[1].int), 16 * 1024))
            return .j(h)
        }
        t[W + "nativeCreateFromParcel(Landroid/os/Parcel;)J"] = { vm, _ in throw VMFailure.unimplemented("CursorWindow de Parcel") }
        t[W + "nativeWriteToParcel(JLandroid/os/Parcel;)V"] = { vm, _ in throw VMFailure.unimplemented("CursorWindow para Parcel") }
        t[W + "nativeDispose(J)V"] = { _, a in windows[a[0].long] = nil; return .void }
        t[W + "nativeGetName(J)\(S)"] = { vm, a in vm.jstr(try window(vm, a[0]).name) }
        t[W + "nativeClear(J)V"] = { vm, a in try window(vm, a[0]).clear(); return .void }
        t[W + "nativeGetNumRows(J)I"] = { vm, a in .i(Int32(try window(vm, a[0]).rows.count)) }
        t[W + "nativeSetNumColumns(JI)Z"] = { vm, a in
            let w = try window(vm, a[0]), n = Int(a[1].int)
            if !w.rows.isEmpty && w.columns != n { return .z(false) }
            w.columns = n; return .z(true)
        }
        t[W + "nativeAllocRow(J)Z"] = { vm, a in .z(try window(vm, a[0]).allocRow()) }
        t[W + "nativeFreeLastRow(J)V"] = { vm, a in try window(vm, a[0]).freeLastRow(); return .void }
        t[W + "nativeGetType(JII)I"] = { vm, a in
            switch try cellAt(vm, a) { case .null: return .i(0); case .long: return .i(1); case .double: return .i(2); case .string: return .i(3); case .blob: return .i(4) }
        }
        t[W + "nativeGetBlob(JII)[B"] = { vm, a in
            let bytes: [UInt8]
            switch try cellAt(vm, a) {
            case .null: return .null
            case .blob(let b): bytes = b
            case .string(let s): bytes = Array(s.utf8)
            case .long: throw try conversion(vm, "INTEGER", "BLOB")
            case .double: throw try conversion(vm, "FLOAT", "BLOB")
            }
            let arr = try vm.newArray("[B", bytes.count)
            for (i, b) in bytes.enumerated() { arr.prims[i] = Int64(Int8(bitPattern: b)) }
            return .ref(arr)
        }
        t[W + "nativeGetString(JII)\(S)"] = { vm, a in
            switch try cellAt(vm, a) {
            case .null: return .null
            case .string(let s): return vm.jstr(s)
            case .long(let v): return vm.jstr(String(v))
            case .double(let v): return vm.jstr(String(format: "%g", v))
            case .blob: throw try conversion(vm, "BLOB", "string")
            }
        }
        t[W + "nativeCopyStringToBuffer(JIILandroid/database/CharArrayBuffer;)V"] = { vm, a in
            let text: String
            switch try cellAt(vm, a) {
            case .null: text = ""
            case .string(let s): text = s
            case .long(let v): text = String(v)
            case .double(let v): text = String(format: "%g", v)
            case .blob: throw try conversion(vm, "BLOB", "string")
            }
            guard let buf = a[3].obj else { return .void }
            let units = Array(text.utf16)
            var data = buf.ref("data") as? JArray
            if data == nil || data!.length < units.count { data = try vm.newArray("[C", units.count); buf.setRef("data", data) }
            for (i, u) in units.enumerated() { data!.prims[i] = Int64(u) }
            buf.setInt("sizeCopied", Int32(units.count))
            return .void
        }
        t[W + "nativeGetLong(JII)J"] = { vm, a in
            switch try cellAt(vm, a) {
            case .null: return .j(0)
            case .long(let v): return .j(v)
            case .double(let v): return .j(Int64(v))
            case .string(let s): return .j(Int64(s.trimmingCharacters(in: .whitespaces).prefix { "+-0123456789".contains($0) }) ?? 0)
            case .blob: throw try conversion(vm, "BLOB", "long")
            }
        }
        t[W + "nativeGetDouble(JII)D"] = { vm, a in
            switch try cellAt(vm, a) {
            case .null: return .d(0)
            case .long(let v): return .d(Double(v))
            case .double(let v): return .d(v)
            case .string(let s): return .d(leadingNumber(s))
            case .blob: throw try conversion(vm, "BLOB", "double")
            }
        }
        t[W + "nativePutBlob(J[BII)Z"] = { vm, a in
            let bytes = ((a[1].obj as? JArray)?.prims ?? []).map { UInt8(truncatingIfNeeded: $0) }
            return .z(try window(vm, a[0]).put(.blob(bytes), Int(a[2].int), Int(a[3].int)))
        }
        t[W + "nativePutString(J\(S)II)Z"] = { vm, a in .z(try window(vm, a[0]).put(.string(vm.str(a[1]) ?? ""), Int(a[2].int), Int(a[3].int))) }
        t[W + "nativePutLong(JJII)Z"] = { vm, a in .z(try window(vm, a[0]).put(.long(a[1].long), Int(a[2].int), Int(a[3].int))) }
        t[W + "nativePutDouble(JDII)Z"] = { vm, a in .z(try window(vm, a[0]).put(.double(a[1].double), Int(a[2].int), Int(a[3].int))) }
        t[W + "nativePutNull(JII)Z"] = { vm, a in .z(try window(vm, a[0]).put(.null, Int(a[1].int), Int(a[2].int))) }
        return t
    }
}
