import UIKit

/// The virtual Android device in full screen: Android status bar, the top Activity's window, the back gesture.
/// It owns the VM; every entry into Java code (lifecycle, clicks, Handler messages) goes through `dispatch`.
final class AndroidHost: UIViewController {
    private(set) var vm: VM?
    let apk: APK
    var onExit: (() -> Void)?

    final class ActivityRecord {
        let obj: JObject
        let window = AFrame()   // the content frame (android.R.id.content)
        var finished = false
        init(obj: JObject) { self.obj = obj; window.id = 0x0102_0002 }
    }
    private(set) var stack: [ActivityRecord] = []
    var topWindow: AView? { stack.last?.window }
    private(set) var application: JObject?
    /// Application.ActivityLifecycleCallbacks the app registered.
    var lifecycleCallbacks: [JObject] = []
    /// Context.registerReceiver registrations, in order.
    var receivers: [AndroidFramework.Registration] = []

    private let statusBar = UIView()
    private let clock = UILabel()
    private let surface = SurfaceView()
    private var crashView: UIView?
    private var layoutScheduled = false
    private var laying = false
    private var clockTimer: Timer?
    private let boundsOverlay = LayoutBoundsOverlay()

    /// Developer option "Mostrar limites do layout" (as Android's Show layout bounds): an overlay over the app with
    /// every view's bounds; the app's own pixels do not change.
    static var showLayoutBounds: Bool {
        get { UserDefaults.standard.bool(forKey: "showLayoutBounds") }
        set { UserDefaults.standard.set(newValue, forKey: "showLayoutBounds") }
    }

    init(apk: APK) {
        self.apk = apk
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }
    required init?(coder: NSCoder) { fatalError() }

    override var prefersStatusBarHidden: Bool { true }
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { [.left, .right] }
    /// The APK running now (the watchdog names who holds its VM lock).
    static weak var current: AndroidHost?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Theme.windowBackground
        statusBar.backgroundColor = Theme.statusBar
        clock.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        clock.textColor = .white
        statusBar.addSubview(clock)
        surface.host = self
        view.addSubview(surface)
        view.addSubview(boundsOverlay)
        view.addSubview(statusBar)
        let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeBack(_:)))
        edge.edges = .left
        view.addGestureRecognizer(edge)
        // swipe from the right edge: the debug panel (summary, console, Java stacks)
        let debug = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgeDebug(_:)))
        debug.edges = .right
        view.addGestureRecognizer(debug)
        AndroidHost.current = self
        tick()
        clockTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.tick() }
    }

    private func tick() {
        let f = DateFormatter(); f.dateFormat = "HH:mm"
        clock.text = f.string(from: Date())
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let top = max(view.safeAreaInsets.top, 24)
        statusBar.frame = CGRect(x: 0, y: 0, width: view.bounds.width, height: top)
        clock.frame = CGRect(x: 28, y: top - 22, width: 80, height: 18)
        surface.frame = CGRect(x: 0, y: top, width: view.bounds.width, height: view.bounds.height - top)
        boundsOverlay.frame = surface.frame
        crashView?.frame = view.bounds
        layoutNow()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if vm == nil { boot() }
    }

    // MARK: boot

    private func boot() {
        do {
            let vm = try VM(apk: apk)
            vm.host = self
            self.vm = vm
            vm.threads.acquire()
            defer { vm.threads.release() }
            let t0 = CFAbsoluteTimeGetCurrent()
            try startApplication(vm)
            guard let launcher = apk.launcherActivity else { throw VMFailure(message: "o manifesto não declara Activity") }
            try startActivity(vm, named: launcher, intent: nil)
            vm.trace(String(format: "app aberto em %.0f ms", (CFAbsoluteTimeGetCurrent() - t0) * 1000))
        } catch {
            crash(error)
        }
    }

    private func startApplication(_ vm: VM) throws {
        let name = apk.applicationClass.map { "L" + $0.replacingOccurrences(of: ".", with: "/") + ";" } ?? "Landroid/app/Application;"
        let app = try vm.new(name)
        application = app
        _ = try vm.callVirtual(app, "<init>", "()V")
        // as ActivityThread does: Application.attach(context) -> attachBaseContext, then onCreate. Every context here is
        // the same bridge, so the base context is the application itself.
        try vm.callVirtual(app, "attachBaseContext", "(Landroid/content/Context;)V", [.ref(app)])
        installProviders(vm, app)
        try vm.callVirtual(app, "onCreate", "()V")
    }

    /// The manifest's content providers of the main process, created and attached before Application.onCreate
    /// (androidx.startup's InitializationProvider runs WorkManager, Lifecycle, Emoji2... initializers here).
    private func installProviders(_ vm: VM, _ app: JObject) {
        for (kind, name, el) in apk.components where kind == "provider" {
            if let p = el.string("process"), p.hasPrefix(":") || p != apk.packageName { continue }
            if let e = el.attr("enabled"), e.value.data == 0 { continue }
            do {
                let o = try vm.new("L" + name.replacingOccurrences(of: ".", with: "/") + ";")
                _ = try vm.callVirtual(o, "<init>", "()V")
                let info = try AndroidPackages.componentInfo(vm, "provider", name, el)
                try vm.callVirtual(o, "attachInfo", "(Landroid/content/Context;Landroid/content/pm/ProviderInfo;)V", [.ref(app), .ref(info)])
                vm.singletons["provider:" + name] = o
            } catch {
                vm.trace("provider \(name) não iniciou: \(error)")
            }
        }
    }

    func startActivity(_ vm: VM, named name: String, intent: JObject?) throws {
        let desc = "L" + name.replacingOccurrences(of: ".", with: "/") + ";"
        try startActivity(vm, cls: vm.cls(desc), intent: intent)
    }

    func startActivity(_ vm: VM, cls: JClass, intent: JObject?) throws {
        if cls.isPhantom { throw VMFailure(message: "Activity \(cls.javaName) não existe no APK") }
        let obj = try vm.new(cls)
        guard let peer = obj.peer as? AndroidFramework.ActivityPeer else { throw VMFailure(message: "\(cls.javaName) não é uma Activity") }
        peer.intent = try intent ?? AndroidFramework.newIntent(vm, component: cls)
        let record = ActivityRecord(obj: obj)
        peer.record = record
        record.window.host = self
        record.window.lp = LayoutParams(width: LayoutParams.MATCH, height: LayoutParams.MATCH)
        // the previous Activity pauses and stops
        if let prev = stack.last {
            try lifecycle(vm, prev.obj, "onPause")
            try lifecycle(vm, prev.obj, "onStop")
            prev.window.ui.removeFromSuperview()
        }
        stack.append(record)
        surface.addSubview(record.window.ui)
        _ = try vm.callVirtual(obj, "<init>", "()V")
        try lifecycle(vm, obj, "onCreate")
        try lifecycle(vm, obj, "onStart")
        try lifecycle(vm, obj, "onResume")
        setNeedsLayout()
    }

    /// One Activity lifecycle step with its ActivityLifecycleCallbacks around it, as Activity.java dispatches them:
    /// the activity's own callbacks, then the application's, for the pre, main and post events.
    func lifecycle(_ vm: VM, _ activity: JObject, _ step: String) throws {
        let withBundle = step == "onCreate" || step == "onSaveInstanceState"
        let event: String
        switch step {
        case "onCreate": event = "Created"
        case "onStart": event = "Started"
        case "onResume": event = "Resumed"
        case "onPause": event = "Paused"
        case "onStop": event = "Stopped"
        default: event = "Destroyed"
        }
        let sig = withBundle ? "(Landroid/app/Activity;Landroid/os/Bundle;)V" : "(Landroid/app/Activity;)V"
        let own = (activity.peer as? AndroidFramework.ActivityPeer)?.callbacks ?? []
        func dispatch(_ name: String) throws {
            for cb in own + lifecycleCallbacks where cb.cls.findVirtual(name + sig) != nil {
                try vm.callVirtual(cb, name, sig, withBundle ? [.ref(activity), .null] : [.ref(activity)])
            }
        }
        try dispatch("onActivityPre" + event)
        try vm.callVirtual(activity, step, withBundle ? "(Landroid/os/Bundle;)V" : "()V", withBundle ? [.null] : [])
        try dispatch("onActivity" + event)
        try dispatch("onActivityPost" + event)
    }

    func finish(_ obj: JObject) {
        guard let vm, let i = stack.firstIndex(where: { $0.obj === obj }) else { return }
        let rec = stack[i]
        guard !rec.finished else { return }
        rec.finished = true
        // finishing happens after the current callback returns, as on Android
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let top = self.stack.last === rec
            self.stack.removeAll { $0 === rec }
            rec.window.ui.removeFromSuperview()
            vm.threads.acquire()
            defer { vm.threads.release() }
            do {
                if top {
                    try self.lifecycle(vm, rec.obj, "onPause")
                }
                try self.lifecycle(vm, rec.obj, "onStop")
                try self.lifecycle(vm, rec.obj, "onDestroy")
                if top, let next = self.stack.last {
                    self.surface.addSubview(next.window.ui)
                    try vm.callVirtual(next.obj, "onRestart", "()V")
                    try self.lifecycle(vm, next.obj, "onStart")
                    try self.lifecycle(vm, next.obj, "onResume")
                }
            } catch { self.crash(error); return }
            if self.stack.isEmpty { self.exit() } else { self.setNeedsLayout() }
        }
    }

    func exit() {
        clockTimer?.invalidate()
        onExit?()
    }

    // MARK: events

    /// Runs Java code for an event; a Java exception nobody caught or a missing API ends the app with a report.
    func dispatch(_ what: String, _ body: (VM) throws -> Void) {
        guard let vm, crashView == nil else { return }
        vm.threads.acquire()
        do { try body(vm) } catch { crash(error, during: what) }
        vm.threads.release()
        setNeedsLayout()
    }

    @objc private func edgeBack(_ g: UIScreenEdgePanGestureRecognizer) {
        guard g.state == .ended else { return }
        if crashView != nil { exit(); return }
        guard let top = stack.last else { exit(); return }
        dispatch("onBackPressed") { vm in try vm.callVirtual(top.obj, "onBackPressed", "()V") }
    }

    @objc private func edgeDebug(_ g: UIScreenEdgePanGestureRecognizer) {
        guard g.state == .ended || g.state == .recognized else { return }
        openDebugPanel()
    }

    func openDebugPanel() {
        var top: UIViewController = self
        while let p = top.presentedViewController { top = p }
        if top is DebugPanel { return }
        top.present(DebugPanel(host: self), animated: true)
    }

    /// For the debug panel: the Activity stack, the view tree and the Java stacks.
    func debugState() -> String {
        var s = "Activities (\(stack.count)): " + (stack.isEmpty ? "(nenhuma)" : stack.map {
            ($0.obj.cls.javaName) + ($0.finished ? " [finalizando]" : "")
        }.joined(separator: " › "))
        s += "\nTela: \(Int(surface.bounds.width))x\(Int(surface.bounds.height))"
        if crashView != nil { s += " · mostrando o relatório de falha" }
        if let c = vm?.singletons["choreographer"]?.peer as? Choreographer.Peer {
            s += String(format: "\nQuadros (Choreographer): %d, %d callbacks, intervalo %.1f ms", c.frames, c.batched, Double(c.interval) / 1e6)
        }
        guard let vm else { return s + "\nVM não iniciou" }
        var tree = "", stacks = ""
        let got = vm.threads.lockedIfFree(timeout: 1.5) {
            if let top = stack.last { tree = treeText(top.window) }
            stacks = vm.threads.stacksText(depth: 14)
        }
        if got {
            s += "\n\n== Árvore de views ==\n" + (tree.isEmpty ? "(vazia: a Activity não pôs nenhuma view)\n" : tree)
            s += "\n== Pilhas Java ==" + stacks
        } else {
            s += "\n\nA VM está ocupada há mais de 1,5 s (lock com a thread \(vm.threads.holderName ?? "?")): "
            s += "o app pode estar travado num laço. Toque em Atualizar para tentar de novo."
        }
        return s
    }

    // MARK: layout

    func setNeedsLayout() {
        guard !layoutScheduled, !laying else { return }
        layoutScheduled = true
        DispatchQueue.main.async { [weak self] in self?.layoutNow() }
    }

    func layoutNow() {
        layoutScheduled = false
        guard let top = stack.last else { return }
        let size = surface.bounds.size
        guard size.width > 0, let vm else { return }
        // App views may measure and lay out in Java: the pass holds the VM lock, and their requestLayout calls
        // during it do not schedule another pass.
        vm.threads.locked {
            laying = true
            defer { laying = false }
            top.window.dispatchAttach()   // the window's first traversal attaches its views (onAttachedToWindow)
            _ = top.window.measure(.exactly(size.width), .exactly(size.height))
            top.window.layout(CGRect(origin: .zero, size: size))
        }
        refreshLayoutBounds()
        if ProcessInfo.processInfo.environment["APKNATIVE_DUMP"] != nil { dumpTree(top.window) }
    }

    /// Redraws the layout-bounds overlay (or hides it when the option is off).
    func refreshLayoutBounds() {
        guard AndroidHost.showLayoutBounds, let root = stack.last?.window, crashView == nil else {
            boundsOverlay.rects = []; boundsOverlay.isHidden = true; return
        }
        var rects: [CGRect] = []
        func walk(_ v: AView) {
            guard v.visibility == 0, !v.ui.isHidden else { return }
            rects.append(v.ui.convert(v.ui.bounds, to: surface))
            for c in v.children { walk(c) }
        }
        walk(root)
        boundsOverlay.isHidden = false
        boundsOverlay.rects = rects
    }

    /// Debug: the view tree with frames (APKNATIVE_DUMP=1), printed when it changes.
    private var lastDump = ""
    private func dumpTree(_ root: AView) {
        let out = treeText(root)
        if out != lastDump { lastDump = out; print("[tree]\n" + out) }
    }

    private func treeText(_ root: AView) -> String {
        var out = ""
        func walk(_ v: AView, _ depth: Int) {
            let f = v.ui.frame
            let name = v.obj?.cls.javaName.split(separator: ".").last.map(String.init) ?? "\(v.kind)"
            var line = String(repeating: "  ", count: depth) + "\(name) [\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))]"
            if v.visibility != 0 { line += " vis=\(v.visibility)" }
            if v.id != -1 { line += String(format: " id=%08x", v.id) }
            if let t = v as? ATextView, !t.text.isEmpty { line += " \"\(t.text.prefix(40))\"" }
            if v.bgDrawable != nil { line += " bg=" + DrawableRender.describe(v.bgDrawable) + (v.bgTint.map { String(format: " bgTint#%08x", $0) } ?? "") }
            if let i = v as? AImage, i.drawable != nil { line += " src=" + DrawableRender.describe(i.drawable) }
            out += line + "\n"
            for c in v.children { walk(c, depth + 1) }
        }
        walk(root, 0)
        return out
    }

    // MARK: crash

    func crash(_ error: Error, during: String? = nil) {
        var title = "O app parou"
        var detail: String
        switch error {
        case let e as JavaException:
            let text = (try? vm?.threads.locked { try vm?.toJavaString(e.obj) }) ?? e.obj.cls.javaName
            detail = "Exceção Java não tratada: \(text ?? "")\(JavaStack.text(e.obj))"
            // the causes too (wrappers such as CoroutinesInternalError hide the real failure)
            var cause = e.obj.refField("cause"), depth = 0
            while let c = cause, c !== e.obj, depth < 5 {
                let ct = (try? vm?.threads.locked { try vm?.toJavaString(c) }) ?? c.cls.javaName
                detail += "\nCausada por: \(ct ?? "")\(JavaStack.text(c))"
                let next = c.refField("cause"); cause = next === c ? nil : next; depth += 1
            }
        case let f as VMFailure:
            title = "Faltou uma parte do Android"
            detail = f.description
        default:
            detail = "\(error)"
        }
        if let during { detail += "\n\n(durante \(during))" }
        vm?.trace("FALHA: \(detail)")
        let v = UIView(frame: view.bounds)
        v.backgroundColor = UIColor(white: 0, alpha: 0.55)
        let card = UIView()
        card.backgroundColor = .white
        card.layer.cornerRadius = 4
        let t = UILabel(); t.text = "\(apk.label): \(title)"; t.font = .systemFont(ofSize: 18, weight: .medium); t.numberOfLines = 0
        // the report scrolls inside the card, so the buttons stay on screen however long the stack trace is
        let d = UITextView(); d.text = detail; d.font = .monospacedSystemFont(ofSize: 12, weight: .regular); d.textColor = .darkGray
        d.isEditable = false; d.backgroundColor = .clear; d.textContainerInset = .zero; d.textContainer.lineFragmentPadding = 0
        let close = UIButton(type: .system); close.setTitle("FECHAR APP", for: .normal); close.tintColor = Theme.accent
        close.addAction(UIAction { [weak self] _ in self?.exit() }, for: .touchUpInside)
        let debug = UIButton(type: .system); debug.setTitle("DEBUG", for: .normal); debug.tintColor = Theme.accent
        debug.addAction(UIAction { [weak self] _ in self?.openDebugPanel() }, for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [close, debug]); buttons.spacing = 24
        let stackView = UIStackView(arrangedSubviews: [t, d, buttons]); stackView.axis = .vertical; stackView.spacing = 14; stackView.alignment = .fill
        buttons.alignment = .leading; buttons.distribution = .fill; buttons.addArrangedSubview(UIView())
        let fit = d.sizeThatFits(CGSize(width: view.bounds.width - 88, height: .greatestFiniteMagnitude)).height
        let natural = d.heightAnchor.constraint(equalToConstant: fit); natural.priority = .defaultHigh
        stackView.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stackView); card.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(card)
        NSLayoutConstraint.activate([
            card.centerYAnchor.constraint(equalTo: v.centerYAnchor), card.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 24),
            card.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -24),
            stackView.topAnchor.constraint(equalTo: card.topAnchor, constant: 20), stackView.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            stackView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20), stackView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            natural, d.heightAnchor.constraint(lessThanOrEqualTo: v.heightAnchor, multiplier: 0.6),
        ])
        crashView?.removeFromSuperview()
        crashView = v
        view.addSubview(v)
    }

    // MARK: toast

    func toast(_ text: String, long: Bool) {
        let l = PaddedLabel()
        l.text = text; l.textColor = .white; l.font = .systemFont(ofSize: 14); l.numberOfLines = 0; l.textAlignment = .center
        l.backgroundColor = UIColor(white: 0.2, alpha: 0.92); l.layer.cornerRadius = 18; l.clipsToBounds = true
        let size = l.sizeThatFits(CGSize(width: view.bounds.width - 64, height: 200))
        l.frame = CGRect(x: (view.bounds.width - size.width) / 2, y: view.bounds.height - view.safeAreaInsets.bottom - 90, width: size.width, height: size.height)
        view.addSubview(l)
        UIView.animate(withDuration: 0.3, delay: long ? 3.5 : 2.0, options: []) { l.alpha = 0 } completion: { _ in l.removeFromSuperview() }
    }
}

final class SurfaceView: UIView {
    weak var host: AndroidHost?
    override func layoutSubviews() { super.layoutSubviews(); host?.layoutNow() }

    // Touches inside a view that handles them in Java (Compose, RecyclerView, custom views, touch listeners) come
    // here instead of to UIKit's controls, and go down the window as MotionEvents.
    private var ids: [ObjectIdentifier: Int32] = [:]
    private var downTime: Int64 = 0
    override init(frame: CGRect) { super.init(frame: frame); isMultipleTouchEnabled = true }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if !ids.isEmpty { return self }   // a gesture in progress keeps every finger here
        guard let hit, let root = host?.topWindow else { return hit }
        // the deepest Android view under the point, then up its parents
        var v: AView? = root.deepest(at: convert(point, to: root.ui))
        while let x = v { if x.handlesTouchInJava { return self }; v = x.parent }
        return hit
    }
    private func send(_ touches: Set<UITouch>, _ phase: Int32) {
        guard let host, let root = host.topWindow else { return }
        let now = Int64(ProcessInfo.processInfo.systemUptime * 1000)
        for t in touches where ids[ObjectIdentifier(t)] == nil {   // new fingers
            let id = (0...9).first { n in !ids.values.contains(Int32(n)) }.map(Int32.init) ?? 0
            ids[ObjectIdentifier(t)] = id
        }
        let all = (event?.allTouches ?? touches).filter { ids[ObjectIdentifier($0)] != nil }
        let sorted = all.sorted { ids[ObjectIdentifier($0)]! < ids[ObjectIdentifier($1)]! }
        let ptrs = sorted.map { (id: ids[ObjectIdentifier($0)]!, p: $0.location(in: root.ui)) }
        func idx(_ t: UITouch) -> Int32 { Int32(sorted.firstIndex { $0 === t } ?? 0) }
        switch phase {
        case 0:   // began
            for t in touches {
                if ptrs.count == 1 || downTime == 0 { downTime = now; MotionEvents.deliver(host, root: root, action: 0, downTime: downTime, pointers: ptrs) }
                else { MotionEvents.deliver(host, root: root, action: 5 | idx(t) << 8, downTime: downTime, pointers: ptrs) }
            }
        case 2: MotionEvents.deliver(host, root: root, action: 2, downTime: downTime, pointers: ptrs)
        default:   // ended (1) / cancelled (3)
            for t in touches {
                let last = ids.count == 1
                let action: Int32 = phase == 3 ? 3 : last ? 1 : 6 | idx(t) << 8
                MotionEvents.deliver(host, root: root, action: action, downTime: downTime,
                                     pointers: ptrs.isEmpty ? [(id: Int32(0), p: t.location(in: root.ui))] : ptrs)
                ids[ObjectIdentifier(t)] = nil
            }
            if ids.isEmpty { downTime = 0 }
        }
    }
    private var event: UIEvent?
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { self.event = event; send(touches, 0) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { self.event = event; send(touches, 2) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { self.event = event; send(touches, 1) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { self.event = event; send(touches, 3) }
}

final class PaddedLabel: UILabel {
    let inset = UIEdgeInsets(top: 10, left: 18, bottom: 10, right: 18)
    override func drawText(in rect: CGRect) { super.drawText(in: rect.inset(by: inset)) }
    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let s = super.sizeThatFits(CGSize(width: size.width - inset.left - inset.right, height: size.height))
        return CGSize(width: s.width + inset.left + inset.right, height: s.height + inset.top + inset.bottom)
    }
}

/// Draws view bounds as Android's Show layout bounds does: a thin red frame and blue corner marks per view.
final class LayoutBoundsOverlay: UIView {
    var rects: [CGRect] = [] { didSet { setNeedsDisplay() } }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        isHidden = true
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ rect: CGRect) {
        guard let g = UIGraphicsGetCurrentContext() else { return }
        let px = 1 / max(1, window?.screen.scale ?? 2)
        g.setLineWidth(px)
        g.setStrokeColor(UIColor(red: 1, green: 0, blue: 0, alpha: 0.75).cgColor)
        for r in rects where r.width > 0 && r.height > 0 { g.stroke(r.insetBy(dx: px / 2, dy: px / 2)) }
        g.setStrokeColor(UIColor(red: 0, green: 0.3, blue: 1, alpha: 0.9).cgColor)
        g.setLineWidth(2 * px)
        for r in rects where r.width > 0 && r.height > 0 {
            let l = min(8, r.width / 2, r.height / 2)
            for (c, dx, dy) in [(CGPoint(x: r.minX, y: r.minY), 1.0, 1.0), (CGPoint(x: r.maxX, y: r.minY), -1.0, 1.0),
                                (CGPoint(x: r.minX, y: r.maxY), 1.0, -1.0), (CGPoint(x: r.maxX, y: r.maxY), -1.0, -1.0)] {
                g.move(to: CGPoint(x: c.x + dx * l, y: c.y)); g.addLine(to: c); g.addLine(to: CGPoint(x: c.x, y: c.y + dy * l))
            }
        }
        g.strokePath()
    }
}
