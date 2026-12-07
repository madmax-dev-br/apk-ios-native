import Foundation

/// java.lang.Runtime: one per process, answering from the iOS process (CPU count, memory) and
/// keeping shutdown hooks (run when the host closes the app).
enum JavaRuntime {
    static let RT = "Ljava/lang/Runtime;", THREAD = "Ljava/lang/Thread;"
    static var hooks: [JObject] = []
    static var missingLibraries: Set<String> = []

    static func noNativeLibrary(_ vm: VM, _ name: String) throws -> Value {
        if JNILibraries.provides(name) {
            if missingLibraries.insert(name).inserted { print("[vm] biblioteca nativa \(name): substituta em Swift") }
            return .void
        }
        if missingLibraries.insert(name).inserted { print("[vm] biblioteca nativa \(name) pedida: .so não roda no iOS (UnsatisfiedLinkError)")
            if ProcessInfo.processInfo.environment["APKNATIVE_STACKS"] != nil { print("  " + vm.threads.current.frames.reversed().prefix(18).map(\.pretty).joined(separator: "\n  ")) } }
        throw try vm.javaException("Ljava/lang/UnsatisfiedLinkError;", "dlopen failed: library \"\(name)\" not found (APK Native não carrega .so)")
    }

    static func register(_ fw: Framework) {
        cleaner(fw)
        charsets(fw)
        // String.CASE_INSENSITIVE_ORDER: compareToIgnoreCase as a Comparator
        let CI = "Lapknative/CaseInsensitiveComparator;"
        fw.define(CI, "Ljava/lang/Object;", interfaces: ["Ljava/util/Comparator;", "Ljava/io/Serializable;"]) { d in
            d.m("compare(Ljava/lang/Object;Ljava/lang/Object;)I") { vm, a in
                guard let x = a[1].obj, let y = a[2].obj else { throw try vm.npe("compare(null)") }
                return try vm.callVirtual(x, "compareToIgnoreCase", "(Ljava/lang/String;)I", [.ref(y)])
            }
        }
        if let str = fw.definition("Ljava/lang/String;") {
            str.statics.append(("CASE_INSENSITIVE_ORDER", "Ljava/util/Comparator;"))
            let k = str.statics.count - 1, previous = str.staticInit
            str.staticInit = { vm, c in try previous?(vm, c); c.staticRefs[k] = try vm.new(CI) }
        }
        fw.define("Lsun/reflect/misc/ReflectUtil;", "Ljava/lang/Object;") { d in
            d.s("ensureMemberAccess(Ljava/lang/Class;Ljava/lang/Class;Ljava/lang/Object;I)V") { _, _ in .void }
            d.s("checkPackageAccess(Ljava/lang/Class;)V") { _, _ in .void }
            d.s("checkPackageAccess(Ljava/lang/String;)V") { _, _ in .void }
            d.s("isPackageAccessible(Ljava/lang/Class;)Z") { _, _ in .z(true) }
            d.s("conservativeCheckMemberAccess(Ljava/lang/reflect/Member;)V") { _, _ in .void }
        }
        // The class whose code called the method that asks (frames hold bytecode methods only: the last one is the asker)
        fw.define("Ljdk/internal/reflect/Reflection;", "Ljava/lang/Object;") { d in
            d.s("getCallerClass()Ljava/lang/Class;") { vm, _ in
                let f = vm.threads.current.frames
                guard f.count >= 2 else { return .null }
                return .ref(try vm.classObject(f[f.count - 2].cls))
            }
            d.s("getClassAccessFlags(Ljava/lang/Class;)I") { _, _ in .i(1) }
            d.s("ensureMemberAccess(Ljava/lang/Class;Ljava/lang/Class;Ljava/lang/Class;I)V") { _, _ in .void }
            d.s("verifyMemberAccess(Ljava/lang/Class;Ljava/lang/Class;Ljava/lang/Class;I)Z") { _, _ in .z(true) }
            d.s("isCallerSensitive(Ljava/lang/reflect/Method;)Z") { _, _ in .z(false) }
        }
        fw.define(RT, "Ljava/lang/Object;") { d in
            d.s("getRuntime()\(RT)") { vm, _ in
                if let r = vm.singletons["runtime"] { return .ref(r) }
                let r = try vm.new(RT); vm.singletons["runtime"] = r; return .ref(r)
            }
            d.m("availableProcessors()I") { _, _ in .i(Int32(ProcessInfo.processInfo.activeProcessorCount)) }
            // Android's default heap limit for a large-heap app; the Simulator has the Mac's memory behind it
            d.m("maxMemory()J") { _, _ in .j(512 << 20) }
            d.m("totalMemory()J") { _, _ in .j(256 << 20) }
            d.m("freeMemory()J") { _, _ in .j(128 << 20) }
            d.noop("gc()V", "runFinalization()V", "traceInstructions(Z)V", "traceMethodCalls(Z)V")
            d.m("addShutdownHook(\(THREAD))V") { _, a in if let t = a[1].obj { hooks.append(t) }; return .void }
            d.m("removeShutdownHook(\(THREAD))Z") { _, a in
                let n = hooks.count; hooks.removeAll { $0 === a[1].obj }; return .z(hooks.count != n)
            }
            d.m("exit(I)V") { vm, a in
                throw VMFailure(message: "o app chamou Runtime.exit(\(a[1].int))")
            }
            d.m("halt(I)V") { vm, a in throw VMFailure(message: "o app chamou Runtime.halt(\(a[1].int))") }
            d.m("exec(Ljava/lang/String;)Ljava/lang/Process;") { vm, _ in
                throw try vm.javaException("Ljava/io/IOException;", "processos externos não existem no iOS")
            }
            d.m("exec([Ljava/lang/String;)Ljava/lang/Process;") { vm, _ in
                throw try vm.javaException("Ljava/io/IOException;", "processos externos não existem no iOS")
            }
            d.m("loadLibrary0(Ljava/lang/Class;Ljava/lang/String;)V") { vm, a in try noNativeLibrary(vm, "lib\(vm.str(a[2]) ?? "").so") }
            d.m("loadLibrary(Ljava/lang/String;)V") { vm, a in try noNativeLibrary(vm, "lib\(vm.str(a[1]) ?? "").so") }
            d.m("load0(Ljava/lang/Class;Ljava/lang/String;)V") { vm, a in try noNativeLibrary(vm, vm.str(a[2]) ?? "") }
            d.m("load(Ljava/lang/String;)V") { vm, a in try noNativeLibrary(vm, vm.str(a[1]) ?? "") }
        }
    }

    /// java.lang.ref.Cleaner without a collector: objects are never found unreachable, so an action runs only when
    /// the code calls clean() itself (as close()/shutdown() do), and at most once.
    static func cleaner(_ fw: Framework) {
        let CL = "Ljava/lang/ref/Cleaner;", CA = "Ljava/lang/ref/Cleaner$Cleanable;", IMPL = "Lapknative/Cleanable;"
        func make(_ vm: VM) throws -> Value {
            if let c = vm.singletons["cleaner"] { return .ref(c) }
            let c = try vm.new(CL); vm.singletons["cleaner"] = c; return .ref(c)
        }
        fw.interface(CA, "clean()V")
        fw.define(IMPL, "Ljava/lang/Object;", interfaces: [CA]) { d in
            d.m("clean()V") { vm, a in
                guard let box = a[0].obj?.peer as? Box<JObject?>, let action = box.value else { return .void }
                box.value = nil
                try vm.callVirtual(action, "run", "()V")
                return .void
            }
        }
        fw.define(CL, "Ljava/lang/Object;") { d in
            d.s("create()\(CL)") { vm, _ in try make(vm) }
            d.s("create(Ljava/util/concurrent/ThreadFactory;)\(CL)") { vm, _ in try make(vm) }
            d.m("register(Ljava/lang/Object;Ljava/lang/Runnable;)\(CA)") { vm, a in
                let c = try vm.new(IMPL); c.peer = Box<JObject?>(a[2].obj); return .ref(c)
            }
        }
        fw.define("Ljdk/internal/ref/CleanerFactory;", "Ljava/lang/Object;") { d in
            d.s("cleaner()\(CL)") { vm, _ in try make(vm) }
        }
    }

    // MARK: Charsets

    /// Charset.forName and friends on the JDK's pure-Java sun.nio.cs charsets (libcore.dex): Android's own resolve
    /// through ICU's native converters, which do not exist here.
    static let charsetClasses: [String: String] = [
        "UTF-8": "Lsun/nio/cs/UTF_8;", "US-ASCII": "Lsun/nio/cs/US_ASCII;", "ISO-8859-1": "Lsun/nio/cs/ISO_8859_1;",
        "UTF-16": "Lsun/nio/cs/UTF_16;", "UTF-16BE": "Lsun/nio/cs/UTF_16BE;", "UTF-16LE": "Lsun/nio/cs/UTF_16LE;",
        "UTF-32": "Lsun/nio/cs/UTF_32;", "UTF-32BE": "Lsun/nio/cs/UTF_32BE;", "UTF-32LE": "Lsun/nio/cs/UTF_32LE;",
        "CESU-8": "Lsun/nio/cs/CESU_8;"]
    static let charsetAliases: [String: String] = [
        "UTF8": "UTF-8", "UNICODE-1-1-UTF-8": "UTF-8", "ASCII": "US-ASCII", "US_ASCII": "US-ASCII", "ISO646-US": "US-ASCII",
        "ANSI_X3.4-1968": "US-ASCII", "CP367": "US-ASCII", "646": "US-ASCII", "ISO8859_1": "ISO-8859-1",
        "ISO_8859_1": "ISO-8859-1", "ISO-8859-1:1987": "ISO-8859-1", "LATIN1": "ISO-8859-1", "L1": "ISO-8859-1",
        "8859_1": "ISO-8859-1", "CP819": "ISO-8859-1", "ISO8859-1": "ISO-8859-1", "UTF_16": "UTF-16", "UTF16": "UTF-16",
        "UNICODE": "UTF-16", "UNICODEBIG": "UTF-16", "UTF_16BE": "UTF-16BE", "UTF_16LE": "UTF-16LE", "UNICODEBIGUNMARKED": "UTF-16BE",
        "UNICODELITTLEUNMARKED": "UTF-16LE", "X-UTF-16LE": "UTF-16LE", "UTF_32": "UTF-32", "UTF32": "UTF-32",
        "UTF_32BE": "UTF-32BE", "UTF_32LE": "UTF-32LE", "WINDOWS-1252": "ISO-8859-1", "CP1252": "ISO-8859-1"]

    static func charset(_ vm: VM, _ name: String) throws -> JObject? {
        let up = name.uppercased()
        guard let canonical = charsetClasses[up] != nil ? up : charsetAliases[up], let cls = charsetClasses[canonical] else { return nil }
        if let c = vm.singletons["charset:" + canonical] { return c }
        let c = try vm.new(cls)
        try vm.callVirtual(c, "<init>", "()V")
        vm.singletons["charset:" + canonical] = c
        return c
    }

    private static func charsets(_ fw: Framework) {
        let CHS = "Ljava/nio/charset/Charset;", S = "Ljava/lang/String;"
        func forName(_ vm: VM, _ v: Value) throws -> JObject {
            guard let name = vm.str(v) else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "Null charset name") }
            if let c = try charset(vm, name) { return c }
            throw try vm.javaException("Ljava/nio/charset/UnsupportedCharsetException;", name)
        }
        fw.overlay(CHS) { d in
            d.s("forName(\(S))\(CHS)") { vm, a in .ref(try forName(vm, a[0])) }
            d.s("forName(\(S)\(CHS))\(CHS)") { vm, a in
                guard let n = vm.str(a[0]), let c = try charset(vm, n) else { return a[1] }
                return .ref(c)
            }
            d.s("forNameUEE(\(S))\(CHS)") { vm, a in
                guard let n = vm.str(a[0]), let c = try charset(vm, n) else {
                    throw try vm.javaException("Ljava/io/UnsupportedEncodingException;", vm.str(a[0]))
                }
                return .ref(c)
            }
            d.s("lookup(\(S))\(CHS)") { vm, a in .ref(try vm.str(a[0]).flatMap { try charset(vm, $0) }) }
            d.s("isSupported(\(S))Z") { vm, a in .z(try vm.str(a[0]).flatMap { try charset(vm, $0) } != nil) }
            d.s("defaultCharset()\(CHS)") { vm, _ in .ref(try charset(vm, "UTF-8")) }
            d.s("availableCharsets()Ljava/util/SortedMap;") { vm, _ in
                let m = try vm.new("Ljava/util/TreeMap;"); try vm.callVirtual(m, "<init>", "()V")
                for n in charsetClasses.keys.sorted() {
                    try vm.callVirtual(m, "put", "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;", [.ref(vm.string(n)), .ref(try charset(vm, n))])
                }
                return .ref(m)
            }
        }
        // jdk.internal.access.SharedSecrets: the JavaLangAccess fast paths the JDK charsets call
        let JLA = "Ljdk/internal/access/JavaLangAccess;", IMPL = "Lapknative/JavaLangAccess;"
        fw.interface(JLA, "decodeASCII([BI[CII)I", "encodeASCII([CI[BII)I", "inflateBytesToChars([BI[CII)V",
                     "countPositives([BII)I")
        fw.define(IMPL, "Ljava/lang/Object;", interfaces: [JLA]) { d in
            func arr(_ v: Value) -> JArray { v.obj as! JArray }
            d.m("decodeASCII([BI[CII)I") { _, a in
                let src = arr(a[1]), dst = arr(a[3]), sp = Int(a[2].int), dp = Int(a[4].int), n = Int(a[5].int)
                var i = 0
                while i < n, src.prims[sp + i] >= 0 { dst.prims[dp + i] = src.prims[sp + i]; i += 1 }
                return .i(Int32(i))
            }
            d.m("encodeASCII([CI[BII)I") { _, a in
                let src = arr(a[1]), dst = arr(a[3]), sp = Int(a[2].int), dp = Int(a[4].int), n = Int(a[5].int)
                var i = 0
                while i < n, src.prims[sp + i] < 0x80 { dst.prims[dp + i] = src.prims[sp + i]; i += 1 }
                return .i(Int32(i))
            }
            d.m("inflateBytesToChars([BI[CII)V") { _, a in
                let src = arr(a[1]), dst = arr(a[3]), sp = Int(a[2].int), dp = Int(a[4].int), n = Int(a[5].int)
                for i in 0..<n { dst.prims[dp + i] = src.prims[sp + i] & 0xff }
                return .void
            }
            d.m("countPositives([BII)I") { _, a in
                let src = arr(a[1]), off = Int(a[2].int), n = Int(a[3].int)
                var i = 0
                while i < n, src.prims[off + i] >= 0 { i += 1 }
                return .i(Int32(i))
            }
        }
        fw.define("Ljdk/internal/access/SharedSecrets;", "Ljava/lang/Object;") { d in
            d.s("getJavaLangAccess()\(JLA)") { vm, _ in
                if let o = vm.singletons["jla"] { return .ref(o) }
                let o = try vm.new(IMPL); vm.singletons["jla"] = o; return .ref(o)
            }
        }
    }
}
