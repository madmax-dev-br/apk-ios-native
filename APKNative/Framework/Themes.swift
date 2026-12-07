import Foundation

/// Themes and styled attributes: android.content.res.Resources.Theme, TypedArray, TypedValue filling,
/// Context/Resources.obtainStyledAttributes and an AttributeSet over inflated binary XML.
///
/// A theme is the attribute→value map built by applying style bags (each with its parent chain, the android: ones from
/// the bundled AOSP table). obtainStyledAttributes looks each requested attribute up the way ResourceTypes'
/// ApplyStyle does: XML attribute, then the XML's style=, then the defStyleAttr style, then defStyleRes, then the theme;
/// ?attr values resolve through the theme and @references through the resource table.
enum Themes {
    static let THEME = "Landroid/content/res/Resources$Theme;", TA = "Landroid/content/res/TypedArray;",
               TV = "Landroid/util/TypedValue;", RES = "Landroid/content/res/Resources;", ATTRS = "Landroid/util/AttributeSet;",
               XAS = "Lapknative/XmlAttributeSet;", CTX = "Landroid/content/Context;", S = "Ljava/lang/String;",
               CS = "Ljava/lang/CharSequence;", CSL = "Landroid/content/res/ColorStateList;", O = "Ljava/lang/Object;"

    /// One attribute value as resolved: the final value, the last resource id followed, and literal text from XML.
    struct Slot {
        var value: ResValue
        var resourceId: UInt32 = 0
        var text: String? = nil            // XML attribute strings (their data indexes the XML's pool, not the table)
        var isNull: Bool { value.type == ResValue.TYPE_NULL && value.data != 1 && text == nil }
    }

    final class ThemePeer {
        var values: [UInt32: ResValue] = [:]
        var applied: [UInt32] = []
        func copy() -> ThemePeer { let t = ThemePeer(); t.values = values; t.applied = applied; return t }
    }

    final class ArrayPeer {
        let slots: [Slot?]
        init(_ s: [Slot?]) { slots = s }
    }

    // MARK: styles

    /// A style's items with its parent chain flattened (parent first, the style's own items win).
    static func styleItems(_ res: ResourceTable, _ id: UInt32) -> [(UInt32, ResValue)] {
        var chain: [[(UInt32, ResValue)]] = []
        var id = id, seen = Set<UInt32>()
        while id != 0, seen.insert(id).inserted, case .bag(let parent, let items)? = res.entry(id) {
            chain.append(items); id = parent
        }
        return chain.reversed().flatMap { $0 }
    }

    static func apply(_ t: ThemePeer, _ res: ResourceTable, style: UInt32, force: Bool) {
        guard style != 0 else { return }
        for (attr, v) in styleItems(res, style) where force || t.values[attr] == nil { t.values[attr] = v }
        t.applied.append(style)
    }

    /// Follows ?attr through the theme and @ref through the table, stopping at bags (styles, arrays, plurals).
    static func resolve(_ v: ResValue, _ theme: ThemePeer?, _ res: ResourceTable, text: String? = nil) -> Slot {
        var slot = Slot(value: v, text: text)
        for _ in 0..<20 {
            let cur = slot.value
            if cur.type == ResValue.TYPE_ATTRIBUTE {
                guard let t = theme, let next = t.values[cur.data] else { return Slot(value: ResValue(type: 0, data: 0)) }
                slot.value = next; slot.text = nil
                continue
            }
            if cur.type == ResValue.TYPE_REFERENCE {
                if cur.data == 0 { return Slot(value: ResValue(type: 0, data: 0)) }   // @null
                slot.resourceId = cur.data
                guard case .value(let next)? = res.entry(cur.data) else { return slot }
                slot.value = next; slot.text = nil
                continue
            }
            return slot
        }
        return slot
    }

    // MARK: obtainStyledAttributes

    static func obtain(_ vm: VM, theme: ThemePeer?, set: XMLElement?, attrs: [UInt32], defStyleAttr: UInt32, defStyleRes: UInt32) -> [Slot?] {
        let res = vm.apk.resources
        var xml: [UInt32: XMLElement.Attribute] = [:]
        var styleItemsMap: [UInt32: ResValue] = [:]
        if let set {
            for a in set.attributes where a.resourceId != 0 { xml[a.resourceId] = a }
            if let st = set.attributes.first(where: { $0.name == "style" && $0.namespace == nil }) {
                let id = resolve(st.value, theme, res).resourceId
                for (k, v) in styleItems(res, id) { styleItemsMap[k] = v }
            }
        }
        var defStyle = defStyleRes
        if defStyleAttr != 0, let t = theme, let v = t.values[defStyleAttr] {
            let id = resolve(v, theme, res).resourceId
            if id != 0 { defStyle = id }
        }
        var defItems: [UInt32: ResValue] = [:]
        for (k, v) in styleItems(res, defStyle) { defItems[k] = v }
        return attrs.map { attr in
            if let a = xml[attr] {
                if a.value.type == ResValue.TYPE_STRING || (a.raw != nil && a.value.type == ResValue.TYPE_NULL) {
                    return Slot(value: ResValue(type: ResValue.TYPE_STRING, data: 0), text: a.raw ?? "")
                }
                return resolve(a.value, theme, res)
            }
            if let v = styleItemsMap[attr] ?? defItems[attr] ?? theme?.values[attr] {
                let s = resolve(v, theme, res)
                return s.isNull ? nil : s
            }
            return nil
        }
    }

    static func typedArray(_ vm: VM, _ slots: [Slot?]) throws -> Value {
        let o = try vm.new(TA); o.peer = ArrayPeer(slots); return .ref(o)
    }

    static func ints(_ v: Value) -> [UInt32] { ((v.obj as? JArray)?.prims ?? []).map { UInt32(truncatingIfNeeded: $0) } }

    // MARK: themes of contexts

    private static var contextThemes: [ObjectIdentifier: JObject] = [:]
    private static var contextThemeIds: [ObjectIdentifier: UInt32] = [:]

    static func newTheme(_ vm: VM) throws -> JObject { let t = try vm.new(THEME); t.peer = ThemePeer(); return t }
    static func peer(_ v: Value) -> ThemePeer? { v.obj?.peer as? ThemePeer }

    /// The manifest theme of a context: its activity's android:theme, else the application's, else the device default.
    static func manifestTheme(_ vm: VM, _ ctx: JObject) -> UInt32 {
        var c: JClass? = ctx.cls
        while let k = c {
            if let comp = vm.apk.components.first(where: { $0.kind == "activity" && $0.name == k.javaName }),
               let t = comp.element.attr("theme"), t.value.data != 0 { return t.value.data }
            c = k.superclass
        }
        if let app = vm.apk.manifest.children.first(where: { $0.name == "application" }), let t = app.attr("theme"), t.value.data != 0 {
            return t.value.data
        }
        return ResourceTable.framework.id(named: "style/Theme.DeviceDefault.Light.DarkActionBar") ?? 0
    }

    static func contextTheme(_ vm: VM, _ ctx: JObject) throws -> JObject {
        let k = ObjectIdentifier(ctx)
        if let t = contextThemes[k] { return t }
        let t = try newTheme(vm)
        let p = t.peer as! ThemePeer
        let id = contextThemeIds[k] ?? manifestTheme(vm, ctx)
        apply(p, vm.apk.resources, style: id, force: true)
        contextThemes[k] = t
        return t
    }

    // MARK: TypedValue

    static func fill(_ vm: VM, _ tv: JObject, _ s: Slot) {
        tv.setInt("type", Int32(s.value.type)); tv.setInt("data", Int32(bitPattern: s.value.data))
        tv.setInt("resourceId", Int32(bitPattern: s.resourceId)); tv.setInt("assetCookie", s.resourceId >> 24 == 1 ? 0 : 1)
        tv.setInt("changingConfigurations", 0); tv.setInt("density", 0); tv.setInt("sourceResourceId", 0)
        let text = s.text ?? vm.apk.resources.stringValue(s.value)
        tv.setRef("string", text.map { vm.string($0) })
    }

    // MARK: value coercions

    static func color(_ vm: VM, _ s: Slot, theme: ThemePeer?) -> Int32? {
        let v = s.value
        switch v.type {
        case ResValue.TYPE_COLOR_ARGB8, ResValue.TYPE_INT_DEC, ResValue.TYPE_INT_HEX: return Int32(bitPattern: v.data)
        case ResValue.TYPE_COLOR_RGB8: return Int32(bitPattern: v.data | 0xff00_0000)
        case ResValue.TYPE_COLOR_ARGB4, ResValue.TYPE_COLOR_RGB4:
            let d = v.data, ch = { (sh: UInt32) -> UInt32 in ((d >> sh) & 0xf) * 17 }
            return Int32(bitPattern: (v.type == ResValue.TYPE_COLOR_RGB4 ? 0xff : ch(12)) << 24 | ch(8) << 16 | ch(4) << 8 | ch(0))
        case ResValue.TYPE_STRING:
            if let path = s.text ?? vm.apk.resources.stringValue(v), path.hasSuffix(".xml") {
                return colorStateListDefault(vm, path, theme: theme)
            }
            if let t = s.text, t.hasPrefix("#") { return parseColor(t) }
            return nil
        default: return nil
        }
    }

    static func parseColor(_ t: String) -> Int32? {
        var hex = String(t.dropFirst())
        if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard var v = UInt32(hex, radix: 16) else { return nil }
        if hex.count == 6 { v |= 0xff00_0000 }
        return Int32(bitPattern: v)
    }

    /// A res/color/*.xml selector's default color: its last item without state_ attributes (with android:alpha).
    static func colorStateListDefault(_ vm: VM, _ path: String, theme: ThemePeer?) -> Int32? {
        // the app's file, else the framework's (@android:color/... selectors)
        guard let bytes = (try? vm.apk.archive.read(path)) ?? (try? FrameworkFiles.archive?.read(path)),
              let root = try? BinaryXML.parse(bytes) else { return nil }
        let items = root.children.filter { $0.name == "item" }
        guard let item = items.last(where: { !$0.attributes.contains { $0.name.hasPrefix("state_") } }) ?? items.first,
              let ca = item.attributes.first(where: { $0.name == "color" }) else { return nil }
        guard var c = color(vm, resolve(ca.value, theme, vm.apk.resources, text: ca.raw), theme: theme) else { return nil }
        let alphaAttr = item.attributes.first { $0.name == "alpha" } ?? item.attributes.first { $0.name == "lStar" && false }
        if let a = alphaAttr {
            let s = resolve(a.value, theme, vm.apk.resources, text: a.raw)
            let f: Float = s.value.type == ResValue.TYPE_FLOAT ? Float(bitPattern: s.value.data) : Float(s.text ?? "") ?? 1
            let alpha = Float(UInt32(bitPattern: c) >> 24) * f
            c = Int32(bitPattern: (UInt32(max(0, min(255, alpha.rounded()))) << 24) | (UInt32(bitPattern: c) & 0x00ff_ffff))
        }
        return c
    }

    static func text(_ vm: VM, _ s: Slot) -> String? {
        if let t = s.text { return t }
        let v = s.value
        switch v.type {
        case ResValue.TYPE_STRING: return vm.apk.resources.stringValue(v)
        case ResValue.TYPE_INT_BOOLEAN: return v.data != 0 ? "true" : "false"
        case ResValue.TYPE_INT_DEC: return String(Int32(bitPattern: v.data))
        case ResValue.TYPE_INT_HEX: return "0x" + String(v.data, radix: 16)
        case ResValue.TYPE_FLOAT: return String(Float(bitPattern: v.data))
        case ResValue.TYPE_DIMENSION: return "\(v.dimensionDp)dp"
        case 0x1c...0x1f: return String(format: "#%08x", v.data)
        default: return nil
        }
    }

    // MARK: bridges

    static func register(_ fw: Framework) {
        typedArray(fw)
        theme(fw)
        attributeSet(fw)
        contextAndResources(fw)
    }

    private static func slot(_ a: [Value]) -> Slot? {
        guard let p = a[0].obj?.peer as? ArrayPeer else { return nil }
        let i = Int(a[1].int)
        return i >= 0 && i < p.slots.count ? p.slots[i] : nil
    }

    static func typedArray(_ fw: Framework) {
        fw.define(TA, O, interfaces: ["Ljava/lang/AutoCloseable;"]) { d in
            func slots(_ v: Value) -> [Slot?] { (v.obj?.peer as? ArrayPeer)?.slots ?? [] }
            d.m("length()I") { _, a in .i(Int32(slots(a[0]).count)) }
            d.m("getIndexCount()I") { _, a in .i(Int32(slots(a[0]).compactMap { $0 }.count)) }
            d.m("getIndex(I)I") { _, a in
                let idx = slots(a[0]).enumerated().compactMap { $0.element == nil ? nil : $0.offset }
                let k = Int(a[1].int)
                return .i(k < idx.count ? Int32(idx[k]) : -1)
            }
            d.m("hasValue(I)Z") { _, a in .z(slot(a) != nil) }
            d.m("hasValueOrEmpty(I)Z") { _, a in .z(slot(a) != nil) }
            d.m("getType(I)I") { _, a in .i(Int32(slot(a)?.value.type ?? 0)) }
            d.noop("recycle()V", "close()V")
            d.m("getResources()\(RES)") { vm, _ in .ref(try vm.new(RES)) }
            d.m("getChangingConfigurations()I") { _, _ in .i(0) }
            d.m("getPositionDescription()\(S)") { vm, _ in vm.jstr("<internal>") }
            d.m("getBoolean(IZ)Z") { _, a in
                guard let s = slot(a) else { return a[2] }
                if (0x10...0x1f).contains(s.value.type) { return .z(s.value.data != 0) }
                if let t = s.text { return .z(t == "true") }
                return a[2]
            }
            for sig in ["getInt(II)I", "getInteger(II)I"] {
                d.m(sig) { _, a in
                    guard let s = slot(a) else { return a[2] }
                    if (0x10...0x1f).contains(s.value.type) { return .i(Int32(bitPattern: s.value.data)) }
                    if let t = s.text, let n = Int32(t) { return .i(n) }
                    return a[2]
                }
            }
            d.m("getFloat(IF)F") { _, a in
                guard let s = slot(a) else { return a[2] }
                switch s.value.type {
                case ResValue.TYPE_FLOAT: return .f(Float(bitPattern: s.value.data))
                case 0x10...0x1f: return .f(Float(Int32(bitPattern: s.value.data)))
                default: return s.text.flatMap(Float.init).map { .f($0) } ?? a[2]
                }
            }
            d.m("getFraction(IIIF)F") { _, a in
                guard let s = slot(a), s.value.type == ResValue.TYPE_FRACTION else { return a[4] }
                let mant = Float(Int32(bitPattern: s.value.data & 0xffffff00) >> 8)
                let radix: [Float] = [1.0 / 256, 1.0 / 32768, 1.0 / 8388608, 1.0 / 2147483648]
                let f = mant * radix[Int((s.value.data >> 4) & 3)] * 256
                return .f(f * Float(s.value.data & 0xf == 0 ? a[2].int : a[3].int))
            }
            d.m("getColor(II)I") { vm, a in
                guard let s = slot(a) else { return a[2] }
                if let c = color(vm, s, theme: nil) { return .i(c) }
                throw try vm.javaException("Ljava/lang/UnsupportedOperationException;", "Can't convert value at index \(a[1].int) to color: type=0x\(String(s.value.type, radix: 16))")
            }
            d.m("getColorStateList(I)\(CSL)") { vm, a in
                guard let s = slot(a), let c = color(vm, s, theme: nil) else { return .null }
                return try vm.callStatic(vm.cls(CSL), "valueOf", "(I)\(CSL)", [.i(c)])
            }
            d.m("getDimension(IF)F") { _, a in
                guard let s = slot(a), s.value.type == ResValue.TYPE_DIMENSION else { return a[2] }
                return .f(Float(s.value.dimensionDp))
            }
            d.m("getDimensionPixelSize(II)I") { _, a in
                guard let s = slot(a), s.value.type == ResValue.TYPE_DIMENSION else { return a[2] }
                let f = s.value.dimensionDp, r = Int32(f.rounded())
                return .i(r != 0 ? r : f == 0 ? 0 : f > 0 ? 1 : -1)
            }
            d.m("getDimensionPixelOffset(II)I") { _, a in
                guard let s = slot(a), s.value.type == ResValue.TYPE_DIMENSION else { return a[2] }
                return .i(Int32(s.value.dimensionDp))
            }
            func layoutDim(_ s: Slot?) -> Int32? {
                guard let s else { return nil }
                if s.value.type == ResValue.TYPE_DIMENSION { return Int32(s.value.dimensionDp.rounded()) }
                if (0x10...0x1f).contains(s.value.type) { return Int32(bitPattern: s.value.data) }
                return nil
            }
            d.m("getLayoutDimension(II)I") { _, a in layoutDim(slot(a)).map { .i($0) } ?? a[2] }
            d.m("getLayoutDimension(I\(S))I") { vm, a in
                if let v = layoutDim(slot(a)) { return .i(v) }
                throw try vm.javaException("Ljava/lang/UnsupportedOperationException;", "\(vm.str(a[2]) ?? ""): You must supply this attribute.")
            }
            d.m("getResourceId(II)I") { _, a in
                guard let s = slot(a), s.resourceId != 0 else { return a[2] }
                return .i(Int32(bitPattern: s.resourceId))
            }
            d.m("getSourceResourceId(II)I") { _, a in a[2] }
            d.m("getString(I)\(S)") { vm, a in slot(a).flatMap { text(vm, $0) }.map { vm.jstr($0) } ?? .null }
            d.m("getText(I)\(CS)") { vm, a in slot(a).flatMap { text(vm, $0) }.map { vm.jstr($0) } ?? .null }
            d.m("getNonResourceString(I)\(S)") { vm, a in
                guard let s = slot(a), s.resourceId == 0 else { return .null }
                return text(vm, s).map { vm.jstr($0) } ?? .null
            }
            d.m("getTextArray(I)[\(CS)") { vm, a in
                guard let s = slot(a), s.resourceId != 0 else { return .null }
                return try vm.callVirtual(try vm.new(RES), "getTextArray", "(I)[\(CS)", [.i(Int32(bitPattern: s.resourceId))])
            }
            d.m("peekValue(I)\(TV)") { vm, a in
                guard let s = slot(a) else { return .null }
                let tv = try vm.new(TV); fill(vm, tv, s); return .ref(tv)
            }
            d.m("getValue(I\(TV))Z") { vm, a in
                guard let s = slot(a), let tv = a[2].obj else { return .z(false) }
                fill(vm, tv, s); return .z(true)
            }
            d.m("getDrawable(I)Landroid/graphics/drawable/Drawable;") { vm, a in
                guard let s = slot(a) else { return .null }
                return try Drawables.drawable(vm, s)
            }
            d.m("getDrawableForDensity(II)Landroid/graphics/drawable/Drawable;") { vm, a in
                guard let s = slot(a) else { return .null }
                return try Drawables.drawable(vm, s)
            }
            d.m("getFont(I)Landroid/graphics/Typeface;") { _, _ in .null }
            d.m("toString()\(S)") { vm, a in vm.jstr("TypedArray[\(slots(a[0]).count)]") }
        }
    }

    static func theme(_ fw: Framework) {
        fw.define(THEME, O) { d in
            d.peer = { ThemePeer() }
            func tp(_ v: Value) -> ThemePeer { (v.obj?.peer as? ThemePeer) ?? ThemePeer() }
            d.m("applyStyle(IZ)V") { vm, a in apply(tp(a[0]), vm.apk.resources, style: UInt32(bitPattern: a[1].int), force: a[2].bool); return .void }
            d.m("setTo(\(THEME))V") { _, a in
                if let o = peer(a[1]) { a[0].obj!.peer = o.copy() }
                return .void
            }
            d.m("rebase()V") { vm, a in
                let p = tp(a[0]), styles = p.applied
                p.values = [:]; p.applied = []
                for s in styles { apply(p, vm.apk.resources, style: s, force: true) }
                return .void
            }
            d.m("getResources()\(RES)") { vm, _ in .ref(try vm.new(RES)) }
            d.m("getChangingConfigurations()I") { _, _ in .i(0) }
            d.m("getExplicitStyle(\(ATTRS))I") { vm, a in
                guard let el = a[1].obj?.peer as? XMLElement, let st = el.attributes.first(where: { $0.name == "style" && $0.namespace == nil }) else { return .i(0) }
                return .i(Int32(bitPattern: resolve(st.value, tp(a[0]), vm.apk.resources).resourceId))
            }
            d.m("getAttributeResolutionStack(III)[I") { vm, _ in .ref(try vm.newArray("[I", 0)) }
            d.noop("dump(I\(S)\(S))V")
            d.m("resolveAttribute(I\(TV)Z)Z") { vm, a in
                let p = tp(a[0])
                guard let v = p.values[UInt32(bitPattern: a[1].int)], let tv = a[2].obj else { return .z(false) }
                var s = a[3].bool ? resolve(v, p, vm.apk.resources) : Slot(value: v)
                if !a[3].bool, v.type == ResValue.TYPE_ATTRIBUTE { s = resolve(v, p, vm.apk.resources) }
                if s.value.type == ResValue.TYPE_NULL && s.value.data != 1 && s.text == nil && s.resourceId == 0 { return .z(false) }
                fill(vm, tv, s)
                return .z(true)
            }
            d.m("obtainStyledAttributes([I)\(TA)") { vm, a in
                try typedArray(vm, obtain(vm, theme: tp(a[0]), set: nil, attrs: ints(a[1]), defStyleAttr: 0, defStyleRes: 0))
            }
            d.m("obtainStyledAttributes(I[I)\(TA)") { vm, a in
                try typedArray(vm, obtain(vm, theme: tp(a[0]), set: nil, attrs: ints(a[2]), defStyleAttr: 0, defStyleRes: UInt32(bitPattern: a[1].int)))
            }
            d.m("obtainStyledAttributes(\(ATTRS)[III)\(TA)") { vm, a in
                try typedArray(vm, obtain(vm, theme: tp(a[0]), set: a[1].obj?.peer as? XMLElement, attrs: ints(a[2]),
                                          defStyleAttr: UInt32(bitPattern: a[3].int), defStyleRes: UInt32(bitPattern: a[4].int)))
            }
            d.m("getDrawable(I)Landroid/graphics/drawable/Drawable;") { vm, a in
                try Drawables.drawable(vm, resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: UInt32(bitPattern: a[1].int)), tp(a[0]), vm.apk.resources), theme: tp(a[0]))
            }
            d.m("toString()\(S)") { vm, a in vm.jstr("Theme\(tp(a[0]).applied.map { String(format: "0x%08x", $0) })") }
        }
    }

    /// The AttributeSet a layout's element gives its view's constructor.
    static func attributeSet(_ fw: Framework) {
        fw.define(XAS, O, interfaces: [ATTRS, "Lorg/xmlpull/v1/XmlPullParser;"]) { d in
            func el(_ v: Value) -> XMLElement? { v.obj?.peer as? XMLElement }
            func at(_ a: [Value]) -> XMLElement.Attribute? {
                guard let e = el(a[0]) else { return nil }
                let i = Int(a[1].int)
                return i >= 0 && i < e.attributes.count ? e.attributes[i] : nil
            }
            func named(_ vm: VM, _ a: [Value]) -> XMLElement.Attribute? {
                let ns = vm.str(a[1]), n = vm.str(a[2]) ?? ""
                return el(a[0])?.attributes.first { $0.name == n && (ns == nil || $0.namespace == ns) }
            }
            func stringOf(_ vm: VM, _ x: XMLElement.Attribute) -> String? {
                if let r = x.raw { return r }
                let v = x.value
                switch v.type {
                case ResValue.TYPE_REFERENCE: return "@\(v.data)"
                case ResValue.TYPE_ATTRIBUTE: return "?\(v.data)"
                default: return text(vm, Slot(value: v))
                }
            }
            d.m("getAttributeCount()I") { _, a in .i(Int32(el(a[0])?.attributes.count ?? 0)) }
            d.m("getAttributeName(I)\(S)") { vm, a in at(a).map { vm.jstr($0.name) } ?? .null }
            d.m("getAttributeNamespace(I)\(S)") { vm, a in at(a).map { vm.jstr($0.namespace ?? "") } ?? .null }
            d.m("getAttributeNameResource(I)I") { _, a in .i(Int32(bitPattern: at(a)?.resourceId ?? 0)) }
            d.m("getAttributeValue(I)\(S)") { vm, a in at(a).flatMap { stringOf(vm, $0) }.map { vm.jstr($0) } ?? .null }
            d.m("getAttributeValue(\(S)\(S))\(S)") { vm, a in named(vm, a).flatMap { stringOf(vm, $0) }.map { vm.jstr($0) } ?? .null }
            d.m("getAttributeResourceValue(\(S)\(S)I)I") { vm, a in
                guard let x = named(vm, a), x.value.type == ResValue.TYPE_REFERENCE else { return a[3] }
                return .i(Int32(bitPattern: x.value.data))
            }
            d.m("getAttributeResourceValue(II)I") { _, a in
                guard let x = at(a), x.value.type == ResValue.TYPE_REFERENCE else { return a[2] }
                return .i(Int32(bitPattern: x.value.data))
            }
            for (sig, idx) in [("getAttributeIntValue(\(S)\(S)I)I", 3), ("getAttributeUnsignedIntValue(\(S)\(S)I)I", 3)] {
                d.m(sig) { vm, a in
                    guard let x = named(vm, a), (0x10...0x1f).contains(x.value.type) else { return a[idx] }
                    return .i(Int32(bitPattern: x.value.data))
                }
            }
            d.m("getAttributeIntValue(II)I") { _, a in
                guard let x = at(a), (0x10...0x1f).contains(x.value.type) else { return a[2] }
                return .i(Int32(bitPattern: x.value.data))
            }
            d.m("getAttributeBooleanValue(\(S)\(S)Z)Z") { vm, a in
                guard let x = named(vm, a) else { return a[3] }
                return .z(x.value.type == ResValue.TYPE_INT_BOOLEAN ? x.value.data != 0 : x.raw == "true")
            }
            d.m("getAttributeBooleanValue(IZ)Z") { _, a in
                guard let x = at(a) else { return a[2] }
                return .z(x.value.type == ResValue.TYPE_INT_BOOLEAN ? x.value.data != 0 : x.raw == "true")
            }
            d.m("getAttributeFloatValue(\(S)\(S)F)F") { vm, a in
                guard let x = named(vm, a), x.value.type == ResValue.TYPE_FLOAT else { return a[3] }
                return .f(Float(bitPattern: x.value.data))
            }
            d.m("getAttributeListValue(\(S)\(S)[\(S)I)I") { _, a in a[4] }
            d.m("getIdAttribute()\(S)") { vm, a in
                el(a[0])?.attributes.first { $0.name == "id" }.flatMap { stringOf(vm, $0) }.map { vm.jstr($0) } ?? .null
            }
            d.m("getIdAttributeResourceValue(I)I") { _, a in
                guard let x = el(a[0])?.attributes.first(where: { $0.name == "id" }) else { return a[1] }
                return .i(Int32(bitPattern: x.value.data))
            }
            d.m("getClassAttribute()\(S)") { vm, a in
                el(a[0])?.attributes.first { $0.name == "class" && $0.namespace == nil }?.raw.map { vm.jstr($0) } ?? .null
            }
            d.m("getStyleAttribute()I") { _, a in
                .i(Int32(bitPattern: el(a[0])?.attributes.first { $0.name == "style" && $0.namespace == nil }?.value.data ?? 0))
            }
            d.m("getPositionDescription()\(S)") { vm, a in vm.jstr("<\(el(a[0])?.name ?? "?")>") }
            d.m("getName()\(S)") { vm, a in el(a[0]).map { vm.jstr($0.name) } ?? .null }
            d.m("getDepth()I") { _, _ in .i(1) }
        }
    }

    static func attributeSet(_ vm: VM, _ el: XMLElement) throws -> JObject {
        let o = try vm.new(XAS); o.peer = el; return o
    }

    static func contextAndResources(_ fw: Framework) {
        if let c = fw.definition(CTX) {
            c.m("getTheme()\(THEME)") { vm, a in .ref(try contextTheme(vm, a[0].obj!)) }
            c.m("setTheme(I)V") { _, a in
                let k = ObjectIdentifier(a[0].obj!)
                contextThemeIds[k] = UInt32(bitPattern: a[1].int); contextThemes[k] = nil
                return .void
            }
            c.m("getThemeResId()I") { vm, a in
                let k = ObjectIdentifier(a[0].obj!)
                return .i(Int32(bitPattern: contextThemeIds[k] ?? manifestTheme(vm, a[0].obj!)))
            }
            func theme(_ vm: VM, _ ctx: JObject) throws -> JObject {
                try vm.callVirtual(ctx, "getTheme", "()\(THEME)").obj ?? contextTheme(vm, ctx)
            }
            c.m("obtainStyledAttributes([I)\(TA)") { vm, a in
                try vm.callVirtual(try theme(vm, a[0].obj!), "obtainStyledAttributes", "([I)\(TA)", [a[1]])
            }
            c.m("obtainStyledAttributes(I[I)\(TA)") { vm, a in
                try vm.callVirtual(try theme(vm, a[0].obj!), "obtainStyledAttributes", "(I[I)\(TA)", [a[1], a[2]])
            }
            c.m("obtainStyledAttributes(\(ATTRS)[I)\(TA)") { vm, a in
                try vm.callVirtual(try theme(vm, a[0].obj!), "obtainStyledAttributes", "(\(ATTRS)[III)\(TA)", [a[1], a[2], .i(0), .i(0)])
            }
            c.m("obtainStyledAttributes(\(ATTRS)[III)\(TA)") { vm, a in
                try vm.callVirtual(try theme(vm, a[0].obj!), "obtainStyledAttributes", "(\(ATTRS)[III)\(TA)", [a[1], a[2], a[3], a[4]])
            }
            c.m("getDrawable(I)Landroid/graphics/drawable/Drawable;") { vm, a in
                let t = try theme(vm, a[0].obj!)
                return try Drawables.drawable(vm, resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: UInt32(bitPattern: a[1].int)), peer(.ref(t)), vm.apk.resources), theme: peer(.ref(t)))
            }
        }
        // ContextThemeWrapper keeps its own theme too (the bridge's noop setTheme is replaced)
        if let w = fw.definition("Landroid/view/ContextThemeWrapper;") {
            w.m("setTheme(I)V") { _, a in
                let k = ObjectIdentifier(a[0].obj!)
                contextThemeIds[k] = UInt32(bitPattern: a[1].int); contextThemes[k] = nil
                return .void
            }
            w.m("getTheme()\(THEME)") { vm, a in .ref(try contextTheme(vm, a[0].obj!)) }
        }
        if let a = fw.definition("Landroid/app/Activity;") {
            a.m("setTheme(I)V") { _, x in
                let k = ObjectIdentifier(x[0].obj!)
                contextThemeIds[k] = UInt32(bitPattern: x[1].int); contextThemes[k] = nil
                return .void
            }
        }
        guard let r = fw.definition(RES) else { return }
        r.m("newTheme()\(THEME)") { vm, _ in .ref(try newTheme(vm)) }
        r.m("getValue(I\(TV)Z)V") { vm, a in
            let id = UInt32(bitPattern: a[1].int)
            guard vm.apk.resources.entry(id) != nil else { throw try AndroidFramework.notFound(vm, a[1].int) }
            let s = a[3].bool ? resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: id), nil, vm.apk.resources)
                              : Slot(value: ResValue(type: ResValue.TYPE_REFERENCE, data: id), resourceId: id)
            if let tv = a[2].obj { fill(vm, tv, s) }
            return .void
        }
        r.m("getValue(\(S)\(TV)Z)V") { vm, a in
            guard let id = vm.apk.resources.id(named: vm.str(a[1]) ?? "") else { throw try vm.javaException("Landroid/content/res/Resources$NotFoundException;", vm.str(a[1])) }
            if let tv = a[2].obj { fill(vm, tv, resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: id), nil, vm.apk.resources)) }
            return .void
        }
        r.m("obtainAttributes(\(ATTRS)[I)\(TA)") { vm, a in
            try typedArray(vm, obtain(vm, theme: nil, set: a[1].obj?.peer as? XMLElement, attrs: ints(a[2]), defStyleAttr: 0, defStyleRes: 0))
        }
        func bag(_ vm: VM, _ id: Int32) throws -> [(UInt32, ResValue)] {
            guard case .bag(_, let items)? = vm.apk.resources.entry(UInt32(bitPattern: id)) else { throw try AndroidFramework.notFound(vm, id) }
            return items
        }
        r.m("obtainTypedArray(I)\(TA)") { vm, a in
            try typedArray(vm, try bag(vm, a[1].int).map { resolve($0.1, nil, vm.apk.resources) })
        }
        r.m("getStringArray(I)[\(S)") { vm, a in
            let items = try bag(vm, a[1].int)
            let arr = try vm.newArray("[\(S)", items.count)
            for (i, it) in items.enumerated() { arr.refs[i] = text(vm, resolve(it.1, nil, vm.apk.resources)).map { vm.string($0) } }
            return .ref(arr)
        }
        r.m("getTextArray(I)[\(CS)") { vm, a in
            let items = try bag(vm, a[1].int)
            let arr = try vm.newArray("[\(CS)", items.count)
            for (i, it) in items.enumerated() { arr.refs[i] = text(vm, resolve(it.1, nil, vm.apk.resources)).map { vm.string($0) } }
            return .ref(arr)
        }
        r.m("getIntArray(I)[I") { vm, a in
            let items = try bag(vm, a[1].int)
            let arr = try vm.newArray("[I", items.count)
            for (i, it) in items.enumerated() { arr.prims[i] = Int64(Int32(bitPattern: resolve(it.1, nil, vm.apk.resources).value.data)) }
            return .ref(arr)
        }
        // plurals: bag keyed by ^attr-private/quantity ids (other 0x01000004, zero 5, one 6, two 7, few 8, many 9)
        func plural(_ vm: VM, _ id: Int32, _ n: Int32) throws -> String {
            let items = try bag(vm, id)
            let want: UInt32 = n == 1 ? 0x0100_0006 : n == 0 ? 0x0100_0005 : 0x0100_0004
            let pick = items.first { $0.0 == want } ?? items.first { $0.0 == 0x0100_0004 } ?? items.first
            guard let v = pick else { throw try AndroidFramework.notFound(vm, id) }
            return text(vm, resolve(v.1, nil, vm.apk.resources)) ?? ""
        }
        r.m("getQuantityString(II)\(S)") { vm, a in vm.jstr(try plural(vm, a[1].int, a[2].int)) }
        r.m("getQuantityText(II)\(CS)") { vm, a in vm.jstr(try plural(vm, a[1].int, a[2].int)) }
        r.m("getQuantityString(II[\(O))\(S)") { vm, a in
            vm.jstr(try JavaStrings.format(vm, try plural(vm, a[1].int, a[2].int), a[3].obj as? JArray))
        }
        r.m("getColorStateList(I)\(CSL)") { vm, a in
            let s = resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: UInt32(bitPattern: a[1].int)), nil, vm.apk.resources)
            guard let c = color(vm, s, theme: nil) else { throw try AndroidFramework.notFound(vm, a[1].int) }
            return try vm.callStatic(vm.cls(CSL), "valueOf", "(I)\(CSL)", [.i(c)])
        }
        r.m("getColorStateList(I\(THEME))\(CSL)") { vm, a in
            let s = resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: UInt32(bitPattern: a[1].int)), peer(a[2]), vm.apk.resources)
            guard let c = color(vm, s, theme: peer(a[2])) else { throw try AndroidFramework.notFound(vm, a[1].int) }
            return try vm.callStatic(vm.cls(CSL), "valueOf", "(I)\(CSL)", [.i(c)])
        }
        r.m("getColor(I)I") { vm, a in
            let s = resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: UInt32(bitPattern: a[1].int)), nil, vm.apk.resources)
            guard let c = color(vm, s, theme: nil) else { throw try AndroidFramework.notFound(vm, a[1].int) }
            return .i(c)
        }
        r.m("getColor(I\(THEME))I") { vm, a in
            let s = resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: UInt32(bitPattern: a[1].int)), peer(a[2]), vm.apk.resources)
            guard let c = color(vm, s, theme: peer(a[2])) else { throw try AndroidFramework.notFound(vm, a[1].int) }
            return .i(c)
        }
        r.m("getFloat(I)F") { vm, a in
            let s = resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: UInt32(bitPattern: a[1].int)), nil, vm.apk.resources)
            guard s.value.type == ResValue.TYPE_FLOAT else { throw try AndroidFramework.notFound(vm, a[1].int) }
            return .f(Float(bitPattern: s.value.data))
        }
        r.m("getDrawable(I)Landroid/graphics/drawable/Drawable;") { vm, a in
            try Drawables.drawable(vm, resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: UInt32(bitPattern: a[1].int)), nil, vm.apk.resources))
        }
        r.m("getDrawable(I\(THEME))Landroid/graphics/drawable/Drawable;") { vm, a in
            try Drawables.drawable(vm, resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: UInt32(bitPattern: a[1].int)), peer(a[2]), vm.apk.resources), theme: peer(a[2]))
        }
    }
}
