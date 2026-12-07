import Foundation

/// The rest of java.lang.String on the Swift string bridge: constructors from bytes/chars/code points, charsets,
/// code points, regionMatches, join/repeat/strip, and String.format with java.util.Formatter's syntax.
enum JavaStrings {
    static let S = "Ljava/lang/String;", CS = "Ljava/lang/CharSequence;", CHARSET = "Ljava/nio/charset/Charset;"

    static func register(_ fw: Framework) {
        builder(fw)
        guard let d = fw.definition(S) else { return }
        func s(_ v: Value) -> JString { v.obj as! JString }
        func set(_ a: [Value], _ str: String) -> Value { s(a[0]).value = str; return .void }

        // constructors (new-instance made an empty JString; <init> fills it)
        d.m("<init>(\(S))V") { vm, a in set(a, vm.str(a[1]) ?? "") }
        d.m("<init>(Ljava/lang/StringBuilder;)V") { vm, a in set(a, try vm.toJavaString(a[1].obj)) }
        d.m("<init>(Ljava/lang/StringBuffer;)V") { vm, a in set(a, try vm.toJavaString(a[1].obj)) }
        d.m("<init>([C)V") { _, a in set(a, chars(a[1], 0, nil)) }
        d.m("<init>([CII)V") { _, a in set(a, chars(a[1], Int(a[2].int), Int(a[3].int))) }
        d.m("<init>([III)V") { _, a in
            let arr = a[1].obj as! JArray, off = Int(a[2].int), n = Int(a[3].int)
            var out = String.UnicodeScalarView()
            for i in off..<off + n { if let u = Unicode.Scalar(UInt32(truncatingIfNeeded: arr.prims[i])) { out.append(u) } }
            return set(a, String(out))
        }
        d.m("<init>([B)V") { vm, a in set(a, try decode(vm, AndroidUtil.bytes(a[1]), "UTF-8")) }
        d.m("<init>([BII)V") { vm, a in set(a, try decode(vm, AndroidUtil.bytes(a[1], Int(a[2].int), Int(a[3].int)), "UTF-8")) }
        // String(byte[] ascii, int hibyte, int offset, int count): each char is hibyte << 8 | byte (java.util.Base64 uses it)
        d.m("<init>([BIII)V") { _, a in
            let hi = UInt16(a[2].int & 0xff) << 8
            let units = AndroidUtil.bytes(a[1], Int(a[3].int), Int(a[4].int)).map { hi | UInt16($0) }
            return set(a, String(utf16CodeUnits: units, count: units.count))
        }
        d.m("<init>([BI)V") { _, a in
            let hi = UInt16(a[2].int & 0xff) << 8
            let units = AndroidUtil.bytes(a[1]).map { hi | UInt16($0) }
            return set(a, String(utf16CodeUnits: units, count: units.count))
        }
        d.m("<init>([B\(S))V") { vm, a in set(a, try decode(vm, AndroidUtil.bytes(a[1]), vm.str(a[2]) ?? "UTF-8")) }
        d.m("<init>([BII\(S))V") { vm, a in set(a, try decode(vm, AndroidUtil.bytes(a[1], Int(a[2].int), Int(a[3].int)), vm.str(a[4]) ?? "UTF-8")) }
        d.m("<init>([B\(CHARSET))V") { vm, a in set(a, try decode(vm, AndroidUtil.bytes(a[1]), try charsetName(vm, a[2]))) }
        d.m("<init>([BII\(CHARSET))V") { vm, a in
            set(a, try decode(vm, AndroidUtil.bytes(a[1], Int(a[2].int), Int(a[3].int)), try charsetName(vm, a[4])))
        }
        d.m("<init>([BI)V") { _, a in   // deprecated: high byte for every char
            set(a, String(decoding: AndroidUtil.bytes(a[1]).map { UInt16(a[2].int & 0xff) << 8 | UInt16($0) }, as: UTF16.self))
        }

        // bytes
        d.m("getBytes()[B") { vm, a in .ref(try AndroidUtil.byteArray(vm, Array(s(a[0]).value.utf8))) }
        d.m("getBytes(\(S))[B") { vm, a in .ref(try AndroidUtil.byteArray(vm, try encode(vm, s(a[0]).value, vm.str(a[1]) ?? "UTF-8"))) }
        d.m("getBytes(\(CHARSET))[B") { vm, a in .ref(try AndroidUtil.byteArray(vm, try encode(vm, s(a[0]).value, try charsetName(vm, a[1])))) }
        d.m("getChars(II[CI)V") { vm, a in
            let u = s(a[0]).utf16, b = Int(a[1].int), e = Int(a[2].int), off = Int(a[4].int)
            guard let dst = a[3].obj as? JArray, b >= 0, e <= u.count, b <= e, off + e - b <= dst.length else {
                throw try vm.javaException("Ljava/lang/StringIndexOutOfBoundsException;", "getChars \(b)..\(e)")
            }
            for i in b..<e { dst.prims[off + i - b] = Int64(u[i]) }
            return .void
        }

        // code points
        d.m("codePointAt(I)I") { vm, a in
            let u = s(a[0]).utf16, i = Int(a[1].int)
            guard i >= 0, i < u.count else { throw try vm.javaException("Ljava/lang/StringIndexOutOfBoundsException;", "index=\(i) length=\(u.count)") }
            if UTF16.isLeadSurrogate(u[i]), i + 1 < u.count, UTF16.isTrailSurrogate(u[i + 1]) {
                return .i(Int32(0x10000 + ((Int(u[i]) - 0xD800) << 10) + (Int(u[i + 1]) - 0xDC00)))
            }
            return .i(Int32(u[i]))
        }
        d.m("codePointBefore(I)I") { vm, a in
            let u = s(a[0]).utf16, i = Int(a[1].int) - 1
            guard i >= 0, i < u.count else { throw try vm.javaException("Ljava/lang/StringIndexOutOfBoundsException;", "index=\(i + 1)") }
            if UTF16.isTrailSurrogate(u[i]), i > 0, UTF16.isLeadSurrogate(u[i - 1]) {
                return .i(Int32(0x10000 + ((Int(u[i - 1]) - 0xD800) << 10) + (Int(u[i]) - 0xDC00)))
            }
            return .i(Int32(u[i]))
        }
        d.m("codePointCount(II)I") { _, a in
            let u = s(a[0]).utf16[Int(a[1].int)..<Int(a[2].int)]
            return .i(Int32(String(decoding: Array(u), as: UTF16.self).unicodeScalars.count))
        }
        d.m("offsetByCodePoints(II)I") { _, a in
            let u = s(a[0]).utf16
            var i = Int(a[1].int), n = Int(a[2].int)
            while n > 0, i < u.count { i += (UTF16.isLeadSurrogate(u[i]) && i + 1 < u.count) ? 2 : 1; n -= 1 }
            while n < 0, i > 0 { i -= (i > 1 && UTF16.isTrailSurrogate(u[i - 1])) ? 2 : 1; n += 1 }
            return .i(Int32(i))
        }

        // searching and comparing
        d.m("lastIndexOf(\(S))I") { _, a in .i(lastIndex(s(a[0]).utf16, s(a[1]).utf16, s(a[0]).utf16.count)) }
        d.m("lastIndexOf(\(S)I)I") { _, a in .i(lastIndex(s(a[0]).utf16, s(a[1]).utf16, Int(a[2].int))) }
        d.m("lastIndexOf(II)I") { _, a in
            let u = s(a[0]).utf16, c = UInt16(truncatingIfNeeded: a[1].int)
            var i = min(Int(a[2].int), u.count - 1)
            while i >= 0 { if u[i] == c { return .i(Int32(i)) }; i -= 1 }
            return .i(-1)
        }
        d.m("startsWith(\(S)I)Z") { _, a in
            let u = s(a[0]).utf16, p = s(a[1]).utf16, off = Int(a[2].int)
            guard off >= 0, off + p.count <= u.count else { return .z(false) }
            return .z(Array(u[off..<off + p.count]) == p)
        }
        d.m("regionMatches(I\(S)II)Z") { _, a in
            .z(region(s(a[0]).utf16, Int(a[1].int), s(a[2]).utf16, Int(a[3].int), Int(a[4].int), ignoreCase: false))
        }
        d.m("regionMatches(ZI\(S)II)Z") { _, a in
            .z(region(s(a[0]).utf16, Int(a[2].int), s(a[3]).utf16, Int(a[4].int), Int(a[5].int), ignoreCase: a[1].bool))
        }
        d.m("compareToIgnoreCase(\(S))I") { _, a in
            let x = Array(s(a[0]).value.lowercased().utf16), y = Array(s(a[1]).value.lowercased().utf16)
            for (p, q) in zip(x, y) where p != q { return .i(Int32(p) - Int32(q)) }
            return .i(Int32(x.count - y.count))
        }
        d.m("contentEquals(Ljava/lang/StringBuffer;)Z") { vm, a in .z(s(a[0]).value == (try vm.toJavaString(a[1].obj))) }

        // derived strings
        d.m("repeat(I)\(S)") { vm, a in
            guard a[1].int >= 0 else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "count is negative: \(a[1].int)") }
            return vm.jstr(String(repeating: s(a[0]).value, count: Int(a[1].int)))
        }
        d.m("strip()\(S)") { vm, a in vm.jstr(s(a[0]).value.trimmingCharacters(in: .whitespacesAndNewlines)) }
        d.m("stripLeading()\(S)") { vm, a in vm.jstr(String(s(a[0]).value.drop { $0.isWhitespace })) }
        d.m("stripTrailing()\(S)") { vm, a in
            var v = s(a[0]).value; while v.last?.isWhitespace == true { v.removeLast() }; return vm.jstr(v)
        }
        d.m("isBlank()Z") { _, a in .z(s(a[0]).value.allSatisfy { $0.isWhitespace }) }
        d.m("lastIndexOf(I)I") { _, a in
            let u = s(a[0]).utf16, c = UInt16(truncatingIfNeeded: a[1].int)
            return .i(Int32(u.lastIndex(of: c) ?? -1))
        }

        // statics
        d.s("format(\(S)[Ljava/lang/Object;)\(S)") { vm, a in vm.jstr(try format(vm, vm.str(a[0]) ?? "null", a[1].obj as? JArray)) }
        d.s("format(Ljava/util/Locale;\(S)[Ljava/lang/Object;)\(S)") { vm, a in vm.jstr(try format(vm, vm.str(a[1]) ?? "null", a[2].obj as? JArray)) }
        d.m("formatted([Ljava/lang/Object;)\(S)") { vm, a in vm.jstr(try format(vm, s(a[0]).value, a[1].obj as? JArray)) }
        d.s("join(\(CS)[\(CS))\(S)") { vm, a in
            let sep = try vm.text(a[0]) ?? "null"
            let parts = try (a[1].obj as? JArray)?.refs.map { try vm.toJavaString($0) } ?? []
            return vm.jstr(parts.joined(separator: sep))
        }
        d.s("join(\(CS)Ljava/lang/Iterable;)\(S)") { vm, a in
            let sep = try vm.text(a[0]) ?? "null"
            guard let it = try a[1].obj.map({ try vm.callVirtual($0, "iterator", "()Ljava/util/Iterator;").obj }) ?? nil else { throw try vm.npe("join") }
            var parts: [String] = []
            while try vm.callVirtual(it, "hasNext", "()Z").bool {
                parts.append(try vm.toJavaString(try vm.callVirtual(it, "next", "()Ljava/lang/Object;").obj))
            }
            return vm.jstr(parts.joined(separator: sep))
        }
        d.s("valueOf([CII)\(S)") { vm, a in vm.jstr(chars(a[0], Int(a[1].int), Int(a[2].int))) }
        d.s("copyValueOf([C)\(S)") { vm, a in vm.jstr(chars(a[0], 0, nil)) }
        d.s("copyValueOf([CII)\(S)") { vm, a in vm.jstr(chars(a[0], Int(a[1].int), Int(a[2].int))) }
    }

    // MARK: helpers

    static func chars(_ v: Value, _ off: Int, _ n: Int?) -> String {
        guard let arr = v.obj as? JArray else { return "" }
        let count = n ?? arr.length - off
        return String(decoding: (off..<off + count).map { UInt16(truncatingIfNeeded: arr.prims[$0]) }, as: UTF16.self)
    }
    static func lastIndex(_ u: [UInt16], _ p: [UInt16], _ from: Int) -> Int32 {
        var i = min(from, u.count - p.count)
        while i >= 0 { if Array(u[i..<i + p.count]) == p { return Int32(i) }; i -= 1 }
        return -1
    }
    static func region(_ u: [UInt16], _ off: Int, _ p: [UInt16], _ poff: Int, _ n: Int, ignoreCase: Bool) -> Bool {
        guard off >= 0, poff >= 0, off + n <= u.count, poff + n <= p.count else { return false }
        if n <= 0 { return true }
        let x = String(decoding: u[off..<off + n], as: UTF16.self), y = String(decoding: p[poff..<poff + n], as: UTF16.self)
        return ignoreCase ? x.lowercased() == y.lowercased() : x == y
    }
    static func charsetName(_ vm: VM, _ v: Value) throws -> String {
        guard let c = v.obj else { throw try vm.npe("charset == null") }
        return vm.str(try vm.callVirtual(c, "name", "()\(S)")) ?? "UTF-8"
    }
    static func encoding(_ vm: VM, _ name: String) throws -> String.Encoding? {
        switch name.uppercased().replacingOccurrences(of: "_", with: "-") {
        case "UTF-8", "UTF8": return nil   // nil: UTF-8 with Java's replacement on bad input
        case "ISO-8859-1", "ISO8859-1", "LATIN1": return .isoLatin1
        case "US-ASCII", "ASCII": return .ascii
        case "UTF-16": return .utf16
        case "UTF-16BE": return .utf16BigEndian
        case "UTF-16LE": return .utf16LittleEndian
        case "UTF-32": return .utf32
        case "WINDOWS-1252", "CP1252": return .windowsCP1252
        default: throw try vm.javaException("Ljava/io/UnsupportedEncodingException;", name)
        }
    }
    static func decode(_ vm: VM, _ b: [UInt8], _ name: String) throws -> String {
        guard let enc = try encoding(vm, name) else { return String(decoding: b, as: UTF8.self) }
        return String(bytes: b, encoding: enc) ?? String(decoding: b, as: UTF8.self)
    }
    static func encode(_ vm: VM, _ s: String, _ name: String) throws -> [UInt8] {
        guard let enc = try encoding(vm, name) else { return Array(s.utf8) }
        if enc == .utf16 { return [0xFE, 0xFF] + Array(s.data(using: .utf16BigEndian) ?? Data()) }
        return Array(s.data(using: enc, allowLossyConversion: true) ?? Data())
    }

    // MARK: java.util.Formatter syntax: %[index$][flags][width][.precision]conversion

    static func format(_ vm: VM, _ fmt: String, _ args: JArray?) throws -> String {
        var out = ""
        var it = Array(fmt.unicodeScalars)[...]
        var next = 0, last = -1
        func arg(_ i: Int) throws -> JObject? {
            guard let args, i >= 0, i < args.length else {
                throw try vm.javaException("Ljava/util/MissingFormatArgumentException;", "Format specifier '%\(i + 1)'")
            }
            return args.refs[i]
        }
        while let c = it.popFirst() {
            guard c == "%" else { out.unicodeScalars.append(c); continue }
            var spec = ""
            while let n = it.first, "0123456789$-#+ ,(.<".unicodeScalars.contains(n) { spec.unicodeScalars.append(n); it.removeFirst() }
            guard var conv = it.popFirst() else { throw try vm.javaException("Ljava/util/UnknownFormatConversionException;", "%") }
            if conv == "%" { out += pad("%", spec: spec); continue }
            if conv == "n" { out += "\n"; continue }
            var dateConv: Unicode.Scalar?
            if conv == "t" || conv == "T" { dateConv = it.popFirst() }
            // argument index
            var index: Int
            if spec.hasPrefix("<") { index = last; spec.removeFirst() }
            else if let dollar = spec.firstIndex(of: "$"), let n = Int(spec[..<dollar]) { index = n - 1; spec = String(spec[spec.index(after: dollar)...]) }
            else { index = next; next += 1 }
            last = index
            let flags = spec.prefix { "-#+ 0,(".contains($0) }
            let rest = spec.dropFirst(flags.count)
            let width = Int(rest.split(separator: ".", omittingEmptySubsequences: false).first ?? "") ?? 0
            let precision = rest.contains(".") ? Int(rest.split(separator: ".", omittingEmptySubsequences: false).last ?? "") : nil
            let upper = conv.properties.isUppercase
            if upper { conv = Unicode.Scalar(conv.value + 32)! }
            let o = try arg(index)
            var text: String
            switch conv {
            case "s":
                text = try vm.toJavaString(o)
                if let p = precision { text = String(text.prefix(p)) }
            case "b": text = o == nil ? "false" : o!.cls.name == "Ljava/lang/Boolean;" ? (o!.prims[0] != 0 ? "true" : "false") : "true"
            case "h": text = o == nil ? "null" : String(UInt32(bitPattern: (try vm.callVirtual(o!, "hashCode", "()I")).int), radix: 16)
            case "c":
                guard let o else { text = "null"; break }
                let cp = UInt32(truncatingIfNeeded: o.prims.first ?? 0)
                text = Unicode.Scalar(cp).map { String(Character($0)) } ?? "\u{FFFD}"
            case "d", "o", "x":
                guard let o else { text = "null"; break }
                text = try integer(vm, o, conv, flags: String(flags))
            case "e", "f", "g", "a":
                guard let o else { text = "null"; break }
                text = try floating(vm, o, conv, flags: String(flags), precision: precision)
            case "t":
                text = try vm.toJavaString(o)   // date/time conversions print the value as is
                _ = dateConv
            default:
                throw try vm.javaException("Ljava/util/UnknownFormatConversionException;", "Conversion = '\(conv)'")
            }
            if upper { text = text.uppercased() }
            out += pad(text, width: width, left: flags.contains("-"), zero: flags.contains("0") && "doxefga".unicodeScalars.contains(conv))
        }
        return out
    }

    private static func pad(_ s: String, spec: String) -> String {
        let width = Int(spec.filter(\.isNumber)) ?? 0
        return pad(s, width: width, left: spec.contains("-"), zero: false)
    }
    private static func pad(_ s: String, width: Int, left: Bool, zero: Bool) -> String {
        let n = s.count
        guard width > n else { return s }
        let fill = String(repeating: zero ? "0" : " ", count: width - n)
        if left { return s + String(repeating: " ", count: width - n) }
        if zero, let first = s.first, "+- (".contains(first) { return String(first) + fill + s.dropFirst() }
        if zero, s.hasPrefix("0x") || s.hasPrefix("0X") { return String(s.prefix(2)) + fill + s.dropFirst(2) }
        return fill + s
    }

    private static func group(_ digits: String) -> String {
        var out = "", count = 0
        for ch in digits.reversed() { if count > 0 && count % 3 == 0 { out.append(",") }; out.append(ch); count += 1 }
        return String(out.reversed())
    }

    private static func integer(_ vm: VM, _ o: JObject, _ conv: Unicode.Scalar, flags: String) throws -> String {
        let bits: Int
        switch o.cls.name {
        case "Ljava/lang/Long;": bits = 64
        case "Ljava/lang/Integer;": bits = 32
        case "Ljava/lang/Short;": bits = 16
        case "Ljava/lang/Byte;": bits = 8
        default:   // BigInteger and the like: their decimal text
            let t = try vm.toJavaString(o)
            if conv == "d" { return flags.contains(",") ? (t.hasPrefix("-") ? "-" + group(String(t.dropFirst())) : group(t)) : t }
            guard let v = Int64(t) else { return t }
            return String(v, radix: conv == "x" ? 16 : 8)
        }
        let v = o.prims[0]
        if conv == "d" {
            var t = String(v.magnitude)
            if flags.contains(",") { t = group(t) }
            if v < 0 { t = flags.contains("(") ? "(" + t + ")" : "-" + t }
            else if flags.contains("+") { t = "+" + t } else if flags.contains(" ") { t = " " + t }
            return t
        }
        let u = bits == 64 ? UInt64(bitPattern: v) : UInt64(bitPattern: v) & ((1 << UInt64(bits)) - 1)
        let t = String(u, radix: conv == "x" ? 16 : 8)
        return flags.contains("#") ? (conv == "x" ? "0x" : "0") + t : t
    }

    private static func floating(_ vm: VM, _ o: JObject, _ conv: Unicode.Scalar, flags: String, precision: Int?) throws -> String {
        let v: Double
        switch o.cls.name {
        case "Ljava/lang/Double;": v = Double(bitPattern: UInt64(bitPattern: o.prims[0]))
        case "Ljava/lang/Float;": v = Double(Float(bitPattern: UInt32(truncatingIfNeeded: o.prims[0])))
        default:
            guard let d = Double(try vm.toJavaString(o)) else {
                throw try vm.javaException("Ljava/util/IllegalFormatConversionException;", "\(conv) != \(o.cls.javaName)")
            }
            v = d
        }
        if v.isNaN { return "NaN" }
        if v.isInfinite { return v < 0 ? (flags.contains("(") ? "(Infinity)" : "-Infinity") : (flags.contains("+") ? "+Infinity" : "Infinity") }
        let p = precision ?? 6
        var t: String
        switch conv {
        case "f": t = String(format: "%.\(p)f", v.magnitude)
        case "e": t = String(format: "%.\(p)e", v.magnitude)
        case "a": t = String(format: "%a", v.magnitude)
        default: t = String(format: "%.\(max(p, 1))g", v.magnitude)
        }
        if flags.contains(","), conv == "f" {
            let parts = t.split(separator: ".", maxSplits: 1)
            t = group(String(parts[0])) + (parts.count > 1 ? "." + parts[1] : "")
        }
        if v.sign == .minus && v != 0 || (v == 0 && v.sign == .minus) {
            t = flags.contains("(") ? "(" + t + ")" : "-" + t
        } else if flags.contains("+") { t = "+" + t } else if flags.contains(" ") { t = " " + t }
        return t
    }

    /// The rest of StringBuilder (and so StringBuffer, cloned from it): editing on the UTF-16 units, as Java counts.
    static func builder(_ fw: Framework) {
        guard let d = fw.definition("Ljava/lang/StringBuilder;") else { return }
        let R = "Ljava/lang/StringBuilder;"
        func b(_ v: Value) -> Box<String> { v.obj!.peer as! Box<String> }
        func units(_ v: Value) -> [UInt16] { Array(b(v).value.utf16) }
        func store(_ v: Value, _ u: [UInt16]) { b(v).value = String(decoding: u, as: UTF16.self) }
        func chars(_ v: Value, _ off: Int = 0, _ n: Int? = nil) -> [UInt16] {
            guard let arr = v.obj as? JArray else { return Array("null".utf16) }
            let len = n ?? arr.length - off
            return (off..<off + len).map { UInt16(truncatingIfNeeded: arr.prims[$0]) }
        }
        func bounds(_ vm: VM, _ i: Int, _ n: Int) throws {
            guard i >= 0, i <= n else { throw try vm.javaException("Ljava/lang/StringIndexOutOfBoundsException;", "index \(i),length \(n)") }
        }
        d.m("append([C)\(R)") { _, a in store(a[0], units(a[0]) + chars(a[1])); return a[0] }
        d.m("append([CII)\(R)") { _, a in store(a[0], units(a[0]) + chars(a[1], Int(a[2].int), Int(a[3].int))); return a[0] }
        d.m("append(Ljava/lang/StringBuffer;)\(R)") { vm, a in b(a[0]).value += try vm.text(a[1]) ?? "null"; return a[0] }
        d.m("append(\(R))\(R)") { vm, a in b(a[0]).value += try vm.text(a[1]) ?? "null"; return a[0] }
        d.m("appendCodePoint(I)\(R)") { _, a in
            if let sc = Unicode.Scalar(UInt32(bitPattern: a[1].int)) { b(a[0]).value.unicodeScalars.append(sc) }
            return a[0]
        }
        d.m("delete(II)\(R)") { vm, a in
            var u = units(a[0]); let st = Int(a[1].int), en = min(Int(a[2].int), u.count)
            guard st >= 0, st <= en else { throw try vm.javaException("Ljava/lang/StringIndexOutOfBoundsException;", "start \(st), end \(en), length \(u.count)") }
            u.removeSubrange(st..<en); store(a[0], u); return a[0]
        }
        d.m("deleteCharAt(I)\(R)") { vm, a in
            var u = units(a[0]); let i = Int(a[1].int)
            guard i >= 0, i < u.count else { throw try vm.javaException("Ljava/lang/StringIndexOutOfBoundsException;", "index \(i),length \(u.count)") }
            u.remove(at: i); store(a[0], u); return a[0]
        }
        d.m("replace(IILjava/lang/String;)\(R)") { vm, a in
            var u = units(a[0]); let st = Int(a[1].int), en = min(Int(a[2].int), u.count)
            try bounds(vm, st, u.count)
            u.replaceSubrange(st..<max(st, en), with: Array((try vm.text(a[3]) ?? "null").utf16)); store(a[0], u); return a[0]
        }
        func insert(_ sig: String, _ f: @escaping (VM, Value) throws -> [UInt16]) {
            d.m("insert(I\(sig))\(R)") { vm, a in
                var u = units(a[0]); let i = Int(a[1].int)
                try bounds(vm, i, u.count)
                u.insert(contentsOf: try f(vm, a[2]), at: i); store(a[0], u); return a[0]
            }
        }
        insert("C") { _, v in [UInt16(truncatingIfNeeded: v.int)] }
        insert("I") { _, v in Array(String(v.int).utf16) }
        insert("J") { _, v in Array(String(v.long).utf16) }
        insert("Z") { _, v in Array((v.bool ? "true" : "false").utf16) }
        insert("[C") { _, v in chars(v) }
        insert("Ljava/lang/Object;") { vm, v in Array((try vm.toJavaString(v.obj)).utf16) }
        insert("Ljava/lang/CharSequence;") { vm, v in Array((try vm.text(v) ?? "null").utf16) }
        d.m("setCharAt(IC)V") { vm, a in
            var u = units(a[0]); let i = Int(a[1].int)
            guard i >= 0, i < u.count else { throw try vm.javaException("Ljava/lang/StringIndexOutOfBoundsException;", "index \(i),length \(u.count)") }
            u[i] = UInt16(truncatingIfNeeded: a[2].int); store(a[0], u); return .void
        }
        func find(_ hay: [UInt16], _ needle: [UInt16], from: Int, last: Bool) -> Int {
            guard needle.count <= hay.count else { return -1 }
            let maxStart = hay.count - needle.count
            let range: [Int] = last ? Array(stride(from: min(from, maxStart), through: 0, by: -1)) : Array(stride(from: max(from, 0), through: maxStart, by: 1))
            for i in range where Array(hay[i..<i + needle.count]) == needle { return i }
            return -1
        }
        d.m("indexOf(Ljava/lang/String;)I") { vm, a in .i(Int32(find(units(a[0]), Array((try vm.text(a[1]) ?? "").utf16), from: 0, last: false))) }
        d.m("indexOf(Ljava/lang/String;I)I") { vm, a in .i(Int32(find(units(a[0]), Array((try vm.text(a[1]) ?? "").utf16), from: Int(a[2].int), last: false))) }
        d.m("lastIndexOf(Ljava/lang/String;)I") { vm, a in .i(Int32(find(units(a[0]), Array((try vm.text(a[1]) ?? "").utf16), from: Int.max, last: true))) }
        d.m("lastIndexOf(Ljava/lang/String;I)I") { vm, a in .i(Int32(find(units(a[0]), Array((try vm.text(a[1]) ?? "").utf16), from: Int(a[2].int), last: true))) }
        d.m("substring(I)Ljava/lang/String;") { vm, a in
            let u = units(a[0]), i = Int(a[1].int); try bounds(vm, i, u.count)
            return vm.jstr(String(decoding: u[i...], as: UTF16.self))
        }
        let sub: NativeFn = { vm, a in
            let u = units(a[0]), st = Int(a[1].int), en = Int(a[2].int)
            guard st >= 0, st <= en, en <= u.count else { throw try vm.javaException("Ljava/lang/StringIndexOutOfBoundsException;", "start \(st), end \(en), length \(u.count)") }
            return vm.jstr(String(decoding: u[st..<en], as: UTF16.self))
        }
        d.m("substring(II)Ljava/lang/String;", sub)
        d.m("subSequence(II)Ljava/lang/CharSequence;", sub)
        d.m("getChars(II[CI)V") { _, a in
            let u = units(a[0]), st = Int(a[1].int), en = Int(a[2].int), dst = a[3].obj as! JArray, at = Int(a[4].int)
            for i in st..<en { dst.prims[at + i - st] = Int64(u[i]) }
            return .void
        }
        d.m("codePointAt(I)I") { _, a in
            let u = units(a[0]), i = Int(a[1].int)
            if i + 1 < u.count, UTF16.isLeadSurrogate(u[i]), UTF16.isTrailSurrogate(u[i + 1]) {
                return .i(Int32(0x10000 + (Int(u[i]) - 0xD800) << 10 + (Int(u[i + 1]) - 0xDC00)))
            }
            return .i(Int32(u[i]))
        }
        d.m("isEmpty()Z") { _, a in .z(b(a[0]).value.isEmpty) }
        d.m("capacity()I") { _, a in .i(Int32(max(16, b(a[0]).value.utf16.count))) }
        d.noop("ensureCapacity(I)V", "trimToSize()V")
        // Appendable's append(...) as the interface declares them (javac's bridge methods return Appendable)
        for (sig, _, fn) in d.methods where sig.hasPrefix("append(") && sig.hasSuffix(")\(R)") {
            let params = String(sig.dropFirst("append".count).dropLast(R.count))
            if ["(C)", "(Ljava/lang/CharSequence;)", "(Ljava/lang/CharSequence;II)"].contains(params), let fn {
                d.m("append\(params)Ljava/lang/Appendable;", fn)
            }
        }
        d.m("compareTo(\(R))I") { _, a in
            let x = units(a[0]), y = units(a[1])
            for i in 0..<min(x.count, y.count) where x[i] != y[i] { return .i(Int32(x[i]) - Int32(y[i])) }
            return .i(Int32(x.count - y.count))
        }
    }
}
