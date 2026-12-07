import Foundation

/// The "native memory" that Java code reaches by address: direct ByteBuffers (VMRuntime.addressOf on their backing
/// byte[]), libcore.io.Memory peek/poke, and malloc from Swift replacements of JNI libraries.
///
/// Every address points into a Java byte[] registered here (a region), so bytes written through a ByteBuffer, through
/// Memory.poke or by a Swift native are the same bytes. Addresses are fake but stable, 16-aligned, with gaps between
/// regions so an overrun lands nowhere instead of in a neighbour.
final class NativeHeap {
    static let shared = NativeHeap()

    private final class Region {
        let base: Int64
        weak var weakArray: JArray?
        var strong: JArray?          // malloc'd memory: kept until free()
        let length: Int
        init(base: Int64, array: JArray, owned: Bool) {
            self.base = base; length = array.length; weakArray = array
            if owned { strong = array }
        }
        var array: JArray? { strong ?? weakArray }
    }

    private let lock = NSLock()
    private var regions: [Region] = []                     // sorted by base
    private var byArray: [ObjectIdentifier: Region] = [:]
    private var next: Int64 = 0x7000_0000_0000
    private var sweepCountdown = 4096

    private func insert(_ array: JArray, owned: Bool) -> Region {
        let r = Region(base: next, array: array, owned: owned)
        next += (Int64(max(array.length, 1)) + 31) & ~15
        regions.append(r)                                   // bases only grow: stays sorted
        byArray[ObjectIdentifier(array)] = r
        sweepCountdown -= 1
        if sweepCountdown == 0 { sweep() }
        return r
    }

    /// Drops regions whose array is gone (direct buffers collected by Swift's refcounting).
    private func sweep() {
        sweepCountdown = 4096
        regions.removeAll { $0.array == nil }
        byArray = byArray.filter { $0.value.array != nil }
    }

    /// VMRuntime.addressOf: the array's base address (registered on first use).
    func address(of array: JArray) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        if let r = byArray[ObjectIdentifier(array)], r.array === array { return r.base }
        return insert(array, owned: false).base
    }

    /// malloc: a new zeroed byte[] owned by the heap until free.
    func malloc(_ vm: VM, _ n: Int) throws -> Int64 {
        let a = try vm.newArray("[B", max(n, 0))
        lock.lock(); defer { lock.unlock() }
        return insert(a, owned: true).base
    }

    func free(_ address: Int64) {
        lock.lock(); defer { lock.unlock() }
        guard let i = index(of: address), regions[i].base == address else { return }
        let r = regions.remove(at: i)
        if let a = r.array { byArray[ObjectIdentifier(a)] = nil }
    }

    private func index(of address: Int64) -> Int? {
        var lo = 0, hi = regions.count - 1, found: Int?
        while lo <= hi {
            let mid = (lo + hi) / 2
            if regions[mid].base <= address { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        return found
    }

    /// The array and offset an address range lives in.
    func resolve(_ vm: VM, _ address: Int64, _ count: Int) throws -> (JArray, Int) {
        lock.lock()
        let r = index(of: address).map { regions[$0] }
        lock.unlock()
        guard let r, let a = r.array, address - r.base + Int64(count) <= Int64(r.length) else {
            throw VMFailure(message: "acesso a memória nativa inválida 0x\(String(address, radix: 16)) (+\(count))")
        }
        return (a, Int(address - r.base))
    }

    func read(_ vm: VM, _ address: Int64, _ count: Int) throws -> [UInt8] {
        guard count > 0 else { return [] }
        let (a, off) = try resolve(vm, address, count)
        return (0..<count).map { UInt8(truncatingIfNeeded: a.prims[off + $0]) }
    }

    func write(_ vm: VM, _ address: Int64, _ bytes: [UInt8]) throws {
        guard !bytes.isEmpty else { return }
        let (a, off) = try resolve(vm, address, bytes.count)
        for (i, b) in bytes.enumerated() { a.prims[off + i] = Int64(Int8(bitPattern: b)) }
    }

    /// A NUL-terminated C string written to new memory (strerror and friends).
    func cString(_ vm: VM, _ s: String) throws -> Int64 {
        let bytes = Array(s.utf8) + [0]
        let p = try malloc(vm, bytes.count)
        try write(vm, p, bytes)
        return p
    }

    func readCString(_ vm: VM, _ address: Int64) throws -> String {
        let (a, off) = try resolve(vm, address, 1)
        var out: [UInt8] = []
        var i = off
        while i < a.length, a.prims[i] != 0 { out.append(UInt8(truncatingIfNeeded: a.prims[i])); i += 1 }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: natives (libcore.io.Memory, VMRuntime.addressOf)

    /// Element size of a primitive array class ("[I" → 4).
    static func elementSize(_ a: JArray) -> Int {
        switch a.cls.name { case "[J", "[D": return 8; case "[I", "[F": return 4; case "[S", "[C": return 2; default: return 1 }
    }
    /// A primitive array's contents as little-endian bytes (floats by bit pattern, as prims already hold).
    static func bytes(of a: JArray, _ from: Int, _ count: Int) -> [UInt8] {
        let size = elementSize(a)
        var out: [UInt8] = []; out.reserveCapacity(count * size)
        for i in from..<from + count {
            let v = UInt64(bitPattern: a.prims[i])
            for k in 0..<size { out.append(UInt8(truncatingIfNeeded: v >> (8 * k))) }
        }
        return out
    }
    static func store(_ bytes: [UInt8], into a: JArray, at from: Int) {
        let size = elementSize(a)
        for i in 0..<bytes.count / size {
            var v: UInt64 = 0
            for k in 0..<size { v |= UInt64(bytes[i * size + k]) << (8 * k) }
            // sign-extend to the element width, as the interpreter keeps them
            let shift = UInt64(64 - 8 * size)
            a.prims[from + i] = a.cls.name == "[C" ? Int64(v) : Int64(bitPattern: v << shift) >> Int64(shift)
        }
    }
    static func swapped(_ bytes: [UInt8], _ size: Int) -> [UInt8] {
        guard size > 1 else { return bytes }
        var out = bytes
        for i in stride(from: 0, to: bytes.count - size + 1, by: size) { out[i..<i + size] = ArraySlice(bytes[i..<i + size].reversed()) }
        return out
    }

    static func natives() -> [String: NativeMethods.Impl] {
        let M = "Llibcore/io/Memory;.", heap = NativeHeap.shared
        func le(_ b: [UInt8]) -> Int64 { b.enumerated().reduce(Int64(0)) { $0 | Int64($1.element) << (8 * Int64($1.offset)) } }
        func leBytes(_ v: Int64, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
        func signed(_ v: Int64, _ n: Int) -> Int64 { let s = Int64(64 - 8 * n); return (v << s) >> s }
        var t: [String: NativeMethods.Impl] = [
            "Ldalvik/system/VMRuntime;.addressOf(Ljava/lang/Object;)J": { vm, a in
                guard let arr = a[1].obj as? JArray else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "not an array") }
                return .j(heap.address(of: arr))
            },
            M + "peekByte(J)B": { vm, a in .i(Int32(Int8(bitPattern: try heap.read(vm, a[0].long, 1)[0]))) },
            M + "pokeByte(JB)V": { vm, a in try heap.write(vm, a[0].long, [UInt8(truncatingIfNeeded: a[1].int)]); return .void },
            M + "peekShortNative(J)S": { vm, a in .i(Int32(signed(le(try heap.read(vm, a[0].long, 2)), 2))) },
            M + "peekIntNative(J)I": { vm, a in .i(Int32(truncatingIfNeeded: le(try heap.read(vm, a[0].long, 4)))) },
            M + "peekLongNative(J)J": { vm, a in .j(le(try heap.read(vm, a[0].long, 8))) },
            M + "pokeShortNative(JS)V": { vm, a in try heap.write(vm, a[0].long, leBytes(Int64(a[1].int), 2)); return .void },
            M + "pokeIntNative(JI)V": { vm, a in try heap.write(vm, a[0].long, leBytes(Int64(a[1].int), 4)); return .void },
            M + "pokeLongNative(JJ)V": { vm, a in try heap.write(vm, a[0].long, leBytes(a[1].long, 8)); return .void },
            M + "peekByteArray(J[BII)V": { vm, a in
                let dst = a[1].obj as! JArray, n = Int(a[3].int)
                store(try heap.read(vm, a[0].long, n), into: dst, at: Int(a[2].int)); return .void
            },
            M + "pokeByteArray(J[BII)V": { vm, a in
                try heap.write(vm, a[0].long, bytes(of: a[1].obj as! JArray, Int(a[2].int), Int(a[3].int))); return .void
            },
            M + "memmove(Ljava/lang/Object;ILjava/lang/Object;IJ)V": { _, a in
                // offsets and count are in bytes over primitive arrays
                guard let dst = a[0].obj as? JArray, let src = a[2].obj as? JArray else { return .void }
                let ds = elementSize(dst), ss = elementSize(src), n = Int(a[4].long)
                let all = bytes(of: src, 0, src.length)
                let slice = Array(all[Int(a[3].int)..<Int(a[3].int) + n])
                var target = bytes(of: dst, 0, dst.length)
                target.replaceSubrange(Int(a[1].int)..<Int(a[1].int) + n, with: slice)
                _ = ss; _ = ds
                store(target, into: dst, at: 0)
                return .void
            },
            // Object dst, int dstOffset(bytes), int byteCount, byte[] src, int srcOffset, int sizeofElements, boolean swap
            M + "unsafeBulkGet(Ljava/lang/Object;II[BIIZ)V": { _, a in
                guard let dst = a[0].obj as? JArray, let src = a[3].obj as? JArray else { return .void }
                let n = Int(a[2].int), size = Int(a[5].int)
                var b = bytes(of: src, Int(a[4].int), n)
                if a[6].bool { b = swapped(b, size) }
                var target = bytes(of: dst, 0, dst.length)
                target.replaceSubrange(Int(a[1].int)..<Int(a[1].int) + n, with: b)
                store(target, into: dst, at: 0)
                return .void
            },
            // byte[] dst, int dstOffset, int byteCount, Object src, int srcOffset(bytes), int sizeofElements, boolean swap
            M + "unsafeBulkPut([BIILjava/lang/Object;IIZ)V": { _, a in
                guard let dst = a[0].obj as? JArray, let src = a[3].obj as? JArray else { return .void }
                let n = Int(a[2].int), size = Int(a[5].int)
                var b = Array(bytes(of: src, 0, src.length)[Int(a[4].int)..<Int(a[4].int) + n])
                if a[6].bool { b = swapped(b, size) }
                store(b, into: dst, at: Int(a[1].int))
                return .void
            },
        ]
        // peek/poke of typed arrays: count elements, optional byte swap
        for (name, size) in [("Char", 2), ("Short", 2), ("Int", 4), ("Float", 4), ("Long", 8), ("Double", 8)] {
            let arr = "[" + ["Char": "C", "Short": "S", "Int": "I", "Float": "F", "Long": "J", "Double": "D"][name]!
            t[M + "peek\(name)Array(J\(arr)IIZ)V"] = { vm, a in
                let dst = a[1].obj as! JArray, n = Int(a[3].int)
                var b = try heap.read(vm, a[0].long, n * size)
                if a[4].bool { b = swapped(b, size) }
                store(b, into: dst, at: Int(a[2].int)); return .void
            }
            t[M + "poke\(name)Array(J\(arr)IIZ)V"] = { vm, a in
                var b = bytes(of: a[1].obj as! JArray, Int(a[2].int), Int(a[3].int))
                if a[4].bool { b = swapped(b, size) }
                try heap.write(vm, a[0].long, b); return .void
            }
        }
        return t
    }
}
