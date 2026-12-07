import UIKit

/// The native half of android.view.MotionEvent (the boot DEX class keeps a handle into `events`), and the
/// touch dispatch of Android's View/ViewGroup for the renderer's views (see AView.dispatchTouch).
enum MotionEvents {
    static let ME = "Landroid/view/MotionEvent;", PC = "Landroid/view/MotionEvent$PointerCoords;",
               PP = "Landroid/view/MotionEvent$PointerProperties;"

    struct Sample { var timeNanos: Int64; var coords: [[Int32: Float]] }   // per pointer: axis -> value
    final class Event {
        var deviceId: Int32 = 0, source: Int32 = 0x1002, displayId: Int32 = 0, action: Int32 = 0, actionButton: Int32 = 0
        var flags: Int32 = 0, edgeFlags: Int32 = 0, metaState: Int32 = 0, buttonState: Int32 = 0, classification: Int32 = 0
        var xOffset: Float = 0, yOffset: Float = 0, xPrecision: Float = 1, yPrecision: Float = 1
        var downTimeNanos: Int64 = 0
        var pointers: [(id: Int32, tool: Int32)] = []
        var samples: [Sample] = []
        var id: Int32 = 0
        func copy() -> Event {
            let e = Event()
            e.deviceId = deviceId; e.source = source; e.displayId = displayId; e.action = action; e.actionButton = actionButton
            e.flags = flags; e.edgeFlags = edgeFlags; e.metaState = metaState; e.buttonState = buttonState; e.classification = classification
            e.xOffset = xOffset; e.yOffset = yOffset; e.xPrecision = xPrecision; e.yPrecision = yPrecision
            e.downTimeNanos = downTimeNanos; e.pointers = pointers; e.samples = samples; e.id = id
            return e
        }
    }
    static var events = [Int64: Event]()
    static var next: Int64 = 1
    static var nextId: Int32 = 1
    static let HISTORY_CURRENT = Int32.min

    static func float(_ o: JObject, _ f: String) -> Float {
        guard let fd = o.cls.instanceField(f) else { return 0 }
        return Float(bitPattern: UInt32(truncatingIfNeeded: o.prims[fd.slot]))
    }
    static func coords(_ o: JObject) -> [Int32: Float] {
        var c: [Int32: Float] = [0: float(o, "x"), 1: float(o, "y"), 2: float(o, "pressure"), 3: float(o, "size"),
                                 4: float(o, "touchMajor"), 5: float(o, "touchMinor"), 6: float(o, "toolMajor"),
                                 7: float(o, "toolMinor"), 8: float(o, "orientation")]
        // extra axes (scroll, relative...) live in mPackedAxisBits / mPackedAxisValues
        if let bf = o.cls.instanceField("mPackedAxisBits"), let vf = o.cls.instanceField("mPackedAxisValues"),
           let vals = o.refs[vf.slot] as? JArray {
            var bits = UInt64(bitPattern: o.prims[bf.slot]), k = 0
            while bits != 0, k < vals.prims.count {
                let axis = Int32(bits.trailingZeroBitCount)
                c[axis] = Float(bitPattern: UInt32(truncatingIfNeeded: vals.prims[k])); bits &= bits - 1; k += 1
            }
        }
        return c
    }

    static func register(_ fw: Framework) {
        _ = fw.overlay(ME) { d in
            func e(_ v: Value) -> Event? { events[v.long] }
            func sample(_ x: Event, _ h: Int32) -> Sample? {
                if h == HISTORY_CURRENT { return x.samples.last }
                return h >= 0 && Int(h) < x.samples.count ? x.samples[Int(h)] : nil
            }
            d.s("nativeInitialize(JIIIIIIIIIFFFFJJI[\(PP)[\(PC))J") { _, a in
                var ptr = a[0].long
                if events[ptr] == nil { next += 1; ptr = next }
                let x = Event()
                x.deviceId = a[1].int; x.source = a[2].int; x.displayId = a[3].int; x.action = a[4].int; x.flags = a[5].int
                x.edgeFlags = a[6].int; x.metaState = a[7].int; x.buttonState = a[8].int; x.classification = a[9].int
                x.xOffset = a[10].float; x.yOffset = a[11].float; x.xPrecision = a[12].float; x.yPrecision = a[13].float
                x.downTimeNanos = a[14].long
                let n = Int(a[16].int)
                let props = (a[17].obj as? JArray)?.refs ?? [], cs = (a[18].obj as? JArray)?.refs ?? []
                for i in 0..<n {
                    let p = i < props.count ? props[i] : nil
                    let id = p.flatMap { o in o.cls.instanceField("id").map { Int32(truncatingIfNeeded: o.prims[$0.slot]) } } ?? Int32(i)
                    let tool = p.flatMap { o in o.cls.instanceField("toolType").map { Int32(truncatingIfNeeded: o.prims[$0.slot]) } } ?? 1
                    x.pointers.append((id, tool))
                }
                x.samples = [Sample(timeNanos: a[15].long, coords: (0..<n).map { i in i < cs.count && cs[i] != nil ? coords(cs[i]!) : [:] })]
                nextId += 1; x.id = nextId
                events[ptr] = x
                return .j(ptr)
            }
            d.s("nativeDispose(J)V") { _, a in events[a[0].long] = nil; return .void }
            d.s("nativeCopy(JJZ)J") { _, a in
                guard let src = events[a[1].long] else { return a[0] }
                var ptr = a[0].long
                if events[ptr] == nil { next += 1; ptr = next }
                let c = src.copy()
                if !a[2].bool, let last = c.samples.last { c.samples = [last] }
                events[ptr] = c
                return .j(ptr)
            }
            d.s("nativeAddBatch(JJ[\(PC)I)V") { _, a in
                guard let x = e(a[0]) else { return .void }
                let cs = (a[2].obj as? JArray)?.refs ?? []
                x.samples.append(Sample(timeNanos: a[1].long, coords: cs.map { $0.map(coords) ?? [:] }))
                x.metaState |= a[3].int
                return .void
            }
            d.s("nativeGetAxisValue(JIII)F") { _, a in
                guard let x = e(a[0]), let s = sample(x, a[3].int), Int(a[2].int) < s.coords.count, a[2].int >= 0 else { return .f(0) }
                let v = s.coords[Int(a[2].int)][a[1].int] ?? 0
                return .f(a[1].int == 0 ? v + x.xOffset : a[1].int == 1 ? v + x.yOffset : v)
            }
            d.s("nativeGetRawAxisValue(JIII)F") { _, a in
                guard let x = e(a[0]), let s = sample(x, a[3].int), Int(a[2].int) < s.coords.count, a[2].int >= 0 else { return .f(0) }
                return .f(s.coords[Int(a[2].int)][a[1].int] ?? 0)
            }
            d.s("nativeGetPointerCoords(JIILandroid/view/MotionEvent$PointerCoords;)V") { _, a in
                guard let x = e(a[0]), let s = sample(x, a[2].int), Int(a[1].int) < s.coords.count, a[1].int >= 0, let out = a[3].obj else { return .void }
                let c = s.coords[Int(a[1].int)]
                func set(_ f: String, _ v: Float) { AndroidConfig.setFloat(out, f, v) }
                set("x", (c[0] ?? 0) + x.xOffset); set("y", (c[1] ?? 0) + x.yOffset); set("pressure", c[2] ?? 0); set("size", c[3] ?? 0)
                set("touchMajor", c[4] ?? 0); set("touchMinor", c[5] ?? 0); set("toolMajor", c[6] ?? 0); set("toolMinor", c[7] ?? 0)
                set("orientation", c[8] ?? 0)
                return .void
            }
            d.s("nativeGetPointerProperties(JILandroid/view/MotionEvent$PointerProperties;)V") { _, a in
                guard let x = e(a[0]), Int(a[1].int) < x.pointers.count, a[1].int >= 0, let out = a[2].obj else { return .void }
                out.setInt("id", x.pointers[Int(a[1].int)].id); out.setInt("toolType", x.pointers[Int(a[1].int)].tool)
                return .void
            }
            d.s("nativeGetPointerCount(J)I") { _, a in .i(Int32(e(a[0])?.pointers.count ?? 0)) }
            d.s("nativeGetPointerId(JI)I") { _, a in
                guard let x = e(a[0]), Int(a[1].int) < x.pointers.count, a[1].int >= 0 else { return .i(-1) }
                return .i(x.pointers[Int(a[1].int)].id)
            }
            d.s("nativeGetToolType(JI)I") { _, a in
                guard let x = e(a[0]), Int(a[1].int) < x.pointers.count, a[1].int >= 0 else { return .i(0) }
                return .i(x.pointers[Int(a[1].int)].tool)
            }
            d.s("nativeFindPointerIndex(JI)I") { _, a in .i(Int32(e(a[0])?.pointers.firstIndex { $0.id == a[1].int } ?? -1)) }
            d.s("nativeGetHistorySize(J)I") { _, a in .i(Int32(max(0, (e(a[0])?.samples.count ?? 1) - 1))) }
            d.s("nativeGetEventTimeNanos(JI)J") { _, a in .j(e(a[0]).flatMap { sample($0, a[1].int)?.timeNanos } ?? 0) }
            d.s("nativeGetDownTimeNanos(J)J") { _, a in .j(e(a[0])?.downTimeNanos ?? 0) }
            d.s("nativeSetDownTimeNanos(JJ)V") { _, a in e(a[0])?.downTimeNanos = a[1].long; return .void }
            let ints: [(String, ReferenceWritableKeyPath<Event, Int32>)] = [
                ("DeviceId", \.deviceId), ("Source", \.source), ("DisplayId", \.displayId), ("Action", \.action),
                ("ActionButton", \.actionButton), ("Flags", \.flags), ("EdgeFlags", \.edgeFlags), ("MetaState", \.metaState),
                ("ButtonState", \.buttonState), ("Classification", \.classification), ("Id", \.id)]
            for (name, kp) in ints {
                d.s("nativeGet\(name)(J)I") { _, a in .i(e(a[0])?[keyPath: kp] ?? 0) }
                d.s("nativeSet\(name)(JI)V") { _, a in e(a[0])?[keyPath: kp] = a[1].int; return .void }
            }
            d.s("nativeSetSource(JI)I") { _, a in e(a[0])?.source = a[1].int; return .i(a[1].int) }
            d.s("nativeGetSurfaceRotation(J)I") { _, _ in .i(0) }
            d.s("nativeGetXOffset(J)F") { _, a in .f(e(a[0])?.xOffset ?? 0) }
            d.s("nativeGetYOffset(J)F") { _, a in .f(e(a[0])?.yOffset ?? 0) }
            d.s("nativeGetXPrecision(J)F") { _, a in .f(e(a[0])?.xPrecision ?? 1) }
            d.s("nativeGetYPrecision(J)F") { _, a in .f(e(a[0])?.yPrecision ?? 1) }
            d.s("nativeGetXCursorPosition(J)F") { _, a in .f(e(a[0]).flatMap { x in x.samples.last?.coords.first?[0].map { $0 + x.xOffset } } ?? 0) }
            d.s("nativeGetYCursorPosition(J)F") { _, a in .f(e(a[0]).flatMap { x in x.samples.last?.coords.first?[1].map { $0 + x.yOffset } } ?? 0) }
            d.s("nativeSetCursorPosition(JFF)V") { _, _ in .void }
            d.s("nativeIsTouchEvent(J)Z") { _, a in
                guard let x = e(a[0]) else { return .z(false) }
                let m = x.action & 0xff
                return .z(x.source & 0x2 != 0 && ![7, 8, 9, 10].contains(m))   // not hover / scroll
            }
            d.s("nativeOffsetLocation(JFF)V") { _, a in
                guard let x = e(a[0]) else { return .void }
                x.xOffset += a[1].float; x.yOffset += a[2].float; return .void
            }
            d.s("nativeScale(JF)V") { _, a in
                guard let x = e(a[0]) else { return .void }
                let k = a[1].float
                x.xOffset *= k; x.yOffset *= k
                for i in x.samples.indices { for p in x.samples[i].coords.indices {
                    for ax: Int32 in [0, 1, 3, 4, 5, 6, 7] { if let v = x.samples[i].coords[p][ax] { x.samples[i].coords[p][ax] = v * k } }
                } }
                return .void
            }
            let transform: NativeFn = { _, a in
                guard let x = e(a[0]), let mo = a[1].obj, let f = mo.cls.instanceField("native_instance") else { return .void }
                let m = MatrixNatives.store[Int64(mo.prims[f.slot])] ?? MatrixNatives.identity
                for i in x.samples.indices { for p in x.samples[i].coords.indices {
                    let cx = (x.samples[i].coords[p][0] ?? 0) + x.xOffset, cy = (x.samples[i].coords[p][1] ?? 0) + x.yOffset
                    let (nx, ny) = MatrixNatives.map(m, cx, cy)
                    x.samples[i].coords[p][0] = nx; x.samples[i].coords[p][1] = ny
                } }
                x.xOffset = 0; x.yOffset = 0
                return .void
            }
            d.s("nativeTransform(JLandroid/graphics/Matrix;)V", transform)
            d.s("nativeApplyTransform(JLandroid/graphics/Matrix;)V", transform)
            d.s("nativeAxisToString(I)Ljava/lang/String;") { vm, a in vm.jstr("AXIS_\(a[0].int)") }
            d.s("nativeAxisFromString(Ljava/lang/String;)I") { _, _ in .i(-1) }
            d.s("nativeWriteToParcel(JLandroid/os/Parcel;)V") { _, _ in .void }
            d.s("nativeReadFromParcel(JLandroid/os/Parcel;)J") { _, a in a[0] }
        }
    }

    /// View / ViewGroup touch methods: super.dispatchTouchEvent / onTouchEvent come back to the platform's dispatch.
    static func registerViews(_ fw: Framework) {
        guard let v = fw.definition("Landroid/view/View;"), let g = fw.definition("Landroid/view/ViewGroup;") else { return }
        func view(_ x: Value) -> AView? { x.obj?.peer as? AView }
        v.m("dispatchTouchEvent(\(ME))Z") { vm, a in
            guard let x = view(a[0]), let ev = a[1].obj else { return .z(false) }
            return .z(try x.platformDispatchTouch(vm, ev))
        }
        g.m("dispatchTouchEvent(\(ME))Z") { vm, a in
            guard let x = view(a[0]), let ev = a[1].obj else { return .z(false) }
            return .z(try x.platformDispatchTouch(vm, ev))
        }
        v.m("onTouchEvent(\(ME))Z") { vm, a in
            guard let x = view(a[0]), let ev = a[1].obj else { return .z(false) }
            return .z(x.platformOnTouch(vm, ev))
        }
        g.m("onInterceptTouchEvent(\(ME))Z") { _, _ in .z(false) }
        g.m("requestDisallowInterceptTouchEvent(Z)V") { _, a in
            var p = view(a[0])
            while let x = p { (x as? AGroup)?.disallowIntercept = a[1].bool; p = x.parent }
            return .void
        }
        v.m("setOnTouchListener(Landroid/view/View$OnTouchListener;)V") { _, a in view(a[0])?.touchListener = a[1].obj; return .void }
        v.m("setOnLongClickListener(Landroid/view/View$OnLongClickListener;)V") { _, a in view(a[0])?.longClickListener = a[1].obj; return .void }
        v.m("setClickable(Z)V") { _, a in view(a[0])?.props["clickable"] = a[1]; return .void }
        v.m("isClickable()Z") { _, a in .z(view(a[0])?.isTouchClickable ?? false) }
        v.m("onGenericMotionEvent(\(ME))Z") { _, _ in .z(false) }
        v.m("dispatchGenericMotionEvent(\(ME))Z") { _, _ in .z(false) }
        v.m("isInTouchMode()Z") { _, _ in .z(true) }
        fw.interface("Landroid/view/View$OnTouchListener;", "onTouch(Landroid/view/View;\(ME))Z")
    }

    /// A touch from UIKit, delivered to the top window as Android would: DOWN, MOVEs, UP (and POINTER_* for more fingers).
    static func deliver(_ host: AndroidHost, root: AView, action: Int32, downTime: Int64, pointers: [(id: Int32, p: CGPoint)]) {
        guard let vm = host.vm else { return }
        vm.threads.locked {
            do {
                let ev = try make(vm, action: action, downTime: downTime, pointers: pointers)
                _ = try root.dispatchTouch(vm, ev)
                _ = try? vm.callVirtual(ev, "recycle", "()V")
            } catch { host.crash(error, during: "dispatchTouchEvent") }
        }
    }

    // MARK: building events from UIKit touches

    /// A MotionEvent (Java object) for the given pointers, in window coordinates.
    static func make(_ vm: VM, action: Int32, downTime: Int64, pointers: [(id: Int32, p: CGPoint)]) throws -> JObject {
        let props = try vm.newArray("[\(PP)", pointers.count), cs = try vm.newArray("[\(PC)", pointers.count)
        for (i, ptr) in pointers.enumerated() {
            let pp = try vm.new(PP); _ = try vm.callVirtual(pp, "<init>", "()V")
            pp.setInt("id", ptr.id); pp.setInt("toolType", 1)   // TOOL_TYPE_FINGER
            let pc = try vm.new(PC); _ = try vm.callVirtual(pc, "<init>", "()V")
            AndroidConfig.setFloat(pc, "x", Float(ptr.p.x)); AndroidConfig.setFloat(pc, "y", Float(ptr.p.y))
            AndroidConfig.setFloat(pc, "pressure", 1); AndroidConfig.setFloat(pc, "size", 0.1)
            AndroidConfig.setFloat(pc, "touchMajor", 20); AndroidConfig.setFloat(pc, "touchMinor", 20)
            props.refs[i] = pp; cs.refs[i] = pc
        }
        let now = Int64(ProcessInfo.processInfo.systemUptime * 1000)
        let c = try vm.cls(ME); try vm.ensureInit(c)
        return try vm.callStatic(c, "obtain", "(JJII[\(PP)[\(PC)IIFFIIII)\(ME)",
                                 [.j(downTime), .j(now), .i(action), .i(Int32(pointers.count)), .ref(props), .ref(cs),
                                  .i(0), .i(0), .f(1), .f(1), .i(0), .i(0), .i(0x1002), .i(0)]).obj!   // SOURCE_TOUCHSCREEN
    }
    static func actionMasked(_ vm: VM, _ ev: JObject) -> Int32 {
        (try? vm.callVirtual(ev, "getActionMasked", "()I").int) ?? 0
    }
    static func offset(_ vm: VM, _ ev: JObject, _ dx: CGFloat, _ dy: CGFloat) {
        _ = try? vm.callVirtual(ev, "offsetLocation", "(FF)V", [.f(Float(dx)), .f(Float(dy))])
    }
    static func point(_ vm: VM, _ ev: JObject) -> CGPoint {
        let x = (try? vm.callVirtual(ev, "getX", "()F").float) ?? 0, y = (try? vm.callVirtual(ev, "getY", "()F").float) ?? 0
        return CGPoint(x: CGFloat(x), y: CGFloat(y))
    }
}

// MARK: - View / ViewGroup touch dispatch

extension AView {
    /// Whether this view handles touches in Java (its own dispatch, intercept or onTouchEvent, or a touch listener):
    /// a touch on it, or inside it, goes through MotionEvent dispatch instead of UIKit's controls.
    var handlesTouchInJava: Bool {
        javaDispatchTouch != nil || javaOnTouchEvent != nil || javaOnIntercept != nil || touchListener != nil
    }

    /// View.dispatchTouchEvent: the app's override, else the platform's (ViewGroup: intercept, children, then itself).
    func dispatchTouch(_ vm: VM, _ ev: JObject) throws -> Bool {
        if let m = javaDispatchTouch, let o = obj { return try vm.invoke(m, [.ref(o), .ref(ev)]).bool }
        return try platformDispatchTouch(vm, ev)
    }

    func platformDispatchTouch(_ vm: VM, _ ev: JObject) throws -> Bool {
        guard visibility == 0 else { return false }
        let action = MotionEvents.actionMasked(vm, ev)
        guard let g = self as? AGroup else { return try handleTouch(vm, ev) }
        if action == 0 { g.touchTarget = nil; g.disallowIntercept = false }
        var intercepted = false
        if action == 0 || g.touchTarget != nil {
            if !g.disallowIntercept { intercepted = try onInterceptTouch(vm, ev) }
        } else { intercepted = true }
        let scroll = g.contentScroll
        var newTarget = false
        if !intercepted, action == 0 || action == 5 {   // DOWN / POINTER_DOWN: find the child under the touch
            let p = MotionEvents.point(vm, ev)
            for c in g.children.reversed() where c.visibility == 0 {
                let f = c.ui.frame.offsetBy(dx: -scroll.x, dy: -scroll.y)
                guard f.contains(p) else { continue }
                MotionEvents.offset(vm, ev, -f.minX, -f.minY)
                let took = try c.dispatchTouch(vm, ev)
                MotionEvents.offset(vm, ev, f.minX, f.minY)
                if took { g.touchTarget = c; newTarget = true; break }
            }
        }
        var handled = false
        if let t = g.touchTarget {
            let f = t.ui.frame.offsetBy(dx: -scroll.x, dy: -scroll.y)
            if intercepted {   // the parent takes over: the child sees CANCEL
                _ = try? vm.callVirtual(ev, "setAction", "(I)V", [.i(3)])
                MotionEvents.offset(vm, ev, -f.minX, -f.minY); _ = try t.dispatchTouch(vm, ev); MotionEvents.offset(vm, ev, f.minX, f.minY)
                _ = try? vm.callVirtual(ev, "setAction", "(I)V", [.i(action)])
                g.touchTarget = nil
                handled = true
            } else if newTarget {
                handled = true
            } else {
                MotionEvents.offset(vm, ev, -f.minX, -f.minY); handled = try t.dispatchTouch(vm, ev); MotionEvents.offset(vm, ev, f.minX, f.minY)
            }
        } else {
            handled = try handleTouch(vm, ev)
        }
        if action == 1 || action == 3 { g.touchTarget = nil; g.disallowIntercept = false }
        return handled
    }

    func onInterceptTouch(_ vm: VM, _ ev: JObject) throws -> Bool {
        guard let m = javaOnIntercept, let o = obj else { return false }
        return try vm.invoke(m, [.ref(o), .ref(ev)]).bool
    }

    /// The touch listener, then onTouchEvent (the app's, else the platform's: a click on ACTION_UP inside).
    func handleTouch(_ vm: VM, _ ev: JObject) throws -> Bool {
        guard let o = obj else { return false }
        if let l = touchListener, try vm.callVirtual(l, "onTouch", "(Landroid/view/View;Landroid/view/MotionEvent;)Z", [.ref(o), .ref(ev)]).bool {
            return true
        }
        if let m = javaOnTouchEvent { return try vm.invoke(m, [.ref(o), .ref(ev)]).bool }
        return platformOnTouch(vm, ev)
    }

    func platformOnTouch(_ vm: VM, _ ev: JObject) -> Bool {
        guard isTouchClickable else { return false }
        let action = MotionEvents.actionMasked(vm, ev)
        switch action {
        case 0: pressedDown = true; setPressedLook(true)
        case 1:
            let p = MotionEvents.point(vm, ev)
            if pressedDown, CGRect(origin: .zero, size: ui.bounds.size).insetBy(dx: -8, dy: -8).contains(p) {
                setPressedLook(false); pressedDown = false
                DispatchQueue.main.async { [weak self] in self?.performClick() }   // after the event, as View.post(PerformClick)
            }
            setPressedLook(false); pressedDown = false
        case 3: pressedDown = false; setPressedLook(false)
        default: break
        }
        return true
    }
    func setPressedLook(_ on: Bool) { ui.alpha = on ? 0.6 : 1 }
}
