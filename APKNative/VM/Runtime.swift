import Foundation

// MARK: - Values and objects

/// A Java value crossing a call boundary (arguments, return values, native methods).
enum Value {
    case void, i(Int32), j(Int64), f(Float), d(Double), ref(JObject?)
    var int: Int32 { switch self { case .i(let v): return v; case .j(let v): return Int32(truncatingIfNeeded: v); case .f(let v): return Int32(v); case .d(let v): return Int32(v); default: return 0 } }
    var long: Int64 { switch self { case .j(let v): return v; case .i(let v): return Int64(v); default: return 0 } }
    var float: Float { switch self { case .f(let v): return v; case .d(let v): return Float(v); case .i(let v): return Float(v); default: return 0 } }
    var double: Double { switch self { case .d(let v): return v; case .f(let v): return Double(v); case .i(let v): return Double(v); case .j(let v): return Double(v); default: return 0 } }
    var bool: Bool { int != 0 }
    var obj: JObject? { if case .ref(let o) = self { return o }; return nil }
    static func z(_ b: Bool) -> Value { .i(b ? 1 : 0) }
    static let null = Value.ref(nil)
}

/// A Java object: instance fields as two slot arrays (primitive bit patterns and references), plus an optional
/// native peer that the framework bridges keep (a View's UIKit view, a StringBuilder's buffer...).
class JObject {
    let cls: JClass
    var prims: [Int64]
    var refs: [JObject?]
    var peer: AnyObject?
    init(cls: JClass) {
        self.cls = cls
        prims = Array(repeating: 0, count: cls.instanceSlots)
        refs = Array(repeating: nil, count: cls.instanceSlots)
    }
    init(cls: JClass, prims: Int, refs: Int) {
        self.cls = cls
        self.prims = Array(repeating: 0, count: prims)
        self.refs = Array(repeating: nil, count: refs)
    }
}

final class JString: JObject {
    /// Set once: at creation, or by a String constructor (`new String(bytes, UTF_8)` runs new-instance, then <init>).
    var value: String { didSet { cachedUTF16 = nil } }
    private var cachedUTF16: [UInt16]?
    var utf16: [UInt16] {
        if let u = cachedUTF16 { return u }
        let u = Array(value.utf16); cachedUTF16 = u; return u
    }
    init(cls: JClass, value: String) { self.value = value; super.init(cls: cls, prims: 0, refs: 0) }
}

/// Arrays keep their elements in `prims` (primitive component) or `refs` (reference component).
final class JArray: JObject {
    let length: Int
    let isRef: Bool
    init(cls: JClass, length: Int) {
        self.length = length
        let comp = cls.name.dropFirst()
        isRef = comp.hasPrefix("L") || comp.hasPrefix("[")
        super.init(cls: cls, prims: isRef ? 0 : length, refs: isRef ? length : 0)
    }
}

// MARK: - Errors

/// A Java exception in flight (catchable by the app's own try/catch).
struct JavaException: Error { let obj: JObject }

/// A failure of the VM itself: an API this runtime does not implement, a malformed DEX. Never caught by Java code;
/// it stops the app and is shown on screen, naming what is missing.
struct VMFailure: Error, CustomStringConvertible {
    let message: String
    var stack: [String] = []
    var description: String { stack.isEmpty ? message : message + "\n  em " + stack.prefix(14).joined(separator: "\n  em ") }
    init(message: String) { self.message = message }
    static func unimplemented(_ what: String) -> VMFailure { VMFailure(message: "API não implementada no APK Native: \(what)") }
}

// MARK: - Classes and methods

typealias NativeFn = (VM, [Value]) throws -> Value

final class JMethod {
    unowned let cls: JClass
    let name: String
    let desc: String
    let params: [String]
    let ret: String
    let isStatic: Bool
    let isAbstract: Bool
    var native: NativeFn?
    var isSynchronized = false
    var access: Int32 = 1   // DEX access flags (public by default for bridges)
    private let codeOff: Int
    private unowned(unsafe) let dex: DexFile?
    private var _code: DexCode?

    init(cls: JClass, name: String, desc: String, isStatic: Bool, isAbstract: Bool = false, native: NativeFn? = nil, dex: DexFile? = nil, codeOff: Int = 0) {
        self.cls = cls; self.name = name; self.desc = desc; self.isStatic = isStatic; self.isAbstract = isAbstract
        self.native = native; self.dex = dex; self.codeOff = codeOff
        (params, ret) = Self.split(desc)
    }
    var key: String { name + desc }
    var code: DexCode? {
        if _code == nil, codeOff != 0, let dex { _code = dex.code(at: codeOff) }
        return _code
    }
    var pretty: String { "\(cls.javaName).\(name)\(desc)" }

    static func split(_ desc: String) -> ([String], String) {
        var params: [String] = []
        let chars = Array(desc.utf8)
        var i = 1
        while i < chars.count, chars[i] != UInt8(ascii: ")") {
            let start = i
            while chars[i] == UInt8(ascii: "[") { i += 1 }
            if chars[i] == UInt8(ascii: "L") { while chars[i] != UInt8(ascii: ";") { i += 1 } }
            i += 1
            params.append(String(decoding: chars[start..<i], as: UTF8.self))
        }
        return (params, String(decoding: chars[(i + 1)...], as: UTF8.self))
    }
}

final class JClass {
    struct Field { let slot: Int; let type: String; var access: Int32 = 1 }
    /// Declaration order, for reflection (getDeclaredFields/Methods list them as declared).
    var fieldOrder: [(name: String, isStatic: Bool)] = []
    var methodOrder: [JMethod] = []
    let name: String                 // descriptor: "Landroid/widget/TextView;"
    var superclass: JClass?
    var interfaces: [JClass] = []
    var isInterface = false
    var isFramework = false          // a bridge of this runtime (android.*, java.*)
    var isPhantom = false            // referenced but neither in the APK nor in the framework: fails on first real use
    var methods: [String: JMethod] = [:]
    var instanceFields: [String: Field] = [:]
    var staticFields: [String: Field] = [:]
    var staticPrims: [Int64] = []
    var staticRefs: [JObject?] = []
    var instanceSlots = 0
    var initState = 0                // 0 not initialized, 1 running <clinit>, 2 done
    var initThread: AnyObject?       // the thread running <clinit> while initState is 1
    var peerFactory: (() -> AnyObject)?
    var staticInit: ((VM, JClass) throws -> Void)?   // framework classes: their static values
    var classObject: JObject?
    var dex: DexFile?
    var classDefIndex = -1
    private var vcache: [String: JMethod] = [:]

    init(name: String) { self.name = name }

    var javaName: String {
        if name.hasPrefix("L") { return String(name.dropFirst().dropLast()).replacingOccurrences(of: "/", with: ".") }
        if name.hasPrefix("[") { return name.replacingOccurrences(of: "/", with: ".") }   // Class.getName of arrays: [Ljava.lang.String;
        return JClass.primitiveNames[name] ?? name
    }
    static let primitiveNames = ["I": "int", "J": "long", "Z": "boolean", "B": "byte", "C": "char", "S": "short", "F": "float", "D": "double", "V": "void"]
    var isPrimitive: Bool { name.count == 1 }
    /// DEX access flags of the class (public, final, interface, abstract, enum...).
    var access: Int32 = 1
    var simpleName: String { String(javaName.split(separator: ".").last ?? "").components(separatedBy: "$").last ?? javaName }

    /// Declared or inherited method, the way invoke-direct/static/super find their target.
    func findMethod(_ key: String) -> JMethod? {
        var c: JClass? = self
        while let k = c { if let m = k.methods[key] { return m }; c = k.superclass }
        return findInInterfaces(key)
    }

    private func findInInterfaces(_ key: String) -> JMethod? {
        var c: JClass? = self
        while let k = c {
            for i in k.interfaces { if let m = i.methods[key] ?? i.findInInterfaces(key) { return m } }
            c = k.superclass
        }
        return nil
    }

    /// Virtual dispatch on the receiver's class: the most derived non-abstract implementation.
    func findVirtual(_ key: String) -> JMethod? {
        if let m = vcache[key] { return m }
        var c: JClass? = self
        var found: JMethod?
        while let k = c {
            if let m = k.methods[key], !m.isAbstract, !m.isStatic { found = m; break }
            c = k.superclass
        }
        if found == nil, let m = findInInterfaces(key), !m.isAbstract { found = m }   // default methods
        if let found { vcache[key] = found }
        return found
    }

    func instanceField(_ name: String) -> Field? {
        var c: JClass? = self
        while let k = c { if let f = k.instanceFields[name] { return f }; c = k.superclass }
        return nil
    }

    func staticField(_ name: String) -> (JClass, Field)? {
        var c: JClass? = self
        while let k = c {
            if let f = k.staticFields[name] { return (k, f) }
            for i in k.interfaces { if let r = i.staticField(name) { return r } }
            c = k.superclass
        }
        return nil
    }

    func isSubclass(of t: JClass) -> Bool {
        if self === t || t.name == "Ljava/lang/Object;" { return true }
        if name.hasPrefix("["), t.name.hasPrefix("[") { return name == t.name }   // covariance checked by the VM
        if let s = superclass, s.isSubclass(of: t) { return true }
        return interfaces.contains { $0.isSubclass(of: t) }
    }

    /// The nearest framework ancestor (for messages and peers).
    var frameworkAncestor: JClass? {
        var c: JClass? = self
        while let k = c { if k.isFramework { return k }; c = k.superclass }
        return nil
    }
}

// MARK: - Object field helpers for the bridges

extension JObject {
    func int(_ field: String) -> Int32 { cls.instanceField(field).map { Int32(truncatingIfNeeded: prims[$0.slot]) } ?? 0 }
    func setInt(_ field: String, _ v: Int32) { if let f = cls.instanceField(field) { prims[f.slot] = Int64(v) } }
    func setLong(_ field: String, _ v: Int64) { if let f = cls.instanceField(field) { prims[f.slot] = v } }
    func setBool(_ field: String, _ v: Bool) { setInt(field, v ? 1 : 0) }
    func ref(_ field: String) -> JObject? { cls.instanceField(field).flatMap { refs[$0.slot] } }
    func setRef(_ field: String, _ v: JObject?) { if let f = cls.instanceField(field) { refs[f.slot] = v } }
}
