import Foundation

/// The app's class loader: one dalvik.system.PathClassLoader over base.apk, as Context.getClassLoader() and
/// Class.getClassLoader() return on a phone. loadClass goes to the VM's resolution (APK, then framework);
/// getResourceAsStream reads the Java resources packed at the APK's root.
enum ClassLoaders {
    static let CL = "Ljava/lang/ClassLoader;", BASE = "Ldalvik/system/BaseDexClassLoader;", PATH = "Ldalvik/system/PathClassLoader;"
    static let S = "Ljava/lang/String;"

    static func appLoader(_ vm: VM) throws -> JObject {
        if let o = vm.singletons[PATH] { return o }
        let o = try vm.new(PATH); vm.singletons[PATH] = o; return o
    }

    static func load(_ vm: VM, _ name: Value) throws -> Value {
        guard let n = vm.str(name) else { throw try vm.npe("loadClass(null)") }
        let desc = n.hasPrefix("[") ? n.replacingOccurrences(of: ".", with: "/") : "L" + n.replacingOccurrences(of: ".", with: "/") + ";"
        let k = try vm.cls(desc)
        if k.isPhantom { throw try vm.javaException("Ljava/lang/ClassNotFoundException;", n) }
        return .ref(try vm.classObject(k))
    }

    static func resourceStream(_ vm: VM, _ name: String) throws -> JObject? {
        let entry = name.hasPrefix("/") ? String(name.dropFirst()) : name
        guard let bytes = try vm.apk.archive.read(entry) else { return nil }
        let s = try vm.new("Ljava/io/ByteArrayInputStream;")
        try vm.callVirtual(s, "<init>", "([B)V", [.ref(try AndroidUtil.byteArray(vm, bytes))])
        return s
    }

    /// An APK entry as the class loader names it on a phone: jar:file:/data/app/<pkg>/base.apk!/<entry> (DexPathList
    /// findResource), else null. As in apk-browser-lab (java-io-host.js entryURL).
    static func resourceURL(_ vm: VM, _ name: String) throws -> JObject? {
        let entry = String(name.drop(while: { $0 == "/" }))
        guard vm.apk.archive.entries[entry] != nil else { return nil }
        let u = try vm.new("Ljava/net/URL;")
        try vm.callVirtual(u, "<init>", "(\(S))V", [.ref(vm.string("jar:file:/data/app/\(vm.apk.packageName)/base.apk!/\(entry)"))])
        return u
    }
    static func resources(_ vm: VM, _ name: String) throws -> Value {
        let collections = try vm.cls("Ljava/util/Collections;")
        guard let u = try resourceURL(vm, name) else { return try vm.callStatic(collections, "emptyEnumeration", "()Ljava/util/Enumeration;") }
        let list = try vm.new("Ljava/util/ArrayList;")
        try vm.callVirtual(list, "<init>", "()V")
        try vm.callVirtual(list, "add", "(Ljava/lang/Object;)Z", [.ref(u)])
        return try vm.callStatic(collections, "enumeration", "(Ljava/util/Collection;)Ljava/util/Enumeration;", [.ref(list)])
    }

    static func register(_ fw: Framework) {
        fw.define(CL, "Ljava/lang/Object;") { d in
            d.noop("<init>()V", "<init>(\(CL))V")
            d.m("loadClass(\(S))Ljava/lang/Class;") { vm, a in try load(vm, a[1]) }
            d.m("loadClass(\(S)Z)Ljava/lang/Class;") { vm, a in try load(vm, a[1]) }
            d.m("findClass(\(S))Ljava/lang/Class;") { vm, a in try load(vm, a[1]) }
            d.m("findLoadedClass(\(S))Ljava/lang/Class;") { vm, a in (try? load(vm, a[1])) ?? .null }
            d.m("getParent()\(CL)") { _, _ in .null }
            d.m("getResource(\(S))Ljava/net/URL;") { vm, a in .ref(try resourceURL(vm, vm.str(a[1]) ?? "")) }
            d.m("getResources(\(S))Ljava/util/Enumeration;") { vm, a in try resources(vm, vm.str(a[1]) ?? "") }
            d.m("getResourceAsStream(\(S))Ljava/io/InputStream;") { vm, a in .ref(try resourceStream(vm, vm.str(a[1]) ?? "")) }
            d.m("getPackage(\(S))Ljava/lang/Package;") { _, _ in .null }
            d.m("setDefaultAssertionStatus(Z)V") { _, _ in .void }
            d.m("setClassAssertionStatus(\(S)Z)V") { _, _ in .void }
            d.m("setPackageAssertionStatus(\(S)Z)V") { _, _ in .void }
            d.m("clearAssertionStatus()V") { _, _ in .void }
            d.s("getSystemClassLoader()\(CL)") { vm, _ in .ref(try appLoader(vm)) }
            d.s("getSystemResourceAsStream(\(S))Ljava/io/InputStream;") { vm, a in .ref(try resourceStream(vm, vm.str(a[0]) ?? "")) }
            d.s("getSystemResource(\(S))Ljava/net/URL;") { vm, a in .ref(try resourceURL(vm, vm.str(a[0]) ?? "")) }
            d.s("getSystemResources(\(S))Ljava/util/Enumeration;") { vm, a in try resources(vm, vm.str(a[0]) ?? "") }
        }
        fw.define(BASE, CL) { d in
            d.fields = [("pathList", "Ldalvik/system/DexPathList;")]
            d.m("<init>(\(S)Ljava/io/File;\(S)\(CL))V") { vm, a in try loadPaths(vm, vm.str(a[1])); return .void }
            d.m("<init>(\(S)\(S)\(CL))V") { vm, a in try loadPaths(vm, vm.str(a[1])); return .void }
            d.m("addDexPath(\(S))V") { vm, a in try loadPaths(vm, vm.str(a[1])); return .void }
            d.m("addDexPath(\(S)Z)V") { vm, a in try loadPaths(vm, vm.str(a[1])); return .void }
            d.m("findLibrary(\(S))\(S)") { _, _ in .null }
            d.m("getLdLibraryPath()\(S)") { vm, _ in vm.jstr("/data/app/\(vm.apk.packageName)/lib/arm64") }
            d.m("toString()\(S)") { vm, _ in
                vm.jstr("dalvik.system.PathClassLoader[DexPathList[[zip file \"/data/app/\(vm.apk.packageName)/base.apk\"],nativeLibraryDirectories=[/data/app/\(vm.apk.packageName)/lib/arm64, /system/lib64]]]")
            }
        }
        fw.define(PATH, BASE) { d in
            d.noop("<init>()V")
            d.m("<init>(\(S)\(CL))V") { vm, a in try loadPaths(vm, vm.str(a[1])); return .void }
            d.m("<init>(\(S)\(S)\(CL))V") { vm, a in try loadPaths(vm, vm.str(a[1])); return .void }
        }
        fw.define("Ldalvik/system/DelegateLastClassLoader;", PATH) { d in
            d.m("<init>(\(S)\(CL))V") { vm, a in try loadPaths(vm, vm.str(a[1])); return .void }
            d.m("<init>(\(S)\(S)\(CL))V") { vm, a in try loadPaths(vm, vm.str(a[1])); return .void }
        }
        fw.define("Ldalvik/system/DexClassLoader;", BASE) { d in
            d.m("<init>(\(S)\(S)\(S)\(CL))V") { vm, a in try loadPaths(vm, vm.str(a[1])); return .void }
        }
        fw.define("Ldalvik/system/InMemoryDexClassLoader;", BASE) { d in
            let BB = "Ljava/nio/ByteBuffer;"
            d.m("<init>(\(BB)\(CL))V") { vm, a in try loadBuffers(vm, [a[1].obj]); return .void }
            d.m("<init>([\(BB)\(CL))V") { vm, a in try loadBuffers(vm, (a[1].obj as? JArray)?.refs ?? []); return .void }
            d.m("<init>([\(BB)\(S)\(CL))V") { vm, a in try loadBuffers(vm, (a[1].obj as? JArray)?.refs ?? []); return .void }
        }
        dexFile(fw)

        assets(fw)
        guard let ctx = fw.definition(AndroidFramework.CTX), let cls = fw.definition("Ljava/lang/Class;") else { return }
        ctx.m("getClassLoader()\(CL)") { vm, _ in .ref(try appLoader(vm)) }
        cls.m("getClassLoader()\(CL)") { vm, a in
            (a[0].obj?.peer as? JClass)?.isPrimitive == true ? .null : .ref(try appLoader(vm))
        }
        cls.m("getResourceAsStream(\(S))Ljava/io/InputStream;") { vm, a in
            var n = vm.str(a[1]) ?? ""
            if !n.hasPrefix("/"), let k = a[0].obj?.peer as? JClass, let slash = k.name.lastIndex(of: "/") {
                n = String(k.name.dropFirst()[..<slash]) + "/" + n   // relative to the class's package
            }
            return .ref(try resourceStream(vm, n))
        }
        cls.m("getResource(\(S))Ljava/net/URL;") { vm, a in
            guard var n = vm.str(a[1]) else { throw try vm.npe("getResource(null)") }
            if !n.hasPrefix("/"), let k = a[0].obj?.peer as? JClass, let slash = k.name.lastIndex(of: "/") {
                n = String(k.name.dropFirst()[..<slash]) + "/" + n   // relative to the class's package
            }
            return .ref(try resourceURL(vm, n))
        }
    }

    // MARK: code loaded at run time (dalvik.system.DexFile and the DEX class loaders)
    // As in apk-browser-lab's class-loader-host.js, the DEX bytes are parsed by the same reader as the APK's and join the
    // VM's class index; this runtime has one namespace, so every loader (and the app's) sees them.

    static let DEXFILE = "Ldalvik/system/DexFile;"
    final class DexPeer { let name: String; let classes: [String]; var closed = false
        init(name: String, classes: [String]) { self.name = name; self.classes = classes } }

    /// The DEX images of a file: the file itself ("dex\n" magic) or the classes*.dex of a ZIP/JAR/APK.
    static func dexImages(_ vm: VM, _ bytes: [UInt8], _ label: String) throws -> [[UInt8]] {
        if bytes.count >= 4, bytes[0] == 0x64, bytes[1] == 0x65, bytes[2] == 0x78, bytes[3] == 0x0a { return [bytes] }
        if bytes.count >= 2, bytes[0] == 0x50, bytes[1] == 0x4b {
            let zip = try ZipArchive(data: Data(bytes))
            let names = zip.entries.keys.filter { $0.hasPrefix("classes") && $0.hasSuffix(".dex") && !$0.contains("/") }
                .sorted { ($0.count, $0) < ($1.count, $1) }
            return try names.compactMap { try zip.read($0) }
        }
        throw try vm.javaException("Ljava/io/IOException;", "No original dex files found for dex location \(label)")
    }

    @discardableResult
    static func loadFile(_ vm: VM, _ path: String) throws -> [DexFile] {
        let host = try Posix.path(vm, .ref(vm.string(path)))
        guard let data = FileManager.default.contents(atPath: host) else {
            throw try vm.javaException("Ljava/io/IOException;", "Failed to open dex files from \(path)")
        }
        let dexes = try dexImages(vm, [UInt8](data), path).map { try vm.addDex($0) }
        vm.trace("DEX carregado em tempo de execução: \(path) (\(dexes.count) arquivo(s), \(dexes.reduce(0) { $0 + $1.classDefIndex.count }) classes)")
        return dexes
    }
    static func loadPaths(_ vm: VM, _ list: String?) throws {
        guard let list else { return }
        for p in list.split(separator: ":") where !p.isEmpty {
            if String(p) == "/data/app/\(vm.apk.packageName)/base.apk" { continue }   // the app's own code is already loaded
            try loadFile(vm, String(p))
        }
    }
    static func loadBuffers(_ vm: VM, _ buffers: [JObject?]) throws {
        for b in buffers {
            guard let b else { throw try vm.npe("dexBuffers == null") }
            let dup = try vm.callVirtual(b, "duplicate", "()Ljava/nio/ByteBuffer;").obj!
            let n = Int(try vm.callVirtual(dup, "remaining", "()I").int)
            let arr = try vm.newArray("[B", n)
            try vm.callVirtual(dup, "get", "([B)Ljava/nio/ByteBuffer;", [.ref(arr)])
            let bytes = arr.prims.map { UInt8(truncatingIfNeeded: $0) }
            for image in try dexImages(vm, bytes, "in-memory") { try vm.addDex(image) }
        }
    }

    static func dexFile(_ fw: Framework) {
        fw.define(DEXFILE, "Ljava/lang/Object;", interfaces: ["Ljava/io/Closeable;"]) { d in
            func open(_ vm: VM, _ o: JObject, _ path: String) throws {
                let dexes = try loadFile(vm, path)
                o.peer = DexPeer(name: path, classes: dexes.flatMap { $0.classDefIndex.keys }.sorted())
            }
            func peer(_ vm: VM, _ v: Value) throws -> DexPeer {
                guard let p = v.obj?.peer as? DexPeer, !p.closed else {
                    throw try vm.javaException("Ljava/lang/IllegalStateException;", "Attempt to use a closed DexFile")
                }
                return p
            }
            d.m("<init>(\(S))V") { vm, a in try open(vm, a[0].obj!, vm.str(a[1]) ?? ""); return .void }
            d.m("<init>(Ljava/io/File;)V") { vm, a in try open(vm, a[0].obj!, try Posix.filePath(vm, a[1])); return .void }
            d.m("<init>(\(S)\(S)I)V") { vm, a in try open(vm, a[0].obj!, vm.str(a[1]) ?? ""); return .void }
            d.s("loadDex(\(S)\(S)I)\(DEXFILE)") { vm, a in
                let o = try vm.new(DEXFILE); try open(vm, o, vm.str(a[0]) ?? ""); return .ref(o)
            }
            d.m("getName()\(S)") { vm, a in vm.jstr(try peer(vm, a[0]).name) }
            d.m("toString()\(S)") { vm, a in vm.jstr(try peer(vm, a[0]).name) }
            d.m("close()V") { _, a in (a[0].obj?.peer as? DexPeer)?.closed = true; return .void }
            let loadClass: NativeFn = { vm, a in
                let p = try peer(vm, a[0])
                guard let n = vm.str(a[1]) else { throw try vm.npe("name == null") }
                let desc = "L" + n.replacingOccurrences(of: ".", with: "/") + ";"
                guard p.classes.contains(desc) else { return .null }
                return .ref(try vm.classObject(vm.cls(desc)))
            }
            d.m("loadClass(\(S)\(CL))Ljava/lang/Class;", loadClass)
            d.m("loadClassBinaryName(\(S)\(CL)Ljava/util/List;)Ljava/lang/Class;", loadClass)
            d.m("entries()Ljava/util/Enumeration;") { vm, a in
                let p = try peer(vm, a[0])
                let list = try vm.new("Ljava/util/ArrayList;")
                try vm.callVirtual(list, "<init>", "()V")
                for c in p.classes {
                    let name = String(c.dropFirst().dropLast()).replacingOccurrences(of: "/", with: ".")
                    try vm.callVirtual(list, "add", "(Ljava/lang/Object;)Z", [.ref(vm.string(name))])
                }
                return try vm.callStatic(vm.cls("Ljava/util/Collections;"), "enumeration", "(Ljava/util/Collection;)Ljava/util/Enumeration;", [.ref(list)])
            }
            d.s("isDexOptNeeded(\(S))Z") { _, _ in .z(false) }
        }
    }

    // MARK: AssetManager: the APK's assets/ directory

    static let AM = "Landroid/content/res/AssetManager;"
    static func assetManager(_ vm: VM) throws -> JObject {
        if let o = vm.singletons[AM] { return o }
        let o = try vm.new(AM); vm.singletons[AM] = o; return o
    }

    private static func assets(_ fw: Framework) {
        fw.define(AM, "Ljava/lang/Object;", interfaces: ["Ljava/lang/AutoCloseable;"]) { d in
            let open: NativeFn = { vm, a in
                let name = vm.str(a[1]) ?? ""
                guard let s = try resourceStream(vm, "assets/" + name) else {
                    throw try vm.javaException("Ljava/io/FileNotFoundException;", name)
                }
                return .ref(s)
            }
            d.m("open(\(S))Ljava/io/InputStream;", open)
            d.m("open(\(S)I)Ljava/io/InputStream;", open)
            d.m("list(\(S))[Ljava/lang/String;") { vm, a in
                var dir = "assets/" + (vm.str(a[1]) ?? "")
                if !dir.hasSuffix("/") { dir += "/" }
                var names: [String] = []
                for k in vm.apk.archive.entries.keys where k.hasPrefix(dir) {
                    let rest = k.dropFirst(dir.count)
                    if let first = rest.split(separator: "/").first, !names.contains(String(first)) { names.append(String(first)) }
                }
                names.sort()
                let arr = try vm.newArray("[Ljava/lang/String;", names.count)
                for (i, n) in names.enumerated() { arr.refs[i] = vm.string(n) }
                return .ref(arr)
            }
            d.m("openFd(\(S))Landroid/content/res/AssetFileDescriptor;") { vm, a in
                throw try vm.javaException("Ljava/io/FileNotFoundException;", "openFd não suportado: \(vm.str(a[1]) ?? "")")
            }
            d.m("getLocales()[Ljava/lang/String;") { vm, _ in .ref(try vm.newArray("[Ljava/lang/String;", 0)) }
            d.m("close()V") { _, _ in .void }
        }
        guard let ctx = fw.definition(AndroidFramework.CTX) else { return }
        ctx.m("getAssets()\(AM)") { vm, _ in .ref(try assetManager(vm)) }
        fw.definition("Landroid/content/res/Resources;")?.m("getAssets()\(AM)") { vm, _ in .ref(try assetManager(vm)) }
    }
}
