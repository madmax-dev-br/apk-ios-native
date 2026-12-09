import Foundation

/// java.lang (and the few java.* classes apps reach first), with the JDK's observable behavior.
enum JavaLang {
    static let O = "Ljava/lang/Object;", S = "Ljava/lang/String;", CS = "Ljava/lang/CharSequence;", SB = "Ljava/lang/StringBuilder;"

    static func identityHash(_ o: JObject) -> Int32 { Int32(truncatingIfNeeded: ObjectIdentifier(o).hashValue >> 4) & 0x7fffffff }

    static func javaHash(_ s: JString) -> Int32 { s.utf16.reduce(Int32(0)) { $0 &* 31 &+ Int32($1) } }

    static func format(float f: Float) -> String { format(double: Double(f), single: true) }
    /// Double.toString / Float.toString: shortest representation, always with a fraction or an exponent.
    static func format(double d: Double, single: Bool = false) -> String {
        if d.isNaN { return "NaN" }
        if d.isInfinite { return d > 0 ? "Infinity" : "-Infinity" }
        if d == 0 { return d.sign == .minus ? "-0.0" : "0.0" }
        let a = abs(d)
        if a >= 1e-3 && a < 1e7 {
            let s = single ? "\(Float(d))" : "\(d)"
            return s.contains(".") || s.contains("e") ? s : s + ".0"
        }
        var s = single ? "\(Float(d))" : "\(d)"        // Swift: 1e+20 / 1.5e-05
        if let e = s.firstIndex(of: "e") {
            var mant = String(s[..<e]); var exp = String(s[s.index(after: e)...])
            if !mant.contains(".") { mant += ".0" }
            if exp.hasPrefix("+") { exp.removeFirst() }
            if exp.hasPrefix("-0") { exp = "-" + exp.dropFirst(2) } else if exp.hasPrefix("0") { exp.removeFirst() }
            s = mant + "E" + exp
        }
        return s
    }

    static func register(_ fw: Framework) {
        fw.define(O) { d in
            d.noop("<init>()V", "finalize()V")
            JavaThreads.objectMonitorMethods(d)
            d.m("toString()Ljava/lang/String;") { vm, a in
                vm.jstr("\(a[0].obj!.cls.javaName)@\(String(identityHash(a[0].obj!), radix: 16))")
            }
            d.m("hashCode()I") { _, a in .i(identityHash(a[0].obj!)) }
            d.m("equals(Ljava/lang/Object;)Z") { _, a in .z(a[0].obj === a[1].obj) }
            d.m("getClass()Ljava/lang/Class;") { vm, a in .ref(try vm.classObject(a[0].obj!.cls)) }
            d.m("clone()Ljava/lang/Object;") { vm, a in
                let o = a[0].obj!
                if let arr = o as? JArray {
                    let c = JArray(cls: arr.cls, length: arr.length); c.prims = arr.prims; c.refs = arr.refs; return .ref(c)
                }
                let c = JObject(cls: o.cls); c.prims = o.prims; c.refs = o.refs; return .ref(c)
            }
        }
        for i in ["Ljava/lang/Cloneable;", "Ljava/io/Serializable;", "Ljava/lang/annotation/Annotation;", "Ljava/lang/reflect/Type;"] { fw.interface(i) }
        fw.interface("Ljava/lang/Runnable;", "run()V")
        fw.interface("Ljava/lang/Comparable;", "compareTo(Ljava/lang/Object;)I")
        fw.interface("Ljava/lang/AutoCloseable;", "close()V")
        fw.interface("Ljava/io/Closeable;", extends: ["Ljava/lang/AutoCloseable;"], "close()V")
        fw.interface("Ljava/lang/Iterable;", "iterator()Ljava/util/Iterator;")
        fw.interface("Ljava/util/Iterator;", "hasNext()Z", "next()Ljava/lang/Object;")
        fw.interface(CS, "length()I", "charAt(I)C", "toString()Ljava/lang/String;", "subSequence(II)Ljava/lang/CharSequence;")
        fw.interface("Ljava/lang/Appendable;")

        fw.define(S, O, interfaces: [CS, "Ljava/lang/Comparable;", "Ljava/io/Serializable;"]) { d in
            func s(_ v: Value) -> JString { v.obj as! JString }
            d.m("length()I") { _, a in .i(Int32(s(a[0]).utf16.count)) }
            d.m("isEmpty()Z") { _, a in .z(s(a[0]).value.isEmpty) }
            d.m("charAt(I)C") { vm, a in
                let u = s(a[0]).utf16, i = Int(a[1].int)
                guard i >= 0, i < u.count else { throw try vm.javaException("Ljava/lang/StringIndexOutOfBoundsException;", "index=\(i) length=\(u.count)") }
                return .i(Int32(u[i]))
            }
            d.m("toString()Ljava/lang/String;") { _, a in a[0] }
            d.m("intern()Ljava/lang/String;") { _, a in a[0] }
            d.m("hashCode()I") { _, a in .i(javaHash(s(a[0]))) }
            d.m("equals(Ljava/lang/Object;)Z") { _, a in .z((a[1].obj as? JString)?.value == s(a[0]).value) }
            d.m("equalsIgnoreCase(Ljava/lang/String;)Z") { _, a in .z((a[1].obj as? JString)?.value.lowercased() == s(a[0]).value.lowercased()) }
            d.m("contentEquals(Ljava/lang/CharSequence;)Z") { vm, a in .z(try vm.text(a[1]) == s(a[0]).value) }
            d.m("compareTo(Ljava/lang/String;)I") { _, a in
                let x = s(a[0]).utf16, y = (a[1].obj as! JString).utf16
                for i in 0..<min(x.count, y.count) where x[i] != y[i] { return .i(Int32(x[i]) - Int32(y[i])) }
                return .i(Int32(x.count - y.count))
            }
            d.m("compareTo(Ljava/lang/Object;)I") { vm, a in try vm.callVirtual(a[0].obj!, "compareTo", "(Ljava/lang/String;)I", [a[1]]) }
            func indexOf(_ hay: [UInt16], _ needle: [UInt16], from: Int) -> Int32 {
                if needle.isEmpty { return Int32(min(max(from, 0), hay.count)) }
                var i = max(from, 0)
                while i + needle.count <= hay.count { if Array(hay[i..<(i + needle.count)]) == needle { return Int32(i) }; i += 1 }
                return -1
            }
            d.m("indexOf(Ljava/lang/String;)I") { _, a in .i(indexOf(s(a[0]).utf16, (a[1].obj as! JString).utf16, from: 0)) }
            d.m("indexOf(Ljava/lang/String;I)I") { _, a in .i(indexOf(s(a[0]).utf16, (a[1].obj as! JString).utf16, from: Int(a[2].int))) }
            d.m("indexOf(I)I") { _, a in .i(Int32(s(a[0]).utf16.firstIndex(of: UInt16(truncatingIfNeeded: a[1].int)) ?? -1)) }
            d.m("indexOf(II)I") { _, a in
                let u = s(a[0]).utf16, from = max(0, Int(a[2].int))
                guard from < u.count else { return .i(-1) }
                return .i(Int32(u[from...].firstIndex(of: UInt16(truncatingIfNeeded: a[1].int)) ?? -1))
            }
            d.m("lastIndexOf(I)I") { _, a in .i(Int32(s(a[0]).utf16.lastIndex(of: UInt16(truncatingIfNeeded: a[1].int)) ?? -1)) }
            d.m("contains(Ljava/lang/CharSequence;)Z") { vm, a in
                .z(indexOf(s(a[0]).utf16, Array((try vm.text(a[1]) ?? "").utf16), from: 0) >= 0)
            }
            d.m("startsWith(Ljava/lang/String;)Z") { _, a in .z(s(a[0]).utf16.starts(with: (a[1].obj as! JString).utf16)) }
            d.m("endsWith(Ljava/lang/String;)Z") { _, a in .z(s(a[0]).utf16.reversed().starts(with: (a[1].obj as! JString).utf16.reversed())) }
            func sub(_ vm: VM, _ str: JString, _ b: Int, _ e: Int) throws -> Value {
                let u = str.utf16
                guard b >= 0, e <= u.count, b <= e else { throw try vm.javaException("Ljava/lang/StringIndexOutOfBoundsException;", "begin \(b), end \(e), length \(u.count)") }
                return vm.jstr(String(decoding: u[b..<e], as: UTF16.self))
            }
            d.m("substring(I)Ljava/lang/String;") { vm, a in try sub(vm, s(a[0]), Int(a[1].int), s(a[0]).utf16.count) }
            d.m("substring(II)Ljava/lang/String;") { vm, a in try sub(vm, s(a[0]), Int(a[1].int), Int(a[2].int)) }
            d.m("subSequence(II)Ljava/lang/CharSequence;") { vm, a in try sub(vm, s(a[0]), Int(a[1].int), Int(a[2].int)) }
            d.m("concat(Ljava/lang/String;)Ljava/lang/String;") { vm, a in vm.jstr(s(a[0]).value + (a[1].obj as! JString).value) }
            d.m("trim()Ljava/lang/String;") { vm, a in vm.jstr(s(a[0]).value.trimmingCharacters(in: CharacterSet(charactersIn: Unicode.Scalar(0)...Unicode.Scalar(32)))) }
            d.m("toUpperCase()Ljava/lang/String;") { vm, a in vm.jstr(s(a[0]).value.uppercased()) }
            d.m("toLowerCase()Ljava/lang/String;") { vm, a in vm.jstr(s(a[0]).value.lowercased()) }
            // regex methods: java.util.regex (OpenJDK's, in libcore.dex); split on a plain literal stays in Swift
            func pattern(_ vm: VM, _ re: Value) throws -> JObject {
                try vm.callStatic(vm.cls("Ljava/util/regex/Pattern;"), "compile", "(Ljava/lang/String;)Ljava/util/regex/Pattern;", [re]).obj!
            }
            d.m("matches(Ljava/lang/String;)Z") { vm, a in
                try vm.callStatic(vm.cls("Ljava/util/regex/Pattern;"), "matches", "(Ljava/lang/String;Ljava/lang/CharSequence;)Z", [a[1], a[0]])
            }
            let split: NativeFn = { vm, a in
                let limit = a.count > 2 ? a[2].int : 0
                let re = vm.str(a[1]) ?? ""
                let special = Set(".$|()[{^?*+\\")
                if limit == 0, !re.isEmpty, !re.contains(where: { special.contains($0) }) {
                    var parts = s(a[0]).value.components(separatedBy: re)
                    while parts.count > 1, parts.last == "" { parts.removeLast() }
                    if parts == [""] && s(a[0]).value.isEmpty { parts = [""] }
                    let arr = try vm.newArray("[Ljava/lang/String;", parts.count)
                    for (i, x) in parts.enumerated() { arr.refs[i] = vm.string(x) }
                    return .ref(arr)
                }
                return try vm.callVirtual(try pattern(vm, a[1]), "split", "(Ljava/lang/CharSequence;I)[Ljava/lang/String;", [a[0], .i(limit)])
            }
            d.m("split(Ljava/lang/String;)[Ljava/lang/String;", split)
            d.m("split(Ljava/lang/String;I)[Ljava/lang/String;", split)
            for name in ["replaceAll", "replaceFirst"] {
                d.m("\(name)(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;") { vm, a in
                    let m = try vm.callVirtual(try pattern(vm, a[1]), "matcher", "(Ljava/lang/CharSequence;)Ljava/util/regex/Matcher;", [a[0]]).obj!
                    return try vm.callVirtual(m, name, "(Ljava/lang/String;)Ljava/lang/String;", [a[2]])
                }
            }
            d.m("toUpperCase(Ljava/util/Locale;)Ljava/lang/String;") { vm, a in vm.jstr(s(a[0]).value.uppercased()) }
            d.m("toLowerCase(Ljava/util/Locale;)Ljava/lang/String;") { vm, a in vm.jstr(s(a[0]).value.lowercased()) }
            d.m("replace(CC)Ljava/lang/String;") { vm, a in
                let x = UInt16(truncatingIfNeeded: a[1].int), y = UInt16(truncatingIfNeeded: a[2].int)
                return vm.jstr(String(decoding: s(a[0]).utf16.map { $0 == x ? y : $0 }, as: UTF16.self))
            }
            d.m("replace(Ljava/lang/CharSequence;Ljava/lang/CharSequence;)Ljava/lang/String;") { vm, a in
                vm.jstr(s(a[0]).value.replacingOccurrences(of: try vm.text(a[1]) ?? "", with: try vm.text(a[2]) ?? ""))
            }
            d.m("toCharArray()[C") { vm, a in
                let u = s(a[0]).utf16; let arr = try vm.newArray("[C", u.count)
                for (i, c) in u.enumerated() { arr.prims[i] = Int64(c) }
                return .ref(arr)
            }
            d.s("valueOf(I)Ljava/lang/String;") { vm, a in vm.jstr(String(a[0].int)) }
            d.s("valueOf(J)Ljava/lang/String;") { vm, a in vm.jstr(String(a[0].long)) }
            d.s("valueOf(Z)Ljava/lang/String;") { vm, a in vm.jstr(a[0].bool ? "true" : "false") }
            d.s("valueOf(C)Ljava/lang/String;") { vm, a in vm.jstr(String(decoding: [UInt16(truncatingIfNeeded: a[0].int)], as: UTF16.self)) }
            d.s("valueOf(F)Ljava/lang/String;") { vm, a in vm.jstr(format(float: a[0].float)) }
            d.s("valueOf(D)Ljava/lang/String;") { vm, a in vm.jstr(format(double: a[0].double)) }
            d.s("valueOf(Ljava/lang/Object;)Ljava/lang/String;") { vm, a in vm.jstr(try vm.toJavaString(a[0].obj)) }
            d.s("valueOf([C)Ljava/lang/String;") { vm, a in
                let arr = a[0].obj as! JArray
                return vm.jstr(String(decoding: arr.prims.map { UInt16(truncatingIfNeeded: $0) }, as: UTF16.self))
            }
            d.m("<init>()V") { _, _ in throw VMFailure.unimplemented("new String() (strings are immutable natives here)") }
        }

        fw.define(SB, O, interfaces: [CS, "Ljava/lang/Appendable;"]) { d in
            d.peer = { Box("") }
            func b(_ v: Value) -> Box<String> { v.obj!.peer as! Box<String> }
            d.m("<init>()V") { _, _ in .void }
            d.m("<init>(I)V") { _, _ in .void }
            d.m("<init>(Ljava/lang/String;)V") { vm, a in b(a[0]).value = try vm.text(a[1]) ?? "null"; return .void }
            d.m("<init>(Ljava/lang/CharSequence;)V") { vm, a in b(a[0]).value = try vm.text(a[1]) ?? "null"; return .void }
            func app(_ sig: String, _ f: @escaping (VM, Value) throws -> String) {
                d.m("append(\(sig))Ljava/lang/StringBuilder;") { vm, a in b(a[0]).value += try f(vm, a[1]); return a[0] }
            }
            app("Ljava/lang/String;") { vm, v in try vm.text(v) ?? "null" }
            app("Ljava/lang/CharSequence;") { vm, v in try vm.text(v) ?? "null" }
            app("Ljava/lang/Object;") { vm, v in try vm.toJavaString(v.obj) }
            app("I") { _, v in String(v.int) }
            app("J") { _, v in String(v.long) }
            app("Z") { _, v in v.bool ? "true" : "false" }
            app("C") { _, v in String(decoding: [UInt16(truncatingIfNeeded: v.int)], as: UTF16.self) }
            app("F") { _, v in format(float: v.float) }
            app("D") { _, v in format(double: v.double) }
            d.m("append(Ljava/lang/CharSequence;II)Ljava/lang/StringBuilder;") { vm, a in
                let u = Array((try vm.text(a[1]) ?? "null").utf16)
                b(a[0]).value += String(decoding: u[Int(a[2].int)..<Int(a[3].int)], as: UTF16.self); return a[0]
            }
            d.m("toString()Ljava/lang/String;") { vm, a in vm.jstr(b(a[0]).value) }
            d.m("length()I") { _, a in .i(Int32(b(a[0]).value.utf16.count)) }
            d.m("charAt(I)C") { _, a in .i(Int32(Array(b(a[0]).value.utf16)[Int(a[1].int)])) }
            d.m("setLength(I)V") { _, a in
                let u = Array(b(a[0]).value.utf16), n = Int(a[1].int)
                b(a[0]).value = n <= u.count ? String(decoding: u[0..<n], as: UTF16.self) : b(a[0]).value + String(repeating: "\0", count: n - u.count)
                return .void
            }
            d.m("reverse()Ljava/lang/StringBuilder;") { _, a in b(a[0]).value = String(b(a[0]).value.reversed()); return a[0] }
            d.m("insert(ILjava/lang/String;)Ljava/lang/StringBuilder;") { vm, a in
                var u = Array(b(a[0]).value.utf16); u.insert(contentsOf: Array((try vm.text(a[2]) ?? "null").utf16), at: Int(a[1].int))
                b(a[0]).value = String(decoding: u, as: UTF16.self); return a[0]
            }
        }

        // java.lang.Package: one per package name, with no manifest attributes (an APK's dex carries none)
        fw.define("Ljava/lang/Package;", "Ljava/lang/Object;", interfaces: ["Ljava/lang/reflect/AnnotatedElement;"]) { d in
            func name(_ v: Value) -> String { (v.obj?.peer as? Box<String>)?.value ?? "" }
            d.m("getName()Ljava/lang/String;") { vm, a in vm.jstr(name(a[0])) }
            d.m("toString()Ljava/lang/String;") { vm, a in vm.jstr("package " + name(a[0])) }
            d.m("hashCode()I") { _, a in .i(Int32(truncatingIfNeeded: name(a[0]).hashValue)) }
            for m in ["getSpecificationTitle", "getSpecificationVersion", "getSpecificationVendor",
                      "getImplementationTitle", "getImplementationVersion", "getImplementationVendor"] {
                d.m("\(m)()Ljava/lang/String;") { _, _ in .null }
            }
            d.m("isSealed()Z") { _, _ in .z(false) }
            d.m("getAnnotation(Ljava/lang/Class;)Ljava/lang/annotation/Annotation;") { _, _ in .null }
            d.m("isAnnotationPresent(Ljava/lang/Class;)Z") { _, _ in .z(false) }
            d.m("getAnnotations()[Ljava/lang/annotation/Annotation;") { vm, _ in .ref(try vm.newArray("[Ljava/lang/annotation/Annotation;", 0)) }
            d.m("getDeclaredAnnotations()[Ljava/lang/annotation/Annotation;") { vm, _ in .ref(try vm.newArray("[Ljava/lang/annotation/Annotation;", 0)) }
            d.s("getPackage(Ljava/lang/String;)Ljava/lang/Package;") { _, _ in .null }
        }
        fw.define("Ljava/lang/Class;", O, interfaces: ["Ljava/lang/reflect/Type;", "Ljava/lang/reflect/GenericDeclaration;", "Ljava/lang/reflect/AnnotatedElement;", "Ljava/io/Serializable;"]) { d in
            func c(_ v: Value) -> JClass { v.obj!.peer as! JClass }
            d.m("getName()Ljava/lang/String;") { vm, a in vm.jstr(c(a[0]).javaName) }
            d.m("toString()Ljava/lang/String;") { vm, a in vm.jstr((c(a[0]).isInterface ? "interface " : "class ") + c(a[0]).javaName) }
            d.m("desiredAssertionStatus()Z") { _, _ in .z(false) }
            d.m("isInstance(Ljava/lang/Object;)Z") { _, a in .z(a[1].obj.map { $0.cls.isSubclass(of: c(a[0])) } ?? false) }
            d.m("isInterface()Z") { _, a in .z(c(a[0]).isInterface) }
            Reflection.classMembers(d)
            d.m("isPrimitive()Z") { _, a in .z(c(a[0]).isPrimitive) }
            d.m("isArray()Z") { _, a in .z(c(a[0]).name.hasPrefix("[")) }
            d.m("isEnum()Z") { _, a in .z(c(a[0]).access & 0x4000 != 0 && c(a[0]).superclass?.name == "Ljava/lang/Enum;") }
            d.m("isAnnotation()Z") { _, a in .z(c(a[0]).access & 0x2000 != 0) }
            d.m("isSynthetic()Z") { _, a in .z(c(a[0]).access & 0x1000 != 0) }
            d.m("getModifiers()I") { _, a in .i(c(a[0]).access & 0xffff) }
            d.m("hashCode()I") { _, a in .i(identityHash(a[0].obj!)) }
            d.m("getTypeName()Ljava/lang/String;") { vm, a in
                var k = c(a[0]); var dims = 0
                while k.name.hasPrefix("[") { dims += 1; k = try vm.cls(String(k.name.dropFirst())) }
                return vm.jstr(k.javaName + String(repeating: "[]", count: dims))
            }
            d.m("getPackageName()Ljava/lang/String;") { vm, a in
                let n = c(a[0]).javaName; return vm.jstr(n.contains(".") ? String(n[..<n.lastIndex(of: ".")!]) : "")
            }
            d.m("getPackage()Ljava/lang/Package;") { vm, a in
                let n = c(a[0]).javaName
                guard !c(a[0]).isPrimitive, !n.hasPrefix("["), let dot = n.lastIndex(of: ".") else { return .null }
                let name = String(n[..<dot])
                if let p = vm.singletons["package:" + name] { return .ref(p) }
                let p = try vm.new("Ljava/lang/Package;"); p.peer = Box(name)
                vm.singletons["package:" + name] = p
                return .ref(p)
            }
            d.m("getSuperclass()Ljava/lang/Class;") { vm, a in
                let k = c(a[0]); if k.isInterface || k.isPrimitive { return .null }
                return .ref(try k.superclass.map { try vm.classObject($0) })
            }
            d.m("getInterfaces()[Ljava/lang/Class;") { vm, a in
                let list = c(a[0]).interfaces
                let arr = try vm.newArray("[Ljava/lang/Class;", list.count)
                for (i, k) in list.enumerated() { arr.refs[i] = try vm.classObject(k) }
                return .ref(arr)
            }
            d.m("getComponentType()Ljava/lang/Class;") { vm, a in
                let k = c(a[0]); guard k.name.hasPrefix("[") else { return .null }
                return .ref(try vm.classObject(vm.cls(String(k.name.dropFirst()))))
            }
            d.m("isAssignableFrom(Ljava/lang/Class;)Z") { vm, a in
                guard let o = a[1].obj?.peer as? JClass else { throw try vm.npe("isAssignableFrom(null)") }
                let t = c(a[0])
                if t.isPrimitive || o.isPrimitive { return .z(t === o) }
                return .z(o.isSubclass(of: t))
            }
            d.m("asSubclass(Ljava/lang/Class;)Ljava/lang/Class;") { vm, a in
                guard let t = a[1].obj?.peer as? JClass else { throw try vm.npe("asSubclass(null)") }
                guard c(a[0]).isSubclass(of: t) else {
                    throw try vm.javaException("Ljava/lang/ClassCastException;", "\(c(a[0]).javaName) cannot be cast to \(t.javaName)")
                }
                return a[0]
            }
            d.m("cast(Ljava/lang/Object;)Ljava/lang/Object;") { vm, a in
                guard let o = a[1].obj else { return .null }
                if !o.cls.isSubclass(of: c(a[0])) { throw try vm.javaException("Ljava/lang/ClassCastException;", "Cannot cast \(o.cls.javaName) to \(c(a[0]).javaName)") }
                return .ref(o)
            }
            d.m("newInstance()Ljava/lang/Object;") { vm, a in
                let k = c(a[0])
                guard let m = k.methods["<init>()V"] else { throw try vm.javaException("Ljava/lang/InstantiationException;", k.javaName) }
                let o = try vm.new(k); _ = try vm.invoke(m, [.ref(o)]); return .ref(o)
            }
            for sig in ["getEnumConstants()[Ljava/lang/Object;", "getEnumConstantsShared()[Ljava/lang/Object;"] {
                d.m(sig) { vm, a in
                    let k = c(a[0])
                    guard let m = k.methods["values()[\(k.name)"] else { return .null }
                    try vm.ensureInit(k)
                    return try vm.invoke(m, [])
                }
            }
            // nesting: from the DEX's InnerClass/EnclosingClass/EnclosingMethod annotations; bridges go by the '$' in the name
            func outerByName(_ k: JClass) -> String? {
                guard let i = k.name.lastIndex(of: "$") else { return nil }
                return String(k.name[..<i]) + ";"
            }
            d.m("getEnclosingClass()Ljava/lang/Class;") { vm, a in
                let k = c(a[0])
                guard let outer = Annotations.nesting(k).map({ $0.outer }) ?? outerByName(k) else { return .null }
                return .ref(try vm.classObject(vm.cls(outer)))
            }
            d.m("getDeclaringClass()Ljava/lang/Class;") { vm, a in
                let k = c(a[0])
                let outer: String?
                if let n = Annotations.nesting(k) { outer = n.isMember ? n.enclosingClass : nil } else { outer = outerByName(k) }
                guard let outer else { return .null }
                return .ref(try vm.classObject(vm.cls(outer)))
            }
            d.m("isAnonymousClass()Z") { _, a in
                let k = c(a[0])
                return .z(Annotations.nesting(k)?.isAnonymous ?? k.simpleName.allSatisfy(\.isNumber))
            }
            d.m("isLocalClass()Z") { _, a in .z(Annotations.nesting(c(a[0]))?.isLocal ?? false) }
            d.m("isMemberClass()Z") { _, a in
                let k = c(a[0])
                return .z(Annotations.nesting(k)?.isMember ?? (outerByName(k) != nil))
            }
            d.m("getSimpleName()Ljava/lang/String;") { vm, a in
                let k = c(a[0])
                if k.name.hasPrefix("[") {
                    let comp = try vm.cls(String(k.name.dropFirst()))
                    return vm.jstr(try vm.toJavaString(try vm.callVirtual(try vm.classObject(comp), "getSimpleName", "()Ljava/lang/String;").obj) + "[]")
                }
                if let n = Annotations.nesting(k), n.isInner { return vm.jstr(n.innerName ?? "") }
                if Annotations.nesting(k) != nil { return vm.jstr(String(k.javaName.split(separator: ".").last ?? "")) }
                return vm.jstr(k.simpleName)
            }
            d.m("getCanonicalName()Ljava/lang/String;") { vm, a in
                let k = c(a[0])
                if let n = Annotations.nesting(k) {
                    if n.isAnonymous || n.isLocal { return .null }
                    if n.isMember, let outer = n.enclosingClass, let name = n.innerName {
                        let o = try vm.toJavaString(try vm.callVirtual(try vm.classObject(vm.cls(outer)), "getCanonicalName", "()Ljava/lang/String;").obj)
                        return o == "null" ? .null : vm.jstr(o + "." + name)
                    }
                    return vm.jstr(k.javaName)
                }
                return vm.jstr(k.javaName.replacingOccurrences(of: "$", with: "."))
            }
            d.m("getEnclosingMethod()Ljava/lang/reflect/Method;") { vm, a in
                guard let m = Annotations.nesting(c(a[0]))?.enclosingMethod, m.name != "<init>",
                      let jm = try vm.cls(m.owner).methods[m.name + m.descriptor] else { return .null }
                return .ref(try Reflection.methodObject(vm, jm))
            }
            d.m("getEnclosingConstructor()Ljava/lang/reflect/Constructor;") { vm, a in
                guard let m = Annotations.nesting(c(a[0]))?.enclosingMethod, m.name == "<init>",
                      let jm = try vm.cls(m.owner).methods[m.name + m.descriptor] else { return .null }
                return .ref(try Reflection.methodObject(vm, jm))
            }
            d.s("getPrimitiveClass(Ljava/lang/String;)Ljava/lang/Class;") { vm, a in
                guard let n = vm.str(a[0]), let d = JClass.primitiveNames.first(where: { $0.value == n })?.key else { throw try vm.npe("getPrimitiveClass") }
                return .ref(try vm.classObject(vm.cls(d)))
            }
            let forName: NativeFn = { vm, a in
                guard let n = vm.str(a[0]) else { throw try vm.npe("Class.forName(null)") }
                let desc = n.hasPrefix("[") ? n.replacingOccurrences(of: ".", with: "/") : "L" + n.replacingOccurrences(of: ".", with: "/") + ";"
                let k = try vm.cls(desc)
                if k.isPhantom { throw try vm.javaException("Ljava/lang/ClassNotFoundException;", n) }
                if a.count < 2 || a[1].bool { try vm.ensureInit(k) }
                return .ref(try vm.classObject(k))
            }
            d.s("forName(Ljava/lang/String;)Ljava/lang/Class;", forName)
            d.s("forName(Ljava/lang/String;ZLjava/lang/ClassLoader;)Ljava/lang/Class;", forName)
        }

        // Boxes, Boolean, Character, Math: the OpenJDK classes (libcore.dex), with Swift only where the JDK code reaches
        // into String's internal representation (toString family) and for valueOf's small-value cache.
        fw.define("Ljava/lang/Number;", O, interfaces: ["Ljava/io/Serializable;"]) { d in d.noop("<init>()V") }
        func box(_ name: String, _ t: String, _ toString: @escaping (Value) -> String, radix: ((Value, Int) -> String)? = nil) {
            var cache: [Int64: JObject] = [:]
            fw.overlay(name) { d in
                d.s("valueOf(\(t))\(name)") { vm, a in
                    let bits: Int64
                    switch a[0] { case .j(let x): bits = x; case .f(let x): bits = Int64(Int32(bitPattern: x.bitPattern)); case .d(let x): bits = Int64(bitPattern: x.bitPattern); default: bits = Int64(a[0].int) }
                    let cacheable = (t != "F" && t != "D") && bits >= -128 && bits <= 127
                    if cacheable, let o = cache[bits] { return .ref(o) }
                    let o = try vm.new(name); o.prims[0] = bits
                    if cacheable { cache[bits] = o }
                    return .ref(o)
                }
                d.m("toString()Ljava/lang/String;") { vm, a in
                    let o = a[0].obj!, b = o.prims[0]
                    let v: Value = t == "J" ? .j(b) : t == "F" ? .f(Float(bitPattern: UInt32(truncatingIfNeeded: b))) : t == "D" ? .d(Double(bitPattern: UInt64(bitPattern: b))) : .i(Int32(truncatingIfNeeded: b))
                    return vm.jstr(toString(v))
                }
                d.s("toString(\(t))Ljava/lang/String;") { vm, a in vm.jstr(toString(a[0])) }
                if let radix {
                    d.s("toString(\(t)I)Ljava/lang/String;") { vm, a in vm.jstr(radix(a[0], Int(a[1].int))) }
                    for (n, r) in [("toHexString", 16), ("toOctalString", 8), ("toBinaryString", 2)] {
                        d.s("\(n)(\(t))Ljava/lang/String;") { vm, a in
                            vm.jstr(t == "J" ? String(UInt64(bitPattern: a[0].long), radix: r) : String(UInt32(bitPattern: a[0].int), radix: r))
                        }
                    }
                    d.s("toUnsignedString(\(t))Ljava/lang/String;") { vm, a in
                        vm.jstr(t == "J" ? String(UInt64(bitPattern: a[0].long)) : String(UInt32(bitPattern: a[0].int)))
                    }
                    d.s("toUnsignedString(\(t)I)Ljava/lang/String;") { vm, a in
                        vm.jstr(t == "J" ? String(UInt64(bitPattern: a[0].long), radix: Int(a[1].int)) : String(UInt32(bitPattern: a[0].int), radix: Int(a[1].int)))
                    }
                }
            }
        }
        box("Ljava/lang/Integer;", "I", { String($0.int) }, radix: { String($0.int, radix: $1) })
        box("Ljava/lang/Long;", "J", { String($0.long) }, radix: { String($0.long, radix: $1) })
        box("Ljava/lang/Short;", "S", { String($0.int) })
        box("Ljava/lang/Byte;", "B", { String($0.int) })
        box("Ljava/lang/Float;", "F", { format(float: $0.float) })
        box("Ljava/lang/Double;", "D", { format(double: $0.double) })
        fw.overlay("Ljava/lang/Boolean;") { d in
            var cache: [Bool: JObject] = [:]
            d.s("valueOf(Z)Ljava/lang/Boolean;") { vm, a in
                if let o = cache[a[0].bool] { return .ref(o) }
                let o = try vm.new("Ljava/lang/Boolean;"); o.prims[0] = Int64(a[0].int); cache[a[0].bool] = o; return .ref(o)
            }
        }
        fw.overlay("Ljava/lang/Character;") { d in
            d.m("toString()Ljava/lang/String;") { vm, a in vm.jstr(String(decoding: [UInt16(truncatingIfNeeded: a[0].obj!.prims[0])], as: UTF16.self)) }
            d.s("toString(C)Ljava/lang/String;") { vm, a in vm.jstr(String(decoding: [UInt16(truncatingIfNeeded: a[0].int)], as: UTF16.self)) }
            d.s("toString(I)Ljava/lang/String;") { vm, a in vm.jstr(Unicode.Scalar(UInt32(a[0].int)).map { String(Character($0)) } ?? "\u{FFFD}") }
            d.s("getName(I)Ljava/lang/String;") { vm, a in vm.jstr(Unicode.Scalar(UInt32(a[0].int))?.properties.name) }
        }
        fw.overlay("Ljava/lang/Math;") { d in
            d.s("random()D") { _, _ in .d(Double.random(in: 0..<1)) }
            // libcore's Math.randomIntInternal / randomLongInternal (the seed source of ThreadLocalRandom, SplittableRandom...)
            d.s("randomIntInternal()I") { _, _ in .i(Int32.random(in: .min ... .max)) }
            d.s("randomLongInternal()J") { _, _ in .j(Int64.random(in: .min ... .max)) }
        }

        fw.define("Ljava/lang/System;", O) { d in
            d.statics = [("out", "Ljava/io/PrintStream;"), ("err", "Ljava/io/PrintStream;")]
            d.staticInit = { vm, c in c.staticRefs[0] = try vm.new("Ljava/io/PrintStream;"); c.staticRefs[1] = c.staticRefs[0] }
            d.s("currentTimeMillis()J") { _, _ in .j(Int64(Date().timeIntervalSince1970 * 1000)) }
            d.s("nanoTime()J") { _, _ in .j(Int64(DispatchTime.now().uptimeNanoseconds)) }
            d.s("identityHashCode(Ljava/lang/Object;)I") { _, a in .i(a[0].obj.map(identityHash) ?? 0) }
            d.s("lineSeparator()Ljava/lang/String;") { vm, _ in vm.jstr("\n") }
            for lvl in ["logE", "logW", "logI"] {
                d.s("\(lvl)(Ljava/lang/String;)V") { vm, a in vm.trace("System.\(lvl): \(vm.str(a[0]) ?? "")"); return .void }
                d.s("\(lvl)(Ljava/lang/String;Ljava/lang/Throwable;)V") { vm, a in vm.trace("System.\(lvl): \(vm.str(a[0]) ?? "")"); return .void }
            }
            // JNI libraries (.so) are Linux/ARM ELF code: nothing loads them on iOS, so the app sees the same
            // UnsatisfiedLinkError it would on a device without the library, and can take its fallback path
            d.s("loadLibrary(Ljava/lang/String;)V") { vm, a in try JavaRuntime.noNativeLibrary(vm, "lib\(vm.str(a[0]) ?? "").so") }
            d.s("load(Ljava/lang/String;)V") { vm, a in try JavaRuntime.noNativeLibrary(vm, vm.str(a[0]) ?? "") }
            d.s("mapLibraryName(Ljava/lang/String;)Ljava/lang/String;") { vm, a in vm.jstr("lib\(vm.str(a[0]) ?? "").so") }
            // a snapshot of the properties (writes to it do not reach System.getProperty)
            d.s("getProperties()Ljava/util/Properties;") { vm, _ in
                let p = try vm.new("Ljava/util/Properties;"); try vm.callVirtual(p, "<init>", "()V")
                for (k, v) in vm.systemProperties {
                    _ = try vm.callVirtual(p, "setProperty", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/Object;", [vm.jstr(k), vm.jstr(v)])
                }
                return .ref(p)
            }
            d.s("getProperty(Ljava/lang/String;)Ljava/lang/String;") { vm, a in vm.jstr(vm.str(a[0]).flatMap { vm.systemProperties[$0] }) }
            d.s("getProperty(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;") { vm, a in
                if let v = vm.str(a[0]).flatMap({ vm.systemProperties[$0] }) { return vm.jstr(v) }
                return a[1]
            }
            d.s("setProperty(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;") { vm, a in
                guard let k = vm.str(a[0]) else { throw try vm.npe("setProperty(null)") }
                let old = vm.systemProperties[k]; vm.systemProperties[k] = vm.str(a[1]); return vm.jstr(old)
            }
            d.s("clearProperty(Ljava/lang/String;)Ljava/lang/String;") { vm, a in
                guard let k = vm.str(a[0]) else { throw try vm.npe("clearProperty(null)") }
                return vm.jstr(vm.systemProperties.removeValue(forKey: k))
            }
            d.s("getenv(Ljava/lang/String;)Ljava/lang/String;") { _, _ in .null }
            // the app process has no environment of its own here: an empty, unmodifiable map (as getenv(String) finds nothing)
            d.s("getenv()Ljava/util/Map;") { vm, _ in try vm.callStatic(try vm.cls("Ljava/util/Collections;"), "emptyMap", "()Ljava/util/Map;") }
            d.s("getSecurityManager()Ljava/lang/SecurityManager;") { _, _ in .null }
            d.s("arraycopy(Ljava/lang/Object;ILjava/lang/Object;II)V") { vm, a in
                guard let src = a[0].obj as? JArray, let dst = a[2].obj as? JArray else { throw try vm.npe("arraycopy") }
                let sp = Int(a[1].int), dp = Int(a[3].int), n = Int(a[4].int)
                guard sp >= 0, dp >= 0, n >= 0, sp + n <= src.length, dp + n <= dst.length else {
                    throw try vm.javaException("Ljava/lang/ArrayIndexOutOfBoundsException;", "arraycopy: src \(sp) dst \(dp) length \(n)")
                }
                if src.isRef { let s = Array(src.refs[sp..<(sp + n)]); dst.refs.replaceSubrange(dp..<(dp + n), with: s) }
                else { let s = Array(src.prims[sp..<(sp + n)]); dst.prims.replaceSubrange(dp..<(dp + n), with: s) }
                return .void
            }
        }
        fw.define("Ljava/io/PrintStream;", O) { d in
            for t in ["Ljava/lang/String;", "Ljava/lang/Object;", "I", "J", "Z"] {
                d.m("println(\(t))V") { vm, a in
                    let s = t.hasPrefix("L") ? try vm.toJavaString(a[1].obj) : t == "Z" ? (a[1].bool ? "true" : "false") : String(a[1].long)
                    vm.trace("System.out: \(s)"); return .void
                }
                d.m("print(\(t))V") { vm, a in vm.trace("System.out: \(t.hasPrefix("L") ? try vm.toJavaString(a[1].obj) : String(a[1].long))"); return .void }
            }
            d.m("println()V") { _, _ in .void }
        }

        // Throwables: detailMessage / cause fields as in libcore.
        fw.define("Ljava/lang/Throwable;", O, interfaces: ["Ljava/io/Serializable;"]) { d in
            d.fields = [("detailMessage", S), ("cause", "Ljava/lang/Throwable;")]
            // every constructor records the Java stack (fillInStackTrace) into the peer
            func capture(_ vm: VM, _ o: JObject) { o.peer = JavaStack(frames: vm.threads.current.frames.reversed().map(\.pretty)) }
            d.m("<init>()V") { vm, a in capture(vm, a[0].obj!); return .void }
            d.m("<init>(Ljava/lang/String;)V") { vm, a in capture(vm, a[0].obj!); a[0].obj!.setRef("detailMessage", a[1].obj); return .void }
            d.m("<init>(Ljava/lang/String;Ljava/lang/Throwable;)V") { vm, a in
                capture(vm, a[0].obj!); a[0].obj!.setRef("detailMessage", a[1].obj); a[0].obj!.setRef("cause", a[2].obj); return .void
            }
            d.m("<init>(Ljava/lang/Throwable;)V") { vm, a in
                capture(vm, a[0].obj!)
                a[0].obj!.setRef("cause", a[1].obj)
                if let c = a[1].obj { a[0].obj!.setRef("detailMessage", vm.string(try vm.toJavaString(c))) }
                return .void
            }
            d.m("<init>(Ljava/lang/String;Ljava/lang/Throwable;ZZ)V") { vm, a in
                capture(vm, a[0].obj!); a[0].obj!.setRef("detailMessage", a[1].obj); a[0].obj!.setRef("cause", a[2].obj); return .void
            }
            d.m("getSuppressed()[Ljava/lang/Throwable;") { vm, _ in .ref(try vm.newArray("[Ljava/lang/Throwable;", 0)) }
            d.m("getMessage()Ljava/lang/String;") { _, a in .ref(a[0].obj!.ref("detailMessage")) }
            d.m("getLocalizedMessage()Ljava/lang/String;") { vm, a in try vm.callVirtual(a[0].obj!, "getMessage", "()Ljava/lang/String;") }
            d.m("getCause()Ljava/lang/Throwable;") { _, a in .ref(a[0].obj!.ref("cause")) }
            d.m("initCause(Ljava/lang/Throwable;)Ljava/lang/Throwable;") { _, a in a[0].obj!.setRef("cause", a[1].obj); return a[0] }
            d.m("toString()Ljava/lang/String;") { vm, a in
                let msg = try vm.callVirtual(a[0].obj!, "getLocalizedMessage", "()Ljava/lang/String;")
                let n = a[0].obj!.cls.javaName
                return vm.jstr(vm.str(msg).map { "\(n): \($0)" } ?? n)
            }
            d.m("printStackTrace()V") { vm, a in
                vm.trace("printStackTrace: \(try vm.toJavaString(a[0].obj))\(JavaStack.text(a[0].obj))"); return .void
            }
            d.m("getStackTrace()[Ljava/lang/StackTraceElement;") { vm, _ in .ref(try vm.newArray("[Ljava/lang/StackTraceElement;", 0)) }
            d.noop("setStackTrace([Ljava/lang/StackTraceElement;)V", "addSuppressed(Ljava/lang/Throwable;)V")
            d.m("fillInStackTrace()Ljava/lang/Throwable;") { vm, a in capture(vm, a[0].obj!); return a[0] }
        }
        fw.define("Ljava/lang/StackTraceElement;", O, interfaces: ["Ljava/io/Serializable;"]) { d in
            final class Frame: PropBag { var cls = "", method = "", file: String?, line: Int32 = -1; var props: [String: Value] = [:] }
            d.peer = { Frame() }
            func f(_ v: Value) -> Frame? { v.obj?.peer as? Frame }
            d.m("<init>(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;I)V") { vm, a in
                if let m = f(a[0]) { m.cls = vm.str(a[1]) ?? ""; m.method = vm.str(a[2]) ?? ""; m.file = vm.str(a[3]); m.line = a[4].int }
                return .void
            }
            d.m("<init>(Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;Ljava/lang/String;I)V") { vm, a in
                if let m = f(a[0]) { m.cls = vm.str(a[4]) ?? ""; m.method = vm.str(a[5]) ?? ""; m.file = vm.str(a[6]); m.line = a[7].int }
                return .void
            }
            d.m("getClassName()Ljava/lang/String;") { vm, a in vm.jstr(f(a[0])?.cls ?? "") }
            d.m("getMethodName()Ljava/lang/String;") { vm, a in vm.jstr(f(a[0])?.method ?? "") }
            d.m("getFileName()Ljava/lang/String;") { vm, a in vm.jstr(f(a[0])?.file) }
            d.m("getLineNumber()I") { _, a in .i(f(a[0])?.line ?? -1) }
            d.m("isNativeMethod()Z") { _, a in .z(f(a[0])?.line == -2) }
            d.m("getModuleName()Ljava/lang/String;") { _, _ in .null }
            d.m("getModuleVersion()Ljava/lang/String;") { _, _ in .null }
            d.m("getClassLoaderName()Ljava/lang/String;") { _, _ in .null }
            d.m("hashCode()I") { _, a in .i(Int32(truncatingIfNeeded: ((f(a[0])?.cls ?? "") + (f(a[0])?.method ?? "")).hashValue)) }
            d.m("equals(Ljava/lang/Object;)Z") { _, a in
                guard let x = f(a[0]), let y = f(a[1]) else { return .z(false) }
                return .z(x.cls == y.cls && x.method == y.method && x.file == y.file && x.line == y.line)
            }
            d.m("toString()Ljava/lang/String;") { vm, a in
                guard let m = f(a[0]) else { return vm.jstr("") }
                let loc = m.line == -2 ? "Native Method" : m.file.map { m.line >= 0 ? "\($0):\(m.line)" : $0 } ?? "Unknown Source"
                return vm.jstr("\(m.cls).\(m.method)(\(loc))")
            }
        }
        let hierarchy: [(String, String)] = [
            ("Ljava/lang/Exception;", "Ljava/lang/Throwable;"), ("Ljava/lang/Error;", "Ljava/lang/Throwable;"),
            ("Ljava/lang/RuntimeException;", "Ljava/lang/Exception;"),
            ("Ljava/lang/NullPointerException;", "Ljava/lang/RuntimeException;"),
            ("Ljava/lang/ArithmeticException;", "Ljava/lang/RuntimeException;"),
            ("Ljava/lang/ClassCastException;", "Ljava/lang/RuntimeException;"),
            ("Ljava/lang/IllegalStateException;", "Ljava/lang/RuntimeException;"),
            ("Ljava/lang/IllegalArgumentException;", "Ljava/lang/RuntimeException;"),
            ("Ljava/lang/NumberFormatException;", "Ljava/lang/IllegalArgumentException;"),
            ("Ljava/lang/UnsupportedOperationException;", "Ljava/lang/RuntimeException;"),
            ("Ljava/lang/IndexOutOfBoundsException;", "Ljava/lang/RuntimeException;"),
            ("Ljava/lang/ArrayIndexOutOfBoundsException;", "Ljava/lang/IndexOutOfBoundsException;"),
            ("Ljava/lang/StringIndexOutOfBoundsException;", "Ljava/lang/IndexOutOfBoundsException;"),
            ("Ljava/lang/NegativeArraySizeException;", "Ljava/lang/RuntimeException;"),
            ("Ljava/lang/ArrayStoreException;", "Ljava/lang/RuntimeException;"),
            ("Ljava/util/NoSuchElementException;", "Ljava/lang/RuntimeException;"),
            ("Ljava/util/ConcurrentModificationException;", "Ljava/lang/RuntimeException;"),
            ("Ljava/lang/InterruptedException;", "Ljava/lang/Exception;"),
            ("Ljava/lang/CloneNotSupportedException;", "Ljava/lang/Exception;"),
            ("Ljava/io/IOException;", "Ljava/lang/Exception;"),
            ("Ljava/lang/AssertionError;", "Ljava/lang/Error;"),
            ("Ljava/lang/LinkageError;", "Ljava/lang/Error;"),
            ("Ljava/lang/IncompatibleClassChangeError;", "Ljava/lang/LinkageError;"),
            ("Ljava/lang/AbstractMethodError;", "Ljava/lang/IncompatibleClassChangeError;"),
            ("Ljava/lang/VirtualMachineError;", "Ljava/lang/Error;"),
            ("Ljava/lang/StackOverflowError;", "Ljava/lang/VirtualMachineError;"),
            ("Ljava/lang/OutOfMemoryError;", "Ljava/lang/VirtualMachineError;"),
        ]
        for (n, s) in hierarchy {
            fw.define(n, s) { d in
                // constructors are not inherited in Java; every throwable gets the four of Throwable
                for sig in ["<init>()V", "<init>(Ljava/lang/String;)V", "<init>(Ljava/lang/String;Ljava/lang/Throwable;)V", "<init>(Ljava/lang/Throwable;)V"] {
                    d.m(sig) { vm, a in
                        let t = try vm.cls("Ljava/lang/Throwable;").methods[sig]!
                        return try vm.invoke(t, a)
                    }
                }
            }
        }
        fw.define("Ljava/lang/AssertionError;", "Ljava/lang/Error;") { d in
            d.m("<init>()V") { _, _ in .void }
            d.m("<init>(Ljava/lang/Object;)V") { vm, a in a[0].obj!.setRef("detailMessage", vm.string(try vm.toJavaString(a[1].obj))); return .void }
            d.m("<init>(Ljava/lang/String;Ljava/lang/Throwable;)V") { _, a in a[0].obj!.setRef("detailMessage", a[1].obj); a[0].obj!.setRef("cause", a[2].obj); return .void }
        }
    }
}

/// The Java frames a Throwable was created in (innermost first), kept as its peer.
final class JavaStack {
    let frames: [String]
    init(frames: [String]) { self.frames = frames }
    static func text(_ o: JObject?, limit: Int = 14) -> String {
        guard let s = o?.peer as? JavaStack, !s.frames.isEmpty else { return "" }
        return "\n  em " + s.frames.prefix(limit).joined(separator: "\n  em ")
    }
}
