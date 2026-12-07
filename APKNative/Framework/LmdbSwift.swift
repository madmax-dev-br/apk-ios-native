import Foundation

/// A Swift stand-in for LinkedIn's liblmdb JNI (com.linkedin.android.lmdb.JNI, library "LMDBAndroid").
///
/// It keeps lmdb's contract as the Java side uses it: an environment (a directory) holds named databases of
/// byte-string keys sorted like memcmp; transactions see a snapshot from when they began and a write transaction's
/// changes become visible (and are saved to <path>/apknative-lmdb.bin) on commit. Values come back in new direct
/// ByteBuffers (as the native wraps its memory map), and keys / values going in are read from MDB_val addresses in
/// the NativeHeap. Not the B-tree or the memory map: a dictionary per database, written whole on each commit.
enum LmdbSwift {
    static let JNI = "Lcom/linkedin/android/lmdb/JNI;", VAL = "Lcom/linkedin/android/lmdb/JNI$MDB_val;"

    // lmdb.h values (public API)
    static let constants: [String: Int64] = [
        "MDB_VERSION_MAJOR": 0, "MDB_VERSION_MINOR": 9, "MDB_VERSION_PATCH": 70, "MDB_VERSION_FULL": 0x0009_0046,
        "MDB_VERSION_DATE": 0,
        "MDB_FIXEDMAP": 0x01, "MDB_NOSUBDIR": 0x4000, "MDB_NOSYNC": 0x10000, "MDB_RDONLY": 0x20000,
        "MDB_NOMETASYNC": 0x40000, "MDB_WRITEMAP": 0x80000, "MDB_MAPASYNC": 0x100000, "MDB_NOTLS": 0x200000,
        "MDB_NOLOCK": 0x400000, "MDB_NORDAHEAD": 0x800000, "MDB_NOMEMINIT": 0x1000000,
        "MDB_REVERSEKEY": 0x02, "MDB_DUPSORT": 0x04, "MDB_INTEGERKEY": 0x08, "MDB_DUPFIXED": 0x10,
        "MDB_INTEGERDUP": 0x20, "MDB_REVERSEDUP": 0x40, "MDB_CREATE": 0x40000,
        "MDB_NOOVERWRITE": 0x10, "MDB_NODUPDATA": 0x20, "MDB_CURRENT": 0x40, "MDB_RESERVE": 0x10000,
        "MDB_APPEND": 0x20000, "MDB_APPENDDUP": 0x40000, "MDB_MULTIPLE": 0x80000,
        "MDB_FIRST": 0, "MDB_FIRST_DUP": 1, "MDB_GET_BOTH": 2, "MDB_GET_BOTH_RANGE": 3, "MDB_GET_CURRENT": 4,
        "MDB_GET_MULTIPLE": 5, "MDB_LAST": 6, "MDB_LAST_DUP": 7, "MDB_NEXT": 8, "MDB_NEXT_DUP": 9,
        "MDB_NEXT_MULTIPLE": 10, "MDB_NEXT_NODUP": 11, "MDB_PREV": 12, "MDB_PREV_DUP": 13, "MDB_PREV_NODUP": 14,
        "MDB_SET": 15, "MDB_SET_KEY": 16, "MDB_SET_RANGE": 17,
        "MDB_SUCCESS": 0, "MDB_KEYEXIST": -30799, "MDB_NOTFOUND": -30798, "MDB_PAGE_NOTFOUND": -30797,
        "MDB_CORRUPTED": -30796, "MDB_PANIC": -30795, "MDB_VERSION_MISMATCH": -30794, "MDB_INVALID": -30793,
        "MDB_MAP_FULL": -30792, "MDB_DBS_FULL": -30791, "MDB_READERS_FULL": -30790, "MDB_TLS_FULL": -30789,
        "MDB_TXN_FULL": -30788, "MDB_CURSOR_FULL": -30787, "MDB_PAGE_FULL": -30786, "MDB_MAP_RESIZED": -30785,
        "MDB_INCOMPATIBLE": -30784, "MDB_BAD_RSLOT": -30783, "MDB_BAD_TXN": -30782, "MDB_BAD_VALSIZE": -30781,
        "MDB_BAD_DBI": -30780, "MDB_LAST_ERRCODE": -30780]
    static func c(_ n: String) -> Int32 { Int32(constants[n]!) }
    static let OK: Int32 = 0, NOTFOUND = c("MDB_NOTFOUND"), KEYEXIST = c("MDB_KEYEXIST"), EINVAL: Int32 = 22

    /// One database: keys sorted as memcmp (shorter first on a common prefix), like lmdb's default comparator.
    struct Table {
        var map: [[UInt8]: [UInt8]] = [:]
        var sorted: [[UInt8]]?
        mutating func keys() -> [[UInt8]] {
            if let s = sorted { return s }
            let s = map.keys.sorted { $0.lexicographicallyPrecedes($1) }
            sorted = s; return s
        }
        mutating func set(_ k: [UInt8], _ v: [UInt8]?) {
            if (map[k] == nil) != (v == nil) { sorted = nil }
            map[k] = v
        }
    }

    final class Env {
        var path = ""
        var flags: Int32 = 0
        var tables: [String: Table] = [:]
        var txnId: Int64 = 0
        var mapSize: Int64 = 10 << 20
        var maxReaders: Int64 = 126
        var file: String { flags & c("MDB_NOSUBDIR") != 0 ? path + ".apknative" : path + "/apknative-lmdb.bin" }

        func load() {
            guard let d = FileManager.default.contents(atPath: file) else { return }
            let b = [UInt8](d)
            var p = 0
            func u32() -> Int? {
                guard p + 4 <= b.count else { return nil }
                defer { p += 4 }
                return Int(b[p]) | Int(b[p + 1]) << 8 | Int(b[p + 2]) << 16 | Int(b[p + 3]) << 24
            }
            func bytes() -> [UInt8]? {
                guard let n = u32(), p + n <= b.count else { return nil }
                defer { p += n }
                return Array(b[p..<p + n])
            }
            guard b.starts(with: Array("ALMDB1".utf8)) else { return }
            p = 6
            while p < b.count, let name = bytes(), let count = u32() {
                var t = Table()
                for _ in 0..<count { guard let k = bytes(), let v = bytes() else { return }; t.map[k] = v }
                tables[String(decoding: name, as: UTF8.self)] = t
            }
        }
        func save() {
            var out = Array("ALMDB1".utf8)
            func u32(_ n: Int) { out += [UInt8(n & 0xff), UInt8(n >> 8 & 0xff), UInt8(n >> 16 & 0xff), UInt8(n >> 24 & 0xff)] }
            func bytes(_ x: [UInt8]) { u32(x.count); out += x }
            for (name, t) in tables {
                bytes(Array(name.utf8)); u32(t.map.count)
                for (k, v) in t.map { bytes(k); bytes(v) }
            }
            let tmp = file + ".tmp"
            if FileManager.default.createFile(atPath: tmp, contents: Data(out)) {
                _ = try? FileManager.default.replaceItemAt(URL(fileURLWithPath: file), withItemAt: URL(fileURLWithPath: tmp))
                if !FileManager.default.fileExists(atPath: file) { try? FileManager.default.moveItem(atPath: tmp, toPath: file) }
            }
        }
    }

    final class Txn {
        let env: Env
        var tables: [String: Table]
        let readOnly: Bool
        let id: Int64
        var done = false
        var reserved: [(table: String, key: [UInt8], address: Int64, size: Int)] = []
        init(env: Env, readOnly: Bool, parent: Txn?) {
            self.env = env; self.readOnly = readOnly
            tables = parent?.tables ?? env.tables
            env.txnId += readOnly ? 0 : 1
            id = env.txnId
        }
    }

    final class Cursor {
        let txn: Txn
        let table: String
        var position: Int?           // index in the table's sorted keys
        init(txn: Txn, table: String) { self.txn = txn; self.table = table }
    }

    /// Handles: envs, transactions, cursors share one numbering; a dbi is an index into `dbiNames`.
    private static var objects: [Int64: AnyObject] = [:]
    private static var nextHandle: Int64 = 0x1000
    private static var dbiNames: [String] = []
    private static let lock = NSRecursiveLock()

    static func handle(_ o: AnyObject) -> Int64 { nextHandle += 16; objects[nextHandle] = o; return nextHandle }
    static func get<T>(_ h: Int64, _ t: T.Type) -> T? { objects[h] as? T }
    static func dbi(_ name: String) -> Int64 {
        if let i = dbiNames.firstIndex(of: name) { return Int64(i + 1) }
        dbiNames.append(name); return Int64(dbiNames.count)
    }
    static func dbiName(_ h: Int64) -> String? { h >= 1 && Int(h) <= dbiNames.count ? dbiNames[Int(h) - 1] : nil }

    // MARK: MDB_val <-> bytes

    static func input(_ vm: VM, _ val: JObject?) throws -> [UInt8] {
        guard let val else { return [] }
        let size = Int(val.prims[val.cls.instanceField("mv_size")!.slot])
        let data = val.prims[val.cls.instanceField("mv_data")!.slot]
        return try NativeHeap.shared.read(vm, data, size)
    }

    /// Puts bytes in a new direct ByteBuffer and points the MDB_val at it.
    static func output(_ vm: VM, _ val: JObject?, _ bytes: [UInt8]) throws {
        guard let val else { return }
        let buf = try newDirectBuffer(vm, bytes.count)
        let address = try bufferAddress(vm, buf)
        try NativeHeap.shared.write(vm, address, bytes)
        val.setLong("mv_data", address); val.setLong("mv_size", Int64(bytes.count)); val.setRef("byteBuffer", buf)
    }

    static func newDirectBuffer(_ vm: VM, _ n: Int) throws -> JObject {
        try vm.callStatic(vm.cls("Ljava/nio/ByteBuffer;"), "allocateDirect", "(I)Ljava/nio/ByteBuffer;", [.i(Int32(n))]).obj!
    }
    static func bufferAddress(_ vm: VM, _ buf: JObject) throws -> Int64 {
        guard let f = buf.cls.instanceField("address") else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "not a direct buffer") }
        return buf.prims[f.slot]
    }
    static func setOut(_ arr: Value, _ v: Int64) { (arr.obj as? JArray)?.prims[0] = v }

    // MARK: natives

    static func natives() -> [String: NativeMethods.Impl] {
        let J = JNI + ".", V = VAL, heap = NativeHeap.shared
        func locked(_ f: @escaping NativeMethods.Impl) -> NativeMethods.Impl { { vm, a in lock.lock(); defer { lock.unlock() }; return try f(vm, a) } }
        func rc(_ v: Int32) -> Value { .i(v) }
        var t: [String: NativeMethods.Impl] = [
            "init(Ljava/lang/Class;Ljava/lang/Class;Ljava/lang/Class;)V": { vm, _ in
                let c = try vm.cls(JNI)
                for (name, v) in constants { if let f = c.staticFields[name] {
                    c.staticPrims[f.slot] = v
                } }
                return .void
            },
            "set_log_delegate(Lcom/linkedin/android/lmdb/LMDBNativeLogDelegate;)V": { _, _ in .void },
            "errno()I": { _, _ in .i(errno) },
            "malloc(J)J": { vm, a in .j(try heap.malloc(vm, Int(a[0].long))) },
            "free(J)V": { _, a in heap.free(a[0].long); return .void },
            "allocateBuffer(J)Ljava/nio/ByteBuffer;": { vm, a in .ref(try newDirectBuffer(vm, Int(a[0].long))) },
            "getDirectBufferAddress(Ljava/nio/ByteBuffer;)J": { vm, a in
                guard let b = a[0].obj else { return .j(0) }
                return .j(try bufferAddress(vm, b))
            },
            "toString(J)Ljava/lang/String;": { vm, a in a[0].long == 0 ? .null : vm.jstr(try heap.readCString(vm, a[0].long)) },
            "strerror(I)J": { vm, a in .j(try heap.cString(vm, String(cString: Darwin.strerror(a[0].int)))) },
            "mdb_strerror(I)J": { vm, a in
                let names = constants.filter { $0.key.hasPrefix("MDB_") && $0.value == Int64(a[0].int) && $0.value < 0 && $0.key != "MDB_LAST_ERRCODE" }
                let text = a[0].int == 0 ? "Successful return: 0" : names.first.map { "\($0.key): lmdb error \(a[0].int)" } ?? String(cString: Darwin.strerror(a[0].int))
                return .j(try heap.cString(vm, text))
            },

            // environment
            "mdb_env_create([J)I": locked { _, a in setOut(a[0], handle(Env())); return rc(OK) },
            "mdb_env_open(JLjava/lang/String;II)I": locked { vm, a in
                guard let e = get(a[0].long, Env.self) else { return rc(EINVAL) }
                e.path = vm.str(a[1]) ?? ""; e.flags = a[2].int
                if e.flags & c("MDB_NOSUBDIR") == 0 { try? FileManager.default.createDirectory(atPath: e.path, withIntermediateDirectories: true) }
                e.load()
                return rc(OK)
            },
            "mdb_env_close(J)V": locked { _, a in objects[a[0].long] = nil; return .void },
            "mdb_env_set_mapsize(JJ)I": locked { _, a in get(a[0].long, Env.self)?.mapSize = a[1].long; return rc(OK) },
            "mdb_env_set_maxdbs(JJ)I": { _, _ in rc(OK) },
            "mdb_env_set_maxreaders(JJ)I": locked { _, a in get(a[0].long, Env.self)?.maxReaders = a[1].long; return rc(OK) },
            "mdb_env_get_maxreaders(J[J)I": locked { _, a in setOut(a[1], get(a[0].long, Env.self)?.maxReaders ?? 126); return rc(OK) },
            "mdb_env_set_flags(JII)I": locked { _, a in
                if let e = get(a[0].long, Env.self) { e.flags = a[2].int != 0 ? e.flags | a[1].int : e.flags & ~a[1].int }
                return rc(OK)
            },
            "mdb_env_get_flags(J[J)I": locked { _, a in setOut(a[1], Int64(get(a[0].long, Env.self)?.flags ?? 0)); return rc(OK) },
            "mdb_env_get_maxkeysize(J)I": { _, _ in .i(511) },
            "mdb_env_get_free_pages(J)J": { _, _ in .j(0) },
            "mdb_env_get_path(J[J)I": locked { vm, a in
                setOut(a[1], try heap.cString(vm, get(a[0].long, Env.self)?.path ?? "")); return rc(OK)
            },
            "mdb_env_sync(JI)I": locked { _, a in get(a[0].long, Env.self)?.save(); return rc(OK) },
            "mdb_env_copy(JLjava/lang/String;)I": locked { vm, a in
                guard let e = get(a[0].long, Env.self), let to = vm.str(a[1]) else { return rc(EINVAL) }
                e.save(); try? FileManager.default.copyItem(atPath: e.file, toPath: to + "/apknative-lmdb.bin"); return rc(OK)
            },
            "mdb_env_copy2(JLjava/lang/String;I)I": locked { vm, a in
                guard let e = get(a[0].long, Env.self), let to = vm.str(a[1]) else { return rc(EINVAL) }
                e.save(); try? FileManager.default.copyItem(atPath: e.file, toPath: to + "/apknative-lmdb.bin"); return rc(OK)
            },
            "mdb_env_stat(JLcom/linkedin/android/lmdb/JNI$MDB_stat;)I": locked { _, a in
                guard let e = get(a[0].long, Env.self), let s = a[1].obj else { return rc(EINVAL) }
                fillStat(s, entries: e.tables[""]?.map.count ?? 0); return rc(OK)
            },
            "mdb_env_info(JLcom/linkedin/android/lmdb/JNI$MDB_envinfo;)I": locked { _, a in
                guard let e = get(a[0].long, Env.self), let i = a[1].obj else { return rc(EINVAL) }
                i.setLong("me_mapsize", e.mapSize); i.setLong("me_maxreaders", e.maxReaders)
                i.setLong("me_numreaders", 1); i.setLong("me_last_txnid", e.txnId); i.setLong("me_last_pgno", 1)
                return rc(OK)
            },

            // transactions
            "mdb_txn_begin(JJJ[J)I": locked { _, a in
                guard let e = get(a[0].long, Env.self) else { return rc(EINVAL) }
                let parent = a[1].long == 0 ? nil : get(a[1].long, Txn.self)
                let ro = a[2].long & Int64(c("MDB_RDONLY")) != 0 || e.flags & c("MDB_RDONLY") != 0
                setOut(a[3], handle(Txn(env: e, readOnly: ro, parent: parent)))
                return rc(OK)
            },
            "mdb_txn_commit(J)I": locked { vm, a in
                guard let tx = get(a[0].long, Txn.self) else { return rc(EINVAL) }
                objects[a[0].long] = nil
                guard !tx.readOnly else { return rc(OK) }
                for r in tx.reserved { tx.tables[r.table]?.set(r.key, try heap.read(vm, r.address, r.size)); heap.free(r.address) }
                tx.env.tables = tx.tables
                if tx.env.flags & c("MDB_NOSYNC") == 0 || true { tx.env.save() }
                return rc(OK)
            },
            "mdb_txn_abort(J)V": locked { _, a in objects[a[0].long] = nil; return .void },
            "mdb_txn_reset(J)V": { _, _ in .void },
            "mdb_txn_renew(J)I": locked { _, a in
                guard let tx = get(a[0].long, Txn.self) else { return rc(EINVAL) }
                tx.tables = tx.env.tables; return rc(OK)
            },
            "mdb_txn_id(J)I": locked { _, a in .i(Int32(truncatingIfNeeded: get(a[0].long, Txn.self)?.id ?? 0)) },

            // databases
            "mdb_dbi_open(JLjava/lang/String;J[J)I": locked { vm, a in
                guard let tx = get(a[0].long, Txn.self) else { return rc(EINVAL) }
                let name = vm.str(a[1]) ?? ""
                if tx.tables[name] == nil {
                    guard a[2].long & Int64(c("MDB_CREATE")) != 0, !tx.readOnly else { return rc(NOTFOUND) }
                    tx.tables[name] = Table()
                }
                setOut(a[3], dbi(name)); return rc(OK)
            },
            "mdb_dbi_close(JJ)V": { _, _ in .void },
            "mdb_drop(JJI)I": locked { _, a in
                guard let tx = get(a[0].long, Txn.self), let name = dbiName(a[1].long) else { return rc(EINVAL) }
                if a[2].int != 0 { tx.tables[name] = nil } else { tx.tables[name] = Table() }
                return rc(OK)
            },
            "mdb_stat(JJLcom/linkedin/android/lmdb/JNI$MDB_stat;)I": locked { _, a in
                guard let tx = get(a[0].long, Txn.self), let name = dbiName(a[1].long), let s = a[2].obj else { return rc(EINVAL) }
                fillStat(s, entries: tx.tables[name]?.map.count ?? 0); return rc(OK)
            },
            "mdb_get(JJ\(V)\(V))I": locked { vm, a in
                guard let tx = get(a[0].long, Txn.self), let name = dbiName(a[1].long) else { return rc(EINVAL) }
                guard let v = tx.tables[name]?.map[try input(vm, a[2].obj)] else { return rc(NOTFOUND) }
                try output(vm, a[3].obj, v); return rc(OK)
            },
            "mdb_put(JJ\(V)\(V)I)I": locked { vm, a in
                guard let tx = get(a[0].long, Txn.self), let name = dbiName(a[1].long) else { return rc(EINVAL) }
                guard !tx.readOnly else { return rc(EINVAL) }
                let key = try input(vm, a[2].obj), flags = a[4].int
                if flags & c("MDB_NOOVERWRITE") != 0, let old = tx.tables[name]?.map[key] {
                    try output(vm, a[3].obj, old); return rc(KEYEXIST)
                }
                if flags & c("MDB_RESERVE") != 0, let val = a[3].obj {
                    // the caller writes the value into memory we hand back; it is read at commit
                    let size = Int(val.prims[val.cls.instanceField("mv_size")!.slot])
                    let p = try heap.malloc(vm, size)
                    val.setLong("mv_data", p)
                    tx.reserved.append((name, key, p, size))
                    tx.tables[name, default: Table()].set(key, [UInt8](repeating: 0, count: size))
                    return rc(OK)
                }
                tx.tables[name, default: Table()].set(key, try input(vm, a[3].obj))
                return rc(OK)
            },
            "mdb_del(JJ\(V)\(V))I": locked { vm, a in
                guard let tx = get(a[0].long, Txn.self), let name = dbiName(a[1].long) else { return rc(EINVAL) }
                let key = try input(vm, a[2].obj)
                guard tx.tables[name]?.map[key] != nil else { return rc(NOTFOUND) }
                tx.tables[name]?.set(key, nil); return rc(OK)
            },

            // cursors
            "mdb_cursor_open(JJ[J)I": locked { _, a in
                guard let tx = get(a[0].long, Txn.self), let name = dbiName(a[1].long) else { return rc(EINVAL) }
                setOut(a[2], handle(Cursor(txn: tx, table: name))); return rc(OK)
            },
            "mdb_cursor_close(J)V": locked { _, a in objects[a[0].long] = nil; return .void },
            "mdb_cursor_get(J\(V)\(V)I)I": locked { vm, a in
                guard let cur = get(a[0].long, Cursor.self) else { return rc(EINVAL) }
                var table = cur.txn.tables[cur.table] ?? Table()
                let keys = table.keys()
                cur.txn.tables[cur.table] = table
                let op = a[3].int
                var target: Int?
                switch op {
                case c("MDB_FIRST"): target = keys.isEmpty ? nil : 0
                case c("MDB_LAST"): target = keys.isEmpty ? nil : keys.count - 1
                case c("MDB_NEXT"), c("MDB_NEXT_NODUP"):
                    target = cur.position.map { $0 + 1 } ?? (keys.isEmpty ? nil : 0)
                case c("MDB_PREV"), c("MDB_PREV_NODUP"):
                    target = cur.position.map { $0 - 1 } ?? (keys.isEmpty ? nil : keys.count - 1)
                case c("MDB_GET_CURRENT"): target = cur.position
                case c("MDB_SET"), c("MDB_SET_KEY"):
                    let k = try input(vm, a[1].obj); target = keys.firstIndex(of: k)
                case c("MDB_SET_RANGE"):
                    let k = try input(vm, a[1].obj)
                    var lo = 0, hi = keys.count
                    while lo < hi { let m = (lo + hi) / 2; if keys[m].lexicographicallyPrecedes(k) { lo = m + 1 } else { hi = m } }
                    target = lo
                case c("MDB_FIRST_DUP"), c("MDB_LAST_DUP"): target = cur.position
                case c("MDB_NEXT_DUP"), c("MDB_PREV_DUP"): return rc(NOTFOUND)
                default: return rc(EINVAL)
                }
                guard let i = target, i >= 0, i < keys.count, let v = table.map[keys[i]] else { return rc(NOTFOUND) }
                cur.position = i
                if op != c("MDB_SET") { try output(vm, a[1].obj, keys[i]) }
                try output(vm, a[2].obj, v)
                return rc(OK)
            },
        ]
        // address-based variants: key / value given as raw (address, size) pairs
        t["mdb_get_address(JJJJ)I"] = { _, _ in rc(EINVAL) }
        t["mdb_put_address(JJJJI)I"] = { _, _ in rc(EINVAL) }
        return Dictionary(uniqueKeysWithValues: t.map { (J + $0.key, $0.value) })
    }

    static func fillStat(_ s: JObject, entries: Int) {
        s.setLong("ms_psize", 4096); s.setLong("ms_depth", entries == 0 ? 0 : 1)
        s.setLong("ms_branch_pages", 0); s.setLong("ms_leaf_pages", Int64((entries + 49) / 50))
        s.setLong("ms_overflow_pages", 0); s.setLong("ms_entries", Int64(entries))
    }
}

/// Swift replacements for JNI libraries in APKs, by the name System.loadLibrary gets: loading one succeeds, and the
/// app's native methods on its classes run these implementations.
enum JNILibraries {
    static let libraries: [String: () -> [String: NativeMethods.Impl]] = ["LMDBAndroid": LmdbSwift.natives]
    static let natives: [String: NativeMethods.Impl] = {
        var all: [String: NativeMethods.Impl] = [:]
        for (_, f) in libraries { all.merge(f()) { a, _ in a } }
        return all
    }()

    /// "libLMDBAndroid.so" / "LMDBAndroid" / a path to it → whether a Swift replacement exists.
    static func provides(_ name: String) -> Bool {
        var n = (name as NSString).lastPathComponent
        if n.hasPrefix("lib") { n.removeFirst(3) }
        if n.hasSuffix(".so") { n.removeLast(3) }
        return libraries[n] != nil
    }

    static func lookup(_ cls: String, _ key: String) -> NativeMethods.Impl? { natives[cls + "." + key] }
}
