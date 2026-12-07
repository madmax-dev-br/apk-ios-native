import Foundation

/// The platform's own (deprecated) android.app.Fragment and FragmentManager, which framework.dex does not ship.
/// Apps still touch them through androidx: Lifecycle's ReportFragment is added to every ComponentActivity. Fragments
/// here are kept by tag and attached to their activity; androidx fragments, which apps actually use, run their own code.
enum PlatformFragments {
    static let F = "Landroid/app/Fragment;", FM = "Landroid/app/FragmentManager;", FT = "Landroid/app/FragmentTransaction;",
               A = "Landroid/app/Activity;", CTX = "Landroid/content/Context;", B = "Landroid/os/Bundle;", S = "Ljava/lang/String;",
               V = "Landroid/view/View;", O = "Ljava/lang/Object;"

    final class FragmentPeer { var activity: JObject?; var tag: String?; var id: Int32 = 0; var arguments: JObject?; var added = false; var hidden = false }
    final class ManagerPeer { var activity: JObject?; var fragments: [JObject] = [] }
    final class TransactionPeer { var manager: JObject?; var ops: [(add: Bool, fragment: JObject, tag: String?, id: Int32)] = [] }

    static func fragment(_ v: Value) -> FragmentPeer? { v.obj?.peer as? FragmentPeer }

    static func register(_ fw: Framework) {
        fw.define(F, O, interfaces: ["Landroid/content/ComponentCallbacks2;", "Landroid/view/View$OnCreateContextMenuListener;"]) { d in
            d.peer = { FragmentPeer() }
            d.noop("<init>()V", "onAttach(\(CTX))V", "onAttach(\(A))V", "onCreate(\(B))V", "onActivityCreated(\(B))V",
                   "onViewCreated(\(V)\(B))V", "onViewStateRestored(\(B))V", "onStart()V", "onResume()V", "onPause()V", "onStop()V",
                   "onDestroyView()V", "onDestroy()V", "onDetach()V", "onSaveInstanceState(\(B))V", "onHiddenChanged(Z)V",
                   "onLowMemory()V", "onTrimMemory(I)V", "onConfigurationChanged(Landroid/content/res/Configuration;)V",
                   "setRetainInstance(Z)V", "setHasOptionsMenu(Z)V", "setMenuVisibility(Z)V", "setUserVisibleHint(Z)V")
            d.m("onCreateView(Landroid/view/LayoutInflater;Landroid/view/ViewGroup;\(B))\(V)") { _, _ in .null }
            d.m("getView()\(V)") { _, _ in .null }
            d.m("getActivity()\(A)") { _, a in .ref(fragment(a[0])?.activity) }
            d.m("getContext()\(CTX)") { _, a in .ref(fragment(a[0])?.activity) }
            d.m("getHost()\(O)") { _, a in .ref(fragment(a[0])?.activity) }
            d.m("getTag()\(S)") { vm, a in fragment(a[0])?.tag.map { vm.jstr($0) } ?? .null }
            d.m("getId()I") { _, a in .i(fragment(a[0])?.id ?? 0) }
            d.m("getArguments()\(B)") { _, a in .ref(fragment(a[0])?.arguments) }
            d.m("setArguments(\(B))V") { _, a in fragment(a[0])?.arguments = a[1].obj; return .void }
            d.m("isAdded()Z") { _, a in .z(fragment(a[0])?.added ?? false) }
            d.m("isHidden()Z") { _, a in .z(fragment(a[0])?.hidden ?? false) }
            d.m("isVisible()Z") { _, a in .z(fragment(a[0]).map { $0.added && !$0.hidden } ?? false) }
            for sig in ["isResumed()Z", "isRemoving()Z", "isDetached()Z", "isInLayout()Z", "getRetainInstance()Z", "isStateSaved()Z"] {
                d.m(sig) { _, _ in .z(false) }
            }
            d.m("getResources()Landroid/content/res/Resources;") { vm, a in
                guard let act = fragment(a[0])?.activity else { throw try vm.javaException("Ljava/lang/IllegalStateException;", "Fragment not attached") }
                return try vm.callVirtual(act, "getResources", "()Landroid/content/res/Resources;")
            }
            d.m("getString(I)\(S)") { vm, a in
                guard let act = fragment(a[0])?.activity else { return .null }
                return try vm.callVirtual(act, "getString", "(I)\(S)", [a[1]])
            }
        }
        fw.define(FM, O) { d in
            d.peer = { ManagerPeer() }
            func mgr(_ v: Value) -> ManagerPeer? { v.obj?.peer as? ManagerPeer }
            d.m("findFragmentByTag(\(S))\(F)") { vm, a in
                let tag = vm.str(a[1])
                return .ref(mgr(a[0])?.fragments.first { fragment(.ref($0))?.tag == tag })
            }
            d.m("findFragmentById(I)\(F)") { _, a in .ref(mgr(a[0])?.fragments.first { fragment(.ref($0))?.id == a[1].int }) }
            d.m("beginTransaction()\(FT)") { vm, a in
                let t = try vm.new(FT); (t.peer as? TransactionPeer)?.manager = a[0].obj; return .ref(t)
            }
            d.m("executePendingTransactions()Z") { _, _ in .z(false) }
            d.m("isDestroyed()Z") { _, _ in .z(false) }
            d.m("isStateSaved()Z") { _, _ in .z(false) }
            d.m("getBackStackEntryCount()I") { _, _ in .i(0) }
            d.m("popBackStackImmediate()Z") { _, _ in .z(false) }
            d.noop("popBackStack()V", "addOnBackStackChangedListener(Landroid/app/FragmentManager$OnBackStackChangedListener;)V",
                   "removeOnBackStackChangedListener(Landroid/app/FragmentManager$OnBackStackChangedListener;)V")
        }
        fw.define(FT, O) { d in
            d.peer = { TransactionPeer() }
            func tx(_ v: Value) -> TransactionPeer? { v.obj?.peer as? TransactionPeer }
            d.m("add(\(F)\(S))\(FT)") { vm, a in
                if let f = a[1].obj { tx(a[0])?.ops.append((true, f, vm.str(a[2]), 0)) }; return a[0]
            }
            d.m("add(I\(F))\(FT)") { _, a in if let f = a[2].obj { tx(a[0])?.ops.append((true, f, nil, a[1].int)) }; return a[0] }
            d.m("add(I\(F)\(S))\(FT)") { vm, a in
                if let f = a[2].obj { tx(a[0])?.ops.append((true, f, vm.str(a[3]), a[1].int)) }; return a[0]
            }
            d.m("replace(I\(F))\(FT)") { _, a in if let f = a[2].obj { tx(a[0])?.ops.append((true, f, nil, a[1].int)) }; return a[0] }
            d.m("replace(I\(F)\(S))\(FT)") { vm, a in
                if let f = a[2].obj { tx(a[0])?.ops.append((true, f, vm.str(a[3]), a[1].int)) }; return a[0]
            }
            d.m("remove(\(F))\(FT)") { _, a in if let f = a[1].obj { tx(a[0])?.ops.append((false, f, nil, 0)) }; return a[0] }
            for sig in ["addToBackStack(\(S))\(FT)", "setTransition(I)\(FT)", "setReorderingAllowed(Z)\(FT)",
                        "show(\(F))\(FT)", "hide(\(F))\(FT)", "attach(\(F))\(FT)", "detach(\(F))\(FT)"] {
                d.m(sig) { _, a in a[0] }
            }
            func commit(_ vm: VM, _ a: [Value]) throws -> Value {
                guard let t = tx(a[0]), let mo = t.manager, let m = mo.peer as? ManagerPeer else { return .i(-1) }
                for op in t.ops {
                    guard let p = fragment(.ref(op.fragment)) else { continue }
                    if op.add {
                        p.activity = m.activity; p.tag = op.tag ?? p.tag; p.id = op.id; p.added = true
                        m.fragments.append(op.fragment)
                        if let act = m.activity {
                            _ = try vm.callVirtual(op.fragment, "onAttach", "(\(CTX))V", [.ref(act)])
                            _ = try vm.callVirtual(op.fragment, "onCreate", "(\(B))V", [.null])
                        }
                    } else {
                        m.fragments.removeAll { $0 === op.fragment }; p.added = false
                    }
                }
                t.ops = []
                return .i(-1)
            }
            d.m("commit()I") { vm, a in try commit(vm, a) }
            d.m("commitAllowingStateLoss()I") { vm, a in try commit(vm, a) }
            d.m("commitNow()V") { vm, a in _ = try commit(vm, a); return .void }
            d.m("commitNowAllowingStateLoss()V") { vm, a in _ = try commit(vm, a); return .void }
        }
        fw.definition(A)?.m("getFragmentManager()\(FM)") { vm, a in
            let key = "fragmentManager:\(ObjectIdentifier(a[0].obj!).hashValue)"
            if let m = vm.singletons[key] { return .ref(m) }
            let m = try vm.new(FM); (m.peer as? ManagerPeer)?.activity = a[0].obj; vm.singletons[key] = m
            return .ref(m)
        }
    }
}

/// android.app.PendingIntent (not in framework.dex): a token for an intent this process sends later itself.
enum PendingIntents {
    static let PI = "Landroid/app/PendingIntent;", I = "Landroid/content/Intent;", CTX = "Landroid/content/Context;"
    static let FLAG_NO_CREATE: Int32 = 0x2000_0000, FLAG_CANCEL_CURRENT: Int32 = 0x1000_0000, FLAG_IMMUTABLE: Int32 = 0x0400_0000

    final class Peer { var kind = ""; var code: Int32 = 0; var intent: JObject?; var flags: Int32 = 0; var key = "" }
    private static var live: [String: JObject] = [:]

    static func register(_ fw: Framework) {
        fw.define(PI, "Ljava/lang/Object;", interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.peer = { Peer() }
            func p(_ v: Value) -> Peer? { v.obj?.peer as? Peer }
            func make(_ vm: VM, _ kind: String, _ code: Int32, _ intent: JObject?, _ flags: Int32) throws -> Value {
                let target = try intent.map { try vm.callVirtual($0, "filterHashCode", "()I").int } ?? 0
                let key = "\(kind)/\(code)/\(target)"
                if flags & FLAG_CANCEL_CURRENT != 0 { live[key] = nil }
                if let o = live[key] {
                    if flags & 0x0800_0000 != 0, let i = intent { p(.ref(o))?.intent = i }   // FLAG_UPDATE_CURRENT
                    return .ref(o)
                }
                if flags & FLAG_NO_CREATE != 0 { return .null }
                let o = try vm.new(PI)
                let x = o.peer as! Peer
                x.kind = kind; x.code = code; x.intent = intent; x.flags = flags; x.key = key
                live[key] = o
                return .ref(o)
            }
            for kind in ["Activity", "Broadcast", "Service", "ForegroundService"] {
                d.s("get\(kind)(\(CTX)I\(I)I)\(PI)") { vm, a in try make(vm, kind, a[1].int, a[2].obj, a[3].int) }
            }
            d.s("getActivity(\(CTX)I\(I)ILandroid/os/Bundle;)\(PI)") { vm, a in try make(vm, "Activity", a[1].int, a[2].obj, a[3].int) }
            d.s("getActivities(\(CTX)I[\(I)I)\(PI)") { vm, a in
                try make(vm, "Activity", a[1].int, (a[2].obj as? JArray)?.refs.last ?? nil, a[3].int)
            }
            d.s("getActivities(\(CTX)I[\(I)ILandroid/os/Bundle;)\(PI)") { vm, a in
                try make(vm, "Activity", a[1].int, (a[2].obj as? JArray)?.refs.last ?? nil, a[3].int)
            }
            d.m("cancel()V") { _, a in if let k = p(a[0])?.key { live[k] = nil }; return .void }
            d.m("getCreatorPackage()Ljava/lang/String;") { vm, _ in vm.jstr(vm.apk.packageName) }
            d.m("getTargetPackage()Ljava/lang/String;") { vm, _ in vm.jstr(vm.apk.packageName) }
            d.m("getCreatorUid()I") { _, _ in .i(10_000) }
            d.m("isImmutable()Z") { _, a in .z((p(a[0])?.flags ?? 0) & FLAG_IMMUTABLE != 0) }
            d.m("isActivity()Z") { _, a in .z(p(a[0])?.kind == "Activity") }
            d.m("isBroadcast()Z") { _, a in .z(p(a[0])?.kind == "Broadcast") }
            d.m("isService()Z") { _, a in .z(p(a[0])?.kind == "Service") }
            d.m("isForegroundService()Z") { _, a in .z(p(a[0])?.kind == "ForegroundService") }
            d.m("getIntent()\(I)") { _, a in .ref(p(a[0])?.intent) }
            d.m("describeContents()I") { _, _ in .i(0) }
            d.noop("writeToParcel(Landroid/os/Parcel;I)V")
            func send(_ vm: VM, _ a: [Value]) throws -> Value {
                guard let x = p(a[0]), let i = x.intent, let ctx = vm.host?.application else { return .void }
                switch x.kind {
                case "Activity": try vm.callVirtual(ctx, "startActivity", "(\(I))V", [.ref(i)])
                case "Broadcast": try vm.callVirtual(ctx, "sendBroadcast", "(\(I))V", [.ref(i)])
                default: _ = try vm.callVirtual(ctx, "startService", "(\(I))Landroid/content/ComponentName;", [.ref(i)])
                }
                return .void
            }
            d.m("send()V") { vm, a in try send(vm, a) }
            d.m("send(I)V") { vm, a in try send(vm, a) }
            d.m("send(\(CTX)I\(I))V") { vm, a in try send(vm, a) }
        }
    }
}
