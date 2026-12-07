import Foundation

/// Context.getSharedPreferences: one store per name, kept in memory and written to
/// <data>/shared_prefs/<name>.plist on apply()/commit(), like SharedPreferencesImpl's XML file. Listeners hear about
/// changed keys on the main thread after the change, as on Android.
enum SharedPrefs {
    static let SP = "Landroid/content/SharedPreferences;", ED = "Landroid/content/SharedPreferences$Editor;",
               LISTENER = "Landroid/content/SharedPreferences$OnSharedPreferenceChangeListener;",
               IMPL = "Landroid/app/SharedPreferencesImpl;", EDIMPL = "Landroid/app/SharedPreferencesImpl$EditorImpl;"
    static let S = "Ljava/lang/String;", SET = "Ljava/util/Set;"

    /// A typed value: "S" string, "I", "J", "F", "Z", "set" (Set<String>).
    enum Entry: Equatable { case s(String), i(Int32), j(Int64), f(Float), z(Bool), set([String]) }

    final class Store {
        let name: String, file: String
        var values: [String: Entry] = [:]
        var listeners: [JObject] = []
        init(name: String, file: String) {
            self.name = name; self.file = file
            if let d = NSDictionary(contentsOfFile: file) as? [String: [String: Any]] {
                for (k, e) in d {
                    switch e["t"] as? String {
                    case "S": if let v = e["v"] as? String { values[k] = .s(v) }
                    case "I": if let v = e["v"] as? Int { values[k] = .i(Int32(truncatingIfNeeded: v)) }
                    case "J": if let v = e["v"] as? Int64 { values[k] = .j(v) }
                    case "F": if let v = e["v"] as? Double { values[k] = .f(Float(v)) }
                    case "Z": if let v = e["v"] as? Bool { values[k] = .z(v) }
                    case "set": if let v = e["v"] as? [String] { values[k] = .set(v) }
                    default: break
                    }
                }
            }
        }
        func save() {
            var d: [String: [String: Any]] = [:]
            for (k, v) in values {
                switch v {
                case .s(let x): d[k] = ["t": "S", "v": x]
                case .i(let x): d[k] = ["t": "I", "v": Int(x)]
                case .j(let x): d[k] = ["t": "J", "v": x]
                case .f(let x): d[k] = ["t": "F", "v": Double(x)]
                case .z(let x): d[k] = ["t": "Z", "v": x]
                case .set(let x): d[k] = ["t": "set", "v": x]
                }
            }
            (d as NSDictionary).write(toFile: file, atomically: true)
        }
    }
    final class Edit {
        let store: Store
        var changes: [String: Entry?] = [:]
        var clear = false
        init(_ s: Store) { store = s }
    }

    static func store(_ vm: VM, _ name: String) throws -> JObject {
        let key = "prefs:" + name
        if let o = vm.singletons[key] { return o }
        let dir = AndroidFramework.dataDir(vm, "shared_prefs")
        let o = try vm.new(IMPL)
        o.peer = Store(name: name, file: dir + "/" + name + ".plist")
        vm.singletons[key] = o
        return o
    }

    static func javaSet(_ vm: VM, _ items: [String]) throws -> JObject { try AndroidUtil.hashSet(vm, items.map { vm.string($0) }) }
    static func strings(_ vm: VM, _ set: JObject?) throws -> [String] {
        guard let set else { return [] }
        guard let arr = try vm.callVirtual(set, "toArray", "()[Ljava/lang/Object;").obj as? JArray else { return [] }
        return try arr.refs.compactMap { o in try o.map { try vm.toJavaString($0) } }
    }

    static func register(_ fw: Framework) {
        fw.interface(LISTENER, "onSharedPreferenceChanged(\(SP)\(S))V")
        fw.interface(SP, "getString(\(S)\(S))\(S)", "getInt(\(S)I)I", "getLong(\(S)J)J", "getFloat(\(S)F)F", "getBoolean(\(S)Z)Z",
                     "getStringSet(\(S)\(SET))\(SET)", "contains(\(S))Z", "getAll()Ljava/util/Map;", "edit()\(ED)",
                     "registerOnSharedPreferenceChangeListener(\(LISTENER))V", "unregisterOnSharedPreferenceChangeListener(\(LISTENER))V")
        fw.interface(ED, "putString(\(S)\(S))\(ED)", "putInt(\(S)I)\(ED)", "putLong(\(S)J)\(ED)", "putFloat(\(S)F)\(ED)",
                     "putBoolean(\(S)Z)\(ED)", "putStringSet(\(S)\(SET))\(ED)", "remove(\(S))\(ED)", "clear()\(ED)", "commit()Z", "apply()V")
        fw.define(IMPL, "Ljava/lang/Object;", interfaces: [SP]) { d in
            func st(_ v: Value) -> Store { v.obj!.peer as! Store }
            func get(_ vm: VM, _ a: [Value]) -> Entry? { st(a[0]).values[vm.str(a[1]) ?? ""] }
            d.m("getString(\(S)\(S))\(S)") { vm, a in if case .s(let x)? = get(vm, a) { return vm.jstr(x) }; return a[2] }
            d.m("getInt(\(S)I)I") { vm, a in if case .i(let x)? = get(vm, a) { return .i(x) }; return a[2] }
            d.m("getLong(\(S)J)J") { vm, a in if case .j(let x)? = get(vm, a) { return .j(x) }; return a[2] }
            d.m("getFloat(\(S)F)F") { vm, a in if case .f(let x)? = get(vm, a) { return .f(x) }; return a[2] }
            d.m("getBoolean(\(S)Z)Z") { vm, a in if case .z(let x)? = get(vm, a) { return .z(x) }; return a[2] }
            d.m("getStringSet(\(S)\(SET))\(SET)") { vm, a in if case .set(let x)? = get(vm, a) { return .ref(try javaSet(vm, x)) }; return a[2] }
            d.m("contains(\(S))Z") { vm, a in .z(get(vm, a) != nil) }
            d.m("getAll()Ljava/util/Map;") { vm, a in
                let m = try vm.new("Ljava/util/HashMap;"); try vm.callVirtual(m, "<init>", "()V")
                for (k, v) in st(a[0]).values {
                    let boxed: JObject?
                    switch v {
                    case .s(let x): boxed = vm.string(x)
                    case .i(let x): boxed = try Reflection.box(vm, .i(x), "I")
                    case .j(let x): boxed = try Reflection.box(vm, .j(x), "J")
                    case .f(let x): boxed = try Reflection.box(vm, .f(x), "F")
                    case .z(let x): boxed = try Reflection.box(vm, .z(x), "Z")
                    case .set(let x): boxed = try javaSet(vm, x)
                    }
                    try vm.callVirtual(m, "put", "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;", [.ref(vm.string(k)), .ref(boxed)])
                }
                return .ref(m)
            }
            d.m("edit()\(ED)") { vm, a in let e = try vm.new(EDIMPL); e.peer = Edit(st(a[0])); return .ref(e) }
            d.m("registerOnSharedPreferenceChangeListener(\(LISTENER))V") { _, a in
                if let l = a[1].obj, !st(a[0]).listeners.contains(where: { $0 === l }) { st(a[0]).listeners.append(l) }
                return .void
            }
            d.m("unregisterOnSharedPreferenceChangeListener(\(LISTENER))V") { _, a in
                st(a[0]).listeners.removeAll { $0 === a[1].obj }; return .void
            }
        }
        fw.define(EDIMPL, "Ljava/lang/Object;", interfaces: [ED]) { d in
            func ed(_ v: Value) -> Edit { v.obj!.peer as! Edit }
            func put(_ vm: VM, _ a: [Value], _ e: Entry?) -> Value { ed(a[0]).changes[vm.str(a[1]) ?? ""] = .some(e); return a[0] }
            d.m("putString(\(S)\(S))\(ED)") { vm, a in put(vm, a, vm.str(a[2]).map { .s($0) }) }
            d.m("putInt(\(S)I)\(ED)") { vm, a in put(vm, a, .i(a[2].int)) }
            d.m("putLong(\(S)J)\(ED)") { vm, a in put(vm, a, .j(a[2].long)) }
            d.m("putFloat(\(S)F)\(ED)") { vm, a in put(vm, a, .f(a[2].float)) }
            d.m("putBoolean(\(S)Z)\(ED)") { vm, a in put(vm, a, .z(a[2].bool)) }
            d.m("putStringSet(\(S)\(SET))\(ED)") { vm, a in put(vm, a, a[2].obj == nil ? nil : .set(try strings(vm, a[2].obj))) }
            d.m("remove(\(S))\(ED)") { vm, a in put(vm, a, nil) }
            d.m("clear()\(ED)") { _, a in ed(a[0]).clear = true; return a[0] }
            let commit: NativeFn = { vm, a in
                let e = ed(a[0]), s = e.store
                var changed: [String] = []
                if e.clear { changed += s.values.keys; s.values.removeAll() }
                for (k, v) in e.changes {
                    if s.values[k] != v { changed.append(k) }
                    if let v { s.values[k] = v } else { s.values.removeValue(forKey: k) }
                }
                e.changes.removeAll(); e.clear = false
                s.save()
                if !changed.isEmpty, !s.listeners.isEmpty, let host = vm.host, let prefs = vm.singletons["prefs:" + s.name] {
                    let listeners = s.listeners
                    DispatchQueue.main.async {
                        host.dispatch("SharedPreferences") { vm in
                            for k in changed { for l in listeners {
                                try vm.callVirtual(l, "onSharedPreferenceChanged", "(\(SP)\(S))V", [.ref(prefs), vm.jstr(k)])
                            } }
                        }
                    }
                }
                return .z(true)
            }
            d.m("commit()Z", commit)
            d.m("apply()V") { vm, a in _ = try commit(vm, a); return .void }
        }

        guard let ctx = fw.definition(AndroidFramework.CTX) else { return }
        ctx.m("getSharedPreferences(\(S)I)\(SP)") { vm, a in .ref(try store(vm, vm.str(a[1]) ?? "null")) }
        if let act = fw.definition("Landroid/app/Activity;") {   // Activity.getPreferences: the store named after the activity class
            act.m("getPreferences(I)\(SP)") { vm, a in
                let n = (a[0].obj?.cls.javaName ?? "activity").split(separator: ".").last.map(String.init) ?? "activity"
                return .ref(try store(vm, n))
            }
        }
        ctx.m("deleteSharedPreferences(\(S))Z") { vm, a in
            let n = vm.str(a[1]) ?? ""
            vm.singletons["prefs:" + n] = nil
            return .z((try? FileManager.default.removeItem(atPath: AndroidFramework.dataDir(vm, "shared_prefs") + "/" + n + ".plist")) != nil)
        }
        ctx.m("moveSharedPreferencesFrom(Landroid/content/Context;\(S))Z") { _, _ in .z(true) }
        fw.define("Landroid/preference/PreferenceManager;", "Ljava/lang/Object;") { d in
            d.s("getDefaultSharedPreferences(Landroid/content/Context;)\(SP)") { vm, _ in
                .ref(try store(vm, vm.apk.packageName + "_preferences"))
            }
            d.s("getDefaultSharedPreferencesName(Landroid/content/Context;)\(S)") { vm, _ in vm.jstr(vm.apk.packageName + "_preferences") }
        }
    }
}
