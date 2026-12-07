import Foundation

/// android.icu.text.BreakIterator (behind java.text.BreakIterator): character, word, line and sentence
/// boundaries of a text, as UTF-16 offsets, computed with Foundation's text segmentation.
enum BreakIterators {
    static let BI = "Landroid/icu/text/BreakIterator;", S = "Ljava/lang/String;", CI = "Ljava/text/CharacterIterator;",
               L = "Ljava/util/Locale;", ULOC = "Landroid/icu/util/ULocale;"

    final class Model: PropBag {
        var props: [String: Value] = [:]
        var kind = 0          // 0 character, 1 word, 2 line, 3 sentence
        var text = ""
        var bounds: [Int] = [0]
        var at = 0            // index into bounds
        var textObj: JObject?
        func compute() {
            let ns = text as NSString, n = ns.length
            var b = Set<Int>([0, n])
            switch kind {
            case 0:
                var i = 0
                while i < n { let r = ns.rangeOfComposedCharacterSequence(at: i); i = r.location + max(1, r.length); b.insert(i) }
            case 1:
                ns.enumerateSubstrings(in: NSRange(location: 0, length: n), options: [.byWords, .substringNotRequired]) { _, r, _, _ in
                    b.insert(r.location); b.insert(r.location + r.length)
                }
            case 3:
                ns.enumerateSubstrings(in: NSRange(location: 0, length: n), options: [.bySentences, .substringNotRequired]) { _, _, e, _ in
                    b.insert(e.location); b.insert(e.location + e.length)
                }
            default:
                // a line may break after a run of spaces, after a hyphen, around CJK characters and after a newline
                var i = 0
                while i < n {
                    let c = ns.character(at: i)
                    if c == 32 || c == 9 || c == 0x3000 {
                        var j = i; while j < n, [32, 9, 0x3000].contains(ns.character(at: j)) { j += 1 }
                        b.insert(j); i = j; continue
                    }
                    if c == 10 || c == 0x2D || (c >= 0x2E80 && c <= 0x9FFF) { b.insert(i + 1) }
                    if c >= 0x2E80 && c <= 0x9FFF { b.insert(i) }
                    i += 1
                }
            }
            bounds = b.filter { $0 >= 0 && $0 <= n }.sorted()
            at = 0
        }
    }

    static func register(_ fw: Framework) {
        func m(_ v: Value) -> Model? { v.obj?.peer as? Model }
        fw.define(BI, "Ljava/lang/Object;", interfaces: ["Ljava/lang/Cloneable;"]) { d in
            d.peer = { Model() }
            d.statics = [("DONE", "I")]
            d.staticInit = { _, c in c.staticPrims[0] = -1 }
            d.m("<init>()V") { _, _ in .void }
            for (name, kind) in [("getCharacterInstance", 0), ("getWordInstance", 1), ("getLineInstance", 2), ("getSentenceInstance", 3)] {
                let make: NativeFn = { vm, _ in
                    let o = try vm.new(BI); (o.peer as? Model)?.kind = kind; return .ref(o)
                }
                d.s("\(name)()\(BI)", make)
                d.s("\(name)(\(L))\(BI)", make)
                d.s("\(name)(\(ULOC))\(BI)", make)
            }
            d.m("setText(\(S))V") { vm, a in
                guard let x = m(a[0]) else { return .void }
                x.text = vm.str(a[1]) ?? ""; x.textObj = nil; x.compute(); return .void
            }
            d.m("setText(Ljava/lang/CharSequence;)V") { vm, a in
                guard let x = m(a[0]) else { return .void }
                x.text = try a[1].obj.map { try vm.toJavaString($0) } ?? ""; x.compute(); return .void
            }
            d.m("setText(\(CI))V") { vm, a in
                guard let x = m(a[0]), let it = a[1].obj else { return .void }
                // read the whole iterator: first() .. next() until DONE (0xFFFF)
                var units = [UInt16]()
                let begin = try vm.callVirtual(it, "getBeginIndex", "()I").int, end = try vm.callVirtual(it, "getEndIndex", "()I").int
                var c = try vm.callVirtual(it, "first", "()C").int
                var guardN = 0
                while c != 0xFFFF, guardN < Int(end - begin) + 1 { units.append(UInt16(truncatingIfNeeded: c)); c = try vm.callVirtual(it, "next", "()C").int; guardN += 1 }
                _ = try vm.callVirtual(it, "first", "()C")
                x.text = String(utf16CodeUnits: units, count: units.count); x.textObj = it
                x.compute()
                if begin != 0 { x.bounds = x.bounds.map { $0 + Int(begin) } }
                return .void
            }
            d.m("getText()\(CI)") { vm, a in
                if let o = m(a[0])?.textObj { return .ref(o) }
                let it = try vm.new("Ljava/text/StringCharacterIterator;")
                _ = try vm.callVirtual(it, "<init>", "(\(S))V", [vm.jstr(m(a[0])?.text ?? "")])
                return .ref(it)
            }
            d.m("first()I") { _, a in guard let x = m(a[0]) else { return .i(-1) }; x.at = 0; return .i(Int32(x.bounds.first ?? 0)) }
            d.m("last()I") { _, a in guard let x = m(a[0]) else { return .i(-1) }; x.at = x.bounds.count - 1; return .i(Int32(x.bounds.last ?? 0)) }
            d.m("current()I") { _, a in guard let x = m(a[0]), x.at < x.bounds.count else { return .i(-1) }; return .i(Int32(x.bounds[x.at])) }
            d.m("next()I") { _, a in
                guard let x = m(a[0]), x.at + 1 < x.bounds.count else { return .i(-1) }
                x.at += 1; return .i(Int32(x.bounds[x.at]))
            }
            d.m("next(I)I") { _, a in
                guard let x = m(a[0]) else { return .i(-1) }
                let t = x.at + Int(a[1].int)
                guard t >= 0, t < x.bounds.count else { x.at = max(0, min(t, x.bounds.count - 1)); return .i(-1) }
                x.at = t; return .i(Int32(x.bounds[t]))
            }
            d.m("previous()I") { _, a in
                guard let x = m(a[0]), x.at > 0 else { return .i(-1) }
                x.at -= 1; return .i(Int32(x.bounds[x.at]))
            }
            d.m("following(I)I") { _, a in
                guard let x = m(a[0]), let i = x.bounds.firstIndex(where: { $0 > Int(a[1].int) }) else {
                    if let x = m(a[0]) { x.at = x.bounds.count - 1 }
                    return .i(-1)
                }
                x.at = i; return .i(Int32(x.bounds[i]))
            }
            d.m("preceding(I)I") { _, a in
                guard let x = m(a[0]), let i = x.bounds.lastIndex(where: { $0 < Int(a[1].int) }) else {
                    if let x = m(a[0]) { x.at = 0 }
                    return .i(-1)
                }
                x.at = i; return .i(Int32(x.bounds[i]))
            }
            d.m("isBoundary(I)Z") { _, a in
                guard let x = m(a[0]) else { return .z(false) }
                if let i = x.bounds.firstIndex(of: Int(a[1].int)) { x.at = i; return .z(true) }
                if let i = x.bounds.firstIndex(where: { $0 > Int(a[1].int) }) { x.at = i }
                return .z(false)
            }
            d.m("getRuleStatus()I") { _, a in
                // word iterators: a segment that has letters is a "word" (UBRK_WORD_LETTER 200), else none (0)
                guard let x = m(a[0]), x.kind == 1, x.at > 0 else { return .i(0) }
                let ns = x.text as NSString, lo = x.bounds[x.at - 1], hi = x.bounds[x.at]
                let s = ns.substring(with: NSRange(location: lo, length: max(0, hi - lo)))
                return .i(s.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) } ? 200 : 0)
            }
            d.m("clone()Ljava/lang/Object;") { vm, a in
                let o = try vm.new(BI)
                if let s = m(a[0]), let t = o.peer as? Model { t.kind = s.kind; t.text = s.text; t.bounds = s.bounds; t.at = s.at; t.textObj = s.textObj }
                return .ref(o)
            }
        }
    }
}
