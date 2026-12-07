import Foundation

/// Runtime-visible annotations for reflection (Class/Method/Field/Constructor.getAnnotation and friends).
///
/// Annotations are read from the class's DEX annotation directory. An annotation instance is an object of a synthetic
/// class that implements the annotation interface: each element method returns the stored value or the default the
/// annotation type declares (its dalvik AnnotationDefault), the way ART's annotation proxies answer.
enum Annotations {
    static let ANN = "Ljava/lang/annotation/Annotation;"

    final class Peer {
        let type: JClass
        let values: [String: Value]
        let order: [String]
        init(type: JClass, values: [String: Value], order: [String]) { self.type = type; self.values = values; self.order = order }
    }

    private static var directories: [ObjectIdentifier: DexAnnotations] = [:]
    private static var impls: [ObjectIdentifier: JClass] = [:]

    /// The annotation directory of a class loaded from a DEX (empty for bridges and arrays).
    static func directory(_ c: JClass) -> DexAnnotations {
        let k = ObjectIdentifier(c)
        if let d = directories[k] { return d }
        let d = c.dex.map { $0.annotations(classDef: c.classDefIndex) } ?? DexAnnotations()
        directories[k] = d
        return d
    }

    // MARK: what each reflective element carries

    static func ofClass(_ c: JClass) -> [DexAnnotation] { c.classDefIndex >= 0 ? directory(c).cls : [] }
    static func ofMethod(_ m: JMethod) -> [DexAnnotation] { m.cls.classDefIndex >= 0 ? directory(m.cls).methods[m.key] ?? [] : [] }
    static func ofField(_ owner: JClass, _ name: String) -> [DexAnnotation] {
        owner.classDefIndex >= 0 ? directory(owner).fields[name] ?? [] : []
    }
    static func ofParameters(_ m: JMethod) -> [[DexAnnotation]] {
        let sets = m.cls.classDefIndex >= 0 ? directory(m.cls).parameters[m.key] ?? [] : []
        return (0..<m.params.count).map { $0 < sets.count ? sets[$0] : [] }
    }

    /// The runtime-visible ones as Java objects; types this runtime cannot resolve are skipped (as ART drops them).
    static func objects(_ vm: VM, _ list: [DexAnnotation]) throws -> [JObject] {
        try list.filter { $0.visibility == DexAnnotation.RUNTIME }.compactMap { try instance(vm, $0) }
    }

    static func array(_ vm: VM, _ objects: [JObject], type: String = "[Ljava/lang/annotation/Annotation;") throws -> JArray {
        let arr = try vm.newArray(type, objects.count)
        for (i, o) in objects.enumerated() { arr.refs[i] = o }
        return arr
    }

    /// The annotation of `type` among `list`, or nil.
    static func find(_ vm: VM, _ list: [DexAnnotation], _ type: JClass?) throws -> JObject? {
        guard let type, let a = list.first(where: { $0.visibility == DexAnnotation.RUNTIME && $0.type == type.name }) else { return nil }
        return try instance(vm, a)
    }

    // MARK: class nesting (dalvik system annotations: InnerClass, EnclosingClass, EnclosingMethod)

    struct Nesting {
        var isInner = false
        var innerName: String?            // nil for an anonymous class
        var enclosingClass: String?       // EnclosingClass value (member classes, and anonymous ones in initializers)
        var enclosingMethod: (owner: String, name: String, descriptor: String)?
        var isAnonymous: Bool { isInner && innerName == nil }
        var isLocal: Bool { enclosingMethod != nil && !isAnonymous }
        var isMember: Bool { enclosingClass != nil && !isAnonymous && enclosingMethod == nil }
        var outer: String? { enclosingClass ?? enclosingMethod?.owner }
    }

    /// nil for classes the DEX does not describe (bridges, arrays): callers fall back to the name.
    static func nesting(_ c: JClass) -> Nesting? {
        guard c.classDefIndex >= 0, c.dex != nil else { return nil }
        var n = Nesting()
        for a in directory(c).cls where a.visibility == DexAnnotation.SYSTEM {
            switch a.type {
            case "Ldalvik/annotation/InnerClass;":
                n.isInner = true
                if case .string(let s)? = a.element("name") { n.innerName = s }
            case "Ldalvik/annotation/EnclosingClass;":
                if case .type(let t)? = a.element("value") { n.enclosingClass = t }
            case "Ldalvik/annotation/EnclosingMethod;":
                if case .method(let o, let m, let d)? = a.element("value") { n.enclosingMethod = (o, m, d) }
            default: break
            }
        }
        return n
    }

    // MARK: instances

    static func instance(_ vm: VM, _ a: DexAnnotation) throws -> JObject? {
        guard let iface = try? vm.cls(a.type), !iface.isPhantom, iface.isInterface else { return nil }
        let defaults = ofClass(iface).first { $0.type == "Ldalvik/annotation/AnnotationDefault;" }
            .flatMap { d -> DexAnnotation? in if case .annotation(let x)? = d.element("value") { return x }; return nil }
        var values: [String: Value] = [:], order: [String] = []
        for m in elementMethods(iface) {
            guard let v = a.element(m.name) ?? defaults?.element(m.name) else { continue }
            values[m.name] = try value(vm, v, m.ret)
            order.append(m.name)
        }
        let o = JObject(cls: try implementation(vm, iface))
        o.peer = Peer(type: iface, values: values, order: order)
        return o
    }

    private static func elementMethods(_ iface: JClass) -> [JMethod] {
        let ms = iface.methodOrder.isEmpty ? Array(iface.methods.values) : iface.methodOrder
        return ms.filter { !$0.isStatic && $0.params.isEmpty && $0.name != "<clinit>" }
    }

    /// The synthetic class implementing an annotation interface.
    private static func implementation(_ vm: VM, _ iface: JClass) throws -> JClass {
        if let c = impls[ObjectIdentifier(iface)] { return c }
        let c = JClass(name: "Lapknative/annotation/" + iface.name.dropFirst().replacingOccurrences(of: "/", with: "$"))
        c.superclass = try vm.cls("Ljava/lang/Object;")
        c.interfaces = [iface, try vm.cls(ANN)]
        c.access = 0x11
        c.initState = 2
        func peer(_ v: Value) -> Peer { v.obj!.peer as! Peer }
        func add(_ name: String, _ desc: String, _ fn: @escaping NativeFn) {
            let m = JMethod(cls: c, name: name, desc: desc, isStatic: false, native: fn)
            c.methods[m.key] = m; c.methodOrder.append(m)
        }
        for m in elementMethods(iface) {
            let name = m.name, ret = m.ret
            add(name, m.desc) { vm, a in
                if let v = peer(a[0]).values[name] {
                    // arrays are copied per call, as the JDK does
                    if let arr = v.obj as? JArray, ret.hasPrefix("[") {
                        let copy = try vm.newArray(ret, arr.length)
                        copy.prims = arr.prims; copy.refs = arr.refs
                        return .ref(copy)
                    }
                    return v
                }
                throw try vm.javaException("Ljava/lang/annotation/IncompleteAnnotationException;", "\(iface.javaName) missing element \(name)")
            }
        }
        add("annotationType", "()Ljava/lang/Class;") { vm, a in .ref(try vm.classObject(peer(a[0]).type)) }
        add("toString", "()Ljava/lang/String;") { vm, a in
            let p = peer(a[0])
            let parts = try p.order.map { "\($0)=" + (try text(vm, p.values[$0]!)) }
            return vm.jstr("@\(p.type.javaName)(\(parts.joined(separator: ", ")))")
        }
        add("hashCode", "()I") { vm, a in
            let p = peer(a[0])
            return .i(try p.order.reduce(Int32(0)) { $0 &+ (Int32(truncatingIfNeeded: $1.hashValue) ^ (try hash(vm, p.values[$1]!))) })
        }
        add("equals", "(Ljava/lang/Object;)Z") { vm, a in
            guard let o = a[1].obj, let q = o.peer as? Peer else { return .z(false) }
            let p = peer(a[0])
            guard p.type === q.type, p.order == q.order else { return .z(false) }
            for k in p.order where try text(vm, p.values[k]!) != (try text(vm, q.values[k]!)) { return .z(false) }
            return .z(true)
        }
        impls[ObjectIdentifier(iface)] = c
        return c
    }

    private static func text(_ vm: VM, _ v: Value) throws -> String {
        switch v {
        case .ref(let o?):
            if let arr = o as? JArray {
                if arr.cls.name.count == 2 { return "[" + arr.prims.map(String.init).joined(separator: ", ") + "]" }
                return "[" + (try arr.refs.map { try vm.toJavaString($0) }.joined(separator: ", ")) + "]"
            }
            return try vm.toJavaString(o)
        case .i(let x): return String(x)
        case .j(let x): return String(x)
        case .f(let x): return String(x)
        case .d(let x): return String(x)
        default: return "null"
        }
    }
    private static func hash(_ vm: VM, _ v: Value) throws -> Int32 { Int32(truncatingIfNeeded: (try text(vm, v)).hashValue) }

    // MARK: values

    /// An element value as the element method returns it (`type` is the method's return descriptor).
    static func value(_ vm: VM, _ v: DexAnnotationValue, _ type: String) throws -> Value {
        switch v {
        case .integer(let x):
            switch type {
            case "J": return .j(x)
            case "F": return .f(Float(x))
            case "D": return .d(Double(x))
            default: return .i(Int32(truncatingIfNeeded: x))
            }
        case .float(let f): return type == "D" ? .d(Double(f)) : .f(f)
        case .double(let d): return type == "F" ? .f(Float(d)) : .d(d)
        case .bool(let b): return .z(b)
        case .null, .other, .method: return .null
        case .string(let s): return .ref(vm.string(s))
        case .type(let desc):
            guard let c = try? vm.cls(desc) else { return .null }
            return .ref(try vm.classObject(c))
        case .enumConstant(let owner, let name):
            let c = try vm.cls(owner)
            try vm.ensureInit(c)
            guard let f = c.staticFields[name] else { return .null }
            return .ref(c.staticRefs[f.slot])
        case .annotation(let a): return .ref(try instance(vm, a))
        case .array(let items):
            let arrayType = type.hasPrefix("[") ? type : "[" + type
            let comp = String(arrayType.dropFirst())
            let arr = try vm.newArray(arrayType, items.count)
            for (i, item) in items.enumerated() {
                let e = try value(vm, item, comp)
                switch e {
                case .i(let x): arr.prims[i] = Int64(x)
                case .j(let x): arr.prims[i] = x
                case .f(let x): arr.prims[i] = Int64(x.bitPattern)
                case .d(let x): arr.prims[i] = Int64(bitPattern: x.bitPattern)
                case .ref(let o): arr.refs[i] = o
                case .void: break
                }
            }
            return .ref(arr)
        }
    }
}
