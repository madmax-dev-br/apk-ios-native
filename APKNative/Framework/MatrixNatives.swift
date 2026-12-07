import Foundation

/// The native half of android.graphics.Matrix (the boot DEX class keeps a handle): 3x3 matrices kept here,
/// row-major in Android's value order (SCALE_X, SKEW_X, TRANS_X, SKEW_Y, SCALE_Y, TRANS_Y, PERSP_0..2).
enum MatrixNatives {
    static var store = [Int64: [Float]]()
    static var next: Int64 = 1
    static let identity: [Float] = [1, 0, 0, 0, 1, 0, 0, 0, 1]

    static func mul(_ a: [Float], _ b: [Float]) -> [Float] {
        var r = [Float](repeating: 0, count: 9)
        for i in 0..<3 { for j in 0..<3 { r[i * 3 + j] = a[i * 3] * b[j] + a[i * 3 + 1] * b[3 + j] + a[i * 3 + 2] * b[6 + j] } }
        return r
    }
    static func translate(_ dx: Float, _ dy: Float) -> [Float] { [1, 0, dx, 0, 1, dy, 0, 0, 1] }
    static func scale(_ sx: Float, _ sy: Float, _ px: Float = 0, _ py: Float = 0) -> [Float] { [sx, 0, px - sx * px, 0, sy, py - sy * py, 0, 0, 1] }
    static func sinCos(_ s: Float, _ c: Float, _ px: Float = 0, _ py: Float = 0) -> [Float] {
        [c, -s, s * py + (1 - c) * px, s, c, -s * px + (1 - c) * py, 0, 0, 1]
    }
    static func rotate(_ deg: Float, _ px: Float = 0, _ py: Float = 0) -> [Float] {
        let r = deg * .pi / 180; return sinCos(sin(r), cos(r), px, py)
    }
    static func skew(_ kx: Float, _ ky: Float, _ px: Float = 0, _ py: Float = 0) -> [Float] { [1, kx, -kx * py, ky, 1, -ky * px, 0, 0, 1] }
    static func invert(_ m: [Float]) -> [Float]? {
        let a = m
        let det = a[0] * (a[4] * a[8] - a[5] * a[7]) - a[1] * (a[3] * a[8] - a[5] * a[6]) + a[2] * (a[3] * a[7] - a[4] * a[6])
        guard abs(det) > 1e-12 else { return nil }
        let d = 1 / det
        return [(a[4] * a[8] - a[5] * a[7]) * d, (a[2] * a[7] - a[1] * a[8]) * d, (a[1] * a[5] - a[2] * a[4]) * d,
                (a[5] * a[6] - a[3] * a[8]) * d, (a[0] * a[8] - a[2] * a[6]) * d, (a[2] * a[3] - a[0] * a[5]) * d,
                (a[3] * a[7] - a[4] * a[6]) * d, (a[1] * a[6] - a[0] * a[7]) * d, (a[0] * a[4] - a[1] * a[3]) * d]
    }
    static func map(_ m: [Float], _ x: Float, _ y: Float) -> (Float, Float) {
        let w = m[6] * x + m[7] * y + m[8]
        let z = w == 0 ? 1 : w
        return ((m[0] * x + m[1] * y + m[2]) / z, (m[3] * x + m[4] * y + m[5]) / z)
    }

    static func register(_ fw: Framework) {
        // libcore's NativeAllocationRegistry: native memory here is Swift's, so registering frees nothing
        let NAR = "Llibcore/util/NativeAllocationRegistry;"
        fw.define(NAR) { d in
            d.m("<init>(Ljava/lang/ClassLoader;JJ)V") { _, _ in .void }
            for sig in ["createMalloced(Ljava/lang/ClassLoader;J)", "createMalloced(Ljava/lang/ClassLoader;JJ)",
                        "createNonmalloced(Ljava/lang/ClassLoader;JJ)"] {
                d.s(sig + NAR) { vm, _ in .ref(try vm.new(NAR)) }
            }
            d.m("registerNativeAllocation(Ljava/lang/Object;J)Ljava/lang/Runnable;") { vm, _ in
                .ref(try vm.new("Lapknative/NoopRunnable;"))
            }
            d.s("applyFreeFunction(JJ)V") { _, _ in .void }
        }
        fw.define("Lapknative/NoopRunnable;", interfaces: ["Ljava/lang/Runnable;"]) { d in d.m("run()V") { _, _ in .void } }
        _ = fw.overlay("Landroid/graphics/Matrix;") { d in
            func h(_ v: Value) -> Int64 { v.long }
            func get(_ v: Value) -> [Float] { store[h(v)] ?? identity }
            func set(_ v: Value, _ m: [Float]) { store[h(v)] = m }
            func pre(_ a: [Value], _ x: [Float]) -> Value { set(a[0], mul(get(a[0]), x)); return .void }
            func post(_ a: [Value], _ x: [Float]) -> Value { set(a[0], mul(x, get(a[0]))); return .void }
            func preZ(_ a: [Value], _ x: [Float]) -> Value { set(a[0], mul(get(a[0]), x)); return .z(true) }
            func postZ(_ a: [Value], _ x: [Float]) -> Value { set(a[0], mul(x, get(a[0]))); return .z(true) }
            d.s("nCreate(J)J") { _, a in
                let id = next; next += 1
                store[id] = a[0].long != 0 ? (store[a[0].long] ?? identity) : identity
                return .j(id)
            }
            d.s("nGetNativeFinalizer()J") { _, _ in .j(0) }
            d.s("nIsIdentity(J)Z") { _, a in .z(get(a[0]) == identity) }
            d.s("nIsAffine(J)Z") { _, a in let m = get(a[0]); return .z(m[6] == 0 && m[7] == 0 && m[8] == 1) }
            d.s("nRectStaysRect(J)Z") { _, a in let m = get(a[0]); return .z((m[1] == 0 && m[3] == 0) || (m[0] == 0 && m[4] == 0)) }
            d.s("nReset(J)V") { _, a in set(a[0], identity); return .void }
            d.s("nSet(JJ)V") { _, a in set(a[0], get(a[1])); return .void }
            d.s("nSetTranslate(JFF)V") { _, a in set(a[0], translate(a[1].float, a[2].float)); return .void }
            d.s("nSetScale(JFFFF)V") { _, a in set(a[0], scale(a[1].float, a[2].float, a[3].float, a[4].float)); return .void }
            d.s("nSetScale(JFF)V") { _, a in set(a[0], scale(a[1].float, a[2].float)); return .void }
            d.s("nSetRotate(JFFF)V") { _, a in set(a[0], rotate(a[1].float, a[2].float, a[3].float)); return .void }
            d.s("nSetRotate(JF)V") { _, a in set(a[0], rotate(a[1].float)); return .void }
            d.s("nSetSinCos(JFFFF)V") { _, a in set(a[0], sinCos(a[1].float, a[2].float, a[3].float, a[4].float)); return .void }
            d.s("nSetSinCos(JFF)V") { _, a in set(a[0], sinCos(a[1].float, a[2].float)); return .void }
            d.s("nSetSkew(JFFFF)V") { _, a in set(a[0], skew(a[1].float, a[2].float, a[3].float, a[4].float)); return .void }
            d.s("nSetSkew(JFF)V") { _, a in set(a[0], skew(a[1].float, a[2].float)); return .void }
            d.s("nSetConcat(JJJ)V") { _, a in set(a[0], mul(get(a[1]), get(a[2]))); return .void }
            d.s("nPreTranslate(JFF)V") { _, a in pre(a, translate(a[1].float, a[2].float)) }
            d.s("nPreScale(JFFFF)V") { _, a in pre(a, scale(a[1].float, a[2].float, a[3].float, a[4].float)) }
            d.s("nPreScale(JFF)V") { _, a in pre(a, scale(a[1].float, a[2].float)) }
            d.s("nPreSkew(JFFFF)V") { _, a in pre(a, skew(a[1].float, a[2].float, a[3].float, a[4].float)) }
            d.s("nPreSkew(JFF)V") { _, a in pre(a, skew(a[1].float, a[2].float)) }
            d.s("nPreRotate(JFFF)V") { _, a in pre(a, rotate(a[1].float, a[2].float, a[3].float)) }
            d.s("nPreRotate(JF)V") { _, a in pre(a, rotate(a[1].float)) }
            d.s("nPreConcat(JJ)V") { _, a in pre(a, get(a[1])) }
            d.s("nPostTranslate(JFF)V") { _, a in post(a, translate(a[1].float, a[2].float)) }
            d.s("nPostScale(JFFFF)V") { _, a in post(a, scale(a[1].float, a[2].float, a[3].float, a[4].float)) }
            d.s("nPostScale(JFF)V") { _, a in post(a, scale(a[1].float, a[2].float)) }
            d.s("nPostSkew(JFFFF)V") { _, a in post(a, skew(a[1].float, a[2].float, a[3].float, a[4].float)) }
            d.s("nPostSkew(JFF)V") { _, a in post(a, skew(a[1].float, a[2].float)) }
            d.s("nPostRotate(JFFF)V") { _, a in post(a, rotate(a[1].float, a[2].float, a[3].float)) }
            d.s("nPostRotate(JF)V") { _, a in post(a, rotate(a[1].float)) }
            d.s("nPostConcat(JJ)V") { _, a in post(a, get(a[1])) }
            // the Z-returning variants of older platform versions
            d.s("nPreConcat(JJ)Z") { _, a in preZ(a, get(a[1])) }
            d.s("nPostConcat(JJ)Z") { _, a in postZ(a, get(a[1])) }
            d.s("nInvert(JJ)Z") { _, a in
                guard let inv = invert(get(a[0])) else { return .z(false) }
                set(a[1], inv); return .z(true)
            }
            d.s("nMapPoints(J[FI[FIIZ)V") { _, a in
                guard let dst = a[1].obj as? JArray, let src = a[3].obj as? JArray else { return .void }
                let m = get(a[0]), di = Int(a[2].int), si = Int(a[4].int), n = Int(a[5].int), isPts = a[6].bool
                for k in 0..<n {
                    let x = Float(bitPattern: UInt32(truncatingIfNeeded: src.prims[si + 2 * k])), y = Float(bitPattern: UInt32(truncatingIfNeeded: src.prims[si + 2 * k + 1]))
                    let (mx, my) = isPts ? map(m, x, y) : (m[0] * x + m[1] * y, m[3] * x + m[4] * y)
                    dst.prims[di + 2 * k] = Int64(Int32(bitPattern: mx.bitPattern)); dst.prims[di + 2 * k + 1] = Int64(Int32(bitPattern: my.bitPattern))
                }
                return .void
            }
            d.s("nMapRect(JLandroid/graphics/RectF;Landroid/graphics/RectF;)Z") { vm, a in
                guard let dst = a[1].obj, let src = a[2].obj else { return .z(false) }
                let m = get(a[0])
                func f(_ o: JObject, _ n: String) -> Float { Float(bitPattern: UInt32(truncatingIfNeeded: o.prims[o.cls.instanceField(n)!.slot])) }
                let l = f(src, "left"), t = f(src, "top"), r = f(src, "right"), b = f(src, "bottom")
                let pts = [map(m, l, t), map(m, r, t), map(m, l, b), map(m, r, b)]
                let xs = pts.map(\.0), ys = pts.map(\.1)
                AndroidConfig.setFloat(dst, "left", xs.min()!); AndroidConfig.setFloat(dst, "top", ys.min()!)
                AndroidConfig.setFloat(dst, "right", xs.max()!); AndroidConfig.setFloat(dst, "bottom", ys.max()!)
                return .z(m[1] == 0 && m[3] == 0)
            }
            d.s("nMapRadius(JF)F") { _, a in
                let m = get(a[0]), r = a[1].float
                let (x1, y1) = (m[0] * r, m[3] * r), (x2, y2) = (m[1] * r, m[4] * r)
                return .f(sqrt(sqrt(x1 * x1 + y1 * y1) * sqrt(x2 * x2 + y2 * y2)))
            }
            d.s("nGetValues(J[F)V") { _, a in
                guard let arr = a[1].obj as? JArray else { return .void }
                for (i, v) in get(a[0]).enumerated() where i < arr.prims.count { arr.prims[i] = Int64(Int32(bitPattern: v.bitPattern)) }
                return .void
            }
            d.s("nSetValues(J[F)V") { _, a in
                guard let arr = a[1].obj as? JArray, arr.prims.count >= 9 else { return .void }
                set(a[0], (0..<9).map { Float(bitPattern: UInt32(truncatingIfNeeded: arr.prims[$0])) }); return .void
            }
            d.s("nEquals(JJ)Z") { _, a in .z(get(a[0]) == get(a[1])) }
            d.s("nSetRectToRect(JLandroid/graphics/RectF;Landroid/graphics/RectF;I)Z") { _, a in
                guard let s = a[1].obj, let t = a[2].obj else { return .z(false) }
                func f(_ o: JObject, _ n: String) -> Float { Float(bitPattern: UInt32(truncatingIfNeeded: o.prims[o.cls.instanceField(n)!.slot])) }
                let sw = f(s, "right") - f(s, "left"), sh = f(s, "bottom") - f(s, "top")
                guard sw > 0, sh > 0 else { set(a[0], identity); return .z(false) }
                var sx = (f(t, "right") - f(t, "left")) / sw, sy = (f(t, "bottom") - f(t, "top")) / sh
                var tx = f(t, "left") - f(s, "left") * sx, ty = f(t, "top") - f(s, "top") * sy
                if a[3].int != 0 {   // START/CENTER/END keep the aspect ratio
                    let k = min(sx, sy); let dw = (f(t, "right") - f(t, "left")) - sw * k, dh = (f(t, "bottom") - f(t, "top")) - sh * k
                    let frac: Float = a[3].int == 2 ? 0.5 : a[3].int == 3 ? 1 : 0
                    sx = k; sy = k; tx = f(t, "left") - f(s, "left") * k + dw * frac; ty = f(t, "top") - f(s, "top") * k + dh * frac
                }
                set(a[0], [sx, 0, tx, 0, sy, ty, 0, 0, 1]); return .z(true)
            }
            d.s("nSetPolyToPoly(J[FI[FII)Z") { _, a in .z(a[5].int == 0) }
        }
    }
}
