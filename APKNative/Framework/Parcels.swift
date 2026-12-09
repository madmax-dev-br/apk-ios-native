import Foundation

/// android.os.Parcel natives (android_os_Parcel.cpp over libbinder's Parcel.cpp, android-13) behind the original Parcel.java in
/// framework.dex. Ported from apk-browser-lab (src/parcel-native.js).
///
/// A native Parcel is a growable byte buffer with a position and size (4-byte aligned, little endian, like libbinder) plus the table
/// of objects (strong binders) written into it. The layouts follow the Android 13 wire format: primitives, String16, String8, byte
/// arrays and blobs, interface tokens and strong binders (a 24-byte flat_binder_object). The VM is one process, so a binder written
/// into a Parcel is the IBinder object itself and reading it back returns that object. File descriptors cannot travel.
enum Parcels {
    final class NativeParcel {
        var bytes = [UInt8](repeating: 0, count: 256)
        var size = 0, position = 0
        var objects: [Int: JObject] = [:]
        var allowFds = true
        func ensure(_ end: Int) {
            if end <= bytes.count { return }
            var cap = max(bytes.count, 1); while cap < end { cap *= 2 }
            bytes += [UInt8](repeating: 0, count: cap - bytes.count)
        }
        /// Reserves `length` bytes at the position (padded to 4), moving the position and growing the size; returns the offset.
        func reserve(_ length: Int) -> Int {
            let padded = (length + 3) & ~3, at = position
            ensure(at + padded)
            position = at + padded; if position > size { size = position }
            for i in length..<padded { bytes[at + i] = 0 }
            return at
        }
        func put32(_ at: Int, _ v: UInt32) { for i in 0..<4 { bytes[at + i] = UInt8(truncatingIfNeeded: v >> (8 * UInt32(i))) } }
        func put64(_ at: Int, _ v: UInt64) { for i in 0..<8 { bytes[at + i] = UInt8(truncatingIfNeeded: v >> (8 * UInt64(i))) } }
        func get32(_ at: Int) -> UInt32 { (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[at + $1]) << (8 * UInt32($1)) } }
        func get64(_ at: Int) -> UInt64 { (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[at + $1]) << (8 * UInt64($1)) } }
        func short(_ n: Int) -> Bool { position + n > size }
        func writeInt(_ v: Int32) { put32(reserve(4), UInt32(bitPattern: v)) }
        func writeLong(_ v: Int64) { put64(reserve(8), UInt64(bitPattern: v)) }
        /// libbinder readAligned: a primitive read past the end answers 0 and leaves the position
        func readInt() -> Int32 { if short(4) { return 0 }; let v = Int32(bitPattern: get32(position)); position += 4; return v }
        func readLong() -> Int64 { if short(8) { return 0 }; let v = Int64(bitPattern: get64(position)); position += 8; return v }
        func writeString16(_ s: String?) {
            guard let s else { writeInt(-1); return }
            let units = Array(s.utf16); writeInt(Int32(units.count))
            let at = reserve((units.count + 1) * 2)
            for (i, u) in units.enumerated() { bytes[at + i * 2] = UInt8(u & 0xff); bytes[at + i * 2 + 1] = UInt8(u >> 8) }
            bytes[at + units.count * 2] = 0; bytes[at + units.count * 2 + 1] = 0
        }
        func writeBytes(_ b: ArraySlice<UInt8>) { let at = reserve(b.count); bytes.replaceSubrange(at..<at + b.count, with: b) }
    }

    static let BINDER_TYPE_BINDER: UInt32 = 0x73622a85, BINDER_OBJECT_SIZE = 24, INTERFACE_HEADER: Int32 = 0x53595354
    private static let lock = NSLock()
    private static var parcels: [Int64: NativeParcel] = [:]
    private static var next: Int64 = 0x7000_0000_0000

    /// The native Parcel behind a Java android.os.Parcel (its mNativePtr).
    static func native(_ vm: VM, _ parcelObj: JObject?) throws -> NativeParcel {
        guard let o = parcelObj, let f = o.cls.instanceField("mNativePtr") else { throw try vm.npe("parcel") }
        lock.lock(); defer { lock.unlock() }
        guard let p = parcels[o.prims[f.slot]] else { throw try vm.javaException("Ljava/lang/IllegalStateException;", "Parcel used after recycle") }
        return p
    }
    /// A VM object carried in a Parcel as itself (the process is one): a 24-byte slot like a flat_binder_object, typed 'OBJ '.
    /// Classes implemented in Swift (Bundle) travel this way; the reader copies them, as unparcelling does.
    static let OBJECT_TYPE: UInt32 = 0x204a424f
    static func writeObject(_ p: NativeParcel, _ o: JObject?) {
        let at = p.reserve(BINDER_OBJECT_SIZE)
        p.put32(at, OBJECT_TYPE); p.put32(at + 4, 0); p.put64(at + 8, 0); p.put64(at + 16, 0)
        if let o { p.objects[at] = o }
    }
    static func readObject(_ vm: VM, _ p: NativeParcel) throws -> JObject? {
        if p.short(BINDER_OBJECT_SIZE) { return nil }
        let at = p.position
        if p.get32(at) != OBJECT_TYPE { throw try vm.javaException("Ljava/lang/RuntimeException;", "Parcel: not an object at this position") }
        p.position += BINDER_OBJECT_SIZE
        return p.objects[at]
    }

    static func natives() -> [String: NativeMethods.Impl] {
        let P = "Landroid/os/Parcel;.", S = "Ljava/lang/String;", IB = "Landroid/os/IBinder;"
        var t: [String: NativeMethods.Impl] = [:]
        func parcel(_ vm: VM, _ v: Value) throws -> NativeParcel {
            lock.lock(); defer { lock.unlock() }
            guard let p = parcels[v.long] else { throw try vm.javaException("Ljava/lang/IllegalStateException;", "Parcel used after recycle") }
            return p
        }
        func bad(_ vm: VM, _ msg: String) throws -> JavaException { try vm.javaException("Ljava/lang/RuntimeException;", msg) }
        func readPadded(_ vm: VM, _ p: NativeParcel, _ length: Int) throws -> Int {
            let padded = (length + 3) & ~3
            if p.short(padded) { throw try bad(vm, "Parcel: read past the end of the data") }
            let at = p.position; p.position += padded; return at
        }
        func javaBytes(_ vm: VM, _ p: NativeParcel, _ at: Int, _ n: Int) throws -> Value { .ref(try AndroidUtil.byteArray(vm, Array(p.bytes[at..<at + n]))) }
        func arrayRange(_ vm: VM, _ arr: Value, _ off: Int32, _ len: Int32) throws -> JArray? {
            guard let a = arr.obj as? JArray else { return nil }
            if off < 0 || len < 0 || Int(off) > a.length - Int(len) {
                throw try vm.javaException("Ljava/lang/ArrayIndexOutOfBoundsException;", "length=\(a.length); regionStart=\(off); regionLength=\(len)")
            }
            return a
        }
        func slice(_ a: JArray, _ off: Int32, _ len: Int32) -> ArraySlice<UInt8> {
            ArraySlice((Int(off)..<Int(off + len)).map { UInt8(truncatingIfNeeded: a.prims[$0]) })
        }
        func readString16(_ p: NativeParcel) -> String? {
            let n = Int(p.readInt())
            if n < 0 || p.short(((n + 1) * 2 + 3) & ~3) { return nil }
            let at = p.position; p.position += ((n + 1) * 2 + 3) & ~3
            let units = (0..<n).map { UInt16(p.bytes[at + $0 * 2]) | UInt16(p.bytes[at + $0 * 2 + 1]) << 8 }
            return String(decoding: units, as: UTF16.self)
        }

        t[P + "nativeCreate()J"] = { _, _ in
            lock.lock(); defer { lock.unlock() }
            let ptr = next; next += 1; parcels[ptr] = NativeParcel(); return .j(ptr)
        }
        t[P + "nativeDestroy(J)V"] = { _, a in lock.lock(); parcels[a[0].long] = nil; lock.unlock(); return .void }
        t[P + "nativeFreeBuffer(J)V"] = { vm, a in let p = try parcel(vm, a[0]); p.size = 0; p.position = 0; p.objects = [:]; return .void }
        t[P + "nativeMarkSensitive(J)V"] = { _, _ in .void }
        t[P + "nativeMarkForBinder(J\(IB))V"] = { _, _ in .void }
        t[P + "nativeDataSize(J)I"] = { vm, a in .i(Int32(try parcel(vm, a[0]).size)) }
        t[P + "nativeDataAvail(J)I"] = { vm, a in let p = try parcel(vm, a[0]); return .i(Int32(max(0, p.size - p.position))) }
        t[P + "nativeDataPosition(J)I"] = { vm, a in .i(Int32(try parcel(vm, a[0]).position)) }
        t[P + "nativeDataCapacity(J)I"] = { vm, a in .i(Int32(try parcel(vm, a[0]).bytes.count)) }
        t[P + "nativeSetDataSize(JI)V"] = { vm, a in
            let p = try parcel(vm, a[0]), n = Int(a[1].int)
            if n < 0 { throw try bad(vm, "Parcel: negative size") }
            p.ensure(n); if n > p.size { for i in p.size..<n { p.bytes[i] = 0 } }
            p.size = n; if p.position > n { p.position = n }
            p.objects = p.objects.filter { $0.key + BINDER_OBJECT_SIZE <= n }
            return .void
        }
        t[P + "nativeSetDataPosition(JI)V"] = { vm, a in
            let p = try parcel(vm, a[0]), n = Int(a[1].int)
            if n < 0 || n > p.size { throw try bad(vm, "Parcel: invalid position") }
            p.position = n; return .void
        }
        t[P + "nativeSetDataCapacity(JI)V"] = { vm, a in try parcel(vm, a[0]).ensure(Int(a[1].int)); return .void }
        t[P + "nativePushAllowFds(JZ)Z"] = { vm, a in let p = try parcel(vm, a[0]), last = p.allowFds; p.allowFds = a[1].bool && p.allowFds; return .z(last) }
        t[P + "nativeRestoreAllowFds(JZ)V"] = { vm, a in try parcel(vm, a[0]).allowFds = a[1].bool; return .void }
        t[P + "nativeHasFileDescriptors(J)Z"] = { _, _ in .z(false) }
        t[P + "nativeHasFileDescriptorsInRange(JII)Z"] = { _, _ in .z(false) }
        t[P + "nativeGetOpenAshmemSize(J)J"] = { _, _ in .j(0) }
        t[P + "nativeReplaceCallingWorkSourceUid(JI)Z"] = { _, _ in .z(true) }
        t[P + "nativeReadCallingWorkSourceUid(J)I"] = { _, _ in .i(-1) }
        t[P + "getGlobalAllocSize()J"] = { _, _ in lock.lock(); defer { lock.unlock() }; return .j(Int64(parcels.values.reduce(0) { $0 + $1.bytes.count })) }
        t[P + "getGlobalAllocCount()J"] = { _, _ in lock.lock(); defer { lock.unlock() }; return .j(Int64(parcels.count)) }

        // writing
        t[P + "nativeWriteInt(JI)I"] = { vm, a in try parcel(vm, a[0]).writeInt(a[1].int); return .i(0) }
        t[P + "nativeWriteLong(JJ)I"] = { vm, a in try parcel(vm, a[0]).writeLong(a[1].long); return .i(0) }
        t[P + "nativeWriteFloat(JF)I"] = { vm, a in try parcel(vm, a[0]).writeInt(Int32(bitPattern: a[1].float.bitPattern)); return .i(0) }
        t[P + "nativeWriteDouble(JD)I"] = { vm, a in try parcel(vm, a[0]).writeLong(Int64(bitPattern: a[1].double.bitPattern)); return .i(0) }
        t[P + "nativeSignalExceptionForError(I)V"] = { vm, a in
            switch a[0].int {
            case 0: return .void
            case -32: throw try vm.javaException("Landroid/os/DeadObjectException;")
            default: throw try bad(vm, "Unknown error: \(a[0].int)")
            }
        }
        t[P + "nativeWriteByteArray(J[BII)V"] = { vm, a in
            let p = try parcel(vm, a[0])
            guard let arr = try arrayRange(vm, a[1], a[2].int, a[3].int) else { p.writeInt(-1); return .void }
            p.writeInt(a[3].int); p.writeBytes(slice(arr, a[2].int, a[3].int)); return .void
        }
        t[P + "nativeWriteBlob(J[BII)V"] = { vm, a in   // writeBlob: length, BLOB_INPLACE, data (no ashmem)
            let p = try parcel(vm, a[0])
            guard let arr = try arrayRange(vm, a[1], a[2].int, a[3].int) else { p.writeInt(-1); return .void }
            p.writeInt(a[3].int); p.writeInt(0); p.writeBytes(slice(arr, a[2].int, a[3].int)); return .void
        }
        t[P + "nativeWriteString16(J\(S))V"] = { vm, a in try parcel(vm, a[0]).writeString16(vm.str(a[1])); return .void }
        t[P + "nativeWriteString8(J\(S))V"] = { vm, a in
            let p = try parcel(vm, a[0])
            guard let s = vm.str(a[1]) else { p.writeInt(-1); return .void }
            let b = Array(s.utf8); p.writeInt(Int32(b.count))
            let at = p.reserve(b.count + 1); p.bytes.replaceSubrange(at..<at + b.count, with: b); p.bytes[at + b.count] = 0
            return .void
        }
        t[P + "nativeWriteStrongBinder(J\(IB))V"] = { vm, a in
            let p = try parcel(vm, a[0]), at = p.reserve(BINDER_OBJECT_SIZE)
            p.put32(at, BINDER_TYPE_BINDER); p.put32(at + 4, 0x7f)
            p.put64(at + 8, a[1].obj.map { UInt64(UInt(bitPattern: ObjectIdentifier($0).hashValue)) } ?? 0); p.put64(at + 16, 0)
            if let b = a[1].obj { p.objects[at] = b }
            return .void
        }
        t[P + "nativeWriteFileDescriptor(JLjava/io/FileDescriptor;)V"] = { _, _ in
            throw VMFailure.unimplemented("Parcel.writeFileDescriptor (sem kernel para passar descritores entre processos)")
        }
        t[P + "nativeWriteInterfaceToken(J\(S))V"] = { vm, a in
            let p = try parcel(vm, a[0])
            p.writeInt(Int32(bitPattern: 0x80000000)); p.writeInt(-1); p.writeInt(INTERFACE_HEADER); p.writeString16(vm.str(a[1]))
            return .void
        }

        // reading
        t[P + "nativeReadInt(J)I"] = { vm, a in .i(try parcel(vm, a[0]).readInt()) }
        t[P + "nativeReadLong(J)J"] = { vm, a in .j(try parcel(vm, a[0]).readLong()) }
        t[P + "nativeReadFloat(J)F"] = { vm, a in .f(Float(bitPattern: UInt32(bitPattern: try parcel(vm, a[0]).readInt()))) }
        t[P + "nativeReadDouble(J)D"] = { vm, a in .d(Double(bitPattern: UInt64(bitPattern: try parcel(vm, a[0]).readLong()))) }
        t[P + "nativeCreateByteArray(J)[B"] = { vm, a in
            let p = try parcel(vm, a[0]), n = Int(p.readInt()); if n < 0 { return .null }
            return try javaBytes(vm, p, try readPadded(vm, p, n), n)
        }
        t[P + "nativeReadByteArray(J[BI)Z"] = { vm, a in
            let p = try parcel(vm, a[0]), start = p.position, n = Int(p.readInt())
            if n != Int(a[2].int) {
                p.position = start + 4; if n > 0 { p.position = min(p.size, p.position + ((n + 3) & ~3)) }
                return .z(false)
            }
            let at = try readPadded(vm, p, n)
            if let dest = a[1].obj as? JArray { for i in 0..<min(n, dest.length) { dest.prims[i] = Int64(Int8(bitPattern: p.bytes[at + i])) } }
            return .z(true)
        }
        t[P + "nativeReadBlob(J)[B"] = { vm, a in
            let p = try parcel(vm, a[0]), n = Int(p.readInt()); if n < 0 { return .null }
            if p.readInt() != 0 { throw VMFailure.unimplemented("Parcel.readBlob em memória compartilhada (ashmem)") }
            return try javaBytes(vm, p, try readPadded(vm, p, n), n)
        }
        t[P + "nativeReadString16(J)\(S)"] = { vm, a in vm.jstr(readString16(try parcel(vm, a[0]))) }
        t[P + "nativeReadString8(J)\(S)"] = { vm, a in
            let p = try parcel(vm, a[0]), n = Int(p.readInt())
            if n < 0 || p.short((n + 4) & ~3) { return .null }
            let at = try readPadded(vm, p, n + 1)
            return vm.jstr(String(decoding: p.bytes[at..<at + n], as: UTF8.self))
        }
        t[P + "nativeReadStrongBinder(J)\(IB)"] = { vm, a in
            let p = try parcel(vm, a[0]); if p.short(BINDER_OBJECT_SIZE) { return .null }
            let at = p.position
            if p.get32(at) != BINDER_TYPE_BINDER { throw try bad(vm, "Parcel: not a binder object at this position") }
            p.position += BINDER_OBJECT_SIZE
            return .ref(p.objects[at])
        }
        t[P + "nativeReadFileDescriptor(J)Ljava/io/FileDescriptor;"] = { _, _ in
            throw VMFailure.unimplemented("Parcel.readFileDescriptor (sem kernel para passar descritores entre processos)")
        }
        t[P + "nativeEnforceInterface(J\(S))V"] = { vm, a in
            let p = try parcel(vm, a[0]); _ = p.readInt(); _ = p.readInt()
            let header = p.readInt(), actual = readString16(p)
            if header != INTERFACE_HEADER || actual != vm.str(a[1]) {
                throw try vm.javaException("Ljava/lang/SecurityException;", "Binder invocation to an incorrect interface")
            }
            return .void
        }

        // whole-parcel operations
        t[P + "nativeMarshall(J)[B"] = { vm, a in let p = try parcel(vm, a[0]); return try javaBytes(vm, p, 0, p.size) }
        t[P + "nativeUnmarshall(J[BII)V"] = { vm, a in
            let p = try parcel(vm, a[0])
            guard let arr = try arrayRange(vm, a[1], a[2].int, a[3].int) else { throw try vm.npe("data") }
            let n = Int(a[3].int); p.objects = [:]; p.ensure(n)
            p.bytes.replaceSubrange(0..<n, with: slice(arr, a[2].int, a[3].int)); p.size = n; p.position = n
            return .void
        }
        t[P + "nativeCompareData(JJ)I"] = { vm, a in
            let x = try parcel(vm, a[0]), y = try parcel(vm, a[1])
            if x.size != y.size { return .i(x.size < y.size ? -1 : 1) }
            for i in 0..<x.size where x.bytes[i] != y.bytes[i] { return .i(x.bytes[i] < y.bytes[i] ? -1 : 1) }
            return .i(0)
        }
        t[P + "nativeCompareDataInRange(JIJII)Z"] = { vm, a in
            let x = try parcel(vm, a[0]), xo = Int(a[1].int), y = try parcel(vm, a[2]), yo = Int(a[3].int), n = Int(a[4].int)
            if xo + n > x.size || yo + n > y.size { throw try bad(vm, "Parcel: range out of bounds") }
            return .z(x.bytes[xo..<xo + n].elementsEqual(y.bytes[yo..<yo + n]))
        }
        t[P + "nativeAppendFrom(JJII)V"] = { vm, a in
            let to = try parcel(vm, a[0]), from = try parcel(vm, a[1]), off = Int(a[2].int), n = Int(a[3].int)
            if off < 0 || n < 0 || off + n > from.size { throw try bad(vm, "Parcel: appendFrom range out of bounds") }
            let at = to.position; to.ensure(at + n)
            to.bytes.replaceSubrange(at..<at + n, with: from.bytes[off..<off + n])
            to.position = at + n; if to.position > to.size { to.size = to.position }
            for (o, b) in from.objects where o >= off && o + BINDER_OBJECT_SIZE <= off + n { to.objects[at + o - off] = b }
            return .void
        }
        return t
    }
}
