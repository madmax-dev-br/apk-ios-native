import Foundation

/// The native half of java.util.zip.ZipFile over ZipArchive. The APK's own path (/data/app/<pkg>/base.apk) is the
/// APK being run; other paths are real files. Entries are handed out STORED (already inflated), so the Java side
/// reads their bytes as they are.
enum ZipFileNatives {
    final class Zip { let archive: ZipArchive; let names: [String]; init(_ a: ZipArchive) { archive = a; names = a.entries.keys.sorted() } }
    final class Entry { let zip: Int64; let name: String; var data: [UInt8]?; init(zip: Int64, name: String) { self.zip = zip; self.name = name } }
    static var zips = [Int64: Zip](), entries = [Int64: Entry]()
    static var next: Int64 = 1

    static func register(_ fw: Framework) {
        _ = fw.overlay("Ljava/util/zip/ZipFile;") { d in
            func entry(_ v: Value) -> Entry? { entries[v.long] }
            func data(_ e: Entry) -> [UInt8] {
                if let d = e.data { return d }
                let d = (try? zips[e.zip]?.archive.read(e.name)) ?? nil
                e.data = d ?? []
                return e.data!
            }
            func make(_ zip: Int64, _ name: String) -> Value {
                next += 1; entries[next] = Entry(zip: zip, name: name); return .j(next)
            }
            d.s("open(Ljava/lang/String;IJZ)J") { vm, a in
                let path = vm.str(a[0]) ?? ""
                let archive: ZipArchive?
                if path == "/data/app/\(vm.apk.packageName)/base.apk" || path.hasSuffix("/\(vm.apk.packageName)/base.apk") { archive = vm.apk.archive }
                else { archive = (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap { try? ZipArchive(data: $0) } }
                guard let archive else { throw try vm.javaException("Ljava/util/zip/ZipException;", "zip file is empty or not found: \(path)") }
                next += 1; zips[next] = Zip(archive)
                return .j(next)
            }
            d.s("getTotal(J)I") { _, a in .i(Int32(zips[a[0].long]?.names.count ?? 0)) }
            d.s("startsWithLOC(J)Z") { _, _ in .z(true) }
            d.s("getEntry(J[BZ)J") { _, a in
                guard let z = zips[a[0].long], let arr = a[1].obj as? JArray else { return .j(0) }
                let name = String(decoding: arr.prims.map { UInt8(truncatingIfNeeded: $0) }, as: UTF8.self)
                if z.archive.entries[name] != nil { return make(a[0].long, name) }
                if a[2].bool, z.archive.entries[name + "/"] != nil { return make(a[0].long, name + "/") }
                return .j(0)
            }
            d.s("getNextEntry(JI)J") { _, a in
                guard let z = zips[a[0].long], a[1].int >= 0, Int(a[1].int) < z.names.count else { return .j(0) }
                return make(a[0].long, z.names[Int(a[1].int)])
            }
            d.s("freeEntry(JJ)V") { _, a in entries[a[1].long] = nil; return .void }
            d.s("getEntryTime(J)J") { _, _ in .j(Int64(0x5321_0000)) }   // a DOS date in 2021
            d.s("getEntryCrc(J)J") { _, _ in .j(0) }
            d.s("getEntrySize(J)J") { _, a in .j(entry(a[0]).map { Int64(zips[$0.zip]?.archive.entries[$0.name]?.size ?? 0) } ?? 0) }
            d.s("getEntryCSize(J)J") { _, a in .j(entry(a[0]).map { Int64(zips[$0.zip]?.archive.entries[$0.name]?.size ?? 0) } ?? 0) }
            d.s("getEntryMethod(J)I") { _, _ in .i(0) }   // STORED: read() gives the inflated bytes
            d.s("getEntryFlag(J)I") { _, _ in .i(0) }
            d.s("getEntryBytes(JI)[B") { vm, a in
                guard let e = entry(a[0]), a[1].int == 0 else { return .null }   // JZENTRY_NAME; no extra or comment
                let b = Array(e.name.utf8)
                let arr = try vm.newArray("[B", b.count)
                for (i, x) in b.enumerated() { arr.prims[i] = Int64(Int8(bitPattern: x)) }
                return .ref(arr)
            }
            d.s("getCommentBytes(J)[B") { _, _ in .null }
            d.s("read(JJJ[BII)I") { _, a in
                guard let e = entry(a[1]), let out = a[3].obj as? JArray else { return .i(-1) }
                let bytes = data(e), pos = Int(a[2].long), off = Int(a[4].int), len = Int(a[5].int)
                guard pos < bytes.count else { return .i(-1) }
                let n = min(len, bytes.count - pos)
                for i in 0..<n { out.prims[off + i] = Int64(Int8(bitPattern: bytes[pos + i])) }
                return .i(Int32(n))
            }
            d.s("close(J)V") { _, a in zips[a[0].long] = nil; return .void }
            d.s("getZipMessage(J)Ljava/lang/String;") { _, _ in .null }
            d.s("getFileDescriptor(J)I") { _, _ in .i(-1) }
        }
    }
}
