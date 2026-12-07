import Foundation

/// java.lang.reflect.Proxy, InvocationHandler, UndeclaredThrowableException and Parameter, for the libraries that wire
/// themselves up with reflection (Retrofit's service interfaces, Koin, WorkManager...). Ported from apk-browser-lab's
/// src/reflection-host.js. A proxy class is made per list of interfaces: every interface method (inherited ones too)
/// and Object's hashCode/equals/toString forward to the handler's invoke(proxy, method, args), with primitives boxed
/// and the result unboxed or checked against the return type; a checked exception the method does not declare
/// arrives wrapped in UndeclaredThrowableException, as the JDK does.
enum Proxies {
    static let PROXY = "Ljava/lang/reflect/Proxy;", HANDLER = "Ljava/lang/reflect/InvocationHandler;"
    static let UNDECLARED = "Ljava/lang/reflect/UndeclaredThrowableException;", PARAMETER = "Ljava/lang/reflect/Parameter;"
    static let OBJ = "Ljava/lang/Object;", CLASS = "Ljava/lang/Class;", M = "Ljava/lang/reflect/Method;"

    /// Proxy classes by their interface list; held here because JMethod keeps its class unowned.
    private static var proxyClasses: [String: JClass] = [:]
    final class Handler { let h: JObject; init(_ h: JObject) { self.h = h } }

    /// The exception types a DEX method declares (dalvik.annotation.Throws).
    static func declaredThrows(_ m: JMethod) -> [String] {
        guard let a = Annotations.ofMethod(m).first(where: { $0.type == "Ldalvik/annotation/Throws;" }),
              case .array(let items)? = a.element("value") else { return [] }
        return items.compactMap { if case .type(let t) = $0 { return t }; return nil }
    }

    /// dalvik.annotation.MethodParameters (javac -parameters): names (nil for an unnamed one) and access flags.
    static func methodParameters(_ m: JMethod) -> (names: [String?], flags: [Int32])? {
        guard let a = Annotations.ofMethod(m).first(where: { $0.type == "Ldalvik/annotation/MethodParameters;" }),
              case .array(let names)? = a.element("names"), case .array(let flags)? = a.element("accessFlags") else { return nil }
        return (names.map { if case .string(let s) = $0 { return s }; return nil },
                flags.map { if case .integer(let x) = $0 { return Int32(truncatingIfNeeded: x) }; return 0 })
    }

    static func register(_ fw: Framework) {
        fw.interface(HANDLER, "invoke(\(OBJ)\(M)[\(OBJ))\(OBJ)")
        fw.define(UNDECLARED, "Ljava/lang/RuntimeException;") { d in
            d.fields = [("undeclaredThrowable", "Ljava/lang/Throwable;")]
            d.m("<init>(Ljava/lang/Throwable;)V") { _, a in
                a[0].obj!.setRef("undeclaredThrowable", a[1].obj); a[0].obj!.setRef("cause", a[1].obj); return .void
            }
            d.m("<init>(Ljava/lang/Throwable;Ljava/lang/String;)V") { _, a in
                a[0].obj!.setRef("undeclaredThrowable", a[1].obj); a[0].obj!.setRef("cause", a[1].obj)
                a[0].obj!.setRef("detailMessage", a[2].obj); return .void
            }
            d.m("getUndeclaredThrowable()Ljava/lang/Throwable;") { _, a in .ref(a[0].obj!.refField("undeclaredThrowable")) }
            d.m("getCause()Ljava/lang/Throwable;") { _, a in .ref(a[0].obj!.refField("undeclaredThrowable")) }
        }

        fw.define(PROXY, OBJ, interfaces: ["Ljava/io/Serializable;"]) { d in
            d.fields = [("h", HANDLER)]
            d.s("newProxyInstance(Ljava/lang/ClassLoader;[\(CLASS)\(HANDLER))\(OBJ)") { vm, a in
                guard let handler = a[2].obj else { throw try vm.npe("h == null") }
                let k = try proxyClass(vm, (a[1].obj as? JArray)?.refs ?? [])
                let o = try vm.new(k)
                o.setRef("h", handler); o.peer = Handler(handler)
                return .ref(o)
            }
            d.s("getProxyClass(Ljava/lang/ClassLoader;[\(CLASS))\(CLASS)") { vm, a in
                .ref(try vm.classObject(proxyClass(vm, (a[1].obj as? JArray)?.refs ?? [])))
            }
            d.s("isProxyClass(\(CLASS))Z") { _, a in
                guard let k = a[0].obj?.peer as? JClass else { return .z(false) }
                return .z(proxyClasses.values.contains { $0 === k })
            }
            d.s("getInvocationHandler(\(OBJ))\(HANDLER)") { vm, a in
                guard let h = (a[0].obj?.peer as? Handler)?.h else {
                    throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "not a proxy instance")
                }
                return .ref(h)
            }
        }

        // java.lang.reflect.Parameter (Executable.getParameters): names from MethodParameters, else arg0, arg1 ...
        final class ParamPeer { let exec: JObject; let method: JMethod; let index: Int; let name: String; let flags: Int32; let real: Bool
            init(exec: JObject, method: JMethod, index: Int, name: String, flags: Int32, real: Bool) {
                self.exec = exec; self.method = method; self.index = index; self.name = name; self.flags = flags; self.real = real } }
        fw.define(PARAMETER, OBJ, interfaces: ["Ljava/lang/reflect/AnnotatedElement;"]) { d in
            func p(_ v: Value) -> ParamPeer { v.obj!.peer as! ParamPeer }
            d.m("getName()Ljava/lang/String;") { vm, a in vm.jstr(p(a[0]).name) }
            d.m("isNamePresent()Z") { _, a in .z(p(a[0]).real) }
            d.m("getModifiers()I") { _, a in .i(p(a[0]).flags) }
            d.m("isImplicit()Z") { _, a in .z(p(a[0]).flags & 0x8000 != 0) }
            d.m("isSynthetic()Z") { _, a in .z(p(a[0]).flags & 0x1000 != 0) }
            d.m("isVarArgs()Z") { _, a in .z(p(a[0]).method.access & 0x80 != 0 && p(a[0]).index == p(a[0]).method.params.count - 1) }
            d.m("getDeclaringExecutable()Ljava/lang/reflect/Executable;") { _, a in .ref(p(a[0]).exec) }
            d.m("getType()\(CLASS)") { vm, a in .ref(try vm.classObject(vm.cls(p(a[0]).method.params[p(a[0]).index]))) }
            d.m("getParameterizedType()Ljava/lang/reflect/Type;") { vm, a in
                let all = try vm.callVirtual(p(a[0]).exec, "getGenericParameterTypes", "()[Ljava/lang/reflect/Type;").obj as? JArray
                return .ref(all?.refs[p(a[0]).index])
            }
            func annotations(_ v: Value) -> [DexAnnotation] { Annotations.ofParameters(p(v).method)[p(v).index] }
            let A = "Ljava/lang/annotation/Annotation;"
            d.m("getAnnotation(\(CLASS))\(A)") { vm, a in .ref(try Annotations.find(vm, annotations(a[0]), a[1].obj?.peer as? JClass)) }
            d.m("getDeclaredAnnotation(\(CLASS))\(A)") { vm, a in .ref(try Annotations.find(vm, annotations(a[0]), a[1].obj?.peer as? JClass)) }
            d.m("isAnnotationPresent(\(CLASS))Z") { _, a in
                guard let t = a[1].obj?.peer as? JClass else { return .z(false) }
                return .z(annotations(a[0]).contains { $0.visibility == DexAnnotation.RUNTIME && $0.type == t.name })
            }
            d.m("getAnnotations()[\(A)") { vm, a in .ref(try Annotations.array(vm, try Annotations.objects(vm, annotations(a[0])))) }
            d.m("getDeclaredAnnotations()[\(A)") { vm, a in .ref(try Annotations.array(vm, try Annotations.objects(vm, annotations(a[0])))) }
            d.m("toString()Ljava/lang/String;") { vm, a in
                let x = p(a[0]); let t = try vm.cls(x.method.params[x.index]).javaName
                return vm.jstr("\(t) \(x.name)")
            }
            d.m("hashCode()I") { vm, a in .i(try vm.callVirtual(p(a[0]).exec, "hashCode", "()I").int ^ Int32(p(a[0]).index)) }
            d.m("equals(\(OBJ))Z") { vm, a in
                guard let q = a[1].obj?.peer as? ParamPeer else { return .z(false) }
                let same = try vm.callVirtual(p(a[0]).exec, "equals", "(\(OBJ))Z", [.ref(q.exec)]).bool
                return .z(same && q.index == p(a[0]).index)
            }
        }
        parameterFactory = { vm, exec, m in
            let real = methodParameters(m)
            if let real, real.names.count != m.params.count || real.flags.count != m.params.count {
                throw try vm.javaException("Ljava/lang/IllegalStateException;",
                    "MethodParameters of \(m.cls.javaName).\(m.name) names \(real.names.count) parameters for a method of \(m.params.count)")
            }
            let arr = try vm.newArray("[" + PARAMETER, m.params.count)
            for i in 0..<m.params.count {
                let o = try vm.new(PARAMETER)
                o.peer = ParamPeer(exec: exec, method: m, index: i, name: real?.names[i] ?? "arg\(i)", flags: real?.flags[i] ?? 0, real: real != nil)
                arr.refs[i] = o
            }
            return arr
        }
    }
    private static var parameterFactory: ((VM, JObject, JMethod) throws -> JArray)?

    /// Executable.getParameters / getExceptionTypes / getGenericExceptionTypes (registered into Method and Constructor).
    static func executableMembers(_ d: Framework.Def) {
        func m(_ v: Value) -> JMethod { v.obj!.peer as! JMethod }
        d.m("getParameters()[\(PARAMETER)") { vm, a in .ref(try parameterFactory!(vm, a[0].obj!, m(a[0]))) }
        d.m("hasRealParameterData()Z") { _, a in .z(methodParameters(m(a[0])) != nil) }
        d.m("getExceptionTypes()[\(CLASS)") { vm, a in .ref(try Reflection.classArray(vm, declaredThrows(m(a[0])))) }
    }

    // MARK: proxy classes

    static func proxyClass(_ vm: VM, _ classObjects: [JObject?]) throws -> JClass {
        var ifaces: [JClass] = []
        for o in classObjects {
            guard let k = o?.peer as? JClass else { throw try vm.npe("interface is null") }
            guard k.isInterface || k.isPhantom else {
                throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "\(k.javaName) is not an interface")
            }
            ifaces.append(k)
        }
        let key = ifaces.map(\.name).joined(separator: ",")
        if let c = proxyClasses[key] { return c }
        let c = JClass(name: "L$Proxy\(proxyClasses.count);")
        let base = try vm.cls(PROXY)
        c.superclass = base
        c.interfaces = ifaces
        c.access = 0x11
        c.instanceSlots = base.instanceSlots
        c.initState = 2
        c.isFramework = true

        func add(_ target: JMethod, _ ret: String) {
            let fwd = JMethod(cls: c, name: target.name, desc: target.desc, isStatic: false) { vm, a in
                try invoke(vm, a, target, ret)
            }
            c.methods[fwd.key] = fwd; c.methodOrder.append(fwd)
        }
        let object = try vm.cls(OBJ)
        for sig in ["hashCode()I", "equals(Ljava/lang/Object;)Z", "toString()Ljava/lang/String;"] {
            if let om = object.methods[sig] { add(om, om.ret) }
        }
        var seen = Set<ObjectIdentifier>()
        func walk(_ k: JClass) {
            guard seen.insert(ObjectIdentifier(k)).inserted else { return }
            let ms = k.methodOrder.isEmpty ? Array(k.methods.values) : k.methodOrder
            for jm in ms where !jm.isStatic && !jm.name.hasPrefix("<") && c.methods[jm.key] == nil { add(jm, jm.ret) }
            k.interfaces.forEach(walk)
        }
        ifaces.forEach(walk)
        proxyClasses[key] = c
        return c
    }

    private static func invoke(_ vm: VM, _ a: [Value], _ target: JMethod, _ ret: String) throws -> Value {
        guard let proxy = a[0].obj, let handler = (proxy.peer as? Handler)?.h else { throw try vm.npe("proxy without handler") }
        let methodObject = try Reflection.methodObject(vm, target)
        var boxed: JArray? = nil
        if !target.params.isEmpty {
            let arr = try vm.newArray("[" + OBJ, target.params.count)
            for (i, t) in target.params.enumerated() { arr.refs[i] = try Reflection.box(vm, a[i + 1], t) }
            boxed = arr
        }
        let result: Value
        do {
            result = try vm.callVirtual(handler, "invoke", "(\(OBJ)\(M)[\(OBJ))\(OBJ)", [.ref(proxy), .ref(methodObject), .ref(boxed)])
        } catch let e as JavaException {
            let runtime = try vm.cls("Ljava/lang/RuntimeException;"), error = try vm.cls("Ljava/lang/Error;")
            let t = e.obj.cls
            if !t.isSubclass(of: runtime) && !t.isSubclass(of: error) {
                let declared = try declaredThrows(target).map { try vm.cls($0) }
                if !declared.contains(where: { t.isSubclass(of: $0) }) {
                    let w = try vm.javaException(UNDECLARED)
                    w.obj.setRef("undeclaredThrowable", e.obj); w.obj.setRef("cause", e.obj)
                    throw w
                }
            }
            throw e
        }
        if ret == "V" { return .void }
        if ret.count == 1 {
            guard result.obj != nil else {
                throw try vm.npe("null returned from invocation handler for primitive \(ret)")
            }
            return try Reflection.unbox(vm, result.obj, ret)
        }
        if let o = result.obj, !o.cls.isSubclass(of: try vm.cls(ret)) {
            throw try vm.javaException("Ljava/lang/ClassCastException;", "\(o.cls.javaName) cannot be cast to \(try vm.cls(ret).javaName)")
        }
        return result
    }
}
