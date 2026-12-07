import UIKit

/// android.content.res.Configuration, LocaleList and Resources.getDisplayMetrics, filled from the iOS screen.
/// Layout here works in dp = iOS points (getDimension returns dp), so the metrics say density 1 / 160 dpi with the
/// screen size in points: what an app computes from them matches what the host lays out.
enum AndroidConfig {
    static let CFG = "Landroid/content/res/Configuration;", LL = "Landroid/os/LocaleList;", LOCALE = "Ljava/util/Locale;",
               DM = "Landroid/util/DisplayMetrics;", O = "Ljava/lang/Object;", S = "Ljava/lang/String;"

    struct Screen { var width = 393, height = 852, scale = 3.0, dark = false }
    /// Read on the main thread at startup and on each trait change; background threads use the last value.
    static var screen: Screen = {
        var s = Screen()
        let read = {
            let b = UIScreen.main.bounds
            s = Screen(width: Int(b.width), height: Int(b.height), scale: Double(UIScreen.main.scale),
                       dark: UIScreen.main.traitCollection.userInterfaceStyle == .dark)
        }
        if Thread.isMainThread { read() } else { DispatchQueue.main.sync(execute: read) }
        return s
    }()

    static func configuration(_ vm: VM) throws -> JObject {
        let c = try vm.new(CFG)
        try fill(vm, c)
        return c
    }

    static func fill(_ vm: VM, _ c: JObject) throws {
        let s = screen
        c.setInt("screenWidthDp", Int32(s.width)); c.setInt("screenHeightDp", Int32(s.height))
        c.setInt("smallestScreenWidthDp", Int32(min(s.width, s.height)))
        c.setInt("densityDpi", 160)
        c.setInt("orientation", s.width > s.height ? 2 : 1)                 // ORIENTATION_LANDSCAPE / PORTRAIT
        c.setInt("uiMode", s.dark ? 0x21 : 0x11)                            // UI_MODE_TYPE_NORMAL | NIGHT_YES / NIGHT_NO
        c.setInt("screenLayout", 0x02 | 0x10 | 0x100)                       // SIZE_NORMAL | LONG_NO | LAYOUTDIR_LTR
        c.setInt("touchscreen", 3); c.setInt("keyboard", 1); c.setInt("navigation", 1)
        c.setInt("keyboardHidden", 1); c.setInt("hardKeyboardHidden", 2); c.setInt("navigationHidden", 2)
        setFloat(c, "fontScale", Float(UIFontMetrics.default.scaledValue(for: 17) / 17))
        c.setRef("locale", try defaultLocale(vm))
    }

    static func setFloat(_ o: JObject, _ f: String, _ v: Float) { o.setInt(f, Int32(bitPattern: v.bitPattern)) }
    static func float(_ o: JObject, _ f: String) -> Float { Float(bitPattern: UInt32(bitPattern: o.int(f))) }

    static func defaultLocale(_ vm: VM) throws -> JObject? {
        try vm.callStatic(vm.cls(LOCALE), "getDefault", "()\(LOCALE)").obj
    }

    static func register(_ fw: Framework) {
        _ = screen
        let intFields = ["screenWidthDp", "screenHeightDp", "smallestScreenWidthDp", "densityDpi", "orientation", "uiMode",
                         "screenLayout", "touchscreen", "keyboard", "keyboardHidden", "hardKeyboardHidden", "navigation",
                         "navigationHidden", "mcc", "mnc", "colorMode", "fontWeightAdjustment", "assetsSeq", "seq", "grammaticalGender"]
        fw.define(CFG, O, interfaces: ["Landroid/os/Parcelable;", "Ljava/lang/Comparable;"]) { d in
            d.fields = intFields.map { ($0, "I") } + [("fontScale", "F"), ("locale", LOCALE)]
            d.statics = [("ORIENTATION_PORTRAIT", "I"), ("ORIENTATION_LANDSCAPE", "I"), ("UI_MODE_NIGHT_MASK", "I"),
                         ("UI_MODE_NIGHT_YES", "I"), ("UI_MODE_NIGHT_NO", "I"), ("UI_MODE_TYPE_MASK", "I"),
                         ("SCREENLAYOUT_SIZE_MASK", "I"), ("SCREENLAYOUT_LAYOUTDIR_MASK", "I"), ("SCREENLAYOUT_LAYOUTDIR_RTL", "I"),
                         ("DENSITY_DPI_UNDEFINED", "I"), ("SCREEN_WIDTH_DP_UNDEFINED", "I")]
            d.staticInit = { _, c in for (i, v) in [1, 2, 0x30, 0x20, 0x10, 0x0f, 0x0f, 0xc0, 0x80, 0, 0].enumerated() { c.staticPrims[i] = Int64(v) } }
            func copy(_ from: JObject, _ to: JObject) {
                for f in intFields { to.setInt(f, from.int(f)) }
                to.setInt("fontScale", from.int("fontScale")); to.setRef("locale", from.ref("locale"))
            }
            d.noop("<init>()V")
            d.m("<init>(\(CFG))V") { _, a in if let f = a[1].obj { copy(f, a[0].obj!) }; return .void }
            d.m("setTo(\(CFG))V") { _, a in if let f = a[1].obj { copy(f, a[0].obj!) }; return .void }
            d.m("setToDefaults()V") { vm, a in try fill(vm, a[0].obj!); return .void }
            d.m("updateFrom(\(CFG))I") { _, a in if let f = a[1].obj { copy(f, a[0].obj!) }; return .i(0) }
            d.m("diff(\(CFG))I") { _, _ in .i(0) }
            d.m("getLocales()\(LL)") { vm, a in .ref(try localeList(vm, [a[0].obj!.ref("locale")].compactMap { $0 })) }
            d.m("setLocales(\(LL))V") { vm, a in
                if let l = a[1].obj { a[0].obj!.setRef("locale", (l.peer as? Box<[JObject]>)?.value.first) }
                return .void
            }
            d.m("setLocale(\(LOCALE))V") { _, a in a[0].obj!.setRef("locale", a[1].obj); return .void }
            d.m("getLayoutDirection()I") { _, _ in .i(0) }
            d.m("setLayoutDirection(\(LOCALE))V") { _, _ in .void }
            d.m("isNightModeActive()Z") { _, a in .z(a[0].obj!.int("uiMode") & 0x30 == 0x20) }
            d.m("isScreenRound()Z") { _, _ in .z(false) }
            d.m("isScreenWideColorGamut()Z") { _, _ in .z(true) }
            d.m("isScreenHdr()Z") { _, _ in .z(false) }
            d.m("isLayoutSizeAtLeast(I)Z") { _, a in .z(a[1].int <= 2) }
            d.m("equals(\(O))Z") { _, a in
                guard let o = a[1].obj, o.cls.name == CFG else { return .z(false) }
                return .z(intFields.allSatisfy { a[0].obj!.int($0) == o.int($0) })
            }
            d.m("hashCode()I") { _, a in .i(intFields.reduce(Int32(17)) { $0 &* 31 &+ a[0].obj!.int($1) }) }
            d.m("toString()\(S)") { vm, a in
                let c = a[0].obj!
                return vm.jstr("{\(float(c, "fontScale")) w\(c.int("screenWidthDp"))dp h\(c.int("screenHeightDp"))dp \(c.int("densityDpi"))dpi}")
            }
        }
        fw.define(LL, O, interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.peer = { Box<[JObject]>([]) }
            func list(_ v: Value) -> [JObject] { (v.obj?.peer as? Box<[JObject]>)?.value ?? [] }
            d.m("equals(\(O))Z") { vm, a in
                guard let b = a[1].obj, b.cls === a[0].obj?.cls else { return .z(false) }
                let x = list(a[0]), y = list(.ref(b))
                guard x.count == y.count else { return .z(false) }
                for (l, r) in zip(x, y) where !(try vm.callVirtual(l, "equals", "(\(O))Z", [.ref(r)]).bool) { return .z(false) }
                return .z(true)
            }
            d.m("hashCode()I") { vm, a in
                var h: Int32 = 1
                for l in list(a[0]) { h = h &* 31 &+ (try vm.callVirtual(l, "hashCode", "()I").int) }
                return .i(h)
            }
            d.m("<init>([\(LOCALE))V") { _, a in
                a[0].obj!.peer = Box<[JObject]>(((a[1].obj as? JArray)?.refs ?? []).compactMap { $0 }); return .void
            }
            d.s("getDefault()\(LL)") { vm, _ in .ref(try localeList(vm, [try defaultLocale(vm)].compactMap { $0 })) }
            d.s("getAdjustedDefault()\(LL)") { vm, _ in .ref(try localeList(vm, [try defaultLocale(vm)].compactMap { $0 })) }
            d.s("getEmptyLocaleList()\(LL)") { vm, _ in .ref(try localeList(vm, [])) }
            d.s("forLanguageTags(\(S))\(LL)") { vm, a in
                let tags = (vm.str(a[0]) ?? "").split(separator: ",").map(String.init)
                let ls = try tags.compactMap { try vm.callStatic(vm.cls(LOCALE), "forLanguageTag", "(\(S))\(LOCALE)", [vm.jstr($0)]).obj }
                return .ref(try localeList(vm, ls))
            }
            d.s("setDefault(\(LL))V") { _, _ in .void }
            d.m("get(I)\(LOCALE)") { _, a in
                let l = list(a[0]), i = Int(a[1].int)
                return .ref(i >= 0 && i < l.count ? l[i] : nil)
            }
            d.m("size()I") { _, a in .i(Int32(list(a[0]).count)) }
            d.m("isEmpty()Z") { _, a in .z(list(a[0]).isEmpty) }
            d.m("indexOf(\(LOCALE))I") { vm, a in
                for (i, l) in list(a[0]).enumerated() where try vm.callVirtual(l, "equals", "(\(O))Z", [a[1]]).bool { return .i(Int32(i)) }
                return .i(-1)
            }
            d.m("toLanguageTags()\(S)") { vm, a in
                vm.jstr(try list(a[0]).map { vm.str(try vm.callVirtual($0, "toLanguageTag", "()\(S)")) ?? "" }.joined(separator: ","))
            }
            d.m("getFirstMatch([\(S))\(LOCALE)") { _, a in .ref(list(a[0]).first) }
            d.m("toString()\(S)") { vm, a in
                vm.jstr("[" + (try list(a[0]).map { vm.str(try vm.callVirtual($0, "toString", "()\(S)")) ?? "" }.joined(separator: ",")) + "]")
            }
            d.m("equals(\(O))Z") { _, a in
                let x = list(a[0]), y = (a[1].obj?.peer as? Box<[JObject]>)?.value ?? []
                return .z(x.count == y.count && zip(x, y).allSatisfy { $0 === $1 })
            }
            d.m("hashCode()I") { _, a in .i(Int32(list(a[0]).count)) }
        }
        if let res = fw.definition("Landroid/content/res/Resources;") {
            res.m("getConfiguration()\(CFG)") { vm, _ in
                if let c = vm.singletons["configuration"] { return .ref(c) }
                let c = try configuration(vm); vm.singletons["configuration"] = c; return .ref(c)
            }
            res.m("getDisplayMetrics()\(DM)") { vm, _ in .ref(try displayMetrics(vm)) }
            res.s("getSystem()Landroid/content/res/Resources;") { vm, _ in .ref(try vm.new("Landroid/content/res/Resources;")) }
            res.noop("updateConfiguration(\(CFG)\(DM))V")
        }
    }

    static func localeList(_ vm: VM, _ items: [JObject]) throws -> JObject {
        let o = try vm.new(LL); o.peer = Box(items); return o
    }

    static func displayMetrics(_ vm: VM) throws -> JObject {
        if let m = vm.singletons["displayMetrics"] { return m }
        let m = try vm.new(DM)
        try vm.callVirtual(m, "<init>", "()V")
        let s = screen
        m.setInt("widthPixels", Int32(s.width)); m.setInt("heightPixels", Int32(s.height))
        m.setInt("densityDpi", 160)
        setFloat(m, "density", 1); setFloat(m, "scaledDensity", 1)
        setFloat(m, "xdpi", 160); setFloat(m, "ydpi", 160)
        vm.singletons["displayMetrics"] = m
        return m
    }
}
