import Foundation
import zlib

/// java.util.zip natives on the iOS zlib. Android's Deflater / Inflater are OpenJDK 8's: the native side reads the
/// object's input window (buf / off / len, plus finish / setParams / level / strategy) and moves off / len forward by
/// what zlib consumed, so the Java code above it (DeflaterOutputStream, GZIPInputStream...) runs unchanged.
enum Zip {
    final class Stream {
        var z = z_stream()
        let deflating: Bool
        init(deflating: Bool) { self.deflating = deflating }
    }
    private static var streams: [Int64: Stream] = [:]
    private static var nextHandle: Int64 = 1
    private static let lock = NSLock()

    static func add(_ s: Stream) -> Int64 {
        lock.lock(); defer { lock.unlock() }
        let h = nextHandle; nextHandle += 1; streams[h] = s; return h
    }
    static func stream(_ vm: VM, _ h: Int64) throws -> Stream {
        lock.lock(); let s = streams[h]; lock.unlock()
        guard let s else { throw try vm.npe("zip stream \(h) já foi fechado") }
        return s
    }
    static func remove(_ h: Int64) -> Stream? { lock.lock(); defer { lock.unlock() }; return streams.removeValue(forKey: h) }

    static func bytes(_ a: JArray, _ off: Int, _ n: Int) -> [UInt8] { (off..<off + n).map { UInt8(truncatingIfNeeded: a.prims[$0]) } }
    static func put(_ out: [UInt8], _ a: JArray, _ off: Int) { for (i, x) in out.enumerated() { a.prims[off + i] = Int64(Int8(bitPattern: x)) } }

    /// Runs zlib over the object's pending input into b[off..<off+len]; returns bytes produced.
    static func run(_ vm: VM, _ this: JObject, _ s: Stream, _ b: JArray, _ off: Int, _ len: Int,
                    _ step: (UnsafeMutablePointer<z_stream>) -> Int32) throws -> (produced: Int, code: Int32) {
        let inBuf = this.ref("buf") as? JArray
        let inOff = Int(this.int("off")), inLen = Int(this.int("len"))
        var input = inBuf.map { bytes($0, inOff, inLen) } ?? []
        var output = [UInt8](repeating: 0, count: max(len, 1))
        var code: Int32 = Z_OK
        var consumed = 0, produced = 0
        input.withUnsafeMutableBufferPointer { ip in
            output.withUnsafeMutableBufferPointer { op in
                s.z.next_in = ip.baseAddress; s.z.avail_in = uInt(inLen)
                s.z.next_out = op.baseAddress; s.z.avail_out = uInt(len)
                code = withUnsafeMutablePointer(to: &s.z) { step($0) }
                consumed = inLen - Int(s.z.avail_in)
                produced = len - Int(s.z.avail_out)
                s.z.next_in = nil; s.z.next_out = nil
            }
        }
        put(Array(output[0..<produced]), b, off)
        this.setInt("off", Int32(inOff + consumed)); this.setInt("len", Int32(inLen - consumed))
        return (produced, code)
    }

    static func natives() -> [String: NativeMethods.Impl] {
        let D = "Ljava/util/zip/Deflater;.", I = "Ljava/util/zip/Inflater;.", CRC = "Ljava/util/zip/CRC32;.", AD = "Ljava/util/zip/Adler32;."
        func checksum(_ f: @escaping (uLong, UnsafePointer<Bytef>?, uInt) -> uLong) -> (NativeMethods.Impl, NativeMethods.Impl) {
            let one: NativeMethods.Impl = { _, a in
                var byte = UInt8(truncatingIfNeeded: a[1].int)
                return .i(Int32(truncatingIfNeeded: f(uLong(UInt32(bitPattern: a[0].int)), &byte, 1)))
            }
            let many: NativeMethods.Impl = { _, a in
                let arr = a[1].obj as! JArray
                let data = bytes(arr, Int(a[2].int), Int(a[3].int))
                return .i(Int32(truncatingIfNeeded: data.withUnsafeBufferPointer { f(uLong(UInt32(bitPattern: a[0].int)), $0.baseAddress, uInt(data.count)) }))
            }
            return (one, many)
        }
        let (crcOne, crcMany) = checksum { crc32($0, $1, $2) }
        let (adOne, adMany) = checksum { adler32($0, $1, $2) }
        func zipError(_ vm: VM, _ s: Stream, _ code: Int32) throws -> JavaException {
            let msg = s.z.msg.map { String(cString: $0) } ?? "zlib error \(code)"
            return try vm.javaException("Ljava/util/zip/DataFormatException;", msg)
        }
        return [
            CRC + "update(II)I": crcOne, CRC + "updateBytes(I[BII)I": crcMany,
            AD + "update(II)I": adOne, AD + "updateBytes(I[BII)I": adMany,

            D + "init(IIZ)J": { vm, a in
                let s = Stream(deflating: true)
                let r = deflateInit2_(&s.z, a[0].int, Z_DEFLATED, a[2].bool ? -MAX_WBITS : MAX_WBITS, 8, a[1].int,
                                      ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
                guard r == Z_OK else { throw try vm.javaException("Ljava/lang/InternalError;", "deflateInit2 \(r)") }
                return .j(add(s))
            },
            D + "deflateBytes(J[BIII)I": { vm, a in
                let this = a[0].obj!, s = try stream(vm, a[1].long), b = a[2].obj as! JArray
                let off = Int(a[3].int), len = Int(a[4].int), flush = a[5].int
                if this.int("setParams") != 0 {
                    let level = this.int("level"), strategy = this.int("strategy")
                    let r = try run(vm, this, s, b, off, len) { deflateParams($0, level, strategy) }
                    if r.code == Z_OK { this.setBool("setParams", false) }
                    return .i(Int32(r.produced))
                }
                let mode: Int32 = this.int("finish") != 0 ? Z_FINISH : flush
                let r = try run(vm, this, s, b, off, len) { deflate($0, mode) }
                if r.code == Z_STREAM_END { this.setBool("finished", true) }
                else if r.code != Z_OK && r.code != Z_BUF_ERROR { throw try vm.javaException("Ljava/lang/InternalError;", "deflate \(r.code)") }
                return .i(Int32(r.produced))
            },
            D + "setDictionary(J[BII)V": { vm, a in
                let s = try stream(vm, a[0].long), data = bytes(a[1].obj as! JArray, Int(a[2].int), Int(a[3].int))
                _ = data.withUnsafeBufferPointer { deflateSetDictionary(&s.z, $0.baseAddress, uInt(data.count)) }
                return .void
            },
            D + "getAdler(J)I": { vm, a in .i(Int32(truncatingIfNeeded: try stream(vm, a[0].long).z.adler)) },
            D + "reset(J)V": { vm, a in _ = deflateReset(&(try stream(vm, a[0].long)).z); return .void },
            D + "end(J)V": { _, a in if let s = remove(a[0].long) { deflateEnd(&s.z) }; return .void },

            I + "init(Z)J": { vm, a in
                let s = Stream(deflating: false)
                let r = inflateInit2_(&s.z, a[0].bool ? -MAX_WBITS : MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
                guard r == Z_OK else { throw try vm.javaException("Ljava/lang/InternalError;", "inflateInit2 \(r)") }
                return .j(add(s))
            },
            I + "inflateBytes(J[BII)I": { vm, a in
                let this = a[0].obj!, s = try stream(vm, a[1].long), b = a[2].obj as! JArray
                let r = try run(vm, this, s, b, Int(a[3].int), Int(a[4].int)) { inflate($0, Z_PARTIAL_FLUSH) }
                switch r.code {
                case Z_STREAM_END: this.setBool("finished", true); return .i(Int32(r.produced))
                case Z_OK: return .i(Int32(r.produced))
                case Z_NEED_DICT: this.setBool("needDict", true); return .i(Int32(r.produced))
                case Z_BUF_ERROR: return .i(Int32(r.produced))
                default: throw try zipError(vm, s, r.code)
                }
            },
            I + "setDictionary(J[BII)V": { vm, a in
                let s = try stream(vm, a[0].long), data = bytes(a[1].obj as! JArray, Int(a[2].int), Int(a[3].int))
                let r = data.withUnsafeBufferPointer { inflateSetDictionary(&s.z, $0.baseAddress, uInt(data.count)) }
                guard r == Z_OK else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "setDictionary \(r)") }
                return .void
            },
            I + "getAdler(J)I": { vm, a in .i(Int32(truncatingIfNeeded: try stream(vm, a[0].long).z.adler)) },
            I + "reset(J)V": { vm, a in _ = inflateReset(&(try stream(vm, a[0].long)).z); return .void },
            I + "end(J)V": { _, a in if let s = remove(a[0].long) { inflateEnd(&s.z) }; return .void },
        ]
    }
}
