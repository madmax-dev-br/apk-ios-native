import Foundation

/// The bridges: framework classes implemented natively (java.lang core, android.*), the counterpart of the lab's
/// *-host.js files. A class the APK defines itself wins (its own AndroidX, Kotlin stdlib...), except the java.lang core.
final class Framework {
    final class Def {
        let name: String
        let sup: String?
        var interfaces: [String] = []
        var isInterface = false
        var access: Int32?                     // DEX access flags (enum, final...); default public
        var fields: [(String, String)] = []
        var statics: [(String, String)] = []
        var methods: [(sig: String, isStatic: Bool, fn: NativeFn?)] = []
        var peer: (() -> AnyObject)?
        var staticInit: ((VM, JClass) throws -> Void)?
        /// Overlay: the class itself comes from the boot DEX (OpenJDK / AOSP bytecode); only these methods are Swift.
        var overlay = false
        init(name: String, sup: String?) { self.name = name; self.sup = sup }

        /// instance method (a[0] is `this`)
        func m(_ sig: String, _ fn: @escaping NativeFn) { methods.append((sig, false, fn)) }
        /// static method
        func s(_ sig: String, _ fn: @escaping NativeFn) { methods.append((sig, true, fn)) }
        /// abstract method of an interface or an abstract class: dispatch must find the app's implementation
        func abstract(_ sig: String) { methods.append((sig, false, nil)) }
        /// a method that does nothing and returns its type's default
        func noop(_ sigs: String...) {
            for sig in sigs {
                let ret = JMethod.split(String(sig[sig.firstIndex(of: "(")!...])).1
                methods.append((sig, false, { _, _ in Framework.defaultValue(ret) }))
            }
        }
    }

    static let coreClasses: Set<String> = ["Ljava/lang/Object;", "Ljava/lang/String;", "Ljava/lang/Class;", "Ljava/lang/StringBuilder;",
                                           "Ljava/lang/Integer;", "Ljava/lang/Throwable;"]
    private var defs: [String: Def] = [:]

    init() {
        JavaLang.register(self)
        JavaStrings.register(self)
        JavaCore.register(self)
        JavaThreads.register(self)
        Reflection.register(self)
        PlatformStatics.register(self)
        AndroidFramework.register(self)
        AndroidUtil.register(self)
        VarHandles.register(self)
        JavaTime.register(self)
        JavaRuntime.register(self); JavaNio.register(self)
        AndroidPackages.register(self)
        AndroidServices.register(self)
        AndroidActivity.register(self)
        AndroidViewExtras.register(self)
        Themes.register(self)
        XmlParserBridge.register(self)
        Graphics.register(self)
        MatrixNatives.register(self)
        TextNatives.register(self)
        BreakIterators.register(self)
        MotionEvents.register(self)
        MotionEvents.registerViews(self)
        WebViews.register(self)
        ZipFileNatives.register(self)
        Fonts.register(self)
        BitmapFactories.register(self)
        UnixFS.register(self)
        ObjectStreams.register(self)
        Tls.register(self)
        Crypto.register(self)
        Idn.register(self)
        PlatformFragments.register(self)
        PendingIntents.register(self)
        Choreographer.register(self)
        Gestures.register(self)
        ViewStubs.register(self)
        JavaLayout.register(self)
        ViewConfigurationBridge.register(self)
        AndroidServices.statFs(self)
        AndroidConfig.register(self)
        SharedPrefs.register(self)
        ClassLoaders.register(self)
        // StringBuffer: StringBuilder's bridge (all files' methods) under the synchronized class's name; the VM lock
        // already serializes Java code, so no extra locking is needed
        if let sb = defs["Ljava/lang/StringBuilder;"] {
            let SBF = "Ljava/lang/StringBuffer;"
            define(SBF, sb.sup, interfaces: sb.interfaces) { d in
                d.peer = sb.peer
                d.methods = sb.methods.map { ($0.sig.replacingOccurrences(of: "Ljava/lang/StringBuilder;", with: SBF), $0.isStatic, $0.fn) }
                d.m("<init>(\(SBF))V") { vm, a in (a[0].obj!.peer as! Box<String>).value = try vm.toJavaString(a[1].obj); return .void }
            }
        }
        // PersistableBundle: Bundle's bridge under its own name (same typed key/value store)
        if let b = defs["Landroid/os/Bundle;"] {
            let PB = "Landroid/os/PersistableBundle;"
            define(PB, b.sup, interfaces: b.interfaces) { d in
                d.peer = b.peer
                d.methods = b.methods.map { ($0.sig.replacingOccurrences(of: "Landroid/os/Bundle;", with: PB), $0.isStatic, $0.fn) }
                d.m("<init>(\(PB))V") { _, a in a[0].obj!.peer = AndroidUtil.bundleData(a[1].obj)?.copy() ?? AndroidUtil.BundleData(); return .void }
                d.m("putPersistableBundle(Ljava/lang/String;\(PB))V") { vm, a in
                    AndroidUtil.bundleData(a[0].obj)?.put(vm.str(a[1]) ?? "null", a[2], PB); return .void
                }
                d.m("getPersistableBundle(Ljava/lang/String;)\(PB)") { vm, a in
                    guard let e = AndroidUtil.bundleData(a[0].obj)?.values[vm.str(a[1]) ?? "null"], e.type == PB else { return .null }
                    return e.value
                }
                d.m("deepCopy()\(PB)") { vm, a in
                    let o = try vm.new(PB); o.peer = AndroidUtil.bundleData(a[0].obj)?.copy() ?? AndroidUtil.BundleData(); return .ref(o)
                }
            }
        }
    }

    @discardableResult
    func define(_ name: String, _ sup: String? = "Ljava/lang/Object;", interfaces: [String] = [], _ body: (Def) -> Void = { _ in }) -> Def {
        let d = Def(name: name, sup: name == "Ljava/lang/Object;" ? nil : sup)
        d.interfaces = interfaces
        body(d)
        defs[name] = d
        return d
    }

    /// A Java enum made here: its constants (in ordinal order), values() and valueOf(String).
    func enumeration(_ name: String, _ constants: [String], _ body: (Def) -> Void = { _ in }) {
        define(name, "Ljava/lang/Enum;") { d in
            d.access = 0x4019
            d.statics = constants.map { ($0, name) } + [("$VALUES", "[" + name)]
            d.staticInit = { vm, c in
                let enumInit = try vm.cls("Ljava/lang/Enum;").methods["<init>(Ljava/lang/String;I)V"]
                let all = try vm.newArray("[" + name, constants.count)
                for (i, n) in constants.enumerated() {
                    let o = try vm.new(c)
                    if let m = enumInit { _ = try vm.invoke(m, [.ref(o), .ref(vm.string(n)), .i(Int32(i))]) }
                    c.staticRefs[i] = o; all.refs[i] = o
                }
                c.staticRefs[constants.count] = all
            }
            d.s("values()[\(name)") { vm, _ in
                let c = try vm.cls(name); try vm.ensureInit(c)
                let src = c.staticRefs[constants.count] as! JArray
                let out = try vm.newArray("[" + name, src.length); out.refs = src.refs
                return .ref(out)
            }
            d.s("valueOf(Ljava/lang/String;)\(name)") { vm, a in
                let c = try vm.cls(name); try vm.ensureInit(c)
                guard let i = constants.firstIndex(of: vm.str(a[0]) ?? "") else {
                    throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "No enum constant \(c.javaName).\(vm.str(a[0]) ?? "null")")
                }
                return .ref(c.staticRefs[i])
            }
            body(d)
        }
    }

    /// A class loaded from the boot DEX with some methods replaced by Swift (those that touch VM internals:
    /// String's representation, caches, natives). Every other method runs the original bytecode.
    @discardableResult
    func overlay(_ name: String, _ body: (Def) -> Void) -> Def {
        let d = define(name, nil, body)
        d.overlay = true
        return d
    }

    /// Applies an overlay's Swift methods, extra statics and peer onto a class loaded from the boot DEX.
    func applyOverlay(_ d: Def, to c: JClass) {
        for (sig, isStatic, fn) in d.methods {
            let i = sig.firstIndex(of: "(")!
            let key = sig
            if let m = c.methods[key], m.cls === c { m.native = fn; continue }
            let m = JMethod(cls: c, name: String(sig[..<i]), desc: String(sig[i...]), isStatic: isStatic, isAbstract: fn == nil, native: fn)
            c.methods[m.key] = m
        }
        for (n, t) in d.statics where c.staticFields[n] == nil {
            c.staticFields[n] = .init(slot: c.staticPrims.count, type: t)
            c.staticPrims.append(0); c.staticRefs.append(nil)
            c.fieldOrder.append((n, true))
        }
        if let p = d.peer { c.peerFactory = p }
        if let si = d.staticInit { c.staticInit = si }
    }

    func interface(_ name: String, extends: [String] = [], _ abstracts: String...) {
        define(name, "Ljava/lang/Object;", interfaces: extends) { d in d.isInterface = true; for a in abstracts { d.abstract(a) } }
    }

    func definition(_ name: String) -> Def? { defs[name] }

    func build(_ d: Def, into c: JClass, vm: VM) throws {
        if let s = d.sup { c.superclass = try vm.cls(s) }
        c.interfaces = try d.interfaces.map { try vm.cls($0) }
        c.isInterface = d.isInterface
        if let a = d.access { c.access = a }
        var slot = c.superclass?.instanceSlots ?? 0
        for (n, t) in d.fields { c.instanceFields[n] = .init(slot: slot, type: t); c.fieldOrder.append((n, false)); slot += 1 }
        c.instanceSlots = slot
        for (k, (n, t)) in d.statics.enumerated() { c.staticFields[n] = .init(slot: k, type: t); c.fieldOrder.append((n, true)) }
        c.staticPrims = Array(repeating: 0, count: d.statics.count)
        c.staticRefs = Array(repeating: nil, count: d.statics.count)
        for (sig, isStatic, fn) in d.methods {
            let i = sig.firstIndex(of: "(")!
            let m = JMethod(cls: c, name: String(sig[..<i]), desc: String(sig[i...]), isStatic: isStatic, isAbstract: fn == nil, native: fn)
            if isStatic { m.access |= 0x8 }
            c.methods[m.key] = m
            c.methodOrder.append(m)
        }
        c.peerFactory = d.peer
        c.staticInit = d.staticInit
    }

    static func defaultValue(_ type: String) -> Value {
        switch type.first {
        case "V": return .void
        case "L", "[": return .null
        case "J": return .j(0)
        case "F": return .f(0)
        case "D": return .d(0)
        default: return .i(0)
        }
    }
}

/// Small helpers for writing bridges.
extension VM {
    func str(_ v: Value) -> String? { (v.obj as? JString)?.value }
    func jstr(_ s: String?) -> Value { .ref(s.map { string($0) }) }
    /// Text of a CharSequence argument (a String, or any object through its toString()).
    func text(_ v: Value) throws -> String? {
        guard let o = v.obj else { return nil }
        if let s = o as? JString { return s.value }
        return try toJavaString(o)
    }
    func peer<T: AnyObject>(_ v: Value, _ type: T.Type) throws -> T {
        guard let o = v.obj else { throw try npe("null receiver") }
        if let p = o.peer as? T { return p }
        throw VMFailure(message: "objeto \(o.cls.javaName) sem estado nativo \(T.self)")
    }
}

/// A mutable box used as the peer of StringBuilder and similar classes.
final class Box<T> { var value: T; init(_ v: T) { value = v } }
