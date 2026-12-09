import Foundation

/// The package manager as an app sees it on a phone where it is the only installed package (plus the platform):
/// PackageInfo / ApplicationInfo / component infos built from the APK's manifest, meta-data as a Bundle, every other
/// package NameNotFoundException. Like apk-web's app-services-host PackageManager, without the Play Services fakes.
enum AndroidPackages {
    /// The app's one uid (Process.myUid, Binder.getCallingUid, ApplicationInfo.uid, RunningAppProcessInfo.uid all agree, as on Android).
    static let appUid: Int32 = 10_000 + Int32(truncatingIfNeeded: getuid() % 10_000)
    static let PM = "Landroid/content/pm/PackageManager;", PI = "Landroid/content/pm/PackageInfo;",
               AI = "Landroid/content/pm/ApplicationInfo;", ITEM = "Landroid/content/pm/PackageItemInfo;",
               COMP = "Landroid/content/pm/ComponentInfo;", ACT = "Landroid/content/pm/ActivityInfo;",
               SVC = "Landroid/content/pm/ServiceInfo;", PROV = "Landroid/content/pm/ProviderInfo;",
               RES = "Landroid/content/pm/ResolveInfo;", SIG = "Landroid/content/pm/Signature;",
               SIGNING = "Landroid/content/pm/SigningInfo;", NNF = "Landroid/content/pm/PackageManager$NameNotFoundException;"
    static let S = "Ljava/lang/String;", CS = "Ljava/lang/CharSequence;", CN = "Landroid/content/ComponentName;"

    static func register(_ fw: Framework) {
        // PackageManager.*InfoFlags (API 33): a long wrapped in an object
        for f in ["PackageInfoFlags", "ApplicationInfoFlags", "ComponentInfoFlags", "ResolveInfoFlags"] {
            let n = "Landroid/content/pm/PackageManager$\(f);"
            fw.define(n, "Ljava/lang/Object;") { d in
                d.fields = [("value", "J")]
                d.s("of(J)\(n)") { vm, a in let o = try vm.new(n); o.setLong("value", a[0].long); return .ref(o) }
                d.m("getValue()J") { _, a in
                    guard let o = a[0].obj, let fd = o.cls.instanceField("value") else { return .j(0) }
                    return .j(o.prims[fd.slot])
                }
            }
        }
        // android.content.ContentProvider: the app's providers are created at startup (AndroidHost.installProviders);
        // attachInfo keeps the context and runs onCreate, as ActivityThread.installProvider does.
        let CP = "Landroid/content/ContentProvider;"
        final class ProviderState: PropBag { var props: [String: Value] = [:] }
        fw.define(CP, "Ljava/lang/Object;", interfaces: ["Landroid/content/ComponentCallbacks2;"]) { d in
            d.peer = { ProviderState() }
            func st(_ v: Value) -> ProviderState? { v.obj?.peer as? ProviderState }
            d.m("<init>()V") { _, _ in .void }
            d.m("attachInfo(Landroid/content/Context;\(PROV))V") { vm, a in
                guard let o = a[0].obj, st(a[0])?.props["context"] == nil else { return .void }
                st(a[0])?.props["context"] = a[1]
                st(a[0])?.props["info"] = a[2]
                _ = try vm.callVirtual(o, "onCreate", "()Z")
                return .void
            }
            d.m("onCreate()Z") { _, _ in .z(true) }
            d.m("getContext()Landroid/content/Context;") { _, a in st(a[0])?.props["context"] ?? .null }
            d.m("requireContext()Landroid/content/Context;") { vm, a in
                guard let c = st(a[0])?.props["context"], c.obj != nil else { throw try vm.javaException("Ljava/lang/IllegalStateException;", "Cannot find context from the provider.") }
                return c
            }
            d.m("getCallingPackage()Ljava/lang/String;") { vm, _ in vm.jstr(vm.apk.packageName) }
            d.m("getType(Landroid/net/Uri;)Ljava/lang/String;") { _, _ in .null }
            d.noop("onConfigurationChanged(Landroid/content/res/Configuration;)V", "onLowMemory()V", "onTrimMemory(I)V", "shutdown()V")
        }
        AndroidViewExtras.lenientClasses.insert(CP)
        fw.define("Landroid/util/AndroidException;", "Ljava/lang/Exception;")
        fw.define("Landroid/util/AndroidRuntimeException;", "Ljava/lang/RuntimeException;")
        fw.define(NNF, "Landroid/util/AndroidException;")

        fw.define(ITEM, "Ljava/lang/Object;") { d in
            d.fields = [("name", S), ("packageName", S), ("labelRes", "I"), ("nonLocalizedLabel", CS), ("icon", "I"),
                        ("banner", "I"), ("logo", "I"), ("metaData", "Landroid/os/Bundle;")]
            d.noop("<init>()V")
            d.m("loadLabel(\(PM))\(CS)") { vm, a in
                let o = a[0].obj!
                if let l = o.ref("nonLocalizedLabel") { return .ref(l) }
                let res = Int32(truncatingIfNeeded: o.prims[o.cls.instanceField("labelRes")!.slot])
                if res != 0, let s = vm.apk.resources.string(UInt32(bitPattern: res)) { return vm.jstr(s) }
                return .ref(o.ref("name") ?? o.ref("packageName"))
            }
            d.m("loadIcon(\(PM))Landroid/graphics/drawable/Drawable;") { _, _ in .null }
            d.m("loadUnbadgedIcon(\(PM))Landroid/graphics/drawable/Drawable;") { _, _ in .null }
            d.m("loadXmlMetaData(\(PM)\(S))Landroid/content/res/XmlResourceParser;") { vm, a in
                // the meta-data entry's resource (a Bundle int), opened as a parser
                guard let md = a[0].obj?.ref("metaData"), let key = a[2].obj else { return .null }
                let id = try vm.callVirtual(md, "getInt", "(\(S)I)I", [.ref(key), .i(0)]).int
                guard id != 0 else { return .null }
                return (try XmlParserBridge.open(vm, id: UInt32(bitPattern: id))).map { .ref($0) } ?? .null
            }
        }
        fw.define(AI, ITEM, interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.fields = [("taskAffinity", S), ("permission", S), ("processName", S), ("className", S), ("theme", "I"), ("flags", "I"),
                        ("uiOptions", "I"), ("sourceDir", S), ("publicSourceDir", S), ("splitSourceDirs", "[Ljava/lang/String;"),
                        ("splitNames", "[Ljava/lang/String;"), ("nativeLibraryDir", S), ("dataDir", S),
                        ("deviceProtectedDataDir", S), ("uid", "I"), ("minSdkVersion", "I"), ("targetSdkVersion", "I"),
                        ("compileSdkVersion", "I"), ("enabled", "Z"), ("category", "I"), ("appComponentFactory", S),
                        ("descriptionRes", "I"), ("manageSpaceActivityName", S), ("backupAgentName", S),
                        ("sharedLibraryFiles", "[Ljava/lang/String;"), ("networkSecurityConfigRes", "I")]
            d.noop("<init>()V")
            d.m("isProfileableByShell()Z") { _, _ in .z(false) }
            d.m("isResourceOverlay()Z") { _, _ in .z(false) }
            d.m("areAttributionsUserVisible()Z") { _, _ in .z(false) }
            d.m("getCategoryTitle(Landroid/content/Context;I)\(CS)") { _, _ in .null }
        }
        fw.define(COMP, ITEM) { d in
            d.fields = [("applicationInfo", AI), ("processName", S), ("splitName", S), ("descriptionRes", "I"),
                        ("enabled", "Z"), ("exported", "Z"), ("directBootAware", "Z")]
            d.noop("<init>()V")
            d.m("isEnabled()Z") { _, _ in .z(true) }
        }
        fw.define(ACT, COMP, interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.fields = [("theme", "I"), ("launchMode", "I"), ("documentLaunchMode", "I"), ("permission", S), ("taskAffinity", S),
                        ("targetActivity", S), ("parentActivityName", S), ("flags", "I"), ("screenOrientation", "I"),
                        ("configChanges", "I"), ("softInputMode", "I"), ("uiOptions", "I"), ("maxRecents", "I"),
                        ("colorMode", "I"), ("resizeMode", "I")]
            d.noop("<init>()V")
            d.m("getThemeResource()I") { _, a in .i(Int32(truncatingIfNeeded: a[0].obj!.prims[a[0].obj!.cls.instanceField("theme")!.slot])) }
        }
        fw.define(SVC, COMP, interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.fields = [("permission", S), ("flags", "I"), ("foregroundServiceType", "I")]
            d.noop("<init>()V")
            d.m("getForegroundServiceType()I") { _, _ in .i(0) }
        }
        fw.define(PROV, COMP, interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.fields = [("authority", S), ("readPermission", S), ("writePermission", S), ("grantUriPermissions", "Z"),
                        ("multiprocess", "Z"), ("initOrder", "I"), ("flags", "I")]
            d.noop("<init>()V")
        }
        fw.define(RES, "Ljava/lang/Object;", interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.fields = [("activityInfo", ACT), ("serviceInfo", SVC), ("providerInfo", PROV), ("priority", "I"),
                        ("preferredOrder", "I"), ("match", "I"), ("isDefault", "Z"), ("labelRes", "I"),
                        ("nonLocalizedLabel", CS), ("icon", "I"), ("resolvePackageName", S)]
            d.noop("<init>()V")
            d.m("loadLabel(\(PM))\(CS)") { vm, a in
                let o = a[0].obj!
                guard let info = o.ref("activityInfo") ?? o.ref("serviceInfo") ?? o.ref("providerInfo") else { return .null }
                return try vm.callVirtual(info, "loadLabel", "(\(PM))\(CS)", [a[1]])
            }
            d.m("loadIcon(\(PM))Landroid/graphics/drawable/Drawable;") { _, _ in .null }
            d.m("getComponentInfo()\(COMP)") { _, a in
                let o = a[0].obj!; return .ref(o.ref("activityInfo") ?? o.ref("serviceInfo") ?? o.ref("providerInfo"))
            }
        }
        fw.define(PI, "Ljava/lang/Object;", interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.fields = [("packageName", S), ("versionName", S), ("versionCode", "I"), ("versionCodeMajor", "I"),
                        ("applicationInfo", AI), ("firstInstallTime", "J"), ("lastUpdateTime", "J"),
                        ("signatures", "[\(SIG)"), ("signingInfo", SIGNING), ("activities", "[\(ACT)"),
                        ("services", "[\(SVC)"), ("providers", "[\(PROV)"), ("receivers", "[\(ACT)"),
                        ("requestedPermissions", "[Ljava/lang/String;"), ("requestedPermissionsFlags", "[I"),
                        ("splitNames", "[Ljava/lang/String;"), ("sharedUserId", S), ("installLocation", "I")]
            d.noop("<init>()V")
            d.m("getLongVersionCode()J") { _, a in
                let o = a[0].obj!
                let lo = o.prims[o.cls.instanceField("versionCode")!.slot] & 0xffff_ffff
                let hi = o.prims[o.cls.instanceField("versionCodeMajor")!.slot]
                return .j(hi << 32 | lo)
            }
            d.m("setLongVersionCode(J)V") { _, a in
                a[0].obj!.setInt("versionCode", Int32(truncatingIfNeeded: a[1].long))
                a[0].obj!.setInt("versionCodeMajor", Int32(truncatingIfNeeded: a[1].long >> 32)); return .void
            }
        }
        // The APK's signing certificate is not checked here; apps that compare it see this fixed one.
        fw.define(SIG, "Ljava/lang/Object;", interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.peer = { Box([UInt8]()) }
            func bytes(_ v: Value) -> [UInt8] { (v.obj?.peer as? Box<[UInt8]>)?.value ?? [] }
            d.m("<init>([B)V") { _, a in a[0].obj!.peer = Box(AndroidUtil.bytes(a[1])); return .void }
            d.m("<init>(Ljava/lang/String;)V") { vm, a in
                let hex = Array((vm.str(a[1]) ?? "").utf8)
                var out: [UInt8] = []
                var i = 0
                while i + 1 < hex.count { out.append(UInt8(String(decoding: hex[i...i + 1], as: UTF8.self), radix: 16) ?? 0); i += 2 }
                a[0].obj!.peer = Box(out); return .void
            }
            d.m("toByteArray()[B") { vm, a in .ref(try AndroidUtil.byteArray(vm, bytes(a[0]))) }
            d.m("toCharsString()\(S)") { vm, a in vm.jstr(bytes(a[0]).map { String(format: "%02x", $0) }.joined()) }
            d.m("hashCode()I") { _, a in .i(bytes(a[0]).reduce(Int32(1)) { $0 &* 31 &+ Int32(Int8(bitPattern: $1)) }) }
            d.m("equals(Ljava/lang/Object;)Z") { _, a in .z(a[1].obj?.cls.name == SIG && bytes(a[0]) == bytes(a[1])) }
        }
        fw.define(SIGNING, "Ljava/lang/Object;", interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.fields = [("signers", "[\(SIG)")]
            d.noop("<init>()V")
            d.m("hasMultipleSigners()Z") { _, _ in .z(false) }
            d.m("hasPastSigningCertificates()Z") { _, _ in .z(false) }
            d.m("getApkContentsSigners()[\(SIG)") { _, a in .ref(a[0].obj!.ref("signers")) }
            d.m("getSigningCertificateHistory()[\(SIG)") { _, a in .ref(a[0].obj!.ref("signers")) }
        }

        fw.define(PM, "Ljava/lang/Object;") { d in
            d.noop("<init>()V", "setComponentEnabledSetting(\(CN)II)V", "setApplicationEnabledSetting(\(S)II)V")
            func flagsOf(_ v: Value) -> Int64 {
                if let o = v.obj { return o.prims.first ?? 0 }   // PackageInfoFlags / ApplicationInfoFlags hold a long
                return v.long
            }
            func ours(_ vm: VM, _ v: Value) throws -> Bool {
                let n = vm.str(v)
                if n == vm.apk.packageName { return true }
                throw try vm.javaException(NNF, n ?? "null")
            }
            let pkgInfo: NativeFn = { vm, a in try ours(vm, a[1]); return .ref(try packageInfo(vm, flags: flagsOf(a[2]))) }
            d.m("getPackageInfo(\(S)I)\(PI)", pkgInfo)
            d.m("getPackageInfo(\(S)Landroid/content/pm/PackageManager$PackageInfoFlags;)\(PI)", pkgInfo)
            let appInfo: NativeFn = { vm, a in try ours(vm, a[1]); return .ref(try applicationInfo(vm)) }
            d.m("getApplicationInfo(\(S)I)\(AI)", appInfo)
            d.m("getApplicationInfo(\(S)Landroid/content/pm/PackageManager$ApplicationInfoFlags;)\(AI)", appInfo)
            for (kind, cls, name) in [("activity", ACT, "getActivityInfo"), ("receiver", ACT, "getReceiverInfo"),
                                      ("service", SVC, "getServiceInfo"), ("provider", PROV, "getProviderInfo")] {
                let fn: NativeFn = { vm, a in
                    let cn = try vm.callVirtual(a[1].obj!, "getClassName", "()\(S)")
                    guard let n = vm.str(cn), let c = vm.apk.components.first(where: { $0.kind == kind && $0.name == n }) else {
                        throw try vm.javaException(NNF, vm.str(cn) ?? "null")
                    }
                    return .ref(try componentInfo(vm, c.kind, c.name, c.element))
                }
                d.m("\(name)(\(CN)I)\(cls)", fn)
                d.m("\(name)(\(CN)Landroid/content/pm/PackageManager$ComponentInfoFlags;)\(cls)", fn)
            }
            d.m("getInstallerPackageName(\(S))\(S)") { vm, _ in vm.jstr("com.android.vending") }
            d.m("hasSystemFeature(\(S))Z") { vm, a in .z(hasFeature(vm.str(a[1]) ?? "")) }
            d.m("hasSystemFeature(\(S)I)Z") { vm, a in .z(hasFeature(vm.str(a[1]) ?? "")) }
            d.m("getSystemAvailableFeatures()[Landroid/content/pm/FeatureInfo;") { vm, _ in
                .ref(try vm.newArray("[Landroid/content/pm/FeatureInfo;", 0))
            }
            for (name, sig) in [("queryIntentActivities", "(Landroid/content/Intent;I)"), ("queryIntentServices", "(Landroid/content/Intent;I)"),
                                ("queryBroadcastReceivers", "(Landroid/content/Intent;I)"), ("queryContentProviders", "(\(S)II)"),
                                ("getInstalledApplications", "(I)"), ("getPreferredPackages", "(I)"),
                                ("queryIntentActivities", "(Landroid/content/Intent;Landroid/content/pm/PackageManager$ResolveInfoFlags;)"),
                                ("queryIntentServices", "(Landroid/content/Intent;Landroid/content/pm/PackageManager$ResolveInfoFlags;)"),
                                ("queryIntentContentProviders", "(Landroid/content/Intent;I)"),
                                ("queryIntentContentProviders", "(Landroid/content/Intent;Landroid/content/pm/PackageManager$ResolveInfoFlags;)"),
                                ("queryBroadcastReceivers", "(Landroid/content/Intent;Landroid/content/pm/PackageManager$ResolveInfoFlags;)"),
                                ("getInstalledApplications", "(Landroid/content/pm/PackageManager$ApplicationInfoFlags;)")] {
                d.m("\(name)\(sig)Ljava/util/List;") { vm, _ in .ref(try AndroidUtil.arrayList(vm, [])) }
            }
            d.m("getInstalledPackages(I)Ljava/util/List;") { vm, _ in .ref(try AndroidUtil.arrayList(vm, [try packageInfo(vm, flags: 0)])) }
            d.m("resolveActivity(Landroid/content/Intent;I)\(RES)") { _, _ in .null }
            d.m("resolveService(Landroid/content/Intent;I)\(RES)") { _, _ in .null }
            d.m("resolveContentProvider(\(S)Landroid/content/pm/PackageManager$ComponentInfoFlags;)\(PROV)") { vm, a in
                guard let o = a[0].obj else { return .null }
                return try vm.callVirtual(o, "resolveContentProvider", "(\(S)I)\(PROV)", [a[1], .i(0)])
            }
            d.m("getInstalledPackages(Landroid/content/pm/PackageManager$PackageInfoFlags;)Ljava/util/List;") { vm, _ in
                .ref(try AndroidUtil.arrayList(vm, [try packageInfo(vm, flags: 0)]))
            }
            d.m("resolveActivity(Landroid/content/Intent;Landroid/content/pm/PackageManager$ResolveInfoFlags;)\(RES)") { _, _ in .null }
            d.m("resolveService(Landroid/content/Intent;Landroid/content/pm/PackageManager$ResolveInfoFlags;)\(RES)") { _, _ in .null }
            d.m("resolveContentProvider(\(S)I)\(PROV)") { vm, a in
                let auth = vm.str(a[1]) ?? ""
                guard let c = vm.apk.components.first(where: { $0.kind == "provider" &&
                        ($0.element.string("authorities") ?? "").split(separator: ";").contains { $0 == auth } }) else { return .null }
                return .ref(try componentInfo(vm, c.kind, c.name, c.element))
            }
            d.m("getLaunchIntentForPackage(\(S))Landroid/content/Intent;") { vm, a in
                guard vm.str(a[1]) == vm.apk.packageName, let main = vm.apk.launcherActivity else { return .null }
                return .ref(try AndroidFramework.newIntent(vm, component: vm.cls("L" + main.replacingOccurrences(of: ".", with: "/") + ";")))
            }
            d.m("checkPermission(\(S)\(S))I") { vm, a in .i(AndroidServices.permission(vm, vm.str(a[1]) ?? "")) }
            d.m("isPermissionRevokedByPolicy(\(S)\(S))Z") { _, _ in .z(false) }
            d.m("getComponentEnabledSetting(\(CN))I") { _, _ in .i(0) }
            d.m("getApplicationEnabledSetting(\(S))I") { _, _ in .i(0) }
            d.m("getApplicationLabel(\(AI))\(CS)") { vm, _ in vm.jstr(vm.apk.label) }
            d.m("getApplicationIcon(\(AI))Landroid/graphics/drawable/Drawable;") { _, _ in .null }
            d.m("getApplicationIcon(\(S))Landroid/graphics/drawable/Drawable;") { _, _ in .null }
            d.m("getDefaultActivityIcon()Landroid/graphics/drawable/Drawable;") { _, _ in .null }
            d.m("getPackagesForUid(I)[Ljava/lang/String;") { vm, _ in
                let arr = try vm.newArray("[Ljava/lang/String;", 1); arr.refs[0] = vm.string(vm.apk.packageName); return .ref(arr)
            }
            d.m("getNameForUid(I)\(S)") { vm, _ in vm.jstr(vm.apk.packageName) }
            d.m("getPackageUid(\(S)I)I") { vm, a in try ours(vm, a[1]); return .i(10_000) }
            d.m("isInstantApp()Z") { _, _ in .z(false) }
            d.m("isInstantApp(\(S))Z") { _, _ in .z(false) }
            d.m("isSafeMode()Z") { _, _ in .z(false) }
            d.m("canRequestPackageInstalls()Z") { _, _ in .z(false) }
            d.m("getResourcesForApplication(\(S))Landroid/content/res/Resources;") { vm, _ in
                guard let ctx = vm.host?.application else { return .null }
                return try vm.callVirtual(ctx, "getResources", "()Landroid/content/res/Resources;")
            }
        }
    }

    /// The PackageManager of the app (Context.getPackageManager()).
    static func packageManager(_ vm: VM) throws -> JObject {
        if let pm = vm.singletons[PM] { return pm }
        let pm = try vm.new(PM); vm.singletons[PM] = pm; return pm
    }

    private static func hasFeature(_ f: String) -> Bool {
        // a touch phone without telephony, NFC or a fingerprint sensor
        ["android.hardware.touchscreen", "android.hardware.touchscreen.multitouch", "android.hardware.screen.portrait",
         "android.hardware.wifi", "android.hardware.camera", "android.hardware.camera.any", "android.hardware.camera.front",
         "android.hardware.camera.autofocus", "android.hardware.microphone", "android.hardware.location",
         "android.hardware.location.network", "android.hardware.location.gps", "android.hardware.bluetooth",
         "android.hardware.sensor.accelerometer", "android.hardware.sensor.gyroscope", "android.hardware.faketouch",
         "android.software.webview", "android.hardware.audio.output"].contains(f)
    }

    static func metaDataBundle(_ vm: VM, _ entries: [(name: String, value: XMLElement.Attribute)]) throws -> JObject? {
        guard !entries.isEmpty else { return nil }
        let data = AndroidUtil.BundleData()
        for (name, a) in entries {
            if a.name == "resource" { data.put(name, .i(Int32(bitPattern: a.value.data)), "I"); continue }
            switch a.value.type {
            case ResValue.TYPE_STRING: data.put(name, .ref(vm.string(a.raw ?? "")), "Ljava/lang/String;")
            case ResValue.TYPE_INT_BOOLEAN: data.put(name, .z(a.value.data != 0), "Z")
            case ResValue.TYPE_FLOAT: data.put(name, .f(Float(bitPattern: a.value.data)), "F")
            case ResValue.TYPE_REFERENCE:
                // android:value="@integer/…" is resolved (PackageParser reads it with TypedArray.peekValue)
                let r = vm.apk.resources.resolve(a.value.data)
                switch r?.type {
                case ResValue.TYPE_STRING?: data.put(name, .ref(vm.string(vm.apk.resources.stringValue(r!) ?? "")), "Ljava/lang/String;")
                case ResValue.TYPE_INT_BOOLEAN?: data.put(name, .z(r!.data != 0), "Z")
                case ResValue.TYPE_FLOAT?: data.put(name, .f(Float(bitPattern: r!.data)), "F")
                case let t? where (0x10...0x1f).contains(t): data.put(name, .i(Int32(bitPattern: r!.data)), "I")
                default: data.put(name, .i(Int32(bitPattern: a.value.data)), "I")
                }
            default:
                if let raw = a.raw { data.put(name, .ref(vm.string(raw)), "Ljava/lang/String;") }
                else { data.put(name, .i(Int32(bitPattern: a.value.data)), "I") }
            }
        }
        return try AndroidUtil.newBundle(vm, data)
    }

    static func applicationInfo(_ vm: VM) throws -> JObject {
        if let ai = vm.singletons[AI] { return ai }
        let apk = vm.apk
        let ai = try vm.new(AI)
        let pkg = vm.string(apk.packageName)
        let data = AndroidFramework.dataDir(vm, "")
        ai.setRef("packageName", pkg); ai.setRef("processName", pkg)
        ai.setRef("name", apk.applicationClass.map { vm.string($0) })
        ai.setRef("className", apk.applicationClass.map { vm.string($0) })
        ai.setRef("nonLocalizedLabel", vm.string(apk.label))
        ai.setRef("sourceDir", vm.string("/data/app/\(apk.packageName)/base.apk"))
        ai.setRef("publicSourceDir", vm.string("/data/app/\(apk.packageName)/base.apk"))
        ai.setRef("nativeLibraryDir", vm.string("/data/app/\(apk.packageName)/lib/arm64"))
        ai.setRef("dataDir", vm.string(data)); ai.setRef("deviceProtectedDataDir", vm.string(data))
        ai.setInt("uid", appUid)
        ai.setInt("minSdkVersion", apk.minSdk); ai.setInt("targetSdkVersion", apk.targetSdk); ai.setInt("compileSdkVersion", 34)
        ai.setBool("enabled", true)
        ai.setInt("flags", 0x4 | 0x40 | 0x8000 | 0x40_0000 | 0x80_0000)   // HAS_CODE, ALLOW_CLEAR_USER_DATA, ALLOW_BACKUP, SUPPORTS_RTL, INSTALLED
        ai.setInt("category", -1)
        ai.setRef("metaData", try metaDataBundle(vm, apk.metaData))
        vm.singletons[AI] = ai
        return ai
    }

    static func componentInfo(_ vm: VM, _ kind: String, _ name: String, _ el: XMLElement) throws -> JObject {
        let cls = kind == "service" ? SVC : kind == "provider" ? PROV : ACT
        let o = try vm.new(cls)
        o.setRef("name", vm.string(name)); o.setRef("packageName", vm.string(vm.apk.packageName))
        o.setRef("applicationInfo", try applicationInfo(vm))
        o.setRef("processName", vm.string(vm.apk.packageName))
        o.setBool("enabled", el.attr("enabled").map { $0.value.data != 0 } ?? true)
        o.setBool("exported", el.attr("exported").map { $0.value.data != 0 } ?? false)
        let md = el.children.filter { $0.name == "meta-data" }.compactMap { m -> (name: String, value: XMLElement.Attribute)? in
            guard let n = m.string("name"), let v = m.attr("value") ?? m.attr("resource") else { return nil }
            return (n, v)
        }
        o.setRef("metaData", try metaDataBundle(vm, md))
        if kind == "provider" {
            o.setRef("authority", el.string("authorities").map { vm.string($0) })
            o.setBool("grantUriPermissions", el.attr("grantUriPermissions").map { $0.value.data != 0 } ?? false)
            o.setBool("multiprocess", el.attr("multiprocess").map { $0.value.data != 0 } ?? false)
            o.setInt("initOrder", el.attr("initOrder").map { Int32(bitPattern: $0.value.data) } ?? 0)
        }
        if let t = el.attr("theme") { o.setInt("theme", Int32(bitPattern: t.value.data)) }
        if let l = el.attr("label") { o.setInt("labelRes", l.value.type == ResValue.TYPE_REFERENCE ? Int32(bitPattern: l.value.data) : 0) }
        return o
    }

    static func packageInfo(_ vm: VM, flags: Int64) throws -> JObject {
        let apk = vm.apk
        let pi = try vm.new(PI)
        pi.setRef("packageName", vm.string(apk.packageName))
        pi.setRef("versionName", apk.versionName.map { vm.string($0) })
        pi.setInt("versionCode", Int32(truncatingIfNeeded: apk.versionCode))
        pi.setInt("versionCodeMajor", Int32(truncatingIfNeeded: apk.versionCode >> 32))
        pi.setRef("applicationInfo", try applicationInfo(vm))
        let installed = Int64(Date().timeIntervalSince1970 * 1000) - 86_400_000
        pi.setLong("firstInstallTime", installed); pi.setLong("lastUpdateTime", installed)
        let sig = try vm.new(SIG); sig.peer = Box(Array(apk.packageName.utf8))
        if flags & 0x40 != 0 {   // GET_SIGNATURES
            let arr = try vm.newArray("[\(SIG)", 1); arr.refs[0] = sig; pi.setRef("signatures", arr)
        }
        if flags & 0x0800_0000 != 0 {   // GET_SIGNING_CERTIFICATES
            let si = try vm.new(SIGNING)
            let arr = try vm.newArray("[\(SIG)", 1); arr.refs[0] = sig; si.setRef("signers", arr)
            pi.setRef("signingInfo", si)
        }
        if flags & 0x1000 != 0 {   // GET_PERMISSIONS
            let arr = try vm.newArray("[Ljava/lang/String;", apk.permissions.count)
            for (i, p) in apk.permissions.enumerated() { arr.refs[i] = vm.string(p) }
            pi.setRef("requestedPermissions", arr)
        }
        for (flag, kind, field, cls) in [(Int64(0x1), "activity", "activities", ACT), (0x2, "receiver", "receivers", ACT),
                                         (0x4, "service", "services", SVC), (0x8, "provider", "providers", PROV)] where flags & flag != 0 {
            let comps = apk.components.filter { $0.kind == kind }
            let arr = try vm.newArray("[\(cls)", comps.count)
            for (i, c) in comps.enumerated() { arr.refs[i] = try componentInfo(vm, c.kind, c.name, c.element) }
            pi.setRef(field, arr)
        }
        return pi
    }
}
