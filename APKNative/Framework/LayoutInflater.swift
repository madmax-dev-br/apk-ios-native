import UIKit

/// LayoutInflater: reads res/layout/*.xml (binary XML) through resources.arsc and builds the View tree,
/// instantiating each tag's class (framework bridge or the app's own custom View) and applying its attributes.
enum LayoutInflaterBridge {
    static func inflate(_ vm: VM, _ id: Int32, context: JObject, parent: AGroup?, attach: Bool) throws -> JObject? {
        let res = vm.apk.resources
        guard let v = res.resolve(UInt32(bitPattern: id)), v.type == ResValue.TYPE_STRING, let path = res.stringValue(v) else {
            throw try AndroidFramework.notFound(vm, id)
        }
        guard let bytes = try vm.apk.archive.read(path) else { throw VMFailure(message: "layout \(path) não está no APK") }
        let root = try BinaryXML.parse(bytes)
        vm.trace("inflate \(path)")
        if root.name == "merge" {
            guard let parent else { throw try vm.javaException("Landroid/view/InflateException;", "<merge /> needs a parent") }
            for c in root.children { _ = try build(vm, c, context, parent: parent) }
            return parent.obj
        }
        let obj = try build(vm, root, context, parent: attach ? parent : nil)
        return attach ? (parent?.obj ?? obj) : obj
    }

    static func build(_ vm: VM, _ el: XMLElement, _ ctx: JObject, parent: AGroup?) throws -> JObject? {
        if el.name == "include" {
            guard let layout = el.attributes.first(where: { $0.name == "layout" }), let parent else { return nil }
            let lid = layout.value.data
            guard let made = try inflate(vm, Int32(bitPattern: lid), context: ctx, parent: parent, attach: false) else { return nil }
            if made === parent.obj { return made }   // <merge>: its children went straight into the parent
            guard let v = made.peer as? AView else { return made }
            // The include's own android:id, visibility and (when both sizes are given) layout_* override the layout's root.
            let android = el.attributes.filter { $0.namespace == XMLElement.androidNS }
            if android.contains(where: { $0.name == "layout_width" }), android.contains(where: { $0.name == "layout_height" }) {
                let over = XMLElement(name: el.name)
                over.attributes = android.filter { $0.name.hasPrefix("layout_") }
                apply(vm, over, to: v)
                // a parent of the app's own reads all of the include's layout attributes (ConstraintLayout's constraints)
                if let p = parent.obj, let m = p.cls.findMethod("generateLayoutParams(Landroid/util/AttributeSet;)Landroid/view/ViewGroup$LayoutParams;"),
                   !m.cls.isFramework, !VM.isPlatformName(m.cls.name) {
                    v.lpObj = try vm.invoke(m, [.ref(p), .ref(try Themes.attributeSet(vm, el))]).obj
                }
            }
            for a in android {
                if a.name == "id" { v.id = Int32(bitPattern: a.value.data) }
                if a.name == "visibility" { v.setVisibility([0, 4, 8][min(2, Int(a.value.data))]) }
            }
            parent.addChild(v)
            return made
        }
        if el.name == "requestFocus" || el.name == "tag" { return nil }
        // <fragment> and FragmentContainerView are made by the activity (FragmentActivity.onCreateView), as the
        // real LayoutInflater asks its private factory first: that is what attaches their fragments.
        if el.name == "fragment" || el.name == "androidx.fragment.app.FragmentContainerView",
           let made = try fromActivity(vm, el, ctx, parent: parent) {
            return made
        }
        let javaName: String
        if el.name.contains(".") { javaName = el.name }
        else if ["View", "ViewGroup", "ViewStub", "SurfaceView", "TextureView"].contains(el.name) { javaName = "android.view." + el.name }
        else { javaName = "android.widget." + el.name }
        let c = try vm.cls("L" + javaName.replacingOccurrences(of: ".", with: "/") + ";")
        if c.isPhantom { throw VMFailure.unimplemented("widget <\(el.name)> de layout XML") }
        let o = try vm.new(c)
        let attrsCtor = "<init>(Landroid/content/Context;Landroid/util/AttributeSet;)V"
        if let m = c.findMethod(attrsCtor) { _ = try vm.invoke(m, [.ref(o), .ref(ctx), .ref(try Themes.attributeSet(vm, el))]) }
        else if let m = c.findMethod("<init>(Landroid/content/Context;)V") { _ = try vm.invoke(m, [.ref(o), .ref(ctx)]) }
        guard let v = o.peer as? AView else { throw VMFailure(message: "\(javaName) do layout não é uma View") }
        if v.obj == nil { v.obj = o; v.host = vm.host; v.context = ctx }
        apply(vm, el, to: v)
        if let g = v as? AGroup { for child in el.children { _ = try build(vm, child, ctx, parent: g) } }
        // A parent of the app's own (ConstraintLayout...) reads its child's layout_* attributes into its LayoutParams class.
        if let p = parent?.obj, let m = p.cls.findMethod("generateLayoutParams(Landroid/util/AttributeSet;)Landroid/view/ViewGroup$LayoutParams;"),
           !m.cls.isFramework, !VM.isPlatformName(m.cls.name) {
            v.lpObj = try vm.invoke(m, [.ref(p), .ref(try Themes.attributeSet(vm, el))]).obj
        }
        // The app's own views finish their setup here (find their children, read what the XML gave them).
        if let m = c.findMethod("onFinishInflate()V"), !m.cls.isFramework { _ = try vm.invoke(m, [.ref(o)]) }
        parent?.addChild(v)
        return o
    }

    /// Asks the activity behind `ctx` (Activity is a LayoutInflater.Factory2) to make the element's view.
    static func fromActivity(_ vm: VM, _ el: XMLElement, _ ctx: JObject, parent: AGroup?) throws -> JObject? {
        var c: JObject? = ctx
        let act = try vm.cls("Landroid/app/Activity;"), wrapper = try vm.cls("Landroid/content/ContextWrapper;")
        while let x = c, !x.cls.isSubclass(of: act) {
            guard x.cls.isSubclass(of: wrapper) else { return nil }
            c = try vm.callVirtual(x, "getBaseContext", "()Landroid/content/Context;").obj
        }
        guard let activity = c, let m = activity.cls.findMethod(
            "onCreateView(Landroid/view/View;Ljava/lang/String;Landroid/content/Context;Landroid/util/AttributeSet;)Landroid/view/View;"),
              !m.cls.isFramework, !VM.isPlatformName(m.cls.name) || m.cls.name.hasPrefix("Landroidx/") else { return nil }
        let attrs = try Themes.attributeSet(vm, el)
        guard let o = try vm.invoke(m, [.ref(activity), parent?.obj.map { .ref($0) } ?? .null, .ref(vm.string(el.name)), .ref(ctx), .ref(attrs)]).obj,
              let v = o.peer as? AView else { return nil }
        if v.obj == nil { v.obj = o; v.host = vm.host; v.context = ctx }
        apply(vm, el, to: v)
        if let p = parent?.obj, let g = p.cls.findMethod("generateLayoutParams(Landroid/util/AttributeSet;)Landroid/view/ViewGroup$LayoutParams;"),
           !g.cls.isFramework, !VM.isPlatformName(g.cls.name) {
            v.lpObj = try vm.invoke(g, [.ref(p), .ref(attrs)]).obj
        }
        if v.parent == nil { parent?.addChild(v) }
        return o
    }

    /// The element's android: attributes with those its styles give, as obtainStyledAttributes layers them:
    /// the XML itself, then style="", then the widget's defStyleAttr (through the theme) and defStyleRes; a text
    /// view's textAppearance last.
    static func styled(_ vm: VM, _ el: XMLElement, _ v: AView, _ theme: Themes.ThemePeer?) -> [XMLElement.Attribute] {
        let res = vm.apk.resources
        var out = el.attributes
        var have = Set(el.attributes.filter { $0.namespace == XMLElement.androidNS }.map(\.name))
        func add(style id: UInt32, only: ((String) -> Bool)? = nil) {
            guard id != 0 else { return }
            for (attrId, val) in Themes.styleItems(res, id) where attrId >> 24 == 0x01 {
                guard let full = res.name(attrId), let name = full.split(separator: "/").last.map(String.init),
                      only?(name) ?? true, have.insert(name).inserted else { continue }
                out.append(XMLElement.Attribute(namespace: XMLElement.androidNS, name: name, resourceId: attrId, raw: nil, value: val))
            }
        }
        func styleId(_ v: ResValue) -> UInt32 {
            let s = Themes.resolve(v, theme, res)
            return s.resourceId != 0 ? s.resourceId : (s.value.type == ResValue.TYPE_REFERENCE ? s.value.data : 0)
        }
        if let st = el.attributes.first(where: { $0.name == "style" && $0.namespace == nil }) { add(style: styleId(st.value)) }
        if let dsa = v.props["_defStyleAttr"]?.int, dsa != 0 {
            add(style: styleId(ResValue(type: ResValue.TYPE_ATTRIBUTE, data: UInt32(bitPattern: dsa))))
        }
        if let dsr = v.props["_defStyleRes"]?.int, dsr != 0 { add(style: UInt32(bitPattern: dsr)) }
        if v is ATextView, let ta = out.first(where: { $0.name == "textAppearance" && $0.namespace == XMLElement.androidNS }) {
            add(style: styleId(ta.value)) { $0.hasPrefix("text") || $0 == "fontFamily" }
        }
        return out
    }

    static func apply(_ vm: VM, _ el: XMLElement, to v: AView, quiet: Bool = false) {
        let res = vm.apk.resources
        var lp = LayoutParams()
        var margins = UIEdgeInsets.zero, margin: CGFloat?
        var pad = v.padding, padAll: CGFloat?
        var skipped: [String] = []
        let baseTheme = v.context.flatMap { try? Themes.contextTheme(vm, $0) }.flatMap { Themes.peer(.ref($0)) }
        let attributes = styled(vm, el, v, baseTheme)
        // android:theme (on the element or from its style): a theme overlay the view's own values resolve through
        var theme = baseTheme
        if let ov = attributes.first(where: { $0.name == "theme" && $0.namespace == XMLElement.androidNS }) {
            let s = Themes.resolve(ov.value, baseTheme, res)
            let id = s.resourceId != 0 ? s.resourceId : (s.value.type == ResValue.TYPE_REFERENCE ? s.value.data : 0)
            if id != 0 { let t = baseTheme?.copy() ?? Themes.ThemePeer(); Themes.apply(t, res, style: id, force: true); theme = t }
        }
        v.overlayTheme = theme !== baseTheme ? theme : nil
        func value(_ a: XMLElement.Attribute) -> ResValue {
            if a.value.type == ResValue.TYPE_ATTRIBUTE { return Themes.resolve(a.value, theme, res).value }
            if a.value.type == ResValue.TYPE_REFERENCE, a.value.data >> 24 == 0x7f, let r = res.resolve(a.value.data) {
                return r.type == ResValue.TYPE_ATTRIBUTE || r.type == ResValue.TYPE_REFERENCE ? Themes.resolve(r, theme, res).value : r
            }
            return a.value
        }
        func dim(_ a: XMLElement.Attribute) -> CGFloat {
            let r = value(a)
            return r.type == ResValue.TYPE_DIMENSION ? CGFloat(r.dimensionDp) : CGFloat(Int32(bitPattern: r.data))
        }
        func size(_ a: XMLElement.Attribute) -> Int32 {
            let r = value(a)
            return r.type == ResValue.TYPE_DIMENSION ? Int32(r.dimensionDp.rounded()) : Int32(bitPattern: r.data)
        }
        func text(_ a: XMLElement.Attribute) -> String? {
            if let raw = a.raw { return raw }
            let r = value(a)
            return res.stringValue(r)
        }
        func color(_ a: XMLElement.Attribute) -> Int32? {
            let r = value(a)
            switch r.type {
            case ResValue.TYPE_COLOR_ARGB8: return Int32(bitPattern: r.data)
            case ResValue.TYPE_COLOR_RGB8: return Int32(bitPattern: r.data | 0xff00_0000)
            case ResValue.TYPE_COLOR_ARGB4, ResValue.TYPE_COLOR_RGB4:
                let d = r.data
                let ch = { (s: UInt32) -> UInt32 in ((d >> s) & 0xf) * 17 }
                return Int32(bitPattern: (r.type == ResValue.TYPE_COLOR_RGB4 ? 0xff : ch(12)) << 24 | ch(8) << 16 | ch(4) << 8 | ch(0))
            case ResValue.TYPE_STRING:   // a color state list: its default color
                guard let path = res.stringValue(r), path.hasSuffix(".xml") else { return nil }
                return Themes.colorStateListDefault(vm, path, theme: theme)
            default: return nil
            }
        }
        let bool = { (a: XMLElement.Attribute) -> Bool in value(a).data != 0 }
        let text_ = v as? ATextView
        for a in attributes {
            if a.name == "style" {
                if let p = v as? AProgress, a.value.data == 0x01010078 || (a.raw ?? "").contains("Horizontal") { p.horizontal = true }
                continue
            }
            guard a.namespace == XMLElement.androidNS else { continue }
            switch a.name {
            case "theme": break
            case "id": v.id = Int32(bitPattern: a.value.data)
            case "tag": v.tag = text(a).map { vm.string($0) }   // data binding finds its layouts by these
            case "layout_width": lp.width = size(a)
            case "layout_height": lp.height = size(a)
            case "layout_weight": lp.weight = CGFloat(Float(bitPattern: value(a).data))
            case "layout_gravity": lp.gravity = Int32(bitPattern: value(a).data)
            case "layout_margin": margin = dim(a)
            case "layout_marginLeft", "layout_marginStart": margins.left = dim(a)
            case "layout_marginRight", "layout_marginEnd": margins.right = dim(a)
            case "layout_marginTop": margins.top = dim(a)
            case "layout_marginBottom": margins.bottom = dim(a)
            case "layout_marginHorizontal": margins.left = dim(a); margins.right = dim(a)
            case "layout_marginVertical": margins.top = dim(a); margins.bottom = dim(a)
            case "padding": padAll = dim(a)
            case "paddingLeft", "paddingStart": pad.left = dim(a)
            case "paddingRight", "paddingEnd": pad.right = dim(a)
            case "paddingTop": pad.top = dim(a)
            case "paddingBottom": pad.bottom = dim(a)
            case "paddingHorizontal": pad.left = dim(a); pad.right = dim(a)
            case "paddingVertical": pad.top = dim(a); pad.bottom = dim(a)
            case "orientation": (v as? ALinear)?.vertical = value(a).data == 1
            case "gravity":
                if let l = v as? ALinear { l.gravity = Int32(bitPattern: value(a).data) } else { text_?.gravity = Int32(bitPattern: value(a).data) }
            case "text": text_?.text = text(a) ?? ""
            case "hint": text_?.hint = text(a)
            case "textSize": text_?.textSize = dim(a)
            case "textColor": if let c = color(a) { text_?.textColor = Theme.color(c) } else { skipped.append(a.name) }
            case "textStyle": text_?.bold = value(a).data & 1 != 0
            case "textAllCaps": text_?.allCaps = bool(a)
            case "background":
                if let c = color(a) { v.setBackgroundColor(c) }
                else if let d = try? Drawables.attribute(vm, a, view: v).obj { v.bgDrawable = d }
                else {
                    let r = Themes.resolve(a.value, theme, res)
                    skipped.append(String(format: "background (drawable %02x:%08x -> %02x:%08x)", a.value.type, a.value.data, r.value.type, r.value.data))
                }
            case "src" where v is AImage:
                (v as? AImage)?.drawable = try? Drawables.attribute(vm, a, view: v).obj
            case "scaleType" where v is AImage: (v as? AImage)?.scaleType = Int32(bitPattern: a.value.data)
            case "adjustViewBounds" where v is AImage: (v as? AImage)?.adjustViewBounds = bool(a)
            case "tint" where v is AImage: (v as? AImage)?.tint = color(a)
            case "visibility": v.setVisibility([0, 4, 8][min(2, Int(value(a).data))])
            case "enabled": v.enabled = bool(a); v.ui.alpha = v.enabled ? 1 : 0.5
            case "checked": (v as? ACompound)?.checked = bool(a); (v as? ACompound)?.refresh()
            case "max": (v as? AProgress)?.max = Int32(bitPattern: value(a).data); (v as? AProgress)?.horizontal = true
            case "progress": (v as? AProgress)?.progress = Int32(bitPattern: value(a).data); (v as? AProgress)?.horizontal = true
            case "indeterminate": if let p = v as? AProgress, !bool(a) { p.horizontal = true }
            case "minHeight": v.minSize.height = dim(a)
            case "minWidth": v.minSize.width = dim(a)
            case "onClick": v.xmlOnClick = a.raw; v.setClickListener(v.clickListener)
            case "fillViewport", "inputType", "imeOptions", "singleLine", "maxLines", "lines", "ellipsize", "contentDescription",
                 "clickable", "focusable", "focusableInTouchMode", "importantForAccessibility", "scrollbars", "elevation", "fontFamily":
                break   // accepted, no visible effect in this renderer
            default: skipped.append(a.name)
            }
        }
        if let m = margin { margins = UIEdgeInsets(top: m, left: m, bottom: m, right: m) }
        lp.margins = margins
        if let p = padAll { pad = UIEdgeInsets(top: p, left: p, bottom: p, right: p) }
        v.padding = pad
        v.lp = lp
        text_?.style()
        if !skipped.isEmpty, !quiet { vm.trace("XML attributes NOT APPLIED on <\(el.name)>: \(skipped.joined(separator: ", "))") }
    }
}
