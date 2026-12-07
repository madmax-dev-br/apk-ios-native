import UIKit
import CoreText

/// The native half of android.graphics.text (MeasuredText, LineBreaker) that android.text.StaticLayout uses:
/// character advances from CoreText with the paint's font, and greedy line breaking at word boundaries.
/// Paints reach these natives through Paint.getNativeInstance (a handle into `paints`).
enum TextNatives {
    // MARK: paint handles
    static var paints = [Int64: PaintModel]()
    static var paintHandles = [ObjectIdentifier: Int64]()
    static var nextHandle: Int64 = 0x1000
    static func handle(_ p: PaintModel) -> Int64 {
        if let h = paintHandles[ObjectIdentifier(p)] { return h }
        nextHandle += 1; paints[nextHandle] = p; paintHandles[ObjectIdentifier(p)] = nextHandle
        return nextHandle
    }

    /// The UIFont a paint draws with: its text size and typeface weight/style (system font).
    static func font(_ p: PaintModel?) -> UIFont {
        let size = CGFloat(max(1, p?.textSize ?? 12))
        let tf = p?.props["typeface"]?.obj?.peer as? Graphics.TypefaceModel
        if let n = tf?.fontName, let f = UIFont(name: n, size: size) { return f }
        var f: UIFont
        switch tf?.family ?? "sans-serif" {
        case let fam where fam.contains("mono"): f = .monospacedSystemFont(ofSize: size, weight: weight(tf))
        case let fam where fam.contains("serif") && !fam.contains("sans"):
            f = UIFont(descriptor: UIFont.systemFont(ofSize: size, weight: weight(tf)).fontDescriptor.withDesign(.serif) ?? UIFont.systemFont(ofSize: size).fontDescriptor, size: size)
        default: f = .systemFont(ofSize: size, weight: weight(tf))
        }
        if tf?.italic == true, let d = f.fontDescriptor.withSymbolicTraits(.traitItalic) { f = UIFont(descriptor: d, size: size) }
        return f
    }
    private static func weight(_ tf: Graphics.TypefaceModel?) -> UIFont.Weight {
        switch tf?.weight ?? 400 {
        case ..<250: return .thin
        case ..<350: return .light
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        case ..<750: return .bold
        default: return .heavy
        }
    }

    /// Advances of each UTF-16 unit of `s` with `font` (the advance of a cluster goes to its first unit).
    static func advances(_ s: [UInt16], _ font: UIFont) -> [Float] {
        guard !s.isEmpty else { return [] }
        let str = String(utf16CodeUnits: s, count: s.count) as NSString
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: str as String, attributes: [.font: font]))
        var out = [Float](repeating: 0, count: s.count)
        for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
            let n = CTRunGetGlyphCount(run)
            var adv = [CGSize](repeating: .zero, count: n), idx = [CFIndex](repeating: 0, count: n)
            CTRunGetAdvances(run, CFRange(location: 0, length: n), &adv)
            CTRunGetStringIndices(run, CFRange(location: 0, length: n), &idx)
            for k in 0..<n where idx[k] < out.count { out[idx[k]] += Float(adv[k].width) }
        }
        return out
    }

    // MARK: MeasuredText
    final class Builder { var runs: [(paint: PaintModel?, start: Int, end: Int, width: Float?)] = [] }
    final class Measured {
        var widths: [Float] = []
        var ascent = [Float](), descent = [Float]()   // per character, from the run's font
    }
    static var builders = [Int64: Builder](), measured = [Int64: Measured]()
    static var nextPtr: Int64 = 1

    // MARK: LineBreaker
    struct Line { var end: Int32; var width: Float; var ascent: Float; var descent: Float; var flag: Int32 }
    static var results = [Int64: [Line]]()
    static let debug = ProcessInfo.processInfo.environment["APKNATIVE_DUMP"] != nil

    static func chars(_ v: Value) -> [UInt16] { ((v.obj as? JArray)?.prims ?? []).map { UInt16(truncatingIfNeeded: $0) } }

    /// Paint's text measuring (TextLine, BoringLayout and Compose use these): advances from CoreText.
    static func paintText(_ d: Framework.Def) {
        let CS = "Ljava/lang/CharSequence;", S = "Ljava/lang/String;"
        func units(_ vm: VM, _ v: Value) -> [UInt16] {
            if let arr = v.obj as? JArray { return arr.prims.map { UInt16(truncatingIfNeeded: $0) } }
            if let o = v.obj, let s = try? vm.toJavaString(o) { return Array(s.utf16) }
            return []
        }
        func adv(_ vm: VM, _ a: [Value], _ text: Value, _ lo: Int, _ hi: Int, ctxLo: Int? = nil, ctxHi: Int? = nil) -> [Float] {
            let u = units(vm, text)
            let cl = max(0, min(ctxLo ?? lo, u.count)), ch = max(cl, min(ctxHi ?? hi, u.count))
            let all = advances(Array(u[cl..<ch]), font(Graphics.paint(a[0])))
            let scale = Graphics.paint(a[0])?.props["textScaleX"].map { $0.float } ?? 1
            return (max(lo, cl)..<max(max(lo, cl), min(hi, ch))).map { all[$0 - cl] * scale }
        }
        func store(_ out: Value, _ at: Int, _ w: [Float]) {
            guard let arr = out.obj as? JArray else { return }
            for (k, x) in w.enumerated() where at + k < arr.prims.count { arr.prims[at + k] = Int64(Int32(bitPattern: x.bitPattern)) }
        }
        d.m("setTypeface(Landroid/graphics/Typeface;)Landroid/graphics/Typeface;") { _, a in Graphics.paint(a[0])?.props["typeface"] = a[1]; return a[1] }
        d.m("getTypeface()Landroid/graphics/Typeface;") { _, a in Graphics.paint(a[0])?.props["typeface"] ?? .null }
        d.m("getTextScaleX()F") { _, a in .f(Graphics.paint(a[0])?.props["textScaleX"]?.float ?? 1) }
        d.m("setTextScaleX(F)V") { _, a in Graphics.paint(a[0])?.props["textScaleX"] = a[1]; return .void }
        d.m("getTextLocale()Ljava/util/Locale;") { vm, a in
            if let l = Graphics.paint(a[0])?.props["textLocale"] { return l }
            return try vm.callStatic(try vm.cls("Ljava/util/Locale;"), "getDefault", "()Ljava/util/Locale;")
        }
        d.m("setTextLocale(Ljava/util/Locale;)V") { _, a in Graphics.paint(a[0])?.props["textLocale"] = a[1]; return .void }
        d.m("getTextLocales()Landroid/os/LocaleList;") { vm, a in
            if let l = Graphics.paint(a[0])?.props["textLocales"], l.obj != nil { return l }
            if let l = vm.singletons["paint-locales"] { return .ref(l) }
            let l = try vm.callStatic(vm.cls("Landroid/os/LocaleList;"), "getDefault", "()Landroid/os/LocaleList;")
            vm.singletons["paint-locales"] = l.obj
            return l
        }
        d.m("setTextLocales(Landroid/os/LocaleList;)V") { _, a in Graphics.paint(a[0])?.props["textLocales"] = a[1]; return .void }
        // getRunAdvance(text, start, end, contextStart, contextEnd, isRtl, offset): the advance from start to offset
        for t in [CS, "[C"] {
            d.m("getRunAdvance(\(t)IIIIZI)F") { vm, a in
                let w = adv(vm, a, a[1], Int(a[2].int), Int(a[7].int), ctxLo: Int(a[4].int), ctxHi: Int(a[5].int))
                return .f(w.reduce(0, +))
            }
            d.m("getOffsetForAdvance(\(t)IIIIZF)I") { vm, a in
                let lo = Int(a[2].int), w = adv(vm, a, a[1], lo, Int(a[3].int), ctxLo: Int(a[4].int), ctxHi: Int(a[5].int))
                var x: Float = 0, i = 0
                while i < w.count, x + w[i] / 2 < a[7].float { x += w[i]; i += 1 }
                return .i(Int32(lo + i))
            }
        }
        // getTextRunAdvances: char[] (index, count, contextIndex, contextCount) or CharSequence (start, end, ...)
        d.m("getTextRunAdvances([CIIIIZ[FI)F") { vm, a in
            let lo = Int(a[2].int), hi = lo + Int(a[3].int), cl = Int(a[4].int), ch = cl + Int(a[5].int)
            let w = adv(vm, a, a[1], lo, hi, ctxLo: cl, ctxHi: ch); store(a[7], Int(a[8].int), w); return .f(w.reduce(0, +))
        }
        for t in [CS, S] {
            d.m("getTextRunAdvances(\(t)IIIIZ[FI)F") { vm, a in
                let w = adv(vm, a, a[1], Int(a[2].int), Int(a[3].int), ctxLo: Int(a[4].int), ctxHi: Int(a[5].int))
                store(a[7], Int(a[8].int), w); return .f(w.reduce(0, +))
            }
            d.m("getTextWidths(\(t)II[F)I") { vm, a in
                let w = adv(vm, a, a[1], Int(a[2].int), Int(a[3].int)); store(a[4], 0, w); return .i(Int32(w.count))
            }
        }
        d.m("getTextWidths(\(S)[F)I") { vm, a in
            let n = units(vm, a[1]).count, w = adv(vm, a, a[1], 0, n); store(a[2], 0, w); return .i(Int32(w.count))
        }
        d.m("getTextWidths([CII[F)I") { vm, a in
            let lo = Int(a[2].int), w = adv(vm, a, a[1], lo, lo + Int(a[3].int)); store(a[4], 0, w); return .i(Int32(w.count))
        }
        func breakText(_ w: [Float], _ forward: Bool, _ maxW: Float, _ out: Value) -> Value {
            var x: Float = 0, n = 0
            for v in (forward ? w : w.reversed()) { if x + v > maxW { break }; x += v; n += 1 }
            store(out, 0, [x]); return .i(Int32(n))
        }
        d.m("breakText(\(S)ZF[F)I") { vm, a in
            let n = units(vm, a[1]).count; return breakText(adv(vm, a, a[1], 0, n), a[2].bool, a[3].float, a[4])
        }
        d.m("breakText(\(CS)IIZF[F)I") { vm, a in breakText(adv(vm, a, a[1], Int(a[2].int), Int(a[3].int)), a[4].bool, a[5].float, a[6]) }
        d.m("breakText([CIIF[F)I") { vm, a in
            let lo = Int(a[2].int), cnt = Int(a[3].int)
            return breakText(adv(vm, a, a[1], cnt < 0 ? lo + cnt : lo, cnt < 0 ? lo : lo + cnt), cnt >= 0, a[4].float, a[5])
        }
        d.m("hasGlyph(\(S))Z") { _, _ in .z(true) }
    }

    static func register(_ fw: Framework) {
        if let p = fw.definition(Graphics.PAINT) {
            p.m("getNativeInstance()J") { _, a in .j(Graphics.paint(a[0]).map(handle) ?? 0) }
            paintText(p)
        }
        _ = fw.overlay("Landroid/graphics/text/MeasuredText$Builder;") { d in
            d.s("nInitBuilder()J") { _, _ in nextPtr += 1; builders[nextPtr] = Builder(); return .j(nextPtr) }
            d.s("nFreeBuilder(J)V") { _, a in builders[a[0].long] = nil; return .void }
            d.s("nAddStyleRun(JJIIIIZ)V") { _, a in
                builders[a[0].long]?.runs.append((paints[a[1].long], Int(a[4].int), Int(a[5].int), nil)); return .void
            }
            d.s("nAddReplacementRun(JJIIF)V") { _, a in
                builders[a[0].long]?.runs.append((paints[a[1].long], Int(a[2].int), Int(a[3].int), a[4].float)); return .void
            }
            d.s("nBuildMeasuredText(JJ[CZZZ)J") { _, a in
                let text = chars(a[2]), m = Measured()
                m.widths = [Float](repeating: 0, count: text.count)
                m.ascent = [Float](repeating: 0, count: text.count); m.descent = m.ascent
                for r in builders[a[0].long]?.runs ?? [] {
                    let lo = max(0, r.start), hi = min(text.count, r.end)
                    guard lo < hi else { continue }
                    let f = font(r.paint)
                    if let w = r.width { m.widths[lo] = w }
                    else { for (k, w) in advances(Array(text[lo..<hi]), f).enumerated() { m.widths[lo + k] = w } }
                    for k in lo..<hi { m.ascent[k] = -Float(f.ascender); m.descent[k] = Float(-f.descender) }
                }
                nextPtr += 1; measured[nextPtr] = m
                return .j(nextPtr)
            }
        }
        _ = fw.overlay("Landroid/graphics/text/MeasuredText;") { d in
            d.s("nGetReleaseFunc()J") { _, _ in .j(0) }
            d.s("nGetMemoryUsage(J)I") { _, a in .i(Int32((measured[a[0].long]?.widths.count ?? 0) * 12)) }
            d.s("nGetWidth(JII)F") { _, a in
                guard let m = measured[a[0].long] else { return .f(0) }
                let lo = max(0, Int(a[1].int)), hi = min(m.widths.count, Int(a[2].int))
                return .f(lo < hi ? m.widths[lo..<hi].reduce(0, +) : 0)
            }
            d.s("nGetCharWidthAt(JI)F") { _, a in
                guard let m = measured[a[0].long], Int(a[1].int) < m.widths.count, a[1].int >= 0 else { return .f(0) }
                return .f(m.widths[Int(a[1].int)])
            }
            d.s("nGetExtent(J[CII)J") { _, a in
                guard let m = measured[a[0].long] else { return .j(0) }
                let lo = max(0, Int(a[2].int)), hi = min(m.ascent.count, Int(a[3].int))
                let asc = lo < hi ? m.ascent[lo..<hi].min()! : -12, des = lo < hi ? m.descent[lo..<hi].max()! : 3
                let ai = Int32((asc).rounded(.down)), di = Int32(des.rounded(.up))
                return .j(Int64(ai) << 32 | Int64(UInt32(bitPattern: di)))
            }
            d.s("nGetBounds(J[CIILandroid/graphics/Rect;)V") { _, a in
                guard let m = measured[a[0].long], let r = a[4].obj else { return .void }
                let lo = max(0, Int(a[2].int)), hi = min(m.widths.count, Int(a[3].int))
                let w = lo < hi ? m.widths[lo..<hi].reduce(0, +) : 0
                let asc = lo < hi ? m.ascent[lo..<hi].min()! : 0, des = lo < hi ? m.descent[lo..<hi].max()! : 0
                r.setInt("left", 0); r.setInt("top", Int32(asc.rounded(.down)))
                r.setInt("right", Int32(w.rounded(.up))); r.setInt("bottom", Int32(des.rounded(.up)))
                return .void
            }
        }
        _ = fw.overlay("Landroid/graphics/text/LineBreaker;") { d in
            d.s("nGetReleaseFunc()J") { _, _ in .j(0) }
            d.s("nGetReleaseResultFunc()J") { _, _ in .j(0) }
            d.s("nInit(IIZ[I)J") { _, _ in nextPtr += 1; return .j(nextPtr) }
            d.s("nComputeLineBreaks(J[CJIFIF[FFI)J") { _, a in
                let text = chars(a[1]), n = min(Int(a[3].int), text.count)
                let m = measured[a[2].long]
                let firstWidth = a[4].float, firstCount = Int(a[5].int), restWidth = a[6].float
                let tabStop = a[8].float > 0 ? a[8].float : 20
                func w(_ i: Int) -> Float {
                    if text[i] == 9 { return tabStop }   // a tab: one default stop
                    return m.flatMap { i < $0.widths.count ? $0.widths[i] : nil } ?? 0
                }
                func isSpace(_ c: UInt16) -> Bool { c == 32 || c == 9 || c == 0xA0 && false || c == 0x3000 }
                var lines = [Line]()
                var start = 0
                while start < n {
                    let limit = lines.count < firstCount ? firstWidth : restWidth
                    var i = start, width: Float = 0, lastBreak = -1, widthAtBreak: Float = 0, hard = false
                    while i < n {
                        let c = text[i]
                        if c == 10 { hard = true; break }
                        let cw = w(i)
                        if !isSpace(c), width + cw > limit, i > start { break }
                        width += cw
                        // a break opportunity after spaces and after CJK characters / hyphens
                        if isSpace(c) || c == 0x2D || (c >= 0x2E80 && c <= 0x9FFF) { lastBreak = i + 1; widthAtBreak = width }
                        i += 1
                    }
                    var end: Int
                    if hard { end = i + 1 }
                    else if i >= n { end = n }
                    else if lastBreak > start { end = lastBreak; width = widthAtBreak }
                    else { end = max(i, start + 1) }
                    // trailing spaces hang off the line: they do not count in its width
                    var visible = width, k = end - 1
                    while k >= start, k < n, isSpace(text[k]) || text[k] == 10 { visible -= text[k] == 10 ? 0 : w(k); k -= 1 }
                    if !hard, i < n, lastBreak <= start { visible = (start..<end).reduce(0) { $0 + w($1) } }
                    var asc: Float = 0, des: Float = 0
                    if let m {
                        for j in start..<min(end, m.ascent.count) { asc = min(asc, m.ascent[j]); des = max(des, m.descent[j]) }
                    }
                    if asc == 0, des == 0, let m, let last = m.ascent.last { asc = last; des = m.descent.last ?? 0 }
                    lines.append(Line(end: Int32(end), width: max(0, visible), ascent: asc, descent: des, flag: 0))
                    start = end
                }
                if lines.isEmpty {
                    let asc = measured[a[2].long]?.ascent.first ?? -12, des = measured[a[2].long]?.descent.first ?? 3
                    lines.append(Line(end: Int32(n), width: 0, ascent: asc, descent: des, flag: 0))
                }
                if debug { print("[text] breaks n=\(n) w=\(firstWidth)/\(restWidth) widths=\(m?.widths.prefix(6).map { $0 } ?? []) -> \(lines.map { $0.end })") }
                nextPtr += 1; results[nextPtr] = lines
                return .j(nextPtr)
            }
            func line(_ a: [Value]) -> Line? {
                guard let r = results[a[0].long], Int(a[1].int) >= 0, Int(a[1].int) < r.count else { return nil }
                return r[Int(a[1].int)]
            }
            d.s("nGetLineCount(J)I") { _, a in .i(Int32(results[a[0].long]?.count ?? 0)) }
            d.s("nGetLineBreakOffset(JI)I") { _, a in .i(line(a)?.end ?? 0) }
            d.s("nGetLineWidth(JI)F") { _, a in .f(line(a)?.width ?? 0) }
            d.s("nGetLineAscent(JI)F") { _, a in .f(line(a)?.ascent ?? 0) }
            d.s("nGetLineDescent(JI)F") { _, a in .f(line(a)?.descent ?? 0) }
            d.s("nGetLineFlag(JI)I") { _, a in .i(line(a)?.flag ?? 0) }
        }
    }
}
