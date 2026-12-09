import Foundation

/// Native methods of the AOSP framework.dex (libcore's and the framework's JNI side), implemented in Swift.
/// A native method without an entry here fails naming itself, like every missing API.
enum NativeMethods {
    typealias Impl = (VM, [Value]) throws -> Value

    static func lookup(_ cls: String, _ key: String) -> Impl? {
        let k = cls + "." + key
        // a plain loop: a long `??` chain over these dictionaries is too slow for older Swift type checkers
        let tables: [[String: Impl]] = [table, reflectArray, posix, sysprops, zip, memory, nio, sqlite, net, sockets, parcel]
        for t in tables { if let f = t[k] { return f } }
        // classes whose natives only report to platform services that are absent here: each returns its type's default
        if quietClasses.contains(cls) {
            let ret = JMethod.split(String(key[key.firstIndex(of: "(")!...])).1
            return { _, _ in Framework.defaultValue(ret) }
        }
        return nil
    }
    private static let quietClasses: Set<String> = ["Landroid/os/Trace;", "Llibcore/io/AsynchronousCloseMonitor;", "Ldalvik/system/VMDebug;", "Landroid/os/Debug;",
                                                    "Landroid/util/EventLog;", "Landroid/os/StrictMode;", "Landroid/os/PerformanceCollector;"]
    private static let posix = Posix.natives()
    private static let nio = JavaNio.natives()
    private static let sqlite = SqliteNatives.natives()
    private static let net = Net.natives()
    private static let sockets = Sockets.natives()
    private static let zip = Zip.natives()
    private static let memory = NativeHeap.natives()
    private static let parcel = Parcels.natives()

    // MARK: java.lang.reflect.Array

    private static func array(_ vm: VM, _ v: Value) throws -> JArray {
        guard let o = v.obj else { throw try vm.npe("Array on null") }
        guard let a = o as? JArray else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "Argument is not an array") }
        return a
    }
    private static func index(_ vm: VM, _ a: JArray, _ v: Value) throws -> Int {
        let i = Int(v.int)
        guard i >= 0 && i < a.length else { throw try vm.javaException("Ljava/lang/ArrayIndexOutOfBoundsException;", "length=\(a.length); index=\(i)") }
        return i
    }
    /// Element value of a primitive array slot, typed by the array's component.
    private static func element(_ a: JArray, _ i: Int) -> (Value, String) {
        let t = String(a.cls.name.dropFirst())
        let b = a.prims[i]
        switch t {
        case "J": return (.j(b), t)
        case "F": return (.f(Float(bitPattern: UInt32(truncatingIfNeeded: b))), t)
        case "D": return (.d(Double(bitPattern: UInt64(bitPattern: b))), t)
        default: return (.i(Int32(truncatingIfNeeded: b)), t)
        }
    }
    private static func store(_ a: JArray, _ i: Int, _ v: Value) {
        switch v {
        case .f(let x): a.prims[i] = Int64(Int32(bitPattern: x.bitPattern))
        case .d(let x): a.prims[i] = Int64(bitPattern: x.bitPattern)
        default: a.prims[i] = v.long
        }
    }
    private static func componentClass(_ vm: VM, _ v: Value) throws -> JClass {
        guard let c = v.obj?.peer as? JClass else { throw try vm.npe("Array.newInstance(null)") }
        if c.name == "V" { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "void array") }
        return c
    }

    private static let reflectArray: [String: Impl] = {
        let A = "Ljava/lang/reflect/Array;."
        var t: [String: Impl] = [:]
        t[A + "getLength(Ljava/lang/Object;)I"] = { vm, a in .i(Int32(try array(vm, a[0]).length)) }
        t[A + "newArray(Ljava/lang/Class;I)Ljava/lang/Object;"] = { vm, a in
            let c = try componentClass(vm, a[0]), n = Int(a[1].int)
            guard n >= 0 else { throw try vm.javaException("Ljava/lang/NegativeArraySizeException;", String(n)) }
            return .ref(try vm.newArray("[" + c.name, n))
        }
        t[A + "multiNewArray(Ljava/lang/Class;[I)Ljava/lang/Object;"] = { vm, a in
            let c = try componentClass(vm, a[0])
            let dims = try array(vm, a[1]).prims.map { Int($0) }
            func make(_ d: Int) throws -> JArray {
                let desc = String(repeating: "[", count: dims.count - d) + c.name
                let arr = try vm.newArray(desc, dims[d])
                if d + 1 < dims.count { for i in 0..<dims[d] { arr.refs[i] = try make(d + 1) } }
                return arr
            }
            return .ref(try make(0))
        }
        t[A + "get(Ljava/lang/Object;I)Ljava/lang/Object;"] = { vm, a in
            let arr = try array(vm, a[0]), i = try index(vm, arr, a[1])
            if arr.isRef { return .ref(arr.refs[i]) }
            let (v, type) = element(arr, i)
            return .ref(try Reflection.box(vm, v, type))
        }
        t[A + "set(Ljava/lang/Object;ILjava/lang/Object;)V"] = { vm, a in
            let arr = try array(vm, a[0]), i = try index(vm, arr, a[1])
            if arr.isRef { arr.refs[i] = a[2].obj; return .void }
            store(arr, i, try Reflection.unbox(vm, a[2].obj, String(arr.cls.name.dropFirst())))
            return .void
        }
        for (name, type) in [("Boolean", "Z"), ("Byte", "B"), ("Char", "C"), ("Short", "S"), ("Int", "I"), ("Long", "J"), ("Float", "F"), ("Double", "D")] {
            t[A + "get\(name)(Ljava/lang/Object;I)\(type)"] = { vm, a in
                let arr = try array(vm, a[0]), i = try index(vm, arr, a[1])
                guard !arr.isRef else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "Argument is not a primitive array") }
                let (v, _) = element(arr, i)
                switch type {
                case "J": return .j(v.long)
                case "F": return .f(v.float)
                case "D": return .d(v.double)
                default: return v
                }
            }
            t[A + "set\(name)(Ljava/lang/Object;I\(type))V"] = { vm, a in
                let arr = try array(vm, a[0]), i = try index(vm, arr, a[1])
                guard !arr.isRef else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "Argument is not a primitive array") }
                let el = String(arr.cls.name.dropFirst())
                switch el {
                case "F": store(arr, i, .f(a[2].float))
                case "D": store(arr, i, .d(a[2].double))
                case "J": store(arr, i, .j(a[2].long))
                default: store(arr, i, .i(a[2].int))
                }
                return .void
            }
        }
        return t
    }()

    /// android.os.SystemProperties: a few build properties of an Android 14 phone; everything else is unset.
    static let systemProps: [String: String] = [
        "ro.build.version.sdk": "34", "ro.build.version.release": "14", "ro.build.version.codename": "REL",
        "ro.product.cpu.abi": "arm64-v8a", "ro.product.cpu.abilist": "arm64-v8a", "ro.product.cpu.abilist64": "arm64-v8a",
        "ro.product.model": "APK Native", "ro.product.manufacturer": "APK Native", "ro.product.brand": "apknative",
        "ro.build.type": "user", "ro.build.tags": "release-keys", "ro.debuggable": "0", "ro.secure": "1",
        "ro.kernel.qemu": "0", "persist.sys.locale": Locale.current.identifier.replacingOccurrences(of: "_", with: "-")]
    private static let sysprops: [String: Impl] = {
        let SP = "Landroid/os/SystemProperties;."
        func get(_ vm: VM, _ v: Value) -> String? { vm.str(v).flatMap { systemProps[$0] } }
        return [
            SP + "native_get(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;": { vm, a in get(vm, a[0]).map { vm.jstr($0) } ?? a[1] },
            SP + "native_get_int(Ljava/lang/String;I)I": { vm, a in get(vm, a[0]).flatMap { Int32($0) }.map { .i($0) } ?? a[1] },
            SP + "native_get_long(Ljava/lang/String;J)J": { vm, a in get(vm, a[0]).flatMap { Int64($0) }.map { .j($0) } ?? a[1] },
            SP + "native_get_boolean(Ljava/lang/String;Z)Z": { vm, a in
                guard let v = get(vm, a[0]) else { return a[1] }
                return .z(["1", "y", "yes", "on", "true"].contains(v.lowercased()))
            },
            SP + "native_find(Ljava/lang/String;)J": { _, _ in .j(0) },
            SP + "native_get(J)Ljava/lang/String;": { _, _ in .null },
            SP + "native_get_int(JI)I": { _, a in a[1] },
            SP + "native_get_long(JJ)J": { _, a in a[1] },
            SP + "native_get_boolean(JZ)Z": { _, a in a[1] },
            SP + "native_set(Ljava/lang/String;Ljava/lang/String;)V": { _, _ in .void },
            SP + "native_add_change_callback()V": { _, _ in .void },
            SP + "native_report_sysprop_change()V": { _, _ in .void },
        ]
    }()

    private static let table: [String: Impl] = [
        // android.graphics.Color's HSV conversions (SkHSVToColor / SkRGBToHSV)
        "Landroid/graphics/Color;.nativeRGBToHSV(III[F)V": { _, a in
            guard let out = a[3].obj as? JArray, out.length >= 3 else { return .void }
            let r = Float(a[0].int & 0xff) / 255, g = Float(a[1].int & 0xff) / 255, b = Float(a[2].int & 0xff) / 255
            let mx = max(r, g, b), mn = min(r, g, b), delta = mx - mn
            var h: Float = 0
            if delta > 0 {
                if mx == r { h = (g - b) / delta } else if mx == g { h = 2 + (b - r) / delta } else { h = 4 + (r - g) / delta }
                h *= 60; if h < 0 { h += 360 }
            }
            let sat: Float = mx == 0 ? 0 : delta / mx
            for (i, v) in [h, sat, mx].enumerated() { out.prims[i] = Int64(Int32(bitPattern: v.bitPattern)) }
            return .void
        },
        "Landroid/graphics/Color;.nativeHSVToColor(I[F)I": { _, a in
            guard let hsv = a[1].obj as? JArray, hsv.length >= 3 else { return .i(0) }
            func f(_ i: Int) -> Float { Float(bitPattern: UInt32(truncatingIfNeeded: hsv.prims[i])) }
            let h = max(0, min(f(0), 360)).truncatingRemainder(dividingBy: 360) / 60, s = max(0, min(f(1), 1)), v = max(0, min(f(2), 1))
            let i = Int(h), fr = h - Float(i)
            let p = v * (1 - s), q = v * (1 - s * fr), t = v * (1 - s * (1 - fr))
            let (r, g, b): (Float, Float, Float) = [(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)][min(i, 5)]
            func c(_ x: Float) -> UInt32 { UInt32((x * 255).rounded()) }
            return .i(Int32(bitPattern: UInt32(a[0].int & 0xff) << 24 | c(r) << 16 | c(g) << 8 | c(b)))
        },
        // java.time's system clock: nanoseconds since `offset` seconds after the epoch (-1 when that exceeds an int's range of seconds)
        "Ljdk/internal/misc/VM;.getNanoTimeAdjustment(J)J": { _, a in
            var ts = timespec(); clock_gettime(CLOCK_REALTIME, &ts)
            let diff = Int64(ts.tv_sec) - a[0].long
            guard diff > -0x1_0000_0000 && diff < 0x1_0000_0000 else { return .j(-1) }
            return .j(diff * 1_000_000_000 + Int64(ts.tv_nsec))
        },
        "Ldalvik/system/VMRuntime;.newUnpaddedArray(Ljava/lang/Class;I)Ljava/lang/Object;": { vm, a in
            .ref(try vm.newArray("[" + ((a[1].obj?.peer as? JClass)?.name ?? "Ljava/lang/Object;"), Int(a[2].int)))
        },
        "Ldalvik/system/VMRuntime;.newNonMovableArray(Ljava/lang/Class;I)Ljava/lang/Object;": { vm, a in
            .ref(try vm.newArray("[" + ((a[1].obj?.peer as? JClass)?.name ?? "Ljava/lang/Object;"), Int(a[2].int)))
        },
        // References hold their referent strongly: there is no collector here to clear them
        "Ljava/lang/ref/Reference;.getReferent()Ljava/lang/Object;": { _, a in .ref(a[0].obj?.ref("referent")) },
        "Ljava/lang/ref/Reference;.clearReferent()V": { _, a in a[0].obj?.setRef("referent", nil); return .void },
        "Ljava/lang/ref/Reference;.refersTo0(Ljava/lang/Object;)Z": { _, a in .z(a[0].obj?.ref("referent") === a[1].obj) },
        "Ljava/util/concurrent/atomic/AtomicLong;.VMSupportsCS8()Z": { _, _ in .z(true) },
        "Ljava/lang/Float;.floatToRawIntBits(F)I": { _, a in .i(Int32(bitPattern: a[0].float.bitPattern)) },
        "Ljava/lang/Float;.intBitsToFloat(I)F": { _, a in .f(Float(bitPattern: UInt32(bitPattern: a[0].int))) },
        "Ljava/lang/Double;.doubleToRawLongBits(D)J": { _, a in .j(Int64(bitPattern: a[0].double.bitPattern)) },
        "Ljava/lang/Double;.longBitsToDouble(J)D": { _, a in .d(Double(bitPattern: UInt64(bitPattern: a[0].long))) },
    ]
}
