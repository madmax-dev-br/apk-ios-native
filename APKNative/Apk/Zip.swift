import Foundation
import Compression

/// Reads entries of an APK (a ZIP file): central directory, stored and DEFLATE entries.
/// DEFLATE goes through Apple's Compression framework (COMPRESSION_ZLIB is raw RFC 1951 deflate).
struct ZipArchive {
    struct Entry { let name: String; let method: UInt16; let compressedSize: Int; let size: Int; let localHeader: Int }
    let bytes: [UInt8]
    private(set) var entries: [String: Entry] = [:]

    init(data: Data) throws {
        bytes = [UInt8](data)
        guard let eocd = Self.findEOCD(bytes) else { throw APKError.format("not a ZIP file (no end of central directory)") }
        let count = Int(bytes.u16(eocd + 10))
        var p = Int(bytes.u32(eocd + 16))
        for _ in 0..<count {
            guard p + 46 <= bytes.count, bytes.u32(p) == 0x02014b50 else { throw APKError.format("bad ZIP central directory") }
            let method = bytes.u16(p + 10)
            let csize = Int(bytes.u32(p + 20)), size = Int(bytes.u32(p + 24))
            let nlen = Int(bytes.u16(p + 28)), elen = Int(bytes.u16(p + 30)), clen = Int(bytes.u16(p + 32))
            let local = Int(bytes.u32(p + 42))
            let name = String(decoding: bytes[(p + 46)..<(p + 46 + nlen)], as: UTF8.self)
            entries[name] = Entry(name: name, method: method, compressedSize: csize, size: size, localHeader: local)
            p += 46 + nlen + elen + clen
        }
    }

    private static func findEOCD(_ b: [UInt8]) -> Int? {
        guard b.count >= 22 else { return nil }
        var i = b.count - 22
        let stop = max(0, b.count - 22 - 65535)
        while i >= stop { if b.u32(i) == 0x06054b50 { return i }; i -= 1 }
        return nil
    }

    func read(_ name: String) throws -> [UInt8]? {
        guard let e = entries[name] else { return nil }
        let p = e.localHeader
        guard bytes.u32(p) == 0x04034b50 else { throw APKError.format("bad ZIP local header for \(name)") }
        let start = p + 30 + Int(bytes.u16(p + 26)) + Int(bytes.u16(p + 28))
        let src = bytes[start..<(start + e.compressedSize)]
        switch e.method {
        case 0: return Array(src)
        case 8:
            if e.size == 0 { return [] }
            var out = [UInt8](repeating: 0, count: e.size)
            let n = src.withUnsafeBufferPointer { s in
                out.withUnsafeMutableBufferPointer { d in
                    compression_decode_buffer(d.baseAddress!, e.size, s.baseAddress!, e.compressedSize, nil, COMPRESSION_ZLIB)
                }
            }
            guard n == e.size else { throw APKError.format("inflate failed for \(name)") }
            return out
        default: throw APKError.format("unsupported ZIP method \(e.method) for \(name)")
        }
    }
}

enum APKError: Error, CustomStringConvertible {
    case format(String)
    var description: String { switch self { case .format(let s): return s } }
}

extension Array where Element == UInt8 {
    @inline(__always) func u16(_ o: Int) -> UInt16 { UInt16(self[o]) | UInt16(self[o + 1]) << 8 }
    @inline(__always) func u32(_ o: Int) -> UInt32 { UInt32(self[o]) | UInt32(self[o + 1]) << 8 | UInt32(self[o + 2]) << 16 | UInt32(self[o + 3]) << 24 }
    @inline(__always) func i32(_ o: Int) -> Int32 { Int32(bitPattern: u32(o)) }
}
