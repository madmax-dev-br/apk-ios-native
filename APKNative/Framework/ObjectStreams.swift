import Foundation

/// java.io.ObjectOutputStream / ObjectInputStream for the data libraries keep with them (WorkManager's Data, small
/// caches): the DataOutput primitives as Java writes them, and writeObject / readObject for null, String, the boxed
/// primitives and arrays of those. The object encoding is this runtime's own (both ends are here); other objects
/// throw NotSerializableException, as a class without Serializable would.
enum ObjectStreams {
    static let OOS = "Ljava/io/ObjectOutputStream;", OIS = "Ljava/io/ObjectInputStream;"
    final class Stream: PropBag { var props: [String: Value] = [:]; var target: JObject? }

    private enum Tag: UInt8 { case null = 0, string, int, long, bool, byte, short, char, float, double, objects, prims }

    static func register(_ fw: Framework) {
        output(fw)
        input(fw)
    }

    private static func st(_ v: Value) -> Stream? { v.obj?.peer as? Stream }

    // MARK: output

    private static func emit(_ vm: VM, _ s: Value, _ bytes: [UInt8]) throws {
        guard let out = st(s)?.target, !bytes.isEmpty else { return }
        let arr = try vm.newArray("[B", bytes.count)
        for (i, b) in bytes.enumerated() { arr.prims[i] = Int64(Int8(bitPattern: b)) }
        _ = try vm.callVirtual(out, "write", "([BII)V", [.ref(arr), .i(0), .i(Int32(bytes.count))])
    }
    private static func be(_ v: Int64, _ n: Int) -> [UInt8] { (0..<n).reversed().map { UInt8(truncatingIfNeeded: v >> (8 * Int64($0))) } }
    private static func utf(_ s: String) -> [UInt8] {
        // modified UTF-8, as DataOutputStream.writeUTF
        var b: [UInt8] = []
        for u in s.utf16 {
            switch u {
            case 1...0x7f: b.append(UInt8(u))
            case 0, 0x80...0x7ff: b += [UInt8(0xc0 | (u >> 6)), UInt8(0x80 | (u & 0x3f))]
            default: b += [UInt8(0xe0 | (u >> 12)), UInt8(0x80 | ((u >> 6) & 0x3f)), UInt8(0x80 | (u & 0x3f))]
            }
        }
        return be(Int64(b.count), 2) + b
    }

    private static func encode(_ vm: VM, _ o: JObject?) throws -> [UInt8] {
        guard let o else { return [Tag.null.rawValue] }
        func bits(_ o: JObject) -> Int64 { o.prims.first ?? 0 }
        switch o.cls.name {
        case "Ljava/lang/String;":
            let b = Array((vm.str(.ref(o)) ?? "").utf8)
            return [Tag.string.rawValue] + be(Int64(b.count), 4) + b
        case "Ljava/lang/Integer;": return [Tag.int.rawValue] + be(bits(o), 4)
        case "Ljava/lang/Long;": return [Tag.long.rawValue] + be(bits(o), 8)
        case "Ljava/lang/Boolean;": return [Tag.bool.rawValue, bits(o) != 0 ? 1 : 0]
        case "Ljava/lang/Byte;": return [Tag.byte.rawValue] + be(bits(o), 1)
        case "Ljava/lang/Short;": return [Tag.short.rawValue] + be(bits(o), 2)
        case "Ljava/lang/Character;": return [Tag.char.rawValue] + be(bits(o), 2)
        case "Ljava/lang/Float;": return [Tag.float.rawValue] + be(bits(o), 4)
        case "Ljava/lang/Double;": return [Tag.double.rawValue] + be(bits(o), 8)
        default: break
        }
        if let a = o as? JArray {
            let name = a.cls.name
            if name.count == 2 {   // [I, [J, [Z ...
                let t = name.last!, size = ["B": 1, "Z": 1, "S": 2, "C": 2, "I": 4, "F": 4, "J": 8, "D": 8][String(t)] ?? 8
                var b: [UInt8] = [Tag.prims.rawValue, UInt8(ascii: t.unicodeScalars.first!)] + be(Int64(a.length), 4)
                for v in a.prims { b += be(v, size) }
                return b
            }
            var b: [UInt8] = [Tag.objects.rawValue] + utf(name) + be(Int64(a.length), 4)
            for e in a.refs { b += try encode(vm, e) }
            return b
        }
        throw try vm.javaException("Ljava/io/NotSerializableException;", o.cls.javaName)
    }

    private static func output(_ fw: Framework) {
        fw.define(OOS, "Ljava/io/OutputStream;", interfaces: ["Ljava/io/ObjectOutput;", "Ljava/io/DataOutput;"]) { d in
            d.peer = { Stream() }
            d.m("<init>(Ljava/io/OutputStream;)V") { vm, a in
                st(a[0])?.target = a[1].obj
                try emit(vm, a[0], [0xac, 0xed, 0x00, 0x05])   // STREAM_MAGIC, STREAM_VERSION
                return .void
            }
            d.m("write(I)V") { vm, a in try emit(vm, a[0], [UInt8(truncatingIfNeeded: a[1].int)]); return .void }
            d.m("write([B)V") { vm, a in
                guard let arr = a[1].obj as? JArray else { return .void }
                try emit(vm, a[0], arr.prims.map { UInt8(truncatingIfNeeded: $0) }); return .void
            }
            d.m("write([BII)V") { vm, a in
                guard let arr = a[1].obj as? JArray else { return .void }
                let o = Int(a[2].int), n = Int(a[3].int)
                try emit(vm, a[0], arr.prims[o..<(o + n)].map { UInt8(truncatingIfNeeded: $0) }); return .void
            }
            d.m("writeBoolean(Z)V") { vm, a in try emit(vm, a[0], [a[1].int != 0 ? 1 : 0]); return .void }
            d.m("writeByte(I)V") { vm, a in try emit(vm, a[0], be(Int64(a[1].int), 1)); return .void }
            d.m("writeShort(I)V") { vm, a in try emit(vm, a[0], be(Int64(a[1].int), 2)); return .void }
            d.m("writeChar(I)V") { vm, a in try emit(vm, a[0], be(Int64(a[1].int), 2)); return .void }
            d.m("writeInt(I)V") { vm, a in try emit(vm, a[0], be(Int64(a[1].int), 4)); return .void }
            d.m("writeLong(J)V") { vm, a in try emit(vm, a[0], be(a[1].long, 8)); return .void }
            d.m("writeFloat(F)V") { vm, a in try emit(vm, a[0], be(Int64(a[1].float.bitPattern), 4)); return .void }
            d.m("writeDouble(D)V") { vm, a in try emit(vm, a[0], be(Int64(bitPattern: a[1].double.bitPattern), 8)); return .void }
            d.m("writeUTF(Ljava/lang/String;)V") { vm, a in try emit(vm, a[0], utf(vm.str(a[1]) ?? "")); return .void }
            d.m("writeBytes(Ljava/lang/String;)V") { vm, a in try emit(vm, a[0], (vm.str(a[1]) ?? "").utf16.map { UInt8(truncatingIfNeeded: $0) }); return .void }
            d.m("writeChars(Ljava/lang/String;)V") { vm, a in try emit(vm, a[0], (vm.str(a[1]) ?? "").utf16.flatMap { be(Int64($0), 2) }); return .void }
            d.m("writeObject(Ljava/lang/Object;)V") { vm, a in try emit(vm, a[0], try encode(vm, a[1].obj)); return .void }
            d.m("writeUnshared(Ljava/lang/Object;)V") { vm, a in try emit(vm, a[0], try encode(vm, a[1].obj)); return .void }
            d.noop("defaultWriteObject()V", "reset()V", "useProtocolVersion(I)V")
            d.m("flush()V") { vm, a in if let t = st(a[0])?.target { _ = try vm.callVirtual(t, "flush", "()V") }; return .void }
            d.m("close()V") { vm, a in if let t = st(a[0])?.target { _ = try vm.callVirtual(t, "close", "()V") }; return .void }
        }
    }

    // MARK: input

    private static func take(_ vm: VM, _ s: Value, _ n: Int) throws -> [UInt8] {
        guard let src = st(s)?.target else { throw try vm.javaException("Ljava/io/EOFException;") }
        guard n > 0 else { return [] }
        let arr = try vm.newArray("[B", n)
        var got = 0
        while got < n {
            let r = try vm.callVirtual(src, "read", "([BII)I", [.ref(arr), .i(Int32(got)), .i(Int32(n - got))]).int
            if r < 0 { throw try vm.javaException("Ljava/io/EOFException;") }
            got += Int(r)
        }
        return arr.prims.map { UInt8(truncatingIfNeeded: $0) }
    }
    private static func num(_ b: [UInt8]) -> Int64 {
        var v: Int64 = 0
        for x in b { v = v << 8 | Int64(x) }
        let s = Int64(64 - 8 * b.count)
        return b.count == 8 ? v : (v << s) >> s
    }
    private static func readUTF(_ vm: VM, _ s: Value) throws -> String {
        let n = Int(UInt16(truncatingIfNeeded: num(try take(vm, s, 2))))
        let b = try take(vm, s, n)
        var units: [UInt16] = [], i = 0
        while i < b.count {
            let c = b[i]
            if c < 0x80 { units.append(UInt16(c)); i += 1 }
            else if c & 0xe0 == 0xc0, i + 1 < b.count { units.append(UInt16(c & 0x1f) << 6 | UInt16(b[i + 1] & 0x3f)); i += 2 }
            else if i + 2 < b.count { units.append(UInt16(c & 0x0f) << 12 | UInt16(b[i + 1] & 0x3f) << 6 | UInt16(b[i + 2] & 0x3f)); i += 3 }
            else { break }
        }
        return String(decoding: units, as: UTF16.self)
    }

    private static func decode(_ vm: VM, _ s: Value) throws -> JObject? {
        guard let tag = Tag(rawValue: try take(vm, s, 1)[0]) else {
            throw try vm.javaException("Ljava/io/StreamCorruptedException;", "invalid type code")
        }
        func box(_ v: Value, _ t: String) throws -> JObject? { try Reflection.box(vm, v, t) }
        switch tag {
        case .null: return nil
        case .string:
            let n = Int(num(try take(vm, s, 4)))
            return vm.string(String(decoding: try take(vm, s, n), as: UTF8.self))
        case .int: return try box(.i(Int32(num(try take(vm, s, 4)))), "I")
        case .long: return try box(.j(num(try take(vm, s, 8))), "J")
        case .bool: return try box(.z(try take(vm, s, 1)[0] != 0), "Z")
        case .byte: return try box(.i(Int32(num(try take(vm, s, 1)))), "B")
        case .short: return try box(.i(Int32(num(try take(vm, s, 2)))), "S")
        case .char: return try box(.i(Int32(num(try take(vm, s, 2)) & 0xffff)), "C")
        case .float: return try box(.f(Float(bitPattern: UInt32(truncatingIfNeeded: num(try take(vm, s, 4))))), "F")
        case .double: return try box(.d(Double(bitPattern: UInt64(bitPattern: num(try take(vm, s, 8))))), "D")
        case .prims:
            let t = Character(UnicodeScalar(try take(vm, s, 1)[0]))
            let n = Int(num(try take(vm, s, 4)))
            let size = ["B": 1, "Z": 1, "S": 2, "C": 2, "I": 4, "F": 4, "J": 8, "D": 8][String(t)] ?? 8
            let arr = try vm.newArray("[\(t)", n)
            for i in 0..<n {
                let v = num(try take(vm, s, size))
                arr.prims[i] = t == "C" ? v & 0xffff : t == "F" ? v & 0xffff_ffff : v
            }
            return arr
        case .objects:
            let name = try readUTF(vm, s)
            let n = Int(num(try take(vm, s, 4)))
            let arr = try vm.newArray(name, n)
            for i in 0..<n { arr.refs[i] = try decode(vm, s) }
            return arr
        }
    }

    private static func input(_ fw: Framework) {
        fw.define(OIS, "Ljava/io/InputStream;", interfaces: ["Ljava/io/ObjectInput;", "Ljava/io/DataInput;"]) { d in
            d.peer = { Stream() }
            d.m("<init>(Ljava/io/InputStream;)V") { vm, a in
                st(a[0])?.target = a[1].obj
                let h = try take(vm, a[0], 4)
                guard h == [0xac, 0xed, 0x00, 0x05] else { throw try vm.javaException("Ljava/io/StreamCorruptedException;", "invalid stream header") }
                return .void
            }
            d.m("read()I") { vm, a in
                guard let src = st(a[0])?.target else { return .i(-1) }
                return try vm.callVirtual(src, "read", "()I")
            }
            d.m("read([BII)I") { vm, a in
                guard let src = st(a[0])?.target else { return .i(-1) }
                return try vm.callVirtual(src, "read", "([BII)I", [a[1], a[2], a[3]])
            }
            d.m("available()I") { vm, a in
                guard let src = st(a[0])?.target else { return .i(0) }
                return try vm.callVirtual(src, "available", "()I")
            }
            d.m("readFully([B)V") { vm, a in
                guard let arr = a[1].obj as? JArray else { return .void }
                for (i, b) in try take(vm, a[0], arr.length).enumerated() { arr.prims[i] = Int64(Int8(bitPattern: b)) }
                return .void
            }
            d.m("readFully([BII)V") { vm, a in
                guard let arr = a[1].obj as? JArray else { return .void }
                for (i, b) in try take(vm, a[0], Int(a[3].int)).enumerated() { arr.prims[Int(a[2].int) + i] = Int64(Int8(bitPattern: b)) }
                return .void
            }
            d.m("readBoolean()Z") { vm, a in .z(try take(vm, a[0], 1)[0] != 0) }
            d.m("readByte()B") { vm, a in .i(Int32(num(try take(vm, a[0], 1)))) }
            d.m("readUnsignedByte()I") { vm, a in .i(Int32(try take(vm, a[0], 1)[0])) }
            d.m("readShort()S") { vm, a in .i(Int32(num(try take(vm, a[0], 2)))) }
            d.m("readUnsignedShort()I") { vm, a in .i(Int32(num(try take(vm, a[0], 2)) & 0xffff)) }
            d.m("readChar()C") { vm, a in .i(Int32(num(try take(vm, a[0], 2)) & 0xffff)) }
            d.m("readInt()I") { vm, a in .i(Int32(num(try take(vm, a[0], 4)))) }
            d.m("readLong()J") { vm, a in .j(num(try take(vm, a[0], 8))) }
            d.m("readFloat()F") { vm, a in .f(Float(bitPattern: UInt32(truncatingIfNeeded: num(try take(vm, a[0], 4))))) }
            d.m("readDouble()D") { vm, a in .d(Double(bitPattern: UInt64(bitPattern: num(try take(vm, a[0], 8))))) }
            d.m("readUTF()Ljava/lang/String;") { vm, a in vm.jstr(try readUTF(vm, a[0])) }
            d.m("readObject()Ljava/lang/Object;") { vm, a in .ref(try decode(vm, a[0])) }
            d.m("readUnshared()Ljava/lang/Object;") { vm, a in .ref(try decode(vm, a[0])) }
            d.noop("defaultReadObject()V")
            d.m("close()V") { vm, a in if let t = st(a[0])?.target { _ = try vm.callVirtual(t, "close", "()V") }; return .void }
        }
    }
}
