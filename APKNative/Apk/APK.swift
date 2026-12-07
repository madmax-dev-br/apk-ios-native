import Foundation

/// resources.arsc: the package's resource table. Entries are read for the default configuration
/// (the first type chunk that has the entry, preferring the one with an all-zero config).
struct ResourceTable {
    enum Entry { case value(ResValue); case bag(parent: UInt32, items: [(UInt32, ResValue)]) }
    struct Key: Hashable { let id: UInt32 }
    private(set) var globalStrings = StringPool()
    private(set) var entries: [UInt32: Entry] = [:]
    private(set) var names: [UInt32: String] = [:]   // "layout/activity_main"
    private(set) var packageName = ""

    init() {}
    init(_ b: [UInt8]) {
        guard b.count >= 12, b.u16(0) == 0x0002 else { return }
        var p = Int(b.u16(2))
        while p + 8 <= b.count {
            let type = b.u16(p), size = Int(b.u32(p + 4))
            guard size > 0 else { break }
            if type == 0x0001 { globalStrings = StringPool(b, at: p) }
            if type == 0x0200 { readPackage(b, at: p, size: size) }
            p += size
        }
    }

    private mutating func readPackage(_ b: [UInt8], at o: Int, size: Int) {
        let pkgId = b.u32(o + 8)
        var nameUnits: [UInt16] = []
        for k in 0..<128 { let c = b.u16(o + 12 + k * 2); if c == 0 { break }; nameUnits.append(c) }
        packageName = String(decoding: nameUnits, as: UTF16.self)
        let typeStrings = StringPool(b, at: o + Int(b.u32(o + 268)))
        let keyStrings = StringPool(b, at: o + Int(b.u32(o + 276)))
        var p = o + Int(b.u16(o + 2))
        var defaults = Set<UInt32>()
        while p + 8 <= o + size {
            let type = b.u16(p), csize = Int(b.u32(p + 4))
            guard csize > 0 else { break }
            if type == 0x0201 {
                let typeId = UInt32(b[p + 8])
                let count = Int(b.u32(p + 12)), entriesStart = Int(b.u32(p + 16))
                let headerSize = Int(b.u16(p + 2))
                let configStart = p + 20, configSize = Int(b.u32(configStart))
                let isDefault = (4..<max(4, min(configSize, headerSize - 20))).allSatisfy { b[configStart + $0] == 0 }
                let typeName = typeStrings[typeId - 1] ?? "type\(typeId)"
                let flags = b[p + 9]
                let sparse = flags & 0x01 != 0
                for i in 0..<count {
                    var index = i
                    var off: UInt32
                    if sparse {
                        index = Int(b.u16(p + headerSize + i * 4)); off = UInt32(b.u16(p + headerSize + i * 4 + 2)) * 4
                    } else {
                        off = b.u32(p + headerSize + i * 4)
                        if off == 0xffffffff { continue }
                    }
                    let id = pkgId << 24 | typeId << 16 | UInt32(index)
                    if entries[id] != nil && (defaults.contains(id) || !isDefault) { continue }
                    let e = p + entriesStart + Int(off)
                    let esize = Int(b.u16(e)), eflags = b.u16(e + 2)
                    names[id] = "\(typeName)/\(keyStrings[b.u32(e + 4)] ?? "?")"
                    if eflags & 0x0001 != 0 {
                        let parent = b.u32(e + 8), n = Int(b.u32(e + 12))
                        var items: [(UInt32, ResValue)] = []
                        for k in 0..<n {
                            let m = e + esize + k * 12
                            items.append((b.u32(m), ResValue(type: b[m + 7], data: b.u32(m + 8))))
                        }
                        entries[id] = .bag(parent: parent, items: items)
                    } else {
                        let v = e + esize
                        entries[id] = .value(ResValue(type: b[v + 3], data: b.u32(v + 4)))
                    }
                    if isDefault { defaults.insert(id) }
                }
            }
            p += csize
        }
    }

    // MARK: the android: package (0x01), from the bundled AOSP table (tools/make-framework-res.py)

    /// String values of the framework table carry this offset, so a ResValue says which pool its string is in.
    static let frameworkStringBase: UInt32 = 0x4000_0000
    private var isFramework = false

    static let framework: ResourceTable = {
        guard let url = Bundle.main.url(forResource: "framework-res", withExtension: "bin"),
              let data = try? Data(contentsOf: url) else { return ResourceTable() }
        return ResourceTable(frameworkBin: [UInt8](data))
    }()

    init(frameworkBin b: [UInt8]) {
        guard b.count > 10, Array(b[0..<6]) == Array("AFRES1".utf8) else { return }
        isFramework = true
        packageName = "android"
        var p = 6
        func u32() -> UInt32 { defer { p += 4 }; return b.u32(p) }
        func u8() -> UInt8 { defer { p += 1 }; return b[p] }
        let ns = Int(u32())
        var strings: [String] = []; strings.reserveCapacity(ns)
        for _ in 0..<ns { let n = Int(u32()); strings.append(String(decoding: b[p..<p + n], as: UTF8.self)); p += n }
        globalStrings.strings = strings
        func value(_ t: UInt8, _ d: UInt32) -> ResValue {
            ResValue(type: t, data: t == ResValue.TYPE_STRING ? d + Self.frameworkStringBase : d)
        }
        let ne = Int(u32())
        for _ in 0..<ne {
            let id = u32(), name = u32(), kind = u8()
            names[id] = strings[Int(name)]
            if kind == 0 {
                let t = u8(); entries[id] = .value(value(t, u32()))
            } else {
                let parent = u32(), n = Int(u32())
                var items: [(UInt32, ResValue)] = []; items.reserveCapacity(n)
                for _ in 0..<n { let a = u32(), t = u8(); items.append((a, value(t, u32()))) }
                entries[id] = .bag(parent: parent, items: items)
            }
        }
    }

    /// The entry for an id: android: ids (package 0x01) come from the framework table.
    func entry(_ id: UInt32) -> Entry? {
        if id >> 24 == 0x01 && !isFramework { return Self.framework.entries[id] }
        return entries[id]
    }

    /// The text of a TYPE_STRING value from either table.
    func stringValue(_ v: ResValue) -> String? {
        guard v.type == ResValue.TYPE_STRING else { return nil }
        if v.data >= Self.frameworkStringBase { return Self.framework.globalStrings[v.data - Self.frameworkStringBase] }
        return globalStrings[v.data]
    }

    /// Follows references to the final value.
    func resolve(_ id: UInt32) -> ResValue? {
        var id = id
        for _ in 0..<16 {
            guard case .value(let v)? = entry(id) else { return nil }
            if v.type == ResValue.TYPE_REFERENCE { id = v.data; continue }
            return v
        }
        return nil
    }
    func string(_ id: UInt32) -> String? {
        guard let v = resolve(id) else { return nil }
        return stringValue(v)
    }
    func name(_ id: UInt32) -> String? {
        if id >> 24 == 0x01 && !isFramework { return Self.framework.names[id].map { "android:" + $0 } }
        return names[id]
    }
    func id(named name: String) -> UInt32? {
        if name.hasPrefix("android:") { return Self.framework.id(named: String(name.dropFirst(8))) }
        return nameIndex[name]
    }
    private var nameIndexCache = NameIndex()
    private final class NameIndex { var map: [String: UInt32]? }
    private var nameIndex: [String: UInt32] {
        if let m = nameIndexCache.map { return m }
        var m: [String: UInt32] = [:]; for (k, v) in names { m[v] = k }
        nameIndexCache.map = m; return m
    }
}

/// The framework's own drawable and color XML files (android.jar res/, Apache-2.0), for @android: drawables.
enum FrameworkFiles {
    static let archive: ZipArchive? = Bundle.main.url(forResource: "framework-res-files", withExtension: "zip")
        .flatMap { try? Data(contentsOf: $0) }.flatMap { try? ZipArchive(data: $0) }
}

/// An opened APK: its archive, manifest, DEX files and resources.
final class APK {
    struct ActivityInfo { let name: String; let label: String?; let launcher: Bool }
    let archive: ZipArchive
    let manifest: XMLElement
    let resources: ResourceTable
    let packageName: String
    let applicationClass: String?
    let label: String
    let activities: [ActivityInfo]
    let dexFiles: [[UInt8]]
    let versionCode: Int64
    let versionName: String?
    let minSdk: Int32, targetSdk: Int32
    /// <meta-data> of <application>, in order (name, value attribute or resource id).
    let metaData: [(name: String, value: XMLElement.Attribute)]
    let permissions: [String]
    /// Every component class, by kind ("activity", "service", "receiver", "provider"), fully qualified.
    let components: [(kind: String, name: String, element: XMLElement)]

    init(data: Data) throws {
        archive = try ZipArchive(data: data)
        guard let m = try archive.read("AndroidManifest.xml") else { throw APKError.format("APK has no AndroidManifest.xml") }
        manifest = try BinaryXML.parse(m)
        resources = ResourceTable(try archive.read("resources.arsc") ?? [])
        packageName = manifest.attributes.first { $0.name == "package" }?.raw ?? "app"
        var dex: [[UInt8]] = []
        if let d = try archive.read("classes.dex") { dex.append(d) }
        var i = 2
        while let d = try archive.read("classes\(i).dex") { dex.append(d); i += 1 }
        guard !dex.isEmpty else { throw APKError.format("APK has no classes.dex") }
        dexFiles = dex

        let app = manifest.children.first { $0.name == "application" }
        let pkg = packageName
        func qualify(_ n: String) -> String { n.hasPrefix(".") ? pkg + n : (n.contains(".") ? n : pkg + "." + n) }
        func num(_ a: XMLElement.Attribute?) -> Int64? { a.flatMap { $0.raw.flatMap { Int64($0) } ?? Int64(Int32(bitPattern: $0.value.data)) } }
        versionCode = num(manifest.attr("versionCode")) ?? 1
        versionName = manifest.attr("versionName")?.raw
        let sdk = manifest.children.first { $0.name == "uses-sdk" }
        minSdk = Int32(num(sdk?.attr("minSdkVersion")) ?? 21)
        targetSdk = Int32(num(sdk?.attr("targetSdkVersion")) ?? 34)
        metaData = (app?.children ?? []).filter { $0.name == "meta-data" }.compactMap { el in
            guard let n = el.string("name"), let v = el.attr("value") ?? el.attr("resource") else { return nil }
            return (n, v)
        }
        permissions = manifest.children.filter { $0.name == "uses-permission" || $0.name == "uses-permission-sdk-23" }.compactMap { $0.string("name") }
        components = (app?.children ?? []).compactMap { el in
            guard ["activity", "activity-alias", "service", "receiver", "provider"].contains(el.name), let n = el.string("name") else { return nil }
            return (el.name == "activity-alias" ? "activity" : el.name, qualify(n), el)
        }
        applicationClass = app?.string("name").map(qualify)
        let resources = resources
        func label(_ el: XMLElement?) -> String? {
            guard let a = el?.attr("label") else { return nil }
            if let raw = a.raw { return raw }
            if a.value.type == ResValue.TYPE_REFERENCE { return resources.string(a.value.data) }
            return nil
        }
        self.label = label(app) ?? pkg
        activities = (app?.children ?? []).filter { $0.name == "activity" || $0.name == "activity-alias" }.compactMap { el in
            guard let n = el.string(el.name == "activity-alias" ? "targetActivity" : "name") else { return nil }
            let launcher = el.children.contains { f in
                f.name == "intent-filter"
                    && f.children.contains { $0.name == "action" && $0.string("name") == "android.intent.action.MAIN" }
                    && f.children.contains { $0.name == "category" && $0.string("name") == "android.intent.category.LAUNCHER" }
            }
            return ActivityInfo(name: qualify(n), label: label(el), launcher: launcher)
        }
    }

    var launcherActivity: String? { (activities.first { $0.launcher } ?? activities.first)?.name }
}
