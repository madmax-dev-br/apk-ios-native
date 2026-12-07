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

    static func register(_ fw: Framework) {
        fw.define(CL, "Ljava/lang/Object;") { d in
            d.noop("<init>()V", "<init>(\(CL))V")
            d.m("loadClass(\(S))Ljava/lang/Class;") { vm, a in try load(vm, a[1]) }
            d.m("loadClass(\(S)Z)Ljava/lang/Class;") { vm, a in try load(vm, a[1]) }
            d.m("findClass(\(S))Ljava/lang/Class;") { vm, a in try load(vm, a[1]) }
            d.m("findLoadedClass(\(S))Ljava/lang/Class;") { vm, a in (try? load(vm, a[1])) ?? .null }
            d.m("getParent()\(CL)") { _, _ in .null }
            d.m("getResource(\(S))Ljava/net/URL;") { _, _ in .null }
            d.m("getResources(\(S))Ljava/util/Enumeration;") { vm, _ in
                try vm.callStatic(vm.cls("Ljava/util/Collections;"), "emptyEnumeration", "()Ljava/util/Enumeration;")
            }
            d.m("getResourceAsStream(\(S))Ljava/io/InputStream;") { vm, a in .ref(try resourceStream(vm, vm.str(a[1]) ?? "")) }
            d.m("getPackage(\(S))Ljava/lang/Package;") { _, _ in .null }
            d.m("setDefaultAssertionStatus(Z)V") { _, _ in .void }
            d.m("setClassAssertionStatus(\(S)Z)V") { _, _ in .void }
            d.m("setPackageAssertionStatus(\(S)Z)V") { _, _ in .void }
            d.m("clearAssertionStatus()V") { _, _ in .void }
            d.s("getSystemClassLoader()\(CL)") { vm, _ in .ref(try appLoader(vm)) }
            d.s("getSystemResourceAsStream(\(S))Ljava/io/InputStream;") { vm, a in .ref(try resourceStream(vm, vm.str(a[0]) ?? "")) }
            d.s("getSystemResource(\(S))Ljava/net/URL;") { _, _ in .null }
        }
        fw.define(BASE, CL) { d in
            d.fields = [("pathList", "Ldalvik/system/DexPathList;")]
            d.noop("<init>(\(S)Ljava/io/File;\(S)\(CL))V", "<init>(\(S)\(S)\(CL))V", "addDexPath(\(S))V")
            d.m("findLibrary(\(S))\(S)") { _, _ in .null }
            d.m("getLdLibraryPath()\(S)") { vm, _ in vm.jstr("/data/app/\(vm.apk.packageName)/lib/arm64") }
            d.m("toString()\(S)") { vm, _ in
                vm.jstr("dalvik.system.PathClassLoader[DexPathList[[zip file \"/data/app/\(vm.apk.packageName)/base.apk\"],nativeLibraryDirectories=[/data/app/\(vm.apk.packageName)/lib/arm64, /system/lib64]]]")
            }
        }
        fw.define(PATH, BASE) { d in
            d.noop("<init>()V", "<init>(\(S)\(CL))V", "<init>(\(S)\(S)\(CL))V")
        }
        fw.define("Ldalvik/system/DelegateLastClassLoader;", PATH) { d in d.noop("<init>(\(S)\(CL))V") }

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
        cls.m("getResource(\(S))Ljava/net/URL;") { _, _ in .null }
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
