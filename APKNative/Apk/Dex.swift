import Foundation

/// A DEX file (Dalvik Executable): the pools, class definitions and code items, read lazily.
final class DexFile {
    struct FieldRef { let classIdx: Int; let typeIdx: Int; let nameIdx: Int }
    struct MethodRef { let classIdx: Int; let protoIdx: Int; let nameIdx: Int }
    struct Proto { let returnType: String; let params: [String] }
    struct ClassDef { let classIdx: Int; let access: UInt32; let superIdx: Int?; let interfacesOff: Int; let annotationsOff: Int; let classDataOff: Int; let staticValuesOff: Int }
    struct EncodedField { let fieldIdx: Int; let access: UInt32 }
    struct EncodedMethod { let methodIdx: Int; let access: UInt32; let codeOff: Int }
    struct ClassData { var staticFields: [EncodedField] = []; var instanceFields: [EncodedField] = []; var directMethods: [EncodedMethod] = []; var virtualMethods: [EncodedMethod] = [] }

    let b: [UInt8]
    let index: Int
    private let stringIdsOff: Int, typeIdsOff: Int, protoIdsOff: Int, fieldIdsOff: Int, methodIdsOff: Int, classDefsOff: Int
    let stringCount: Int, typeCount: Int, protoCount: Int, fieldCount: Int, methodCount: Int, classDefCount: Int
    private var stringCache: [String?]
    private var typeCache: [String?]
    private var protoCache: [Proto?]
    /// descriptor -> class_def index
    private(set) var classDefIndex: [String: Int] = [:]

    init(bytes: [UInt8], index: Int) throws {
        guard bytes.count > 0x70, bytes[0] == 0x64, bytes[1] == 0x65, bytes[2] == 0x78 else { throw APKError.format("not a DEX file") }
        b = bytes; self.index = index
        stringCount = Int(b.u32(0x38)); stringIdsOff = Int(b.u32(0x3c))
        typeCount = Int(b.u32(0x40)); typeIdsOff = Int(b.u32(0x44))
        protoCount = Int(b.u32(0x48)); protoIdsOff = Int(b.u32(0x4c))
        fieldCount = Int(b.u32(0x50)); fieldIdsOff = Int(b.u32(0x54))
        methodCount = Int(b.u32(0x58)); methodIdsOff = Int(b.u32(0x5c))
        classDefCount = Int(b.u32(0x60)); classDefsOff = Int(b.u32(0x64))
        stringCache = Array(repeating: nil, count: stringCount)
        typeCache = Array(repeating: nil, count: typeCount)
        protoCache = Array(repeating: nil, count: protoCount)
        for i in 0..<classDefCount { classDefIndex[type(Int(b.u32(classDefsOff + i * 32)))] = i }
    }

    // MARK: pools

    func string(_ i: Int) -> String {
        if let s = stringCache[i] { return s }
        var p = Int(b.u32(stringIdsOff + i * 4))
        _ = uleb(&p)
        let s = Self.mutf8(b, &p)
        stringCache[i] = s
        return s
    }

    func type(_ i: Int) -> String {
        if let s = typeCache[i] { return s }
        let s = string(Int(b.u32(typeIdsOff + i * 4)))
        typeCache[i] = s
        return s
    }

    func proto(_ i: Int) -> Proto {
        if let p = protoCache[i] { return p }
        let o = protoIdsOff + i * 12
        let ret = type(Int(b.u32(o + 4)))
        let params = typeList(Int(b.u32(o + 8)))
        let p = Proto(returnType: ret, params: params)
        protoCache[i] = p
        return p
    }

    func typeList(_ off: Int) -> [String] {
        guard off != 0 else { return [] }
        let n = Int(b.u32(off))
        return (0..<n).map { type(Int(b.u16(off + 4 + $0 * 2))) }
    }

    func field(_ i: Int) -> FieldRef {
        let o = fieldIdsOff + i * 8
        return FieldRef(classIdx: Int(b.u16(o)), typeIdx: Int(b.u16(o + 2)), nameIdx: Int(b.u32(o + 4)))
    }

    func method(_ i: Int) -> MethodRef {
        let o = methodIdsOff + i * 8
        return MethodRef(classIdx: Int(b.u16(o)), protoIdx: Int(b.u16(o + 2)), nameIdx: Int(b.u32(o + 4)))
    }

    /// "(Ljava/lang/String;I)V"
    func descriptor(proto i: Int) -> String {
        let p = proto(i)
        return "(" + p.params.joined() + ")" + p.returnType
    }

    // MARK: classes

    func classDef(_ i: Int) -> ClassDef {
        let o = classDefsOff + i * 32
        let sup = b.u32(o + 8)
        return ClassDef(classIdx: Int(b.u32(o)), access: b.u32(o + 4), superIdx: sup == 0xffffffff ? nil : Int(sup),
                        interfacesOff: Int(b.u32(o + 12)), annotationsOff: Int(b.u32(o + 20)), classDataOff: Int(b.u32(o + 24)), staticValuesOff: Int(b.u32(o + 28)))
    }

    func classData(_ off: Int) -> ClassData {
        var d = ClassData()
        guard off != 0 else { return d }
        var p = off
        let sf = Int(uleb(&p)), inf = Int(uleb(&p)), dm = Int(uleb(&p)), vm = Int(uleb(&p))
        var idx = 0
        for _ in 0..<sf { idx += Int(uleb(&p)); d.staticFields.append(.init(fieldIdx: idx, access: uleb(&p))) }
        idx = 0
        for _ in 0..<inf { idx += Int(uleb(&p)); d.instanceFields.append(.init(fieldIdx: idx, access: uleb(&p))) }
        idx = 0
        for _ in 0..<dm { idx += Int(uleb(&p)); let a = uleb(&p); d.directMethods.append(.init(methodIdx: idx, access: a, codeOff: Int(uleb(&p)))) }
        idx = 0
        for _ in 0..<vm { idx += Int(uleb(&p)); let a = uleb(&p); d.virtualMethods.append(.init(methodIdx: idx, access: a, codeOff: Int(uleb(&p)))) }
        return d
    }

    // MARK: code

    func code(at off: Int) -> DexCode {
        let regs = Int(b.u16(off)), ins = Int(b.u16(off + 2)), tries = Int(b.u16(off + 6))
        let n = Int(b.u32(off + 12))
        var insns = [UInt16](repeating: 0, count: n)
        for i in 0..<n { insns[i] = b.u16(off + 16 + i * 2) }
        var tryItems: [DexCode.Try] = []
        if tries > 0 {
            var t = off + 16 + n * 2
            if n % 2 == 1 { t += 2 }
            let handlersBase = t + tries * 8
            for k in 0..<tries {
                let start = Int(b.u32(t + k * 8)), count = Int(b.u16(t + k * 8 + 4)), hoff = Int(b.u16(t + k * 8 + 6))
                var p = handlersBase + hoff
                let size = sleb(&p)
                var handlers: [(typeIdx: Int?, addr: Int)] = []
                for _ in 0..<abs(size) { let ty = Int(uleb(&p)); handlers.append((ty, Int(uleb(&p)))) }
                if size <= 0 { handlers.append((nil, Int(uleb(&p)))) }
                tryItems.append(.init(start: start, end: start + count, handlers: handlers))
            }
        }
        return DexCode(registers: regs, ins: ins, insns: insns, tries: tryItems, dex: self)
    }

    // MARK: encoded values (static field initial values)

    enum Encoded { case int(Int64), float(Float), double(Double), string(Int), type(Int), null, bool(Bool), other }

    func encodedArray(at off: Int) -> [Encoded] {
        guard off != 0 else { return [] }
        var p = off
        let n = Int(uleb(&p))
        return (0..<n).map { _ in encodedValue(&p) }
    }

    private func encodedValue(_ p: inout Int) -> Encoded {
        let head = b[p]; p += 1
        let type = head & 0x1f, arg = Int(head >> 5)
        func raw(_ n: Int) -> UInt64 { var v: UInt64 = 0; for k in 0..<n { v |= UInt64(b[p + k]) << (8 * k) }; p += n; return v }
        func signed(_ n: Int) -> Int64 { let v = raw(n); let shift = 64 - 8 * n; return Int64(bitPattern: v << shift) >> shift }
        switch type {
        case 0x00, 0x02, 0x04, 0x06: return .int(signed(arg + 1))
        case 0x03: return .int(Int64(raw(arg + 1)))
        case 0x10: let v = raw(arg + 1) << (8 * (3 - arg)); return .float(Float(bitPattern: UInt32(truncatingIfNeeded: v)))
        case 0x11: let v = raw(arg + 1) << (8 * (7 - arg)); return .double(Double(bitPattern: v))
        case 0x17: return .string(Int(raw(arg + 1)))
        case 0x18: return .type(Int(raw(arg + 1)))
        case 0x1e: return .null
        case 0x1f: return .bool(arg != 0)
        case 0x1c: let n = Int(uleb(&p)); for _ in 0..<n { _ = encodedValue(&p) }; return .other
        case 0x1d: _ = uleb(&p); let n = Int(uleb(&p)); for _ in 0..<n { _ = uleb(&p); _ = encodedValue(&p) }; return .other
        default: p += arg + 1; return .other
        }
    }

    // MARK: LEB128 and MUTF-8

    func uleb(_ p: inout Int) -> UInt32 {
        var result: UInt32 = 0, shift: UInt32 = 0
        while true {
            let byte = b[p]; p += 1
            result |= UInt32(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
    }

    func sleb(_ p: inout Int) -> Int {
        var result: Int32 = 0, shift: Int32 = 0, byte: UInt8
        repeat { byte = b[p]; p += 1; result |= Int32(byte & 0x7f) << shift; shift += 7 } while byte & 0x80 != 0
        if shift < 32 && byte & 0x40 != 0 { result |= -(1 << shift) }
        return Int(result)
    }

    static func mutf8(_ b: [UInt8], _ p: inout Int) -> String {
        var units: [UInt16] = []
        while true {
            let c = b[p]; p += 1
            if c == 0 { break }
            if c < 0x80 { units.append(UInt16(c)) }
            else if c & 0xe0 == 0xc0 { units.append(UInt16(c & 0x1f) << 6 | UInt16(b[p] & 0x3f)); p += 1 }
            else { units.append(UInt16(c & 0x0f) << 12 | UInt16(b[p] & 0x3f) << 6 | UInt16(b[p + 1] & 0x3f)); p += 2 }
        }
        return String(decoding: units, as: UTF16.self)
    }
}

/// A method body: register count, incoming-argument count, the 16-bit code units and the try/catch table.
final class DexCode {
    struct Try { let start: Int; let end: Int; let handlers: [(typeIdx: Int?, addr: Int)] }
    let registers: Int
    let ins: Int
    let insns: [UInt16]
    let tries: [Try]
    unowned let dex: DexFile
    init(registers: Int, ins: Int, insns: [UInt16], tries: [Try], dex: DexFile) {
        self.registers = registers; self.ins = ins; self.insns = insns; self.tries = tries; self.dex = dex
    }
}
