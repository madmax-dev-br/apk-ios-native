import UIKit

/// Android's measure/layout, natively: every android.view.View has an AView peer that measures with MeasureSpecs
/// (EXACTLY / AT_MOST / UNSPECIFIED) and lays its UIKit view out by frame, the way View.measure/onLayout do.
/// One Android dp is one iOS point (the device is 411 dp wide on Android, ~402 pt here).
enum Spec {
    case exactly(CGFloat), atMost(CGFloat), unspecified
    func resolve(_ want: CGFloat) -> CGFloat {
        switch self { case .exactly(let v): return v; case .atMost(let v): return min(want, v); case .unspecified: return want }
    }
    var size: CGFloat? { switch self { case .exactly(let v), .atMost(let v): return v; case .unspecified: return nil } }
    /// As a View.MeasureSpec int (1 px = 1 dp here).
    var measureSpec: Int32 {
        switch self {
        case .exactly(let v): return Int32(1 << 30) | (Int32(max(0, v).rounded()) & 0x3fff_ffff)
        case .atMost(let v): return Int32(bitPattern: 2 << 30) | (Int32(max(0, v).rounded()) & 0x3fff_ffff)
        case .unspecified: return 0
        }
    }
    init(measureSpec v: Int32) {
        let size = CGFloat(v & 0x3fff_ffff)
        switch UInt32(bitPattern: v) >> 30 { case 1: self = .exactly(size); case 2: self = .atMost(size); default: self = .unspecified }
    }
}

struct LayoutParams {
    static let MATCH: Int32 = -1, WRAP: Int32 = -2
    var width: Int32 = WRAP
    var height: Int32 = WRAP
    var weight: CGFloat = 0
    var gravity: Int32 = -1
    var margins = UIEdgeInsets.zero
}

enum Gravity {
    static let LEFT: Int32 = 3, RIGHT: Int32 = 5, TOP: Int32 = 48, BOTTOM: Int32 = 80, CENTER_H: Int32 = 1, CENTER_V: Int32 = 16, CENTER: Int32 = 17
    static let START: Int32 = 0x800003, END: Int32 = 0x800005
    static func horizontal(_ g: Int32) -> Int32 { let h = g & 0x7; return h == 0 ? LEFT : h }
    static func vertical(_ g: Int32) -> Int32 { let v = g & 0x70; return v == 0 ? TOP : v }
}

enum Theme {
    static let windowBackground = UIColor(red: 0.98, green: 0.98, blue: 0.98, alpha: 1)        // material_grey_50
    static let statusBar = UIColor(red: 0.459, green: 0.459, blue: 0.459, alpha: 1)           // material_grey_600
    static let textPrimary = UIColor(white: 0, alpha: 0.87)
    static let textSecondary = UIColor(white: 0, alpha: 0.54)
    static let buttonBackground = UIColor(red: 0.839, green: 0.843, blue: 0.843, alpha: 1)    // button_material_light
    static let accent = UIColor(red: 0.0, green: 0.588, blue: 0.533, alpha: 1)                // material_deep_teal_500
    static func color(_ argb: Int32) -> UIColor {
        let v = UInt32(bitPattern: argb)
        return UIColor(red: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: CGFloat(v >> 24) / 255)
    }
    static func font(_ sp: CGFloat, bold: Bool = false, medium: Bool = false) -> UIFont {
        // Roboto metrics are close to SF; Android's default text sizes are in sp (1 sp = 1 pt at font scale 1).
        .systemFont(ofSize: sp, weight: bold ? .bold : medium ? .medium : .regular)
    }
}

class AView: NSObject {
    enum Kind { case view, text, button, editText, checkBox, switchView, progress, image, linear, frame, scroll }
    let kind: Kind
    var obj: JObject?             // strong: the view tree keeps its Java objects alive, as on Android
    weak var host: AndroidHost?
    let ui = UIView()
    var lp: LayoutParams?
    var lpObj: JObject?           // the app's ViewGroup.LayoutParams object, read at each layout (apps mutate it)
    var context: JObject?
    var xmlOnClick: String?       // android:onClick="method" of an inflated layout
    var id: Int32 = -1
    var visibility: Int32 = 0
    var padding = UIEdgeInsets.zero
    var minSize = CGSize.zero
    var clickListener: JObject?
    var tag: JObject?
    var enabled = true
    var children: [AView] = []
    weak var parent: AView?
    var measured = CGSize.zero
    /// View state the bridges accept but this renderer does not draw (scale, rotation, keyed tags...), by property.
    var props: [String: Value] = [:]

    init(kind: Kind) {
        self.kind = kind
        super.init()
        ui.clipsToBounds = false
    }

    var isGone: Bool { visibility == 8 }

    func setVisibility(_ v: Int32) {
        visibility = v
        ui.isHidden = v != 0
        changed()
    }

    /// View.isLayoutRequested: set for a view and its ancestors when something changes, cleared when it is laid out.
    var layoutRequested = true
    private weak var resolvedParams: JObject?
    func changed() {
        var v: AView? = self
        while let x = v, !x.layoutRequested || x === self { x.layoutRequested = true; v = x.parent }
        host?.setNeedsLayout()
    }

    func setClickListener(_ l: JObject?) {
        // the click itself comes from the MotionEvent pipeline (platformOnTouch, or the app's onTouchEvent), as on
        // Android: a UIKit recognizer here as well would click twice
        clickListener = l
    }

    func performClick() {
        guard enabled, let o = obj else { return }
        if let l = clickListener {
            host?.dispatch("onClick") { vm in try vm.callVirtual(l, "onClick", "(Landroid/view/View;)V", [.ref(o)]) }
        } else if let name = xmlOnClick, let ctx = context {
            host?.dispatch("android:onClick") { vm in try vm.callVirtual(ctx, name, "(Landroid/view/View;)V", [.ref(o)]) }
        }
    }

    /// Layout params in effect: the app's LayoutParams object if it set one, else the struct.
    var effectiveParams: LayoutParams? {
        guard let o = lpObj else { return lp }
        var p = LayoutParams(width: o.int("width"), height: o.int("height"))
        p.margins = UIEdgeInsets(top: CGFloat(o.int("topMargin")), left: CGFloat(o.int("leftMargin")),
                                 bottom: CGFloat(o.int("bottomMargin")), right: CGFloat(o.int("rightMargin")))
        if let f = o.cls.instanceField("weight") { p.weight = CGFloat(Float(bitPattern: UInt32(truncatingIfNeeded: o.prims[f.slot]))) }
        p.gravity = o.cls.instanceField("gravity") != nil ? o.int("gravity") : -1
        return p
    }

    func setBackgroundColor(_ argb: Int32) { bgDrawable = nil; ui.backgroundColor = Theme.color(argb) }

    // MARK: background drawable

    /// The View's background Drawable (an android.graphics.drawable object over a DrawableModel), drawn at the view's size.
    var bgDrawable: JObject? { didSet { if bgDrawable != nil { ui.backgroundColor = nil }; bgKey = nil; changed() } }
    var bgTint: Int32? { didSet { bgKey = nil; changed() } }
    var overlayTheme: Themes.ThemePeer?   // android:theme of the view's XML or style
    var bgView: UIImageView?
    private var bgKey: CGSize?
    /// The drawable state set: enabled (and window-focused), as selectors read it.
    var drawableState: Set<Int32> {
        var s: Set<Int32> = [DrawableRender.stateWindowFocused]
        if enabled { s.insert(DrawableRender.stateEnabled) }
        if (props["selected"]?.int ?? 0) != 0 { s.insert(0x0101_00a1) }
        if (props["activated"]?.int ?? 0) != 0 { s.insert(0x0101_02fe) }
        return s
    }
    func updateBackground() {
        (self as? AButton)?.background.isHidden = bgDrawable != nil
        guard let bg = bgDrawable else { bgView?.isHidden = true; return }
        let size = ui.bounds.size
        if bgView == nil { let iv = UIImageView(); ui.insertSubview(iv, at: 0); bgView = iv }
        bgView!.isHidden = false
        bgView!.frame = CGRect(origin: .zero, size: size)
        if bgKey != size { bgKey = size; bgView!.image = DrawableRender.image(bg, size: size, tint: bgTint, state: drawableState) }
    }

    // MARK: measure / layout

    /// Measures the content (without padding) for the given available content size.
    func measureContent(_ w: Spec, _ h: Spec) -> CGSize { .zero }

    /// The layout params' start/end resolved, as Android does when a view is attached (ConstraintLayout turns
    /// start/end constraints into left/right here); again whenever the app sets new params.
    func resolveParams() {
        guard let lp = lpObj, resolvedParams !== lp, let host, let vm = host.vm else { return }
        resolvedParams = lp
        if let m = lp.cls.findMethod("resolveLayoutDirection(I)V"), !m.cls.isFramework {
            do { _ = try vm.invoke(m, [.ref(lp), .i(0)]) } catch { host.crash(error, during: "resolveLayoutDirection") }
        }
    }

    func measure(_ w: Spec, _ h: Spec) -> CGSize {
        resolveParams()
        if javaOnMeasure != nil { for c in children { c.resolveParams() } }
        if let m = javaOnMeasure, let o = obj, let host, let vm = host.vm {
            measured = .zero
            do { _ = try vm.invoke(m, [.ref(o), .i(w.measureSpec), .i(h.measureSpec)]) } catch { host.crash(error, during: "onMeasure") }
            if AView.traceLayout { print("[layout] onMeasure \(o.cls.javaName) \(w) \(h) -> \(measured)") }
            return measured
        }
        return nativeMeasure(w, h)
    }

    /// The renderer's own measure (also what an app's super.onMeasure reaches).
    func nativeMeasure(_ w: Spec, _ h: Spec) -> CGSize {
        let cw: Spec = inner(w, padding.left + padding.right), ch: Spec = inner(h, padding.top + padding.bottom)
        let c = measureContent(cw, ch)
        let size = CGSize(width: w.resolve(max(minSize.width, c.width + padding.left + padding.right)),
                          height: h.resolve(max(minSize.height, c.height + padding.top + padding.bottom)))
        measured = size
        return size
    }

    func inner(_ s: Spec, _ pad: CGFloat) -> Spec {
        switch s { case .exactly(let v): return .exactly(max(0, v - pad)); case .atMost(let v): return .atMost(max(0, v - pad)); case .unspecified: return .unspecified }
    }

    func layout(_ frame: CGRect) {
        let old = ui.frame.size
        ui.frame = frame
        defer { layoutRequested = false; updateCanvas() }
        updateBackground()
        if let host, let vm = host.vm, let o = obj {
            if old != frame.size, let m = javaOnSizeChanged {
                do { _ = try vm.invoke(m, [.ref(o), .i(Int32(frame.width)), .i(Int32(frame.height)), .i(Int32(old.width)), .i(Int32(old.height))]) }
                catch { host.crash(error, during: "onSizeChanged") }
            }
            if let m = javaOnLayout {
                if AView.traceLayout { print("[layout] onLayout \(o.cls.javaName) \(frame)") }
                do { _ = try vm.invoke(m, [.ref(o), .z(true), .i(Int32(frame.minX)), .i(Int32(frame.minY)), .i(Int32(frame.maxX)), .i(Int32(frame.maxY))]) }
                catch { host.crash(error, during: "onLayout") }
                return
            }
        }
        layoutContent(CGRect(origin: .zero, size: frame.size).inset(by: padding))
    }

    // An app's own View/ViewGroup subclass measures and lays out its children in Java (ConstraintLayout, RecyclerView...):
    // these are its overrides, if it has them; super.onMeasure/onLayout come back to the renderer's own code.
    static let traceLayout = ProcessInfo.processInfo.environment["APKNATIVE_DUMP"] != nil
    lazy var javaOnMeasure: JMethod? = appOverride("onMeasure(II)V")
    lazy var javaOnLayout: JMethod? = appOverride("onLayout(ZIIII)V")
    lazy var javaOnSizeChanged: JMethod? = appOverride("onSizeChanged(IIII)V")
    // MARK: window attachment (View.dispatchAttachedToWindow / dispatchDetachedFromWindow)
    var attached = false
    var attachListeners: [JObject] = []
    lazy var javaOnAttached: JMethod? = appOverride("onAttachedToWindow()V")
    lazy var javaOnDetached: JMethod? = appOverride("onDetachedFromWindow()V")
    /// Marks this subtree attached, calling onAttachedToWindow and the attach listeners (parent first, as Android does).
    func dispatchAttach() {
        guard !attached else { return }
        attached = true
        if let host, let vm = host.vm, let o = obj {
            do {
                if let m = javaOnAttached { _ = try vm.invoke(m, [.ref(o)]) }
                for l in attachListeners {
                    _ = try vm.callVirtual(l, "onViewAttachedToWindow", "(Landroid/view/View;)V", [.ref(o)])
                }
            } catch { host.crash(error, during: "onAttachedToWindow") }
        }
        for c in (self as? AGroup)?.children ?? [] { c.dispatchAttach() }
    }
    func dispatchDetach() {
        guard attached else { return }
        for c in (self as? AGroup)?.children ?? [] { c.dispatchDetach() }
        attached = false
        if let host, let vm = host.vm, let o = obj {
            do {
                if let m = javaOnDetached { _ = try vm.invoke(m, [.ref(o)]) }
                for l in attachListeners {
                    _ = try vm.callVirtual(l, "onViewDetachedFromWindow", "(Landroid/view/View;)V", [.ref(o)])
                }
            } catch { host.crash(error, during: "onDetachedFromWindow") }
        }
    }

    /// The deepest visible view whose frame holds `p` (in this view's coordinates).
    func deepest(at p: CGPoint) -> AView? {
        guard visibility == 0, CGRect(origin: .zero, size: ui.bounds.size).contains(p) else { return nil }
        if let g = self as? AGroup {
            let s = g.contentScroll
            for c in g.children.reversed() {
                let f = c.ui.frame.offsetBy(dx: -s.x, dy: -s.y)
                if let hit = c.deepest(at: CGPoint(x: p.x - f.minX, y: p.y - f.minY)) { return hit }
            }
        }
        return self
    }

    // MARK: touch (MotionEvents.swift)
    lazy var javaDispatchTouch: JMethod? = appOverride("dispatchTouchEvent(Landroid/view/MotionEvent;)Z")
    lazy var javaOnTouchEvent: JMethod? = appOverride("onTouchEvent(Landroid/view/MotionEvent;)Z")
    lazy var javaOnIntercept: JMethod? = appOverride("onInterceptTouchEvent(Landroid/view/MotionEvent;)Z")
    var touchListener: JObject?
    var pressedDown = false
    var longClickListener: JObject?
    var isTouchClickable: Bool { enabled && (clickListener != nil || xmlOnClick != nil || longClickListener != nil || props["clickable"]?.bool == true) }

    // MARK: Java drawing (custom views' onDraw, Compose's dispatchDraw)
    lazy var javaOnDraw: JMethod? = appOverride("onDraw(Landroid/graphics/Canvas;)V")
    lazy var javaDispatchDraw: JMethod? = appOverride("dispatchDraw(Landroid/graphics/Canvas;)V")
    var canvasView: CanvasView?
    /// Gives a view that draws in Java its canvas layer (above the background, below the children) and redraws it.
    func updateCanvas() {
        guard javaOnDraw != nil || javaDispatchDraw != nil else { return }
        if canvasView == nil {
            let cv = CanvasView(frame: .zero); cv.owner = self
            if let bg = bgView { ui.insertSubview(cv, aboveSubview: bg) } else { ui.insertSubview(cv, at: 0) }
            canvasView = cv
        }
        canvasView!.frame = CGRect(origin: .zero, size: ui.bounds.size)
        canvasView!.setNeedsDisplay()
    }
    /// View.invalidate: the canvas layer draws again on the next screen update.
    func invalidateDrawing() {
        guard let cv = canvasView else { return }
        if Thread.isMainThread { cv.setNeedsDisplay() } else { DispatchQueue.main.async { cv.setNeedsDisplay() } }
    }

    func appOverride(_ key: String) -> JMethod? {
        guard let o = obj, let m = o.cls.findMethod(key), !m.cls.isFramework, !VM.isPlatformName(m.cls.name) else { return nil }
        return m
    }

    func layoutContent(_ rect: CGRect) {}

    /// The child spec a parent gives for one of the child's layout params, as ViewGroup.getChildMeasureSpec does.
    static func childSpec(_ parent: Spec, _ param: Int32, margin: CGFloat) -> Spec {
        if param >= 0 { return .exactly(CGFloat(param)) }
        switch parent {
        case .exactly(let v): return param == LayoutParams.MATCH ? .exactly(max(0, v - margin)) : .atMost(max(0, v - margin))
        case .atMost(let v): return .atMost(max(0, v - margin))
        case .unspecified: return .unspecified
        }
    }

    func findView(id: Int32) -> AView? {
        if self.id == id { return self }
        for c in children { if let f = c.findView(id: id) { return f } }
        return nil
    }
}

// MARK: - Text

class ATextView: AView {
    let label = UILabel()
    var text = ""
    var textSize: CGFloat = 14
    var textColor: UIColor = Theme.textSecondary
    var gravity: Int32 = Gravity.START | Gravity.TOP
    var allCaps = false
    var bold = false
    var hint: String?

    override init(kind: Kind = .text) {
        super.init(kind: kind)
        label.numberOfLines = 0
        ui.addSubview(label)
        style()
    }

    func style() {
        label.font = Theme.font(textSize, bold: bold, medium: kind == .button)
        label.textColor = textColor
        label.text = allCaps ? text.uppercased() : text
        switch Gravity.horizontal(gravity) { case Gravity.CENTER_H: label.textAlignment = .center; case Gravity.RIGHT, 5: label.textAlignment = .right; default: label.textAlignment = .natural }
    }

    func setText(_ s: String) { text = s; style(); changed() }

    override func measureContent(_ w: Spec, _ h: Spec) -> CGSize {
        let maxW = w.size ?? 10_000
        let s = label.sizeThatFits(CGSize(width: maxW, height: .greatestFiniteMagnitude))
        let line = label.font.lineHeight
        return CGSize(width: ceil(min(s.width, maxW)), height: ceil(max(s.height, text.isEmpty ? line : 0)))
    }

    override func layoutContent(_ rect: CGRect) {
        let fit = label.sizeThatFits(CGSize(width: rect.width, height: .greatestFiniteMagnitude))
        var y = rect.minY
        switch Gravity.vertical(gravity) {
        case Gravity.CENTER_V: y = rect.midY - fit.height / 2
        case Gravity.BOTTOM: y = rect.maxY - fit.height
        default: break
        }
        label.frame = CGRect(x: rect.minX, y: y, width: rect.width, height: min(fit.height, rect.height))
    }
}

/// Widget.Material.Button: gray background inset 4 dp × 6 dp, 48 dp minimum height, 88 dp minimum width, medium caps text.
final class AButton: ATextView {
    let background = UIView()
    init() {
        super.init(kind: .button)
        textColor = Theme.textPrimary
        allCaps = true
        gravity = Gravity.CENTER
        background.backgroundColor = Theme.buttonBackground
        background.layer.cornerRadius = 2
        background.layer.shadowColor = UIColor.black.cgColor
        background.layer.shadowOpacity = 0.18
        background.layer.shadowRadius = 1.5
        background.layer.shadowOffset = CGSize(width: 0, height: 1)
        ui.insertSubview(background, at: 0)
        padding = UIEdgeInsets(top: 14, left: 20, bottom: 14, right: 20)
        minSize = CGSize(width: 88, height: 48)
        style()
        setClickListener(nil)
        let press = UILongPressGestureRecognizer(target: self, action: #selector(pressed(_:)))
        press.minimumPressDuration = 0
        press.cancelsTouchesInView = false
        ui.addGestureRecognizer(press)
    }
    @objc func pressed(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began: background.backgroundColor = Theme.buttonBackground.withAlphaComponent(0.7)
        case .ended:
            background.backgroundColor = Theme.buttonBackground   // the click is the MotionEvent pipeline's (ACTION_UP)
        default: background.backgroundColor = Theme.buttonBackground
        }
    }
    override func setClickListener(_ l: JObject?) { clickListener = l }
    override var isTouchClickable: Bool { enabled }   // a Button is clickable even without a listener
    override func layout(_ frame: CGRect) {
        super.layout(frame)
        background.frame = CGRect(origin: .zero, size: frame.size).insetBy(dx: 4, dy: 6)
    }
}

final class AEditText: ATextView, UITextFieldDelegate {
    let field = UITextField()
    let line = UIView()
    var watchers: [JObject] = []
    init() {
        super.init(kind: .editText)
        label.isHidden = true
        textColor = Theme.textPrimary
        field.font = Theme.font(18)
        field.borderStyle = .none
        field.addTarget(self, action: #selector(edited), for: .editingChanged)
        field.delegate = self
        line.backgroundColor = Theme.accent
        ui.addSubview(field); ui.addSubview(line)
        padding = UIEdgeInsets(top: 10, left: 4, bottom: 13, right: 4)
        minSize = CGSize(width: 0, height: 48)
    }
    override func style() {
        super.style()
        field.textColor = textColor
        if field.text != text { field.text = text }
        field.placeholder = hint
        field.font = Theme.font(max(textSize, 18))
    }
    @objc func edited() {
        let before = text
        text = field.text ?? ""
        guard !watchers.isEmpty, let host, let o = obj else { return }
        host.dispatch("TextWatcher") { vm in
            let editable = try AndroidFramework.editable(vm, self.text, owner: o)
            for w in self.watchers {
                try vm.callVirtual(w, "beforeTextChanged", "(Ljava/lang/CharSequence;III)V", [vm.jstr(before), .i(0), .i(Int32(before.utf16.count)), .i(Int32(self.text.utf16.count))])
                try vm.callVirtual(w, "onTextChanged", "(Ljava/lang/CharSequence;III)V", [vm.jstr(self.text), .i(0), .i(Int32(before.utf16.count)), .i(Int32(self.text.utf16.count))])
                try vm.callVirtual(w, "afterTextChanged", "(Landroid/text/Editable;)V", [.ref(editable)])
            }
        }
    }
    func textFieldShouldReturn(_ t: UITextField) -> Bool { t.resignFirstResponder(); return true }
    override func measureContent(_ w: Spec, _ h: Spec) -> CGSize {
        CGSize(width: max(w.size.map { min($0, 160) } ?? 160, 60), height: ceil(field.font!.lineHeight))
    }
    override func layoutContent(_ rect: CGRect) {
        field.frame = rect
        line.frame = CGRect(x: rect.minX, y: rect.maxY + 6, width: rect.width, height: 2)
    }
}

/// CheckBox and Switch: CompoundButton with its text.
final class ACompound: ATextView {
    let toggle: UIControl
    var checked = false
    var listener: JObject?
    init(switchStyle: Bool) {
        toggle = switchStyle ? UISwitch() : UIButton(type: .custom)
        super.init(kind: switchStyle ? .switchView : .checkBox)
        textColor = Theme.textPrimary
        ui.addSubview(toggle)
        // the controls only draw: taps reach the view through the MotionEvent pipeline and performClick toggles
        if let s = toggle as? UISwitch { s.onTintColor = Theme.accent }
        if let b = toggle as? UIButton { b.tintColor = Theme.accent }
        toggle.isUserInteractionEnabled = false
        minSize = CGSize(width: 0, height: 48)
        gravity = Gravity.CENTER_V | Gravity.START
        refresh()
    }
    func refresh() {
        if let s = toggle as? UISwitch { s.setOn(checked, animated: true) }
        if let b = toggle as? UIButton {
            b.setImage(UIImage(systemName: checked ? "checkmark.square.fill" : "square", withConfiguration: UIImage.SymbolConfiguration(pointSize: 22)), for: .normal)
            b.tintColor = checked ? Theme.accent : Theme.textSecondary
        }
    }
    override var isTouchClickable: Bool { enabled }
    /// CompoundButton.performClick: toggle, then the click listener.
    override func performClick() {
        guard enabled else { return }
        setChecked(!checked, fromUser: true)
        super.performClick()
    }
    func setChecked(_ v: Bool, fromUser: Bool = false) {
        guard v != checked else { refresh(); return }
        checked = v
        refresh()
        guard let l = listener, let o = obj, let host else { return }
        let call = { (vm: VM) throws -> Void in
            _ = try vm.callVirtual(l, "onCheckedChanged", "(Landroid/widget/CompoundButton;Z)V", [.ref(o), .z(v)])
        }
        if fromUser { host.dispatch("onCheckedChanged", call) } else if let vm = host.vm { try? call(vm) }
    }
    var toggleSize: CGSize { kind == .switchView ? toggle.sizeThatFits(.zero) : CGSize(width: 32, height: 32) }   // UISwitch size varies by iOS version
    override func measureContent(_ w: Spec, _ h: Spec) -> CGSize {
        let gap: CGFloat = 8
        let t = super.measureContent(w.size.map { .atMost(max(0, $0 - toggleSize.width - gap)) } ?? .unspecified, h)
        return CGSize(width: t.width + toggleSize.width + gap, height: max(t.height, toggleSize.height))
    }
    override func layoutContent(_ rect: CGRect) {
        let gap: CGFloat = 8
        if kind == .switchView {   // Switch: text first, the thumb at the end
            toggle.frame = CGRect(x: rect.maxX - toggleSize.width, y: rect.midY - toggleSize.height / 2, width: toggleSize.width, height: toggleSize.height)
            super.layoutContent(CGRect(x: rect.minX, y: rect.minY, width: rect.width - toggleSize.width - gap, height: rect.height))
        } else {
            toggle.frame = CGRect(x: rect.minX, y: rect.midY - toggleSize.height / 2, width: toggleSize.width, height: toggleSize.height)
            super.layoutContent(CGRect(x: rect.minX + toggleSize.width + gap, y: rect.minY, width: rect.width - toggleSize.width - gap, height: rect.height))
        }
    }
}

final class AProgress: AView {
    let bar = UIProgressView(progressViewStyle: .default)
    let spinner = UIActivityIndicatorView(style: .large)
    var horizontal = false { didSet { bar.isHidden = !horizontal; spinner.isHidden = horizontal; changed() } }
    var progress: Int32 = 0 { didSet { update() } }
    var max: Int32 = 100 { didSet { update() } }
    init() {
        super.init(kind: .progress)
        bar.progressTintColor = Theme.accent
        spinner.color = Theme.accent
        spinner.startAnimating()
        ui.addSubview(bar); ui.addSubview(spinner)
        bar.isHidden = true
    }
    func update() { bar.setProgress(max > 0 ? Float(progress) / Float(max) : 0, animated: true) }
    override func measureContent(_ w: Spec, _ h: Spec) -> CGSize { horizontal ? CGSize(width: w.size ?? 200, height: 16) : CGSize(width: 48, height: 48) }
    override func layoutContent(_ rect: CGRect) {
        bar.frame = CGRect(x: rect.minX, y: rect.midY - 2, width: rect.width, height: 4)
        spinner.frame = rect
    }
}

// MARK: - Image

/// ImageView: its drawable drawn by DrawableRender at the size the scale type gives it.
final class AImage: AView {
    let imageView = UIImageView()
    var drawable: JObject? { didSet { key = nil; changed() } }
    var tint: Int32? { didSet { key = nil; changed() } }
    var scaleType: Int32 = 3 { didSet { changed() } }     // ImageView.ScaleType ordinal: FIT_CENTER
    var adjustViewBounds = false
    private var key: CGSize?
    init() { super.init(kind: .image); ui.addSubview(imageView); ui.clipsToBounds = true }

    override func measureContent(_ w: Spec, _ h: Spec) -> CGSize {
        var s = DrawableRender.intrinsic(drawable)
        if adjustViewBounds, s.width > 0, s.height > 0 {
            if let mw = w.size, case .exactly = w { s = CGSize(width: mw, height: mw * s.height / s.width) }
            else if let mh = h.size, case .exactly = h { s = CGSize(width: mh * s.width / s.height, height: mh) }
        }
        return s
    }

    override func layoutContent(_ rect: CGRect) {
        guard drawable != nil, rect.width > 0, rect.height > 0 else { imageView.image = nil; return }
        let n = DrawableRender.intrinsic(drawable)
        var r = rect
        if n.width > 0, n.height > 0 {
            let sx = rect.width / n.width, sy = rect.height / n.height
            switch scaleType {
            case 1: r = rect                                                        // FIT_XY
            case 5: r = CGRect(x: rect.midX - n.width / 2, y: rect.midY - n.height / 2, width: n.width, height: n.height)   // CENTER
            case 6:                                                                 // CENTER_CROP
                let k = max(sx, sy); r = CGRect(x: rect.midX - n.width * k / 2, y: rect.midY - n.height * k / 2, width: n.width * k, height: n.height * k)
            case 7 where sx >= 1 && sy >= 1:                                        // CENTER_INSIDE, no upscaling
                r = CGRect(x: rect.midX - n.width / 2, y: rect.midY - n.height / 2, width: n.width, height: n.height)
            default:                                                                // FIT_CENTER / START / END / CENTER_INSIDE
                let k = min(sx, sy), w = n.width * k, h = n.height * k
                let x = scaleType == 2 ? rect.minX : scaleType == 4 ? rect.maxX - w : rect.midX - w / 2
                let y = scaleType == 2 ? rect.minY : scaleType == 4 ? rect.maxY - h : rect.midY - h / 2
                r = CGRect(x: x, y: y, width: w, height: h)
            }
        }
        imageView.frame = r
        if key != r.size { key = r.size; imageView.image = DrawableRender.image(drawable, size: r.size, tint: tint, state: drawableState) }
    }
}

// MARK: - Groups

class AGroup: AView {
    weak var touchTarget: AView?
    var disallowIntercept = false
    /// How far the content is scrolled (child frames are in content coordinates).
    var contentScroll: CGPoint { .zero }
    func addChild(_ c: AView, at index: Int? = nil, notify: Bool = true) {
        (c.parent as? AGroup)?.removeChild(c)
        c.parent = self
        if let index, index >= 0, index <= children.count { children.insert(c, at: index) } else { children.append(c) }
        contentHost.addSubview(c.ui)
        changed()
        if notify { hierarchyCallback(javaOnViewAdded, c) }
        if attached { c.dispatchAttach() }
    }
    func removeChild(_ c: AView) {
        guard children.contains(where: { $0 === c }) else { return }
        children.removeAll { $0 === c }
        c.ui.removeFromSuperview(); c.parent = nil
        changed()
        hierarchyCallback(javaOnViewRemoved, c)
        c.dispatchDetach()
    }
    lazy var javaOnViewAdded: JMethod? = appOverride("onViewAdded(Landroid/view/View;)V")
    lazy var javaOnViewRemoved: JMethod? = appOverride("onViewRemoved(Landroid/view/View;)V")
    private func hierarchyCallback(_ m: JMethod?, _ c: AView) {
        guard let m, let o = obj, let co = c.obj, let host, let vm = host.vm else { return }
        do { _ = try vm.invoke(m, [.ref(o), .ref(co)]) } catch { host.crash(error, during: m.name) }
    }
    func removeAll() { let old = children; for c in old { c.ui.removeFromSuperview(); c.parent = nil }; children = []; changed(); for c in old { c.dispatchDetach() } }
    var contentHost: UIView { ui }
    /// Default params for addView(View) without params, as generateDefaultLayoutParams does.
    func defaultParams() -> LayoutParams { LayoutParams(width: LayoutParams.WRAP, height: LayoutParams.WRAP) }
    func params(_ c: AView) -> LayoutParams { c.effectiveParams ?? defaultParams() }
}

final class ALinear: AGroup {
    var vertical = false
    var gravity: Int32 = Gravity.START | Gravity.TOP
    init() { super.init(kind: .linear) }

    override func defaultParams() -> LayoutParams {
        vertical ? LayoutParams(width: LayoutParams.MATCH, height: LayoutParams.WRAP) : LayoutParams(width: LayoutParams.WRAP, height: LayoutParams.WRAP)
    }

    override func measureContent(_ w: Spec, _ h: Spec) -> CGSize {
        let main = vertical ? h : w, cross = vertical ? w : h
        var used: CGFloat = 0, crossMax: CGFloat = 0, totalWeight: CGFloat = 0
        let visible = children.filter { !$0.isGone }
        // pass 1: children without weight (and weighted ones when the main size is not exact)
        for c in visible {
            let p = params(c)
            let mm = vertical ? p.margins.top + p.margins.bottom : p.margins.left + p.margins.right
            let cm = vertical ? p.margins.left + p.margins.right : p.margins.top + p.margins.bottom
            totalWeight += p.weight
            let mainParam = vertical ? p.height : p.width
            if p.weight > 0, case .exactly = main, mainParam == 0 { used += mm; continue }
            var mainSpec: Spec = AView.childSpec(main, mainParam, margin: mm + used)
            if case .exactly(let v) = mainSpec, mainParam == LayoutParams.MATCH { mainSpec = .exactly(v) }
            let crossSpec = AView.childSpec(cross, vertical ? p.width : p.height, margin: cm)
            let s = vertical ? c.measure(crossSpec, mainSpec) : c.measure(mainSpec, crossSpec)
            used += (vertical ? s.height : s.width) + mm
            crossMax = max(crossMax, (vertical ? s.width : s.height) + cm)
        }
        // pass 2: share the remaining main size by weight
        if totalWeight > 0, case .exactly(let total) = main {
            let remaining = max(0, total - used)
            for c in visible {
                let p = params(c)
                guard p.weight > 0 else { continue }
                let mainParam = vertical ? p.height : p.width
                let base: CGFloat = mainParam == 0 ? 0 : (vertical ? c.measured.height : c.measured.width)
                let share = base + remaining * p.weight / totalWeight
                let cm = vertical ? p.margins.left + p.margins.right : p.margins.top + p.margins.bottom
                let crossSpec = AView.childSpec(cross, vertical ? p.width : p.height, margin: cm)
                let s = vertical ? c.measure(crossSpec, .exactly(share)) : c.measure(.exactly(share), crossSpec)
                if mainParam == 0 { used += share }
                else { used += share - base }
                crossMax = max(crossMax, (vertical ? s.width : s.height) + cm)
            }
        }
        // children that match the parent's cross size get it once it is known
        if case .exactly = cross {} else {
            for c in visible where (vertical ? params(c).width : params(c).height) == LayoutParams.MATCH {
                let p = params(c)
                let cm = vertical ? p.margins.left + p.margins.right : p.margins.top + p.margins.bottom
                let ms: Spec = .exactly(vertical ? c.measured.height : c.measured.width)
                _ = vertical ? c.measure(.exactly(max(0, crossMax - cm)), ms) : c.measure(ms, .exactly(max(0, crossMax - cm)))
            }
        }
        return vertical ? CGSize(width: crossMax, height: used) : CGSize(width: used, height: crossMax)
    }

    override func layoutContent(_ rect: CGRect) {
        let visible = children.filter { !$0.isGone }
        let total = visible.reduce(CGFloat(0)) { s, c in
            let p = params(c)
            return s + (vertical ? c.measured.height + p.margins.top + p.margins.bottom : c.measured.width + p.margins.left + p.margins.right)
        }
        var pos: CGFloat
        if vertical {
            switch Gravity.vertical(gravity) { case Gravity.CENTER_V: pos = rect.minY + (rect.height - total) / 2; case Gravity.BOTTOM: pos = rect.maxY - total; default: pos = rect.minY }
        } else {
            switch Gravity.horizontal(gravity) { case Gravity.CENTER_H: pos = rect.minX + (rect.width - total) / 2; case Gravity.RIGHT: pos = rect.maxX - total; default: pos = rect.minX }
        }
        for c in visible {
            let p = params(c), s = c.measured
            if vertical {
                let g = p.gravity >= 0 ? Gravity.horizontal(p.gravity) : Gravity.horizontal(gravity)
                var x = rect.minX + p.margins.left
                if g == Gravity.CENTER_H { x = rect.minX + (rect.width - s.width) / 2 } else if g == Gravity.RIGHT { x = rect.maxX - p.margins.right - s.width }
                pos += p.margins.top
                c.layout(CGRect(x: x, y: pos, width: s.width, height: s.height))
                pos += s.height + p.margins.bottom
            } else {
                let g = p.gravity >= 0 ? Gravity.vertical(p.gravity) : Gravity.vertical(gravity)
                var y = rect.minY + p.margins.top
                if g == Gravity.CENTER_V { y = rect.minY + (rect.height - s.height) / 2 } else if g == Gravity.BOTTOM { y = rect.maxY - p.margins.bottom - s.height }
                pos += p.margins.left
                c.layout(CGRect(x: pos, y: y, width: s.width, height: s.height))
                pos += s.width + p.margins.right
            }
        }
    }
}

/// FrameLayout (and the Activity's content frame): children stacked, placed by their layout_gravity.
class AFrame: AGroup {
    init() { super.init(kind: .frame) }
    override init(kind: Kind) { super.init(kind: kind) }
    override func measureContent(_ w: Spec, _ h: Spec) -> CGSize {
        var size = CGSize.zero
        for c in children where !c.isGone {
            let p = params(c)
            let s = c.measure(AView.childSpec(w, p.width, margin: p.margins.left + p.margins.right),
                              childHeightSpec(h, p))
            size.width = max(size.width, s.width + p.margins.left + p.margins.right)
            size.height = max(size.height, s.height + p.margins.top + p.margins.bottom)
        }
        return size
    }
    func childHeightSpec(_ h: Spec, _ p: LayoutParams) -> Spec { AView.childSpec(h, p.height, margin: p.margins.top + p.margins.bottom) }
    override func layoutContent(_ rect: CGRect) {
        for c in children where !c.isGone {
            let p = params(c), s = c.measured
            let g = p.gravity >= 0 ? p.gravity : Gravity.START | Gravity.TOP
            var x = rect.minX + p.margins.left, y = rect.minY + p.margins.top
            switch Gravity.horizontal(g) { case Gravity.CENTER_H: x = rect.midX - s.width / 2; case Gravity.RIGHT: x = rect.maxX - p.margins.right - s.width; default: break }
            switch Gravity.vertical(g) { case Gravity.CENTER_V: y = rect.midY - s.height / 2; case Gravity.BOTTOM: y = rect.maxY - p.margins.bottom - s.height; default: break }
            c.layout(CGRect(x: x, y: y, width: s.width, height: s.height))
        }
    }
}

/// ScrollView: one child measured with an unspecified height, scrolled by a UIScrollView.
final class AScroll: AFrame {
    let scroll = UIScrollView()
    override init() {
        super.init(kind: .scroll)
        scroll.alwaysBounceVertical = true
        ui.addSubview(scroll)
    }
    override var contentHost: UIView { scroll }
    override var contentScroll: CGPoint { CGPoint(x: scroll.contentOffset.x - scroll.frame.minX, y: scroll.contentOffset.y - scroll.frame.minY) }
    override func defaultParams() -> LayoutParams { LayoutParams(width: LayoutParams.MATCH, height: LayoutParams.WRAP) }
    override func childHeightSpec(_ h: Spec, _ p: LayoutParams) -> Spec { .unspecified }
    override func layoutContent(_ rect: CGRect) {
        scroll.frame = rect
        let inner = CGRect(origin: .zero, size: rect.size)
        super.layoutContent(inner)
        let h = children.filter { !$0.isGone }.map { $0.ui.frame.maxY + params($0).margins.bottom }.max() ?? 0
        scroll.contentSize = CGSize(width: rect.width, height: h)
    }
}
