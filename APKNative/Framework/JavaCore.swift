import Foundation

/// The JVM-internal primitives the OpenJDK / libcore bytecode is built on: jdk.internal.misc.Unsafe and
/// sun.misc.Unsafe (field and array access by "offset", compare-and-set, fences, park/unpark).
///
/// Offsets: an instance field's offset is its slot in the object's slot arrays; an array element's offset is its
/// index (arrayBaseOffset 0, arrayIndexScale 1). Whether a slot is a primitive or a reference comes from the
/// operation itself (getInt vs getReference), as in the JVM. Static fields: staticFieldBase is the Class object and
/// the offset is the static slot.
enum JavaCore {
    static func register(_ fw: Framework) {
        for name in ["Ljdk/internal/misc/Unsafe;", "Lsun/misc/Unsafe;"] { unsafe(fw, name) }
        secureRandom(fw)
        locale(fw)
        // ArraysSupport compares arrays a long at a time through Unsafe byte offsets; here offsets are indexes, so the
        // "vector" step reports nothing compared (~length) and the caller's element loop does all of it.
        // Enum: the JDK class; valueOf goes through Class.getEnumConstants instead of the JVM's constant directory.
        fw.overlay("Ljava/lang/Enum;") { d in
            d.s("valueOf(Ljava/lang/Class;Ljava/lang/String;)Ljava/lang/Enum;") { vm, a in
                guard let c = a[0].obj, let name = vm.str(a[1]) else { throw try vm.npe("Enum.valueOf") }
                if let all = try vm.callVirtual(c, "getEnumConstants", "()[Ljava/lang/Object;").obj as? JArray {
                    for e in all.refs { if let e, vm.str(.ref(e.refField("name"))) == name { return .ref(e) } }
                }
                let cname = (c.peer as? JClass)?.javaName ?? "?"
                throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "No enum constant \(cname).\(name)")
            }
        }
        fw.overlay("Ljdk/internal/util/ArraysSupport;") { d in
            d.s("vectorizedMismatch(Ljava/lang/Object;JLjava/lang/Object;JII)I") { _, a in .i(~a[4].int) }
        }
    }

    // MARK: SecureRandom without JCA providers (like apk-web): bytes come from SecRandomCopyBytes

    private static func randomBytes(_ n: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: max(0, n))
        if n > 0 { _ = SecRandomCopyBytes(kSecRandomDefault, n, &b) }
        return b
    }

    private static func secureRandom(_ fw: Framework) {
        let name = "Ljava/security/SecureRandom;"
        /// java.util.Random(long) for the superclass state; SecureRandom.setSeed is a no-op below, as with the system PRNG.
        func initRandom(_ vm: VM, _ o: JObject) throws {
            let r = try vm.cls("Ljava/util/Random;")
            guard let m = r.methods["<init>(J)V"] else { throw VMFailure.unimplemented("java.util.Random.<init>(J)") }
            _ = try vm.invoke(m, [.ref(o), .j(0)])
        }
        func make(_ vm: VM) throws -> Value {
            let o = try vm.new(name); try initRandom(vm, o); return .ref(o)
        }
        fw.overlay(name) { d in
            d.m("<init>()V") { vm, a in try initRandom(vm, a[0].obj!); return .void }
            d.m("<init>([B)V") { vm, a in try initRandom(vm, a[0].obj!); return .void }
            d.s("getInstance(Ljava/lang/String;)Ljava/security/SecureRandom;") { vm, _ in try make(vm) }
            d.s("getInstance(Ljava/lang/String;Ljava/lang/String;)Ljava/security/SecureRandom;") { vm, _ in try make(vm) }
            d.s("getInstance(Ljava/lang/String;Ljava/security/Provider;)Ljava/security/SecureRandom;") { vm, _ in try make(vm) }
            d.s("getInstanceStrong()Ljava/security/SecureRandom;") { vm, _ in try make(vm) }
            d.m("getAlgorithm()Ljava/lang/String;") { vm, _ in vm.jstr("SHA1PRNG") }
            d.m("getProvider()Ljava/security/Provider;") { _, _ in .null }
            d.m("setSeed(J)V") { _, _ in .void }
            d.m("setSeed([B)V") { _, _ in .void }
            d.m("nextBytes([B)V") { vm, a in
                guard let arr = a[1].obj as? JArray else { throw try vm.npe("nextBytes(null)") }
                let b = randomBytes(arr.length)
                for i in 0..<arr.length { arr.prims[i] = Int64(Int8(bitPattern: b[i])) }
                return .void
            }
            d.m("next(I)I") { _, a in
                let bits = Int(a[1].int)
                let b = randomBytes(4)
                let v = UInt32(b[0]) << 24 | UInt32(b[1]) << 16 | UInt32(b[2]) << 8 | UInt32(b[3])
                return .i(Int32(bitPattern: bits >= 32 ? v : v >> UInt32(32 - bits)))
            }
            let seed: NativeFn = { vm, a in
                let n = Int(a.last!.int)
                let arr = try vm.newArray("[B", n)
                for (i, x) in randomBytes(n).enumerated() { arr.prims[i] = Int64(Int8(bitPattern: x)) }
                return .ref(arr)
            }
            d.m("generateSeed(I)[B", seed)
            d.s("getSeed(I)[B", seed)
        }
    }

    // MARK: Locale: the JDK class, with the default taken from iOS instead of system properties

    private static func locale(_ fw: Framework) {
        func make(_ vm: VM) throws -> Value {
            let cur = Foundation.Locale.current
            let lang = cur.language.languageCode?.identifier ?? "en"
            let region = cur.region?.identifier ?? "US"
            let c = try vm.cls("Ljava/util/Locale;")
            guard let m = c.methods["<init>(Ljava/lang/String;Ljava/lang/String;)V"] else { throw VMFailure.unimplemented("Locale.<init>(String,String)") }
            let o = try vm.new(c)
            _ = try vm.invoke(m, [.ref(o), vm.jstr(lang), vm.jstr(region)])
            return .ref(o)
        }
        fw.overlay("Ljava/util/Locale;") { d in
            d.s("initDefault()Ljava/util/Locale;") { vm, _ in try make(vm) }
            d.s("initDefault(Ljava/util/Locale$Category;)Ljava/util/Locale;") { vm, _ in try make(vm) }
        }
    }

    // MARK: memory access by offset

    private static func target(_ vm: VM, _ v: Value) throws -> JObject {
        guard let o = v.obj else { throw try vm.npe("Unsafe on null") }
        return o
    }
    /// Static access: the base is a Class object whose peer is the JClass.
    private static func staticClass(_ o: JObject) -> JClass? {
        o.cls.name == "Ljava/lang/Class;" ? o.peer as? JClass : nil
    }
    static func getPrim(_ o: JObject, _ off: Int64) -> Int64 {
        if let c = staticClass(o), !(o is JArray), Int(off) >= 0x4000_0000 { return c.staticPrims[Int(off) - 0x4000_0000] }
        return o.prims[Int(off)]
    }
    static func putPrim(_ o: JObject, _ off: Int64, _ v: Int64) {
        if let c = staticClass(o), !(o is JArray), Int(off) >= 0x4000_0000 { c.staticPrims[Int(off) - 0x4000_0000] = v; return }
        o.prims[Int(off)] = v
    }
    /// byte[] read as wider values (protobuf's byte writes on Android are read-modify-write of aligned ints):
    /// offsets are byte indexes, so an int at offset k is the little-endian bytes k..k+3.
    static func byteArray(_ o: JObject) -> JArray? {
        guard let a = o as? JArray, a.cls.name == "[B" else { return nil }
        return a
    }
    static func bytesLE(_ a: JArray, _ off: Int64, _ n: Int) -> Int64 {
        var v: Int64 = 0
        for i in 0..<n where Int(off) + i < a.prims.count { v |= (a.prims[Int(off) + i] & 0xff) << (8 * Int64(i)) }
        return n == 4 ? Int64(Int32(truncatingIfNeeded: v)) : v
    }
    static func putBytesLE(_ a: JArray, _ off: Int64, _ v: Int64, _ n: Int) {
        for i in 0..<n where Int(off) + i < a.prims.count { a.prims[Int(off) + i] = Int64(Int8(truncatingIfNeeded: v >> (8 * Int64(i)))) }
    }
    static func getRef(_ o: JObject, _ off: Int64) -> JObject? {
        if let c = staticClass(o), !(o is JArray), Int(off) >= 0x4000_0000 { return c.staticRefs[Int(off) - 0x4000_0000] }
        return o.refs[Int(off)]
    }
    static func putRef(_ o: JObject, _ off: Int64, _ v: JObject?) {
        if let c = staticClass(o), !(o is JArray), Int(off) >= 0x4000_0000 { c.staticRefs[Int(off) - 0x4000_0000] = v; return }
        o.refs[Int(off)] = v
    }

    private static func unsafe(_ fw: Framework, _ name: String) {
        fw.define(name) { d in
            d.statics = [("theUnsafe", name), ("INSTANCE", name), ("ARRAY_BYTE_BASE_OFFSET", "I"), ("ARRAY_INT_BASE_OFFSET", "I"),
                         ("ARRAY_LONG_BASE_OFFSET", "I"), ("ARRAY_OBJECT_BASE_OFFSET", "I"), ("ARRAY_BYTE_INDEX_SCALE", "I"),
                         ("ARRAY_INT_INDEX_SCALE", "I"), ("ARRAY_LONG_INDEX_SCALE", "I"), ("ARRAY_OBJECT_INDEX_SCALE", "I"),
                         ("ADDRESS_SIZE", "I")] + ["BOOLEAN", "SHORT", "CHAR", "FLOAT", "DOUBLE"].map { ("ARRAY_\($0)_BASE_OFFSET", "I") }
                         + ["BOOLEAN", "SHORT", "CHAR", "FLOAT", "DOUBLE"].map { ("ARRAY_\($0)_INDEX_SCALE", "I") }
            d.staticInit = { vm, c in
                let u = JObject(cls: c)
                c.staticRefs[0] = u; c.staticRefs[1] = u
                for k in 6...9 { c.staticPrims[k] = 1 }   // index scales: offsets are element indices
                c.staticPrims[10] = 8
                for k in 16...20 { c.staticPrims[k] = 1 }
            }
            let get: NativeFn = { vm, _ in .ref(try vm.cls(name).staticRefs[0]) }
            d.s("getUnsafe()L\(name.dropFirst())", get)

            d.m("objectFieldOffset(Ljava/lang/Class;Ljava/lang/String;)J") { vm, a in
                guard let c = a[1].obj?.peer as? JClass, let n = vm.str(a[2]) else { throw try vm.npe("objectFieldOffset") }
                guard let f = c.instanceField(n) else { throw try vm.javaException("Ljava/lang/InternalError;", n) }
                return .j(Int64(f.slot))
            }
            d.m("objectFieldOffset(Ljava/lang/reflect/Field;)J") { vm, a in
                guard let f = a[1].obj, let c = f.refField("declaringClass")?.peer as? JClass, let n = (f.refField("name") as? JString)?.value,
                      let fd = c.instanceField(n) else { throw VMFailure.unimplemented("Unsafe.objectFieldOffset(Field) sem java.lang.reflect.Field") }
                return .j(Int64(fd.slot))
            }
            d.m("staticFieldOffset(Ljava/lang/reflect/Field;)J") { vm, a in
                guard let f = a[1].obj, let c = f.refField("declaringClass")?.peer as? JClass, let n = (f.refField("name") as? JString)?.value,
                      let (_, fd) = c.staticField(n) else { throw VMFailure.unimplemented("Unsafe.staticFieldOffset(Field)") }
                return .j(Int64(0x4000_0000 + fd.slot))
            }
            d.m("staticFieldBase(Ljava/lang/reflect/Field;)Ljava/lang/Object;") { vm, a in
                guard let f = a[1].obj, let cobj = f.refField("declaringClass") else { throw VMFailure.unimplemented("Unsafe.staticFieldBase(Field)") }
                if let c = cobj.peer as? JClass { try vm.ensureInit(c) }
                return .ref(cobj)
            }
            d.m("arrayBaseOffset(Ljava/lang/Class;)I") { _, _ in .i(0) }
            d.m("arrayIndexScale(Ljava/lang/Class;)I") { _, _ in .i(1) }
            d.m("addressSize()I") { _, _ in .i(8) }
            d.m("pageSize()I") { _, _ in .i(16384) }
            d.m("isBigEndian()Z") { _, _ in .z(false) }
            d.m("unalignedAccess()Z") { _, _ in .z(false) }
            for f in ["loadFence", "storeFence", "fullFence", "storeStoreFence", "loadLoadFence"] { d.m("\(f)()V") { _, _ in .void } }

            // plain / volatile / acquire / release / opaque accessors: one memory model under the VM lock
            for mode in ["", "Volatile", "Acquire", "Opaque"] {
                d.m("getInt\(mode)(Ljava/lang/Object;J)I") { vm, a in
                    let o = try target(vm, a[1])
                    if let b = byteArray(o) { return .i(Int32(truncatingIfNeeded: bytesLE(b, a[2].long, 4))) }
                    return .i(Int32(truncatingIfNeeded: getPrim(o, a[2].long)))
                }
                d.m("getLong\(mode)(Ljava/lang/Object;J)J") { vm, a in
                    let o = try target(vm, a[1])
                    if let b = byteArray(o) { return .j(bytesLE(b, a[2].long, 8)) }
                    return .j(getPrim(o, a[2].long))
                }
                d.m("getBoolean\(mode)(Ljava/lang/Object;J)Z") { vm, a in .i(Int32(truncatingIfNeeded: getPrim(try target(vm, a[1]), a[2].long))) }
                d.m("getByte\(mode)(Ljava/lang/Object;J)B") { vm, a in .i(Int32(Int8(truncatingIfNeeded: getPrim(try target(vm, a[1]), a[2].long)))) }
                d.m("getReference\(mode)(Ljava/lang/Object;J)Ljava/lang/Object;") { vm, a in .ref(getRef(try target(vm, a[1]), a[2].long)) }
                d.m("getObject\(mode)(Ljava/lang/Object;J)Ljava/lang/Object;") { vm, a in .ref(getRef(try target(vm, a[1]), a[2].long)) }
            }
            for mode in ["", "Volatile", "Release", "Opaque", "Ordered"] {
                d.m("putInt\(mode)(Ljava/lang/Object;JI)V") { vm, a in
                    let o = try target(vm, a[1])
                    if let b = byteArray(o) { putBytesLE(b, a[2].long, Int64(a[3].int), 4) } else { putPrim(o, a[2].long, Int64(a[3].int)) }
                    return .void
                }
                d.m("putLong\(mode)(Ljava/lang/Object;JJ)V") { vm, a in
                    let o = try target(vm, a[1])
                    if let b = byteArray(o) { putBytesLE(b, a[2].long, a[3].long, 8) } else { putPrim(o, a[2].long, a[3].long) }
                    return .void
                }
                d.m("putBoolean\(mode)(Ljava/lang/Object;JZ)V") { vm, a in putPrim(try target(vm, a[1]), a[2].long, Int64(a[3].int)); return .void }
                d.m("putByte\(mode)(Ljava/lang/Object;JB)V") { vm, a in putPrim(try target(vm, a[1]), a[2].long, Int64(a[3].int)); return .void }
                d.m("putReference\(mode)(Ljava/lang/Object;JLjava/lang/Object;)V") { vm, a in putRef(try target(vm, a[1]), a[2].long, a[3].obj); return .void }
                d.m("putObject\(mode)(Ljava/lang/Object;JLjava/lang/Object;)V") { vm, a in putRef(try target(vm, a[1]), a[2].long, a[3].obj); return .void }
            }
            for cas in ["compareAndSet", "weakCompareAndSet", "weakCompareAndSetPlain", "weakCompareAndSetAcquire", "weakCompareAndSetRelease",
                        "compareAndSwap"] {
                d.m("\(cas)Int(Ljava/lang/Object;JII)Z") { vm, a in
                    let o = try target(vm, a[1]), off = a[2].long
                    guard Int32(truncatingIfNeeded: getPrim(o, off)) == a[3].int else { return .z(false) }
                    putPrim(o, off, Int64(a[4].int)); return .z(true)
                }
                d.m("\(cas)Long(Ljava/lang/Object;JJJ)Z") { vm, a in
                    let o = try target(vm, a[1]), off = a[2].long
                    guard getPrim(o, off) == a[3].long else { return .z(false) }
                    putPrim(o, off, a[4].long); return .z(true)
                }
                for kind in ["Reference", "Object"] {
                    d.m("\(cas)\(kind)(Ljava/lang/Object;JLjava/lang/Object;Ljava/lang/Object;)Z") { vm, a in
                        let o = try target(vm, a[1]), off = a[2].long
                        guard getRef(o, off) === a[3].obj else { return .z(false) }
                        putRef(o, off, a[4].obj); return .z(true)
                    }
                }
            }
            for exch in ["compareAndExchange", "compareAndExchangeAcquire", "compareAndExchangeRelease"] {
                d.m("\(exch)Int(Ljava/lang/Object;JII)I") { vm, a in
                    let o = try target(vm, a[1]), off = a[2].long
                    let old = Int32(truncatingIfNeeded: getPrim(o, off))
                    if old == a[3].int { putPrim(o, off, Int64(a[4].int)) }
                    return .i(old)
                }
                d.m("\(exch)Long(Ljava/lang/Object;JJJ)J") { vm, a in
                    let o = try target(vm, a[1]), off = a[2].long
                    let old = getPrim(o, off)
                    if old == a[3].long { putPrim(o, off, a[4].long) }
                    return .j(old)
                }
                d.m("\(exch)Reference(Ljava/lang/Object;JLjava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;") { vm, a in
                    let o = try target(vm, a[1]), off = a[2].long
                    let old = getRef(o, off)
                    if old === a[3].obj { putRef(o, off, a[4].obj) }
                    return .ref(old)
                }
            }
            for mode in ["", "Acquire", "Release"] {
                for (op, fn) in [("And", { (x: Int64, y: Int64) in x & y }), ("Or", { $0 | $1 }), ("Xor", { $0 ^ $1 })] as [(String, (Int64, Int64) -> Int64)] {
                    d.m("getAndBitwise\(op)Int\(mode)(Ljava/lang/Object;JI)I") { vm, a in
                        let o = try target(vm, a[1]), off = a[2].long
                        let old = Int32(truncatingIfNeeded: getPrim(o, off))
                        putPrim(o, off, Int64(Int32(truncatingIfNeeded: fn(Int64(old), Int64(a[3].int))))); return .i(old)
                    }
                    d.m("getAndBitwise\(op)Long\(mode)(Ljava/lang/Object;JJ)J") { vm, a in
                        let o = try target(vm, a[1]), off = a[2].long
                        let old = getPrim(o, off)
                        putPrim(o, off, fn(old, a[3].long)); return .j(old)
                    }
                    d.m("getAndBitwise\(op)Boolean\(mode)(Ljava/lang/Object;JZ)Z") { vm, a in
                        let o = try target(vm, a[1]), off = a[2].long
                        let old = getPrim(o, off)
                        putPrim(o, off, fn(old, Int64(a[3].int)) & 1); return .i(Int32(old & 1))
                    }
                }
                d.m("getAndAddInt\(mode)(Ljava/lang/Object;JI)I") { vm, a in
                    let o = try target(vm, a[1]), off = a[2].long
                    let old = Int32(truncatingIfNeeded: getPrim(o, off))
                    putPrim(o, off, Int64(old &+ a[3].int)); return .i(old)
                }
                d.m("getAndAddLong\(mode)(Ljava/lang/Object;JJ)J") { vm, a in
                    let o = try target(vm, a[1]), off = a[2].long
                    let old = getPrim(o, off)
                    putPrim(o, off, old &+ a[3].long); return .j(old)
                }
                d.m("getAndSetInt\(mode)(Ljava/lang/Object;JI)I") { vm, a in
                    let o = try target(vm, a[1]), off = a[2].long
                    let old = Int32(truncatingIfNeeded: getPrim(o, off))
                    putPrim(o, off, Int64(a[3].int)); return .i(old)
                }
                d.m("getAndSetLong\(mode)(Ljava/lang/Object;JJ)J") { vm, a in
                    let o = try target(vm, a[1]), off = a[2].long
                    let old = getPrim(o, off)
                    putPrim(o, off, a[3].long); return .j(old)
                }
                for kind in ["Reference", "Object"] {
                    d.m("getAndSet\(kind)\(mode)(Ljava/lang/Object;JLjava/lang/Object;)Ljava/lang/Object;") { vm, a in
                        let o = try target(vm, a[1]), off = a[2].long
                        let old = getRef(o, off)
                        putRef(o, off, a[3].obj); return .ref(old)
                    }
                }
            }
            d.m("park(ZJ)V") { vm, a in try vm.threads.park(vm, absolute: a[1].bool, time: a[2].long); return .void }
            d.m("unpark(Ljava/lang/Object;)V") { vm, a in vm.threads.unpark(a[1].obj); return .void }
            d.m("allocateInstance(Ljava/lang/Class;)Ljava/lang/Object;") { vm, a in
                guard let c = a[1].obj?.peer as? JClass else { throw try vm.npe("allocateInstance") }
                return .ref(try vm.new(c))
            }
            d.m("shouldBeInitialized(Ljava/lang/Class;)Z") { _, a in .z((a[1].obj?.peer as? JClass)?.initState != 2) }
            d.m("ensureClassInitialized(Ljava/lang/Class;)V") { vm, a in if let c = a[1].obj?.peer as? JClass { try vm.ensureInit(c) }; return .void }
        }
    }
}

extension JObject {
    /// A reference instance field by name (bridges reading another bridge's or the boot DEX's fields).
    func refField(_ name: String) -> JObject? { cls.instanceField(name).map { refs[$0.slot] } ?? nil }
}
