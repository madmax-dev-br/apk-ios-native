import Foundation

/// android.util helpers that are plain data transforms (not in the AOSP framework.dex the app uses).
enum AndroidUtil {
    static func register(_ fw: Framework) {
        base64(fw)
        process(fw)
        bundle(fw)
    }

    // MARK: java.util helpers for bridges

    static func arrayList(_ vm: VM, _ items: [JObject?]) throws -> JObject {
        let l = try vm.new("Ljava/util/ArrayList;")
        try vm.callVirtual(l, "<init>", "()V")
        for o in items { try vm.callVirtual(l, "add", "(Ljava/lang/Object;)Z", [.ref(o)]) }
        return l
    }
    static func hashSet(_ vm: VM, _ items: [JObject?]) throws -> JObject {
        let l = try vm.new("Ljava/util/HashSet;")
        try vm.callVirtual(l, "<init>", "()V")
        for o in items { try vm.callVirtual(l, "add", "(Ljava/lang/Object;)Z", [.ref(o)]) }
        return l
    }

    // MARK: android.os.Bundle: typed values by key, in insertion order

    final class BundleData {
        var keys: [String] = []
        var values: [String: (value: Value, type: String)] = [:]
        func put(_ k: String, _ v: Value, _ t: String) { if values[k] == nil { keys.append(k) }; values[k] = (v, t) }
        func remove(_ k: String) { if values.removeValue(forKey: k) != nil { keys.removeAll { $0 == k } } }
        func copy() -> BundleData { let c = BundleData(); c.keys = keys; c.values = values; return c }
    }
    static func bundleData(_ o: JObject?) -> BundleData? { o?.peer as? BundleData }
    static func newBundle(_ vm: VM, _ data: BundleData = BundleData()) throws -> JObject {
        let o = try vm.new("Landroid/os/Bundle;"); o.peer = data; return o
    }

    private static func bundle(_ fw: Framework) {
        let B = "Landroid/os/Bundle;"
        // put/get suffix and value type; primitives come back with the type's default when absent or of another type
        let typed: [(String, String)] = [
            ("String", "Ljava/lang/String;"), ("CharSequence", "Ljava/lang/CharSequence;"), ("Int", "I"), ("Boolean", "Z"),
            ("Long", "J"), ("Float", "F"), ("Double", "D"), ("Byte", "B"), ("Char", "C"), ("Short", "S"),
            ("Bundle", B), ("Parcelable", "Landroid/os/Parcelable;"), ("Serializable", "Ljava/io/Serializable;"),
            ("IntArray", "[I"), ("LongArray", "[J"), ("BooleanArray", "[Z"), ("ByteArray", "[B"), ("FloatArray", "[F"),
            ("DoubleArray", "[D"), ("CharArray", "[C"), ("ShortArray", "[S"), ("StringArray", "[Ljava/lang/String;"),
            ("CharSequenceArray", "[Ljava/lang/CharSequence;"), ("ParcelableArray", "[Landroid/os/Parcelable;"),
            ("StringArrayList", "Ljava/util/ArrayList;"), ("IntegerArrayList", "Ljava/util/ArrayList;"),
            ("ParcelableArrayList", "Ljava/util/ArrayList;"), ("CharSequenceArrayList", "Ljava/util/ArrayList;"),
            ("SparseParcelableArray", "Landroid/util/SparseArray;"), ("Binder", "Landroid/os/IBinder;"), ("Size", "Landroid/util/Size;"),
        ]
        fw.define(B, "Ljava/lang/Object;", interfaces: ["Landroid/os/Parcelable;", "Ljava/lang/Cloneable;"]) { d in
            d.peer = { BundleData() }
            d.statics = [("EMPTY", B)]
            d.staticInit = { vm, c in c.staticRefs[0] = try newBundle(vm) }
            func b(_ v: Value) -> BundleData { (v.obj?.peer as? BundleData) ?? BundleData() }
            func key(_ vm: VM, _ v: Value) -> String { vm.str(v) ?? "" }
            d.noop("<init>()V", "<init>(I)V", "<init>(Ljava/lang/ClassLoader;)V", "setClassLoader(Ljava/lang/ClassLoader;)V")
            d.m("<init>(Landroid/os/Bundle;)V") { _, a in a[0].obj!.peer = b(a[1]).copy(); return .void }
            d.m("<init>(Landroid/os/PersistableBundle;)V") { _, a in a[0].obj!.peer = b(a[1]).copy(); return .void }
            d.m("getClassLoader()Ljava/lang/ClassLoader;") { _, _ in .null }
            for (name, t) in typed {
                d.m("put\(name)(Ljava/lang/String;\(t))V") { vm, a in b(a[0]).put(key(vm, a[1]), a[2], t); return .void }
                d.m("get\(name)(Ljava/lang/String;)\(t)") { vm, a in
                    guard let e = b(a[0]).values[key(vm, a[1])] else { return Framework.defaultValue(t) }
                    if t.count == 1 && e.type != t { return Framework.defaultValue(t) }
                    return e.value
                }
                if t.count == 1 || t == "Ljava/lang/String;" || t == "Ljava/lang/CharSequence;" {
                    d.m("get\(name)(Ljava/lang/String;\(t))\(t)") { vm, a in
                        guard let e = b(a[0]).values[key(vm, a[1])], t.count > 1 || e.type == t else { return a[2] }
                        return t.count > 1 && e.value.obj == nil ? a[2] : e.value
                    }
                }
            }
            // API 33 typed getters: getParcelable(key, Class) ...
            for name in ["Parcelable", "Serializable", "ParcelableArrayList", "ParcelableArray", "SparseParcelableArray"] {
                let t = typed.first { $0.0 == name }!.1
                d.m("get\(name)(Ljava/lang/String;Ljava/lang/Class;)\(t == "[Landroid/os/Parcelable;" ? "[Ljava/lang/Object;" : t)") { vm, a in
                    b(a[0]).values[key(vm, a[1])]?.value ?? .null
                }
            }
            d.m("get(Ljava/lang/String;)Ljava/lang/Object;") { vm, a in
                guard let e = b(a[0]).values[key(vm, a[1])] else { return .null }
                return e.type.count == 1 ? .ref(try Reflection.box(vm, e.value, e.type)) : e.value
            }
            d.m("putAll(Landroid/os/Bundle;)V") { _, a in
                let dst = b(a[0]), src = b(a[1])
                for k in src.keys { if let e = src.values[k] { dst.put(k, e.value, e.type) } }
                return .void
            }
            d.m("containsKey(Ljava/lang/String;)Z") { vm, a in .z(b(a[0]).values[key(vm, a[1])] != nil) }
            d.m("remove(Ljava/lang/String;)V") { vm, a in b(a[0]).remove(key(vm, a[1])); return .void }
            d.m("clear()V") { _, a in let x = b(a[0]); x.keys = []; x.values = [:]; return .void }
            d.m("size()I") { _, a in .i(Int32(b(a[0]).keys.count)) }
            d.m("isEmpty()Z") { _, a in .z(b(a[0]).keys.isEmpty) }
            d.m("keySet()Ljava/util/Set;") { vm, a in .ref(try hashSet(vm, b(a[0]).keys.map { vm.string($0) })) }
            d.m("deepCopy()Landroid/os/Bundle;") { vm, a in .ref(try newBundle(vm, b(a[0]).copy())) }
            d.m("clone()Ljava/lang/Object;") { vm, a in .ref(try newBundle(vm, b(a[0]).copy())) }
            d.m("describeContents()I") { _, _ in .i(0) }
            d.m("hasFileDescriptors()Z") { _, _ in .z(false) }
            d.m("toString()Ljava/lang/String;") { vm, a in vm.jstr("Bundle[\(b(a[0]).keys.joined(separator: ", "))]") }
        }
    }

    // MARK: android.os.Process: one app process, its ids taken from iOS

    private static let start = Date()
    private static func process(_ fw: Framework) {
        fw.define("Landroid/os/Process;", "Ljava/lang/Object;") { d in
            d.s("myPid()I") { _, _ in .i(getpid()) }
            d.s("myUid()I") { _, _ in .i(10_000 + Int32(truncatingIfNeeded: getuid() % 10_000)) }
            d.s("myTid()I") { vm, _ in .i(Int32(truncatingIfNeeded: vm.threads.current.id)) }
            d.s("myUserHandle()Landroid/os/UserHandle;") { _, _ in .null }
            d.s("myProcessName()Ljava/lang/String;") { vm, _ in vm.jstr(vm.apk.packageName) }
            d.s("getElapsedCpuTime()J") { _, _ in .j(Int64(clock()) * 1000 / Int64(CLOCKS_PER_SEC)) }
            // the clocks at process start: now minus the time since start
            let started: NativeFn = { _, _ in .j(Int64((ProcessInfo.processInfo.systemUptime - Date().timeIntervalSince(start)) * 1000)) }
            d.s("getStartElapsedRealtime()J", started)
            d.s("getStartUptimeMillis()J", started)
            d.s("setThreadPriority(I)V") { _, _ in .void }
            d.s("setThreadPriority(II)V") { _, _ in .void }
            d.s("getThreadPriority(I)I") { _, _ in .i(0) }
            d.s("is64Bit()Z") { _, _ in .z(true) }
            d.s("isIsolated()Z") { _, _ in .z(false) }
            d.s("isApplicationUid(I)Z") { _, _ in .z(true) }
            d.s("killProcess(I)V") { _, _ in .void }
            d.s("sendSignal(II)V") { _, _ in .void }
        }
    }

    static func bytes(_ v: Value, _ off: Int = 0, _ len: Int? = nil) -> [UInt8] {
        guard let a = v.obj as? JArray else { return [] }
        let n = len ?? a.length - off
        return (off..<off + n).map { UInt8(truncatingIfNeeded: a.prims[$0]) }
    }
    static func byteArray(_ vm: VM, _ b: [UInt8]) throws -> JArray {
        let arr = try vm.newArray("[B", b.count)
        for (i, x) in b.enumerated() { arr.prims[i] = Int64(Int8(bitPattern: x)) }
        return arr
    }

    // MARK: android.util.Base64 (flags: NO_PADDING 1, NO_WRAP 2, CRLF 4, URL_SAFE 8)

    private static let std = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
    private static let url = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    static func encode(_ input: [UInt8], _ flags: Int32) -> [UInt8] {
        let alpha = flags & 8 != 0 ? url : std
        let pad = flags & 1 == 0, wrap = flags & 2 == 0, crlf = flags & 4 != 0
        var out: [UInt8] = []; out.reserveCapacity(input.count * 4 / 3 + 4)
        var line = 0
        var i = 0
        while i < input.count {
            let n = min(3, input.count - i)
            let b0 = UInt32(input[i]), b1 = n > 1 ? UInt32(input[i + 1]) : 0, b2 = n > 2 ? UInt32(input[i + 2]) : 0
            let v = b0 << 16 | b1 << 8 | b2
            out.append(alpha[Int(v >> 18 & 63)]); out.append(alpha[Int(v >> 12 & 63)])
            if n > 1 { out.append(alpha[Int(v >> 6 & 63)]) } else if pad { out.append(61) }
            if n > 2 { out.append(alpha[Int(v & 63)]) } else if pad { out.append(61) }
            i += 3; line += 1
            if wrap && line == 19 { if crlf { out.append(13) }; out.append(10); line = 0 }
        }
        if wrap && line > 0 { if crlf { out.append(13) }; out.append(10) }
        return out
    }

    static func decode(_ vm: VM, _ input: [UInt8]) throws -> [UInt8] {
        var out: [UInt8] = []; out.reserveCapacity(input.count * 3 / 4)
        var acc: UInt32 = 0, bits = 0
        for c in input {
            let v: UInt32
            switch c {
            case 65...90: v = UInt32(c - 65)
            case 97...122: v = UInt32(c - 71)
            case 48...57: v = UInt32(c + 4)
            case 43, 45: v = 62
            case 47, 95: v = 63
            case 61: return out   // padding ends the data
            case 9, 10, 13, 32: continue
            default: throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "bad base-64")
            }
            acc = acc << 6 | v; bits += 6
            if bits >= 8 { bits -= 8; out.append(UInt8(acc >> UInt32(bits) & 0xff)) }
        }
        return out
    }

    private static func base64(_ fw: Framework) {
        fw.define("Landroid/util/Base64;", "Ljava/lang/Object;") { d in
            d.s("encode([BI)[B") { vm, a in .ref(try byteArray(vm, encode(bytes(a[0]), a[1].int))) }
            d.s("encode([BIII)[B") { vm, a in .ref(try byteArray(vm, encode(bytes(a[0], Int(a[1].int), Int(a[2].int)), a[3].int))) }
            d.s("encodeToString([BI)Ljava/lang/String;") { vm, a in vm.jstr(String(decoding: encode(bytes(a[0]), a[1].int), as: UTF8.self)) }
            d.s("encodeToString([BIII)Ljava/lang/String;") { vm, a in
                vm.jstr(String(decoding: encode(bytes(a[0], Int(a[1].int), Int(a[2].int)), a[3].int), as: UTF8.self))
            }
            d.s("decode([BI)[B") { vm, a in .ref(try byteArray(vm, decode(vm, bytes(a[0])))) }
            d.s("decode([BIII)[B") { vm, a in .ref(try byteArray(vm, decode(vm, bytes(a[0], Int(a[1].int), Int(a[2].int))))) }
            d.s("decode(Ljava/lang/String;I)[B") { vm, a in
                guard let s = vm.str(a[0]) else { throw try vm.npe("Base64.decode(null)") }
                return .ref(try byteArray(vm, decode(vm, Array(s.utf8))))
            }
        }
    }
}
