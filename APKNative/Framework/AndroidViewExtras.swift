import UIKit

/// More of android.view.View: geometry from the native layout, padding, keyed tags, ViewTreeObserver, animate(), and the
/// static helpers. Anything else an app calls on a View-family bridge falls back to `lenient` (by naming convention).
enum AndroidViewExtras {
    static let V = "Landroid/view/View;", O = "Ljava/lang/Object;", VTO = "Landroid/view/ViewTreeObserver;",
               VPA = "Landroid/view/ViewPropertyAnimator;", R = "Ljava/lang/Runnable;"

    static func view(_ v: Value) -> AView? { v.obj?.peer as? AView }

    static func register(_ fw: Framework) {
        observerAndAnimator(fw)
        guard let d = fw.definition(V) else { return }
        func f(_ x: CGFloat) -> Value { .f(Float(x)) }
        func i(_ x: CGFloat) -> Value { .i(Int32(x.rounded())) }
        d.m("getLeft()I") { _, a in i(view(a[0])?.ui.frame.minX ?? 0) }
        d.m("getTop()I") { _, a in i(view(a[0])?.ui.frame.minY ?? 0) }
        d.m("getRight()I") { _, a in i(view(a[0])?.ui.frame.maxX ?? 0) }
        d.m("getBottom()I") { _, a in i(view(a[0])?.ui.frame.maxY ?? 0) }
        d.m("getX()F") { _, a in f((view(a[0])?.ui.frame.minX ?? 0) + CGFloat(view(a[0])?.props["translationX"]?.float ?? 0)) }
        d.m("getY()F") { _, a in f((view(a[0])?.ui.frame.minY ?? 0) + CGFloat(view(a[0])?.props["translationY"]?.float ?? 0)) }
        d.m("getMeasuredWidth()I") { _, a in i(view(a[0])?.measured.width ?? 0) }
        d.m("getMeasuredHeight()I") { _, a in i(view(a[0])?.measured.height ?? 0) }
        d.m("getMeasuredWidthAndState()I") { _, a in i(view(a[0])?.measured.width ?? 0) }
        d.m("getMeasuredHeightAndState()I") { _, a in i(view(a[0])?.measured.height ?? 0) }
        d.m("getMeasuredState()I") { _, _ in .i(0) }
        d.m("getPaddingLeft()I") { _, a in i(view(a[0])?.padding.left ?? 0) }
        d.m("getPaddingStart()I") { _, a in i(view(a[0])?.padding.left ?? 0) }
        d.m("getPaddingTop()I") { _, a in i(view(a[0])?.padding.top ?? 0) }
        d.m("getPaddingRight()I") { _, a in i(view(a[0])?.padding.right ?? 0) }
        d.m("getPaddingEnd()I") { _, a in i(view(a[0])?.padding.right ?? 0) }
        d.m("getPaddingBottom()I") { _, a in i(view(a[0])?.padding.bottom ?? 0) }
        d.m("setPaddingRelative(IIII)V") { vm, a in
            try vm.callVirtual(a[0].obj!, "setPadding", "(IIII)V", Array(a[1...4])); return .void
        }
        d.m("getMinimumWidth()I") { _, a in i(view(a[0])?.minSize.width ?? 0) }
        d.m("getMinimumHeight()I") { _, a in i(view(a[0])?.minSize.height ?? 0) }
        d.m("getAlpha()F") { _, a in f(view(a[0])?.ui.alpha ?? 1) }
        d.m("getApplicationWindowToken()Landroid/os/IBinder;") { vm, a in try vm.callVirtual(a[0].obj!, "getWindowToken", "()Landroid/os/IBinder;") }
        d.m("isAttachedToWindow()Z") { _, a in .z(view(a[0])?.attached ?? false) }
        d.m("addOnAttachStateChangeListener(Landroid/view/View$OnAttachStateChangeListener;)V") { _, a in
            if let v = view(a[0]), let l = a[1].obj, !v.attachListeners.contains(where: { $0 === l }) { v.attachListeners.append(l) }
            return .void
        }
        d.m("removeOnAttachStateChangeListener(Landroid/view/View$OnAttachStateChangeListener;)V") { _, a in
            if let v = view(a[0]), let l = a[1].obj { v.attachListeners.removeAll { $0 === l } }
            return .void
        }
        d.m("getWindowToken()Landroid/os/IBinder;") { vm, a in
            guard view(a[0])?.attached == true else { return .null }
            if let t = vm.singletons["windowToken"] { return .ref(t) }
            let t = try vm.new("Lapknative/WindowToken;"); vm.singletons["windowToken"] = t; return .ref(t)
        }
        d.m("isShown()Z") { _, a in
            var v = view(a[0])
            while let x = v { if x.visibility != 0 { return .z(false) }; v = x.parent }
            return .z(true)
        }
        d.m("isLaidOut()Z") { _, a in .z((view(a[0])?.ui.bounds.width ?? 0) > 0) }
        d.m("getRootView()\(V)") { _, a in
            var v = view(a[0])
            while let p = v?.parent, p.obj != nil { v = p }
            return .ref(v?.obj ?? a[0].obj)
        }
        d.m("getResources()Landroid/content/res/Resources;") { vm, a in
            guard let c = view(a[0])?.context else { return .ref(try vm.new("Landroid/content/res/Resources;")) }
            return try vm.callVirtual(c, "getResources", "()Landroid/content/res/Resources;")
        }
        d.m("getHandler()Landroid/os/Handler;") { vm, _ in
            if let h = vm.singletons["mainHandler"] { return .ref(h) }
            let h = try vm.new("Landroid/os/Handler;"); vm.singletons["mainHandler"] = h; return .ref(h)
        }
        d.m("getViewTreeObserver()\(VTO)") { vm, a in
            if let o = view(a[0])?.props["viewTreeObserver"]?.obj { return .ref(o) }
            let o = try vm.new(VTO); view(a[0])?.props["viewTreeObserver"] = .ref(o); return .ref(o)
        }
        d.m("animate()\(VPA)") { vm, a in
            let o = try vm.new(VPA); o.setRef("view", a[0].obj); return .ref(o)
        }
        d.m("setTag(I\(O))V") { _, a in view(a[0])?.props["tag:\(a[1].int)"] = a[2]; return .void }
        d.m("getTag(I)\(O)") { _, a in view(a[0])?.props["tag:\(a[1].int)"] ?? .null }
        d.m("findViewWithTag(\(O))\(V)") { vm, a in
            func search(_ v: AView) throws -> AView? {
                if let t = v.tag, let want = a[1].obj, try vm.callVirtual(t, "equals", "(\(O))Z", [.ref(want)]).bool { return v }
                for c in v.children { if let r = try search(c) { return r } }
                return nil
            }
            guard let v = view(a[0]) else { return .null }
            return .ref(try search(v)?.obj)
        }
        d.m("requireViewById(I)\(V)") { vm, a in
            guard let r = view(a[0])?.findView(id: a[1].int)?.obj else {
                throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "ID does not reference a View inside this View")
            }
            return .ref(r)
        }
        d.m("postOnAnimation(\(R))V") { vm, a in AndroidFramework.schedule(vm, runnable: a[1].obj, delayMs: 0, handler: nil); return .void }
        d.m("postOnAnimationDelayed(\(R)J)V") { vm, a in
            AndroidFramework.schedule(vm, runnable: a[1].obj, delayMs: a[2].long, handler: nil); return .void
        }
        d.m("removeCallbacks(\(R))Z") { _, _ in .z(true) }
        d.m("postInvalidate()V") { _, a in view(a[0])?.changed(); return .void }
        d.m("postInvalidateOnAnimation()V") { _, a in view(a[0])?.changed(); return .void }
        d.m("forceLayout()V") { _, a in view(a[0])?.changed(); return .void }
        d.m("getDisplay()Landroid/view/Display;") { vm, a in
            guard let c = view(a[0])?.context else { return .null }
            return try vm.callVirtual(c, "getDisplay", "()Landroid/view/Display;")
        }
        d.m("getLocationOnScreen([I)V") { _, a in location(a); return .void }
        d.m("getLocationInWindow([I)V") { _, a in location(a); return .void }
        d.m("getLocationInSurface([I)V") { _, a in location(a); return .void }
        // static helpers (View.MeasureSpec math and ids)
        var nextId: Int32 = 1
        d.s("generateViewId()I") { _, _ in defer { nextId += 1 }; return .i(0x0100_0000 | nextId) }
        d.s("combineMeasuredStates(II)I") { _, a in .i(a[0].int | a[1].int) }
        d.s("resolveSize(II)I") { _, a in .i(resolve(a[0].int, a[1].int) & 0x00ff_ffff) }
        d.s("resolveSizeAndState(III)I") { _, a in .i(resolve(a[0].int, a[1].int)) }
        d.s("getDefaultSize(II)I") { _, a in
            let mode = a[1].int & Int32(bitPattern: 0xc000_0000), size = a[1].int & 0x3fff_ffff
            return .i(mode == 0 ? a[0].int : size)
        }
        d.s("inflate(Landroid/content/Context;ILandroid/view/ViewGroup;)\(V)") { vm, a in
            let inflater = try vm.callStatic(vm.cls("Landroid/view/LayoutInflater;"), "from",
                                             "(Landroid/content/Context;)Landroid/view/LayoutInflater;", [a[0]])
            return try vm.callVirtual(inflater.obj!, "inflate", "(ILandroid/view/ViewGroup;)\(V)", [a[1], a[2]])
        }
    }

    private static func location(_ a: [Value]) {
        guard let v = view(a[0]), let arr = a[1].obj as? JArray, arr.length >= 2 else { return }
        let p = v.ui.convert(CGPoint.zero, to: nil)
        arr.prims[0] = Int64(p.x.rounded()); arr.prims[1] = Int64(p.y.rounded())
    }

    /// View.resolveSizeAndState without the child state: the size a view takes under a MeasureSpec.
    private static func resolve(_ size: Int32, _ spec: Int32) -> Int32 {
        let mode = UInt32(bitPattern: spec) & 0xc000_0000, specSize = spec & 0x3fff_ffff
        switch mode {
        case 0x8000_0000: return size > specSize ? specSize | 0x0100_0000 : size   // AT_MOST (MEASURED_STATE_TOO_SMALL)
        case 0x4000_0000: return specSize                                            // EXACTLY
        default: return size
        }
    }

    static func observerAndAnimator(_ fw: Framework) {
        // ViewTreeObserver: listeners are kept; layout and draw passes of this renderer do not call them yet
        fw.define(VTO, O) { d in
            d.m("isAlive()Z") { _, _ in .z(true) }
            for kind in ["OnGlobalLayoutListener", "OnPreDrawListener", "OnScrollChangedListener", "OnDrawListener",
                         "OnWindowFocusChangeListener", "OnWindowAttachListener", "OnGlobalFocusChangeListener",
                         "OnTouchModeChangeListener"] {
                let L = "Landroid/view/ViewTreeObserver$\(kind);"
                d.noop("add\(kind)(\(L))V", "remove\(kind)(\(L))V")
            }
            d.noop("removeGlobalOnLayoutListener(Landroid/view/ViewTreeObserver$OnGlobalLayoutListener;)V",
                   "dispatchOnGlobalLayout()V")
            d.m("dispatchOnPreDraw()Z") { _, _ in .z(false) }
        }
        // ViewPropertyAnimator: applies end values at once and runs end actions on the main looper
        fw.define(VPA, O) { d in
            d.fields = [("view", V), ("endAction", R), ("listener", "Landroid/animation/Animator$AnimatorListener;")]
            func target(_ a: [Value]) -> AView? { view(.ref(a[0].obj?.ref("view"))) }
            for p in ["alpha", "translationX", "translationY", "translationZ", "scaleX", "scaleY", "rotation", "rotationX",
                      "rotationY", "x", "y", "z"] {
                d.m("\(p)(F)\(VPA)") { _, a in
                    if let v = target(a) { v.props[p] = .f(a[1].float); if p == "alpha" { v.ui.alpha = CGFloat(a[1].float) } }
                    return a[0]
                }
                d.m("\(p)By(F)\(VPA)") { _, a in a[0] }
            }
            for sig in ["setDuration(J)", "setStartDelay(J)", "setInterpolator(Landroid/animation/TimeInterpolator;)",
                        "setUpdateListener(Landroid/animation/ValueAnimator$AnimatorUpdateListener;)", "withLayer()",
                        "withStartAction(\(R))"] {
                d.m(sig + VPA) { _, a in a[0] }
            }
            d.m("withEndAction(\(R))\(VPA)") { _, a in a[0].obj!.setRef("endAction", a[1].obj); return a[0] }
            d.m("setListener(Landroid/animation/Animator$AnimatorListener;)\(VPA)") { _, a in a[0].obj!.setRef("listener", a[1].obj); return a[0] }
            d.m("getDuration()J") { _, _ in .j(300) }
            d.m("getStartDelay()J") { _, _ in .j(0) }
            d.m("start()V") { vm, a in
                if let r = a[0].obj!.ref("endAction") { AndroidFramework.schedule(vm, runnable: r, delayMs: 0, handler: nil) }
                return .void
            }
            d.noop("cancel()V")
        }
    }

    // MARK: convention fallback

    private static var reported = Set<String>()
    static let oneDefaults: Set<String> = ["alpha", "scaleX", "scaleY", "transitionAlpha"]
    static let trueDefaults: Set<String> = ["saveEnabled", "hapticFeedbackEnabled", "hardwareAccelerated", "importantForAccessibility",
                                            "saveFromParentEnabled", "soundEffectsEnabled", "alive"]

    /// A placeholder for a method a View-family bridge lacks: setters store the value, getters return it (or the
    /// platform default), callbacks and other calls do nothing. Logged once per method.
    static func lenient(_ cls: JClass, _ name: String, _ desc: String) -> NativeFn? {
        guard cls.isFramework || (VM.isPlatformName(cls.name) && cls.name.hasPrefix("Landroid/")), isView(cls) || isGraphics(cls) || lenientClasses.contains(cls.name) else { return nil }
        let ret = String(desc[desc.index(after: desc.lastIndex(of: ")")!)...])
        let params = JMethod.split(desc).0
        func prop(_ prefix: String) -> String {
            let rest = name.dropFirst(prefix.count)
            return rest.prefix(1).lowercased() + rest.dropFirst()
        }
        let key = cls.javaName + "." + name + desc
        func note() { if reported.insert(key).inserted { print("[vm] padrão para \(key) (sem efeito no renderer)") } }
        func zero(_ vm: VM) -> Value {
            switch ret { case "V": return .void; case "J": return .j(0); case "F": return .f(0); case "D": return .d(0)
                         case "I", "Z", "B", "S", "C": return .i(0)
                         case let r where r.hasPrefix("["):   // an empty array (compound drawables: left, top, right, bottom)
                             return (try? vm.newArray(r, name.hasPrefix("getCompoundDrawables") ? 4 : 0)).map { .ref($0) } ?? .null
                         default: return .null }
        }
        if name.hasPrefix("set"), ret == "V", params.count == 1 {
            let p = prop("set")
            return { _, a in note(); (a[0].obj?.peer as? PropBag)?.props[p] = a.count > 1 ? a[1] : .void; return .void }
        }
        for prefix in ["get", "is", "has", "can"] where name.hasPrefix(prefix) && params.isEmpty && ret != "V" {
            let p = prop(prefix)
            return { vm, a in
                note()
                if let v = (a[0].obj?.peer as? PropBag)?.props[p] { return v }
                if oneDefaults.contains(p) { return .f(1) }
                if trueDefaults.contains(p) { return .i(1) }
                return zero(vm)
            }
        }
        return { vm, _ in note(); return zero(vm) }
    }

    /// Further bridges (quiet system services) whose missing methods take these defaults.
    static var lenientClasses = Set<String>()

    private static func isGraphics(_ c: JClass) -> Bool {
        var k: JClass? = c
        while let x = k { if x.name == Graphics.D || x.name == Graphics.PAINT || x.name == Graphics.BITMAP || x.name == Graphics.CANVAS { return true }; k = x.superclass }
        return false
    }

    private static func isView(_ c: JClass) -> Bool {
        var k: JClass? = c
        while let x = k { if x.name == V { return true }; k = x.superclass }
        return false
    }
}

/// android.view.Choreographer: callbacks run on the main thread at the display's refresh (CADisplayLink), all those
/// due in one frame together, with that frame's vsync time and in Android's callback-type order (input, animation,
/// insets animation, traversal, commit). A callback posted while a frame runs waits for the next one. The link runs
/// only while something is pending.
enum Choreographer {
    static let C = "Landroid/view/Choreographer;", FC = "Landroid/view/Choreographer$FrameCallback;"

    final class Peer {
        struct Item { let id: Int; let type: Int32; let cb: JObject; let token: JObject?; let due: Int64; let frame: Bool }
        private var pending: [Item] = []
        /// Guards `pending`: the display link looks at it without the VM lock.
        private let lock = NSLock()
        func remove(where match: (Item) -> Bool) { lock.lock(); pending.removeAll(where: match); lock.unlock() }
        private var isEmpty: Bool { lock.lock(); defer { lock.unlock() }; return pending.isEmpty }
        var next = 0
        var frameTime: Int64 = 0
        /// Refresh interval measured from the display link (60 Hz until the first frame).
        var interval: Int64 = 16_666_667
        weak var host: AndroidHost?
        var link: CADisplayLink?
        var frames = 0, batched = 0

        /// Called with the VM lock held, from any thread.
        func add(_ item: Item, host: AndroidHost?) {
            lock.lock(); pending.append(item); lock.unlock()
            if self.host == nil { self.host = host }
            if Thread.isMainThread { wake() } else { DispatchQueue.main.async { self.wake() } }
        }
        private func wake() {
            if link == nil {
                let l = CADisplayLink(target: Ticker(self), selector: #selector(Ticker.tick(_:)))
                l.add(to: .main, forMode: .common)
                link = l
            }
            link?.isPaused = false
        }
        fileprivate func tick(_ l: CADisplayLink) {
            guard let host, host.vm != nil else { l.invalidate(); link = nil; return }
            if l.duration > 0 { interval = Int64(l.duration * 1e9) }
            let vsync = Int64(l.timestamp * 1e9)   // CACurrentMediaTime: the same clock as System.nanoTime here
            // only frames that have something due take the VM lock
            let limit = vsync + interval / 2
            lock.lock()
            let anyDue = pending.contains { $0.due <= limit }, none = pending.isEmpty
            lock.unlock()
            guard anyDue else {
                if none { l.isPaused = true }
                return
            }
            host.dispatch("Choreographer.doFrame") { vm in
                lock.lock()
                let due = pending.filter { $0.due <= limit }.sorted { ($0.type, $0.id) < ($1.type, $1.id) }
                pending.removeAll { $0.due <= limit }
                lock.unlock()
                frameTime = vsync
                frames += 1; batched += due.count
                for item in due {
                    if item.frame { try vm.callVirtual(item.cb, "doFrame", "(J)V", [.j(vsync)]) }
                    else { try vm.callVirtual(item.cb, "run", "()V") }
                }
            }
            if isEmpty { l.isPaused = true }
        }
    }
    /// The display link's target (it keeps its target strongly).
    private final class Ticker: NSObject {
        weak var peer: Peer?
        init(_ p: Peer) { peer = p }
        @objc func tick(_ l: CADisplayLink) { if let peer { peer.tick(l) } else { l.invalidate() } }
    }

    static func nanos() -> Int64 { Int64(DispatchTime.now().uptimeNanoseconds) }

    static func register(_ fw: Framework) {
        fw.define(C, "Ljava/lang/Object;") { d in
            d.peer = { Peer() }
            func p(_ v: Value) -> Peer { v.obj!.peer as! Peer }
            d.s("getInstance()\(C)") { vm, _ in
                if let o = vm.singletons["choreographer"] { return .ref(o) }
                let o = try vm.new(C); vm.singletons["choreographer"] = o; return .ref(o)
            }
            d.s("getMainThreadInstance()\(C)") { vm, _ in try vm.callStatic(try vm.cls(C), "getInstance", "()\(C)") }
            d.s("getFrameDelay()J") { vm, _ in
                let o = try vm.callStatic(try vm.cls(C), "getInstance", "()\(C)").obj
                return .j((o?.peer as? Peer).map { $0.interval / 1_000_000 } ?? 16)
            }
            func post(_ vm: VM, _ me: JObject, _ cb: JObject?, type: Int32, token: JObject? = nil, delay: Int64, frame: Bool) {
                guard let cb else { return }
                let peer = me.peer as! Peer
                let id = peer.next; peer.next += 1
                peer.add(.init(id: id, type: type, cb: cb, token: token, due: nanos() + max(0, delay) * 1_000_000, frame: frame),
                         host: vm.host)
            }
            // a frame callback is CALLBACK_ANIMATION (1), as in Choreographer.postFrameCallbackDelayed
            d.m("postFrameCallback(\(FC))V") { vm, a in post(vm, a[0].obj!, a[1].obj, type: 1, delay: 0, frame: true); return .void }
            d.m("postFrameCallbackDelayed(\(FC)J)V") { vm, a in post(vm, a[0].obj!, a[1].obj, type: 1, delay: a[2].long, frame: true); return .void }
            d.m("removeFrameCallback(\(FC))V") { _, a in p(a[0]).remove { $0.frame && $0.cb === a[1].obj }; return .void }
            d.m("postCallback(ILjava/lang/Runnable;Ljava/lang/Object;)V") { vm, a in
                post(vm, a[0].obj!, a[2].obj, type: a[1].int, token: a[3].obj, delay: 0, frame: false); return .void
            }
            d.m("postCallbackDelayed(ILjava/lang/Runnable;Ljava/lang/Object;J)V") { vm, a in
                post(vm, a[0].obj!, a[2].obj, type: a[1].int, token: a[3].obj, delay: a[4].long, frame: false); return .void
            }
            d.m("removeCallbacks(ILjava/lang/Runnable;Ljava/lang/Object;)V") { _, a in
                p(a[0]).remove { $0.type == a[1].int && (a[2].obj == nil || $0.cb === a[2].obj) && (a[3].obj == nil || $0.token === a[3].obj) }
                return .void
            }
            d.m("getFrameTime()J") { _, a in .j((p(a[0]).frameTime == 0 ? nanos() : p(a[0]).frameTime) / 1_000_000) }
            d.m("getFrameTimeNanos()J") { _, a in .j(p(a[0]).frameTime == 0 ? nanos() : p(a[0]).frameTime) }
            d.m("getFrameIntervalNanos()J") { _, a in .j(p(a[0]).interval) }
        }
        fw.interface(FC, "doFrame(J)V")
    }
}

/// android.view.ViewConfiguration with AOSP's default values (config.xml) at this device's density of 1.
enum ViewConfigurationBridge {
    static func register(_ fw: Framework) {
        let VC = "Landroid/view/ViewConfiguration;"
        fw.define(VC, "Ljava/lang/Object;") { d in
            d.s("get(Landroid/content/Context;)\(VC)") { vm, _ in
                if let o = vm.singletons["viewConfiguration"] { return .ref(o) }
                let o = try vm.new(VC); vm.singletons["viewConfiguration"] = o; return .ref(o)
            }
            d.noop("<init>()V")
            let ints: [(String, Int32)] = [
                ("getScaledTouchSlop", 8), ("getScaledPagingTouchSlop", 16), ("getScaledDoubleTapSlop", 100), ("getScaledWindowTouchSlop", 16),
                ("getScaledMinimumFlingVelocity", 50), ("getScaledMaximumFlingVelocity", 8000), ("getScaledOverscrollDistance", 0),
                ("getScaledOverflingDistance", 6), ("getScaledScrollBarSize", 4), ("getScaledFadingEdgeLength", 12), ("getScaledHoverSlop", 4),
                ("getScaledEdgeSlop", 12), ("getScaledMinimumScalingSpan", 27), ("getScaledMinScrollbarTouchTarget", 48),
                ("getScaledAmbiguousGestureMultiplier", 2), ("getScaledHandwritingSlop", 2), ("getScaledHandwritingGestureLineMargin", 16)]
            for (name, v) in ints { d.m("\(name)()I") { _, _ in .i(v) } }
            d.m("getScaledMaximumDrawingCacheSize()I") { _, _ in .i(4 * 1080 * 1920) }
            d.m("getScaledVerticalScrollFactor()F") { _, _ in .f(64) }
            d.m("getScaledHorizontalScrollFactor()F") { _, _ in .f(64) }
            d.m("getScaledMinimumFlingVelocity(III)I") { _, _ in .i(50) }
            d.m("getScaledMaximumFlingVelocity(III)I") { _, _ in .i(8000) }
            d.m("hasPermanentMenuKey()Z") { _, _ in .z(false) }
            d.m("shouldShowMenuShortcutsWhenKeyboardPresent()Z") { _, _ in .z(false) }
            d.m("isFadingMarqueeEnabled()Z") { _, _ in .z(false) }
            let statics: [(String, Int32)] = [
                ("getTapTimeout", 100), ("getLongPressTimeout", 400), ("getDoubleTapTimeout", 300), ("getDoubleTapMinTime", 40),
                ("getJumpTapTimeout", 500), ("getPressedStateDuration", 64), ("getKeyRepeatTimeout", 400), ("getKeyRepeatDelay", 50),
                ("getScrollBarFadeDuration", 250), ("getScrollDefaultDelay", 300), ("getTouchSlop", 8), ("getMaximumFlingVelocity", 4000),
                ("getMinimumFlingVelocity", 50), ("getEdgeSlop", 12), ("getFadingEdgeLength", 12), ("getScrollBarSize", 4),
                ("getWindowTouchSlop", 16), ("getDoubleTapSlop", 100), ("getMultiPressTimeout", 300), ("getHoverTapTimeout", 150),
                ("getHoverTapSlop", 20), ("getSendRecurringAccessibilityEventsInterval", 100), ("getMaximumDrawingCacheSize", 1_536_000)]
            for (name, v) in statics { d.s("\(name)()I") { _, _ in .i(v) } }
            d.s("getZoomControlsTimeout()J") { _, _ in .j(3000) }
            d.s("getGlobalActionKeyTimeout()J") { _, _ in .j(500) }
            d.s("getDefaultActionModeHideDuration()J") { _, _ in .j(2000) }
            d.s("getScrollFriction()F") { _, _ in .f(0.015) }
            d.s("getAmbiguousGestureMultiplier()F") { _, _ in .f(2) }
        }
    }
}

/// android.view.GestureDetector and ScaleGestureDetector, with their listener interfaces (framework.dex has none).
/// Touches reach views as clicks from the host, not as MotionEvents, so the detectors keep their listeners and
/// report no gesture: onTouchEvent answers false and a scale is never in progress.
enum Gestures {
    static func register(_ fw: Framework) {
        let V = "Landroid/view/", O = "Ljava/lang/Object;", ME = "Landroid/view/MotionEvent;"
        let G = V + "GestureDetector", S = V + "ScaleGestureDetector"
        fw.interface(G + "$OnGestureListener;", "onDown(\(ME))Z", "onShowPress(\(ME))V", "onSingleTapUp(\(ME))Z",
                     "onScroll(\(ME)\(ME)FF)Z", "onLongPress(\(ME))V", "onFling(\(ME)\(ME)FF)Z")
        fw.interface(G + "$OnDoubleTapListener;", "onSingleTapConfirmed(\(ME))Z", "onDoubleTap(\(ME))Z", "onDoubleTapEvent(\(ME))Z")
        fw.interface(G + "$OnContextClickListener;", "onContextClick(\(ME))Z")
        fw.define(G + "$SimpleOnGestureListener;", O, interfaces: [G + "$OnGestureListener;", G + "$OnDoubleTapListener;", G + "$OnContextClickListener;"]) { d in
            d.m("<init>()V") { _, _ in .void }
            d.noop("onDown(\(ME))Z", "onShowPress(\(ME))V", "onSingleTapUp(\(ME))Z", "onScroll(\(ME)\(ME)FF)Z", "onLongPress(\(ME))V",
                   "onFling(\(ME)\(ME)FF)Z", "onSingleTapConfirmed(\(ME))Z", "onDoubleTap(\(ME))Z", "onDoubleTapEvent(\(ME))Z",
                   "onContextClick(\(ME))Z")
        }
        fw.define(G + ";", O) { d in
            d.fields = [("listener", O)]
            let L = G + "$OnGestureListener;", C = "Landroid/content/Context;", H = "Landroid/os/Handler;"
            for (sig, at) in [("(\(L))V", 1), ("(\(L)\(H))V", 1), ("(\(C)\(L))V", 2), ("(\(C)\(L)\(H))V", 2), ("(\(C)\(L)\(H)Z)V", 2)] {
                d.m("<init>" + sig) { _, a in a[0].obj?.setRef("listener", a[at].obj); return .void }
            }
            d.noop("onTouchEvent(\(ME))Z", "onGenericMotionEvent(\(ME))Z", "setIsLongpressEnabled(Z)V", "isLongpressEnabled()Z",
                   "setOnDoubleTapListener(\(G)$OnDoubleTapListener;)V", "setContextClickListener(\(G)$OnContextClickListener;)V")
        }
        fw.interface(S + "$OnScaleGestureListener;", "onScale(\(S);)Z", "onScaleBegin(\(S);)Z", "onScaleEnd(\(S);)V")
        fw.define(S + "$SimpleOnScaleGestureListener;", O, interfaces: [S + "$OnScaleGestureListener;"]) { d in
            d.m("<init>()V") { _, _ in .void }
            d.m("onScaleBegin(\(S);)Z") { _, _ in .z(true) }
            d.noop("onScale(\(S);)Z", "onScaleEnd(\(S);)V")
        }
        fw.define(S + ";", O) { d in
            for sig in ["(Landroid/content/Context;\(S)$OnScaleGestureListener;)V", "(Landroid/content/Context;\(S)$OnScaleGestureListener;Landroid/os/Handler;)V"] {
                d.m("<init>" + sig) { _, _ in .void }
            }
            d.m("getScaleFactor()F") { _, _ in .f(1) }
            d.noop("onTouchEvent(\(ME))Z", "isInProgress()Z", "getFocusX()F", "getFocusY()F", "getCurrentSpan()F", "getPreviousSpan()F",
                   "getTimeDelta()J", "getEventTime()J", "setQuickScaleEnabled(Z)V", "isQuickScaleEnabled()Z",
                   "setStylusScaleEnabled(Z)V", "isStylusScaleEnabled()Z")
        }
    }
}

/// android.view.ViewStub: the boot DEX's copy reaches into View's private fields, so this bridge stands in. It keeps
/// android:layout and android:inflatedId from its XML and, on inflate() or when made visible, inflates that layout and
/// puts it in its own place in the parent (same index and layout params), as the platform does.
enum ViewStubs {
    static func register(_ fw: Framework) {
        let V = "Landroid/view/View;", VS = "Landroid/view/ViewStub;", CTX = "Landroid/content/Context;",
            ATTRS = "Landroid/util/AttributeSet;", LP = "Landroid/view/ViewGroup$LayoutParams;", LIS = "Landroid/view/ViewStub$OnInflateListener;"
        fw.interface(LIS, "onInflate(\(VS)\(V))V")
        fw.define(VS, V) { d in
            d.peer = { AView(kind: .view) }
            func view(_ v: Value) -> AView? { v.obj?.peer as? AView }
            let attach: NativeFn = { vm, a in
                guard let v = view(a[0]) else { return .void }
                v.obj = a[0].obj; v.host = vm.host; v.context = a[1].obj
                v.setVisibility(8)   // GONE until inflated
                if a.count > 2, let el = a[2].obj?.peer as? XMLElement {
                    for at in el.attributes where at.namespace == nil || at.namespace == XMLElement.androidNS {
                        if at.name == "layout" { v.props["layoutResource"] = .i(Int32(bitPattern: at.value.data)) }
                        if at.name == "inflatedId" { v.props["inflatedId"] = .i(Int32(bitPattern: at.value.data)) }
                    }
                }
                return .void
            }
            d.m("<init>(\(CTX))V", attach)
            d.m("<init>(\(CTX)I)V") { vm, a in _ = try attach(vm, [a[0], a[1]]); view(a[0])?.props["layoutResource"] = a[2]; return .void }
            d.m("<init>(\(CTX)\(ATTRS))V", attach)
            d.m("<init>(\(CTX)\(ATTRS)I)V", attach)
            d.m("<init>(\(CTX)\(ATTRS)II)V", attach)
            d.m("getLayoutResource()I") { _, a in view(a[0])?.props["layoutResource"] ?? .i(0) }
            d.m("setLayoutResource(I)V") { _, a in view(a[0])?.props["layoutResource"] = a[1]; return .void }
            d.m("getInflatedId()I") { _, a in view(a[0])?.props["inflatedId"] ?? .i(-1) }
            d.m("setInflatedId(I)V") { _, a in view(a[0])?.props["inflatedId"] = a[1]; return .void }
            d.m("setOnInflateListener(\(LIS))V") { _, a in view(a[0])?.props["onInflate"] = a[1]; return .void }
            d.m("setLayoutInflater(Landroid/view/LayoutInflater;)V") { _, _ in .void }
            d.m("getLayoutInflater()Landroid/view/LayoutInflater;") { _, _ in .null }
            func inflate(_ vm: VM, _ stub: JObject) throws -> JObject {
                guard let v = stub.peer as? AView else { throw VMFailure(message: "ViewStub sem peer") }
                if let done = v.props["inflated"]?.obj { return done }
                guard let parent = v.parent?.obj else {
                    throw try vm.javaException("Ljava/lang/IllegalStateException;", "ViewStub must have a non-null ViewGroup viewParent")
                }
                let res = v.props["layoutResource"]?.int ?? 0
                guard res != 0, let ctx = v.context,
                      let made = try LayoutInflaterBridge.inflate(vm, res, context: ctx, parent: parent.peer as? AGroup, attach: false) else {
                    throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "ViewStub must have a valid layoutResource")
                }
                let id = v.props["inflatedId"]?.int ?? -1
                if id != -1 { _ = try vm.callVirtual(made, "setId", "(I)V", [.i(id)]) }
                let index = try vm.callVirtual(parent, "indexOfChild", "(\(V))I", [.ref(stub)])
                let lp = try vm.callVirtual(stub, "getLayoutParams", "()\(LP)")
                _ = try vm.callVirtual(parent, "removeView", "(\(V))V", [.ref(stub)])
                if lp.obj != nil { _ = try vm.callVirtual(parent, "addView", "(\(V)I\(LP))V", [.ref(made), index, lp]) }
                else { _ = try vm.callVirtual(parent, "addView", "(\(V)I)V", [.ref(made), index]) }
                v.props["inflated"] = .ref(made)
                if let l = v.props["onInflate"]?.obj { _ = try vm.callVirtual(l, "onInflate", "(\(VS)\(V))V", [.ref(stub), .ref(made)]) }
                return made
            }
            d.m("inflate()\(V)") { vm, a in .ref(try inflate(vm, a[0].obj!)) }
            d.m("setVisibility(I)V") { vm, a in
                guard let v = view(a[0]) else { return .void }
                if let done = v.props["inflated"]?.obj { _ = try vm.callVirtual(done, "setVisibility", "(I)V", [a[1]]) }
                else if a[1].int == 0 || a[1].int == 4 { let made = try inflate(vm, a[0].obj!); _ = try vm.callVirtual(made, "setVisibility", "(I)V", [a[1]]) }
                return .void
            }
        }
    }
}

/// The measure/layout API apps call when their own Views and ViewGroups do layout in Java (ConstraintLayout,
/// RecyclerView): View.measure/layout/setMeasuredDimension, View.MeasureSpec, ViewGroup's child-measure helpers, and
/// LayoutParams read from XML. super.onMeasure/onLayout run the renderer's own layout for that view.
enum JavaLayout {
    static func register(_ fw: Framework) {
        let V = "Landroid/view/View;", VG = "Landroid/view/ViewGroup;", LP = "Landroid/view/ViewGroup$LayoutParams;",
            MLP = "Landroid/view/ViewGroup$MarginLayoutParams;", CTX = "Landroid/content/Context;", ATTRS = "Landroid/util/AttributeSet;"
        func view(_ v: Value) -> AView? { v.obj?.peer as? AView }
        fw.define("Landroid/view/View$MeasureSpec;", "Ljava/lang/Object;") { d in
            d.statics = [("UNSPECIFIED", "I"), ("EXACTLY", "I"), ("AT_MOST", "I")]
            d.staticInit = { _, c in c.staticPrims[0] = 0; c.staticPrims[1] = 1 << 30; c.staticPrims[2] = Int64(Int32(bitPattern: 2 << 30)) }
            d.s("makeMeasureSpec(II)I") { _, a in .i((a[0].int & 0x3fff_ffff) | (a[1].int & Int32(bitPattern: 0xc000_0000))) }
            d.s("makeSafeMeasureSpec(II)I") { _, a in .i(a[1].int == 0 ? 0 : (a[0].int & 0x3fff_ffff) | (a[1].int & Int32(bitPattern: 0xc000_0000))) }
            d.s("getMode(I)I") { _, a in .i(a[0].int & Int32(bitPattern: 0xc000_0000)) }
            d.s("getSize(I)I") { _, a in .i(a[0].int & 0x3fff_ffff) }
            d.s("toString(I)Ljava/lang/String;") { vm, a in vm.jstr("MeasureSpec: \(Spec(measureSpec: a[0].int))") }
        }
        if let d = fw.definition(V) {
            d.m("measure(II)V") { _, a in _ = view(a[0])?.measure(Spec(measureSpec: a[1].int), Spec(measureSpec: a[2].int)); return .void }
            d.m("onMeasure(II)V") { _, a in _ = view(a[0])?.nativeMeasure(Spec(measureSpec: a[1].int), Spec(measureSpec: a[2].int)); return .void }
            d.m("setMeasuredDimension(II)V") { _, a in
                view(a[0])?.measured = CGSize(width: CGFloat(a[1].int & 0x00ff_ffff), height: CGFloat(a[2].int & 0x00ff_ffff)); return .void
            }
            d.m("layout(IIII)V") { _, a in
                view(a[0])?.layout(CGRect(x: CGFloat(a[1].int), y: CGFloat(a[2].int), width: CGFloat(a[3].int - a[1].int), height: CGFloat(a[4].int - a[2].int)))
                return .void
            }
            d.m("onLayout(ZIIII)V") { _, a in
                guard let v = view(a[0]) else { return .void }
                v.layoutContent(CGRect(origin: .zero, size: v.ui.frame.size).inset(by: v.padding)); return .void
            }
            d.noop("onSizeChanged(IIII)V", "isInLayout()Z")
            d.m("isLayoutRequested()Z") { _, a in .z(view(a[0])?.layoutRequested ?? false) }
            d.m("forceLayout()V") { _, a in view(a[0])?.layoutRequested = true; return .void }
            d.m("getSuggestedMinimumWidth()I") { _, a in .i(Int32(view(a[0])?.minSize.width ?? 0)) }
            d.m("getSuggestedMinimumHeight()I") { _, a in .i(Int32(view(a[0])?.minSize.height ?? 0)) }
            d.m("getWidth()I") { _, a in .i(Int32((view(a[0])?.ui.frame.width ?? 0).rounded())) }
            d.m("getHeight()I") { _, a in .i(Int32((view(a[0])?.ui.frame.height ?? 0).rounded())) }
        }
        if let d = fw.definition(V) {
            let D = "Landroid/graphics/drawable/Drawable;"
            d.m("setBackground(\(D))V") { _, a in view(a[0])?.bgDrawable = a[1].obj; return .void }
            d.m("setBackgroundDrawable(\(D))V") { _, a in view(a[0])?.bgDrawable = a[1].obj; return .void }
            d.m("getBackground()\(D)") { _, a in .ref(view(a[0])?.bgDrawable) }
            d.m("setBackgroundResource(I)V") { vm, a in
                guard let v = view(a[0]) else { return .void }
                v.bgDrawable = a[1].int == 0 ? nil : try Drawables.resource(vm, a[1].int, view: v).obj; return .void
            }
            d.m("setBackgroundTintList(Landroid/content/res/ColorStateList;)V") { vm, a in
                view(a[0])?.bgTint = try a[1].obj.map { try vm.callVirtual($0, "getDefaultColor", "()I").int }; return .void
            }
        }
        if let d = fw.definition(VG) {
            d.s("getChildMeasureSpec(III)I") { _, a in .i(childSpec(a[0].int, a[1].int, a[2].int)) }
            func measureChild(_ a: [Value], _ child: AView, usedW: Int32, usedH: Int32, margins: Bool) {
                guard let p = view(a[0]) else { return }
                let lp = child.effectiveParams ?? LayoutParams()
                let m = margins ? lp.margins : .zero
                let w = childSpec(a[2].int, Int32(p.padding.left + p.padding.right + m.left + m.right) + usedW, lp.width)
                let h = childSpec(a[margins ? 4 : 3].int, Int32(p.padding.top + p.padding.bottom + m.top + m.bottom) + usedH, lp.height)
                _ = child.measure(Spec(measureSpec: w), Spec(measureSpec: h))
            }
            d.m("measureChild(\(V)II)V") { _, a in
                if let c = view(a[1]) { measureChild(a, c, usedW: 0, usedH: 0, margins: false) }; return .void
            }
            d.m("measureChildWithMargins(\(V)IIII)V") { _, a in
                if let c = view(a[1]) { measureChild(a, c, usedW: a[3].int, usedH: a[5].int, margins: true) }; return .void
            }
            d.m("measureChildren(II)V") { _, a in
                guard let p = view(a[0]) else { return .void }
                for c in p.children where !c.isGone { measureChild([a[0], .ref(c.obj), a[1], a[2]], c, usedW: 0, usedH: 0, margins: false) }
                return .void
            }
            d.m("generateLayoutParams(\(ATTRS))\(LP)") { vm, a in
                let o = try vm.new(MLP); try initFromXML(vm, o, a[1]); return .ref(o)
            }
            d.m("generateLayoutParams(\(LP))\(LP)") { vm, a in
                let o = try vm.new(MLP); try copy(vm, o, a[1].obj); return .ref(o)
            }
            d.m("generateDefaultLayoutParams()\(LP)") { vm, _ in
                let o = try vm.new(MLP); o.setInt("width", -2); o.setInt("height", -2); return .ref(o)
            }
            d.m("checkLayoutParams(\(LP))Z") { _, a in .z(a[1].obj != nil) }
        }
        // LayoutParams built from a child's XML attributes or copied from another
        if let d = fw.definition(LP) {
            d.m("<init>(\(CTX)\(ATTRS))V") { vm, a in try initFromXML(vm, a[0].obj!, a[2]); return .void }
            d.m("<init>(\(LP))V") { vm, a in try copy(vm, a[0].obj!, a[1].obj); return .void }
            d.m("<init>()V") { _, _ in .void }
            d.m("resolveLayoutDirection(I)V") { _, _ in .void }
        }
        if let d = fw.definition(MLP) {
            d.fields += [("startMargin", "I"), ("endMargin", "I")]
            d.m("<init>(\(CTX)\(ATTRS))V") { vm, a in try initFromXML(vm, a[0].obj!, a[2]); return .void }
            d.m("<init>(\(LP))V") { vm, a in try copy(vm, a[0].obj!, a[1].obj); return .void }
            d.m("<init>(\(MLP))V") { vm, a in try copy(vm, a[0].obj!, a[1].obj); return .void }
            d.m("getMarginStart()I") { _, a in .i(a[0].obj!.int("leftMargin")) }
            d.m("getMarginEnd()I") { _, a in .i(a[0].obj!.int("rightMargin")) }
            d.m("setMarginStart(I)V") { _, a in a[0].obj!.setInt("leftMargin", a[1].int); a[0].obj!.setInt("startMargin", a[1].int); return .void }
            d.m("setMarginEnd(I)V") { _, a in a[0].obj!.setInt("rightMargin", a[1].int); a[0].obj!.setInt("endMargin", a[1].int); return .void }
            d.m("isMarginRelative()Z") { _, _ in .z(false) }
            d.m("getLayoutDirection()I") { _, _ in .i(0) }
            d.noop("setLayoutDirection(I)V", "resolveLayoutDirection(I)V")
        }
    }

    /// ViewGroup.getChildMeasureSpec.
    static func childSpec(_ spec: Int32, _ padding: Int32, _ dim: Int32) -> Int32 {
        let size = max(0, (spec & 0x3fff_ffff) - padding)
        let EX = Int32(1 << 30), AM = Int32(bitPattern: 2 << 30)
        if dim >= 0 { return EX | dim }
        switch UInt32(bitPattern: spec) >> 30 {
        case 1: return dim == LayoutParams.MATCH ? EX | size : AM | size
        case 2: return AM | size
        default: return 0
        }
    }

    static func initFromXML(_ vm: VM, _ o: JObject, _ attrs: Value) throws {
        let tmp = AView(kind: .view)
        if let el = attrs.obj?.peer as? XMLElement { LayoutInflaterBridge.apply(vm, el, to: tmp, quiet: true) }
        let lp = tmp.lp ?? LayoutParams()
        o.setInt("width", lp.width); o.setInt("height", lp.height)
        if o.cls.instanceField("leftMargin") != nil {
            o.setInt("leftMargin", Int32(lp.margins.left)); o.setInt("topMargin", Int32(lp.margins.top))
            o.setInt("rightMargin", Int32(lp.margins.right)); o.setInt("bottomMargin", Int32(lp.margins.bottom))
        }
    }

    static func copy(_ vm: VM, _ o: JObject, _ from: JObject?) throws {
        guard let f = from else { return }
        o.setInt("width", f.int("width")); o.setInt("height", f.int("height"))
        if o.cls.instanceField("leftMargin") != nil, f.cls.instanceField("leftMargin") != nil {
            for n in ["leftMargin", "topMargin", "rightMargin", "bottomMargin"] { o.setInt(n, f.int(n)) }
        }
    }
}
