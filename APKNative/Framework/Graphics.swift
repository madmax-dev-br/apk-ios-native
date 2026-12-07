import UIKit

/// A peer that keeps the values of setters a bridge does not model (see AndroidViewExtras.lenient).
protocol PropBag: AnyObject { var props: [String: Value] { get set } }
extension AView: PropBag {}

/// What a framework drawable is, as this runtime keeps it. The AOSP drawable classes need the native graphics stack
/// (Paint, Path, Bitmap, the VectorDrawable tree), which framework.dex does not ship, so the platform drawables are
/// bridges over this model, with the platform class names apps check (AppCompat requires a real VectorDrawable).
final class DrawableModel: PropBag {
    enum Kind { case color, vector, bitmap, shape, stateList, layer, inset, ripple, animatedVector }
    let kind: Kind
    var color: Int32 = 0                    // color, shape fill, ripple color
    var strokeColor: Int32 = 0, strokeWidth: Float = 0
    var radius: Float = 0, shape: Int32 = 0
    var width: Int32 = -1, height: Int32 = -1
    var alpha: Int32 = 255
    var tint: Int32?
    var image: UIImage?
    var vector: VectorImage?
    var bitmap: JObject?
    var paint: JObject?
    var children: [JObject?] = []           // layers, states, inset/animated child
    var states: [[Int32]] = []
    var ids: [Int32] = []
    var insets: [[Int32]] = []
    var props: [String: Value] = [:]
    init(_ k: Kind) { kind = k }
}

final class PaintModel: PropBag {
    var color: Int32 = Int32(bitPattern: 0xff00_0000)
    var flags: Int32 = 0
    var textSize: Float = 12
    var strokeWidth: Float = 0
    var props: [String: Value] = [:]
    func copy(from p: PaintModel) { color = p.color; flags = p.flags; textSize = p.textSize; strokeWidth = p.strokeWidth; props = p.props }
}

enum Graphics {
    static let D = "Landroid/graphics/drawable/Drawable;", CSL = "Landroid/content/res/ColorStateList;",
               PAINT = "Landroid/graphics/Paint;", BITMAP = "Landroid/graphics/Bitmap;", RES = "Landroid/content/res/Resources;",
               S = "Ljava/lang/String;", CS = "Ljava/lang/CharSequence;", O = "Ljava/lang/Object;"
    static let COLOR = "Landroid/graphics/drawable/ColorDrawable;", VECTOR = "Landroid/graphics/drawable/VectorDrawable;",
               BITMAPD = "Landroid/graphics/drawable/BitmapDrawable;", GRADIENT = "Landroid/graphics/drawable/GradientDrawable;",
               STATES = "Landroid/graphics/drawable/StateListDrawable;", LAYER = "Landroid/graphics/drawable/LayerDrawable;",
               INSET = "Landroid/graphics/drawable/InsetDrawable;", RIPPLE = "Landroid/graphics/drawable/RippleDrawable;",
               AVD = "Landroid/graphics/drawable/AnimatedVectorDrawable;", ASL = "Landroid/graphics/drawable/AnimatedStateListDrawable;"

    static func model(_ v: Value) -> DrawableModel? { v.obj?.peer as? DrawableModel }
    static func paint(_ v: Value) -> PaintModel? { v.obj?.peer as? PaintModel }

    static func register(_ fw: Framework) {
        drawables(fw)
        paintAndBitmap(fw)
        Canvas2D.register(fw)
        icon(fw)
        typeface(fw)
        fw.enumeration("Landroid/graphics/Bitmap$Config;", ["ALPHA_8", "RGB_565", "ARGB_4444", "ARGB_8888", "RGBA_F16", "HARDWARE", "RGBA_1010102"])
        fw.enumeration("Landroid/graphics/Bitmap$CompressFormat;", ["JPEG", "PNG", "WEBP", "WEBP_LOSSY", "WEBP_LOSSLESS"])
        fw.enumeration("Landroid/widget/ImageView$ScaleType;", ["MATRIX", "FIT_XY", "FIT_START", "FIT_CENTER", "FIT_END", "CENTER", "CENTER_CROP", "CENTER_INSIDE"])
        fw.enumeration("Landroid/graphics/Shader$TileMode;", ["CLAMP", "REPEAT", "MIRROR", "DECAL"])
        // Shaders are accepted and ignored (Paint keeps drawing with its plain color).
        let shader = "Landroid/graphics/Shader;"
        fw.define(shader) { d in
            d.peer = { ShaderModel() }
            d.m("<init>()V") { _, _ in .void }
            d.m("setLocalMatrix(Landroid/graphics/Matrix;)V") { _, a in
                (a[0].obj?.peer as? ShaderModel)?.matrix = a[1].obj.map { Canvas2D.matrix(.ref($0)) }; return .void
            }
        }
        AndroidViewExtras.lenientClasses.insert(shader)
        for s in ["BitmapShader", "LinearGradient", "RadialGradient", "SweepGradient", "ComposeShader", "RuntimeShader"] {
            let n = "Landroid/graphics/\(s);"
            fw.define(n, shader) { d in gradients(s, d) }
            AndroidViewExtras.lenientClasses.insert(n)
        }
    }

    /// A gradient shader as CoreGraphics draws it (bitmap / compose / runtime shaders keep kind "none": plain color).
    final class ShaderModel: PropBag {
        var props: [String: Value] = [:]
        var kind = "none"             // linear, radial, sweep
        var points: [CGFloat] = []    // linear: x0 y0 x1 y1; radial / sweep: cx cy (r)
        var colors: [UIColor] = []
        var stops: [CGFloat]?
        var matrix: CGAffineTransform?
        var gradient: CGGradient? {
            guard colors.count >= 2 else { return nil }
            var locs = stops ?? (0..<colors.count).map { CGFloat($0) / CGFloat(colors.count - 1) }
            if locs.count != colors.count { locs = (0..<colors.count).map { CGFloat($0) / CGFloat(colors.count - 1) } }
            return CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors.map(\.cgColor) as CFArray, locations: locs)
        }
    }

    private static func gradients(_ kind: String, _ d: Framework.Def) {
        func sm(_ v: Value) -> ShaderModel? { v.obj?.peer as? ShaderModel }
        func ints(_ v: Value) -> [UIColor] { (v.obj as? JArray)?.prims.map { Canvas2D.color(Int32(truncatingIfNeeded: $0)) } ?? [] }
        func longs(_ v: Value) -> [UIColor] { (v.obj as? JArray)?.prims.map { colorLong($0) } ?? [] }
        func floats(_ v: Value) -> [CGFloat]? {
            (v.obj as? JArray)?.prims.map { CGFloat(Float(bitPattern: UInt32(truncatingIfNeeded: $0))) }
        }
        func f(_ v: Value) -> CGFloat { CGFloat(v.float) }
        let TM = "Landroid/graphics/Shader$TileMode;"
        switch kind {
        case "LinearGradient":
            d.m("<init>(FFFF[I[F\(TM))V") { _, a in
                if let m = sm(a[0]) { m.kind = "linear"; m.points = [f(a[1]), f(a[2]), f(a[3]), f(a[4])]; m.colors = ints(a[5]); m.stops = floats(a[6]) }
                return .void
            }
            d.m("<init>(FFFF[J[F\(TM))V") { _, a in
                if let m = sm(a[0]) { m.kind = "linear"; m.points = [f(a[1]), f(a[2]), f(a[3]), f(a[4])]; m.colors = longs(a[5]); m.stops = floats(a[6]) }
                return .void
            }
            d.m("<init>(FFFFII\(TM))V") { _, a in
                if let m = sm(a[0]) { m.kind = "linear"; m.points = [f(a[1]), f(a[2]), f(a[3]), f(a[4])]
                    m.colors = [Canvas2D.color(a[5].int), Canvas2D.color(a[6].int)] }
                return .void
            }
            d.m("<init>(FFFFJJ\(TM))V") { _, a in
                if let m = sm(a[0]) { m.kind = "linear"; m.points = [f(a[1]), f(a[2]), f(a[3]), f(a[4])]; m.colors = [colorLong(a[5].long), colorLong(a[6].long)] }
                return .void
            }
        case "RadialGradient":
            d.m("<init>(FFF[I[F\(TM))V") { _, a in
                if let m = sm(a[0]) { m.kind = "radial"; m.points = [f(a[1]), f(a[2]), f(a[3])]; m.colors = ints(a[4]); m.stops = floats(a[5]) }
                return .void
            }
            d.m("<init>(FFF[J[F\(TM))V") { _, a in
                if let m = sm(a[0]) { m.kind = "radial"; m.points = [f(a[1]), f(a[2]), f(a[3])]; m.colors = longs(a[4]); m.stops = floats(a[5]) }
                return .void
            }
            d.m("<init>(FFFII\(TM))V") { _, a in
                if let m = sm(a[0]) { m.kind = "radial"; m.points = [f(a[1]), f(a[2]), f(a[3])]; m.colors = [Canvas2D.color(a[4].int), Canvas2D.color(a[5].int)] }
                return .void
            }
        case "SweepGradient":
            d.m("<init>(FF[I[F)V") { _, a in
                if let m = sm(a[0]) { m.kind = "sweep"; m.points = [f(a[1]), f(a[2])]; m.colors = ints(a[3]); m.stops = floats(a[4]) }
                return .void
            }
            d.m("<init>(FFII)V") { _, a in
                if let m = sm(a[0]) { m.kind = "sweep"; m.points = [f(a[1]), f(a[2])]; m.colors = [Canvas2D.color(a[3].int), Canvas2D.color(a[4].int)] }
                return .void
            }
        default: break
        }
    }

    /// A ColorLong in sRGB (low 6 bits 0): ARGB in the high 32 bits.
    static func colorLong(_ v: Int64) -> UIColor {
        if v & 0x3f == 0 { return Canvas2D.color(Int32(truncatingIfNeeded: v >> 32)) }
        // other spaces: half-float RGBA components (R 16 bits at 48, G at 32, B at 16, A 10 bits at 6)
        func half(_ h: UInt16) -> CGFloat { CGFloat(Float(Float16(bitPattern: h))) }
        let r = half(UInt16(truncatingIfNeeded: v >> 48)), g = half(UInt16(truncatingIfNeeded: v >> 32)), b = half(UInt16(truncatingIfNeeded: v >> 16))
        let a = CGFloat((v >> 6) & 0x3ff) / 1023
        return UIColor(red: r, green: g, blue: b, alpha: a)
    }

    // MARK: drawables

    /// Runs Drawable's own constructor (bounds, state set, visibility) for a bridged subclass.
    static func superInit(_ vm: VM, _ o: Value) throws {
        if let m = try vm.cls(D).findMethod("<init>()V") { _ = try vm.invoke(m, [o]) }
    }

    private static func base(_ d: Framework.Def, _ kind: DrawableModel.Kind) {
        d.peer = { DrawableModel(kind) }
        d.m("<init>()V") { vm, a in try superInit(vm, a[0]); return .void }
        d.m("draw(Landroid/graphics/Canvas;)V") { _, _ in .void }
        d.m("setAlpha(I)V") { _, a in model(a[0])?.alpha = a[1].int; return .void }
        d.m("getAlpha()I") { _, a in .i(model(a[0])?.alpha ?? 255) }
        // a color filter (PorterDuff/BlendMode, as AppCompat's background tint applies) draws as a tint in its color
        d.m("setColorFilter(Landroid/graphics/ColorFilter;)V") { _, a in
            guard let m = model(a[0]) else { return .void }
            m.props["colorFilter"] = a[1]
            if let f = a[1].obj, f.cls.instanceField("mColor") != nil { m.tint = f.int("mColor") } else if a[1].obj == nil { m.tint = nil }
            return .void
        }
        d.m("setColorFilter(ILandroid/graphics/PorterDuff$Mode;)V") { _, a in model(a[0])?.tint = a[1].int; return .void }
        d.m("clearColorFilter()V") { _, a in model(a[0])?.tint = nil; return .void }
        d.m("getColorFilter()Landroid/graphics/ColorFilter;") { _, a in model(a[0])?.props["colorFilter"] ?? .null }
        d.m("getOpacity()I") { _, a in
            guard let m = model(a[0]) else { return .i(-3) }
            return .i(m.kind == .color && UInt32(bitPattern: m.color) >> 24 == 0xff && m.alpha == 255 ? -1 : -3)
        }
        d.m("getIntrinsicWidth()I") { _, a in .i(model(a[0])?.width ?? -1) }
        d.m("getIntrinsicHeight()I") { _, a in .i(model(a[0])?.height ?? -1) }
        d.m("mutate()\(D)") { _, a in a[0] }
        d.m("getConstantState()Landroid/graphics/drawable/Drawable$ConstantState;") { _, _ in .null }
        d.m("setTint(I)V") { _, a in model(a[0])?.tint = a[1].int; return .void }
        d.m("setTintList(\(CSL))V") { vm, a in
            model(a[0])?.tint = try a[1].obj.map { try vm.callVirtual($0, "getDefaultColor", "()I").int }
            return .void
        }
        d.m("setTintMode(Landroid/graphics/PorterDuff$Mode;)V") { _, _ in .void }
        d.m("setTintBlendMode(Landroid/graphics/BlendMode;)V") { _, _ in .void }
        d.m("toString()\(S)") { vm, a in vm.jstr("\(a[0].obj!.cls.javaName)@\(String(UInt(bitPattern: ObjectIdentifier(a[0].obj!).hashValue), radix: 16))") }
    }

    private static func container(_ d: Framework.Def) {
        d.m("getNumberOfLayers()I") { _, a in .i(Int32(model(a[0])?.children.count ?? 0)) }
        d.m("getDrawable(I)\(D)") { _, a in
            guard let m = model(a[0]), a[1].int >= 0, Int(a[1].int) < m.children.count else { return .null }
            return .ref(m.children[Int(a[1].int)])
        }
        d.m("findDrawableByLayerId(I)\(D)") { _, a in
            guard let m = model(a[0]), let i = m.ids.firstIndex(of: a[1].int), i < m.children.count else { return .null }
            return .ref(m.children[i])
        }
        d.m("findIndexByLayerId(I)I") { _, a in .i(Int32(model(a[0])?.ids.firstIndex(of: a[1].int) ?? -1)) }
        d.m("setId(II)V") { _, a in
            guard let m = model(a[0]), a[1].int >= 0 else { return .void }
            while m.ids.count <= Int(a[1].int) { m.ids.append(-1) }
            m.ids[Int(a[1].int)] = a[2].int
            return .void
        }
        d.m("getId(I)I") { _, a in
            guard let m = model(a[0]), a[1].int >= 0, Int(a[1].int) < m.ids.count else { return .i(-1) }
            return .i(m.ids[Int(a[1].int)])
        }
        d.m("setDrawableByLayerId(I\(D))Z") { _, a in
            guard let m = model(a[0]), let i = m.ids.firstIndex(of: a[1].int), i < m.children.count else { return .z(false) }
            m.children[i] = a[2].obj
            return .z(true)
        }
        d.m("setDrawable(I\(D))V") { _, a in
            guard let m = model(a[0]), a[1].int >= 0, Int(a[1].int) < m.children.count else { return .void }
            m.children[Int(a[1].int)] = a[2].obj
            return .void
        }
        d.m("addLayer(\(D))I") { _, a in
            guard let m = model(a[0]) else { return .i(-1) }
            m.children.append(a[1].obj); m.ids.append(-1)
            return .i(Int32(m.children.count - 1))
        }
        d.m("<init>([\(D))V") { vm, a in
            try superInit(vm, a[0])
            let m = model(a[0])!
            m.children = (a[1].obj as? JArray)?.refs ?? []
            m.ids = Array(repeating: -1, count: m.children.count)
            size(m)
            return .void
        }
        for sig in ["setLayerInset(IIIII)V", "setLayerSize(III)V", "setLayerGravity(II)V", "setPaddingMode(I)V",
                    "setLayerInsetLeft(II)V", "setLayerInsetTop(II)V", "setLayerInsetRight(II)V", "setLayerInsetBottom(II)V",
                    "setLayerInsetStart(II)V", "setLayerInsetEnd(II)V", "setLayerWidth(II)V", "setLayerHeight(II)V"] { d.noop(sig) }
    }

    /// A container's intrinsic size: its largest child's.
    static func size(_ m: DrawableModel) {
        for c in m.children.compactMap({ $0?.peer as? DrawableModel }) {
            m.width = max(m.width, c.width); m.height = max(m.height, c.height)
        }
    }

    private static func drawables(_ fw: Framework) {
        fw.define(COLOR, D) { d in
            base(d, .color)
            d.m("<init>(I)V") { vm, a in try superInit(vm, a[0]); model(a[0])?.color = a[1].int; return .void }
            d.m("getColor()I") { _, a in .i(model(a[0])?.color ?? 0) }
            d.m("setColor(I)V") { _, a in model(a[0])?.color = a[1].int; return .void }
        }
        fw.define(VECTOR, D) { d in base(d, .vector) }
        fw.define(AVD, D, interfaces: ["Landroid/graphics/drawable/Animatable2;"]) { d in
            base(d, .animatedVector)
            d.noop("start()V", "stop()V", "reset()V", "clearAnimationCallbacks()V",
                   "registerAnimationCallback(Landroid/graphics/drawable/Animatable2$AnimationCallback;)V")
            d.m("isRunning()Z") { _, _ in .z(false) }
            d.m("unregisterAnimationCallback(Landroid/graphics/drawable/Animatable2$AnimationCallback;)Z") { _, _ in .z(false) }
        }
        fw.define(BITMAPD, D) { d in
            base(d, .bitmap)
            func set(_ a: [Value], _ bmp: Value) {
                guard let m = model(a[0]) else { return }
                m.bitmap = bmp.obj
                if let b = bmp.obj?.peer as? BitmapModel { m.width = b.width; m.height = b.height; m.image = b.image }
            }
            d.m("<init>(\(RES)\(BITMAP))V") { vm, a in try superInit(vm, a[0]); set(a, a[2]); return .void }
            d.m("<init>(\(BITMAP))V") { vm, a in try superInit(vm, a[0]); set(a, a[1]); return .void }
            d.m("<init>(\(RES))V") { vm, a in try superInit(vm, a[0]); return .void }
            d.m("getBitmap()\(BITMAP)") { vm, a in
                guard let m = model(a[0]) else { return .null }
                if m.bitmap == nil, m.image != nil {
                    let b = try vm.new(BITMAP)
                    (b.peer as? BitmapModel)?.set(m.image, width: m.width, height: m.height)
                    m.bitmap = b
                }
                return .ref(m.bitmap)
            }
            d.m("getPaint()\(PAINT)") { vm, a in
                guard let m = model(a[0]) else { return .null }
                if m.paint == nil { m.paint = try vm.new(PAINT) }
                return .ref(m.paint)
            }
            d.noop("setAntiAlias(Z)V", "setGravity(I)V", "setTileModeXY(Landroid/graphics/Shader$TileMode;Landroid/graphics/Shader$TileMode;)V",
                   "setTargetDensity(I)V", "setTargetDensity(Landroid/util/DisplayMetrics;)V", "setMipMap(Z)V")
        }
        fw.define(GRADIENT, D) { d in
            base(d, .shape)
            d.m("<init>(Landroid/graphics/drawable/GradientDrawable$Orientation;[I)V") { vm, a in
                try superInit(vm, a[0])
                if let c = (a[2].obj as? JArray)?.prims.first { model(a[0])?.color = Int32(truncatingIfNeeded: c) }
                return .void
            }
            d.m("setColor(I)V") { _, a in model(a[0])?.color = a[1].int; return .void }
            d.m("setColor(\(CSL))V") { vm, a in
                model(a[0])?.color = try a[1].obj.map { try vm.callVirtual($0, "getDefaultColor", "()I").int } ?? 0
                return .void
            }
            d.m("getColor()\(CSL)") { vm, a in
                try vm.callStatic(try vm.cls(CSL), "valueOf", "(I)\(CSL)", [.i(model(a[0])?.color ?? 0)])
            }
            d.m("setColors([I)V") { _, a in
                if let c = (a[1].obj as? JArray)?.prims.first { model(a[0])?.color = Int32(truncatingIfNeeded: c) }
                return .void
            }
            d.m("setCornerRadius(F)V") { _, a in model(a[0])?.radius = a[1].float; return .void }
            d.m("getCornerRadius()F") { _, a in .f(model(a[0])?.radius ?? 0) }
            d.m("setCornerRadii([F)V") { _, a in
                if let r = (a[1].obj as? JArray)?.prims.first { model(a[0])?.radius = Float(bitPattern: UInt32(truncatingIfNeeded: r)) }
                return .void
            }
            d.m("setShape(I)V") { _, a in model(a[0])?.shape = a[1].int; return .void }
            d.m("getShape()I") { _, a in .i(model(a[0])?.shape ?? 0) }
            d.m("setSize(II)V") { _, a in model(a[0])?.width = a[1].int; model(a[0])?.height = a[2].int; return .void }
            d.m("setStroke(II)V") { _, a in model(a[0])?.strokeWidth = Float(a[1].int); model(a[0])?.strokeColor = a[2].int; return .void }
            d.m("setStroke(IIFF)V") { _, a in model(a[0])?.strokeWidth = Float(a[1].int); model(a[0])?.strokeColor = a[2].int; return .void }
            d.m("setStroke(I\(CSL))V") { vm, a in
                model(a[0])?.strokeWidth = Float(a[1].int)
                model(a[0])?.strokeColor = try a[2].obj.map { try vm.callVirtual($0, "getDefaultColor", "()I").int } ?? 0
                return .void
            }
        }
        fw.define(LAYER, D) { d in base(d, .layer); container(d) }
        fw.define(RIPPLE, LAYER) { d in
            base(d, .ripple); container(d)
            d.m("<init>(\(CSL)\(D)\(D))V") { vm, a in
                try superInit(vm, a[0])
                let m = model(a[0])!
                m.color = try a[1].obj.map { try vm.callVirtual($0, "getDefaultColor", "()I").int } ?? 0
                m.children = [a[2].obj]; m.ids = [-1]
                m.props["mask"] = a[3]
                size(m)
                return .void
            }
            d.m("setColor(\(CSL))V") { vm, a in
                model(a[0])?.color = try a[1].obj.map { try vm.callVirtual($0, "getDefaultColor", "()I").int } ?? 0
                return .void
            }
            d.noop("setRadius(I)V", "setHotspot(FF)V", "setHotspotBounds(IIII)V")
            d.m("getRadius()I") { _, _ in .i(-1) }
        }
        fw.define(INSET, D) { d in
            base(d, .inset)
            func make(_ vm: VM, _ a: [Value], _ insets: [Int32]) throws -> Value {
                try superInit(vm, a[0])
                let m = model(a[0])!
                m.children = [a[1].obj]; m.insets = [insets]
                if let c = a[1].obj?.peer as? DrawableModel, c.width >= 0 {
                    m.width = c.width + insets[0] + insets[2]; m.height = c.height + insets[1] + insets[3]
                }
                return .void
            }
            d.m("<init>(\(D)I)V") { vm, a in try make(vm, a, Array(repeating: a[2].int, count: 4)) }
            d.m("<init>(\(D)IIII)V") { vm, a in try make(vm, a, [a[2].int, a[3].int, a[4].int, a[5].int]) }
            d.m("<init>(\(D)F)V") { vm, a in try make(vm, a, [0, 0, 0, 0]) }
            d.m("getDrawable()\(D)") { _, a in .ref(model(a[0])?.children.first ?? nil) }
            d.m("setDrawable(\(D))V") { _, a in model(a[0])?.children = [a[1].obj]; return .void }
        }
        for (name, sup) in [(STATES, D), (ASL, STATES)] {
            fw.define(name, sup) { d in
                base(d, .stateList)
                d.m("addState([I\(D))V") { _, a in
                    guard let m = model(a[0]) else { return .void }
                    m.states.append((a[1].obj as? JArray)?.prims.map { Int32(truncatingIfNeeded: $0) } ?? [])
                    m.children.append(a[2].obj)
                    size(m)
                    return .void
                }
                d.m("getStateCount()I") { _, a in .i(Int32(model(a[0])?.children.count ?? 0)) }
                d.m("getStateDrawable(I)\(D)") { _, a in
                    guard let m = model(a[0]), a[1].int >= 0, Int(a[1].int) < m.children.count else { return .null }
                    return .ref(m.children[Int(a[1].int)])
                }
                d.m("getStateSet(I)[I") { vm, a in
                    guard let m = model(a[0]), a[1].int >= 0, Int(a[1].int) < m.states.count else { return .null }
                    let arr = try vm.newArray("[I", m.states[Int(a[1].int)].count)
                    arr.prims = m.states[Int(a[1].int)].map(Int64.init)
                    return .ref(arr)
                }
                d.m("isStateful()Z") { _, _ in .z(true) }
                d.m("getCurrent()\(D)") { vm, a in
                    guard let m = model(a[0]) else { return a[0] }
                    return .ref(current(vm, a[0].obj!, m) ?? a[0].obj)
                }
                if name == ASL {
                    d.noop("addTransition(IILandroid/graphics/drawable/Drawable;Z)I")
                    d.m("addState([I\(D)I)V") { _, a in
                        guard let m = model(a[0]) else { return .void }
                        m.states.append((a[1].obj as? JArray)?.prims.map { Int32(truncatingIfNeeded: $0) } ?? [])
                        m.children.append(a[2].obj)
                        return .void
                    }
                }
            }
        }
    }

    /// The drawable a state list shows for its current state (Drawable.getState()).
    static func current(_ vm: VM, _ o: JObject, _ m: DrawableModel) -> JObject? {
        let state = Set(((try? vm.callVirtual(o, "getState", "()[I"))?.obj as? JArray)?.prims.map { Int32(truncatingIfNeeded: $0) } ?? [])
        for (i, spec) in m.states.enumerated() where i < m.children.count {
            if spec.allSatisfy({ $0 > 0 ? state.contains($0) : !state.contains(-$0) }) { return m.children[i] }
        }
        return nil
    }

    // MARK: Paint, Bitmap

    final class BitmapModel: PropBag {
        var width: Int32 = 0, height: Int32 = 0
        var image: UIImage?
        var props: [String: Value] = [:]
        func set(_ i: UIImage?, width w: Int32, height h: Int32) { image = i; width = w; height = h }
    }

    final class TypefaceModel: PropBag {
        var family = "sans-serif"
        var style: Int32 = 0               // NORMAL 0, BOLD 1, ITALIC 2, BOLD_ITALIC 3
        var weight: Int32 = 400
        var fontName: String?              // a font file registered with CoreText (res/font, assets)
        var props: [String: Value] = [:]
        var bold: Bool { style & 1 != 0 || weight >= 600 }
        var italic: Bool { style & 2 != 0 }
    }
    static let TYPEFACE = "Landroid/graphics/Typeface;"

    /// android.graphics.Typeface: family, style and weight (fonts render with the system font of that weight).
    private static func typeface(_ fw: Framework) {
        let T = TYPEFACE, B = "Landroid/graphics/Typeface$Builder;"
        func tf(_ v: Value) -> TypefaceModel? { v.obj?.peer as? TypefaceModel }
        func make(_ vm: VM, _ family: String, _ style: Int32, _ weight: Int32? = nil) throws -> JObject {
            let key = "typeface:\(family):\(style):\(weight ?? -1)"
            if let o = vm.singletons[key] { return o }
            let o = try vm.new(T)
            let m = o.peer as! TypefaceModel
            m.family = family; m.style = style & 3; m.weight = weight ?? (style & 1 != 0 ? 700 : 400)
            vm.singletons[key] = o
            return o
        }
        fw.define(T, O) { d in
            d.peer = { TypefaceModel() }
            let constants = [("DEFAULT", "sans-serif", Int32(0)), ("DEFAULT_BOLD", "sans-serif", 1), ("SANS_SERIF", "sans-serif", 0),
                             ("SERIF", "serif", 0), ("MONOSPACE", "monospace", 0)]
            d.statics = constants.map { ($0.0, T) }
            d.staticInit = { vm, c in for (i, k) in constants.enumerated() { c.staticRefs[i] = try make(vm, k.1, k.2) } }
            d.s("create(\(S)I)\(T)") { vm, a in .ref(try make(vm, vm.str(a[0]) ?? "sans-serif", a[1].int)) }
            d.s("create(\(T)I)\(T)") { vm, a in .ref(try make(vm, tf(a[0])?.family ?? "sans-serif", a[1].int)) }
            d.s("create(\(T)IZ)\(T)") { vm, a in
                .ref(try make(vm, tf(a[0])?.family ?? "sans-serif", (a[1].int >= 600 ? 1 : 0) | (a[2].bool ? 2 : 0), a[1].int))
            }
            d.s("defaultFromStyle(I)\(T)") { vm, a in .ref(try make(vm, "sans-serif", a[0].int)) }
            d.s("createFromAsset(Landroid/content/res/AssetManager;\(S))\(T)") { vm, a in .ref(try make(vm, vm.str(a[1]) ?? "asset", 0)) }
            d.s("createFromFile(\(S))\(T)") { vm, a in .ref(try make(vm, vm.str(a[0]) ?? "file", 0)) }
            d.s("createFromFile(Ljava/io/File;)\(T)") { vm, _ in .ref(try make(vm, "file", 0)) }
            d.m("getStyle()I") { _, a in .i(tf(a[0])?.style ?? 0) }
            d.m("getWeight()I") { _, a in .i(tf(a[0])?.weight ?? 400) }
            d.m("isBold()Z") { _, a in .z(tf(a[0])?.bold ?? false) }
            d.m("isItalic()Z") { _, a in .z(tf(a[0])?.italic ?? false) }
            d.m("getSystemFontFamilyName()\(S)") { vm, a in vm.jstr(tf(a[0])?.family) }
            d.m("hashCode()I") { _, a in .i(Int32(truncatingIfNeeded: ObjectIdentifier(a[0].obj!).hashValue)) }
            d.m("equals(\(O))Z") { _, a in .z(a[0].obj === a[1].obj) }
        }
        fw.define(B, O) { d in
            d.peer = { TypefaceModel() }
            d.m("<init>(Landroid/content/res/AssetManager;\(S))V") { vm, a in tf(a[0])?.family = vm.str(a[2]) ?? "asset"; return .void }
            d.m("<init>(Ljava/io/File;)V") { _, a in tf(a[0])?.family = "file"; return .void }
            d.m("<init>(Ljava/io/FileDescriptor;)V") { _, a in tf(a[0])?.family = "file"; return .void }
            d.m("<init>(\(S))V") { vm, a in tf(a[0])?.family = vm.str(a[1]) ?? "file"; return .void }
            d.m("setWeight(I)\(B)") { _, a in tf(a[0])?.weight = a[1].int; return a[0] }
            d.m("setItalic(Z)\(B)") { _, a in if let m = tf(a[0]) { m.style = a[1].bool ? m.style | 2 : m.style & ~2 }; return a[0] }
            for sig in ["setFallback(\(S))", "setFontVariationSettings(\(S))", "setFontVariationSettings([Landroid/graphics/fonts/FontVariationAxis;)",
                        "setTtcIndex(I)"] {
                d.m(sig + B) { _, a in a[0] }
            }
            d.m("build()\(T)") { vm, a in
                let m = tf(a[0])!
                return .ref(try make(vm, m.family, (m.weight >= 600 ? 1 : 0) | (m.style & 2), m.weight))
            }
        }
    }

    final class IconModel: PropBag {
        var type: Int32 = 1
        var bitmap: JObject?
        var resPackage: String?
        var resId: Int32 = 0
        var uri: String?
        var props: [String: Value] = [:]
    }
    static let ICON = "Landroid/graphics/drawable/Icon;"

    /// android.graphics.drawable.Icon (notifications, shortcuts): kept as its source; loadDrawable builds the drawable.
    private static func icon(_ fw: Framework) {
        fw.define(ICON, O, interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.peer = { IconModel() }
            func ic(_ v: Value) -> IconModel? { v.obj?.peer as? IconModel }
            func make(_ vm: VM, _ f: (IconModel) -> Void) throws -> Value {
                let o = try vm.new(ICON); f(o.peer as! IconModel); return .ref(o)
            }
            for (sig, type) in [("createWithBitmap(\(BITMAP))", Int32(1)), ("createWithAdaptiveBitmap(\(BITMAP))", Int32(5))] {
                d.s(sig + ICON) { vm, a in try make(vm) { $0.type = type; $0.bitmap = a[0].obj } }
            }
            d.s("createWithResource(Landroid/content/Context;I)\(ICON)") { vm, a in
                try make(vm) { $0.type = 2; $0.resId = a[1].int; $0.resPackage = vm.apk.packageName }
            }
            d.s("createWithResource(\(S)I)\(ICON)") { vm, a in
                try make(vm) { $0.type = 2; $0.resId = a[1].int; $0.resPackage = vm.str(a[0]) }
            }
            d.s("createWithContentUri(\(S))\(ICON)") { vm, a in try make(vm) { $0.type = 4; $0.uri = vm.str(a[0]) } }
            d.s("createWithContentUri(Landroid/net/Uri;)\(ICON)") { vm, a in
                let u = try a[0].obj.map { try vm.toJavaString($0) }
                return try make(vm) { $0.type = 4; $0.uri = u }
            }
            d.s("createWithData([BII)\(ICON)") { vm, _ in try make(vm) { $0.type = 3 } }
            d.m("getType()I") { _, a in .i(ic(a[0])?.type ?? 1) }
            d.m("getResId()I") { _, a in .i(ic(a[0])?.resId ?? 0) }
            d.m("getResPackage()\(S)") { vm, a in ic(a[0])?.resPackage.map { vm.jstr($0) } ?? .null }
            d.m("getBitmap()\(BITMAP)") { _, a in .ref(ic(a[0])?.bitmap) }
            d.m("getUri()Landroid/net/Uri;") { vm, a in
                guard let u = ic(a[0])?.uri else { return .null }
                return try vm.callStatic(try vm.cls("Landroid/net/Uri;"), "parse", "(\(S))Landroid/net/Uri;", [vm.jstr(u)])
            }
            d.m("setTint(I)\(ICON)") { _, a in a[0] }
            d.m("setTintList(\(CSL))\(ICON)") { _, a in a[0] }
            d.m("setTintMode(Landroid/graphics/PorterDuff$Mode;)\(ICON)") { _, a in a[0] }
            d.m("describeContents()I") { _, _ in .i(0) }
            d.noop("writeToParcel(Landroid/os/Parcel;I)V")
            d.m("loadDrawable(Landroid/content/Context;)\(D)") { vm, a in
                guard let m = ic(a[0]) else { return .null }
                if m.type == 2 {
                    return try Drawables.drawable(vm, Themes.resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: UInt32(bitPattern: m.resId)), nil, vm.apk.resources))
                }
                let o = try vm.new(BITMAPD)
                _ = try vm.callVirtual(o, "<init>", "(\(BITMAP))V", [.ref(m.bitmap)])
                return .ref(o)
            }
        }
    }

    static let CANVAS = "Landroid/graphics/Canvas;"

    private static func paintAndBitmap(_ fw: Framework) {
        fw.define(PAINT, O) { d in
            d.peer = { PaintModel() }
            d.m("<init>()V") { _, _ in .void }
            d.m("<init>(I)V") { _, a in paint(a[0])?.flags = a[1].int; return .void }
            d.m("<init>(\(PAINT))V") { _, a in if let p = paint(a[1]) { paint(a[0])?.copy(from: p) }; return .void }
            d.m("set(\(PAINT))V") { _, a in if let p = paint(a[1]) { paint(a[0])?.copy(from: p) }; return .void }
            d.m("reset()V") { _, a in paint(a[0])?.copy(from: PaintModel()); return .void }
            d.m("setColor(I)V") { _, a in paint(a[0])?.color = a[1].int; return .void }
            d.m("getColor()I") { _, a in .i(paint(a[0])?.color ?? 0) }
            d.m("setAlpha(I)V") { _, a in
                if let p = paint(a[0]) { p.color = Int32(bitPattern: (UInt32(bitPattern: p.color) & 0x00ff_ffff) | (UInt32(a[1].int & 0xff) << 24)) }
                return .void
            }
            d.m("getAlpha()I") { _, a in .i(Int32(UInt32(bitPattern: paint(a[0])?.color ?? 0) >> 24)) }
            d.m("setARGB(IIII)V") { _, a in
                paint(a[0])?.color = Int32(bitPattern: UInt32(a[1].int & 0xff) << 24 | UInt32(a[2].int & 0xff) << 16 | UInt32(a[3].int & 0xff) << 8 | UInt32(a[4].int & 0xff))
                return .void
            }
            d.m("setFlags(I)V") { _, a in paint(a[0])?.flags = a[1].int; return .void }
            d.m("getFlags()I") { _, a in .i(paint(a[0])?.flags ?? 0) }
            d.m("setAntiAlias(Z)V") { _, a in if let p = paint(a[0]) { p.flags = a[1].bool ? p.flags | 1 : p.flags & ~1 }; return .void }
            d.m("isAntiAlias()Z") { _, a in .z((paint(a[0])?.flags ?? 0) & 1 != 0) }
            d.m("setTextSize(F)V") { _, a in paint(a[0])?.textSize = a[1].float; return .void }
            d.m("getTextSize()F") { _, a in .f(paint(a[0])?.textSize ?? 12) }
            d.m("setStrokeWidth(F)V") { _, a in paint(a[0])?.strokeWidth = a[1].float; return .void }
            d.m("getStrokeWidth()F") { _, a in .f(paint(a[0])?.strokeWidth ?? 0) }
            func width(_ p: PaintModel?, _ s: String) -> Float {
                Float((s as NSString).size(withAttributes: [.font: TextNatives.font(p)]).width)
            }
            d.m("measureText(\(S))F") { vm, a in .f(width(paint(a[0]), vm.str(a[1]) ?? "")) }
            d.m("measureText(\(S)II)F") { vm, a in
                let s = Array(vm.str(a[1]) ?? ""), lo = max(0, Int(a[2].int)), hi = min(s.count, Int(a[3].int))
                return .f(lo < hi ? width(paint(a[0]), String(s[lo..<hi])) : 0)
            }
            d.m("measureText(\(CS)II)F") { vm, a in
                let s = Array(try a[1].obj.map { try vm.toJavaString($0) } ?? ""), lo = max(0, Int(a[2].int)), hi = min(s.count, Int(a[3].int))
                return .f(lo < hi ? width(paint(a[0]), String(s[lo..<hi])) : 0)
            }
            d.m("measureText([CII)F") { _, a in
                let chars = (a[1].obj as? JArray)?.prims ?? [], lo = max(0, Int(a[2].int)), hi = min(chars.count, lo + Int(a[3].int))
                let s = String(utf16CodeUnits: chars[lo..<max(lo, hi)].map { UInt16(truncatingIfNeeded: $0) }, count: max(0, hi - lo))
                return .f(width(paint(a[0]), s))
            }
            d.m("ascent()F") { _, a in .f(-(paint(a[0])?.textSize ?? 12) * 0.93) }
            d.m("descent()F") { _, a in .f((paint(a[0])?.textSize ?? 12) * 0.24) }
            d.m("getFontSpacing()F") { _, a in .f((paint(a[0])?.textSize ?? 12) * 1.17) }
            d.m("getFontMetrics(Landroid/graphics/Paint$FontMetrics;)F") { _, a in
                let s = paint(a[0])?.textSize ?? 12
                if let m = a[1].obj {
                    AndroidConfig.setFloat(m, "top", -s * 1.06); AndroidConfig.setFloat(m, "ascent", -s * 0.93); AndroidConfig.setFloat(m, "descent", s * 0.24)
                    AndroidConfig.setFloat(m, "bottom", s * 0.27); AndroidConfig.setFloat(m, "leading", 0)
                }
                return .f(s * 1.17)
            }
            d.m("getFontMetrics()Landroid/graphics/Paint$FontMetrics;") { vm, a in
                let m = try vm.new("Landroid/graphics/Paint$FontMetrics;")
                _ = try vm.callVirtual(a[0].obj!, "getFontMetrics", "(Landroid/graphics/Paint$FontMetrics;)F", [.ref(m)])
                return .ref(m)
            }
            d.m("getFontMetricsInt(Landroid/graphics/Paint$FontMetricsInt;)I") { _, a in
                let s = paint(a[0])?.textSize ?? 12
                if let m = a[1].obj {
                    m.setInt("top", Int32((-s * 1.06).rounded(.down))); m.setInt("ascent", Int32((-s * 0.93).rounded(.down)))
                    m.setInt("descent", Int32((s * 0.24).rounded(.up))); m.setInt("bottom", Int32((s * 0.27).rounded(.up))); m.setInt("leading", 0)
                }
                return .i(Int32((s * 1.17).rounded()))
            }
            d.m("getFontMetricsInt()Landroid/graphics/Paint$FontMetricsInt;") { vm, a in
                let m = try vm.new("Landroid/graphics/Paint$FontMetricsInt;")
                _ = try vm.callVirtual(a[0].obj!, "getFontMetricsInt", "(Landroid/graphics/Paint$FontMetricsInt;)I", [.ref(m)])
                return .ref(m)
            }
            d.m("getTextBounds(\(S)IILandroid/graphics/Rect;)V") { vm, a in
                let s = Array(vm.str(a[1]) ?? ""), lo = max(0, Int(a[2].int)), hi = min(s.count, Int(a[3].int))
                let p = paint(a[0]), w = lo < hi ? width(p, String(s[lo..<hi])) : 0, ts = p?.textSize ?? 12
                if let r = a[4].obj { r.setInt("left", 0); r.setInt("top", Int32(-ts * 0.75)); r.setInt("right", Int32(w.rounded(.up))); r.setInt("bottom", Int32(ts * 0.2)) }
                return .void
            }
        }
        fw.define(BITMAP, O) { d in
            d.peer = { BitmapModel() }
            d.m("getWidth()I") { _, a in .i((a[0].obj?.peer as? BitmapModel)?.width ?? 0) }
            d.m("getHeight()I") { _, a in .i((a[0].obj?.peer as? BitmapModel)?.height ?? 0) }
            d.m("isRecycled()Z") { _, _ in .z(false) }
            d.m("isMutable()Z") { _, _ in .z(true) }
            d.m("hasAlpha()Z") { _, _ in .z(true) }
            d.m("getDensity()I") { _, _ in .i(160) }
            d.m("getByteCount()I") { _, a in let b = a[0].obj?.peer as? BitmapModel; return .i((b?.width ?? 0) * (b?.height ?? 0) * 4) }
            d.m("getAllocationByteCount()I") { _, a in let b = a[0].obj?.peer as? BitmapModel; return .i((b?.width ?? 0) * (b?.height ?? 0) * 4) }
            d.noop("recycle()V", "setDensity(I)V", "setHasAlpha(Z)V", "prepareToDraw()V", "eraseColor(I)V")
            d.s("createBitmap(IILandroid/graphics/Bitmap$Config;)\(BITMAP)") { vm, a in
                let b = try vm.new(BITMAP); (b.peer as? BitmapModel)?.set(nil, width: a[0].int, height: a[1].int); (b.peer as? BitmapModel)?.props["config"] = a[2]; return .ref(b)
            }
            d.s("createBitmap(IILandroid/graphics/Bitmap$Config;ZLandroid/graphics/ColorSpace;)\(BITMAP)") { vm, a in
                let b = try vm.new(BITMAP); (b.peer as? BitmapModel)?.set(nil, width: a[0].int, height: a[1].int); (b.peer as? BitmapModel)?.props["config"] = a[2]; return .ref(b)
            }
            d.s("createBitmap(Landroid/util/DisplayMetrics;IILandroid/graphics/Bitmap$Config;ZLandroid/graphics/ColorSpace;)\(BITMAP)") { vm, a in
                let b = try vm.new(BITMAP); (b.peer as? BitmapModel)?.set(nil, width: a[1].int, height: a[2].int); (b.peer as? BitmapModel)?.props["config"] = a[3]; return .ref(b)
            }
            d.s("createBitmap(Landroid/util/DisplayMetrics;IILandroid/graphics/Bitmap$Config;Z)\(BITMAP)") { vm, a in
                let b = try vm.new(BITMAP); (b.peer as? BitmapModel)?.set(nil, width: a[1].int, height: a[2].int); (b.peer as? BitmapModel)?.props["config"] = a[3]; return .ref(b)
            }
            d.s("createBitmap(IILandroid/graphics/Bitmap$Config;Z)\(BITMAP)") { vm, a in
                let b = try vm.new(BITMAP); (b.peer as? BitmapModel)?.set(nil, width: a[0].int, height: a[1].int); (b.peer as? BitmapModel)?.props["config"] = a[2]; return .ref(b)
            }
            d.m("getConfig()Landroid/graphics/Bitmap$Config;") { vm, a in
                if let c = (a[0].obj?.peer as? BitmapModel)?.props["config"], c.obj != nil { return c }
                let c = try vm.cls("Landroid/graphics/Bitmap$Config;"); try vm.ensureInit(c)
                return .ref(c.staticRefs[3])   // ARGB_8888
            }
            d.m("getColorSpace()Landroid/graphics/ColorSpace;") { vm, _ in .ref(try Fonts.space(vm, 0)) }
            d.s("createBitmap(Landroid/util/DisplayMetrics;IILandroid/graphics/Bitmap$Config;)\(BITMAP)") { vm, a in
                let b = try vm.new(BITMAP); (b.peer as? BitmapModel)?.set(nil, width: a[1].int, height: a[2].int); (b.peer as? BitmapModel)?.props["config"] = a[3]; return .ref(b)
            }
            d.s("createScaledBitmap(\(BITMAP)IIZ)\(BITMAP)") { vm, a in
                let b = try vm.new(BITMAP)
                (b.peer as? BitmapModel)?.set((a[0].obj?.peer as? BitmapModel)?.image, width: a[1].int, height: a[2].int)
                return .ref(b)
            }
        }
    }
}

/// Drawables from resources: colors, PNG/WebP/JPEG images and the XML drawable tags, built as the bridged
/// platform drawables above. Tags this runtime does not model are reported once and become a transparent color.
enum Drawables {
    private static var reported = Set<String>()
    private static func report(_ vm: VM, _ what: String) {
        if reported.insert(what).inserted { vm.trace("drawable sem suporte ainda: \(what)") }
    }

    static func drawable(_ vm: VM, _ s: Themes.Slot, theme: Themes.ThemePeer? = nil) throws -> Value {
        if s.isNull { return .null }
        if (0x10...0x1f).contains(s.value.type), let c = Themes.color(vm, s, theme: theme) { return try color(vm, c) }
        guard s.value.type == ResValue.TYPE_STRING, let path = s.text ?? vm.apk.resources.stringValue(s.value) else {
            report(vm, vm.apk.resources.name(s.resourceId) ?? String(format: "0x%08x", s.resourceId))
            return .null
        }
        let framework = s.text == nil && s.value.data >= ResourceTable.frameworkStringBase
        if path.hasSuffix(".xml") {
            let file = framework ? try FrameworkFiles.archive?.read(path) : try vm.apk.archive.read(path)
            guard let bytes = file, let root = try? BinaryXML.parse(bytes) else {
                if framework { report(vm, path) }
                return .null
            }
            if root.name == "selector" && path.contains("/color") || root.children.first?.attributes.contains(where: { $0.name == "color" }) == true
                && root.name == "selector" && !root.children.contains(where: { $0.attributes.contains { $0.name == "drawable" } || !$0.children.isEmpty }) {
                return try color(vm, Themes.colorStateListDefault(vm, path, theme: theme) ?? 0)
            }
            return try element(vm, root, theme: theme) ?? .null
        }
        return try image(vm, path)
    }

    /// A drawable resource by id, for a view (themed by its context).
    static func resource(_ vm: VM, _ id: Int32, view: AView) throws -> Value {
        let theme = view.context.flatMap { try? Themes.contextTheme(vm, $0) }.flatMap { Themes.peer(.ref($0)) }
        return try drawable(vm, Themes.resolve(ResValue(type: ResValue.TYPE_REFERENCE, data: UInt32(bitPattern: id)), theme, vm.apk.resources), theme: theme)
    }

    /// A drawable XML attribute's value (android:background, android:src), resolved through the view's theme.
    static func attribute(_ vm: VM, _ a: XMLElement.Attribute, view: AView) throws -> Value {
        let theme = view.overlayTheme ?? view.context.flatMap { try? Themes.contextTheme(vm, $0) }.flatMap { Themes.peer(.ref($0)) }
        return try drawable(vm, Themes.resolve(a.value, theme, vm.apk.resources, text: a.raw), theme: theme)
    }

    static func color(_ vm: VM, _ c: Int32) throws -> Value {
        let o = try vm.new(Graphics.COLOR)
        try Graphics.superInit(vm, .ref(o))
        (o.peer as? DrawableModel)?.color = c
        return .ref(o)
    }

    private static func new(_ vm: VM, _ cls: String) throws -> (JObject, DrawableModel) {
        let o = try vm.new(cls)
        try Graphics.superInit(vm, .ref(o))
        return (o, o.peer as! DrawableModel)
    }

    /// Image resources: decoded by UIKit, sized in dp from the density folder they were packed in.
    static func image(_ vm: VM, _ path: String) throws -> Value {
        let (o, m) = try new(vm, Graphics.BITMAPD)
        if let bytes = try vm.apk.archive.read(path), let img = UIImage(data: Data(bytes)) {
            let dpi = density(path)
            m.image = img
            m.width = Int32((Double(img.size.width * img.scale) * 160 / dpi).rounded())
            m.height = Int32((Double(img.size.height * img.scale) * 160 / dpi).rounded())
        } else {
            report(vm, path)
        }
        return .ref(o)
    }

    private static func density(_ path: String) -> Double {
        let table: [(String, Double)] = [("xxxhdpi", 640), ("xxhdpi", 480), ("xhdpi", 320), ("hdpi", 240), ("mdpi", 160), ("ldpi", 120), ("nodpi", 160), ("anydpi", 160)]
        for (q, d) in table where path.contains("-" + q) { return d }
        return path.hasPrefix("res/drawable/") || path.hasPrefix("res/mipmap/") ? 160 : 480
    }

    // MARK: XML drawables

    private static func attr(_ el: XMLElement, _ name: String) -> XMLElement.Attribute? {
        el.attributes.first { $0.name == name && ($0.namespace == XMLElement.androidNS || $0.namespace == nil) }
    }
    private static func slot(_ vm: VM, _ a: XMLElement.Attribute, _ theme: Themes.ThemePeer?) -> Themes.Slot {
        Themes.resolve(a.value, theme, vm.apk.resources, text: a.raw)
    }
    private static func colorAttr(_ vm: VM, _ el: XMLElement, _ name: String, _ theme: Themes.ThemePeer?) -> Int32? {
        attr(el, name).flatMap { Themes.color(vm, slot(vm, $0, theme), theme: theme) }
    }
    private static func dim(_ vm: VM, _ el: XMLElement, _ name: String, _ theme: Themes.ThemePeer?) -> Int32? {
        guard let a = attr(el, name) else { return nil }
        let s = slot(vm, a, theme)
        switch s.value.type {
        case ResValue.TYPE_DIMENSION: return Int32(s.value.dimensionDp.rounded())
        case ResValue.TYPE_INT_DEC, ResValue.TYPE_INT_HEX: return Int32(bitPattern: s.value.data)
        default: return nil
        }
    }
    /// The drawable an <item>/<inset>/… names in android:drawable, or its single child element.
    private static func child(_ vm: VM, _ el: XMLElement, _ theme: Themes.ThemePeer?) throws -> JObject? {
        if let a = attr(el, "drawable") { return try drawable(vm, slot(vm, a, theme), theme: theme).obj }
        if let c = el.children.first { return try element(vm, c, theme: theme)?.obj }
        return nil
    }

    static func element(_ vm: VM, _ el: XMLElement, theme: Themes.ThemePeer?) throws -> Value? {
        switch el.name {
        case "vector":
            let (o, m) = try new(vm, Graphics.VECTOR)
            m.width = dim(vm, el, "width", theme) ?? -1
            m.height = dim(vm, el, "height", theme) ?? -1
            m.tint = colorAttr(vm, el, "tint", theme)
            if let a = attr(el, "alpha"), a.value.type == ResValue.TYPE_FLOAT { m.alpha = Int32(Float(bitPattern: a.value.data) * 255) }
            m.vector = vector(vm, el, theme)
            return .ref(o)
        case "animated-vector":
            let (o, m) = try new(vm, Graphics.AVD)
            if let c = try child(vm, el, theme) {
                m.children = [c]
                if let cm = c.peer as? DrawableModel { m.width = cm.width; m.height = cm.height }
            }
            return .ref(o)
        case "selector", "animated-selector":
            let (o, m) = try new(vm, el.name == "selector" ? Graphics.STATES : Graphics.ASL)
            for item in el.children where item.name == "item" {
                let states = item.attributes.filter { $0.name.hasPrefix("state_") }.map {
                    Int32(bitPattern: $0.resourceId) * ($0.value.data != 0 ? 1 : -1)
                }
                m.states.append(states)
                m.children.append(try child(vm, item, theme))
            }
            Graphics.size(m)
            return .ref(o)
        case "layer-list", "ripple", "transition":
            let (o, m) = try new(vm, el.name == "ripple" ? Graphics.RIPPLE : Graphics.LAYER)
            if el.name == "ripple" { m.color = colorAttr(vm, el, "color", theme) ?? 0 }
            for item in el.children where item.name == "item" {
                let d = try child(vm, item, theme)
                if attr(item, "id")?.value.data == 0x0102002e { m.props["mask"] = .ref(d); continue }   // android:id/mask
                m.children.append(d)
                m.ids.append(attr(item, "id").map { Int32(bitPattern: $0.value.data) } ?? -1)
                m.insets.append(["left", "top", "right", "bottom"].map { dim(vm, item, $0, theme) ?? 0 })
            }
            Graphics.size(m)
            return .ref(o)
        case "inset":
            let (o, m) = try new(vm, Graphics.INSET)
            let all = dim(vm, el, "inset", theme) ?? 0
            let ins = ["insetLeft", "insetTop", "insetRight", "insetBottom"].map { dim(vm, el, $0, theme) ?? all }
            m.insets = [ins]
            if let c = try child(vm, el, theme) {
                m.children = [c]
                if let cm = c.peer as? DrawableModel, cm.width >= 0 { m.width = cm.width + ins[0] + ins[2]; m.height = cm.height + ins[1] + ins[3] }
            }
            return .ref(o)
        case "shape":
            let (o, m) = try new(vm, Graphics.GRADIENT)
            if let a = attr(el, "shape") { m.shape = Int32(bitPattern: a.value.data) }
            for c in el.children {
                switch c.name {
                case "solid": m.color = colorAttr(vm, c, "color", theme) ?? 0
                case "gradient": m.color = colorAttr(vm, c, "startColor", theme) ?? colorAttr(vm, c, "centerColor", theme) ?? 0
                case "corners": m.radius = Float(dim(vm, c, "radius", theme) ?? dim(vm, c, "topLeftRadius", theme) ?? 0)
                case "stroke": m.strokeWidth = Float(dim(vm, c, "width", theme) ?? 0); m.strokeColor = colorAttr(vm, c, "color", theme) ?? 0
                case "size": m.width = dim(vm, c, "width", theme) ?? -1; m.height = dim(vm, c, "height", theme) ?? -1
                default: break
                }
            }
            return .ref(o)
        case "bitmap", "nine-patch":
            guard let a = attr(el, "src") else { return try color(vm, 0) }
            return try drawable(vm, slot(vm, a, theme), theme: theme)
        case "color":
            return try color(vm, colorAttr(vm, el, "color", theme) ?? 0)
        case "item":
            return try child(vm, el, theme).map { .ref($0) }
        default:
            // level-list, rotate, scale, clip, animation-list, adaptive-icon, custom classes
            if let c = el.children.first(where: { $0.name == "item" }), let d = try child(vm, c, theme) { return .ref(d) }
            report(vm, "<\(el.name)>")
            return try color(vm, 0)
        }
    }

    // MARK: vector paths

    private static func number(_ vm: VM, _ el: XMLElement, _ name: String, _ theme: Themes.ThemePeer?) -> CGFloat? {
        guard let a = attr(el, name) else { return nil }
        let v = slot(vm, a, theme).value
        switch v.type {
        case ResValue.TYPE_FLOAT: return CGFloat(Float(bitPattern: v.data))
        case ResValue.TYPE_DIMENSION: return CGFloat(v.dimensionDp)
        case ResValue.TYPE_INT_DEC, ResValue.TYPE_INT_HEX: return CGFloat(Int32(bitPattern: v.data))
        default: return nil
        }
    }

    /// A <vector>'s groups and paths, flattened into viewport coordinates with their colors resolved for the theme.
    static func vector(_ vm: VM, _ el: XMLElement, _ theme: Themes.ThemePeer?) -> VectorImage {
        var v = VectorImage()
        let w = number(vm, el, "viewportWidth", theme) ?? CGFloat(dim(vm, el, "width", theme) ?? 24)
        let h = number(vm, el, "viewportHeight", theme) ?? CGFloat(dim(vm, el, "height", theme) ?? 24)
        v.viewport = CGSize(width: w, height: h)
        func walk(_ e: XMLElement, _ t: CGAffineTransform) {
            for c in e.children {
                switch c.name {
                case "group":
                    let px = number(vm, c, "pivotX", theme) ?? 0, py = number(vm, c, "pivotY", theme) ?? 0
                    let g = CGAffineTransform.identity
                        .translatedBy(x: (number(vm, c, "translateX", theme) ?? 0) + px, y: (number(vm, c, "translateY", theme) ?? 0) + py)
                        .rotated(by: (number(vm, c, "rotation", theme) ?? 0) * .pi / 180)
                        .scaledBy(x: number(vm, c, "scaleX", theme) ?? 1, y: number(vm, c, "scaleY", theme) ?? 1)
                        .translatedBy(x: -px, y: -py)
                    walk(c, g.concatenating(t))
                case "path":
                    guard let a = attr(c, "pathData"), let d = Themes.text(vm, slot(vm, a, theme)), let path = SVGPath.parse(d) else { continue }
                    var tt = t
                    guard let moved = path.copy(using: &tt) else { continue }
                    v.items.append(.init(path: moved, fill: colorAttr(vm, c, "fillColor", theme), stroke: colorAttr(vm, c, "strokeColor", theme),
                                         strokeWidth: number(vm, c, "strokeWidth", theme) ?? 0,
                                         evenOdd: attr(c, "fillType")?.value.data == 1,
                                         fillAlpha: number(vm, c, "fillAlpha", theme) ?? 1, strokeAlpha: number(vm, c, "strokeAlpha", theme) ?? 1))
                default: break   // clip-path: not applied
                }
            }
        }
        walk(el, .identity)
        return v
    }
}
