import Foundation

/// java.lang.invoke.VarHandle and the MethodHandles.Lookup calls that make them, for the JDK classes (atomics,
/// executors, queues) that use them instead of Unsafe.
///
/// VarHandle access methods are signature-polymorphic: DEX calls them with invoke-polymorphic, whose proto gives the
/// call site's real types. The interpreter hands those calls to `invokePolymorphic`, which works on the handle's
/// peer: an instance field, a static field or an array element. Every access mode is the same plain access here,
/// because only the thread holding the VM lock touches the heap.
enum VarHandles {
    static let VH = "Ljava/lang/invoke/VarHandle;", LOOKUP = "Ljava/lang/invoke/MethodHandles$Lookup;"

    final class Handle {
        enum Kind { case field(slot: Int), staticField(JClass, slot: Int), array }
        let kind: Kind
        let type: String          // variable type descriptor ("I", "Ljava/lang/Object;"...)
        var isRef: Bool { type.hasPrefix("L") || type.hasPrefix("[") }
        init(_ kind: Kind, _ type: String) { self.kind = kind; self.type = type }
    }

    static func register(_ fw: Framework) {
        fw.define("Ljava/lang/invoke/MethodHandles;", "Ljava/lang/Object;") { d in
            d.s("lookup()\(LOOKUP)") { vm, _ in .ref(try vm.new(LOOKUP)) }
            d.s("publicLookup()\(LOOKUP)") { vm, _ in .ref(try vm.new(LOOKUP)) }
            d.s("privateLookupIn(Ljava/lang/Class;\(LOOKUP))\(LOOKUP)") { _, a in a[1] }
            d.s("arrayElementVarHandle(Ljava/lang/Class;)\(VH)") { vm, a in
                guard let c = a[0].obj?.peer as? JClass, c.name.hasPrefix("[") else {
                    throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "not an array class")
                }
                return .ref(try make(vm, Handle(.array, String(c.name.dropFirst()))))
            }
        }
        fw.define(LOOKUP, "Ljava/lang/Object;") { d in
            d.m("findVarHandle(Ljava/lang/Class;Ljava/lang/String;Ljava/lang/Class;)\(VH)") { vm, a in
                guard let c = a[1].obj?.peer as? JClass, let name = vm.str(a[2]) else { throw try vm.npe("findVarHandle") }
                guard let f = c.instanceField(name) else {
                    throw try vm.javaException("Ljava/lang/NoSuchFieldException;", "\(c.javaName).\(name)")
                }
                return .ref(try make(vm, Handle(.field(slot: f.slot), f.type)))
            }
            d.m("findStaticVarHandle(Ljava/lang/Class;Ljava/lang/String;Ljava/lang/Class;)\(VH)") { vm, a in
                guard let c = a[1].obj?.peer as? JClass, let name = vm.str(a[2]) else { throw try vm.npe("findStaticVarHandle") }
                guard let (owner, f) = c.staticField(name) else {
                    throw try vm.javaException("Ljava/lang/NoSuchFieldException;", "\(c.javaName).\(name)")
                }
                try vm.ensureInit(owner)
                return .ref(try make(vm, Handle(.staticField(owner, slot: f.slot), f.type)))
            }
            d.m("lookupClass()Ljava/lang/Class;") { _, _ in .null }
            d.m("in(Ljava/lang/Class;)\(LOOKUP)") { _, a in a[0] }
            d.m("ensureInitialized(Ljava/lang/Class;)Ljava/lang/Class;") { vm, a in
                if let c = a[1].obj?.peer as? JClass { try vm.ensureInit(c) }
                return a[1]
            }
        }
        fw.define(VH, "Ljava/lang/Object;") { d in
            for f in ["fullFence", "acquireFence", "releaseFence", "loadLoadFence", "storeStoreFence"] { d.s("\(f)()V") { _, _ in .void } }
            d.m("withInvokeExactBehavior()\(VH)") { _, a in a[0] }
            d.m("withInvokeBehavior()\(VH)") { _, a in a[0] }
            d.m("hasInvokeExactBehavior()Z") { _, _ in .z(false) }
            d.m("varType()Ljava/lang/Class;") { vm, a in
                guard let h = a[0].obj?.peer as? Handle else { return .null }
                return .ref(try vm.classObject(vm.cls(h.type)))
            }
        }
    }

    private static func make(_ vm: VM, _ h: Handle) throws -> JObject {
        let o = try vm.new(VH); o.peer = h; return o
    }

    // MARK: invoke-polymorphic

    /// A signature-polymorphic call: `args[0]` is the receiver (VarHandle or MethodHandle), the rest typed by `ret`/proto.
    static func invokePolymorphic(_ vm: VM, owner: String, name: String, args: [Value], params: [String], ret: String) throws -> Value {
        guard owner == VH else {
            throw VMFailure.unimplemented("invoke-polymorphic \(owner).\(name) (MethodHandle)")
        }
        guard let ho = args[0].obj else { throw try vm.npe("VarHandle.\(name) on null") }
        guard let h = ho.peer as? Handle else { throw VMFailure.unimplemented("VarHandle sem alvo: \(name)") }

        // coordinates, then the values the access mode takes
        var rest = Array(args.dropFirst()), restTypes = params
        let read: () -> Value, write: (Value) -> Void
        switch h.kind {
        case .field(let slot):
            guard let o = rest.first?.obj else { throw try vm.npe("VarHandle.\(name): null receiver") }
            rest.removeFirst(); restTypes.removeFirst()
            if h.isRef { read = { .ref(o.refs[slot]) }; write = { o.refs[slot] = $0.obj } }
            else { read = { .j(o.prims[slot]) }; write = { o.prims[slot] = $0.long } }
        case .staticField(let c, let slot):
            if h.isRef { read = { .ref(c.staticRefs[slot]) }; write = { c.staticRefs[slot] = $0.obj } }
            else { read = { .j(c.staticPrims[slot]) }; write = { c.staticPrims[slot] = $0.long } }
        case .array:
            guard rest.count >= 2, let arr = rest[0].obj as? JArray else { throw try vm.npe("VarHandle.\(name): null array") }
            let i = Int(rest[1].int)
            guard i >= 0 && i < arr.length else {
                throw try vm.javaException("Ljava/lang/ArrayIndexOutOfBoundsException;", "length=\(arr.length); index=\(i)")
            }
            rest.removeFirst(2); restTypes.removeFirst(2)
            if h.isRef { read = { .ref(arr.refs[i]) }; write = { arr.refs[i] = $0.obj } }
            else { read = { .j(arr.prims[i]) }; write = { arr.prims[i] = $0.long } }
        }

        /// A call-site value as the variable stores it (raw slot bits for primitives).
        func slot(_ k: Int) throws -> Value {
            let v = rest[k], t = restTypes[k]
            if h.isRef { return .ref(v.obj) }
            let u: Value = t.count == 1 ? v : try Reflection.unbox(vm, v.obj, h.type)
            switch h.type {
            case "J": return .j(u.long)
            case "F": return .j(Int64(Int32(bitPattern: u.float.bitPattern)))
            case "D": return .j(Int64(bitPattern: u.double.bitPattern))
            default: return .j(Int64(u.int))
            }
        }
        /// Stored value as the call site's return type wants it.
        func out(_ v: Value) throws -> Value {
            if h.isRef { return v }
            let bits = v.long
            let typed: Value
            switch h.type {
            case "J": typed = .j(bits)
            case "F": typed = .f(Float(bitPattern: UInt32(truncatingIfNeeded: bits)))
            case "D": typed = .d(Double(bitPattern: UInt64(bitPattern: bits)))
            default: typed = .i(Int32(truncatingIfNeeded: bits))
            }
            if ret.count == 1 { return typed }
            return .ref(try Reflection.box(vm, typed, h.type))
        }
        func same(_ a: Value, _ b: Value) -> Bool { h.isRef ? a.obj === b.obj : a.long == b.long }
        func numeric(_ old: Value, _ delta: Value, _ op: String) -> Value {
            let x = old.long, y = delta.long
            switch (op, h.type) {
            case ("add", "F"):
                let s = Float(bitPattern: UInt32(truncatingIfNeeded: x)) + Float(bitPattern: UInt32(truncatingIfNeeded: y))
                return .j(Int64(Int32(bitPattern: s.bitPattern)))
            case ("add", "D"): return .j(Int64(bitPattern: (Double(bitPattern: UInt64(bitPattern: x)) + Double(bitPattern: UInt64(bitPattern: y))).bitPattern))
            case ("add", "J"): return .j(x &+ y)
            case ("add", _): return .j(Int64(Int32(truncatingIfNeeded: x) &+ Int32(truncatingIfNeeded: y)))
            case ("or", _): return .j(x | y)
            case ("and", _): return .j(x & y)
            default: return .j(x ^ y)
            }
        }

        switch name {
        case "get", "getVolatile", "getAcquire", "getOpaque":
            return try out(read())
        case "set", "setVolatile", "setRelease", "setOpaque":
            write(try slot(0)); return .void
        case "compareAndSet", "weakCompareAndSet", "weakCompareAndSetPlain", "weakCompareAndSetAcquire", "weakCompareAndSetRelease":
            let expected = try slot(0), new = try slot(1)
            if same(read(), expected) { write(new); return .z(true) }
            return .z(false)
        case "compareAndExchange", "compareAndExchangeAcquire", "compareAndExchangeRelease":
            let expected = try slot(0), new = try slot(1), old = read()
            if same(old, expected) { write(new) }
            return try out(old)
        case "getAndSet", "getAndSetAcquire", "getAndSetRelease":
            let old = read(); write(try slot(0)); return try out(old)
        default:
            for op in ["Add", "BitwiseOr", "BitwiseAnd", "BitwiseXor"] where name.hasPrefix("getAnd" + op) {
                let old = read()
                write(numeric(old, try slot(0), op == "Add" ? "add" : op == "BitwiseOr" ? "or" : op == "BitwiseAnd" ? "and" : "xor"))
                return try out(old)
            }
            throw VMFailure.unimplemented("VarHandle.\(name)")
        }
    }
}
