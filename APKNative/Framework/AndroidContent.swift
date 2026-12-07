import UIKit

/// android.content / android.net basics the way apk-web's host provides them: Uri, ComponentName, Intent (typed
/// extras in a Bundle), IntentFilter, BroadcastReceiver with in-process broadcasts, and implicit Intents handed to
/// iOS (a web/tel/mail/sms/maps URL opens in its iOS app, ACTION_SEND opens the share sheet).
extension AndroidFramework {
    static let URI = "Landroid/net/Uri;", CN = "Landroid/content/ComponentName;", INTENT = "Landroid/content/Intent;",
               FILTER = "Landroid/content/IntentFilter;", RECEIVER = "Landroid/content/BroadcastReceiver;"
    private static let S = "Ljava/lang/String;"

    final class IntentPeer {
        var component: JClass?           // explicit target inside the app
        var componentName: (pkg: String, cls: String)?
        var action: String?
        var data: JObject?               // android.net.Uri
        var type: String?
        var categories: [String] = []
        var flags: Int32 = 0
        var package: String?
        var identifier: String?
        var extras = AndroidUtil.BundleData()
        var selector: JObject?
        var clipData: JObject?
        func copy() -> IntentPeer {
            let c = IntentPeer()
            c.component = component; c.componentName = componentName; c.action = action; c.data = data; c.type = type
            c.categories = categories; c.flags = flags; c.package = package; c.identifier = identifier
            c.extras = extras.copy(); c.selector = selector; c.clipData = clipData
            return c
        }
    }
    final class UriPeer { let string: String; init(_ s: String) { string = s } }
    final class FilterPeer { var actions: [String] = []; var categories: [String] = []; var schemes: [String] = []; var types: [String] = []; var priority: Int32 = 0 }

    static func registerContent(_ fw: Framework) {
        uri(fw)
        componentName(fw)
        intent(fw)
        intentFilter(fw)
        receivers(fw)
    }

    // MARK: Uri

    static func uriString(_ v: Value) -> String? { (v.obj?.peer as? UriPeer)?.string }
    static func newUri(_ vm: VM, _ s: String) throws -> JObject {
        let o = try vm.new(URI); o.peer = UriPeer(s); return o
    }

    private static func uri(_ fw: Framework) {
        let B = "Landroid/net/Uri$Builder;"
        fw.define(URI, "Ljava/lang/Object;", interfaces: ["Landroid/os/Parcelable;", "Ljava/lang/Comparable;"]) { d in
            d.peer = { UriPeer("") }
            d.statics = [("EMPTY", URI)]
            d.staticInit = { vm, c in c.staticRefs[0] = try newUri(vm, "") }
            func s(_ v: Value) -> String { uriString(v) ?? "" }
            func comps(_ v: Value) -> URLComponents? { URLComponents(string: s(v)) }
            d.s("parse(\(S))\(URI)") { vm, a in
                guard let str = vm.str(a[0]) else { throw try vm.npe("Uri.parse(null)") }
                return .ref(try newUri(vm, str))
            }
            d.s("fromFile(Ljava/io/File;)\(URI)") { vm, a in
                let p = vm.str(try vm.callVirtual(a[0].obj!, "getAbsolutePath", "()\(S)")) ?? ""
                return .ref(try newUri(vm, "file://" + (p.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? p)))
            }
            d.s("fromParts(\(S)\(S)\(S))\(URI)") { vm, a in
                var str = (vm.str(a[0]) ?? "") + ":" + (vm.str(a[1])?.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "")
                if let f = vm.str(a[2]) { str += "#" + f }
                return .ref(try newUri(vm, str))
            }
            d.s("withAppendedPath(\(URI)\(S))\(URI)") { vm, a in
                var base = s(a[0]); if !base.hasSuffix("/") { base += "/" }
                return .ref(try newUri(vm, base + (vm.str(a[1]) ?? "")))
            }
            d.s("encode(\(S))\(S)") { vm, a in
                vm.jstr(vm.str(a[0])?.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-!.~'()*")))
            }
            d.s("encode(\(S)\(S))\(S)") { vm, a in
                let allowed = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-!.~'()*" + (vm.str(a[1]) ?? "")
                return vm.jstr(vm.str(a[0])?.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: allowed)))
            }
            d.s("decode(\(S))\(S)") { vm, a in vm.jstr(vm.str(a[0]).map { $0.removingPercentEncoding ?? $0 }) }
            d.m("toString()\(S)") { vm, a in vm.jstr(s(a[0])) }
            d.m("hashCode()I") { _, a in .i(javaHash(s(a[0]))) }
            d.m("equals(Ljava/lang/Object;)Z") { _, a in .z(a[1].obj?.peer is UriPeer && s(a[0]) == s(a[1])) }
            d.m("compareTo(Ljava/lang/Object;)I") { _, a in .i(s(a[0]) < s(a[1]) ? -1 : s(a[0]) == s(a[1]) ? 0 : 1) }
            d.m("compareTo(\(URI))I") { _, a in .i(s(a[0]) < s(a[1]) ? -1 : s(a[0]) == s(a[1]) ? 0 : 1) }
            d.m("getScheme()\(S)") { vm, a in
                let str = s(a[0]); guard let i = str.firstIndex(of: ":"), !str[..<i].contains("/") else { return .null }
                return vm.jstr(String(str[..<i]))
            }
            d.m("getSchemeSpecificPart()\(S)") { vm, a in
                let str = s(a[0]); let start = str.firstIndex(of: ":").map { str.index(after: $0) } ?? str.startIndex
                let end = str.firstIndex(of: "#") ?? str.endIndex
                return vm.jstr(String(str[start..<max(start, end)]).removingPercentEncoding)
            }
            d.m("getEncodedSchemeSpecificPart()\(S)") { vm, a in
                let str = s(a[0]); let start = str.firstIndex(of: ":").map { str.index(after: $0) } ?? str.startIndex
                let end = str.firstIndex(of: "#") ?? str.endIndex
                return vm.jstr(String(str[start..<max(start, end)]))
            }
            d.m("getHost()\(S)") { vm, a in vm.jstr(comps(a[0])?.host) }
            d.m("getPort()I") { _, a in .i(Int32(comps(a[0])?.port ?? -1)) }
            d.m("getUserInfo()\(S)") { vm, a in vm.jstr(comps(a[0])?.user) }
            d.m("getAuthority()\(S)") { vm, a in
                guard let c = comps(a[0]), let h = c.host else { return .null }
                return vm.jstr((c.user.map { $0 + "@" } ?? "") + h + (c.port.map { ":\($0)" } ?? ""))
            }
            d.m("getEncodedAuthority()\(S)") { vm, a in
                guard let c = comps(a[0]), let h = c.percentEncodedHost else { return .null }
                return vm.jstr((c.percentEncodedUser.map { $0 + "@" } ?? "") + h + (c.port.map { ":\($0)" } ?? ""))
            }
            d.m("getPath()\(S)") { vm, a in vm.jstr(comps(a[0]).map { $0.path }) }
            d.m("getEncodedPath()\(S)") { vm, a in vm.jstr(comps(a[0]).map { $0.percentEncodedPath }) }
            d.m("getQuery()\(S)") { vm, a in vm.jstr(comps(a[0])?.query) }
            d.m("getEncodedQuery()\(S)") { vm, a in vm.jstr(comps(a[0])?.percentEncodedQuery) }
            d.m("getFragment()\(S)") { vm, a in vm.jstr(comps(a[0])?.fragment) }
            d.m("getEncodedFragment()\(S)") { vm, a in vm.jstr(comps(a[0])?.percentEncodedFragment) }
            d.m("getPathSegments()Ljava/util/List;") { vm, a in
                let segs = (comps(a[0])?.path ?? "").split(separator: "/").map { vm.string(String($0)) }
                return .ref(try AndroidUtil.arrayList(vm, segs))
            }
            d.m("getLastPathSegment()\(S)") { vm, a in vm.jstr((comps(a[0])?.path ?? "").split(separator: "/").last.map(String.init)) }
            d.m("getQueryParameter(\(S))\(S)") { vm, a in
                let k = vm.str(a[1]); return vm.jstr(comps(a[0])?.queryItems?.first { $0.name == k }?.value.map { $0.replacingOccurrences(of: "+", with: " ") })
            }
            d.m("getQueryParameters(\(S))Ljava/util/List;") { vm, a in
                let k = vm.str(a[1])
                let vals = (comps(a[0])?.queryItems ?? []).filter { $0.name == k }.map { vm.string($0.value ?? "") }
                return .ref(try AndroidUtil.arrayList(vm, vals))
            }
            d.m("getQueryParameterNames()Ljava/util/Set;") { vm, a in
                var seen: [String] = []
                for q in comps(a[0])?.queryItems ?? [] where !seen.contains(q.name) { seen.append(q.name) }
                return .ref(try AndroidUtil.hashSet(vm, seen.map { vm.string($0) }))
            }
            d.m("getBooleanQueryParameter(\(S)Z)Z") { vm, a in
                let k = vm.str(a[1])
                guard let v = comps(a[0])?.queryItems?.first(where: { $0.name == k })?.value?.lowercased() else { return a[2] }
                return .z(v != "false" && v != "0")
            }
            d.m("isHierarchical()Z") { _, a in
                let str = s(a[0]); guard let i = str.firstIndex(of: ":") else { return .z(true) }
                return .z(str[str.index(after: i)...].hasPrefix("/"))
            }
            d.m("isOpaque()Z") { _, a in
                let str = s(a[0]); guard let i = str.firstIndex(of: ":") else { return .z(false) }
                return .z(!str[str.index(after: i)...].hasPrefix("/"))
            }
            d.m("isAbsolute()Z") { _, a in .z(s(a[0]).contains(":")) }
            d.m("isRelative()Z") { _, a in .z(!s(a[0]).contains(":")) }
            d.m("normalizeScheme()\(URI)") { vm, a in
                let str = s(a[0]); guard let i = str.firstIndex(of: ":") else { return a[0] }
                return .ref(try newUri(vm, str[..<i].lowercased() + str[i...]))
            }
            d.m("buildUpon()\(B)") { vm, a in
                let b = try vm.new(B); b.peer = Box(URLComponents(string: s(a[0])) ?? URLComponents()); return .ref(b)
            }
            d.m("describeContents()I") { _, _ in .i(0) }
        }
        fw.define(B, "Ljava/lang/Object;") { d in
            d.peer = { Box(URLComponents()) }
            func c(_ v: Value) -> Box<URLComponents> { v.obj!.peer as! Box<URLComponents> }
            d.noop("<init>()V")
            d.m("scheme(\(S))\(B)") { vm, a in c(a[0]).value.scheme = vm.str(a[1]); return a[0] }
            d.m("authority(\(S))\(B)") { vm, a in
                let auth = vm.str(a[1]) ?? ""
                let parts = auth.split(separator: ":", maxSplits: 1)
                c(a[0]).value.host = parts.first.map(String.init)
                c(a[0]).value.port = parts.count > 1 ? Int(parts[1]) : nil
                return a[0]
            }
            d.m("encodedAuthority(\(S))\(B)") { vm, a in c(a[0]).value.percentEncodedHost = vm.str(a[1]); return a[0] }
            d.m("path(\(S))\(B)") { vm, a in c(a[0]).value.path = vm.str(a[1]) ?? ""; return a[0] }
            d.m("encodedPath(\(S))\(B)") { vm, a in c(a[0]).value.percentEncodedPath = vm.str(a[1]) ?? ""; return a[0] }
            d.m("appendPath(\(S))\(B)") { vm, a in
                var p = c(a[0]).value.path; if !p.hasSuffix("/") { p += "/" }
                c(a[0]).value.path = p + (vm.str(a[1]) ?? ""); return a[0]
            }
            d.m("appendEncodedPath(\(S))\(B)") { vm, a in
                var p = c(a[0]).value.percentEncodedPath; if !p.hasSuffix("/") { p += "/" }
                c(a[0]).value.percentEncodedPath = p + (vm.str(a[1]) ?? ""); return a[0]
            }
            d.m("query(\(S))\(B)") { vm, a in c(a[0]).value.query = vm.str(a[1]); return a[0] }
            d.m("encodedQuery(\(S))\(B)") { vm, a in c(a[0]).value.percentEncodedQuery = vm.str(a[1]); return a[0] }
            d.m("appendQueryParameter(\(S)\(S))\(B)") { vm, a in
                var items = c(a[0]).value.queryItems ?? []
                items.append(URLQueryItem(name: vm.str(a[1]) ?? "", value: vm.str(a[2])))
                c(a[0]).value.queryItems = items; return a[0]
            }
            d.m("clearQuery()\(B)") { _, a in c(a[0]).value.query = nil; return a[0] }
            d.m("fragment(\(S))\(B)") { vm, a in c(a[0]).value.fragment = vm.str(a[1]); return a[0] }
            d.m("encodedFragment(\(S))\(B)") { vm, a in c(a[0]).value.percentEncodedFragment = vm.str(a[1]); return a[0] }
            d.m("opaquePart(\(S))\(B)") { vm, a in c(a[0]).value.path = vm.str(a[1]) ?? ""; return a[0] }
            d.m("build()\(URI)") { vm, a in .ref(try newUri(vm, c(a[0]).value.string ?? "")) }
            d.m("toString()\(S)") { vm, a in vm.jstr(c(a[0]).value.string) }
        }
    }

    /// String.hashCode of Java.
    static func javaHash(_ s: String) -> Int32 { s.utf16.reduce(Int32(0)) { $0 &* 31 &+ Int32($1) } }

    // MARK: ComponentName

    static func newComponentName(_ vm: VM, _ pkg: String, _ cls: String) throws -> JObject {
        let o = try vm.new(CN); o.peer = Box((pkg, cls)); return o
    }
    static func componentOf(_ v: Value) -> (pkg: String, cls: String)? { (v.obj?.peer as? Box<(String, String)>).map { ($0.value.0, $0.value.1) } }

    private static func componentName(_ fw: Framework) {
        fw.define(CN, "Ljava/lang/Object;", interfaces: ["Landroid/os/Parcelable;", "Ljava/lang/Cloneable;", "Ljava/lang/Comparable;"]) { d in
            d.peer = { Box(("", "")) }
            func c(_ v: Value) -> (pkg: String, cls: String) { componentOf(v) ?? ("", "") }
            func qualify(_ pkg: String, _ cls: String) -> String { cls.hasPrefix(".") ? pkg + cls : cls }
            d.m("<init>(\(S)\(S))V") { vm, a in
                let pkg = vm.str(a[1]) ?? ""; a[0].obj!.peer = Box((pkg, qualify(pkg, vm.str(a[2]) ?? ""))); return .void
            }
            d.m("<init>(Landroid/content/Context;\(S))V") { vm, a in
                let pkg = vm.apk.packageName; a[0].obj!.peer = Box((pkg, qualify(pkg, vm.str(a[2]) ?? ""))); return .void
            }
            d.m("<init>(Landroid/content/Context;Ljava/lang/Class;)V") { vm, a in
                a[0].obj!.peer = Box((vm.apk.packageName, (a[2].obj?.peer as? JClass)?.javaName ?? "")); return .void
            }
            d.m("getPackageName()\(S)") { vm, a in vm.jstr(c(a[0]).pkg) }
            d.m("getClassName()\(S)") { vm, a in vm.jstr(c(a[0]).cls) }
            d.m("getShortClassName()\(S)") { vm, a in
                let (p, k) = c(a[0]); return vm.jstr(k.hasPrefix(p + ".") ? String(k.dropFirst(p.count)) : k)
            }
            d.m("flattenToString()\(S)") { vm, a in vm.jstr("\(c(a[0]).pkg)/\(c(a[0]).cls)") }
            d.m("flattenToShortString()\(S)") { vm, a in
                let (p, k) = c(a[0]); return vm.jstr("\(p)/\(k.hasPrefix(p + ".") ? String(k.dropFirst(p.count)) : k)")
            }
            d.m("toShortString()\(S)") { vm, a in vm.jstr("{\(c(a[0]).pkg)/\(c(a[0]).cls)}") }
            d.m("toString()\(S)") { vm, a in vm.jstr("ComponentInfo{\(c(a[0]).pkg)/\(c(a[0]).cls)}") }
            d.m("equals(Ljava/lang/Object;)Z") { _, a in .z(componentOf(a[1]).map { $0 == c(a[0]) } ?? false) }
            d.m("hashCode()I") { _, a in .i(javaHash(c(a[0]).pkg) &+ javaHash(c(a[0]).cls)) }
            d.m("compareTo(Ljava/lang/Object;)I") { _, a in
                let x = c(a[0]), y = componentOf(a[1]) ?? ("", "")
                return .i(x.pkg != y.pkg ? (x.pkg < y.pkg ? -1 : 1) : x.cls == y.cls ? 0 : (x.cls < y.cls ? -1 : 1))
            }
            d.s("unflattenFromString(\(S))\(CN)") { vm, a in
                guard let str = vm.str(a[0]), let i = str.firstIndex(of: "/") else { return .null }
                let pkg = String(str[..<i]); let cls = String(str[str.index(after: i)...])
                return .ref(try newComponentName(vm, pkg, qualify(pkg, cls)))
            }
            d.s("createRelative(\(S)\(S))\(CN)") { vm, a in
                let pkg = vm.str(a[0]) ?? ""; return .ref(try newComponentName(vm, pkg, qualify(pkg, vm.str(a[1]) ?? "")))
            }
            d.m("describeContents()I") { _, _ in .i(0) }
        }
    }

    // MARK: Intent

    static func intentPeer(_ v: Value) -> IntentPeer? { v.obj?.peer as? IntentPeer }

    static func newIntent(_ vm: VM, component: JClass) throws -> JObject {
        let i = try vm.new(INTENT)
        let p = i.peer as! IntentPeer
        p.component = component; p.componentName = (vm.apk.packageName, component.javaName)
        return i
    }
    static func newIntent(_ vm: VM, action: String) throws -> JObject {
        let i = try vm.new(INTENT); (i.peer as! IntentPeer).action = action; return i
    }

    /// Resolves an Intent's component to a class of this APK, if it names one.
    static func setComponent(_ vm: VM, _ p: IntentPeer, pkg: String, cls: String) {
        p.componentName = (pkg, cls)
        p.component = pkg == vm.apk.packageName ? try? vm.cls("L" + cls.replacingOccurrences(of: ".", with: "/") + ";") : nil
        if p.component?.isPhantom == true { p.component = nil }
    }

    private static func intent(_ fw: Framework) {
        let I = INTENT, CS = "Ljava/lang/CharSequence;"
        fw.define(I, "Ljava/lang/Object;", interfaces: ["Landroid/os/Parcelable;", "Ljava/lang/Cloneable;"]) { d in
            d.peer = { IntentPeer() }
            func p(_ v: Value) -> IntentPeer { v.obj!.peer as! IntentPeer }
            d.noop("<init>()V")
            d.m("<init>(\(I))V") { _, a in a[0].obj!.peer = intentPeer(a[1])?.copy() ?? IntentPeer(); return .void }
            d.m("<init>(\(S))V") { vm, a in p(a[0]).action = vm.str(a[1]); return .void }
            d.m("<init>(\(S)\(URI))V") { vm, a in p(a[0]).action = vm.str(a[1]); p(a[0]).data = a[2].obj; return .void }
            d.m("<init>(Landroid/content/Context;Ljava/lang/Class;)V") { vm, a in
                if let c = a[2].obj?.peer as? JClass { p(a[0]).component = c; p(a[0]).componentName = (vm.apk.packageName, c.javaName) }
                return .void
            }
            d.m("<init>(\(S)\(URI)Landroid/content/Context;Ljava/lang/Class;)V") { vm, a in
                p(a[0]).action = vm.str(a[1]); p(a[0]).data = a[2].obj
                if let c = a[4].obj?.peer as? JClass { p(a[0]).component = c; p(a[0]).componentName = (vm.apk.packageName, c.javaName) }
                return .void
            }
            d.m("clone()Ljava/lang/Object;") { vm, a in let o = try vm.new(I); o.peer = p(a[0]).copy(); return .ref(o) }
            d.m("cloneFilter()\(I)") { vm, a in
                let o = try vm.new(I); let c = p(a[0]).copy(); c.extras = AndroidUtil.BundleData(); o.peer = c; return .ref(o)
            }
            d.m("setClass(Landroid/content/Context;Ljava/lang/Class;)\(I)") { vm, a in
                if let c = a[2].obj?.peer as? JClass { p(a[0]).component = c; p(a[0]).componentName = (vm.apk.packageName, c.javaName) }
                return a[0]
            }
            d.m("setClassName(Landroid/content/Context;\(S))\(I)") { vm, a in
                setComponent(vm, p(a[0]), pkg: vm.apk.packageName, cls: vm.str(a[2]) ?? ""); return a[0]
            }
            d.m("setClassName(\(S)\(S))\(I)") { vm, a in setComponent(vm, p(a[0]), pkg: vm.str(a[1]) ?? "", cls: vm.str(a[2]) ?? ""); return a[0] }
            d.m("setComponent(\(CN))\(I)") { vm, a in
                if let c = componentOf(a[1]) { setComponent(vm, p(a[0]), pkg: c.pkg, cls: c.cls) } else { p(a[0]).component = nil; p(a[0]).componentName = nil }
                return a[0]
            }
            d.m("getComponent()\(CN)") { vm, a in
                guard let c = p(a[0]).componentName else { return .null }
                return .ref(try newComponentName(vm, c.pkg, c.cls))
            }
            d.m("resolveActivity(Landroid/content/pm/PackageManager;)\(CN)") { vm, a in
                guard let c = p(a[0]).componentName else { return .null }
                return .ref(try newComponentName(vm, c.pkg, c.cls))
            }
            d.m("setAction(\(S))\(I)") { vm, a in p(a[0]).action = vm.str(a[1]); return a[0] }
            d.m("getAction()\(S)") { vm, a in vm.jstr(p(a[0]).action) }
            d.m("setData(\(URI))\(I)") { _, a in p(a[0]).data = a[1].obj; p(a[0]).type = nil; return a[0] }
            d.m("setDataAndNormalize(\(URI))\(I)") { _, a in p(a[0]).data = a[1].obj; p(a[0]).type = nil; return a[0] }
            d.m("getData()\(URI)") { _, a in .ref(p(a[0]).data) }
            d.m("getDataString()\(S)") { vm, a in vm.jstr(p(a[0]).data.flatMap { uriString(.ref($0)) }) }
            d.m("getScheme()\(S)") { vm, a in
                guard let u = p(a[0]).data.flatMap({ uriString(.ref($0)) }), let i = u.firstIndex(of: ":") else { return .null }
                return vm.jstr(String(u[..<i]))
            }
            d.m("setType(\(S))\(I)") { vm, a in p(a[0]).type = vm.str(a[1]); p(a[0]).data = nil; return a[0] }
            d.m("setTypeAndNormalize(\(S))\(I)") { vm, a in p(a[0]).type = vm.str(a[1])?.lowercased(); p(a[0]).data = nil; return a[0] }
            d.m("setDataAndType(\(URI)\(S))\(I)") { vm, a in p(a[0]).data = a[1].obj; p(a[0]).type = vm.str(a[2]); return a[0] }
            d.m("getType()\(S)") { vm, a in vm.jstr(p(a[0]).type) }
            d.m("resolveType(Landroid/content/Context;)\(S)") { vm, a in vm.jstr(p(a[0]).type) }
            d.m("resolveType(Landroid/content/ContentResolver;)\(S)") { vm, a in vm.jstr(p(a[0]).type) }
            d.m("resolveTypeIfNeeded(Landroid/content/ContentResolver;)\(S)") { vm, a in vm.jstr(p(a[0]).type) }
            d.m("addCategory(\(S))\(I)") { vm, a in
                if let c = vm.str(a[1]), !p(a[0]).categories.contains(c) { p(a[0]).categories.append(c) }
                return a[0]
            }
            d.m("removeCategory(\(S))V") { vm, a in let c = vm.str(a[1]); p(a[0]).categories.removeAll { $0 == c }; return .void }
            d.m("hasCategory(\(S))Z") { vm, a in .z(p(a[0]).categories.contains(vm.str(a[1]) ?? "")) }
            d.m("getCategories()Ljava/util/Set;") { vm, a in
                p(a[0]).categories.isEmpty ? .null : .ref(try AndroidUtil.hashSet(vm, p(a[0]).categories.map { vm.string($0) }))
            }
            d.m("setFlags(I)\(I)") { _, a in p(a[0]).flags = a[1].int; return a[0] }
            d.m("addFlags(I)\(I)") { _, a in p(a[0]).flags |= a[1].int; return a[0] }
            d.m("removeFlags(I)V") { _, a in p(a[0]).flags &= ~a[1].int; return .void }
            d.m("getFlags()I") { _, a in .i(p(a[0]).flags) }
            d.m("setPackage(\(S))\(I)") { vm, a in p(a[0]).package = vm.str(a[1]); return a[0] }
            d.m("getPackage()\(S)") { vm, a in vm.jstr(p(a[0]).package) }
            d.m("setIdentifier(\(S))\(I)") { vm, a in p(a[0]).identifier = vm.str(a[1]); return a[0] }
            d.m("getIdentifier()\(S)") { vm, a in vm.jstr(p(a[0]).identifier) }
            d.m("setSelector(\(I))V") { _, a in p(a[0]).selector = a[1].obj; return .void }
            d.m("getSelector()\(I)") { _, a in .ref(p(a[0]).selector) }
            d.m("setClipData(Landroid/content/ClipData;)V") { _, a in p(a[0]).clipData = a[1].obj; return .void }
            d.m("getClipData()Landroid/content/ClipData;") { _, a in .ref(p(a[0]).clipData) }
            d.m("setExtrasClassLoader(Ljava/lang/ClassLoader;)V") { _, _ in .void }
            d.m("describeContents()I") { _, _ in .i(0) }
            d.m("filterEquals(\(I))Z") { _, a in
                guard let x = intentPeer(a[0]), let y = intentPeer(a[1]) else { return .z(false) }
                return .z(x.action == y.action && x.type == y.type && x.package == y.package
                          && x.componentName?.cls == y.componentName?.cls && x.categories == y.categories
                          && x.data.flatMap { uriString(.ref($0)) } == y.data.flatMap { uriString(.ref($0)) })
            }
            d.m("filterHashCode()I") { _, a in .i(javaHash(p(a[0]).action ?? "") &+ javaHash(p(a[0]).componentName?.cls ?? "")) }
            d.m("toString()\(S)") { vm, a in
                let x = p(a[0])
                var parts: [String] = []
                if let ac = x.action { parts.append("act=\(ac)") }
                if !x.categories.isEmpty { parts.append("cat=[\(x.categories.joined(separator: ","))]") }
                if let u = x.data.flatMap({ uriString(.ref($0)) }) { parts.append("dat=\(u)") }
                if let t = x.type { parts.append("typ=\(t)") }
                if let c = x.componentName { parts.append("cmp=\(c.pkg)/\(c.cls)") }
                if !x.extras.keys.isEmpty { parts.append("(has extras)") }
                return vm.jstr("Intent { \(parts.joined(separator: " ")) }")
            }

            // extras: the same typed store as Bundle
            let typed: [(String, String)] = [
                ("String", S), ("CharSequence", CS), ("Int", "I"), ("Boolean", "Z"), ("Long", "J"), ("Float", "F"),
                ("Double", "D"), ("Byte", "B"), ("Char", "C"), ("Short", "S"), ("Bundle", "Landroid/os/Bundle;"),
                ("Parcelable", "Landroid/os/Parcelable;"), ("Serializable", "Ljava/io/Serializable;"),
                ("IntArray", "[I"), ("LongArray", "[J"), ("BooleanArray", "[Z"), ("ByteArray", "[B"), ("FloatArray", "[F"),
                ("DoubleArray", "[D"), ("CharArray", "[C"), ("ShortArray", "[S"), ("StringArray", "[Ljava/lang/String;"),
                ("CharSequenceArray", "[Ljava/lang/CharSequence;"), ("ParcelableArray", "[Landroid/os/Parcelable;"),
                ("StringArrayList", "Ljava/util/ArrayList;"), ("IntegerArrayList", "Ljava/util/ArrayList;"),
                ("ParcelableArrayList", "Ljava/util/ArrayList;"), ("CharSequenceArrayList", "Ljava/util/ArrayList;"),
            ]
            var putTypes: Set<String> = []
            for (name, t) in typed {
                if putTypes.insert(t).inserted {
                    d.m("putExtra(\(S)\(t))\(I)") { vm, a in p(a[0]).extras.put(vm.str(a[1]) ?? "", a[2], t); return a[0] }
                }
                if t.hasSuffix("ArrayList;") {
                    d.m("put\(name)Extra(\(S)Ljava/util/ArrayList;)\(I)") { vm, a in p(a[0]).extras.put(vm.str(a[1]) ?? "", a[2], t); return a[0] }
                }
                if t.count == 1 {
                    d.m("get\(name)Extra(\(S)\(t))\(t)") { vm, a in
                        guard let e = p(a[0]).extras.values[vm.str(a[1]) ?? ""], e.type == t else { return a[2] }
                        return e.value
                    }
                } else {
                    d.m("get\(name)Extra(\(S))\(t)") { vm, a in p(a[0]).extras.values[vm.str(a[1]) ?? ""]?.value ?? .null }
                }
            }
            d.m("getParcelableExtra(\(S)Ljava/lang/Class;)Ljava/lang/Object;") { vm, a in p(a[0]).extras.values[vm.str(a[1]) ?? ""]?.value ?? .null }
            d.m("getSerializableExtra(\(S)Ljava/lang/Class;)Ljava/io/Serializable;") { vm, a in p(a[0]).extras.values[vm.str(a[1]) ?? ""]?.value ?? .null }
            d.m("getParcelableArrayListExtra(\(S)Ljava/lang/Class;)Ljava/util/ArrayList;") { vm, a in p(a[0]).extras.values[vm.str(a[1]) ?? ""]?.value ?? .null }
            d.m("hasExtra(\(S))Z") { vm, a in .z(p(a[0]).extras.values[vm.str(a[1]) ?? ""] != nil) }
            d.m("removeExtra(\(S))V") { vm, a in p(a[0]).extras.remove(vm.str(a[1]) ?? ""); return .void }
            d.m("getExtras()Landroid/os/Bundle;") { vm, a in
                p(a[0]).extras.keys.isEmpty ? .null : .ref(try AndroidUtil.newBundle(vm, p(a[0]).extras.copy()))
            }
            d.m("putExtras(Landroid/os/Bundle;)\(I)") { _, a in
                if let src = AndroidUtil.bundleData(a[1].obj) { for k in src.keys { if let e = src.values[k] { p(a[0]).extras.put(k, e.value, e.type) } } }
                return a[0]
            }
            d.m("putExtras(\(I))\(I)") { _, a in
                if let src = intentPeer(a[1])?.extras { for k in src.keys { if let e = src.values[k] { p(a[0]).extras.put(k, e.value, e.type) } } }
                return a[0]
            }
            d.m("replaceExtras(Landroid/os/Bundle;)\(I)") { _, a in
                p(a[0]).extras = AndroidUtil.bundleData(a[1].obj)?.copy() ?? AndroidUtil.BundleData(); return a[0]
            }
            d.m("getBundleExtra(\(S))Landroid/os/Bundle;") { vm, a in p(a[0]).extras.values[vm.str(a[1]) ?? ""]?.value ?? .null }
            d.s("createChooser(\(I)\(CS))\(I)") { vm, a in
                let o = try newIntent(vm, action: "android.intent.action.CHOOSER")
                (o.peer as! IntentPeer).extras.put("android.intent.extra.INTENT", a[0], "Landroid/os/Parcelable;")
                (o.peer as! IntentPeer).extras.put("android.intent.extra.TITLE", a[1], CS)
                return .ref(o)
            }
            d.s("createChooser(\(I)\(CS)Landroid/content/IntentSender;)\(I)") { vm, a in
                let o = try newIntent(vm, action: "android.intent.action.CHOOSER")
                (o.peer as! IntentPeer).extras.put("android.intent.extra.INTENT", a[0], "Landroid/os/Parcelable;")
                return .ref(o)
            }
            d.s("makeMainActivity(\(CN))\(I)") { vm, a in
                let o = try newIntent(vm, action: "android.intent.action.MAIN")
                let ip = o.peer as! IntentPeer
                ip.categories = ["android.intent.category.LAUNCHER"]
                if let c = componentOf(a[0]) { setComponent(vm, ip, pkg: c.pkg, cls: c.cls) }
                return .ref(o)
            }
            d.s("parseUri(\(S)I)\(I)") { vm, a in
                let o = try newIntent(vm, action: "android.intent.action.VIEW")
                (o.peer as! IntentPeer).data = try newUri(vm, vm.str(a[0]) ?? ""); return .ref(o)
            }
            d.m("toUri(I)\(S)") { vm, a in vm.jstr(p(a[0]).data.flatMap { uriString(.ref($0)) } ?? "") }
        }
    }

    /// startActivity: an Activity of this APK, or an implicit Intent iOS can carry out.
    static func startFromIntent(_ vm: VM, _ v: Value) throws {
        guard let p = intentPeer(v) else { throw try vm.npe("startActivity(null)") }
        if let c = p.component { try vm.host?.startActivity(vm, cls: c, intent: v.obj); return }
        // an implicit Intent one of this app's activities declares (intent-filter with the action)
        if let action = p.action, let el = vm.apk.components.first(where: { c in
            c.kind == "activity" && c.element.children.contains { f in
                f.name == "intent-filter" && f.children.contains { $0.name == "action" && $0.string("name") == action }
                    && !f.children.contains { $0.name == "data" }
            }
        }) {
            setComponent(vm, p, pkg: vm.apk.packageName, cls: el.name)
            if let c = p.component { try vm.host?.startActivity(vm, cls: c, intent: v.obj); return }
        }
        try openOnIOS(vm, p)
    }

    /// Implicit Intents another app would handle on Android, done by iOS: URLs open in Safari / Phone / Mail / Maps,
    /// ACTION_SEND opens the share sheet. Anything else is ActivityNotFoundException, as on a phone without the app.
    static func openOnIOS(_ vm: VM, _ p: IntentPeer) throws {
        var intent = p
        if p.action == "android.intent.action.CHOOSER", let inner = p.extras.values["android.intent.extra.INTENT"]?.value.obj?.peer as? IntentPeer {
            intent = inner
        }
        let uri = intent.data.flatMap { uriString(.ref($0)) }
        switch intent.action {
        case "android.intent.action.VIEW", "android.intent.action.DIAL", "android.intent.action.CALL", "android.intent.action.SENDTO":
            guard var s = uri else { break }
            if s.hasPrefix("geo:") {   // geo:lat,lng?q=... -> Apple Maps
                let rest = s.dropFirst(4)
                let q = URLComponents(string: "x://x?" + (rest.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init) ?? ""))?
                    .queryItems?.first { $0.name == "q" }?.value
                let ll = rest.split(separator: "?").first.map(String.init) ?? ""
                s = "https://maps.apple.com/?" + (q.map { "q=" + ($0.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0) } ?? "ll=" + ll)
            } else if s.hasPrefix("market://") {
                s = "https://play.google.com/store/apps/" + s.dropFirst("market://".count)
            }
            guard let url = URL(string: s), ["http", "https", "tel", "telprompt", "mailto", "sms", "facetime"].contains(url.scheme?.lowercased() ?? "") else { break }
            DispatchQueue.main.async { UIApplication.shared.open(url) }
            return
        case "android.intent.action.SEND", "android.intent.action.SEND_MULTIPLE":
            var items: [Any] = []
            if let t = intent.extras.values["android.intent.extra.TEXT"]?.value, let s = try vm.text(t) { items.append(s) }
            if let sub = intent.extras.values["android.intent.extra.SUBJECT"]?.value, let s = try vm.text(sub), items.isEmpty { items.append(s) }
            if let u = intent.extras.values["android.intent.extra.STREAM"]?.value, let s = uriString(u), let url = URL(string: s) { items.append(url) }
            guard !items.isEmpty, let host = vm.host else { break }
            DispatchQueue.main.async {
                let share = UIActivityViewController(activityItems: items, applicationActivities: nil)
                share.popoverPresentationController?.sourceView = host.view
                host.present(share, animated: true)
            }
            return
        default: break
        }
        throw try vm.javaException("Landroid/content/ActivityNotFoundException;",
                                   "No Activity found to handle Intent { act=\(intent.action ?? "null")\(uri.map { " dat=\($0)" } ?? "") }")
    }

    // MARK: IntentFilter

    private static func intentFilter(_ fw: Framework) {
        fw.define("Landroid/content/ActivityNotFoundException;", "Ljava/lang/RuntimeException;")
        fw.define(FILTER, "Ljava/lang/Object;", interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.peer = { FilterPeer() }
            func f(_ v: Value) -> FilterPeer { v.obj!.peer as! FilterPeer }
            d.noop("<init>()V")
            d.m("<init>(\(S))V") { vm, a in if let s = vm.str(a[1]) { f(a[0]).actions = [s] }; return .void }
            d.m("<init>(\(S)\(S))V") { vm, a in
                if let s = vm.str(a[1]) { f(a[0]).actions = [s] }
                if let t = vm.str(a[2]) { f(a[0]).types = [t] }
                return .void
            }
            d.m("<init>(\(FILTER))V") { _, a in
                let src = f(a[1]), dst = f(a[0])
                dst.actions = src.actions; dst.categories = src.categories; dst.schemes = src.schemes; dst.types = src.types; dst.priority = src.priority
                return .void
            }
            d.m("addAction(\(S))V") { vm, a in if let s = vm.str(a[1]), !f(a[0]).actions.contains(s) { f(a[0]).actions.append(s) }; return .void }
            d.m("countActions()I") { _, a in .i(Int32(f(a[0]).actions.count)) }
            d.m("getAction(I)\(S)") { vm, a in vm.jstr(f(a[0]).actions[Int(a[1].int)]) }
            d.m("hasAction(\(S))Z") { vm, a in .z(f(a[0]).actions.contains(vm.str(a[1]) ?? "")) }
            d.m("matchAction(\(S))Z") { vm, a in .z(f(a[0]).actions.contains(vm.str(a[1]) ?? "")) }
            d.m("actionsIterator()Ljava/util/Iterator;") { vm, a in
                let l = try AndroidUtil.arrayList(vm, f(a[0]).actions.map { vm.string($0) })
                return try vm.callVirtual(l, "iterator", "()Ljava/util/Iterator;")
            }
            d.m("addCategory(\(S))V") { vm, a in if let s = vm.str(a[1]) { f(a[0]).categories.append(s) }; return .void }
            d.m("hasCategory(\(S))Z") { vm, a in .z(f(a[0]).categories.contains(vm.str(a[1]) ?? "")) }
            d.m("countCategories()I") { _, a in .i(Int32(f(a[0]).categories.count)) }
            d.m("addDataScheme(\(S))V") { vm, a in if let s = vm.str(a[1]) { f(a[0]).schemes.append(s) }; return .void }
            d.m("addDataType(\(S))V") { vm, a in if let s = vm.str(a[1]) { f(a[0]).types.append(s) }; return .void }
            d.noop("addDataAuthority(\(S)\(S))V", "addDataPath(\(S)I)V", "addDataSchemeSpecificPart(\(S)I)V")
            d.m("setPriority(I)V") { _, a in f(a[0]).priority = a[1].int; return .void }
            d.m("getPriority()I") { _, a in .i(f(a[0]).priority) }
            d.m("describeContents()I") { _, _ in .i(0) }
        }
    }

    // MARK: BroadcastReceiver, registerReceiver / sendBroadcast (in-process)

    final class Registration { let receiver: JObject; let filter: FilterPeer; init(_ r: JObject, _ f: FilterPeer) { receiver = r; filter = f } }

    private static func receivers(_ fw: Framework) {
        fw.define(RECEIVER, "Ljava/lang/Object;") { d in
            d.fields = [("resultCode", "I"), ("resultData", S)]
            d.noop("<init>()V", "abortBroadcast()V", "clearAbortBroadcast()V", "setOrderedHint(Z)V", "setDebugUnregister(Z)V")
            d.abstract("onReceive(Landroid/content/Context;\(INTENT))V")
            d.m("goAsync()Landroid/content/BroadcastReceiver$PendingResult;") { vm, _ in
                .ref(try vm.new("Landroid/content/BroadcastReceiver$PendingResult;"))
            }
            d.m("isOrderedBroadcast()Z") { _, _ in .z(false) }
            d.m("isInitialStickyBroadcast()Z") { _, _ in .z(false) }
            d.m("getAbortBroadcast()Z") { _, _ in .z(false) }
            d.m("getResultCode()I") { _, a in .i(a[0].obj!.int("resultCode")) }
            d.m("setResultCode(I)V") { _, a in a[0].obj!.setInt("resultCode", a[1].int); return .void }
            d.m("getResultData()\(S)") { _, a in .ref(a[0].obj!.ref("resultData")) }
            d.m("setResultData(\(S))V") { _, a in a[0].obj!.setRef("resultData", a[1].obj); return .void }
            d.m("getResultExtras(Z)Landroid/os/Bundle;") { vm, a in a[1].bool ? .ref(try AndroidUtil.newBundle(vm)) : .null }
        }
        fw.define("Landroid/content/BroadcastReceiver$PendingResult;", "Ljava/lang/Object;") { d in
            d.noop("finish()V", "setResultCode(I)V", "setResultData(\(S))V", "abortBroadcast()V")
        }

        guard let ctx = fw.definition(CTX) else { return }
        let register: NativeFn = { vm, a in
            guard let host = vm.host else { return .null }
            let filter = (a[2].obj?.peer as? FilterPeer) ?? FilterPeer()
            if let r = a[1].obj { host.receivers.append(Registration(r, filter)) }
            // sticky broadcasts an app reads this way: the battery state
            if filter.actions.contains("android.intent.action.BATTERY_CHANGED") { return .ref(try batteryIntent(vm)) }
            return .null
        }
        for sig in ["(\(RECEIVER)\(FILTER))", "(\(RECEIVER)\(FILTER)I)", "(\(RECEIVER)\(FILTER)\(S)Landroid/os/Handler;)",
                    "(\(RECEIVER)\(FILTER)\(S)Landroid/os/Handler;I)"] {
            ctx.m("registerReceiver\(sig)\(INTENT)", register)
        }
        ctx.m("unregisterReceiver(\(RECEIVER))V") { vm, a in
            guard let host = vm.host else { return .void }
            let before = host.receivers.count
            host.receivers.removeAll { $0.receiver === a[1].obj }
            if before == host.receivers.count { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "Receiver not registered") }
            return .void
        }
        let send: NativeFn = { vm, a in try sendBroadcast(vm, a[1]); return .void }
        for sig in ["(\(INTENT))V", "(\(INTENT)\(S))V", "(\(INTENT)\(S)Landroid/os/Bundle;)V", "(\(INTENT)Landroid/os/UserHandle;)V"] {
            ctx.m("sendBroadcast\(sig)", send)
            ctx.m("sendOrderedBroadcast\(sig)", send)
        }
        ctx.m("startActivity(\(INTENT))V") { vm, a in try startFromIntent(vm, a[1]); return .void }
        ctx.m("startActivity(\(INTENT)Landroid/os/Bundle;)V") { vm, a in try startFromIntent(vm, a[1]); return .void }
    }

    /// Delivers a broadcast to the matching registered receivers after the sender's callback, as Android's main thread does.
    static func sendBroadcast(_ vm: VM, _ v: Value) throws {
        guard let p = intentPeer(v), let intent = v.obj, let host = vm.host else { return }
        let targets = host.receivers.filter { r in p.action.map { r.filter.actions.contains($0) } ?? false }
        guard !targets.isEmpty else { return }
        DispatchQueue.main.async {
            host.dispatch("broadcast \(p.action ?? "")") { vm in
                for r in targets where host.receivers.contains(where: { $0 === r }) {
                    try vm.callVirtual(r.receiver, "onReceive", "(Landroid/content/Context;\(INTENT))V", [.ref(host.application), .ref(intent)])
                }
            }
        }
    }

    static func batteryIntent(_ vm: VM) throws -> JObject {
        let i = try newIntent(vm, action: "android.intent.action.BATTERY_CHANGED")
        let p = i.peer as! IntentPeer
        let level: Int32 = 100   // UIDevice.batteryLevel needs batteryMonitoringEnabled on the main thread; a full battery
        p.extras.put("level", .i(level), "I"); p.extras.put("scale", .i(100), "I")
        p.extras.put("status", .i(5), "I"); p.extras.put("plugged", .i(0), "I"); p.extras.put("present", .z(true), "Z")
        p.extras.put("health", .i(2), "I"); p.extras.put("temperature", .i(250), "I"); p.extras.put("voltage", .i(4200), "I")
        return i
    }
}
