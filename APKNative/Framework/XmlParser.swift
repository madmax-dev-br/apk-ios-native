import Foundation

/// XmlResourceParser over a compiled res/xml file: Resources.getXml, getLayout and ComponentInfo.loadXmlMetaData.
/// It is an XmlAttributeSet whose peer is the element at the cursor, so every attribute method of the
/// AttributeSet works on the current tag; the pull events come from a flattened walk of the tree.
enum XmlParserBridge {
    static let P = "Lapknative/XmlResourceParser;", S = "Ljava/lang/String;"

    final class Walk {
        // (event type, element, depth): START_TAG 2 / END_TAG 3, with START_DOCUMENT 0 first and END_DOCUMENT 1 last
        var events: [(Int32, XMLElement?, Int32)] = [(0, nil, 0)]
        var at = 0
        init(_ root: XMLElement) { add(root, 1); events.append((1, nil, 0)) }
        private func add(_ e: XMLElement, _ d: Int32) {
            events.append((2, e, d)); for c in e.children { add(c, d + 1) }; events.append((3, e, d))
        }
    }
    static var walks = [ObjectIdentifier: Walk]()

    static func open(_ vm: VM, path: String) throws -> JObject? {
        guard let bytes = (try? vm.apk.archive.read(path)) ?? (try? FrameworkFiles.archive?.read(path)),
              let root = try? BinaryXML.parse(bytes) else { return nil }
        let o = try vm.new(P)
        walks[ObjectIdentifier(o)] = Walk(root)
        return o
    }

    static func open(_ vm: VM, id: UInt32) throws -> JObject? {
        let res = vm.apk.resources
        guard let v = res.resolve(id), v.type == ResValue.TYPE_STRING, let path = res.stringValue(v) else { return nil }
        return try open(vm, path: path)
    }

    static func register(_ fw: Framework) {
        // android.util.Xml: the parsers here are their own AttributeSet.
        fw.define("Landroid/util/Xml;", "Ljava/lang/Object;") { d in
            d.s("asAttributeSet(Lorg/xmlpull/v1/XmlPullParser;)Landroid/util/AttributeSet;") { vm, a in
                guard let p = a[0].obj else { return .null }
                if p.cls.isSubclass(of: try vm.cls("Landroid/util/AttributeSet;")) { return .ref(p) }
                throw VMFailure.unimplemented("Xml.asAttributeSet de \(p.cls.javaName)")
            }
        }
        fw.define(P, Themes.XAS, interfaces: ["Landroid/content/res/XmlResourceParser;"]) { d in
            func w(_ v: Value) -> Walk? { v.obj.flatMap { walks[ObjectIdentifier($0)] } }
            func cur(_ v: Value) -> (Int32, XMLElement?, Int32)? { w(v).map { $0.events[min($0.at, $0.events.count - 1)] } }
            func move(_ o: JObject, _ k: Walk) -> Int32 {
                if k.at < k.events.count - 1 { k.at += 1 }
                let e = k.events[k.at]
                o.peer = e.0 == 2 ? e.1 : nil   // attributes exist on START_TAG only
                return e.0
            }
            d.m("next()I") { _, a in guard let k = w(a[0]) else { return .i(1) }; return .i(move(a[0].obj!, k)) }
            d.m("nextToken()I") { _, a in guard let k = w(a[0]) else { return .i(1) }; return .i(move(a[0].obj!, k)) }
            d.m("nextTag()I") { vm, a in
                guard let k = w(a[0]) else { return .i(1) }
                let t = move(a[0].obj!, k)
                guard t == 2 || t == 3 else { throw try vm.javaException("Lorg/xmlpull/v1/XmlPullParserException;", "expected start or end tag") }
                return .i(t)
            }
            d.m("nextText()\(S)") { vm, a in
                if let k = w(a[0]) { _ = move(a[0].obj!, k) }   // no text nodes are kept: the END_TAG follows
                return vm.jstr("")
            }
            d.m("getEventType()I") { _, a in .i(cur(a[0])?.0 ?? 1) }
            d.m("getName()\(S)") { vm, a in
                guard let c = cur(a[0]), c.0 == 2 || c.0 == 3, let e = c.1 else { return .null }
                return vm.jstr(e.name)
            }
            d.m("getDepth()I") { _, a in .i(cur(a[0])?.2 ?? 0) }
            d.m("getText()\(S)") { _, _ in .null }
            d.m("getNamespace()\(S)") { vm, _ in vm.jstr("") }
            d.m("getPrefix()\(S)") { _, _ in .null }
            d.m("isEmptyElementTag()Z") { _, a in .z(cur(a[0])?.1?.children.isEmpty ?? false) }
            d.m("isWhitespace()Z") { _, _ in .z(true) }
            d.m("getLineNumber()I") { _, a in .i(Int32(w(a[0])?.at ?? 0)) }
            d.m("getColumnNumber()I") { _, _ in .i(0) }
            d.m("getPositionDescription()\(S)") { vm, a in vm.jstr("Binary XML event #\(w(a[0])?.at ?? 0)") }
            d.m("getFeature(\(S))Z") { _, _ in .z(false) }
            d.m("setFeature(\(S)Z)V") { _, _ in .void }
            d.m("setInput(Ljava/io/Reader;)V") { _, _ in .void }
            d.m("require(I\(S)\(S))V") { _, _ in .void }
            d.m("close()V") { _, a in if let o = a[0].obj { walks[ObjectIdentifier(o)] = nil }; return .void }
        }
    }
}
