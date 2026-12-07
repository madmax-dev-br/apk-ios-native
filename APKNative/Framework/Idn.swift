import Foundation

/// java.net.IDN (ICU natives on Android): internationalized host names to and from their ASCII (Punycode, RFC 3492)
/// form, label by label. OkHttp canonicalizes every host through toASCII.
enum Idn {
    static func register(_ fw: Framework) {
        let S = "Ljava/lang/String;", IDN = "Ljava/net/IDN;"
        fw.define(IDN, "Ljava/lang/Object;") { d in
            d.statics = [("ALLOW_UNASSIGNED", "I"), ("USE_STD3_ASCII_RULES", "I")]
            d.staticInit = { _, c in c.staticPrims[0] = 1; c.staticPrims[1] = 2 }
            let ascii: NativeFn = { vm, a in
                guard let s = vm.str(a[0]) else { throw try vm.npe("input") }
                guard let r = toASCII(s) else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "The input does not conform to the STD 3 ASCII rules: \(s)") }
                return vm.jstr(r)
            }
            let unicode: NativeFn = { vm, a in
                guard let s = vm.str(a[0]) else { throw try vm.npe("input") }
                return vm.jstr(toUnicode(s))
            }
            d.s("toASCII(\(S))\(S)", ascii); d.s("toASCII(\(S)I)\(S)", ascii)
            d.s("toUnicode(\(S))\(S)", unicode); d.s("toUnicode(\(S)I)\(S)", unicode)
        }
    }

    private static let base = 36, tMin = 1, tMax = 26, skew = 38, damp = 700, initialBias = 72, initialN = 128

    private static func labels(_ s: String) -> [String] {
        s.split(omittingEmptySubsequences: false) { $0 == "." || $0 == "\u{3002}" || $0 == "\u{FF0E}" || $0 == "\u{FF61}" }.map(String.init)
    }

    static func toASCII(_ host: String) -> String? {
        var out: [String] = []
        for label in labels(host) {
            if label.unicodeScalars.allSatisfy({ $0.isASCII }) { out.append(label); continue }
            guard let p = encode(label.precomposedStringWithCompatibilityMapping.lowercased()) else { return nil }
            out.append("xn--" + p)
        }
        return out.joined(separator: ".")
    }

    static func toUnicode(_ host: String) -> String {
        labels(host).map { l in
            guard l.lowercased().hasPrefix("xn--"), let u = decode(String(l.dropFirst(4))) else { return l }
            return u
        }.joined(separator: ".")
    }

    private static func adapt(_ delta0: Int, _ numPoints: Int, _ first: Bool) -> Int {
        var delta = first ? delta0 / damp : delta0 / 2
        delta += delta / numPoints
        var k = 0
        while delta > ((base - tMin) * tMax) / 2 { delta /= base - tMin; k += base }
        return k + (base - tMin + 1) * delta / (delta + skew)
    }
    private static func digit(_ d: Int) -> Character { Character(UnicodeScalar(UInt8(d < 26 ? d + 97 : d + 22))) }

    private static func encode(_ input: String) -> String? {
        let cps = input.unicodeScalars.map { Int($0.value) }
        var out = String(cps.filter { $0 < 0x80 }.map { Character(UnicodeScalar(UInt8($0))) })
        let b = out.count
        var h = b
        if b > 0 { out.append("-") }
        var n = initialN, delta = 0, bias = initialBias
        while h < cps.count {
            guard let m = cps.filter({ $0 >= n }).min() else { return nil }
            delta += (m - n) * (h + 1); n = m
            for c in cps {
                if c < n { delta += 1 }
                if c == n {
                    var q = delta, k = base
                    while true {
                        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                        if q < t { break }
                        out.append(digit(t + (q - t) % (base - t))); q = (q - t) / (base - t); k += base
                    }
                    out.append(digit(q))
                    bias = adapt(delta, h + 1, h == b); delta = 0; h += 1
                }
            }
            delta += 1; n += 1
        }
        return out
    }

    private static func decode(_ input: String) -> String? {
        var out: [Int] = []
        var chars = Array(input.unicodeScalars)
        if let dash = chars.lastIndex(of: "-") { out = chars[..<dash].map { Int($0.value) }; chars = Array(chars[(dash + 1)...]) }
        var n = initialN, i = 0, bias = initialBias, pos = 0
        while pos < chars.count {
            let old = i
            var w = 1, k = base
            while true {
                guard pos < chars.count else { return nil }
                let c = Int(chars[pos].value); pos += 1
                let d = c >= 48 && c <= 57 ? c - 22 : c >= 65 && c <= 90 ? c - 65 : c >= 97 && c <= 122 ? c - 97 : base
                guard d < base else { return nil }
                i += d * w
                let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                if d < t { break }
                w *= base - t; k += base
            }
            bias = adapt(i - old, out.count + 1, old == 0)
            n += i / (out.count + 1); i %= out.count + 1
            out.insert(n, at: i); i += 1
        }
        return String(String.UnicodeScalarView(out.compactMap { UnicodeScalar(UInt32($0)) }))
    }
}
