import Foundation

/// One annotation as stored in a DEX (annotation_item / encoded_annotation).
struct DexAnnotation {
    static let BUILD: UInt8 = 0, RUNTIME: UInt8 = 1, SYSTEM: UInt8 = 2
    let visibility: UInt8
    let type: String
    let elements: [(name: String, value: DexAnnotationValue)]
    func element(_ name: String) -> DexAnnotationValue? { elements.first { $0.name == name }?.value }
}

/// An encoded_value inside an annotation: every kind, with references resolved to names.
indirect enum DexAnnotationValue {
    case integer(Int64)                     // byte, short, char, int, long
    case float(Float), double(Double), bool(Bool), null
    case string(String), type(String)
    case enumConstant(owner: String, name: String)
    case array([DexAnnotationValue])
    case annotation(DexAnnotation)
    case method(owner: String, name: String, descriptor: String)
    case other                              // method type/handle, field references
}

/// A class's annotations_directory_item, keyed the way the VM names members.
struct DexAnnotations {
    var cls: [DexAnnotation] = []
    var fields: [String: [DexAnnotation]] = [:]            // field name
    var methods: [String: [DexAnnotation]] = [:]           // name + descriptor
    var parameters: [String: [[DexAnnotation]]] = [:]      // name + descriptor → one set per parameter
}

extension DexFile {
    func annotations(classDef i: Int) -> DexAnnotations {
        var r = DexAnnotations()
        let off = classDef(i).annotationsOff
        guard off != 0 else { return r }
        let nf = Int(b.u32(off + 4)), nm = Int(b.u32(off + 8)), np = Int(b.u32(off + 12))
        r.cls = annotationSet(Int(b.u32(off)))
        var p = off + 16
        for _ in 0..<nf {
            r.fields[string(field(Int(b.u32(p))).nameIdx)] = annotationSet(Int(b.u32(p + 4))); p += 8
        }
        func key(_ idx: Int) -> String { let m = method(idx); return string(m.nameIdx) + descriptor(proto: m.protoIdx) }
        for _ in 0..<nm { r.methods[key(Int(b.u32(p)))] = annotationSet(Int(b.u32(p + 4))); p += 8 }
        for _ in 0..<np {
            let list = Int(b.u32(p + 4)), n = list == 0 ? 0 : Int(b.u32(list))
            r.parameters[key(Int(b.u32(p)))] = (0..<n).map { annotationSet(Int(b.u32(list + 4 + $0 * 4))) }
            p += 8
        }
        return r
    }

    private func annotationSet(_ off: Int) -> [DexAnnotation] {
        guard off != 0 else { return [] }
        return (0..<Int(b.u32(off))).map { k in
            let item = Int(b.u32(off + 4 + k * 4))
            var p = item + 1
            return encodedAnnotation(&p, visibility: b[item])
        }
    }

    private func encodedAnnotation(_ p: inout Int, visibility: UInt8) -> DexAnnotation {
        let t = type(Int(uleb(&p)))
        let n = Int(uleb(&p))
        var elements: [(String, DexAnnotationValue)] = []
        for _ in 0..<n {
            let name = string(Int(uleb(&p)))
            elements.append((name, annotationValue(&p)))
        }
        return DexAnnotation(visibility: visibility, type: t, elements: elements)
    }

    private func annotationValue(_ p: inout Int) -> DexAnnotationValue {
        let head = b[p]; p += 1
        let kind = head & 0x1f, arg = Int(head >> 5)
        func raw(_ n: Int) -> UInt64 { var v: UInt64 = 0; for k in 0..<n { v |= UInt64(b[p + k]) << (8 * k) }; p += n; return v }
        func signed(_ n: Int) -> Int64 { let v = raw(n); let shift = 64 - 8 * n; return Int64(bitPattern: v << shift) >> shift }
        switch kind {
        case 0x00, 0x02, 0x04, 0x06: return .integer(signed(arg + 1))
        case 0x03: return .integer(Int64(raw(arg + 1)))
        case 0x10: let v = raw(arg + 1) << (8 * (3 - arg)); return .float(Float(bitPattern: UInt32(truncatingIfNeeded: v)))
        case 0x11: let v = raw(arg + 1) << (8 * (7 - arg)); return .double(Double(bitPattern: v))
        case 0x17: return .string(string(Int(raw(arg + 1))))
        case 0x18: return .type(type(Int(raw(arg + 1))))
        case 0x1b:
            let f = field(Int(raw(arg + 1)))
            return .enumConstant(owner: type(f.classIdx), name: string(f.nameIdx))
        case 0x1a:
            let m = method(Int(raw(arg + 1)))
            return .method(owner: type(m.classIdx), name: string(m.nameIdx), descriptor: descriptor(proto: m.protoIdx))
        case 0x1c:
            let n = Int(uleb(&p))
            return .array((0..<n).map { _ in annotationValue(&p) })
        case 0x1d: return .annotation(encodedAnnotation(&p, visibility: DexAnnotation.RUNTIME))
        case 0x1e: return .null
        case 0x1f: return .bool(arg != 0)
        default: p += arg + 1; return .other
        }
    }
}
