import Foundation

/// Generic-type reflection (Class.getGenericSuperclass, Field.getGenericType, Method.getGenericReturnType ...), the way
/// Gson's TypeToken, Retrofit, Moshi and Room read type arguments at launch. Ported from apk-browser-lab's
/// src/reflection-host.js. Generic information comes from the DEX `dalvik.annotation.Signature` annotation (JVMS 4.7.9.1
/// grammar), as ART's libcore.reflect.GenericSignatureParser reads it; the Type objects are bridge classes named after
/// libcore's (ParameterizedTypeImpl, TypeVariableImpl, WildcardTypeImpl, GenericArrayTypeImpl).
enum Generics {
    static let TYPE = "Ljava/lang/reflect/Type;", OBJ = "Ljava/lang/Object;", STR = "Ljava/lang/String;"
    static let PARAMETERIZED = "Ljava/lang/reflect/ParameterizedType;", TYPE_VARIABLE = "Ljava/lang/reflect/TypeVariable;"
    static let WILDCARD = "Ljava/lang/reflect/WildcardType;", GENERIC_ARRAY = "Ljava/lang/reflect/GenericArrayType;"
    static let GENERIC_DECLARATION = "Ljava/lang/reflect/GenericDeclaration;"
    static let PT = "Llibcore/reflect/ParameterizedTypeImpl;", TV = "Llibcore/reflect/TypeVariableImpl;"
    static let WT = "Llibcore/reflect/WildcardTypeImpl;", GAT = "Llibcore/reflect/GenericArrayTypeImpl;"
    static let SIGNATURE = "Ldalvik/annotation/Signature;"

    // MARK: signature grammar

    indirect enum Node {
        case prim(String)
        case tvar(String)
        case cls(raw: String, args: [Node], owner: Node?)
        case array(Node)
        case wild(upper: [Node], lower: [Node])

        var hasArguments: Bool {
            if case .cls(_, let args, let owner) = self { return !args.isEmpty || (owner?.hasArguments ?? false) }
            return false
        }
    }
    struct Formal { let name: String; let bounds: [Node] }
    struct ClassSignature { let formals: [Formal]; let superclass: Node; let interfaces: [Node] }
    struct MethodSignature { let formals: [Formal]; let params: [Node]; let result: Node; let throwsList: [Node] }
    struct Malformed: Error {}

    struct Reader {
        let s: [Character]; var i = 0
        init(_ text: String) { s = Array(text) }
        var atEnd: Bool { i >= s.count }
        func peek() -> Character? { i < s.count ? s[i] : nil }
        mutating func next() throws -> Character { guard i < s.count else { throw Malformed() }; defer { i += 1 }; return s[i] }
        mutating func until(_ stops: String) -> String {
            let start = i
            while i < s.count, !stops.contains(s[i]) { i += 1 }
            return String(s[start..<i])
        }
        mutating func expect(_ c: Character) throws { if try next() != c { throw Malformed() } }

        mutating func formals() throws -> [Formal] {
            var out: [Formal] = []
            guard peek() == "<" else { return out }
            i += 1
            while peek() != ">" {
                guard !atEnd else { throw Malformed() }
                let name = until(":")
                var bounds: [Node] = []
                while peek() == ":" {
                    i += 1
                    if peek() == ":" { continue }   // empty class bound (interface bounds follow)
                    bounds.append(try type())
                }
                out.append(Formal(name: name, bounds: bounds))
            }
            i += 1
            return out
        }
        mutating func type() throws -> Node {
            switch peek() {
            case "L": return try classType()
            case "T": i += 1; let n = until(";"); try expect(";"); return .tvar(n)
            case "[": i += 1; return .array(try type())
            default: return .prim(String(try next()))
            }
        }
        mutating func args() throws -> [Node] {
            try expect("<")
            var out: [Node] = []
            while peek() != ">" {
                guard !atEnd else { throw Malformed() }
                switch peek() {
                case "*": i += 1; out.append(.wild(upper: [], lower: []))
                case "+": i += 1; out.append(.wild(upper: [try type()], lower: []))
                case "-": i += 1; out.append(.wild(upper: [], lower: [try type()]))
                default: out.append(try type())
                }
            }
            i += 1
            return out
        }
        mutating func classType() throws -> Node {
            try expect("L")
            var name = until("<;.")
            var node = Node.cls(raw: "L\(name);", args: peek() == "<" ? try args() : [], owner: nil)
            while peek() == "." {
                i += 1
                name += "$" + until("<;.")
                node = .cls(raw: "L\(name);", args: peek() == "<" ? try args() : [], owner: node)
            }
            try expect(";")
            return node
        }
    }

    static func parseClass(_ text: String) -> ClassSignature? {
        var r = Reader(text)
        guard let f = try? r.formals(), let sup = try? r.type() else { return nil }
        var ifaces: [Node] = []
        while !r.atEnd { guard let t = try? r.type() else { return nil }; ifaces.append(t) }
        return ClassSignature(formals: f, superclass: sup, interfaces: ifaces)
    }
    static func parseMethod(_ text: String) -> MethodSignature? {
        var r = Reader(text)
        do {
            let f = try r.formals(); try r.expect("(")
            var params: [Node] = []
            while r.peek() != ")" { guard !r.atEnd else { return nil }; params.append(try r.type()) }
            r.i += 1
            let result = try r.type()
            var th: [Node] = []
            while r.peek() == "^" { r.i += 1; th.append(try r.type()) }
            return MethodSignature(formals: f, params: params, result: result, throwsList: th)
        } catch { return nil }
    }
    static func parseField(_ text: String) -> Node? { var r = Reader(text); return try? r.type() }

    // MARK: signatures of declarations

    static func signatureText(_ list: [DexAnnotation]) -> String? {
        guard let a = list.first(where: { $0.type == SIGNATURE }), case .array(let items)? = a.element("value") else { return nil }
        return items.compactMap { if case .string(let s) = $0 { return s }; return nil }.joined()
    }
    private static var classSigs: [ObjectIdentifier: ClassSignature?] = [:]
    static func classSignature(_ c: JClass) -> ClassSignature? {
        if let s = classSigs[ObjectIdentifier(c)] { return s }
        let s = signatureText(Annotations.ofClass(c)).flatMap(parseClass)
        classSigs[ObjectIdentifier(c)] = s
        return s
    }
    static func methodSignature(_ m: JMethod) -> MethodSignature? { signatureText(Annotations.ofMethod(m)).flatMap(parseMethod) }
    static func fieldSignature(_ i: Reflection.FieldInfo) -> Node? { signatureText(Annotations.ofField(i.owner, i.name)).flatMap(parseField) }

    // MARK: Type objects

    final class PTPeer { let raw: JObject; let args: [JObject]; let owner: JObject?
        init(raw: JObject, args: [JObject], owner: JObject?) { self.raw = raw; self.args = args; self.owner = owner } }
    final class TVPeer { let name: String; let bounds: [Node]; let scope: Scope; let decl: JObject
        init(name: String, bounds: [Node], scope: Scope, decl: JObject) { self.name = name; self.bounds = bounds; self.scope = scope; self.decl = decl } }
    final class WTPeer { let upper: [JObject]; let lower: [JObject]
        init(upper: [JObject], lower: [JObject]) { self.upper = upper; self.lower = lower } }
    final class GATPeer { let comp: JObject; init(comp: JObject) { self.comp = comp } }

    /// Where a type variable is looked up: the method's own type parameters first, then the class and its enclosing classes.
    struct Scope { let cls: JClass; var method: JMethod? = nil; var methodObject: JObject? = nil; var formals: [Formal]? = nil }

    static func variable(_ vm: VM, _ name: String, _ scope: Scope) throws -> JObject {
        func make(_ key: String, _ formal: Formal, _ declScope: Scope, _ decl: JObject) throws -> JObject {
            if let o = vm.singletons["typevar:" + key] { return o }
            let o = try vm.new(TV)
            o.peer = TVPeer(name: name, bounds: formal.bounds, scope: declScope, decl: decl)
            vm.singletons["typevar:" + key] = o
            return o
        }
        if let formals = scope.formals, let m = scope.method, let decl = scope.methodObject, let f = formals.first(where: { $0.name == name }) {
            return try make("\(m.cls.name)->\(m.key)|\(name)", f, scope, decl)
        }
        var k: JClass? = scope.cls, depth = 0
        while let c = k, depth < 16 {
            if let f = classSignature(c)?.formals.first(where: { $0.name == name }) {
                return try make("\(c.name)|\(name)", f, Scope(cls: c), try vm.classObject(c))
            }
            k = try Annotations.nesting(c)?.outer.map { try vm.cls($0) }
            depth += 1
        }
        return try vm.classObject(vm.cls(OBJ))
    }

    static func materialize(_ vm: VM, _ node: Node, _ scope: Scope) throws -> JObject {
        switch node {
        case .prim(let d): return try vm.classObject(vm.cls(d))
        case .tvar(let n): return try variable(vm, n, scope)
        case .cls(let raw, let args, let owner):
            if args.isEmpty && !(owner?.hasArguments ?? false) { return try vm.classObject(vm.cls(raw)) }
            let o = try vm.new(PT)
            o.peer = PTPeer(raw: try vm.classObject(vm.cls(raw)), args: try args.map { try materialize(vm, $0, scope) },
                            owner: try owner.map { try materialize(vm, $0, scope) })
            return o
        case .array(let comp):
            let c = try materialize(vm, comp, scope)
            if let k = c.peer as? JClass { return try vm.classObject(vm.cls("[" + k.name)) }
            let o = try vm.new(GAT); o.peer = GATPeer(comp: c); return o
        case .wild(let upper, let lower):
            let o = try vm.new(WT)
            o.peer = WTPeer(upper: try upper.map { try materialize(vm, $0, scope) }, lower: try lower.map { try materialize(vm, $0, scope) })
            return o
        }
    }

    // MARK: helpers

    static func typeArray(_ vm: VM, _ items: [JObject], _ type: String = "[Ljava/lang/reflect/Type;") throws -> JArray {
        let a = try vm.newArray(type, items.count)
        for (i, o) in items.enumerated() { a.refs[i] = o }
        return a
    }
    static func typeName(_ vm: VM, _ o: JObject?) throws -> String {
        guard let o else { return "null" }
        if o.peer is JClass { return try vm.toJavaString(vm.callVirtual(o, "getTypeName", "()Ljava/lang/String;").obj) }
        return try vm.toJavaString(o)
    }
    static func jequals(_ vm: VM, _ a: JObject?, _ b: JObject?) throws -> Bool {
        if a === b { return true }
        guard let a, let b else { return false }
        return try vm.callVirtual(a, "equals", "(Ljava/lang/Object;)Z", [.ref(b)]).bool
    }
    static func jhash(_ vm: VM, _ o: JObject?) throws -> Int32 {
        guard let o else { return 0 }
        return try vm.callVirtual(o, "hashCode", "()I").int
    }
    static func arrayEquals(_ vm: VM, _ a: [JObject?], _ b: [JObject?]) throws -> Bool {
        guard a.count == b.count else { return false }
        for (x, y) in zip(a, b) where !(try jequals(vm, x, y)) { return false }
        return true
    }
    static func arrayHash(_ vm: VM, _ a: [JObject?]) throws -> Int32 { try a.reduce(Int32(1)) { $0 &* 31 &+ (try jhash(vm, $1)) } }
    static func refs(_ v: Value) -> [JObject?] { (v.obj as? JArray)?.refs ?? [] }

    // MARK: bridges

    static func register(_ fw: Framework) {
        fw.interface(GENERIC_DECLARATION)
        fw.interface(PARAMETERIZED, extends: [TYPE], "getActualTypeArguments()[\(TYPE)", "getRawType()\(TYPE)", "getOwnerType()\(TYPE)")
        fw.interface(TYPE_VARIABLE, extends: [TYPE], "getBounds()[\(TYPE)", "getGenericDeclaration()\(GENERIC_DECLARATION)", "getName()\(STR)")
        fw.interface(WILDCARD, extends: [TYPE], "getUpperBounds()[\(TYPE)", "getLowerBounds()[\(TYPE)")
        fw.interface(GENERIC_ARRAY, extends: [TYPE], "getGenericComponentType()\(TYPE)")

        fw.define(PT, OBJ, interfaces: [PARAMETERIZED]) { d in
            func p(_ v: Value) -> PTPeer { v.obj!.peer as! PTPeer }
            d.m("getRawType()\(TYPE)") { _, a in .ref(p(a[0]).raw) }
            d.m("getActualTypeArguments()[\(TYPE)") { vm, a in .ref(try typeArray(vm, p(a[0]).args)) }
            d.m("getOwnerType()\(TYPE)") { vm, a in
                if let o = p(a[0]).owner { return .ref(o) }
                return try vm.callVirtual(p(a[0]).raw, "getDeclaringClass", "()Ljava/lang/Class;")
            }
            let text: NativeFn = { vm, a in
                let x = p(a[0])
                var out: String
                if let owner = x.owner { out = try typeName(vm, owner) + "$" + ((x.raw.peer as? JClass)?.simpleName ?? "") }
                else { out = try typeName(vm, x.raw) }
                if !x.args.isEmpty { out += "<" + (try x.args.map { try typeName(vm, $0) }.joined(separator: ", ")) + ">" }
                return vm.jstr(out)
            }
            d.m("toString()\(STR)", text)
            d.m("getTypeName()\(STR)", text)
            d.m("equals(\(OBJ))Z") { vm, a in
                guard let other = a[1].obj, let iface = try? vm.cls(PARAMETERIZED), other.cls.isSubclass(of: iface) else { return .z(false) }
                let x = p(a[0])
                let raw = try vm.callVirtual(other, "getRawType", "()\(TYPE)").obj
                let owner = try vm.callVirtual(other, "getOwnerType", "()\(TYPE)").obj
                let args = refs(try vm.callVirtual(other, "getActualTypeArguments", "()[\(TYPE)"))
                let myOwner = try vm.callVirtual(a[0].obj!, "getOwnerType", "()\(TYPE)").obj
                return .z(try jequals(vm, x.raw, raw) && jequals(vm, myOwner, owner) && arrayEquals(vm, x.args, args))
            }
            d.m("hashCode()I") { vm, a in
                let x = p(a[0])
                return .i(try arrayHash(vm, x.args) ^ jhash(vm, x.owner) ^ jhash(vm, x.raw))
            }
        }

        fw.define(TV, OBJ, interfaces: [TYPE_VARIABLE]) { d in
            func p(_ v: Value) -> TVPeer { v.obj!.peer as! TVPeer }
            d.m("getName()\(STR)") { vm, a in vm.jstr(p(a[0]).name) }
            d.m("getBounds()[\(TYPE)") { vm, a in
                let x = p(a[0])
                let b = x.bounds.isEmpty ? [try vm.classObject(vm.cls(OBJ))] : try x.bounds.map { try materialize(vm, $0, x.scope) }
                return .ref(try typeArray(vm, b))
            }
            d.m("getGenericDeclaration()\(GENERIC_DECLARATION)") { _, a in .ref(p(a[0]).decl) }
            d.m("getTypeName()\(STR)") { vm, a in vm.jstr(p(a[0]).name) }
            d.m("toString()\(STR)") { vm, a in vm.jstr(p(a[0]).name) }
            d.m("equals(\(OBJ))Z") { vm, a in
                guard let other = a[1].obj, let iface = try? vm.cls(TYPE_VARIABLE), other.cls.isSubclass(of: iface) else { return .z(false) }
                let decl = try vm.callVirtual(other, "getGenericDeclaration", "()\(GENERIC_DECLARATION)").obj
                let name = try vm.toJavaString(vm.callVirtual(other, "getName", "()\(STR)").obj)
                let same = try jequals(vm, p(a[0]).decl, decl)
                return .z(name == p(a[0]).name && same)
            }
            d.m("hashCode()I") { vm, a in .i(try jhash(vm, p(a[0]).decl) ^ jhash(vm, vm.string(p(a[0]).name))) }
        }

        fw.define(WT, OBJ, interfaces: [WILDCARD]) { d in
            func p(_ v: Value) -> WTPeer { v.obj!.peer as! WTPeer }
            func upper(_ vm: VM, _ x: WTPeer) throws -> [JObject] { x.upper.isEmpty ? [try vm.classObject(vm.cls(OBJ))] : x.upper }
            d.m("getUpperBounds()[\(TYPE)") { vm, a in .ref(try typeArray(vm, try upper(vm, p(a[0])))) }
            d.m("getLowerBounds()[\(TYPE)") { vm, a in .ref(try typeArray(vm, p(a[0]).lower)) }
            let text: NativeFn = { vm, a in
                let x = p(a[0])
                if !x.lower.isEmpty { return vm.jstr("? super " + (try x.lower.map { try typeName(vm, $0) }.joined(separator: " & "))) }
                let isObject = x.upper.count == 1 && (x.upper[0].peer as? JClass)?.name == OBJ
                if x.upper.isEmpty || isObject { return vm.jstr("?") }
                return vm.jstr("? extends " + (try x.upper.map { try typeName(vm, $0) }.joined(separator: " & ")))
            }
            d.m("toString()\(STR)", text)
            d.m("getTypeName()\(STR)", text)
            d.m("equals(\(OBJ))Z") { vm, a in
                guard let other = a[1].obj, let iface = try? vm.cls(WILDCARD), other.cls.isSubclass(of: iface) else { return .z(false) }
                let u = refs(try vm.callVirtual(other, "getUpperBounds", "()[\(TYPE)"))
                let l = refs(try vm.callVirtual(other, "getLowerBounds", "()[\(TYPE)"))
                let e1 = try arrayEquals(vm, try upper(vm, p(a[0])), u), e2 = try arrayEquals(vm, p(a[0]).lower, l)
                return .z(e1 && e2)
            }
            d.m("hashCode()I") { vm, a in .i(try arrayHash(vm, p(a[0]).lower) ^ arrayHash(vm, try upper(vm, p(a[0])))) }
        }

        fw.define(GAT, OBJ, interfaces: [GENERIC_ARRAY]) { d in
            func p(_ v: Value) -> GATPeer { v.obj!.peer as! GATPeer }
            d.m("getGenericComponentType()\(TYPE)") { _, a in .ref(p(a[0]).comp) }
            let text: NativeFn = { vm, a in vm.jstr(try typeName(vm, p(a[0]).comp) + "[]") }
            d.m("toString()\(STR)", text)
            d.m("getTypeName()\(STR)", text)
            d.m("equals(\(OBJ))Z") { vm, a in
                guard let other = a[1].obj, let iface = try? vm.cls(GENERIC_ARRAY), other.cls.isSubclass(of: iface) else { return .z(false) }
                return .z(try jequals(vm, p(a[0]).comp, vm.callVirtual(other, "getGenericComponentType", "()\(TYPE)").obj))
            }
            d.m("hashCode()I") { vm, a in .i(try jhash(vm, p(a[0]).comp)) }
        }
    }

    /// Class.getTypeParameters / getGenericSuperclass / getGenericInterfaces.
    static func classMembers(_ d: Framework.Def) {
        func c(_ v: Value) -> JClass { v.obj!.peer as! JClass }
        d.m("getTypeParameters()[\(TYPE_VARIABLE)") { vm, a in
            let k = c(a[0])
            let vars = try (classSignature(k)?.formals ?? []).map { try variable(vm, $0.name, Scope(cls: k)) }
            return .ref(try typeArray(vm, vars, "[" + TYPE_VARIABLE))
        }
        d.m("getGenericSuperclass()\(TYPE)") { vm, a in
            let k = c(a[0])
            if k.isInterface || k.isPrimitive { return .null }
            if let sig = classSignature(k) { return .ref(try materialize(vm, sig.superclass, Scope(cls: k))) }
            return .ref(try k.superclass.map { try vm.classObject($0) })
        }
        d.m("getGenericInterfaces()[\(TYPE)") { vm, a in
            let k = c(a[0])
            if let sig = classSignature(k) { return .ref(try typeArray(vm, try sig.interfaces.map { try materialize(vm, $0, Scope(cls: k)) })) }
            return .ref(try typeArray(vm, try k.interfaces.map { try vm.classObject($0) }))
        }
    }

    /// Method / Constructor: generic return, parameter and exception types, and type parameters.
    static func executableMembers(_ d: Framework.Def, isCtor: Bool) {
        func m(_ v: Value) -> JMethod { v.obj!.peer as! JMethod }
        func scoped(_ a: [Value]) -> (MethodSignature?, Scope) {
            let jm = m(a[0]), sig = methodSignature(jm)
            return (sig, Scope(cls: jm.cls, method: jm, methodObject: a[0].obj, formals: sig?.formals))
        }
        if !isCtor {
            d.m("getGenericReturnType()\(TYPE)") { vm, a in
                let (sig, scope) = scoped(a)
                if let sig { return .ref(try materialize(vm, sig.result, scope)) }
                return .ref(try vm.classObject(vm.cls(m(a[0]).ret)))
            }
        }
        d.m("getGenericParameterTypes()[\(TYPE)") { vm, a in
            let (sig, scope) = scoped(a), declared = m(a[0]).params
            if let sig, sig.params.count == declared.count {
                return .ref(try typeArray(vm, try sig.params.map { try materialize(vm, $0, scope) }))
            }
            return .ref(try typeArray(vm, try declared.map { try vm.classObject(vm.cls($0)) }))
        }
        d.m("getTypeParameters()[\(TYPE_VARIABLE)") { vm, a in
            let (sig, scope) = scoped(a)
            return .ref(try typeArray(vm, try (sig?.formals ?? []).map { try variable(vm, $0.name, scope) }, "[" + TYPE_VARIABLE))
        }
        d.m("getGenericExceptionTypes()[\(TYPE)") { vm, a in
            let (sig, scope) = scoped(a)
            if let sig, !sig.throwsList.isEmpty { return .ref(try typeArray(vm, try sig.throwsList.map { try materialize(vm, $0, scope) })) }
            return .ref(try typeArray(vm, try Proxies.declaredThrows(m(a[0])).map { try vm.classObject(vm.cls($0)) }))
        }
    }

    /// Field.getGenericType.
    static func fieldMembers(_ d: Framework.Def) {
        d.m("getGenericType()\(TYPE)") { vm, a in
            let i = a[0].obj!.peer as! Reflection.FieldInfo
            if let node = fieldSignature(i) { return .ref(try materialize(vm, node, Scope(cls: i.owner))) }
            return .ref(a[0].obj!.refField("type"))
        }
    }
}
