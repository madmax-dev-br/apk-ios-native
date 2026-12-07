import UIKit

/// android.graphics.Canvas, Path and RenderNode drawn with Core Graphics.
///
/// A Canvas records its calls as a display list (closures over a CGContext, in Android's top-left coordinates).
/// A view that draws in Java (onDraw / dispatchDraw: custom views, Jetpack Compose) gets a CanvasView whose
/// draw(_:) runs that Java code with a recording canvas and replays the list. RenderNode keeps its own list and
/// properties (position, alpha, transform, clip) and is replayed where a canvas draws it, as HWUI would.
/// A Canvas made on a Bitmap draws straight into that bitmap.
enum Canvas2D {
    static let CANVAS = "Landroid/graphics/Canvas;", PAINT = "Landroid/graphics/Paint;", PATH = "Landroid/graphics/Path;",
               RECTF = "Landroid/graphics/RectF;", RECT = "Landroid/graphics/Rect;", MATRIX = "Landroid/graphics/Matrix;",
               BITMAP = "Landroid/graphics/Bitmap;", NODE = "Landroid/graphics/RenderNode;", S = "Ljava/lang/String;",
               CS = "Ljava/lang/CharSequence;"

    typealias Op = (CGContext) -> Void
    final class DisplayList { var ops: [Op] = [] }

    final class CanvasModel: PropBag {
        var props: [String: Value] = [:]
        var list = DisplayList()
        var saves: [Bool] = []          // per save: whether it opened a transparency layer
        var width: Int32 = 0, height: Int32 = 0
        var bitmap: JObject?
        var bitmapContext: CGContext?
        func add(_ op: @escaping Op) {
            if let ctx = bitmapContext {
                UIGraphicsPushContext(ctx); op(ctx); UIGraphicsPopContext()
                if let img = ctx.makeImage(), let bm = bitmap?.peer as? Graphics.BitmapModel { bm.image = UIImage(cgImage: img) }
            } else { list.ops.append(op) }
        }
        func attach(bitmap b: JObject?) {
            bitmap = b
            guard let bm = b?.peer as? Graphics.BitmapModel, bm.width > 0, bm.height > 0 else { bitmapContext = nil; return }
            width = bm.width; height = bm.height
            let ctx = CGContext(data: nil, width: Int(bm.width), height: Int(bm.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
            if let ctx {
                ctx.translateBy(x: 0, y: CGFloat(bm.height)); ctx.scaleBy(x: 1, y: -1)
                if let img = bm.image?.cgImage {   // keep what the bitmap already shows
                    ctx.saveGState(); ctx.translateBy(x: 0, y: CGFloat(bm.height)); ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(img, in: CGRect(x: 0, y: 0, width: Int(bm.width), height: Int(bm.height))); ctx.restoreGState()
                }
            }
            bitmapContext = ctx
        }
    }

    final class PathModel: PropBag {
        var props: [String: Value] = [:]
        var path = CGMutablePath()
        var evenOdd = false
        var inverse = false
    }

    /// RenderNode state (by native handle).
    final class Node {
        var list = DisplayList()
        var left: Int32 = 0, top: Int32 = 0, right: Int32 = 0, bottom: Int32 = 0
        var f: [String: Float] = [:]
        var b: [String: Bool] = [:]
        var i: [String: Int32] = [:]
        var clip: CGRect?
        var outlineRound: (CGRect, CGFloat)?
        var hasList = false
        var recording: JObject?
        func float(_ k: String) -> Float { f[k] ?? (["Alpha", "ScaleX", "ScaleY"].contains(k) ? 1 : k == "CameraDistance" ? 8 : 0) }
        var transform: CGAffineTransform {
            let w = CGFloat(right - left), h = CGFloat(bottom - top)
            let px = f["PivotX"].map { CGFloat($0) } ?? w / 2, py = f["PivotY"].map { CGFloat($0) } ?? h / 2
            var t = CGAffineTransform(translationX: CGFloat(left) + CGFloat(float("TranslationX")), y: CGFloat(top) + CGFloat(float("TranslationY")))
            let sx = CGFloat(float("ScaleX")), sy = CGFloat(float("ScaleY")), rot = CGFloat(float("Rotation"))
            if sx != 1 || sy != 1 || rot != 0 {
                t = t.translatedBy(x: px, y: py).rotated(by: rot * .pi / 180).scaledBy(x: sx, y: sy).translatedBy(x: -px, y: -py)
            }
            return t
        }
        func draw(_ ctx: CGContext) {
            ctx.saveGState()
            ctx.concatenate(transform)
            let w = CGFloat(right - left), h = CGFloat(bottom - top)
            if b["ClipToBounds"] ?? true { ctx.clip(to: clip ?? CGRect(x: 0, y: 0, width: w, height: h)) }
            if b["ClipToOutline"] == true, let (r, rad) = outlineRound { ctx.addPath(CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)); ctx.clip() }
            let alpha = CGFloat(float("Alpha"))
            if alpha < 1 { ctx.setAlpha(alpha); ctx.beginTransparencyLayer(auxiliaryInfo: nil) }
            for op in list.ops { op(ctx) }
            if alpha < 1 { ctx.endTransparencyLayer() }
            ctx.restoreGState()
        }
    }
    static var nodes = [Int64: Node]()
    static var nextNode: Int64 = 1

    // MARK: paint snapshot

    struct Pen {
        var color: UIColor
        var style = 0            // FILL, STROKE, FILL_AND_STROKE
        var width: CGFloat = 0
        var cap = CGLineCap.butt, join = CGLineJoin.miter
        var font: UIFont
        var align = 0            // LEFT, CENTER, RIGHT
        var underline = false, strike = false
        var blend: CGBlendMode? = nil   // Paint.setBlendMode (CLEAR, SRC, SRC_IN...)
        var shader: Graphics.ShaderModel? = nil   // a gradient fills instead of the color
    }
    /// android.graphics.BlendMode ordinal -> CoreGraphics (nil: plain source-over).
    static func blendMode(_ ord: Int) -> CGBlendMode? {
        switch ord {
        case 0: return .clear
        case 1: return .copy
        case 2: return .destinationOver   // DST: closest available; draws under
        case 4: return .destinationOver
        case 5: return .sourceIn
        case 6: return .destinationIn
        case 7: return .sourceOut
        case 8: return .destinationOut
        case 9: return .sourceAtop
        case 10: return .destinationAtop
        case 11: return .xor
        case 12: return .plusLighter
        case 13, 24: return .multiply
        case 14: return .screen
        case 15: return .overlay
        case 16: return .darken
        case 17: return .lighten
        default: return nil
        }
    }
    static func ordinal(_ v: Value?) -> Int {
        guard let o = v?.obj, let f = o.cls.instanceField("ordinal") else { return 0 }
        return Int(o.prims[f.slot])
    }
    static func color(_ argb: Int32) -> UIColor {
        let c = UInt32(bitPattern: argb)
        return UIColor(red: CGFloat((c >> 16) & 0xff) / 255, green: CGFloat((c >> 8) & 0xff) / 255,
                       blue: CGFloat(c & 0xff) / 255, alpha: CGFloat(c >> 24) / 255)
    }
    static func pen(_ v: Value) -> Pen {
        let p = Graphics.paint(v)
        var color = Int32(bitPattern: 0xff00_0000)
        if let p {
            color = p.color
            // a color filter (PorterDuff / BlendMode SRC_IN tint): its color replaces the paint's, keeping the paint's alpha
            if let cf = p.props["colorFilter"]?.obj, let f = cf.cls.instanceField("mColor") ?? cf.cls.instanceField("color") {
                let fc = UInt32(bitPattern: Int32(truncatingIfNeeded: cf.prims[f.slot]))
                let a = (UInt32(bitPattern: p.color) >> 24) * (fc >> 24) / 255
                color = Int32(bitPattern: (fc & 0x00ff_ffff) | a << 24)
            }
        }
        var pen = Pen(color: Self.color(color), font: TextNatives.font(p))
        pen.style = ordinal(p?.props["style"])
        pen.width = CGFloat(p?.strokeWidth ?? 0)
        pen.cap = [.butt, .round, .square][min(2, ordinal(p?.props["strokeCap"]))]
        pen.join = [.miter, .round, .bevel][min(2, ordinal(p?.props["strokeJoin"]))]
        pen.align = ordinal(p?.props["textAlign"])
        pen.underline = (p?.flags ?? 0) & 0x8 != 0
        pen.strike = (p?.flags ?? 0) & 0x10 != 0
        if let bm = p?.props["blendMode"], bm.obj != nil { pen.blend = blendMode(ordinal(bm)) }
        if let sh = p?.props["shader"]?.obj?.peer as? Graphics.ShaderModel, sh.gradient != nil { pen.shader = sh }
        return pen
    }
    static func paint(_ ctx: CGContext, _ pen: Pen, _ path: CGPath, evenOdd: Bool = false) {
        if let b = pen.blend { ctx.saveGState(); ctx.setBlendMode(b) }
        defer { if pen.blend != nil { ctx.restoreGState() } }
        if pen.style != 1, let sh = pen.shader, let g = sh.gradient {
            ctx.saveGState()
            ctx.addPath(path); ctx.clip(using: evenOdd ? .evenOdd : .winding)
            ctx.setAlpha(pen.color.cgColor.alpha)
            if let m = sh.matrix { ctx.concatenate(m) }
            let opts: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            switch sh.kind {
            case "linear": ctx.drawLinearGradient(g, start: CGPoint(x: sh.points[0], y: sh.points[1]), end: CGPoint(x: sh.points[2], y: sh.points[3]), options: opts)
            case "radial":
                let c = CGPoint(x: sh.points[0], y: sh.points[1])
                ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: sh.points[2], options: opts)
            default:   // sweep: CoreGraphics has none; the conic gradient's average stands in as a radial one
                let c = CGPoint(x: sh.points[0], y: sh.points[1])
                ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: max(path.boundingBox.width, path.boundingBox.height), options: opts)
            }
            ctx.restoreGState()
        } else if pen.style != 1 {
            ctx.addPath(path); ctx.setFillColor(pen.color.cgColor); ctx.fillPath(using: evenOdd ? .evenOdd : .winding)
        }
        if pen.style != 0 {
            ctx.addPath(path); ctx.setStrokeColor(pen.color.cgColor); ctx.setLineWidth(max(pen.width, 1 / UIScreen.main.scale))
            ctx.setLineCap(pen.cap); ctx.setLineJoin(pen.join); ctx.strokePath()
        }
    }
    static func text(_ ctx: CGContext, _ s: String, _ x: CGFloat, _ y: CGFloat, _ pen: Pen) {
        var attrs: [NSAttributedString.Key: Any] = [.font: pen.font, .foregroundColor: pen.color]
        if pen.underline { attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if pen.strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        let str = NSAttributedString(string: s, attributes: attrs)
        var ox = x
        if pen.align != 0 { let w = str.size().width; ox -= pen.align == 1 ? w / 2 : w }
        UIGraphicsPushContext(ctx)
        str.draw(at: CGPoint(x: ox, y: y - pen.font.ascender))
        UIGraphicsPopContext()
    }

    // MARK: argument helpers

    static func fl(_ v: Value) -> CGFloat { CGFloat(v.float) }
    static func rectF(_ v: Value) -> CGRect {
        guard let o = v.obj else { return .zero }
        func f(_ n: String) -> CGFloat { CGFloat(Float(bitPattern: UInt32(truncatingIfNeeded: o.prims[o.cls.instanceField(n)!.slot]))) }
        return CGRect(x: f("left"), y: f("top"), width: f("right") - f("left"), height: f("bottom") - f("top"))
    }
    static func rect(_ v: Value) -> CGRect {
        guard let o = v.obj else { return .zero }
        func f(_ n: String) -> CGFloat { CGFloat(Int32(truncatingIfNeeded: o.prims[o.cls.instanceField(n)!.slot])) }
        return CGRect(x: f("left"), y: f("top"), width: f("right") - f("left"), height: f("bottom") - f("top"))
    }
    static func ltrb(_ a: [Value], _ i: Int) -> CGRect {
        CGRect(x: fl(a[i]), y: fl(a[i + 1]), width: fl(a[i + 2]) - fl(a[i]), height: fl(a[i + 3]) - fl(a[i + 1]))
    }
    static func matrix(_ v: Value) -> CGAffineTransform {
        guard let o = v.obj, let f = o.cls.instanceField("native_instance") else { return .identity }
        let m = MatrixNatives.store[Int64(o.prims[f.slot])] ?? MatrixNatives.identity
        return CGAffineTransform(a: CGFloat(m[0]), b: CGFloat(m[3]), c: CGFloat(m[1]), d: CGFloat(m[4]), tx: CGFloat(m[2]), ty: CGFloat(m[5]))
    }
    static func pathOf(_ v: Value) -> PathModel? { v.obj?.peer as? PathModel }
    static func string(_ vm: VM, _ v: Value, _ lo: Int, _ hi: Int) -> String {
        let units: [UInt16]
        if let arr = v.obj as? JArray { units = arr.prims.map { UInt16(truncatingIfNeeded: $0) } }
        else if let o = v.obj, let s = try? vm.toJavaString(o) { units = Array(s.utf16) }
        else { return "" }
        let l = max(0, min(lo, units.count)), h = max(l, min(hi, units.count))
        return String(utf16CodeUnits: Array(units[l..<h]), count: h - l)
    }
    static func roundRectPath(_ r: CGRect, _ radii: [CGFloat]) -> CGPath {
        // radii: 8 values (x,y) for top-left, top-right, bottom-right, bottom-left
        let p = CGMutablePath()
        func c(_ i: Int) -> CGFloat { min(radii.count > i ? radii[i] : 0, min(r.width, r.height) / 2) }
        let tl = c(0), tr = c(2), br = c(4), bl = c(6)
        p.move(to: CGPoint(x: r.minX + tl, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - tr, y: r.minY))
        if tr > 0 { p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY + tr), radius: tr) }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - br))
        if br > 0 { p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - br, y: r.maxY), radius: br) }
        p.addLine(to: CGPoint(x: r.minX + bl, y: r.maxY))
        if bl > 0 { p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - bl), radius: bl) }
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + tl))
        if tl > 0 { p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.minX + tl, y: r.minY), radius: tl) }
        p.closeSubpath()
        return p
    }
    static func floats(_ v: Value) -> [CGFloat] {
        ((v.obj as? JArray)?.prims ?? []).map { CGFloat(Float(bitPattern: UInt32(truncatingIfNeeded: $0))) }
    }

    // MARK: registration

    static func register(_ fw: Framework) {
        canvas(fw)
        path(fw)
        renderNode(fw)
        paintExtras(fw)
        parentInvalidation(fw)
    }

    private static func canvas(_ fw: Framework) {
        func c(_ v: Value) -> CanvasModel? { v.obj?.peer as? CanvasModel }
        let defineCanvas: (Framework.Def) -> Void = { d in
            d.peer = { CanvasModel() }
            d.m("<init>()V") { _, _ in .void }
            d.m("<init>(\(BITMAP))V") { _, a in c(a[0])?.attach(bitmap: a[1].obj); return .void }
            d.m("setBitmap(\(BITMAP))V") { _, a in c(a[0])?.attach(bitmap: a[1].obj); return .void }
            d.m("getWidth()I") { _, a in .i(c(a[0])?.width ?? 0) }
            d.m("getHeight()I") { _, a in .i(c(a[0])?.height ?? 0) }
            d.m("isHardwareAccelerated()Z") { _, a in .z(c(a[0])?.bitmapContext == nil) }
            d.m("isRecordingFor(Ljava/lang/Object;)Z") { _, _ in .z(false) }
            d.m("getDensity()I") { _, _ in .i(160) }
            d.m("setDensity(I)V") { _, _ in .void }
            d.m("getMaximumBitmapWidth()I") { _, _ in .i(8192) }
            d.m("getMaximumBitmapHeight()I") { _, _ in .i(8192) }
            d.noop("enableZ()V", "disableZ()V", "setDrawFilter(Landroid/graphics/DrawFilter;)V", "insertReorderBarrier()V", "insertInorderBarrier()V")

            // state
            func save(_ m: CanvasModel, layer: CGFloat?) -> Value {
                m.saves.append(layer != nil)
                let alpha = layer
                m.add { ctx in ctx.saveGState(); if let alpha { ctx.setAlpha(alpha); ctx.beginTransparencyLayer(auxiliaryInfo: nil) } }
                return .i(Int32(m.saves.count))
            }
            func restore(_ m: CanvasModel) {
                guard let layer = m.saves.popLast() else { return }
                m.add { ctx in if layer { ctx.endTransparencyLayer() }; ctx.restoreGState() }
            }
            d.m("save()I") { _, a in c(a[0]).map { save($0, layer: nil) } ?? .i(1) }
            d.m("save(I)I") { _, a in c(a[0]).map { save($0, layer: nil) } ?? .i(1) }
            for sig in ["saveLayer(\(RECTF)\(PAINT))I", "saveLayer(\(RECTF)\(PAINT)I)I", "saveLayer(FFFF\(PAINT))I", "saveLayer(FFFF\(PAINT)I)I"] {
                d.m(sig) { _, a in
                    guard let m = c(a[0]) else { return .i(1) }
                    let pi = sig.hasPrefix("saveLayer(F") ? 5 : 2
                    let alpha = Graphics.paint(a[pi]).map { CGFloat(UInt32(bitPattern: $0.color) >> 24) / 255 } ?? 1
                    return save(m, layer: alpha)
                }
            }
            for sig in ["saveLayerAlpha(\(RECTF)I)I", "saveLayerAlpha(\(RECTF)II)I", "saveLayerAlpha(FFFFI)I", "saveLayerAlpha(FFFFII)I"] {
                d.m(sig) { _, a in
                    guard let m = c(a[0]) else { return .i(1) }
                    let ai = sig.hasPrefix("saveLayerAlpha(F") ? 5 : 2
                    return save(m, layer: CGFloat(a[ai].int & 0xff) / 255)
                }
            }
            d.m("restore()V") { _, a in if let m = c(a[0]) { restore(m) }; return .void }
            d.m("restoreToCount(I)V") { _, a in
                if let m = c(a[0]) { while m.saves.count >= max(1, Int(a[1].int)) { restore(m) } }
                return .void
            }
            d.m("getSaveCount()I") { _, a in .i(Int32((c(a[0])?.saves.count ?? 0) + 1)) }
            d.m("translate(FF)V") { _, a in let (x, y) = (fl(a[1]), fl(a[2])); c(a[0])?.add { $0.translateBy(x: x, y: y) }; return .void }
            d.m("scale(FF)V") { _, a in let (x, y) = (fl(a[1]), fl(a[2])); c(a[0])?.add { $0.scaleBy(x: x, y: y) }; return .void }
            d.m("scale(FFFF)V") { _, a in
                let (x, y, px, py) = (fl(a[1]), fl(a[2]), fl(a[3]), fl(a[4]))
                c(a[0])?.add { $0.translateBy(x: px, y: py); $0.scaleBy(x: x, y: y); $0.translateBy(x: -px, y: -py) }; return .void
            }
            d.m("rotate(F)V") { _, a in let r = fl(a[1]) * .pi / 180; c(a[0])?.add { $0.rotate(by: r) }; return .void }
            d.m("rotate(FFF)V") { _, a in
                let (r, px, py) = (fl(a[1]) * .pi / 180, fl(a[2]), fl(a[3]))
                c(a[0])?.add { $0.translateBy(x: px, y: py); $0.rotate(by: r); $0.translateBy(x: -px, y: -py) }; return .void
            }
            d.m("skew(FF)V") { _, a in
                let t = CGAffineTransform(a: 1, b: fl(a[2]), c: fl(a[1]), d: 1, tx: 0, ty: 0); c(a[0])?.add { $0.concatenate(t) }; return .void
            }
            d.m("concat(\(MATRIX))V") { _, a in let t = matrix(a[1]); c(a[0])?.add { $0.concatenate(t) }; return .void }
            d.m("setMatrix(\(MATRIX))V") { _, a in let t = matrix(a[1]); c(a[0])?.add { $0.concatenate(t) }; return .void }
            // clips (Region.Op: DIFFERENCE 0, INTERSECT 1)
            func clip(_ m: CanvasModel?, _ r: CGRect, out: Bool) {
                m?.add { ctx in
                    if out {
                        let p = CGMutablePath(); p.addRect(ctx.boundingBoxOfClipPath.union(r)); p.addRect(r)
                        ctx.addPath(p); ctx.clip(using: .evenOdd)
                    } else { ctx.clip(to: r) }
                }
            }
            for (sig, kind) in [("clipRect(\(RECTF))Z", 0), ("clipRect(\(RECT))Z", 1), ("clipRect(FFFF)Z", 2), ("clipRect(IIII)Z", 3)] {
                d.m(sig) { _, a in
                    let r = kind == 0 ? rectF(a[1]) : kind == 1 ? rect(a[1]) : kind == 2 ? ltrb(a, 1)
                        : CGRect(x: CGFloat(a[1].int), y: CGFloat(a[2].int), width: CGFloat(a[3].int - a[1].int), height: CGFloat(a[4].int - a[2].int))
                    clip(c(a[0]), r, out: false); return .z(true)
                }
            }
            for (sig, kind) in [("clipOutRect(\(RECTF))Z", 0), ("clipOutRect(\(RECT))Z", 1), ("clipOutRect(FFFF)Z", 2), ("clipOutRect(IIII)Z", 3)] {
                d.m(sig) { _, a in
                    let r = kind == 0 ? rectF(a[1]) : kind == 1 ? rect(a[1]) : kind == 2 ? ltrb(a, 1)
                        : CGRect(x: CGFloat(a[1].int), y: CGFloat(a[2].int), width: CGFloat(a[3].int - a[1].int), height: CGFloat(a[4].int - a[2].int))
                    clip(c(a[0]), r, out: true); return .z(true)
                }
            }
            d.m("clipRect(FFFFLandroid/graphics/Region$Op;)Z") { _, a in clip(c(a[0]), ltrb(a, 1), out: ordinal(a[5]) == 0); return .z(true) }
            d.m("clipRect(\(RECTF)Landroid/graphics/Region$Op;)Z") { _, a in clip(c(a[0]), rectF(a[1]), out: ordinal(a[2]) == 0); return .z(true) }
            func clipPath(_ m: CanvasModel?, _ pm: PathModel?, out: Bool) {
                guard let pm else { return }
                let p = pm.path.copy()!, eo = pm.evenOdd
                m?.add { ctx in
                    if out {
                        let q = CGMutablePath(); q.addRect(ctx.boundingBoxOfClipPath.union(p.boundingBox)); q.addPath(p)
                        ctx.addPath(q); ctx.clip(using: .evenOdd)
                    } else { ctx.addPath(p); ctx.clip(using: eo ? .evenOdd : .winding) }
                }
            }
            d.m("clipPath(\(PATH))Z") { _, a in clipPath(c(a[0]), pathOf(a[1]), out: false); return .z(true) }
            d.m("clipOutPath(\(PATH))Z") { _, a in clipPath(c(a[0]), pathOf(a[1]), out: true); return .z(true) }
            d.m("clipPath(\(PATH)Landroid/graphics/Region$Op;)Z") { _, a in clipPath(c(a[0]), pathOf(a[1]), out: ordinal(a[2]) == 0); return .z(true) }
            d.m("getClipBounds(\(RECT))Z") { _, a in
                guard let r = a[1].obj, let m = c(a[0]) else { return .z(false) }
                r.setInt("left", 0); r.setInt("top", 0); r.setInt("right", m.width > 0 ? m.width : 100_000); r.setInt("bottom", m.height > 0 ? m.height : 100_000)
                return .z(true)
            }
            d.m("quickReject(FFFF)Z") { _, _ in .z(false) }
            d.m("quickReject(\(RECTF))Z") { _, _ in .z(false) }
            d.m("quickReject(\(PATH))Z") { _, _ in .z(false) }
            d.m("quickReject(FFFFLandroid/graphics/Canvas$EdgeType;)Z") { _, _ in .z(false) }
            d.m("quickReject(\(RECTF)Landroid/graphics/Canvas$EdgeType;)Z") { _, _ in .z(false) }

            // drawing
            func shape(_ m: CanvasModel?, _ path: CGPath, _ p: Value, evenOdd: Bool = false) {
                let pen = pen(p); m?.add { ctx in paint(ctx, pen, path, evenOdd: evenOdd) }
            }
            d.m("drawColor(I)V") { _, a in
                let col = color(a[1].int); c(a[0])?.add { ctx in ctx.setFillColor(col.cgColor); ctx.fill(ctx.boundingBoxOfClipPath) }; return .void
            }
            for sig in ["drawColor(ILandroid/graphics/PorterDuff$Mode;)V", "drawColor(ILandroid/graphics/BlendMode;)V", "drawColor(J)V", "drawARGB(IIII)V", "drawRGB(III)V"] {
                d.m(sig) { _, a in
                    var argb = a[1].int
                    if sig.hasPrefix("drawARGB") { argb = Int32(bitPattern: UInt32(a[1].int & 0xff) << 24 | UInt32(a[2].int & 0xff) << 16 | UInt32(a[3].int & 0xff) << 8 | UInt32(a[4].int & 0xff)) }
                    if sig.hasPrefix("drawRGB") { argb = Int32(bitPattern: 0xff00_0000 | UInt32(a[1].int & 0xff) << 16 | UInt32(a[2].int & 0xff) << 8 | UInt32(a[3].int & 0xff)) }
                    let mode = sig.contains("Mode") ? ordinal(a[2]) : -1
                    let col = color(argb)
                    c(a[0])?.add { ctx in
                        if mode == 0 { ctx.clear(ctx.boundingBoxOfClipPath); return }   // CLEAR
                        if mode == 1 || mode == 2 && sig.contains("BlendMode") { ctx.setBlendMode(.copy) }
                        ctx.setFillColor(col.cgColor); ctx.fill(ctx.boundingBoxOfClipPath); ctx.setBlendMode(.normal)
                    }
                    return .void
                }
            }
            d.m("drawPaint(\(PAINT))V") { _, a in
                let pen = pen(a[1]); c(a[0])?.add { ctx in ctx.setFillColor(pen.color.cgColor); ctx.fill(ctx.boundingBoxOfClipPath) }; return .void
            }
            d.m("drawRect(FFFF\(PAINT))V") { _, a in shape(c(a[0]), CGPath(rect: ltrb(a, 1), transform: nil), a[5]); return .void }
            d.m("drawRect(\(RECTF)\(PAINT))V") { _, a in shape(c(a[0]), CGPath(rect: rectF(a[1]), transform: nil), a[2]); return .void }
            d.m("drawRect(\(RECT)\(PAINT))V") { _, a in shape(c(a[0]), CGPath(rect: rect(a[1]), transform: nil), a[2]); return .void }
            func rr(_ r: CGRect, _ rx: CGFloat, _ ry: CGFloat) -> CGPath {
                let rx = min(max(0, rx), r.width / 2), ry = min(max(0, ry), r.height / 2)
                return r.width > 0 && r.height > 0 ? CGPath(roundedRect: r, cornerWidth: rx, cornerHeight: ry, transform: nil) : CGPath(rect: r, transform: nil)
            }
            d.m("drawRoundRect(FFFFFF\(PAINT))V") { _, a in shape(c(a[0]), rr(ltrb(a, 1), fl(a[5]), fl(a[6])), a[7]); return .void }
            d.m("drawRoundRect(\(RECTF)FF\(PAINT))V") { _, a in shape(c(a[0]), rr(rectF(a[1]), fl(a[2]), fl(a[3])), a[4]); return .void }
            d.m("drawDoubleRoundRect(\(RECTF)FF\(RECTF)FF\(PAINT))V") { _, a in
                let p = CGMutablePath(); p.addPath(rr(rectF(a[1]), fl(a[2]), fl(a[3]))); p.addPath(rr(rectF(a[4]), fl(a[5]), fl(a[6])))
                shape(c(a[0]), p, a[7], evenOdd: true); return .void
            }
            d.m("drawOval(FFFF\(PAINT))V") { _, a in shape(c(a[0]), CGPath(ellipseIn: ltrb(a, 1), transform: nil), a[5]); return .void }
            d.m("drawOval(\(RECTF)\(PAINT))V") { _, a in shape(c(a[0]), CGPath(ellipseIn: rectF(a[1]), transform: nil), a[2]); return .void }
            d.m("drawCircle(FFF\(PAINT))V") { _, a in
                let r = fl(a[3]); shape(c(a[0]), CGPath(ellipseIn: CGRect(x: fl(a[1]) - r, y: fl(a[2]) - r, width: 2 * r, height: 2 * r), transform: nil), a[4])
                return .void
            }
            func arc(_ r: CGRect, _ start: CGFloat, _ sweep: CGFloat, _ center: Bool) -> CGPath {
                let p = CGMutablePath(), cx = r.midX, cy = r.midY
                var t = CGAffineTransform(translationX: cx, y: cy).scaledBy(x: r.width / 2, y: max(r.height, 0.0001) / 2)
                if center { p.move(to: CGPoint(x: cx, y: cy)) }
                p.addArc(center: .zero, radius: 1, startAngle: start * .pi / 180, endAngle: (start + sweep) * .pi / 180, clockwise: sweep < 0, transform: t)
                if center { p.closeSubpath() }
                t = .identity
                return p
            }
            d.m("drawArc(FFFFFFZ\(PAINT))V") { _, a in shape(c(a[0]), arc(ltrb(a, 1), fl(a[5]), fl(a[6]), a[7].bool), a[8]); return .void }
            d.m("drawArc(\(RECTF)FFZ\(PAINT))V") { _, a in shape(c(a[0]), arc(rectF(a[1]), fl(a[2]), fl(a[3]), a[4].bool), a[5]); return .void }
            d.m("drawLine(FFFF\(PAINT))V") { _, a in
                var pen = pen(a[5]); pen.style = 1
                let (x0, y0, x1, y1) = (fl(a[1]), fl(a[2]), fl(a[3]), fl(a[4]))
                c(a[0])?.add { ctx in let p = CGMutablePath(); p.move(to: CGPoint(x: x0, y: y0)); p.addLine(to: CGPoint(x: x1, y: y1)); paint(ctx, pen, p) }
                return .void
            }
            for sig in ["drawLines([F\(PAINT))V", "drawLines([FII\(PAINT))V"] {
                d.m(sig) { _, a in
                    var pts = floats(a[1]); var pen = pen(a[a.count - 1]); pen.style = 1
                    if a.count == 5 { let o = Int(a[2].int), n = Int(a[3].int); pts = Array(pts[max(0, o)..<min(pts.count, o + n)]) }
                    let p = CGMutablePath()
                    var k = 0
                    while k + 3 < pts.count { p.move(to: CGPoint(x: pts[k], y: pts[k + 1])); p.addLine(to: CGPoint(x: pts[k + 2], y: pts[k + 3])); k += 4 }
                    c(a[0])?.add { ctx in paint(ctx, pen, p) }
                    return .void
                }
            }
            d.m("drawPoint(FF\(PAINT))V") { _, a in
                let pen = pen(a[3]), w = max(pen.width, 1), x = fl(a[1]), y = fl(a[2])
                c(a[0])?.add { ctx in
                    ctx.setFillColor(pen.color.cgColor)
                    if pen.cap == .round { ctx.fillEllipse(in: CGRect(x: x - w / 2, y: y - w / 2, width: w, height: w)) }
                    else { ctx.fill(CGRect(x: x - w / 2, y: y - w / 2, width: w, height: w)) }
                }
                return .void
            }
            for sig in ["drawPoints([F\(PAINT))V", "drawPoints([FII\(PAINT))V"] {
                d.m(sig) { _, a in
                    let pts = floats(a[1]), pen = pen(a[a.count - 1]), w = max(pen.width, 1)
                    c(a[0])?.add { ctx in
                        ctx.setFillColor(pen.color.cgColor)
                        var k = 0
                        while k + 1 < pts.count {
                            let r = CGRect(x: pts[k] - w / 2, y: pts[k + 1] - w / 2, width: w, height: w)
                            if pen.cap == .round { ctx.fillEllipse(in: r) } else { ctx.fill(r) }
                            k += 2
                        }
                    }
                    return .void
                }
            }
            d.m("drawPath(\(PATH)\(PAINT))V") { _, a in
                guard let pm = pathOf(a[1]) else { return .void }
                shape(c(a[0]), pm.path.copy()!, a[2], evenOdd: pm.evenOdd); return .void
            }
            // text: y is the baseline
            func drawText(_ vm: VM, _ a: [Value], _ s: String, _ x: Value, _ y: Value, _ p: Value) {
                let pen = pen(p), (px, py) = (fl(x), fl(y))
                c(a[0])?.add { ctx in text(ctx, s, px, py, pen) }
            }
            d.m("drawText(\(S)FF\(PAINT))V") { vm, a in drawText(vm, a, vm.str(a[1]) ?? "", a[2], a[3], a[4]); return .void }
            d.m("drawText(\(S)IIFF\(PAINT))V") { vm, a in drawText(vm, a, string(vm, a[1], Int(a[2].int), Int(a[3].int)), a[4], a[5], a[6]); return .void }
            d.m("drawText(\(CS)IIFF\(PAINT))V") { vm, a in drawText(vm, a, string(vm, a[1], Int(a[2].int), Int(a[3].int)), a[4], a[5], a[6]); return .void }
            d.m("drawText([CIIFF\(PAINT))V") { vm, a in drawText(vm, a, string(vm, a[1], Int(a[2].int), Int(a[2].int + a[3].int)), a[4], a[5], a[6]); return .void }
            d.m("drawTextRun([CIIIIFFZ\(PAINT))V") { vm, a in drawText(vm, a, string(vm, a[1], Int(a[2].int), Int(a[2].int + a[3].int)), a[6], a[7], a[9]); return .void }
            d.m("drawTextRun(\(CS)IIIIFFZ\(PAINT))V") { vm, a in drawText(vm, a, string(vm, a[1], Int(a[2].int), Int(a[3].int)), a[6], a[7], a[9]); return .void }
            d.m("drawTextRun(Landroid/graphics/text/MeasuredText;IIIIFFZ\(PAINT))V") { _, _ in .void }
            d.m("drawTextOnPath(\(S)\(PATH)FF\(PAINT))V") { _, _ in .void }
            // bitmaps
            func image(_ v: Value) -> CGImage? { (v.obj?.peer as? Graphics.BitmapModel)?.image?.cgImage }
            func blit(_ m: CanvasModel?, _ img: CGImage?, _ dst: CGRect, _ src: CGRect?, _ p: Value) {
                guard let img else { return }
                let alpha = Graphics.paint(p).map { CGFloat(UInt32(bitPattern: $0.color) >> 24) / 255 } ?? 1
                let part = src.flatMap { img.cropping(to: $0) } ?? img
                // a tint color filter (SRC_IN): the image's alpha masks the filter color
                var tint: UIColor?
                if let cf = Graphics.paint(p)?.props["colorFilter"]?.obj, let f = cf.cls.instanceField("mColor") ?? cf.cls.instanceField("color") {
                    tint = color(Int32(truncatingIfNeeded: cf.prims[f.slot]))
                }
                let blend = p.obj == nil ? nil : pen(p).blend
                m?.add { ctx in
                    ctx.saveGState(); ctx.setAlpha(alpha)
                    if let blend { ctx.setBlendMode(blend) }
                    ctx.translateBy(x: dst.minX, y: dst.maxY); ctx.scaleBy(x: 1, y: -1)
                    let r = CGRect(origin: .zero, size: dst.size)
                    if let tint {
                        ctx.clip(to: r, mask: part); ctx.setFillColor(tint.cgColor); ctx.fill(r)
                    } else {
                        ctx.draw(part, in: r)
                    }
                    ctx.restoreGState()
                }
            }
            d.m("drawBitmap(\(BITMAP)FF\(PAINT))V") { _, a in
                let img = image(a[1]); blit(c(a[0]), img, CGRect(x: fl(a[2]), y: fl(a[3]), width: CGFloat(img?.width ?? 0), height: CGFloat(img?.height ?? 0)), nil, a[4]); return .void
            }
            d.m("drawBitmap(\(BITMAP)\(RECT)\(RECTF)\(PAINT))V") { _, a in blit(c(a[0]), image(a[1]), rectF(a[3]), a[2].obj == nil ? nil : rect(a[2]), a[4]); return .void }
            d.m("drawBitmap(\(BITMAP)\(RECT)\(RECT)\(PAINT))V") { _, a in blit(c(a[0]), image(a[1]), rect(a[3]), a[2].obj == nil ? nil : rect(a[2]), a[4]); return .void }
            d.m("drawBitmap(\(BITMAP)\(MATRIX)\(PAINT))V") { _, a in
                guard let img = image(a[1]) else { return .void }
                let t = matrix(a[2]), m = c(a[0])
                m?.add { ctx in
                    ctx.saveGState(); ctx.concatenate(t); ctx.translateBy(x: 0, y: CGFloat(img.height)); ctx.scaleBy(x: 1, y: -1)
                    ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height)); ctx.restoreGState()
                }
                return .void
            }
            d.m("drawRenderNode(\(NODE))V") { _, a in
                guard let o = a[1].obj, let f = o.cls.instanceField("mNativeRenderNode"), let node = nodes[Int64(o.prims[f.slot])] else { return .void }
                c(a[0])?.add { ctx in node.draw(ctx) }
                return .void
            }
            d.m("drawPicture(Landroid/graphics/Picture;)V") { _, _ in .void }
            d.m("drawVertices(Landroid/graphics/Canvas$VertexMode;I[FI[FI[II[SII\(PAINT))V") { _, _ in .void }
        }
        fw.define(CANVAS, "Ljava/lang/Object;", defineCanvas)
        // HWUI's recording canvases are plain recording canvases here (their boot DEX versions call native drawing)
        fw.define("Landroid/graphics/BaseRecordingCanvas;", CANVAS) { _ in }
        fw.define("Landroid/graphics/RecordingCanvas;", "Landroid/graphics/BaseRecordingCanvas;") { _ in }
    }

    private static func path(_ fw: Framework) {
        func p(_ v: Value) -> PathModel? { v.obj?.peer as? PathModel }
        func dirCW(_ v: Value) -> Bool { ordinal(v) == 0 }
        fw.enumeration("Landroid/graphics/Path$Op;", ["DIFFERENCE", "INTERSECT", "UNION", "XOR", "REVERSE_DIFFERENCE"])
        fw.define(PATH, "Ljava/lang/Object;") { d in
            d.peer = { PathModel() }
            d.m("<init>()V") { _, _ in .void }
            d.m("<init>(\(PATH))V") { _, a in if let s = p(a[1]), let m = p(a[0]) { m.path = s.path.mutableCopy()!; m.evenOdd = s.evenOdd }; return .void }
            d.m("set(\(PATH))V") { _, a in if let s = p(a[1]), let m = p(a[0]) { m.path = s.path.mutableCopy()!; m.evenOdd = s.evenOdd }; return .void }
            d.m("reset()V") { _, a in p(a[0])?.path = CGMutablePath(); p(a[0])?.evenOdd = false; return .void }
            d.m("rewind()V") { _, a in p(a[0])?.path = CGMutablePath(); return .void }
            d.m("isEmpty()Z") { _, a in .z(p(a[0])?.path.isEmpty ?? true) }
            d.m("isConvex()Z") { _, _ in .z(true) }
            d.m("isRect(\(RECTF))Z") { _, _ in .z(false) }
            d.m("isInverseFillType()Z") { _, a in .z(p(a[0])?.inverse ?? false) }
            d.m("incReserve(I)V") { _, _ in .void }
            d.m("getGenerationId()I") { _, _ in .i(0) }
            d.m("setFillType(Landroid/graphics/Path$FillType;)V") { _, a in
                let o = ordinal(a[1]); p(a[0])?.evenOdd = o == 1 || o == 3; p(a[0])?.inverse = o >= 2; return .void
            }
            d.m("getFillType()Landroid/graphics/Path$FillType;") { vm, a in
                let o = (p(a[0])?.evenOdd == true ? 1 : 0) + (p(a[0])?.inverse == true ? 2 : 0)
                let c = try vm.cls("Landroid/graphics/Path$FillType;"); try vm.ensureInit(c)
                let all = try vm.callStatic(c, "values", "()[Landroid/graphics/Path$FillType;").obj as? JArray
                return .ref(all?.refs[o])
            }
            func cur(_ m: PathModel) -> CGPoint { m.path.isEmpty ? .zero : m.path.currentPoint }
            d.m("moveTo(FF)V") { _, a in p(a[0])?.path.move(to: CGPoint(x: fl(a[1]), y: fl(a[2]))); return .void }
            d.m("lineTo(FF)V") { _, a in
                guard let m = p(a[0]) else { return .void }
                if m.path.isEmpty { m.path.move(to: .zero) }
                m.path.addLine(to: CGPoint(x: fl(a[1]), y: fl(a[2]))); return .void
            }
            d.m("rMoveTo(FF)V") { _, a in guard let m = p(a[0]) else { return .void }; let c0 = cur(m); m.path.move(to: CGPoint(x: c0.x + fl(a[1]), y: c0.y + fl(a[2]))); return .void }
            d.m("rLineTo(FF)V") { _, a in
                guard let m = p(a[0]) else { return .void }
                if m.path.isEmpty { m.path.move(to: .zero) }
                let c0 = cur(m); m.path.addLine(to: CGPoint(x: c0.x + fl(a[1]), y: c0.y + fl(a[2]))); return .void
            }
            d.m("quadTo(FFFF)V") { _, a in
                guard let m = p(a[0]) else { return .void }
                if m.path.isEmpty { m.path.move(to: .zero) }
                m.path.addQuadCurve(to: CGPoint(x: fl(a[3]), y: fl(a[4])), control: CGPoint(x: fl(a[1]), y: fl(a[2]))); return .void
            }
            d.m("rQuadTo(FFFF)V") { _, a in
                guard let m = p(a[0]) else { return .void }
                if m.path.isEmpty { m.path.move(to: .zero) }
                let c0 = cur(m)
                m.path.addQuadCurve(to: CGPoint(x: c0.x + fl(a[3]), y: c0.y + fl(a[4])), control: CGPoint(x: c0.x + fl(a[1]), y: c0.y + fl(a[2]))); return .void
            }
            d.m("cubicTo(FFFFFF)V") { _, a in
                guard let m = p(a[0]) else { return .void }
                if m.path.isEmpty { m.path.move(to: .zero) }
                m.path.addCurve(to: CGPoint(x: fl(a[5]), y: fl(a[6])), control1: CGPoint(x: fl(a[1]), y: fl(a[2])), control2: CGPoint(x: fl(a[3]), y: fl(a[4])))
                return .void
            }
            d.m("rCubicTo(FFFFFF)V") { _, a in
                guard let m = p(a[0]) else { return .void }
                if m.path.isEmpty { m.path.move(to: .zero) }
                let c0 = cur(m)
                m.path.addCurve(to: CGPoint(x: c0.x + fl(a[5]), y: c0.y + fl(a[6])), control1: CGPoint(x: c0.x + fl(a[1]), y: c0.y + fl(a[2])),
                                control2: CGPoint(x: c0.x + fl(a[3]), y: c0.y + fl(a[4])))
                return .void
            }
            func arcTo(_ m: PathModel?, _ r: CGRect, _ start: CGFloat, _ sweep: CGFloat, _ forceMove: Bool) {
                guard let m else { return }
                let t = CGAffineTransform(translationX: r.midX, y: r.midY).scaledBy(x: r.width / 2, y: max(r.height, 0.0001) / 2)
                let s = start * .pi / 180
                let first = CGPoint(x: cos(s), y: sin(s)).applying(t)
                if forceMove || m.path.isEmpty { m.path.move(to: first) } else { m.path.addLine(to: first) }
                m.path.addArc(center: .zero, radius: 1, startAngle: s, endAngle: s + sweep * .pi / 180, clockwise: sweep < 0, transform: t)
            }
            d.m("arcTo(\(RECTF)FFZ)V") { _, a in arcTo(p(a[0]), rectF(a[1]), fl(a[2]), fl(a[3]), a[4].bool); return .void }
            d.m("arcTo(\(RECTF)FF)V") { _, a in arcTo(p(a[0]), rectF(a[1]), fl(a[2]), fl(a[3]), false); return .void }
            d.m("arcTo(FFFFFFZ)V") { _, a in arcTo(p(a[0]), ltrb(a, 1), fl(a[5]), fl(a[6]), a[7].bool); return .void }
            d.m("addArc(\(RECTF)FF)V") { _, a in arcTo(p(a[0]), rectF(a[1]), fl(a[2]), fl(a[3]), true); return .void }
            d.m("addArc(FFFFFF)V") { _, a in arcTo(p(a[0]), ltrb(a, 1), fl(a[5]), fl(a[6]), true); return .void }
            d.m("close()V") { _, a in if let m = p(a[0]), !m.path.isEmpty { m.path.closeSubpath() }; return .void }
            d.m("addRect(FFFFLandroid/graphics/Path$Direction;)V") { _, a in p(a[0])?.path.addRect(ltrb(a, 1)); return .void }
            d.m("addRect(\(RECTF)Landroid/graphics/Path$Direction;)V") { _, a in p(a[0])?.path.addRect(rectF(a[1])); return .void }
            d.m("addOval(FFFFLandroid/graphics/Path$Direction;)V") { _, a in p(a[0])?.path.addEllipse(in: ltrb(a, 1)); return .void }
            d.m("addOval(\(RECTF)Landroid/graphics/Path$Direction;)V") { _, a in p(a[0])?.path.addEllipse(in: rectF(a[1])); return .void }
            d.m("addCircle(FFFLandroid/graphics/Path$Direction;)V") { _, a in
                let r = fl(a[3]); p(a[0])?.path.addEllipse(in: CGRect(x: fl(a[1]) - r, y: fl(a[2]) - r, width: 2 * r, height: 2 * r)); return .void
            }
            d.m("addRoundRect(\(RECTF)FFLandroid/graphics/Path$Direction;)V") { _, a in
                let rx = fl(a[2]), ry = fl(a[3]); p(a[0])?.path.addPath(roundRectPath(rectF(a[1]), [rx, ry, rx, ry, rx, ry, rx, ry])); return .void
            }
            d.m("addRoundRect(FFFFFFLandroid/graphics/Path$Direction;)V") { _, a in
                let rx = fl(a[5]), ry = fl(a[6]); p(a[0])?.path.addPath(roundRectPath(ltrb(a, 1), [rx, ry, rx, ry, rx, ry, rx, ry])); return .void
            }
            d.m("addRoundRect(\(RECTF)[FLandroid/graphics/Path$Direction;)V") { _, a in p(a[0])?.path.addPath(roundRectPath(rectF(a[1]), floats(a[2]))); return .void }
            d.m("addRoundRect(FFFF[FLandroid/graphics/Path$Direction;)V") { _, a in p(a[0])?.path.addPath(roundRectPath(ltrb(a, 1), floats(a[5]))); return .void }
            d.m("addPath(\(PATH))V") { _, a in if let s = p(a[1]) { p(a[0])?.path.addPath(s.path) }; return .void }
            d.m("addPath(\(PATH)FF)V") { _, a in if let s = p(a[1]) { p(a[0])?.path.addPath(s.path, transform: CGAffineTransform(translationX: fl(a[2]), y: fl(a[3]))) }; return .void }
            d.m("addPath(\(PATH)\(MATRIX))V") { _, a in if let s = p(a[1]) { p(a[0])?.path.addPath(s.path, transform: matrix(a[2])) }; return .void }
            d.m("offset(FF)V") { _, a in
                guard let m = p(a[0]) else { return .void }
                var t = CGAffineTransform(translationX: fl(a[1]), y: fl(a[2])); m.path = m.path.mutableCopy(using: &t)!; return .void
            }
            d.m("offset(FF\(PATH))V") { _, a in
                guard let m = p(a[0]) else { return .void }
                var t = CGAffineTransform(translationX: fl(a[1]), y: fl(a[2]))
                let out = p(a[3]) ?? m; out.path = m.path.mutableCopy(using: &t)!; return .void
            }
            d.m("transform(\(MATRIX))V") { _, a in
                guard let m = p(a[0]) else { return .void }
                var t = matrix(a[1]); m.path = m.path.mutableCopy(using: &t)!; return .void
            }
            d.m("transform(\(MATRIX)\(PATH))V") { _, a in
                guard let m = p(a[0]) else { return .void }
                var t = matrix(a[1]); let out = p(a[2]) ?? m; out.path = m.path.mutableCopy(using: &t)!; return .void
            }
            d.m("setLastPoint(FF)V") { _, a in p(a[0])?.path.addLine(to: CGPoint(x: fl(a[1]), y: fl(a[2]))); return .void }
            d.m("computeBounds(\(RECTF)Z)V") { _, a in
                guard let r = a[1].obj else { return .void }
                let b = p(a[0])?.path.boundingBoxOfPath ?? .zero, e = b.isNull ? .zero : b
                AndroidConfig.setFloat(r, "left", Float(e.minX)); AndroidConfig.setFloat(r, "top", Float(e.minY))
                AndroidConfig.setFloat(r, "right", Float(e.maxX)); AndroidConfig.setFloat(r, "bottom", Float(e.maxY))
                return .void
            }
            func op(_ dst: PathModel?, _ a: CGPath, _ b: CGPath, _ kind: Int) {
                guard let dst else { return }
                let out = CGMutablePath()
                switch kind {
                case 0: out.addPath(a.subtracting(b))
                case 1: out.addPath(a.intersection(b))
                case 2: out.addPath(a.union(b))
                case 3: out.addPath(a.symmetricDifference(b))
                default: out.addPath(b.subtracting(a))
                }
                dst.path = out
            }
            d.m("op(\(PATH)Landroid/graphics/Path$Op;)Z") { _, a in
                guard let m = p(a[0]), let o = p(a[1]) else { return .z(false) }
                op(m, m.path.copy()!, o.path, ordinal(a[2])); return .z(true)
            }
            d.m("op(\(PATH)\(PATH)Landroid/graphics/Path$Op;)Z") { _, a in
                guard let x = p(a[1]), let y = p(a[2]) else { return .z(false) }
                op(p(a[0]), x.path.copy()!, y.path.copy()!, ordinal(a[3])); return .z(true)
            }
            d.m("approximate(F)[F") { vm, _ in .ref(try vm.newArray("[F", 0)) }
        }
        fw.enumeration("Landroid/graphics/Path$FillType;", ["WINDING", "EVEN_ODD", "INVERSE_WINDING", "INVERSE_EVEN_ODD"])
        fw.enumeration("Landroid/graphics/Path$Direction;", ["CW", "CCW"])
    }

    private static func renderNode(_ fw: Framework) {
        _ = fw.overlay(NODE) { d in
            func n(_ v: Value) -> Node? { nodes[v.long] }
            func node(_ o: JObject?) -> Node? {
                guard let o, let f = o.cls.instanceField("mNativeRenderNode") else { return nil }
                return nodes[Int64(o.prims[f.slot])]
            }
            d.s("nCreate(\(S))J") { _, _ in nextNode += 1; nodes[nextNode] = Node(); return .j(nextNode) }
            d.s("nGetNativeFinalizer()J") { _, _ in .j(0) }
            d.s("nIsValid(J)Z") { _, a in .z(n(a[0])?.hasList ?? false) }
            d.s("nDiscardDisplayList(J)V") { _, a in n(a[0])?.list = DisplayList(); n(a[0])?.hasList = false; return .void }
            d.s("nOutput(J)V") { _, _ in .void }
            d.s("nGetUniqueId(J)J") { _, a in a[0] }
            d.s("nGetUsageSize(J)I") { _, _ in .i(0) }
            d.s("nGetAllocatedSize(J)I") { _, _ in .i(0) }
            d.s("nSetLeftTopRightBottom(JIIII)Z") { _, a in
                guard let x = n(a[0]) else { return .z(false) }
                x.left = a[1].int; x.top = a[2].int; x.right = a[3].int; x.bottom = a[4].int; return .z(true)
            }
            for (k, path) in [("Left", \Node.left), ("Top", \Node.top), ("Right", \Node.right), ("Bottom", \Node.bottom)] {
                d.s("nSet\(k)(JI)Z") { _, a in n(a[0])?[keyPath: path] = a[1].int; return .z(true) }
                d.s("nGet\(k)(J)I") { _, a in .i(n(a[0])?[keyPath: path] ?? 0) }
            }
            d.s("nGetWidth(J)I") { _, a in .i(n(a[0]).map { $0.right - $0.left } ?? 0) }
            d.s("nGetHeight(J)I") { _, a in .i(n(a[0]).map { $0.bottom - $0.top } ?? 0) }
            d.s("nOffsetLeftAndRight(JI)Z") { _, a in if let x = n(a[0]) { x.left += a[1].int; x.right += a[1].int }; return .z(true) }
            d.s("nOffsetTopAndBottom(JI)Z") { _, a in if let x = n(a[0]) { x.top += a[1].int; x.bottom += a[1].int }; return .z(true) }
            for k in ["Alpha", "Elevation", "TranslationX", "TranslationY", "TranslationZ", "Rotation", "RotationX", "RotationY",
                      "ScaleX", "ScaleY", "PivotX", "PivotY", "CameraDistance"] {
                d.s("nSet\(k)(JF)Z") { _, a in n(a[0])?.f[k] = a[1].float; return .z(true) }
                d.s("nGet\(k)(J)F") { _, a in .f(n(a[0])?.float(k) ?? 0) }
            }
            for k in ["ClipToBounds", "ClipToOutline", "HasOverlappingRendering", "AllowForceDark", "ProjectBackwards", "ProjectionReceiver"] {
                d.s("nSet\(k)(JZ)Z") { _, a in n(a[0])?.b[k] = a[1].bool; return .z(true) }
                d.s("nGet\(k)(J)Z") { _, a in .z(n(a[0])?.b[k] ?? (k == "ClipToBounds" || k == "HasOverlappingRendering")) }
            }
            for k in ["AmbientShadowColor", "SpotShadowColor", "LayerType"] {
                d.s("nSet\(k)(JI)Z") { _, a in n(a[0])?.i[k] = a[1].int; return .z(true) }
                d.s("nGet\(k)(J)I") { _, a in .i(n(a[0])?.i[k] ?? (k == "LayerType" ? 0 : -16_777_216)) }
            }
            d.s("nHasShadow(J)Z") { _, _ in .z(false) }
            d.s("nIsPivotExplicitlySet(J)Z") { _, a in .z(n(a[0])?.f["PivotX"] != nil) }
            d.s("nResetPivot(J)Z") { _, a in n(a[0])?.f["PivotX"] = nil; n(a[0])?.f["PivotY"] = nil; return .z(true) }
            d.s("nHasIdentityMatrix(J)Z") { _, a in .z(n(a[0]).map { $0.transform.isIdentity || ($0.transform.a == 1 && $0.transform.d == 1 && $0.transform.b == 0 && $0.transform.c == 0) } ?? true) }
            func setMatrix(_ v: Value, _ t: CGAffineTransform) {
                guard let o = v.obj, let f = o.cls.instanceField("native_instance") else { return }
                MatrixNatives.store[Int64(o.prims[f.slot])] = [Float(t.a), Float(t.c), Float(t.tx), Float(t.b), Float(t.d), Float(t.ty), 0, 0, 1]
            }
            d.s("nGetTransformMatrix(JJ)V") { _, a in
                guard let x = n(a[0]) else { return .void }
                var t = x.transform; t.tx -= CGFloat(x.left); t.ty -= CGFloat(x.top)
                MatrixNatives.store[a[1].long] = [Float(t.a), Float(t.c), Float(t.tx), Float(t.b), Float(t.d), Float(t.ty), 0, 0, 1]
                return .void
            }
            d.s("nGetInverseTransformMatrix(JJ)V") { _, a in
                guard let x = n(a[0]) else { return .void }
                var t = x.transform; t.tx -= CGFloat(x.left); t.ty -= CGFloat(x.top); t = t.inverted()
                MatrixNatives.store[a[1].long] = [Float(t.a), Float(t.c), Float(t.tx), Float(t.b), Float(t.d), Float(t.ty), 0, 0, 1]
                return .void
            }
            d.s("nGetAnimationMatrix(JJ)Z") { _, _ in .z(false) }
            d.s("nSetAnimationMatrix(JJ)Z") { _, _ in .z(true) }
            d.s("nSetStaticMatrix(JJ)Z") { _, _ in .z(true) }
            d.s("nSetClipBounds(JIIII)Z") { _, a in
                n(a[0])?.clip = CGRect(x: CGFloat(a[1].int), y: CGFloat(a[2].int), width: CGFloat(a[3].int - a[1].int), height: CGFloat(a[4].int - a[2].int))
                return .z(true)
            }
            d.s("nSetClipBoundsEmpty(J)Z") { _, a in n(a[0])?.clip = nil; return .z(true) }
            d.s("nSetOutlineRoundRect(JIIIIFF)Z") { _, a in
                n(a[0])?.outlineRound = (CGRect(x: CGFloat(a[1].int), y: CGFloat(a[2].int), width: CGFloat(a[3].int - a[1].int), height: CGFloat(a[4].int - a[2].int)), CGFloat(a[5].float))
                return .z(true)
            }
            d.s("nSetOutlinePath(JJF)Z") { _, _ in .z(true) }
            d.s("nSetOutlineEmpty(J)Z") { _, a in n(a[0])?.outlineRound = nil; return .z(true) }
            d.s("nSetOutlineNone(J)Z") { _, a in n(a[0])?.outlineRound = nil; return .z(true) }
            d.s("nSetRevealClip(JZFFF)Z") { _, _ in .z(true) }
            d.s("nSetLayerPaint(JJ)Z") { _, _ in .z(true) }
            d.s("nSetRenderEffect(JJ)Z") { _, _ in .z(true) }
            d.s("nSetUsageHint(JI)V") { _, _ in .void }
            d.s("nClearStretch(J)Z") { _, _ in .z(true) }
            d.s("nStretch(JFFFF)Z") { _, _ in .z(true) }
            d.s("nAddAnimator(JJ)V") { _, _ in .void }
            d.s("nEndAllAnimators(J)V") { _, _ in .void }
            d.s("nForceEndAnimators(J)V") { _, _ in .void }
            d.s("nRequestPositionUpdates(JLjava/lang/ref/WeakReference;)V") { _, _ in .void }
            // recording: a canvas whose list becomes the node's at endRecording
            let begin: NativeFn = { vm, a in
                guard let x = node(a[0].obj) else { return .null }
                let cv = try vm.new("Landroid/graphics/RecordingCanvas;")
                if let m = cv.peer as? CanvasModel {
                    m.width = a.count > 2 ? a[1].int : x.right - x.left; m.height = a.count > 2 ? a[2].int : x.bottom - x.top
                }
                x.recording = cv
                return .ref(cv)
            }
            d.m("beginRecording(II)Landroid/graphics/RecordingCanvas;", begin)
            d.m("beginRecording()Landroid/graphics/RecordingCanvas;", begin)
            d.m("endRecording()V") { _, a in
                guard let x = node(a[0].obj), let cv = x.recording, let m = cv.peer as? CanvasModel else { return .void }
                while let layer = m.saves.popLast() { m.list.ops.append { ctx in if layer { ctx.endTransparencyLayer() }; ctx.restoreGState() } }
                x.list = m.list; x.hasList = true; x.recording = nil
                return .void
            }
            d.m("hasDisplayList()Z") { _, a in .z(node(a[0].obj)?.hasList ?? false) }
        }
    }

    /// Paint state the renderer reads when drawing: style, cap, join, align (enums) and the color filter.
    /// ViewParent.onDescendantInvalidated / invalidateChild: the nearest ancestor that draws in Java redraws.
    static func parentInvalidation(_ fw: Framework) {
        guard let g = fw.definition("Landroid/view/ViewGroup;") else { return }
        let redraw: NativeFn = { _, a in
            var v = a[0].obj?.peer as? AView
            while let x = v, x.canvasView == nil { v = x.parent }
            v?.invalidateDrawing()
            return .void
        }
        g.m("onDescendantInvalidated(Landroid/view/View;Landroid/view/View;)V", redraw)
        g.m("invalidateChild(Landroid/view/View;Landroid/graphics/Rect;)V", redraw)
    }

    private static func paintExtras(_ fw: Framework) {
        guard let d = fw.definition(PAINT) else { return }
        for (name, cls) in [("Style", "Landroid/graphics/Paint$Style;"), ("StrokeCap", "Landroid/graphics/Paint$Cap;"),
                            ("StrokeJoin", "Landroid/graphics/Paint$Join;"), ("TextAlign", "Landroid/graphics/Paint$Align;")] {
            let key = name.prefix(1).lowercased() + name.dropFirst()
            d.m("set\(name)(\(cls))V") { _, a in Graphics.paint(a[0])?.props[key] = a[1]; return .void }
            d.m("get\(name)()\(cls)") { vm, a in
                if let v = Graphics.paint(a[0])?.props[key] { return v }
                let c = try vm.cls(cls); try vm.ensureInit(c)
                let all = try vm.callStatic(c, "values", "()[\(cls)").obj as? JArray
                return .ref(all?.refs.first ?? nil)
            }
        }
        d.m("setShader(Landroid/graphics/Shader;)Landroid/graphics/Shader;") { _, a in Graphics.paint(a[0])?.props["shader"] = a[1]; return a[1] }
        d.m("getShader()Landroid/graphics/Shader;") { _, a in Graphics.paint(a[0])?.props["shader"] ?? .null }
        d.m("setColorFilter(Landroid/graphics/ColorFilter;)Landroid/graphics/ColorFilter;") { _, a in Graphics.paint(a[0])?.props["colorFilter"] = a[1]; return a[1] }
        d.m("getColorFilter()Landroid/graphics/ColorFilter;") { _, a in Graphics.paint(a[0])?.props["colorFilter"] ?? .null }
    }
}

/// The UIView of a view that draws in Java: each draw(_:) records the view's onDraw/dispatchDraw and replays it.
final class CanvasView: UIView {
    weak var owner: AView?
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false; backgroundColor = .clear; isUserInteractionEnabled = false; contentMode = .redraw
        // CoreGraphics records the replayed ops and rasterizes them off the main thread
        layer.drawsAsynchronously = true
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ rect: CGRect) {
        guard let owner, let o = owner.obj, let host = owner.host, let vm = host.vm, let ctx = UIGraphicsGetCurrentContext() else { return }
        var list: Canvas2D.DisplayList?
        vm.threads.locked {
            do {
                let cv = try vm.new(Canvas2D.CANVAS)
                guard let m = cv.peer as? Canvas2D.CanvasModel else { return }
                m.width = Int32(bounds.width); m.height = Int32(bounds.height)
                if let d = owner.javaOnDraw { _ = try vm.invoke(d, [.ref(o), .ref(cv)]) }
                if let d = owner.javaDispatchDraw { _ = try vm.invoke(d, [.ref(o), .ref(cv)]) }
                while let layer = m.saves.popLast() { m.list.ops.append { c in if layer { c.endTransparencyLayer() }; c.restoreGState() } }
                list = m.list
                // replay inside the lock: render nodes the list draws may be re-recorded by Java at any time
                ctx.saveGState()
                for op in list?.ops ?? [] { op(ctx) }
                ctx.restoreGState()
            } catch { host.crash(error, during: "onDraw") }
        }
        _ = list
    }
}
