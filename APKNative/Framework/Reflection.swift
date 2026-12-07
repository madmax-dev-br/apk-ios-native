import Foundation

/// java.lang.reflect: Field, Method, Constructor and Class's member lookups, over the VM's class model.
/// Values cross as boxes, as in the JDK (Integer for int, ...); a throw inside Method.invoke arrives wrapped in
/// InvocationTargetException. Annotations come from the DEX (see Annotations).
enum Reflection {
    final class FieldInfo { let owner: JClass; let name: String; let field: JClass.Field; let isStatic: Bool
        init(owner: JClass, name: String, field: JClass.Field, isStatic: Bool) { self.owner = owner; self.name = name; self.field = field; self.isStatic = isStatic }
    }

    static let F = "Ljava/lang/reflect/Field;", M = "Ljava/lang/reflect/Method;", C = "Ljava/lang/reflect/Constructor;"

    // MARK: boxing

    static func box(_ vm: VM, _ v: Value, _ type: String) throws -> JObject? {
        let (cls, sig): (String, String)
        switch type {
        case "I": (cls, sig) = ("Ljava/lang/Integer;", "I")
        case "J": (cls, sig) = ("Ljava/lang/Long;", "J")
        case "Z": (cls, sig) = ("Ljava/lang/Boolean;", "Z")
        case "B": (cls, sig) = ("Ljava/lang/Byte;", "B")
        case "S": (cls, sig) = ("Ljava/lang/Short;", "S")
        case "C": (cls, sig) = ("Ljava/lang/Character;", "C")
        case "F": (cls, sig) = ("Ljava/lang/Float;", "F")
        case "D": (cls, sig) = ("Ljava/lang/Double;", "D")
        case "V": return nil
        default: return v.obj
        }
        return try vm.callStatic(vm.cls(cls), "valueOf", "(\(sig))\(cls)", [v]).obj
    }

    static func unbox(_ vm: VM, _ o: JObject?, _ type: String) throws -> Value {
        guard type.count == 1 else { return .ref(o) }
        guard let o else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "null for primitive \(type)") }
        let bits = o.prims.first ?? 0
        let src = o.cls.name
        // widening as Method.invoke allows (Integer to long, Float to double ...)
        let asDouble: Double
        switch src {
        case "Ljava/lang/Float;": asDouble = Double(Float(bitPattern: UInt32(truncatingIfNeeded: bits)))
        case "Ljava/lang/Double;": asDouble = Double(bitPattern: UInt64(bitPattern: bits))
        default: asDouble = Double(bits)
        }
        switch type {
        case "J": return .j(src == "Ljava/lang/Float;" || src == "Ljava/lang/Double;" ? Int64(asDouble) : bits)
        case "F": return .f(Float(asDouble))
        case "D": return .d(asDouble)
        default: return .i(Int32(truncatingIfNeeded: bits))
        }
    }

    // MARK: making reflection objects

    static func fieldObject(_ vm: VM, _ info: FieldInfo) throws -> JObject {
        let f = try vm.new(F)
        f.setRef("declaringClass", try vm.classObject(info.owner))
        f.setRef("name", vm.string(info.name))
        f.setRef("type", try vm.classObject(vm.cls(info.field.type)))
        f.setInt("modifiers", info.field.access & 0xffff | (info.isStatic ? 0x8 : 0))
        f.peer = info
        return f
    }

    static func methodObject(_ vm: VM, _ m: JMethod) throws -> JObject {
        let o = try vm.new(m.name == "<init>" ? C : M)
        o.setRef("declaringClass", try vm.classObject(m.cls))
        o.setRef("name", vm.string(m.name))
        o.setInt("modifiers", m.access & 0xffff)
        o.peer = m
        return o
    }

    static func classArray(_ vm: VM, _ descs: [String]) throws -> JArray {
        let a = try vm.newArray("[Ljava/lang/Class;", descs.count)
        for (i, d) in descs.enumerated() { a.refs[i] = try vm.classObject(vm.cls(d)) }
        return a
    }

    static func descriptor(_ classes: JObject?) -> String {
        guard let arr = classes as? JArray else { return "" }
        return arr.refs.map { ($0?.peer as? JClass)?.name ?? "?" }.joined()
    }

    static func declaredFields(_ c: JClass) -> [FieldInfo] {
        c.fieldOrder.compactMap { e in
            if e.isStatic { return c.staticFields[e.name].map { FieldInfo(owner: c, name: e.name, field: $0, isStatic: true) } }
            return c.instanceFields[e.name].map { FieldInfo(owner: c, name: e.name, field: $0, isStatic: false) }
        }
    }

    static func declaredMethods(_ c: JClass, constructors: Bool) -> [JMethod] {
        c.methodOrder.filter { constructors ? $0.name == "<init>" : ($0.name != "<init>" && $0.name != "<clinit>") }
    }

    // MARK: bridges

    static func register(_ fw: Framework) {
        fw.define("Ljava/lang/reflect/AccessibleObject;", interfaces: ["Ljava/lang/reflect/AnnotatedElement;"]) { d in
            d.fields = [("accessible", "Z")]
            d.m("setAccessible(Z)V") { _, a in a[0].obj!.setInt("accessible", a[1].int); return .void }
            d.m("isAccessible()Z") { _, a in .i(a[0].obj!.int("accessible")) }
            d.m("trySetAccessible()Z") { _, a in a[0].obj!.setInt("accessible", 1); return .z(true) }
            d.m("canAccess(Ljava/lang/Object;)Z") { _, _ in .z(true) }
            annotationQueries(d)
        }
        fw.interface("Ljava/lang/reflect/AnnotatedElement;")
        fw.interface("Ljava/lang/reflect/Member;", "getName()Ljava/lang/String;", "getModifiers()I", "getDeclaringClass()Ljava/lang/Class;")
        fw.interface("Ljava/lang/reflect/GenericDeclaration;")

        fw.define(F, "Ljava/lang/reflect/AccessibleObject;", interfaces: ["Ljava/lang/reflect/Member;"]) { d in
            d.fields = [("declaringClass", "Ljava/lang/Class;"), ("name", "Ljava/lang/String;"), ("type", "Ljava/lang/Class;"), ("modifiers", "I")]
            func info(_ v: Value) -> FieldInfo { v.obj!.peer as! FieldInfo }
            d.m("getName()Ljava/lang/String;") { _, a in .ref(a[0].obj!.refField("name")) }
            d.m("getType()Ljava/lang/Class;") { _, a in .ref(a[0].obj!.refField("type")) }
            d.m("getGenericType()Ljava/lang/reflect/Type;") { _, a in .ref(a[0].obj!.refField("type")) }
            d.m("getDeclaringClass()Ljava/lang/Class;") { _, a in .ref(a[0].obj!.refField("declaringClass")) }
            d.m("getModifiers()I") { _, a in .i(a[0].obj!.int("modifiers")) }
            d.m("isSynthetic()Z") { _, a in .z(a[0].obj!.int("modifiers") & 0x1000 != 0) }
            d.m("isEnumConstant()Z") { _, a in .z(a[0].obj!.int("modifiers") & 0x4000 != 0) }
            d.m("hashCode()I") { _, a in .i(Int32(truncatingIfNeeded: info(a[0]).owner.name.hashValue ^ info(a[0]).name.hashValue)) }
            d.m("equals(Ljava/lang/Object;)Z") { _, a in
                guard let o = a[1].obj?.peer as? FieldInfo else { return .z(false) }
                return .z(o.owner === info(a[0]).owner && o.name == info(a[0]).name)
            }
            d.m("toString()Ljava/lang/String;") { vm, a in let i = info(a[0]); return vm.jstr("\(try vm.cls(i.field.type).javaName) \(i.owner.javaName).\(i.name)") }

            func read(_ vm: VM, _ i: FieldInfo, _ target: JObject?) throws -> Value {
                let t = i.field.type, isRef = t.count > 1
                if i.isStatic {
                    try vm.ensureInit(i.owner)
                    if isRef { return .ref(i.owner.staticRefs[i.field.slot]) }
                    return primValue(i.owner.staticPrims[i.field.slot], t)
                }
                guard let o = target else { throw try vm.npe("Field.get on null for \(i.name)") }
                guard o.cls.isSubclass(of: i.owner) else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "object is not an instance of \(i.owner.javaName)") }
                return isRef ? .ref(o.refs[i.field.slot]) : primValue(o.prims[i.field.slot], t)
            }
            func write(_ vm: VM, _ i: FieldInfo, _ target: JObject?, _ v: Value) throws {
                let t = i.field.type, isRef = t.count > 1
                let bits: Int64
                switch v { case .j(let x): bits = x; case .f(let x): bits = Int64(Int32(bitPattern: x.bitPattern)); case .d(let x): bits = Int64(bitPattern: x.bitPattern); default: bits = Int64(v.int) }
                if i.isStatic {
                    try vm.ensureInit(i.owner)
                    if isRef { i.owner.staticRefs[i.field.slot] = v.obj } else { i.owner.staticPrims[i.field.slot] = bits }
                    return
                }
                guard let o = target else { throw try vm.npe("Field.set on null for \(i.name)") }
                if isRef { o.refs[i.field.slot] = v.obj } else { o.prims[i.field.slot] = bits }
            }
            d.m("get(Ljava/lang/Object;)Ljava/lang/Object;") { vm, a in
                let i = info(a[0]); return .ref(try box(vm, try read(vm, i, a[1].obj), i.field.type))
            }
            d.m("set(Ljava/lang/Object;Ljava/lang/Object;)V") { vm, a in
                let i = info(a[0]); try write(vm, i, a[1].obj, try unbox(vm, a[2].obj, i.field.type)); return .void
            }
            for (t, n) in [("I", "Int"), ("J", "Long"), ("Z", "Boolean"), ("B", "Byte"), ("S", "Short"), ("C", "Char"), ("F", "Float"), ("D", "Double")] {
                d.m("get\(n)(Ljava/lang/Object;)\(t)") { vm, a in
                    let i = info(a[0]); let v = try read(vm, i, a[1].obj)
                    if i.field.type.count > 1 { return try unbox(vm, v.obj, t) }
                    return v
                }
                d.m("set\(n)(Ljava/lang/Object;\(t))V") { vm, a in try write(vm, info(a[0]), a[1].obj, a[2]); return .void }
            }
        }

        for name in [M, C] {
            let isCtor = name == C
            fw.define(name, "Ljava/lang/reflect/Executable;", interfaces: ["Ljava/lang/reflect/Member;", "Ljava/lang/reflect/GenericDeclaration;"]) { d in
                d.fields = [("declaringClass", "Ljava/lang/Class;"), ("name", "Ljava/lang/String;"), ("modifiers", "I")]
                func m(_ v: Value) -> JMethod { v.obj!.peer as! JMethod }
                d.m("getName()Ljava/lang/String;") { vm, a in isCtor ? vm.jstr(m(a[0]).cls.javaName) : .ref(a[0].obj!.refField("name")) }
                d.m("getDeclaringClass()Ljava/lang/Class;") { _, a in .ref(a[0].obj!.refField("declaringClass")) }
                d.m("getModifiers()I") { _, a in .i(a[0].obj!.int("modifiers")) }
                d.m("getParameterTypes()[Ljava/lang/Class;") { vm, a in .ref(try classArray(vm, m(a[0]).params)) }
                d.m("getGenericParameterTypes()[Ljava/lang/reflect/Type;") { vm, a in .ref(try classArray(vm, m(a[0]).params)) }
                d.m("getParameterCount()I") { _, a in .i(Int32(m(a[0]).params.count)) }
                d.m("getExceptionTypes()[Ljava/lang/Class;") { vm, _ in .ref(try classArray(vm, [])) }
                d.m("isVarArgs()Z") { _, a in .z(m(a[0]).access & 0x80 != 0) }
                d.m("isSynthetic()Z") { _, a in .z(m(a[0]).access & 0x1000 != 0) }
                d.m("isBridge()Z") { _, a in .z(m(a[0]).access & 0x40 != 0) }
                d.m("isDefault()Z") { _, a in .z(m(a[0]).cls.isInterface && m(a[0]).access & 0x400 == 0 && !m(a[0]).isStatic) }
                d.m("hashCode()I") { _, a in .i(Int32(truncatingIfNeeded: m(a[0]).cls.name.hashValue ^ m(a[0]).key.hashValue)) }
                d.m("equals(Ljava/lang/Object;)Z") { _, a in .z((a[1].obj?.peer as? JMethod) === m(a[0])) }
                d.m("toString()Ljava/lang/String;") { vm, a in vm.jstr(m(a[0]).pretty) }
                d.m("getParameterAnnotations()[[Ljava/lang/annotation/Annotation;") { vm, a in
                    let sets = Annotations.ofParameters(m(a[0]))
                    let arr = try vm.newArray("[[Ljava/lang/annotation/Annotation;", sets.count)
                    for (i, set) in sets.enumerated() { arr.refs[i] = try Annotations.array(vm, try Annotations.objects(vm, set)) }
                    return .ref(arr)
                }
                func args(_ vm: VM, _ jm: JMethod, _ arr: JObject?) throws -> [Value] {
                    let list = (arr as? JArray)?.refs ?? []
                    guard list.count == jm.params.count else {
                        throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "wrong number of arguments: \(list.count) expected: \(jm.params.count)")
                    }
                    return try zip(list, jm.params).map { try unbox(vm, $0, $1) }
                }
                func call(_ vm: VM, _ body: () throws -> Value) throws -> Value {
                    do { return try body() } catch let e as JavaException {
                        let ite = try vm.new("Ljava/lang/reflect/InvocationTargetException;")
                        ite.setRef("cause", e.obj); ite.setRef("target", e.obj)
                        throw JavaException(obj: ite)
                    }
                }
                if isCtor {
                    d.m("newInstance([Ljava/lang/Object;)Ljava/lang/Object;") { vm, a in
                        let jm = m(a[0])
                        if jm.cls.access & 0x400 != 0 { throw try vm.javaException("Ljava/lang/InstantiationException;", jm.cls.javaName) }
                        let o = try vm.new(jm.cls)
                        let vals = try args(vm, jm, a[1].obj)
                        _ = try call(vm) { try vm.invoke(jm, [.ref(o)] + vals) }
                        return .ref(o)
                    }
                } else {
                    d.m("getReturnType()Ljava/lang/Class;") { vm, a in .ref(try vm.classObject(vm.cls(m(a[0]).ret))) }
                    d.m("getGenericReturnType()Ljava/lang/reflect/Type;") { vm, a in .ref(try vm.classObject(vm.cls(m(a[0]).ret))) }
                    d.m("getDefaultValue()Ljava/lang/Object;") { _, _ in .null }
                    d.m("invoke(Ljava/lang/Object;[Ljava/lang/Object;)Ljava/lang/Object;") { vm, a in
                        let jm = m(a[0])
                        let vals = try args(vm, jm, a[2].obj)
                        let r: Value
                        if jm.isStatic {
                            try vm.ensureInit(jm.cls)
                            r = try call(vm) { try vm.invoke(jm, vals) }
                        } else {
                            guard let target = a[1].obj else { throw try vm.npe("Method.invoke on null for \(jm.name)") }
                            let impl = (jm.access & 0x2 != 0) ? jm : (target.cls.findVirtual(jm.key) ?? jm)   // private: no dispatch
                            r = try call(vm) { try vm.invoke(impl, [.ref(target)] + vals) }
                        }
                        return .ref(try box(vm, r, jm.ret))
                    }
                }
            }
        }
        fw.define("Ljava/lang/reflect/Executable;", "Ljava/lang/reflect/AccessibleObject;") { _ in }
        fw.define("Ljava/lang/reflect/InvocationTargetException;", "Ljava/lang/ReflectiveOperationException;") { d in
            d.fields = [("target", "Ljava/lang/Throwable;")]
            d.m("getTargetException()Ljava/lang/Throwable;") { _, a in .ref(a[0].obj!.refField("target")) }
            d.m("getCause()Ljava/lang/Throwable;") { _, a in .ref(a[0].obj!.refField("target")) }
        }
        fw.define("Ljava/lang/reflect/Modifier;") { d in
            for (n, bit) in [("isPublic", 0x1), ("isPrivate", 0x2), ("isProtected", 0x4), ("isStatic", 0x8), ("isFinal", 0x10),
                             ("isSynchronized", 0x20), ("isVolatile", 0x40), ("isTransient", 0x80), ("isNative", 0x100),
                             ("isInterface", 0x200), ("isAbstract", 0x400), ("isStrict", 0x800)] {
                d.s("\(n)(I)Z") { _, a in .z(a[0].int & Int32(bit) != 0) }
            }
            d.s("toString(I)Ljava/lang/String;") { vm, a in
                let names = [(0x1, "public"), (0x4, "protected"), (0x2, "private"), (0x400, "abstract"), (0x8, "static"), (0x10, "final"),
                             (0x80, "transient"), (0x40, "volatile"), (0x20, "synchronized"), (0x100, "native"), (0x800, "strictfp"), (0x200, "interface")]
                return vm.jstr(names.filter { a[0].int & Int32($0.0) != 0 }.map(\.1).joined(separator: " "))
            }
        }
    }

    static func primValue(_ bits: Int64, _ t: String) -> Value {
        switch t {
        case "J": return .j(bits)
        case "F": return .f(Float(bitPattern: UInt32(truncatingIfNeeded: bits)))
        case "D": return .d(Double(bitPattern: UInt64(bitPattern: bits)))
        default: return .i(Int32(truncatingIfNeeded: bits))
        }
    }

    /// The DEX annotations of a reflective receiver: a Class (JClass peer), Method/Constructor (JMethod) or Field.
    static func annotationsOf(_ o: JObject?) -> [DexAnnotation] {
        switch o?.peer {
        case let c as JClass: return Annotations.ofClass(c)
        case let m as JMethod: return Annotations.ofMethod(m)
        case let f as FieldInfo: return Annotations.ofField(f.owner, f.name)
        default: return []
        }
    }

    /// Annotation queries, answered from the DEX's runtime-visible annotations.
    static func annotationQueries(_ d: Framework.Def) {
        let A = "Ljava/lang/annotation/Annotation;"
        d.m("getAnnotation(Ljava/lang/Class;)\(A)") { vm, a in
            .ref(try Annotations.find(vm, annotationsOf(a[0].obj), a[1].obj?.peer as? JClass))
        }
        d.m("getDeclaredAnnotation(Ljava/lang/Class;)\(A)") { vm, a in
            .ref(try Annotations.find(vm, annotationsOf(a[0].obj), a[1].obj?.peer as? JClass))
        }
        d.m("isAnnotationPresent(Ljava/lang/Class;)Z") { _, a in
            guard let t = a[1].obj?.peer as? JClass else { return .z(false) }
            return .z(annotationsOf(a[0].obj).contains { $0.visibility == DexAnnotation.RUNTIME && $0.type == t.name })
        }
        d.m("getAnnotations()[\(A)") { vm, a in .ref(try Annotations.array(vm, try Annotations.objects(vm, annotationsOf(a[0].obj)))) }
        d.m("getDeclaredAnnotations()[\(A)") { vm, a in .ref(try Annotations.array(vm, try Annotations.objects(vm, annotationsOf(a[0].obj)))) }
        d.m("getAnnotationsByType(Ljava/lang/Class;)[\(A)") { vm, a in
            guard let t = a[1].obj?.peer as? JClass else { return .ref(try vm.newArray("[\(A)", 0)) }
            let list = annotationsOf(a[0].obj).filter { $0.type == t.name }
            return .ref(try Annotations.array(vm, try Annotations.objects(vm, list), type: "[" + t.name))
        }
        d.m("getDeclaredAnnotationsByType(Ljava/lang/Class;)[\(A)") { vm, a in
            guard let t = a[1].obj?.peer as? JClass else { return .ref(try vm.newArray("[\(A)", 0)) }
            let list = annotationsOf(a[0].obj).filter { $0.type == t.name }
            return .ref(try Annotations.array(vm, try Annotations.objects(vm, list), type: "[" + t.name))
        }
    }

    /// Class's member lookups (registered into the Class bridge).
    static func classMembers(_ d: Framework.Def) {
        func c(_ v: Value) -> JClass { v.obj!.peer as! JClass }
        func noSuch(_ vm: VM, _ kind: String, _ what: String) throws -> JavaException {
            try vm.javaException("Ljava/lang/NoSuch\(kind)Exception;", what)
        }
        annotationQueries(d)
        d.m("getDeclaredField(Ljava/lang/String;)Ljava/lang/reflect/Field;") { vm, a in
            let k = c(a[0]), n = vm.str(a[1]) ?? ""
            guard let i = declaredFields(k).first(where: { $0.name == n }) else { throw try noSuch(vm, "Field", n) }
            return .ref(try fieldObject(vm, i))
        }
        d.m("getDeclaredFields()[Ljava/lang/reflect/Field;") { vm, a in
            let list = declaredFields(c(a[0]))
            let arr = try vm.newArray("[Ljava/lang/reflect/Field;", list.count)
            for (i, f) in list.enumerated() { arr.refs[i] = try fieldObject(vm, f) }
            return .ref(arr)
        }
        func publicFields(_ k: JClass) -> [FieldInfo] {
            var out: [FieldInfo] = []
            var seen = Set<ObjectIdentifier>()
            func walk(_ k: JClass) {
                guard seen.insert(ObjectIdentifier(k)).inserted else { return }
                out += declaredFields(k).filter { $0.field.access & 0x1 != 0 }
                k.interfaces.forEach(walk)
                if let s = k.superclass { walk(s) }
            }
            walk(k)
            return out
        }
        d.m("getField(Ljava/lang/String;)Ljava/lang/reflect/Field;") { vm, a in
            let n = vm.str(a[1]) ?? ""
            guard let i = publicFields(c(a[0])).first(where: { $0.name == n }) else { throw try noSuch(vm, "Field", n) }
            return .ref(try fieldObject(vm, i))
        }
        d.m("getFields()[Ljava/lang/reflect/Field;") { vm, a in
            let list = publicFields(c(a[0]))
            let arr = try vm.newArray("[Ljava/lang/reflect/Field;", list.count)
            for (i, f) in list.enumerated() { arr.refs[i] = try fieldObject(vm, f) }
            return .ref(arr)
        }
        d.m("getDeclaredMethod(Ljava/lang/String;[Ljava/lang/Class;)Ljava/lang/reflect/Method;") { vm, a in
            let n = vm.str(a[1]) ?? "", p = "(" + descriptor(a[2].obj) + ")"
            guard let m = declaredMethods(c(a[0]), constructors: false).first(where: { $0.name == n && $0.desc.hasPrefix(p) }) else {
                throw try noSuch(vm, "Method", "\(c(a[0]).javaName).\(n)\(p)")
            }
            return .ref(try methodObject(vm, m))
        }
        d.m("getDeclaredMethods()[Ljava/lang/reflect/Method;") { vm, a in
            let list = declaredMethods(c(a[0]), constructors: false)
            let arr = try vm.newArray("[Ljava/lang/reflect/Method;", list.count)
            for (i, m) in list.enumerated() { arr.refs[i] = try methodObject(vm, m) }
            return .ref(arr)
        }
        func publicMethods(_ k: JClass) -> [JMethod] {
            var out: [JMethod] = [], keys = Set<String>()
            var seen = Set<ObjectIdentifier>()
            func walk(_ k: JClass) {
                guard seen.insert(ObjectIdentifier(k)).inserted else { return }
                for m in declaredMethods(k, constructors: false) where m.access & 0x1 != 0 && keys.insert(m.key).inserted { out.append(m) }
                if let s = k.superclass { walk(s) }
                k.interfaces.forEach(walk)
            }
            walk(k)
            return out
        }
        d.m("getMethod(Ljava/lang/String;[Ljava/lang/Class;)Ljava/lang/reflect/Method;") { vm, a in
            let n = vm.str(a[1]) ?? "", p = "(" + descriptor(a[2].obj) + ")"
            guard let m = publicMethods(c(a[0])).first(where: { $0.name == n && $0.desc.hasPrefix(p) }) else {
                throw try noSuch(vm, "Method", "\(c(a[0]).javaName).\(n)\(p)")
            }
            return .ref(try methodObject(vm, m))
        }
        d.m("getMethods()[Ljava/lang/reflect/Method;") { vm, a in
            let list = publicMethods(c(a[0]))
            let arr = try vm.newArray("[Ljava/lang/reflect/Method;", list.count)
            for (i, m) in list.enumerated() { arr.refs[i] = try methodObject(vm, m) }
            return .ref(arr)
        }
        let ctor: NativeFn = { vm, a in
            let p = "(" + descriptor(a[1].obj) + ")V"
            guard let m = declaredMethods(c(a[0]), constructors: true).first(where: { $0.desc == p }) else {
                throw try noSuch(vm, "Method", "\(c(a[0]).javaName).<init>\(p)")
            }
            return .ref(try methodObject(vm, m))
        }
        d.m("getDeclaredConstructor([Ljava/lang/Class;)Ljava/lang/reflect/Constructor;", ctor)
        d.m("getConstructor([Ljava/lang/Class;)Ljava/lang/reflect/Constructor;", ctor)
        let ctors: NativeFn = { vm, a in
            let list = declaredMethods(c(a[0]), constructors: true)
            let arr = try vm.newArray("[Ljava/lang/reflect/Constructor;", list.count)
            for (i, m) in list.enumerated() { arr.refs[i] = try methodObject(vm, m) }
            return .ref(arr)
        }
        d.m("getDeclaredConstructors()[Ljava/lang/reflect/Constructor;", ctors)
        d.m("getConstructors()[Ljava/lang/reflect/Constructor;", ctors)
    }
}
