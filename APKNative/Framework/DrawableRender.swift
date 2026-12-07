import UIKit

/// A VectorDrawable as drawn: its paths already in viewport coordinates (group transforms applied), colors resolved.
struct VectorImage {
    struct Item {
        let path: CGPath
        let fill: Int32?, stroke: Int32?
        let strokeWidth: CGFloat
        let evenOdd: Bool
        let fillAlpha: CGFloat, strokeAlpha: CGFloat
    }
    var viewport = CGSize(width: 24, height: 24)
    var items: [Item] = []
}

/// Draws the drawable model (DrawableModel) with Core Graphics: colors, shapes, bitmaps, vectors, and the containers
/// (layer-list, ripple content, inset, selector for the view's state).
enum DrawableRender {
    static let stateEnabled: Int32 = 0x0101_009e, stateWindowFocused: Int32 = 0x0101_009d

    /// The drawable drawn at a size, as an image (nil for nothing to draw).
    static func image(_ obj: JObject?, size: CGSize, tint: Int32? = nil, state: Set<Int32> = [stateEnabled, stateWindowFocused]) -> UIImage? {
        guard let m = obj?.peer as? DrawableModel, size.width >= 1, size.height >= 1 else { return nil }
        let r = UIGraphicsImageRenderer(size: size)
        return r.image { c in draw(m, in: c.cgContext, rect: CGRect(origin: .zero, size: size), tint: tint, state: state) }
    }

    /// Debug: the drawable tree in one line.
    static func describe(_ obj: JObject?) -> String {
        guard let m = obj?.peer as? DrawableModel else { return obj == nil ? "nil" : "?\(obj!.cls.javaName)" }
        var s = "\(m.kind)"
        if m.kind == .color || m.kind == .shape || m.kind == .ripple { s += String(format: "#%08x", m.color) }
        if m.kind == .shape { s += " r\(m.radius) sw\(m.strokeWidth)" + String(format: "#%08x", m.strokeColor) }
        if let t = m.tint { s += String(format: " tint#%08x", t) }
        if m.kind == .vector { s += " \(m.vector?.items.count ?? 0)p" }
        if !m.children.isEmpty { s += "(" + m.children.map { describe($0) }.joined(separator: ", ") + ")" }
        return s
    }

    /// Intrinsic size in dp (0 when the drawable has none, as a color has).
    static func intrinsic(_ obj: JObject?) -> CGSize {
        guard let m = obj?.peer as? DrawableModel else { return .zero }
        return CGSize(width: CGFloat(max(0, m.width)), height: CGFloat(max(0, m.height)))
    }

    static func draw(_ m: DrawableModel, in ctx: CGContext, rect: CGRect, tint outer: Int32? = nil, state: Set<Int32>) {
        let tint = outer ?? m.tint
        let alpha = CGFloat(m.alpha) / 255
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if alpha < 1 { ctx.setAlpha(alpha) }
        if let tint {
            // SRC_IN: the content's coverage, in the tint color
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            content(m, ctx, rect, state)
            ctx.setBlendMode(.sourceIn)
            ctx.setFillColor(Theme.color(tint).cgColor)
            ctx.fill(rect)
            ctx.endTransparencyLayer()
        } else {
            content(m, ctx, rect, state)
        }
    }

    private static func child(_ o: JObject?, _ ctx: CGContext, _ rect: CGRect, _ state: Set<Int32>) {
        if let cm = o?.peer as? DrawableModel { draw(cm, in: ctx, rect: rect, state: state) }
    }

    private static func content(_ m: DrawableModel, _ ctx: CGContext, _ rect: CGRect, _ state: Set<Int32>) {
        switch m.kind {
        case .color:
            guard UInt32(bitPattern: m.color) >> 24 != 0 else { return }
            ctx.setFillColor(Theme.color(m.color).cgColor); ctx.fill(rect)
        case .shape:
            shape(m, ctx, rect)
        case .bitmap:
            let img = m.image ?? (m.bitmap?.peer as? Graphics.BitmapModel)?.image
            guard let cg = img?.cgImage else { return }
            ctx.saveGState()
            ctx.translateBy(x: rect.minX, y: rect.maxY); ctx.scaleBy(x: 1, y: -1)
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(origin: .zero, size: rect.size))
            ctx.restoreGState()
        case .vector:
            if let v = m.vector { vector(v, ctx, rect) }
        case .animatedVector:
            child(m.children.first ?? nil, ctx, rect, state)
        case .layer, .ripple:
            for (i, c) in m.children.enumerated() {
                let ins = i < m.insets.count ? m.insets[i] : [0, 0, 0, 0]
                child(c, ctx, inset(rect, ins), state)
            }
        case .inset:
            child(m.children.first ?? nil, ctx, inset(rect, m.insets.first ?? [0, 0, 0, 0]), state)
        case .stateList:
            // the first item whose states all hold: android:state_x="true" must be in the set, "false" must not
            for (i, req) in m.states.enumerated() where i < m.children.count {
                if req.allSatisfy({ $0 > 0 ? state.contains($0) : !state.contains(-$0) }) { child(m.children[i], ctx, rect, state); return }
            }
        }
    }

    private static func inset(_ r: CGRect, _ ins: [Int32]) -> CGRect {
        guard ins.count == 4 else { return r }
        return r.inset(by: UIEdgeInsets(top: CGFloat(ins[1]), left: CGFloat(ins[0]), bottom: CGFloat(ins[3]), right: CGFloat(ins[2])))
    }

    private static func shape(_ m: DrawableModel, _ ctx: CGContext, _ rect: CGRect) {
        let sw = CGFloat(m.strokeWidth)
        let r = sw > 0 ? rect.insetBy(dx: sw / 2, dy: sw / 2) : rect
        let path: CGPath
        switch m.shape {
        case 1: path = CGPath(ellipseIn: r, transform: nil)                    // oval
        case 2:                                                                // line
            let p = CGMutablePath(); p.move(to: CGPoint(x: r.minX, y: r.midY)); p.addLine(to: CGPoint(x: r.maxX, y: r.midY)); path = p
        default:
            let rad = min(CGFloat(m.radius), min(r.width, r.height) / 2)
            path = rad > 0 ? CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil) : CGPath(rect: r, transform: nil)
        }
        if m.shape != 2, UInt32(bitPattern: m.color) >> 24 != 0 {
            ctx.addPath(path); ctx.setFillColor(Theme.color(m.color).cgColor); ctx.fillPath()
        }
        if sw > 0, UInt32(bitPattern: m.strokeColor) >> 24 != 0 {
            ctx.addPath(path); ctx.setStrokeColor(Theme.color(m.strokeColor).cgColor); ctx.setLineWidth(sw); ctx.strokePath()
        }
    }

    private static func vector(_ v: VectorImage, _ ctx: CGContext, _ rect: CGRect) {
        guard v.viewport.width > 0, v.viewport.height > 0 else { return }
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: rect.width / v.viewport.width, y: rect.height / v.viewport.height)
        for it in v.items {
            if let f = it.fill, UInt32(bitPattern: f) >> 24 != 0 {
                ctx.addPath(it.path)
                ctx.setFillColor(Theme.color(f).cgColor.copy(alpha: Theme.color(f).cgColor.alpha * it.fillAlpha)!)
                ctx.fillPath(using: it.evenOdd ? .evenOdd : .winding)
            }
            if let s = it.stroke, it.strokeWidth > 0, UInt32(bitPattern: s) >> 24 != 0 {
                ctx.addPath(it.path)
                ctx.setStrokeColor(Theme.color(s).cgColor.copy(alpha: Theme.color(s).cgColor.alpha * it.strokeAlpha)!)
                ctx.setLineWidth(it.strokeWidth)
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }
}

/// SVG path data (VectorDrawable android:pathData) to a CGPath: M L H V C S Q T A Z, absolute and relative.
enum SVGPath {
    static func parse(_ d: String) -> CGPath? {
        var s = Scanner(Array(d.utf8))
        let p = CGMutablePath()
        var cur = CGPoint.zero, start = CGPoint.zero
        var lastCtrl: CGPoint?, lastQuad: CGPoint?
        var cmd: UInt8 = 0
        while true {
            s.skipSeparators()
            guard let c = s.peek() else { break }
            if isCommand(c) { cmd = c; s.i += 1 } else if cmd == 0 { return nil }
            let rel = cmd >= 97
            func pt() -> CGPoint? {
                guard let x = s.number(), let y = s.number() else { return nil }
                return rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
            }
            var ctrl: CGPoint?, quad: CGPoint?
            switch cmd | 0x20 {
            case UInt8(ascii: "m"):
                guard let q = pt() else { return p }
                p.move(to: q); cur = q; start = q
                cmd = rel ? UInt8(ascii: "l") : UInt8(ascii: "L")      // further pairs are lines
            case UInt8(ascii: "l"):
                guard let q = pt() else { return p }
                if p.isEmpty { p.move(to: cur) }
                p.addLine(to: q); cur = q
            case UInt8(ascii: "h"):
                guard let x = s.number() else { return p }
                if p.isEmpty { p.move(to: cur) }
                cur = CGPoint(x: rel ? cur.x + x : x, y: cur.y); p.addLine(to: cur)
            case UInt8(ascii: "v"):
                guard let y = s.number() else { return p }
                if p.isEmpty { p.move(to: cur) }
                cur = CGPoint(x: cur.x, y: rel ? cur.y + y : y); p.addLine(to: cur)
            case UInt8(ascii: "c"):
                guard let c1 = pt(), let c2 = pt(), let q = pt() else { return p }
                if p.isEmpty { p.move(to: cur) }
                p.addCurve(to: q, control1: c1, control2: c2); ctrl = c2; cur = q
            case UInt8(ascii: "s"):
                let c1 = lastCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                guard let c2 = pt(), let q = pt() else { return p }
                if p.isEmpty { p.move(to: cur) }
                p.addCurve(to: q, control1: c1, control2: c2); ctrl = c2; cur = q
            case UInt8(ascii: "q"):
                guard let c1 = pt(), let q = pt() else { return p }
                if p.isEmpty { p.move(to: cur) }
                p.addQuadCurve(to: q, control: c1); quad = c1; cur = q
            case UInt8(ascii: "t"):
                let c1 = lastQuad.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                guard let q = pt() else { return p }
                if p.isEmpty { p.move(to: cur) }
                p.addQuadCurve(to: q, control: c1); quad = c1; cur = q
            case UInt8(ascii: "a"):
                guard let rx = s.number(), let ry = s.number(), let rot = s.number(), let large = s.flag(), let sweep = s.flag(),
                      let q = pt() else { return p }
                if p.isEmpty { p.move(to: cur) }
                arc(p, from: cur, to: q, rx: abs(rx), ry: abs(ry), angle: rot, large: large, sweep: sweep); cur = q
            case UInt8(ascii: "z"):
                p.closeSubpath(); cur = start
            default:
                return p
            }
            lastCtrl = ctrl; lastQuad = quad
        }
        return p
    }

    private static func isCommand(_ c: UInt8) -> Bool { "MmLlHhVvCcSsQqTtAaZz".utf8.contains(c) }

    /// The SVG endpoint arc as cubic Béziers (center parameterization, then ≤90° segments).
    private static func arc(_ p: CGMutablePath, from p0: CGPoint, to p1: CGPoint, rx rx0: CGFloat, ry ry0: CGFloat, angle: CGFloat, large: Bool, sweep: Bool) {
        var rx = rx0, ry = ry0
        if rx == 0 || ry == 0 || p0 == p1 { p.addLine(to: p1); return }
        let phi = angle * .pi / 180, cosP = cos(phi), sinP = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cosP * dx + sinP * dy, y1 = -sinP * dx + cosP * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = den == 0 ? 0 : sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cx1 = coef * rx * y1 / ry, cy1 = -coef * ry * x1 / rx
        let cx = cosP * cx1 - sinP * cy1 + (p0.x + p1.x) / 2, cy = sinP * cx1 + cosP * cy1 + (p0.y + p1.y) / 2
        func ang(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy); return a
        }
        let t1 = ang(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry)
        var dt = ang((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry)
        if !sweep && dt > 0 { dt -= 2 * .pi } else if sweep && dt < 0 { dt += 2 * .pi }
        let n = max(1, Int(ceil(abs(dt) / (.pi / 2))))
        let step = dt / CGFloat(n)
        let k = 4.0 / 3.0 * tan(step / 4)
        func point(_ t: CGFloat) -> CGPoint {
            CGPoint(x: cx + rx * cos(t) * cosP - ry * sin(t) * sinP, y: cy + rx * cos(t) * sinP + ry * sin(t) * cosP)
        }
        func deriv(_ t: CGFloat) -> CGPoint {
            CGPoint(x: -rx * sin(t) * cosP - ry * cos(t) * sinP, y: -rx * sin(t) * sinP + ry * cos(t) * cosP)
        }
        var t = t1
        for _ in 0..<n {
            let a = point(t), b = point(t + step), da = deriv(t), db = deriv(t + step)
            p.addCurve(to: b, control1: CGPoint(x: a.x + k * da.x, y: a.y + k * da.y), control2: CGPoint(x: b.x - k * db.x, y: b.y - k * db.y))
            t += step
        }
    }

    private struct Scanner {
        let b: [UInt8]; var i = 0
        init(_ b: [UInt8]) { self.b = b }
        func peek() -> UInt8? { i < b.count ? b[i] : nil }
        mutating func skipSeparators() { while i < b.count, b[i] == 32 || b[i] == 44 || b[i] == 9 || b[i] == 10 || b[i] == 13 { i += 1 } }
        mutating func flag() -> Bool? {
            skipSeparators()
            guard i < b.count, b[i] == 48 || b[i] == 49 else { return nil }
            defer { i += 1 }; return b[i] == 49
        }
        mutating func number() -> CGFloat? {
            skipSeparators()
            let s = i
            if i < b.count, b[i] == 43 || b[i] == 45 { i += 1 }
            var dot = false, digits = false
            while i < b.count {
                let c = b[i]
                if c >= 48 && c <= 57 { digits = true; i += 1 }
                else if c == 46 && !dot { dot = true; i += 1 }
                else { break }
            }
            if digits, i < b.count, b[i] == 101 || b[i] == 69 {
                var j = i + 1
                if j < b.count, b[j] == 43 || b[j] == 45 { j += 1 }
                if j < b.count, b[j] >= 48 && b[j] <= 57 { i = j; while i < b.count, b[i] >= 48 && b[i] <= 57 { i += 1 } }
            }
            guard digits, let v = Double(String(decoding: b[s..<i], as: UTF8.self)) else { i = s; return nil }
            return CGFloat(v)
        }
    }
}
