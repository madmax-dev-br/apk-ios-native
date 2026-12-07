import Foundation

/// Android's compiled resource formats: the string pool, Res_value, binary XML (AndroidManifest.xml and res/layout/*.xml).
struct ResValue {
    static let TYPE_NULL: UInt8 = 0x00, TYPE_REFERENCE: UInt8 = 0x01, TYPE_ATTRIBUTE: UInt8 = 0x02, TYPE_STRING: UInt8 = 0x03,
               TYPE_FLOAT: UInt8 = 0x04, TYPE_DIMENSION: UInt8 = 0x05, TYPE_FRACTION: UInt8 = 0x06,
               TYPE_INT_DEC: UInt8 = 0x10, TYPE_INT_HEX: UInt8 = 0x11, TYPE_INT_BOOLEAN: UInt8 = 0x12,
               TYPE_COLOR_ARGB8: UInt8 = 0x1c, TYPE_COLOR_RGB8: UInt8 = 0x1d, TYPE_COLOR_ARGB4: UInt8 = 0x1e, TYPE_COLOR_RGB4: UInt8 = 0x1f
    var type: UInt8
    var data: UInt32

    /// Dimension in dp (density-independent pixels: this device is 1 pt = 1 dp).
    var dimensionDp: Double {
        let radix: [Double] = [1.0 / 256, 1.0 / 32768, 1.0 / 8388608, 1.0 / 2147483648]   // COMPLEX_RADIX_23p0 … 0p23
        let mantissa = Double(Int32(bitPattern: data & 0xffffff00) >> 8) * radix[Int((data >> 4) & 3)] * 256
        switch data & 0xf {
        case 0: return mantissa          // px (1 px = 1 dp at density 160; this device draws at 1 dp)
        case 1, 2: return mantissa       // dp, sp
        case 3: return mantissa * 160 / 72 // pt
        case 4: return mantissa * 160    // in
        case 5: return mantissa * 160 / 25.4 // mm
        default: return mantissa
        }
    }
}

struct StringPool {
    var strings: [String] = []
    init() {}
    init(_ b: [UInt8], at o: Int) {
        let count = Int(b.u32(o + 8)), flags = b.u32(o + 16), start = Int(b.u32(o + 20))
        let utf8 = flags & 0x100 != 0
        strings.reserveCapacity(count)
        for i in 0..<count {
            var p = o + start + Int(b.u32(o + Int(b.u16(o + 2)) + i * 4))
            if utf8 {
                if b[p] & 0x80 != 0 { p += 2 } else { p += 1 }   // UTF-16 length
                var len = Int(b[p]); p += 1
                if len & 0x80 != 0 { len = (len & 0x7f) << 8 | Int(b[p]); p += 1 }
                strings.append(String(decoding: b[p..<(p + len)], as: UTF8.self))
            } else {
                var len = Int(b.u16(p)); p += 2
                if len & 0x8000 != 0 { len = (len & 0x7fff) << 16 | Int(b.u16(p)); p += 2 }
                var units = [UInt16](); units.reserveCapacity(len)
                for k in 0..<len { units.append(b.u16(p + k * 2)) }
                strings.append(String(decoding: units, as: UTF16.self))
            }
        }
    }
    subscript(i: UInt32) -> String? { i == 0xffffffff || Int(i) >= strings.count ? nil : strings[Int(i)] }
}

final class XMLElement {
    struct Attribute { let namespace: String?; let name: String; let resourceId: UInt32; let raw: String?; let value: ResValue }
    let name: String
    var attributes: [Attribute] = []
    var children: [XMLElement] = []
    init(name: String) { self.name = name }

    static let androidNS = "http://schemas.android.com/apk/res/android"
    /// An android: attribute, by name (the resource id is the reliable key; the name is what aapt keeps).
    func attr(_ name: String) -> Attribute? {
        attributes.first { $0.name == name && ($0.namespace == Self.androidNS || $0.namespace == nil) }
    }
    func string(_ name: String) -> String? { attr(name)?.raw }
}

enum BinaryXML {
    static func parse(_ b: [UInt8]) throws -> XMLElement {
        guard b.count >= 8, b.u16(0) == 0x0003 else { throw APKError.format("not a binary XML document") }
        var pool = StringPool()
        var resIds: [UInt32] = []
        var stack: [XMLElement] = []
        var root: XMLElement?
        var p = Int(b.u16(2))
        while p + 8 <= b.count {
            let type = b.u16(p), size = Int(b.u32(p + 4))
            guard size > 0 else { break }
            switch type {
            case 0x0001: pool = StringPool(b, at: p)
            case 0x0180: resIds = (0..<((size - 8) / 4)).map { b.u32(p + 8 + $0 * 4) }
            case 0x0102:
                let x = p + 16
                let el = XMLElement(name: pool[b.u32(x + 4)] ?? "?")
                let attrStart = Int(b.u16(x + 8)), attrSize = Int(b.u16(x + 10)), attrCount = Int(b.u16(x + 12))
                for i in 0..<attrCount {
                    let a = x + attrStart + i * attrSize
                    let nameIdx = b.u32(a + 4)
                    el.attributes.append(.init(namespace: pool[b.u32(a)], name: pool[nameIdx] ?? "",
                                               resourceId: Int(nameIdx) < resIds.count ? resIds[Int(nameIdx)] : 0,
                                               raw: pool[b.u32(a + 8)], value: ResValue(type: b[a + 15], data: b.u32(a + 16))))
                }
                if let parent = stack.last { parent.children.append(el) } else { root = el }
                stack.append(el)
            case 0x0103: _ = stack.popLast()
            default: break
            }
            p += size
        }
        guard let root else { throw APKError.format("empty binary XML document") }
        return root
    }
}
