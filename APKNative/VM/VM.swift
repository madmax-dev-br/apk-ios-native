import Foundation

/// The Dalvik virtual machine: class loading from the APK's DEX files, the framework bridges for everything else,
/// resolution caches per DEX, and the call boundary between bytecode and native methods.
final class VM {
    let apk: APK
    private(set) var dexes: [DexFile]
    let framework: Framework
    weak var host: AndroidHost?
    private(set) var classes: [String: JClass] = [:]
    private var classDefs: [String: (DexFile, Int)] = [:]
    /// AOSP framework compiled from source (apk-web's framework-aosp/framework.dex): the fallback for every
    /// java.* / android.* class the Swift bridges do not define.
    private var bootDefs: [String: (DexFile, Int)] = [:]
    /// Boot DEX files, in priority order: AOSP framework.dex, then libcore.dex (OpenJDK java.base pieces it lacks).
    let bootDexes: [DexFile]

    // per-DEX resolution caches, indexed by pool index
    var methodCache: [[JMethod?]]
    var fieldCache: [[ResolvedField?]]
    var typeCache: [[JClass?]]
    var stringCache: [[JString?]]

    struct ResolvedField { let owner: JClass; let slot: Int; let isStatic: Bool; let isRef: Bool }

    let threads = VMThreads()
    var depth = 0
    var instructionsExecuted = 0
    var log: [String] = []
    /// One-per-app framework objects (the PackageManager, system services...), by name.
    var singletons: [String: JObject] = [:]
    /// System properties, the values an Android 14 device reports (java.vm.name Dalvik, os.arch aarch64...).
    lazy var systemProperties: [String: String] = {
        let loc = Foundation.Locale.current
        return [
            "java.vm.name": "Dalvik", "java.vm.version": "2.1.0", "java.vm.vendor": "The Android Project",
            "java.vm.specification.version": "0.9", "java.specification.version": "0.9", "java.version": "0",
            "java.vendor": "The Android Project", "java.vendor.url": "http://www.android.com/",
            "java.class.version": "50.0", "java.class.path": ".", "java.home": "/system", "java.boot.class.path": "",
            "java.io.tmpdir": NSTemporaryDirectory(), "java.runtime.name": "Android Runtime", "java.runtime.version": "0.9",
            "os.name": "Linux", "os.arch": "aarch64", "os.version": "6.1.0-android14",
            "file.separator": "/", "path.separator": ":", "line.separator": "\n", "file.encoding": "UTF-8",
            "user.home": "", "user.name": "", "user.dir": "/",
            "user.language": loc.language.languageCode?.identifier ?? "en", "user.region": loc.region?.identifier ?? "US",
            "http.agent": "Dalvik/2.1.0 (Linux; U; Android 14; APK Native Build/UP1A)",
            "android.icu.library.version": "72.1", "android.icu.unicode.version": "15.0",
        ]
    }()

    init(apk: APK) throws {
        self.apk = apk
        if let s = ProcessInfo.processInfo.environment["APKNATIVE_STACKS"], let n = Double(s) { threads.startStackDumps(every: n) }
        var all = try apk.dexFiles.enumerated().map { try DexFile(bytes: $0.element, index: $0.offset) }
        var boot: [DexFile] = []
        for name in ["framework", "libcore"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "dex"),
                  let data = try? Data(contentsOf: url, options: .alwaysMapped) else { continue }
            let d = try DexFile(bytes: [UInt8](data), index: all.count)
            all.append(d); boot.append(d)
        }
        bootDexes = boot
        dexes = all
        methodCache = dexes.map { Array(repeating: nil, count: $0.methodCount) }
        fieldCache = dexes.map { Array(repeating: nil, count: $0.fieldCount) }
        typeCache = dexes.map { Array(repeating: nil, count: $0.typeCount) }
        stringCache = dexes.map { Array(repeating: nil, count: $0.stringCount) }
        framework = Framework()
        for dex in dexes where !boot.contains(where: { $0 === dex }) { for (desc, i) in dex.classDefIndex where classDefs[desc] == nil { classDefs[desc] = (dex, i) } }
        // framework.dex first; libcore.dex (whole OpenJDK classes) replaces its java.* classes, which apk-web trimmed
        // to what its JS host completes (java.util.Arrays without copyOf, for one).
        for (k, b) in boot.enumerated() {
            for (desc, i) in b.classDefIndex where bootDefs[desc] == nil || (k > 0 && desc.hasPrefix("Ljava/") && !desc.hasPrefix("Ljava/util/concurrent/")) { bootDefs[desc] = (b, i) }
        }
    }

    /// Code loaded at run time (dalvik.system.DexFile, DexClassLoader, InMemoryDexClassLoader): its classes join the
    /// app's namespace; a name the APK or an earlier load already defines keeps that definition.
    @discardableResult
    func addDex(_ bytes: [UInt8]) throws -> DexFile {
        let d = try DexFile(bytes: bytes, index: dexes.count)
        dexes.append(d)
        methodCache.append(Array(repeating: nil, count: d.methodCount))
        fieldCache.append(Array(repeating: nil, count: d.fieldCount))
        typeCache.append(Array(repeating: nil, count: d.typeCount))
        stringCache.append(Array(repeating: nil, count: d.stringCount))
        for (desc, i) in d.classDefIndex where classDefs[desc] == nil { classDefs[desc] = (d, i) }
        return d
    }

    func trace(_ s: String) { log.append(s); if log.count > 400 { log.removeFirst(100) }; print("[vm]", s) }

    // MARK: class loading

    static let platformPrefixes = ["Landroid/", "Ljava/", "Ljavax/", "Ldalvik/", "Llibcore/", "Lsun/", "Ljdk/", "Lorg/json/",
                                   "Lorg/xmlpull/", "Lorg/w3c/", "Lorg/xml/", "Lcom/android/internal/"]
    static func isPlatformName(_ desc: String) -> Bool { platformPrefixes.contains { desc.hasPrefix($0) } }

    func cls(_ desc: String) throws -> JClass {
        if let c = classes[desc] { return c }
        if desc.hasPrefix("[") {
            let c = JClass(name: desc)
            classes[desc] = c
            c.superclass = try cls("Ljava/lang/Object;")
            c.interfaces = [try cls("Ljava/lang/Cloneable;"), try cls("Ljava/io/Serializable;")]
            c.initState = 2
            return c
        }
        if desc.count == 1 {   // primitive type (for Class objects of int.class and arrays)
            let c = JClass(name: desc); c.initState = 2; classes[desc] = c; return c
        }
        // The APK's own classes win, except for the core of java.lang the runtime itself is built on, and except where
        // Android's class loading is parent-first: a platform class the runtime provides (bridge or boot DEX) shadows
        // the APK's copy, as the boot class loader does for compile-time stubs apps ship (some throw in <clinit>).
        if let (dex, i) = classDefs[desc], !Framework.coreClasses.contains(desc),
           !(Self.isPlatformName(desc) && (framework.definition(desc) != nil || bootDefs[desc] != nil)) {
            return try loadFromDex(desc, dex, i)
        }
        if let def = framework.definition(desc), def.overlay {
            guard let (dex, i) = bootDefs[desc] else { throw VMFailure(message: "overlay \(desc) sem classe no DEX de boot") }
            let c = try loadFromDex(desc, dex, i)
            framework.applyOverlay(def, to: c)
            return c
        }
        if let def = framework.definition(desc) {
            let c = JClass(name: desc)
            classes[desc] = c
            c.isFramework = true
            try framework.build(def, into: c, vm: self)
            return c
        }
        if let (dex, i) = classDefs[desc] { return try loadFromDex(desc, dex, i) }
        if let (dex, i) = bootDefs[desc] { return try loadFromDex(desc, dex, i) }
        // Not in the APK and not bridged: a phantom. Type checks work (an app class can implement a framework interface
        // no code calls); calling into it or touching its fields fails naming the API.
        let c = JClass(name: desc)
        c.isPhantom = true; c.isFramework = true
        classes[desc] = c
        if desc != "Ljava/lang/Object;" { c.superclass = try cls("Ljava/lang/Object;") }
        c.initState = 2
        trace("classe sem ponte: \(c.javaName)")
        return c
    }

    private func loadFromDex(_ desc: String, _ dex: DexFile, _ i: Int) throws -> JClass {
        let def = dex.classDef(i)
        let c = JClass(name: desc)
        classes[desc] = c
        c.dex = dex; c.classDefIndex = i
        c.isInterface = def.access & 0x200 != 0
        c.access = Int32(truncatingIfNeeded: def.access)
        if let s = def.superIdx { c.superclass = try cls(dex.type(s)) }
        c.interfaces = try dex.typeList(def.interfacesOff).map { try cls($0) }
        let data = dex.classData(def.classDataOff)
        var slot = c.superclass?.instanceSlots ?? 0
        for f in data.instanceFields {
            let ref = dex.field(f.fieldIdx)
            let n = dex.string(ref.nameIdx)
            c.instanceFields[n] = .init(slot: slot, type: dex.type(ref.typeIdx), access: Int32(truncatingIfNeeded: f.access)); slot += 1
            c.fieldOrder.append((n, false))
        }
        c.instanceSlots = slot
        for (k, f) in data.staticFields.enumerated() {
            let ref = dex.field(f.fieldIdx)
            let n = dex.string(ref.nameIdx)
            c.staticFields[n] = .init(slot: k, type: dex.type(ref.typeIdx), access: Int32(truncatingIfNeeded: f.access))
            c.fieldOrder.append((n, true))
        }
        c.staticPrims = Array(repeating: 0, count: data.staticFields.count)
        c.staticRefs = Array(repeating: nil, count: data.staticFields.count)
        for m in data.directMethods + data.virtualMethods {
            let ref = dex.method(m.methodIdx)
            let jm = JMethod(cls: c, name: dex.string(ref.nameIdx), desc: dex.descriptor(proto: ref.protoIdx),
                             isStatic: m.access & 0x8 != 0, isAbstract: m.access & 0x400 != 0,
                             dex: dex, codeOff: m.codeOff)
            jm.isSynchronized = m.access & 0x20000 != 0   // ACC_DECLARED_SYNCHRONIZED
            jm.access = Int32(truncatingIfNeeded: m.access)
            c.methodOrder.append(jm)
            if m.access & 0x100 != 0 {
                let isBoot = bootDexes.contains { $0 === dex }
                if isBoot, let n = NativeMethods.lookup(desc, jm.key) { jm.native = n }
                else if isBoot { jm.native = { _, _ in throw VMFailure.unimplemented("método nativo do framework \(jm.pretty)") } }
                else if let n = JNILibraries.lookup(desc, jm.key) { jm.native = n }
                else {
                    // As on Android when the .so never loaded: a catchable UnsatisfiedLinkError naming the method
                    jm.native = { vm, _ in
                        throw try vm.javaException("Ljava/lang/UnsatisfiedLinkError;", "No implementation found for \(jm.pretty) (APK Native não carrega .so)")
                    }
                }
            }
            c.methods[jm.key] = jm
        }
        // Static values from the class definition (constants of static final fields).
        let values = dex.encodedArray(at: def.staticValuesOff)
        for (k, v) in values.enumerated() where k < data.staticFields.count {
            switch v {
            case .int(let n): c.staticPrims[k] = n
            case .float(let f): c.staticPrims[k] = Int64(f.bitPattern)
            case .double(let d): c.staticPrims[k] = Int64(bitPattern: d.bitPattern)
            case .bool(let b): c.staticPrims[k] = b ? 1 : 0
            case .string(let s): c.staticRefs[k] = string(dex, s)
            case .type(let t): c.staticRefs[k] = try classObject(cls(dex.type(t)))
            default: break
            }
        }
        if let pf = c.superclass?.peerFactoryChain { c.peerFactory = pf }
        return c
    }

    /// Runs <clinit> the first time a class is used (superclasses first), as the JVM spec says.
    /// Another thread that meets a class still being initialized waits for it (the JVM's init lock), with the VM lock
    /// released; the initializing thread itself goes on (a recursive use). A <clinit> that throws leaves the class usable.
    func ensureInit(_ c: JClass) throws {
        if c.initState == 2 { return }
        let me = threads.current
        if c.initState == 1 {
            if c.initThread === me { return }
            while c.initState == 1 { threads.release(); usleep(500); threads.acquire() }
            return
        }
        c.initState = 1; c.initThread = me
        defer { c.initState = 2; c.initThread = nil }
        if let s = c.superclass { try ensureInit(s) }
        if let si = c.staticInit { try si(self, c) }
        if let clinit = c.methods["<clinit>()V"], clinit.cls === c { _ = try invoke(clinit, []) }
    }

    // MARK: objects

    func new(_ c: JClass) throws -> JObject {
        if c.isPhantom { throw VMFailure.unimplemented("new \(c.javaName)") }
        if c.isInterface { throw VMFailure(message: "new de interface \(c.javaName)") }
        try ensureInit(c)
        if c.name == "Ljava/lang/String;" { return JString(cls: c, value: "") }
        let o = JObject(cls: c)
        if let f = c.peerFactory ?? c.peerFactoryChain { o.peer = f() }
        return o
    }
    func new(_ desc: String) throws -> JObject { try new(cls(desc)) }

    func newArray(_ desc: String, _ n: Int) throws -> JArray {
        if n < 0 { throw try javaException("Ljava/lang/NegativeArraySizeException;", "\(n)") }
        return JArray(cls: try cls(desc), length: n)
    }

    func string(_ s: String) -> JString { JString(cls: try! cls("Ljava/lang/String;"), value: s) }
    func string(_ dex: DexFile, _ i: Int) -> JString {
        if let s = stringCache[dex.index][i] { return s }
        let s = string(dex.string(i))   // const-string: interned per DEX entry, as ART interns literals
        stringCache[dex.index][i] = s
        return s
    }

    func classObject(_ c: JClass) throws -> JObject {
        if let o = c.classObject { return o }
        let o = JObject(cls: try cls("Ljava/lang/Class;"))
        o.peer = c
        c.classObject = o
        return o
    }

    func javaException(_ desc: String, _ message: String? = nil) throws -> JavaException {
        let o = try new(desc)
        o.setRef("detailMessage", message.map { string($0) })
        o.peer = JavaStack(frames: threads.current.frames.reversed().map(\.pretty))
        return JavaException(obj: o)
    }
    func npe(_ what: String) throws -> JavaException { try javaException("Ljava/lang/NullPointerException;", what) }

    // MARK: resolution (by DEX pool index)

    func resolveType(_ dex: DexFile, _ i: Int) throws -> JClass {
        if let c = typeCache[dex.index][i] { return c }
        let c = try cls(dex.type(i))
        typeCache[dex.index][i] = c
        return c
    }

    func resolveMethod(_ dex: DexFile, _ i: Int) throws -> JMethod {
        if let m = methodCache[dex.index][i] { return m }
        let ref = dex.method(i)
        let c = try resolveType(dex, ref.classIdx)
        let key = dex.string(ref.nameIdx) + dex.descriptor(proto: ref.protoIdx)
        let m: JMethod
        if let found = c.findMethod(key) { m = found }
        else if c.name.hasPrefix("["), key == "clone()Ljava/lang/Object;" { m = try cls("Ljava/lang/Object;").findMethod(key)! }
        else {
            // A method the bridges do not have: a placeholder that fails when it is actually called (the APK may never call it).
            m = JMethod(cls: c, name: dex.string(ref.nameIdx), desc: dex.descriptor(proto: ref.protoIdx), isStatic: false)
            let pretty = m.pretty
            // View-family bridges answer by convention (setters store, getters read back, callbacks do nothing)
            // (an app subclass, e.g. ViewStubCompat or AbstractComposeView, answers as its nearest platform ancestor)
            var base: JClass? = c
            while let b = base, !(b.isFramework || VM.isPlatformName(b.name)) { base = b.superclass }
            m.native = AndroidViewExtras.lenient(base ?? c, m.name, m.desc) ?? { _, _ in throw VMFailure.unimplemented(pretty) }
        }
        methodCache[dex.index][i] = m
        return m
    }

    func resolveField(_ dex: DexFile, _ i: Int, isStatic: Bool) throws -> ResolvedField {
        if let f = fieldCache[dex.index][i] { return f }
        let ref = dex.field(i)
        let c = try resolveType(dex, ref.classIdx)
        let name = dex.string(ref.nameIdx), type = dex.type(ref.typeIdx)
        let isRef = type.hasPrefix("L") || type.hasPrefix("[")
        let r: ResolvedField
        if isStatic {
            guard let (owner, f) = c.staticField(name) else { throw VMFailure.unimplemented("campo estático \(c.javaName).\(name)") }
            r = ResolvedField(owner: owner, slot: f.slot, isStatic: true, isRef: isRef)
        } else {
            guard let f = c.instanceField(name) else { throw VMFailure.unimplemented("campo \(c.javaName).\(name)") }
            r = ResolvedField(owner: c, slot: f.slot, isStatic: false, isRef: isRef)
        }
        fieldCache[dex.index][i] = r
        return r
    }

    // MARK: calls

    /// Debug: APKNATIVE_CALLS=<text> prints every call into a class whose name contains it.
    static let callFilter = ProcessInfo.processInfo.environment["APKNATIVE_CALLS"].flatMap { $0.isEmpty ? nil : $0 }

    func invoke(_ m: JMethod, _ args: [Value]) throws -> Value {
        threads.tick()
        if let f = VM.callFilter, m.cls.name.contains(f) { print("[call] \(m.cls.javaName).\(m.name)\(m.desc)") }
        if m.isSynchronized {
            let lockObj = m.isStatic ? try classObject(m.cls) : args[0].obj!
            threads.monitorEnter(lockObj)
            defer { try? threads.monitorExit(self, lockObj) }
            return try invokeUnsynchronized(m, args)
        }
        return try invokeUnsynchronized(m, args)
    }

    private func invokeUnsynchronized(_ m: JMethod, _ args: [Value]) throws -> Value {
        do { return try invokeBody(m, args) }
        catch var f as VMFailure {
            if f.stack.count < 14 { f.stack.append(m.pretty) }
            throw f
        }
    }

    private func invokeBody(_ m: JMethod, _ args: [Value]) throws -> Value {
        if let n = m.native { return try n(self, args) }
        guard let code = m.code else {
            if m.isAbstract { throw try javaException("Ljava/lang/AbstractMethodError;", m.pretty) }
            throw VMFailure.unimplemented(m.pretty)
        }
        depth += 1
        let rec = threads.current
        rec.frames.append(m)
        defer { depth -= 1; rec.frames.removeLast() }
        if depth > 900 { throw try javaException("Ljava/lang/StackOverflowError;", m.pretty) }
        return try Interpreter.run(self, m, code, args)
    }

    /// A call from a bridge into the app (onClick, run, handleMessage...): virtual dispatch on the receiver.
    @discardableResult
    func callVirtual(_ obj: JObject, _ name: String, _ desc: String, _ args: [Value] = []) throws -> Value {
        guard let m = obj.cls.findVirtual(name + desc) else { throw VMFailure.unimplemented("\(obj.cls.javaName).\(name)\(desc)") }
        return try invoke(m, [.ref(obj)] + args)
    }

    func callStatic(_ c: JClass, _ name: String, _ desc: String, _ args: [Value] = []) throws -> Value {
        guard let m = c.findMethod(name + desc) else { throw VMFailure.unimplemented("\(c.javaName).\(name)\(desc)") }
        try ensureInit(m.cls)
        return try invoke(m, args)
    }

    func toJavaString(_ o: JObject?) throws -> String {
        guard let o else { return "null" }
        if let s = o as? JString { return s.value }
        let r = try callVirtual(o, "toString", "()Ljava/lang/String;")
        return (r.obj as? JString)?.value ?? "null"
    }
}

extension JClass {
    var peerFactoryChain: (() -> AnyObject)? {
        var c: JClass? = self
        while let k = c { if let f = k.peerFactory { return f }; c = k.superclass }
        return nil
    }
}
