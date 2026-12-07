import Foundation

/// The Dalvik register interpreter. A frame is two register files of the method's size: `p` holds primitive bit patterns
/// (int/float in the low 32 bits sign-extended, long/double whole in the first register of the pair) and `r` holds references.
/// The DEX verifier guarantees a register is read with the type it was written with, so the two files never disagree.
enum Interpreter {
    static func run(_ vm: VM, _ m: JMethod, _ code: DexCode, _ args: [Value]) throws -> Value {
        let n = code.registers
        var p = [Int64](repeating: 0, count: n)
        var r = [JObject?](repeating: nil, count: n)
        // incoming arguments occupy the last `ins` registers
        var k = n - code.ins
        for a in args {
            switch a {
            case .ref(let o): r[k] = o; k += 1
            case .i(let v): p[k] = Int64(v); k += 1
            case .f(let v): p[k] = Int64(Int32(bitPattern: v.bitPattern)); k += 1
            case .j(let v): p[k] = v; k += 2
            case .d(let v): p[k] = Int64(bitPattern: v.bitPattern); k += 2
            case .void: break
            }
        }
        let ins = code.insns
        let dex = code.dex
        var pc = 0
        var result: Value = .void
        var exception: JObject?

        @inline(__always) func I(_ v: Int) -> Int32 { Int32(truncatingIfNeeded: p[v]) }
        @inline(__always) func setP(_ v: Int, _ x: Int64) { p[v] = x; r[v] = nil }
        @inline(__always) func setR(_ v: Int, _ o: JObject?) { r[v] = o; p[v] = 0 }
        @inline(__always) func setI(_ v: Int, _ x: Int32) { setP(v, Int64(x)) }
        @inline(__always) func F(_ v: Int) -> Float { Float(bitPattern: UInt32(truncatingIfNeeded: p[v])) }
        @inline(__always) func setF(_ v: Int, _ x: Float) { setP(v, Int64(Int32(bitPattern: x.isNaN ? 0x7fc00000 : x.bitPattern))) }
        @inline(__always) func D(_ v: Int) -> Double { Double(bitPattern: UInt64(bitPattern: p[v])) }
        @inline(__always) func setD(_ v: Int, _ x: Double) { setP(v, Int64(bitPattern: x.isNaN ? 0x7ff8000000000000 : x.bitPattern)) }

        func f2i(_ x: Double) -> Int32 { x.isNaN ? 0 : x >= 2147483647 ? .max : x <= -2147483648 ? .min : Int32(x) }
        func f2l(_ x: Double) -> Int64 { x.isNaN ? 0 : x >= 9.223372036854775807e18 ? .max : x <= -9.223372036854775808e18 ? .min : Int64(x) }

        func gather(_ regs: [Int], _ target: JMethod, hasThis: Bool) -> [Value] { gather(regs, target.params, hasThis: hasThis) }
        func gather(_ regs: [Int], _ params: [String], hasThis: Bool) -> [Value] {
            var out: [Value] = []
            out.reserveCapacity(params.count + 1)
            var i = 0
            if hasThis { out.append(.ref(r[regs[0]])); i = 1 }
            for t in params {
                let v = regs[i]
                switch t.utf8.first! {
                case UInt8(ascii: "L"), UInt8(ascii: "["): out.append(.ref(r[v])); i += 1
                case UInt8(ascii: "J"): out.append(.j(p[v])); i += 2
                case UInt8(ascii: "D"): out.append(.d(D(v))); i += 2
                case UInt8(ascii: "F"): out.append(.f(F(v))); i += 1
                default: out.append(.i(I(v))); i += 1
                }
            }
            return out
        }

        func arrayOf(_ v: Int) throws -> JArray {
            guard let a = r[v] else { throw try vm.npe("array is null") }
            return a as! JArray
        }
        func checkIndex(_ a: JArray, _ i: Int32) throws -> Int {
            guard i >= 0, Int(i) < a.length else { throw try vm.javaException("Ljava/lang/ArrayIndexOutOfBoundsException;", "length=\(a.length); index=\(i)") }
            return Int(i)
        }
        func isInstance(_ o: JObject, _ t: JClass) -> Bool {
            if o.cls.isSubclass(of: t) { return true }
            if o.cls.name.hasPrefix("["), t.name.hasPrefix("[") {   // array covariance for reference components
                let a = o.cls.name.dropFirst(), b = t.name.dropFirst()
                guard a.hasPrefix("L") || a.hasPrefix("["), b.hasPrefix("L") || b.hasPrefix("[") else { return false }
                if b == "Ljava/lang/Object;" { return true }
                if let ca = try? vm.cls(String(a)), let cb = try? vm.cls(String(b)) { return ca.isSubclass(of: cb) }
            }
            return false
        }

        while true {
            do {
                // the loop over instructions; an exception unwinds to the catch below, which finds this method's handler
                while true {
                    let inst = Int(ins[pc])
                    let op = inst & 0xff
                    let AA = inst >> 8
                    let A = (inst >> 8) & 0xf
                    let B = inst >> 12
                    switch op {
                    case 0x00: pc += 1   // nop (payload pseudo-instructions are never reached as code)
                    case 0x01: setP(A, p[B]); pc += 1
                    case 0x02: setP(AA, p[Int(ins[pc + 1])]); pc += 2
                    case 0x03: setP(Int(ins[pc + 1]), p[Int(ins[pc + 2])]); pc += 3
                    case 0x04: setP(A, p[B]); pc += 1
                    case 0x05: setP(AA, p[Int(ins[pc + 1])]); pc += 2
                    case 0x06: setP(Int(ins[pc + 1]), p[Int(ins[pc + 2])]); pc += 3
                    case 0x07: setR(A, r[B]); pc += 1
                    case 0x08: setR(AA, r[Int(ins[pc + 1])]); pc += 2
                    case 0x09: setR(Int(ins[pc + 1]), r[Int(ins[pc + 2])]); pc += 3
                    case 0x0a, 0x0b:
                        switch result { case .i(let v): setP(AA, Int64(v)); case .j(let v): setP(AA, v)
                        case .f(let v): setF(AA, v); case .d(let v): setD(AA, v); default: setP(AA, 0 )}
                        pc += 1
                    case 0x0c: setR(AA, result.obj); pc += 1
                    case 0x0d: setR(AA, exception); pc += 1
                    case 0x0e: return .void
                    case 0x0f:
                        switch m.ret { case "F": return .f(F(AA)); default: return .i(I(AA)) }
                    case 0x10: return m.ret == "D" ? .d(D(AA)) : .j(p[AA])
                    case 0x11: return .ref(r[AA])
                    case 0x12: setP(A, Int64(Int32(truncatingIfNeeded: B << 28) >> 28)); pc += 1
                    case 0x13: setP(AA, Int64(Int16(bitPattern: ins[pc + 1]))); pc += 2
                    case 0x14: setP(AA, Int64(Int32(bitPattern: UInt32(ins[pc + 1]) | UInt32(ins[pc + 2]) << 16))); pc += 3
                    case 0x15: setP(AA, Int64(Int32(bitPattern: UInt32(ins[pc + 1]) << 16))); pc += 2
                    case 0x16: setP(AA, Int64(Int16(bitPattern: ins[pc + 1]))); pc += 2
                    case 0x17: setP(AA, Int64(Int32(bitPattern: UInt32(ins[pc + 1]) | UInt32(ins[pc + 2]) << 16))); pc += 3
                    case 0x18:
                        var v: UInt64 = 0
                        for q in 0..<4 { v |= UInt64(ins[pc + 1 + q]) << (16 * UInt64(q)) }
                        setP(AA, Int64(bitPattern: v)); pc += 5
                    case 0x19: setP(AA, Int64(bitPattern: UInt64(ins[pc + 1]) << 48)); pc += 2
                    case 0x1a: setR(AA, vm.string(dex, Int(ins[pc + 1]))); pc += 2
                    case 0x1b: setR(AA, vm.string(dex, Int(UInt32(ins[pc + 1]) | UInt32(ins[pc + 2]) << 16))); pc += 3
                    case 0x1c: setR(AA, try vm.classObject(vm.resolveType(dex, Int(ins[pc + 1])))); pc += 2
                    case 0x1d:
                        guard let o = r[AA] else { throw try vm.npe("monitor-enter on null") }
                        vm.threads.monitorEnter(o); pc += 1
                    case 0x1e:
                        guard let o = r[AA] else { throw try vm.npe("monitor-exit on null") }
                        try vm.threads.monitorExit(vm, o); pc += 1
                    case 0x1f:
                        if let o = r[AA] {
                            let t = try vm.resolveType(dex, Int(ins[pc + 1]))
                            if !isInstance(o, t) { throw try vm.javaException("Ljava/lang/ClassCastException;", "\(o.cls.javaName) cannot be cast to \(t.javaName)") }
                        }
                        pc += 2
                    case 0x20:
                        let t = try vm.resolveType(dex, Int(ins[pc + 1]))
                        setP(A, r[B].map { isInstance($0, t) ? 1 : 0 } ?? 0); pc += 2
                    case 0x21: setP(A, Int64(try arrayOf(B).length)); pc += 1
                    case 0x22: setR(AA, try vm.new(vm.resolveType(dex, Int(ins[pc + 1])))); pc += 2
                    case 0x23: setR(A, try vm.newArray(dex.type(Int(ins[pc + 1])), Int(I(B)))); pc += 2
                    case 0x24, 0x25:
                        let desc = dex.type(Int(ins[pc + 1]))
                        var regs: [Int] = []
                        if op == 0x24 { let w = Int(ins[pc + 2]); regs = [w & 0xf, (w >> 4) & 0xf, (w >> 8) & 0xf, (w >> 12) & 0xf, A].prefix(B).map { $0 } }
                        else { let c = Int(ins[pc + 2]); regs = (0..<AA).map { c + $0 } }
                        let arr = try vm.newArray(desc, regs.count)
                        for (q, v) in regs.enumerated() { if arr.isRef { arr.refs[q] = r[v] } else { arr.prims[q] = Int64(I(v)) } }
                        result = .ref(arr); pc += 3
                    case 0x26:
                        let arr = try arrayOf(AA)
                        let t = pc + Int(Int32(bitPattern: UInt32(ins[pc + 1]) | UInt32(ins[pc + 2]) << 16))
                        let width = Int(ins[t + 1]), size = Int(UInt32(ins[t + 2]) | UInt32(ins[t + 3]) << 16)
                        var bytes = [UInt8](); bytes.reserveCapacity(size * width)
                        for q in 0..<((size * width + 1) / 2) { let u = ins[t + 4 + q]; bytes.append(UInt8(u & 0xff)); bytes.append(UInt8(u >> 8)) }
                        let comp = arr.cls.name.dropFirst().first!
                        for q in 0..<min(size, arr.length) {
                            var v: UInt64 = 0
                            for b in 0..<width { v |= UInt64(bytes[q * width + b]) << (8 * UInt64(b)) }
                            switch width {
                            case 1: arr.prims[q] = comp == "Z" ? Int64(v) : Int64(Int8(truncatingIfNeeded: v))
                            case 2: arr.prims[q] = comp == "C" ? Int64(v) : Int64(Int16(truncatingIfNeeded: v))
                            case 4: arr.prims[q] = Int64(Int32(truncatingIfNeeded: v))
                            default: arr.prims[q] = Int64(bitPattern: v)
                            }
                        }
                        pc += 3
                    case 0x27:
                        guard let e = r[AA] else { throw try vm.npe("throw null") }
                        throw JavaException(obj: e)
                    case 0x28: let d = Int(Int8(truncatingIfNeeded: AA)); if d < 0 { vm.threads.tick() }; pc += d
                    case 0x29: let d = Int(Int16(bitPattern: ins[pc + 1])); if d < 0 { vm.threads.tick() }; pc += d
                    case 0x2a: pc += Int(Int32(bitPattern: UInt32(ins[pc + 1]) | UInt32(ins[pc + 2]) << 16))
                    case 0x2b, 0x2c:
                        let t = pc + Int(Int32(bitPattern: UInt32(ins[pc + 1]) | UInt32(ins[pc + 2]) << 16))
                        let size = Int(ins[t + 1])
                        let key = I(AA)
                        func i32(_ o: Int) -> Int32 { Int32(bitPattern: UInt32(ins[o]) | UInt32(ins[o + 1]) << 16) }
                        var target = 3
                        if op == 0x2b {
                            let first = i32(t + 2)
                            let idx = Int64(key) - Int64(first)
                            if idx >= 0, idx < size { target = Int(i32(t + 4 + Int(idx) * 2)) }
                        } else {
                            for q in 0..<size where i32(t + 2 + q * 2) == key { target = Int(i32(t + 2 + size * 2 + q * 2)); break }
                        }
                        pc += target
                    case 0x2d...0x31:
                        let w = Int(ins[pc + 1]); let b = w & 0xff, c = w >> 8
                        let res: Int32
                        switch op {
                        case 0x2d, 0x2e:
                            let x = F(b), y = F(c)
                            res = x.isNaN || y.isNaN ? (op == 0x2d ? -1 : 1) : x < y ? -1 : x > y ? 1 : 0
                        case 0x2f, 0x30:
                            let x = D(b), y = D(c)
                            res = x.isNaN || y.isNaN ? (op == 0x2f ? -1 : 1) : x < y ? -1 : x > y ? 1 : 0
                        default: res = p[b] < p[c] ? -1 : p[b] > p[c] ? 1 : 0
                        }
                        setI(AA, res); pc += 2
                    case 0x32...0x37:
                        let x = I(A), y = I(B)
                        let t: Bool
                        switch op { case 0x32: t = x == y; case 0x33: t = x != y; case 0x34: t = x < y; case 0x35: t = x >= y; case 0x36: t = x > y; default: t = x <= y }
                        // if-eq/if-ne also compare references
                        let tt = (op == 0x32 || op == 0x33) && (r[A] != nil || r[B] != nil) ? ((r[A] === r[B]) == (op == 0x32)) : t
                        pc += tt ? Int(Int16(bitPattern: ins[pc + 1])) : 2
                    case 0x38...0x3d:
                        let x = I(AA)
                        let isNull = r[AA] == nil
                        let t: Bool
                        switch op {
                        case 0x38: t = x == 0 && isNull
                        case 0x39: t = x != 0 || !isNull
                        case 0x3a: t = x < 0; case 0x3b: t = x >= 0; case 0x3c: t = x > 0; default: t = x <= 0
                        }
                        pc += t ? Int(Int16(bitPattern: ins[pc + 1])) : 2
                    case 0x44...0x51:
                        let w = Int(ins[pc + 1]); let b = w & 0xff, c = w >> 8
                        let arr = try arrayOf(b)
                        let i = try checkIndex(arr, I(c))
                        if op <= 0x4a {
                            if op == 0x46 { setR(AA, arr.refs[i] )} else { setP(AA, arr.prims[i] )}
                        } else {
                            switch op {
                            case 0x4d: arr.refs[i] = r[AA]
                            case 0x4c: arr.prims[i] = p[AA]
                            case 0x4e: arr.prims[i] = p[AA] & 1
                            case 0x4f: arr.prims[i] = Int64(Int8(truncatingIfNeeded: p[AA]))
                            case 0x50: arr.prims[i] = Int64(UInt16(truncatingIfNeeded: p[AA]))
                            case 0x51: arr.prims[i] = Int64(Int16(truncatingIfNeeded: p[AA]))
                            default: arr.prims[i] = Int64(I(AA))
                            }
                        }
                        pc += 2
                    case 0x52...0x5f:
                        let f = try vm.resolveField(dex, Int(ins[pc + 1]), isStatic: false)
                        guard let o = r[B] else { throw try vm.npe("field access on null") }
                        if op <= 0x58 {
                            if f.isRef { setR(A, o.refs[f.slot] )} else { setP(A, o.prims[f.slot] )}
                        } else {
                            if f.isRef { o.refs[f.slot] = r[A] } else { o.prims[f.slot] = op == 0x59 ? Int64(I(A)) : p[A] }
                        }
                        pc += 2
                    case 0x60...0x6d:
                        let f = try vm.resolveField(dex, Int(ins[pc + 1]), isStatic: true)
                        try vm.ensureInit(f.owner)
                        if op <= 0x66 {
                            if f.isRef { setR(AA, f.owner.staticRefs[f.slot] )} else { setP(AA, f.owner.staticPrims[f.slot] )}
                        } else {
                            if f.isRef { f.owner.staticRefs[f.slot] = r[AA] } else { f.owner.staticPrims[f.slot] = op == 0x67 ? Int64(I(AA)) : p[AA] }
                        }
                        pc += 2
                    case 0x6e...0x72, 0x74...0x78:
                        let range = op >= 0x74
                        let kind = range ? op - 0x74 : op - 0x6e   // 0 virtual, 1 super, 2 direct, 3 static, 4 interface
                        let target = try vm.resolveMethod(dex, Int(ins[pc + 1]))
                        var regs: [Int]
                        if range { let c = Int(ins[pc + 2]); regs = (0..<AA).map { c + $0 } }
                        else { let w = Int(ins[pc + 2]); regs = Array([w & 0xf, (w >> 4) & 0xf, (w >> 8) & 0xf, (w >> 12) & 0xf, A].prefix(B)) }
                        var callee = target
                        if kind == 3 {
                            try vm.ensureInit(target.cls)
                        } else {
                            guard let recv = r[regs[0]] else { throw try vm.npe("\(target.pretty) on a null reference") }
                            if kind == 0 || kind == 4 {
                                if let impl = recv.cls.findVirtual(target.key) { callee = impl }
                                else if recv is JArray, let impl = try vm.cls("Ljava/lang/Object;").findVirtual(target.key) { callee = impl }
                            } else if kind == 1, !target.cls.isInterface, let sup = m.cls.superclass, let impl = sup.findVirtual(target.key) {
                                // invoke-super dispatches from the superclass of the calling method's class, whatever class
                                // the reference names (pairip's wrapper Application names itself: Application.attachBaseContext)
                                callee = impl
                            }
                        }
                        result = try vm.invoke(callee, gather(regs, callee, hasThis: kind != 3))
                        pc += 3
                    case 0xfa, 0xfb:   // invoke-polymorphic(/range): VarHandle access modes, typed by the call-site proto
                        let mref = dex.method(Int(ins[pc + 1]))
                        let proto = dex.proto(Int(ins[pc + 3]))
                        var regs: [Int]
                        if op == 0xfb { let c = Int(ins[pc + 2]); regs = (0..<AA).map { c + $0 } }
                        else { let w = Int(ins[pc + 2]); regs = Array([w & 0xf, (w >> 4) & 0xf, (w >> 8) & 0xf, (w >> 12) & 0xf, A].prefix(B)) }
                        result = try VarHandles.invokePolymorphic(vm, owner: dex.type(mref.classIdx), name: dex.string(mref.nameIdx),
                                                                  args: gather(regs, proto.params, hasThis: true),
                                                                  params: proto.params, ret: proto.returnType)
                        vm.threads.tick()
                        pc += 4
                    case 0x7b...0x8f:
                        switch op {
                        case 0x7b: setI(A, 0 &- I(B))
                        case 0x7c: setI(A, ~I(B))
                        case 0x7d: setP(A, 0 &- p[B])
                        case 0x7e: setP(A, ~p[B])
                        case 0x7f: setF(A, -F(B))
                        case 0x80: setD(A, -D(B))
                        case 0x81: setP(A, Int64(I(B)))
                        case 0x82: setF(A, Float(I(B)))
                        case 0x83: setD(A, Double(I(B)))
                        case 0x84: setI(A, Int32(truncatingIfNeeded: p[B]))
                        case 0x85: setF(A, Float(p[B]))
                        case 0x86: setD(A, Double(p[B]))
                        case 0x87: setI(A, f2i(Double(F(B))))
                        case 0x88: setP(A, f2l(Double(F(B))))
                        case 0x89: setD(A, Double(F(B)))
                        case 0x8a: setI(A, f2i(D(B)))
                        case 0x8b: setP(A, f2l(D(B)))
                        case 0x8c: setF(A, Float(D(B)))
                        case 0x8d: setI(A, Int32(Int8(truncatingIfNeeded: I(B))))
                        case 0x8e: setI(A, Int32(UInt16(truncatingIfNeeded: I(B))))
                        default: setI(A, Int32(Int16(truncatingIfNeeded: I(B))))
                        }
                        pc += 1
                    case 0x90...0xaf, 0xb0...0xcf:
                        let twoAddr = op >= 0xb0
                        let base = twoAddr ? op - 0x20 : op
                        let dst: Int, x: Int, y: Int
                        if twoAddr { dst = A; x = A; y = B } else { let w = Int(ins[pc + 1]); dst = AA; x = w & 0xff; y = w >> 8 }
                        switch base {
                        case 0x90...0x9a: setI(dst, try intOp(vm, base - 0x90, I(x), I(y)))
                        case 0x9b...0xa5: setP(dst, try longOp(vm, base - 0x9b, p[x], p[y]))
                        case 0xa6...0xaa: setF(dst, Float(floatOp(base - 0xa6, Double(F(x)), Double(F(y)), single: true)))
                        default: setD(dst, floatOp(base - 0xab, D(x), D(y), single: false))
                        }
                        pc += twoAddr ? 1 : 2
                    case 0xd0...0xd7:
                        let lit = Int32(Int16(bitPattern: ins[pc + 1]))
                        let ops = [0, 100, 2, 3, 4, 5, 6, 7]   // add, rsub, mul, div, rem, and, or, xor
                        let o = ops[op - 0xd0]
                        setI(A, o == 100 ? lit &- I(B) : try intOp(vm, o, I(B), lit)); pc += 2
                    case 0xd8...0xe2:
                        let w = Int(ins[pc + 1]); let b = w & 0xff
                        let lit = Int32(Int8(truncatingIfNeeded: w >> 8))
                        let ops = [0, 100, 2, 3, 4, 5, 6, 7, 8, 9, 10]   // add, rsub, mul, div, rem, and, or, xor, shl, shr, ushr
                        let o = ops[op - 0xd8]
                        setI(AA, o == 100 ? lit &- I(b) : try intOp(vm, o, I(b), lit)); pc += 2
                    default:
                        throw VMFailure.unimplemented(String(format: "opcode 0x%02x em %@", op, m.pretty))
                    }
                }
            } catch let e as JavaException {
                // find a handler of this method covering pc whose type matches
                var handled = false
                for t in code.tries where pc >= t.start && pc < t.end {
                    for h in t.handlers {
                        if let ti = h.typeIdx {
                            guard let tc = try? vm.resolveType(dex, ti), e.obj.cls.isSubclass(of: tc) else { continue }
                        }
                        exception = e.obj; pc = h.addr; handled = true; break
                    }
                    if handled { break }
                }
                if !handled { throw e }
            }
        }
    }

    // 0 add 1 sub 2 mul 3 div 4 rem 5 and 6 or 7 xor 8 shl 9 shr 10 ushr
    static func intOp(_ vm: VM, _ o: Int, _ x: Int32, _ y: Int32) throws -> Int32 {
        switch o {
        case 0: return x &+ y
        case 1: return x &- y
        case 2: return x &* y
        case 3, 4:
            if y == 0 { throw try vm.javaException("Ljava/lang/ArithmeticException;", "divide by zero") }
            if x == .min && y == -1 { return o == 3 ? .min : 0 }
            return o == 3 ? x / y : x % y
        case 5: return x & y
        case 6: return x | y
        case 7: return x ^ y
        case 8: return x << (y & 31)
        case 9: return x >> (y & 31)
        default: return Int32(bitPattern: UInt32(bitPattern: x) >> UInt32(y & 31))
        }
    }

    static func longOp(_ vm: VM, _ o: Int, _ x: Int64, _ y: Int64) throws -> Int64 {
        switch o {
        case 0: return x &+ y
        case 1: return x &- y
        case 2: return x &* y
        case 3, 4:
            if y == 0 { throw try vm.javaException("Ljava/lang/ArithmeticException;", "divide by zero") }
            if x == .min && y == -1 { return o == 3 ? .min : 0 }
            return o == 3 ? x / y : x % y
        case 5: return x & y
        case 6: return x | y
        case 7: return x ^ y
        case 8: return x << (y & 63)
        case 9: return x >> (y & 63)
        default: return Int64(bitPattern: UInt64(bitPattern: x) >> UInt64(y & 63))
        }
    }

    static func floatOp(_ o: Int, _ x: Double, _ y: Double, single: Bool) -> Double {
        switch o {
        case 0: return single ? Double(Float(x) + Float(y)) : x + y
        case 1: return single ? Double(Float(x) - Float(y)) : x - y
        case 2: return single ? Double(Float(x) * Float(y)) : x * y
        case 3: return single ? Double(Float(x) / Float(y)) : x / y
        default: return single ? Double(Float(x).truncatingRemainder(dividingBy: Float(y))) : x.truncatingRemainder(dividingBy: y)
        }
    }
}
