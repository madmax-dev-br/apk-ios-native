import Foundation
import Network

/// Context.getSystemService: the managers apps ask for at startup, answered from iOS (network state from
/// NWPathMonitor, memory from ProcessInfo). A name with no manager here returns null, as Android does for an unknown
/// service, and is logged once.
enum AndroidServices {
    static let S = "Ljava/lang/String;", O = "Ljava/lang/Object;", CTX = "Landroid/content/Context;"
    static let CM = "Landroid/net/ConnectivityManager;", NI = "Landroid/net/NetworkInfo;", NET = "Landroid/net/Network;",
               NC = "Landroid/net/NetworkCapabilities;", AM = "Landroid/app/ActivityManager;", PM = "Landroid/os/PowerManager;",
               TM = "Landroid/telephony/TelephonyManager;", WM = "Lapknative/WindowManager;", DISPLAY = "Landroid/view/Display;"

    /// The current network path, kept up to date in the background.
    final class NetworkState {
        static let shared = NetworkState()
        let monitor = NWPathMonitor()
        private(set) var path: NWPath?
        init() {
            monitor.pathUpdateHandler = { [weak self] p in self?.path = p }
            monitor.start(queue: DispatchQueue(label: "apknative.network"))
        }
        var connected: Bool { path.map { $0.status == .satisfied } ?? true }
        var wifi: Bool { path?.usesInterfaceType(.wifi) ?? true }
        var cellular: Bool { path?.usesInterfaceType(.cellular) ?? false }
        var metered: Bool { path?.isExpensive ?? false }
    }

    static var unknown: Set<String> = []

    /// Runtime ("dangerous") permissions: never granted, since no Android permission dialog exists here and the
    /// iOS one is per feature; the app sees them as denied and takes its no-permission path.
    static let dangerous: Set<String> = [
        "android.permission.ACCESS_FINE_LOCATION", "android.permission.ACCESS_COARSE_LOCATION",
        "android.permission.ACCESS_BACKGROUND_LOCATION", "android.permission.CAMERA", "android.permission.RECORD_AUDIO",
        "android.permission.READ_CONTACTS", "android.permission.WRITE_CONTACTS", "android.permission.GET_ACCOUNTS",
        "android.permission.READ_CALENDAR", "android.permission.WRITE_CALENDAR", "android.permission.READ_PHONE_STATE",
        "android.permission.READ_PHONE_NUMBERS", "android.permission.CALL_PHONE", "android.permission.READ_SMS",
        "android.permission.SEND_SMS", "android.permission.RECEIVE_SMS", "android.permission.READ_EXTERNAL_STORAGE",
        "android.permission.WRITE_EXTERNAL_STORAGE", "android.permission.READ_MEDIA_IMAGES", "android.permission.READ_MEDIA_VIDEO",
        "android.permission.READ_MEDIA_AUDIO", "android.permission.POST_NOTIFICATIONS", "android.permission.BODY_SENSORS",
        "android.permission.ACTIVITY_RECOGNITION", "android.permission.BLUETOOTH_CONNECT", "android.permission.BLUETOOTH_SCAN",
        "android.permission.NEARBY_WIFI_DEVICES"]

    /// PERMISSION_GRANTED (0) for a permission the manifest asks for and that needs no runtime grant, else DENIED (-1).
    static func permission(_ vm: VM, _ name: String) -> Int32 {
        vm.apk.permissions.contains(name) && !dangerous.contains(name) ? 0 : -1
    }

    static func register(_ fw: Framework) {
        _ = NetworkState.shared
        jobsAndShortcuts(fw)
        settings(fw)
        if let ctx = fw.definition(CTX) {
            ctx.m("getSystemService(\(S))\(O)") { vm, a in .ref(try service(vm, vm.str(a[1]) ?? "")) }
            ctx.m("getSystemService(Ljava/lang/Class;)\(O)") { vm, a in
                let name = (a[1].obj?.peer as? JClass)?.name ?? ""
                let byClass = serviceNames
                return .ref(try service(vm, byClass[name] ?? name))
            }
            ctx.m("checkPermission(\(S)II)I") { vm, a in .i(permission(vm, vm.str(a[1]) ?? "")) }
            ctx.m("checkSelfPermission(\(S))I") { vm, a in .i(permission(vm, vm.str(a[1]) ?? "")) }
            ctx.m("checkCallingOrSelfPermission(\(S))I") { vm, a in .i(permission(vm, vm.str(a[1]) ?? "")) }
            ctx.m("checkCallingPermission(\(S))I") { vm, a in .i(permission(vm, vm.str(a[1]) ?? "")) }
            ctx.m("enforceCallingOrSelfPermission(\(S)\(S))V") { vm, a in
                guard permission(vm, vm.str(a[1]) ?? "") == 0 else {
                    throw try vm.javaException("Ljava/lang/SecurityException;", "\(vm.str(a[1]) ?? "") não concedida")
                }
                return .void
            }
            for sig in ["enforceCallingPermission(\(S)\(S))V", "enforcePermission(\(S)II\(S))V"] {
                ctx.m(sig) { vm, a in
                    guard permission(vm, vm.str(a[1]) ?? "") == 0 else {
                        throw try vm.javaException("Ljava/lang/SecurityException;", "\(vm.str(a[1]) ?? "") não concedida")
                    }
                    return .void
                }
            }
            ctx.m("getSystemServiceName(Ljava/lang/Class;)\(S)") { vm, a in
                let name = (a[1].obj?.peer as? JClass)?.name ?? ""
                return vm.jstr(serviceNames[name])
            }
        }
        // ActivityThread: there is no system_server side; the statics apps and the framework read answer from the host
        fw.define("Landroid/app/ActivityThread;", O) { d in
            d.s("currentActivityThread()Landroid/app/ActivityThread;") { _, _ in .null }
            d.s("currentApplication()Landroid/app/Application;") { vm, _ in .ref(vm.host?.application) }
            d.s("currentPackageName()\(S)") { vm, _ in vm.jstr(vm.apk.packageName) }
            d.s("currentProcessName()\(S)") { vm, _ in vm.jstr(vm.apk.packageName) }
            d.s("currentOpPackageName()\(S)") { vm, _ in vm.jstr(vm.apk.packageName) }
            d.s("isSystem()Z") { _, _ in .z(false) }
        }
        // AppOpsManager: every op the manifest permits is allowed; noted-op callbacks never fire (no ops are audited)
        let AOM = "Landroid/app/AppOpsManager;"
        fw.define(AOM + "", O) { d in
            d.statics = [("MODE_ALLOWED", "I"), ("MODE_IGNORED", "I"), ("MODE_ERRORED", "I"), ("MODE_DEFAULT", "I")]
            d.staticInit = { _, c in for (i, v) in [0, 1, 2, 3].enumerated() { c.staticPrims[i] = Int64(v) } }
            for sig in ["checkOpNoThrow(\(S)I\(S))I", "unsafeCheckOpNoThrow(\(S)I\(S))I", "unsafeCheckOpRawNoThrow(\(S)I\(S))I",
                        "checkOp(\(S)I\(S))I", "unsafeCheckOp(\(S)I\(S))I", "noteOpNoThrow(\(S)I\(S)\(S)\(S))I",
                        "noteOp(\(S)I\(S)\(S)\(S))I", "noteProxyOpNoThrow(\(S)\(S))I", "noteProxyOp(\(S)\(S))I",
                        "noteOpNoThrow(\(S)I\(S))I", "startOpNoThrow(\(S)I\(S))I"] {
                d.m(sig) { _, _ in .i(0) }
            }
            d.noop("checkPackage(I\(S))V", "setOnOpNotedCallback(Ljava/util/concurrent/Executor;\(AOM.dropLast())$OnOpNotedCallback;)V",
                   "finishOp(\(S)I\(S))V", "startWatchingMode(\(S)\(S)Landroid/app/AppOpsManager$OnOpChangedListener;)V",
                   "stopWatchingMode(Landroid/app/AppOpsManager$OnOpChangedListener;)V")
            d.s("permissionToOp(\(S))\(S)") { vm, a in
                guard let p = vm.str(a[0]), p.hasPrefix("android.permission.") else { return .null }
                return vm.jstr("android:" + p.dropFirst("android.permission.".count).lowercased())
            }
        }
        fw.define("Landroid/app/AppOpsManager$OnOpNotedCallback;", O) { d in d.noop("<init>()V") }
        fw.define("Landroid/app/job/JobService;", "Landroid/app/Service;") { d in
            d.noop("<init>()V", "jobFinished(Landroid/app/job/JobParameters;Z)V")
            d.m("onStopJob(Landroid/app/job/JobParameters;)Z") { _, _ in .z(false) }
        }
        fw.define("Landroid/appwidget/AppWidgetProvider;", "Landroid/content/BroadcastReceiver;") { d in
            d.noop("<init>()V", "onAppWidgetOptionsChanged(Landroid/content/Context;Landroid/appwidget/AppWidgetManager;ILandroid/os/Bundle;)V",
                   "onDeleted(Landroid/content/Context;[I)V", "onDisabled(Landroid/content/Context;)V", "onEnabled(Landroid/content/Context;)V",
                   "onReceive(Landroid/content/Context;Landroid/content/Intent;)V",
                   "onUpdate(Landroid/content/Context;Landroid/appwidget/AppWidgetManager;[I)V")
        }
        // AppWidgetManager: no home-screen widgets on iOS
        let AWM = "Landroid/appwidget/AppWidgetManager;"
        fw.define(AWM, O) { d in
            d.s("getInstance(Landroid/content/Context;)\(AWM)") { vm, _ in
                if let o = vm.singletons["service:" + AWM] { return .ref(o) }
                let o = try vm.new(AWM); vm.singletons["service:" + AWM] = o; return .ref(o)
            }
            d.m("getAppWidgetIds(Landroid/content/ComponentName;)[I") { vm, _ in .ref(try vm.newArray("[I", 0)) }
            d.m("getInstalledProviders()Ljava/util/List;") { vm, _ in
                let l = try vm.new("Ljava/util/ArrayList;"); try vm.callVirtual(l, "<init>", "()V"); return .ref(l)
            }
            d.m("isRequestPinAppWidgetSupported()Z") { _, _ in .z(false) }
            d.noop("updateAppWidget(ILandroid/widget/RemoteViews;)V", "updateAppWidget([ILandroid/widget/RemoteViews;)V",
                   "notifyAppWidgetViewDataChanged([II)V", "notifyAppWidgetViewDataChanged(II)V",
                   "partiallyUpdateAppWidget(ILandroid/widget/RemoteViews;)V")
            d.m("getAppWidgetOptions(I)Landroid/os/Bundle;") { vm, _ in .ref(try AndroidUtil.newBundle(vm)) }
        }
        fw.define("Landroid/app/Service;", "Landroid/content/ContextWrapper;", interfaces: ["Landroid/content/ComponentCallbacks2;"]) { d in
            d.noop("<init>()V", "onCreate()V", "onDestroy()V", "onStart(Landroid/content/Intent;I)V", "onLowMemory()V",
                   "onTrimMemory(I)V", "onRebind(Landroid/content/Intent;)V", "stopSelf()V", "stopSelf(I)V",
                   "stopForeground(Z)V", "stopForeground(I)V", "onConfigurationChanged(Landroid/content/res/Configuration;)V")
            d.m("onStartCommand(Landroid/content/Intent;II)I") { _, _ in .i(1) }   // START_STICKY
            d.m("onUnbind(Landroid/content/Intent;)Z") { _, _ in .z(false) }
            d.m("stopSelfResult(I)Z") { _, _ in .z(true) }
            d.m("getApplication()Landroid/app/Application;") { vm, _ in .ref(vm.host?.application) }
            d.abstract("onBind(Landroid/content/Intent;)Landroid/os/IBinder;")
        }
        connectivity(fw)
        activityManager(fw)
        environment(fw)
        window(fw)
        fw.define("Landroid/content/res/Resources$NotFoundException;", "Ljava/lang/RuntimeException;")
        resourceNames(fw)
        fw.define(PM, O) { d in
            d.m("isInteractive()Z") { _, _ in .z(true) }
            d.m("isScreenOn()Z") { _, _ in .z(true) }
            d.m("isPowerSaveMode()Z") { _, _ in .z(ProcessInfo.processInfo.isLowPowerModeEnabled) }
            d.m("isDeviceIdleMode()Z") { _, _ in .z(false) }
            d.m("isIgnoringBatteryOptimizations(\(S))Z") { _, _ in .z(true) }
            d.m("getCurrentThermalStatus()I") { _, _ in .i(Int32(ProcessInfo.processInfo.thermalState.rawValue)) }
            d.m("isWakeLockLevelSupported(I)Z") { _, _ in .z(true) }
            d.m("newWakeLock(I\(S))Landroid/os/PowerManager$WakeLock;") { vm, a in
                guard let tag = vm.str(a[2]) else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "The tag must not be null.") }
                let w = try vm.new("Landroid/os/PowerManager$WakeLock;"); (w.peer as? WakeLockPeer)?.tag = tag; return .ref(w)
            }
        }
        // PowerManager.WakeLock: held count only (the app stays in the foreground; iOS manages the CPU), with the reference-counting
        // rules of the real class: an extra release of a counted lock throws "WakeLock under-locked <tag>"
        final class WakeLockPeer { var tag = ""; var count = 0; var counted = true; var held = false }
        fw.define("Landroid/os/PowerManager$WakeLock;", O) { d in
            d.peer = { WakeLockPeer() }
            func p(_ v: Value) -> WakeLockPeer { v.obj!.peer as! WakeLockPeer }
            func acquire(_ w: WakeLockPeer) { if !w.counted || w.count == 0 { w.held = true }; w.count += 1 }
            d.m("acquire()V") { _, a in acquire(p(a[0])); return .void }
            d.m("acquire(J)V") { _, a in acquire(p(a[0])); return .void }
            func release(_ vm: VM, _ w: WakeLockPeer) throws {
                if !w.counted { w.count = 0; w.held = false; return }
                w.count -= 1
                if w.count == 0 { w.held = false }
                if w.count < 0 { w.count = 0; throw try vm.javaException("Ljava/lang/RuntimeException;", "WakeLock under-locked \(w.tag)") }
            }
            d.m("release()V") { vm, a in try release(vm, p(a[0])); return .void }
            d.m("release(I)V") { vm, a in try release(vm, p(a[0])); return .void }
            d.m("isHeld()Z") { _, a in .z(p(a[0]).held) }
            d.m("setReferenceCounted(Z)V") { _, a in p(a[0]).counted = a[1].bool; return .void }
            d.m("getTag()\(S)") { vm, a in vm.jstr(p(a[0]).tag) }
            d.m("toString()\(S)") { vm, a in vm.jstr("WakeLock{\(p(a[0]).tag) held=\(p(a[0]).held), refCount=\(p(a[0]).count)}") }
            d.noop("setWorkSource(Landroid/os/WorkSource;)V", "setStateListener(Ljava/util/concurrent/Executor;Landroid/os/PowerManager$WakeLockStateListener;)V")
        }
        fw.define("Landroid/telephony/SubscriptionManager;", O) { d in
            for m in ["getDefaultSubscriptionId", "getDefaultDataSubscriptionId", "getDefaultSmsSubscriptionId",
                      "getDefaultVoiceSubscriptionId", "getActiveDataSubscriptionId"] { d.s("\(m)()I") { _, _ in .i(-1) } }
            d.s("isValidSubscriptionId(I)Z") { _, _ in .z(false) }
            d.m("getActiveSubscriptionInfoCount()I") { _, _ in .i(0) }
            d.m("getActiveSubscriptionInfoList()Ljava/util/List;") { vm, _ in .ref(try AndroidUtil.arrayList(vm, [])) }
        }
        fw.define(TM, O) { d in
            d.m("createForSubscriptionId(I)\(TM)") { _, a in a[0] }
            for m in ["getNetworkOperatorName", "getSimOperatorName", "getNetworkOperator", "getSimOperator"] {
                d.m("\(m)()\(S)") { vm, _ in vm.jstr("") }
            }
            d.m("getNetworkCountryIso()\(S)") { vm, _ in vm.jstr((Locale.current.region?.identifier ?? "us").lowercased()) }
            d.m("getSimCountryIso()\(S)") { vm, _ in vm.jstr((Locale.current.region?.identifier ?? "us").lowercased()) }
            d.m("getPhoneType()I") { _, _ in .i(0) }
            d.m("getSimState()I") { _, _ in .i(1) }          // SIM_STATE_ABSENT
            d.m("getNetworkType()I") { _, _ in .i(0) }
            d.m("getDataNetworkType()I") { _, _ in .i(0) }
            d.m("isNetworkRoaming()Z") { _, _ in .z(false) }
        }
    }

    static let JS = "Landroid/app/job/JobScheduler;", SHM = "Landroid/content/pm/ShortcutManager;"
    static var serviceNames: [String: String] {
        [CM: "connectivity", AM: "activity", PM: "power", TM: "phone", WM: "window", JS: "jobscheduler", SHM: "shortcut", "Landroid/appwidget/AppWidgetManager;": "appwidget", "Landroid/app/AppOpsManager;": "appops", "Landroid/app/NotificationManager;": "notification", "Landroid/media/AudioManager;": "audio"].merging(Dictionary(uniqueKeysWithValues: extraServices.map { ($0.value, $0.key) })) { a, _ in a }
    }
    /// Services whose bridges answer with quiet defaults (see moreServices); the name each is looked up by.
    static let extraServices: [String: String] = [
        "accessibility": "Landroid/view/accessibility/AccessibilityManager;", "input_method": "Landroid/view/inputmethod/InputMethodManager;",
        "clipboard": "Landroid/content/ClipboardManager;", "vibrator": "Landroid/os/Vibrator;", "vibrator_manager": "Landroid/os/VibratorManager;",
        "uimode": "Landroid/app/UiModeManager;", "keyguard": "Landroid/app/KeyguardManager;", "display": "Landroid/hardware/display/DisplayManager;",
        "sensor": "Landroid/hardware/SensorManager;", "location": "Landroid/location/LocationManager;", "storage": "Landroid/os/storage/StorageManager;",
        "user": "Landroid/os/UserManager;", "batterymanager": "Landroid/os/BatteryManager;", "alarm": "Landroid/app/AlarmManager;",
        "download": "Landroid/app/DownloadManager;", "captioning": "Landroid/view/accessibility/CaptioningManager;",
        "autofill": "Landroid/view/autofill/AutofillManager;", "textclassification": "Landroid/view/textclassifier/TextClassificationManager;",
        "account": "Landroid/accounts/AccountManager;", "media_session": "Landroid/media/session/MediaSessionManager;",
        "usagestats": "Landroid/app/usage/UsageStatsManager;", "netstats": "Landroid/app/usage/NetworkStatsManager;",
        "telecom": "Landroid/telecom/TelecomManager;", "wifi": "Landroid/net/wifi/WifiManager;", "camera": "Landroid/hardware/camera2/CameraManager;",
        "biometric": "Landroid/hardware/biometrics/BiometricManager;", "fingerprint": "Landroid/hardware/fingerprint/FingerprintManager;",
        "credential": "Landroid/credentials/CredentialManager;", "statusbar": "Landroid/app/StatusBarManager;",
        "role": "Landroid/app/role/RoleManager;", "locale": "Landroid/app/LocaleManager;", "grammatical_inflection": "Landroid/app/GrammaticalInflectionManager;",
        "launcherapps": "Landroid/content/pm/LauncherApps;", "restrictions": "Landroid/content/RestrictionsManager;"]

    /// JobScheduler: jobs are accepted and listed (there is no background scheduler on this host to run them later);
    /// ShortcutManager: launcher shortcuts do not exist on iOS, so lists stay empty and requests succeed quietly.
    static func jobsAndShortcuts(_ fw: Framework) {
        let L = "Ljava/util/List;", JI = "Landroid/app/job/JobInfo;"
        func list(_ vm: VM, _ items: [JObject] = []) throws -> Value {
            let l = try vm.new("Ljava/util/ArrayList;")
            try vm.callVirtual(l, "<init>", "()V")
            for o in items { _ = try vm.callVirtual(l, "add", "(\(O))Z", [.ref(o)]) }
            return .ref(l)
        }
        // JobInfo and its builder: plain data (id, service, extras); constraints are accepted and not enforced
        let JB = "Landroid/app/job/JobInfo$Builder;", CN = "Landroid/content/ComponentName;", PB = "Landroid/os/PersistableBundle;"
        fw.define(JI, O, interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.fields = [("id", "I"), ("service", CN), ("extras", PB)]
            d.m("getId()I") { _, a in .i(a[0].obj!.int("id")) }
            d.m("getService()\(CN)") { _, a in .ref(a[0].obj!.ref("service")) }
            d.m("getExtras()\(PB)") { vm, a in
                if let e = a[0].obj!.ref("extras") { return .ref(e) }
                let e = try vm.new(PB); try vm.callVirtual(e, "<init>", "()V"); return .ref(e)
            }
            d.m("isPersisted()Z") { _, _ in .z(false) }
            d.m("isPeriodic()Z") { _, _ in .z(false) }
        }
        fw.define(JB, O) { d in
            d.fields = [("id", "I"), ("service", CN), ("extras", PB)]
            d.m("<init>(I\(CN))V") { _, a in a[0].obj!.setInt("id", a[1].int); a[0].obj!.setRef("service", a[2].obj); return .void }
            d.m("setExtras(\(PB))\(JB)") { _, a in a[0].obj!.setRef("extras", a[1].obj); return a[0] }
            for sig in ["addTriggerContentUri(Landroid/app/job/JobInfo$TriggerContentUri;)", "setBackoffCriteria(JI)",
                        "setEstimatedNetworkBytes(JJ)", "setExpedited(Z)", "setImportantWhileForeground(Z)", "setMinimumLatency(J)",
                        "setOverrideDeadline(J)", "setPersisted(Z)", "setPrefetch(Z)", "setRequiredNetwork(Landroid/net/NetworkRequest;)",
                        "setRequiredNetworkType(I)", "setRequiresBatteryNotLow(Z)", "setRequiresCharging(Z)", "setRequiresDeviceIdle(Z)",
                        "setRequiresStorageNotLow(Z)", "setTraceTag(\(S))", "setTriggerContentMaxDelay(J)",
                        "setTriggerContentUpdateDelay(J)", "setPeriodic(J)", "setPeriodic(JJ)", "setUserInitiated(Z)"] {
                d.m(sig + JB) { _, a in a[0] }
            }
            d.m("build()\(JI)") { vm, a in
                let j = try vm.new(JI), b = a[0].obj!
                j.setInt("id", b.int("id")); j.setRef("service", b.ref("service")); j.setRef("extras", b.ref("extras"))
                return .ref(j)
            }
        }
        fw.define("Landroid/app/job/JobInfo$TriggerContentUri;", O) { d in d.noop("<init>(Landroid/net/Uri;I)V") }
        fw.define("Landroid/app/job/JobWorkItem;", O, interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.fields = [("intent", "Landroid/content/Intent;")]
            d.m("<init>(Landroid/content/Intent;)V") { _, a in a[0].obj!.setRef("intent", a[1].obj); return .void }
            d.m("getIntent()Landroid/content/Intent;") { _, a in .ref(a[0].obj!.ref("intent")) }
        }
        fw.define(JS, O) { d in
            d.peer = { Box<[Int32: JObject]>([:]) }
            func jobs(_ v: Value) -> Box<[Int32: JObject]> { v.obj!.peer as! Box<[Int32: JObject]> }
            d.statics = [("RESULT_SUCCESS", "I"), ("RESULT_FAILURE", "I")]
            d.staticInit = { _, c in c.staticPrims[0] = 1; c.staticPrims[1] = 0 }
            d.m("schedule(\(JI))I") { vm, a in
                let id = try vm.callVirtual(a[1].obj!, "getId", "()I").int
                jobs(a[0]).value[id] = a[1].obj!; return .i(1)
            }
            d.m("enqueue(\(JI)Landroid/app/job/JobWorkItem;)I") { vm, a in
                let id = try vm.callVirtual(a[1].obj!, "getId", "()I").int
                jobs(a[0]).value[id] = a[1].obj!; return .i(1)
            }
            d.m("cancel(I)V") { _, a in jobs(a[0]).value[a[1].int] = nil; return .void }
            d.m("cancelAll()V") { _, a in jobs(a[0]).value = [:]; return .void }
            d.m("getAllPendingJobs()\(L)") { vm, a in try list(vm, jobs(a[0]).value.sorted { $0.key < $1.key }.map(\.value)) }
            d.m("getPendingJob(I)\(JI)") { _, a in .ref(jobs(a[0]).value[a[1].int]) }
            d.m("getPendingJobReason(I)I") { _, _ in .i(0) }
        }
        fw.define(SHM, O) { d in
            for n in ["getDynamicShortcuts", "getManifestShortcuts", "getPinnedShortcuts"] { d.m("\(n)()\(L)") { vm, _ in try list(vm) } }
            d.m("getShortcuts(I)\(L)") { vm, _ in try list(vm) }
            for n in ["setDynamicShortcuts", "addDynamicShortcuts", "updateShortcuts"] { d.m("\(n)(\(L))Z") { _, _ in .z(true) } }
            d.noop("removeDynamicShortcuts(\(L))V", "removeAllDynamicShortcuts()V", "removeLongLivedShortcuts(\(L))V",
                   "disableShortcuts(\(L))V", "disableShortcuts(\(L)Ljava/lang/CharSequence;)V", "enableShortcuts(\(L))V",
                   "reportShortcutUsed(\(S))V", "pushDynamicShortcut(Landroid/content/pm/ShortcutInfo;)V")
            d.m("getMaxShortcutCountPerActivity()I") { _, _ in .i(4) }
            d.m("isRateLimitingActive()Z") { _, _ in .z(false) }
            d.m("isRequestPinShortcutSupported()Z") { _, _ in .z(false) }
            d.m("requestPinShortcut(Landroid/content/pm/ShortcutInfo;Landroid/content/IntentSender;)Z") { _, _ in .z(false) }
            d.m("getIconMaxWidth()I") { _, _ in .i(96) }
            d.m("getIconMaxHeight()I") { _, _ in .i(96) }
        }
    }

    static func service(_ vm: VM, _ name: String) throws -> JObject? {
        let cls: String
        switch name {
        case "connectivity": cls = CM
        case "activity": cls = AM
        case "power": cls = PM
        case "phone": cls = TM
        case "window": cls = WM
        case "jobscheduler": cls = JS
        case "shortcut": cls = SHM
        case "appwidget": cls = "Landroid/appwidget/AppWidgetManager;"
        case "appops": cls = "Landroid/app/AppOpsManager;"
        case "notification": cls = "Landroid/app/NotificationManager;"
        case "audio": cls = "Landroid/media/AudioManager;"
        case let n where extraServices[n] != nil: cls = extraServices[n]!
        default:
            if unknown.insert(name).inserted { print("[vm] getSystemService(\"\(name)\"): serviço sem ponte, devolvendo null") }
            return nil
        }
        if let o = vm.singletons["service:" + cls] { return o }
        let o = try vm.new(cls)
        vm.singletons["service:" + cls] = o
        return o
    }

    // MARK: ConnectivityManager

    private static func connectivity(_ fw: Framework) {
        let net = NetworkState.shared
        func info(_ vm: VM) throws -> Value {
            guard net.connected else { return .null }
            return .ref(try vm.new(NI))
        }
        fw.define(NI, O) { d in
            d.m("isConnected()Z") { _, _ in .z(net.connected) }
            d.m("isConnectedOrConnecting()Z") { _, _ in .z(net.connected) }
            d.m("isAvailable()Z") { _, _ in .z(net.connected) }
            d.m("isRoaming()Z") { _, _ in .z(false) }
            d.m("getType()I") { _, _ in .i(net.cellular && !net.wifi ? 0 : 1) }              // TYPE_MOBILE / TYPE_WIFI
            d.m("getSubtype()I") { _, _ in .i(net.cellular && !net.wifi ? 13 : 0) }           // NETWORK_TYPE_LTE
            d.m("getTypeName()\(S)") { vm, _ in vm.jstr(net.cellular && !net.wifi ? "MOBILE" : "WIFI") }
            d.m("getSubtypeName()\(S)") { vm, _ in vm.jstr(net.cellular && !net.wifi ? "LTE" : "") }
            d.m("getExtraInfo()\(S)") { _, _ in .null }
            d.m("getState()Landroid/net/NetworkInfo$State;") { _, _ in .null }
            d.m("getDetailedState()Landroid/net/NetworkInfo$DetailedState;") { _, _ in .null }
        }
        fw.define(NET, O) { d in
            d.m("toString()\(S)") { vm, _ in vm.jstr("100") }
            d.m("getNetworkHandle()J") { _, _ in .j(100 << 32 | 0xfacade) }   // Network.java: (netId << 32) | HANDLE_MAGIC
            d.m("getNetId()I") { _, _ in .i(100) }
            d.m("getSocketFactory()Ljavax/net/SocketFactory;") { vm, _ in
                try vm.callStatic(try vm.cls("Ljavax/net/SocketFactory;"), "getDefault", "()Ljavax/net/SocketFactory;")
            }
            d.noop("bindSocket(Ljava/net/Socket;)V", "bindSocket(Ljava/net/DatagramSocket;)V", "bindSocket(Ljava/io/FileDescriptor;)V")
            d.m("hashCode()I") { _, _ in .i(100) }
            d.m("equals(\(O))Z") { _, a in .z(a[1].obj?.cls.name == NET) }
        }
        fw.define(NC, O) { d in
            d.m("hasTransport(I)Z") { _, a in
                switch a[1].int {
                case 0: return .z(net.cellular)         // TRANSPORT_CELLULAR
                case 1: return .z(net.wifi)             // TRANSPORT_WIFI
                default: return .z(false)
                }
            }
            d.m("hasCapability(I)Z") { _, a in
                switch a[1].int {
                case 12, 16: return .z(net.connected)   // INTERNET, VALIDATED
                case 11: return .z(!net.metered)        // NOT_METERED
                default: return .z(true)
                }
            }
            d.m("getLinkDownstreamBandwidthKbps()I") { _, _ in .i(net.wifi ? 100_000 : 20_000) }
            d.m("getLinkUpstreamBandwidthKbps()I") { _, _ in .i(net.wifi ? 50_000 : 10_000) }
        }
        fw.define(CM, O) { d in
            d.m("getActiveNetworkInfo()\(NI)") { vm, _ in try info(vm) }
            d.m("getNetworkInfo(I)\(NI)") { vm, _ in try info(vm) }
            d.m("getNetworkInfo(\(NET))\(NI)") { vm, _ in try info(vm) }
            d.m("getAllNetworkInfo()[\(NI)") { vm, _ in
                let arr = try vm.newArray("[\(NI)", net.connected ? 1 : 0)
                if net.connected { arr.refs[0] = try vm.new(NI) }
                return .ref(arr)
            }
            d.m("getActiveNetwork()\(NET)") { vm, _ in net.connected ? .ref(try vm.new(NET)) : .null }
            d.m("getAllNetworks()[\(NET)") { vm, _ in
                let arr = try vm.newArray("[\(NET)", net.connected ? 1 : 0)
                if net.connected { arr.refs[0] = try vm.new(NET) }
                return .ref(arr)
            }
            d.m("getNetworkCapabilities(\(NET))\(NC)") { vm, a in a[1].obj == nil ? .null : .ref(try vm.new(NC)) }
            d.m("isActiveNetworkMetered()Z") { _, _ in .z(net.metered) }
            // no per-network DNS/route details here: callers (Chromium's AndroidNetworkLibrary) treat null as unknown
            d.m("getLinkProperties(\(NET))Landroid/net/LinkProperties;") { _, _ in .null }
            d.m("getBoundNetworkForProcess()\(NET)") { _, _ in .null }
            d.m("bindProcessToNetwork(\(NET))Z") { _, _ in .z(true) }
            d.m("getDefaultProxy()Landroid/net/ProxyInfo;") { _, _ in .null }
            d.m("getMultipathPreference(\(NET))I") { _, _ in .i(0) }
            d.m("getRestrictBackgroundStatus()I") { _, _ in .i(1) }   // RESTRICT_BACKGROUND_STATUS_DISABLED
            // Callbacks: nothing ever changes from the app's point of view (the path is read on each query instead)
            d.noop("registerNetworkCallback(Landroid/net/NetworkRequest;Landroid/net/ConnectivityManager$NetworkCallback;)V",
                   "registerNetworkCallback(Landroid/net/NetworkRequest;Landroid/net/ConnectivityManager$NetworkCallback;Landroid/os/Handler;)V",
                   "registerDefaultNetworkCallback(Landroid/net/ConnectivityManager$NetworkCallback;)V",
                   "registerDefaultNetworkCallback(Landroid/net/ConnectivityManager$NetworkCallback;Landroid/os/Handler;)V",
                   "unregisterNetworkCallback(Landroid/net/ConnectivityManager$NetworkCallback;)V",
                   "requestNetwork(Landroid/net/NetworkRequest;Landroid/net/ConnectivityManager$NetworkCallback;)V")
        }
    }

    // MARK: ActivityManager

    private static func activityManager(_ fw: Framework) {
        let MI = "Landroid/app/ActivityManager$MemoryInfo;", RAP = "Landroid/app/ActivityManager$RunningAppProcessInfo;"
        fw.define(MI, O) { d in
            d.fields = [("availMem", "J"), ("totalMem", "J"), ("threshold", "J"), ("lowMemory", "Z")]
            d.noop("<init>()V")
        }
        fw.define(RAP, O) { d in
            d.fields = [("processName", S), ("pid", "I"), ("uid", "I"), ("importance", "I"), ("pkgList", "[\(S)")]
            d.noop("<init>()V")
        }
        fw.define(AM, O) { d in
            d.m("isLowRamDevice()Z") { _, _ in .z(false) }
            d.s("isLowRamDeviceStatic()Z") { _, _ in .z(false) }
            d.m("getMemoryClass()I") { _, _ in .i(256) }
            d.m("getLargeMemoryClass()I") { _, _ in .i(512) }
            d.m("isBackgroundRestricted()Z") { _, _ in .z(false) }
            d.m("getMemoryInfo(\(MI))V") { _, a in
                let total = Int64(ProcessInfo.processInfo.physicalMemory)
                a[1].obj?.setLong("totalMem", total)
                a[1].obj?.setLong("availMem", total / 2)
                a[1].obj?.setLong("threshold", total / 16)
                return .void
            }
            d.m("getRunningAppProcesses()Ljava/util/List;") { vm, _ in
                let p = try vm.new(RAP)
                p.setRef("processName", vm.string(vm.apk.packageName))
                p.setInt("pid", getpid())
                p.setInt("uid", AndroidPackages.appUid)
                p.setInt("importance", 100)                   // IMPORTANCE_FOREGROUND
                let pkgs = try vm.newArray("[\(S)", 1); pkgs.refs[0] = vm.string(vm.apk.packageName)
                p.setRef("pkgList", pkgs)
                return .ref(try AndroidUtil.arrayList(vm, [p]))
            }
            d.m("getAppTasks()Ljava/util/List;") { vm, _ in .ref(try AndroidUtil.arrayList(vm, [])) }
            d.m("getHistoricalProcessExitReasons(\(S)II)Ljava/util/List;") { vm, _ in .ref(try AndroidUtil.arrayList(vm, [])) }
            d.s("isUserAMonkey()Z") { _, _ in .z(false) }
            d.s("isRunningInTestHarness()Z") { _, _ in .z(false) }
            d.s("getMyMemoryState(\(RAP))V") { _, a in a[0].obj?.setInt("importance", 100); return .void }
        }
    }

    // MARK: Environment: Android's storage roots inside the app's iOS container

    private static func environment(_ fw: Framework) {
        let F = "Ljava/io/File;"
        fw.define("Landroid/os/Environment;", O) { d in
            d.statics = [("DIRECTORY_DOWNLOADS", S), ("DIRECTORY_PICTURES", S), ("DIRECTORY_MOVIES", S), ("DIRECTORY_MUSIC", S),
                         ("DIRECTORY_DCIM", S), ("DIRECTORY_DOCUMENTS", S), ("MEDIA_MOUNTED", S)]
            d.staticInit = { vm, c in
                for (i, v) in ["Download", "Pictures", "Movies", "Music", "DCIM", "Documents", "mounted"].enumerated() {
                    c.staticRefs[i] = vm.string(v)
                }
            }
            func dir(_ vm: VM, _ sub: String) throws -> Value {
                let path = AndroidFramework.dataDir(vm, sub)
                try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
                return .ref(try AndroidFramework.file(vm, path))
            }
            d.s("getDataDirectory()\(F)") { vm, _ in try dir(vm, "") }
            d.s("getRootDirectory()\(F)") { vm, _ in try dir(vm, "system") }
            d.s("getDownloadCacheDirectory()\(F)") { vm, _ in try dir(vm, "cache") }
            d.s("getExternalStorageDirectory()\(F)") { vm, _ in try dir(vm, "external") }
            d.s("getExternalStoragePublicDirectory(\(S))\(F)") { vm, a in try dir(vm, "external/" + (vm.str(a[0]) ?? "")) }
            d.s("getExternalStorageState()\(S)") { vm, _ in vm.jstr("mounted") }
            d.s("getExternalStorageState(\(F))\(S)") { vm, _ in vm.jstr("mounted") }
            d.s("isExternalStorageEmulated()Z") { _, _ in .z(true) }
            d.s("isExternalStorageRemovable()Z") { _, _ in .z(false) }
            d.s("isExternalStorageManager()Z") { _, _ in .z(false) }
            d.s("isExternalStorageLegacy()Z") { _, _ in .z(false) }
            d.s("getStorageDirectory()\(F)") { vm, _ in try dir(vm, "storage") }
        }
    }

    // MARK: Resources by name (resources.arsc keeps "type/name" for every id)

    private static var nameIndex: [String: Int32]?
    static func identifier(_ vm: VM, _ name: String, _ defType: String?, _ defPackage: String?) -> Int32 {
        if nameIndex == nil {
            var idx: [String: Int32] = [:]
            for (id, n) in vm.apk.resources.names { idx[n] = Int32(bitPattern: id) }
            nameIndex = idx
        }
        // [package:][type/]name, with defType / defPackage filling what is missing
        var rest = name, pkg = defPackage ?? vm.apk.packageName
        if let c = rest.firstIndex(of: ":") { pkg = String(rest[..<c]); rest = String(rest[rest.index(after: c)...]) }
        if rest.hasPrefix("@") { rest.removeFirst() }
        let key = rest.contains("/") ? rest : "\(defType ?? "")/\(rest)"
        guard pkg == vm.apk.packageName || pkg == vm.apk.resources.packageName || pkg.isEmpty else { return 0 }
        return nameIndex?[key] ?? 0
    }

    private static func resourceNames(_ fw: Framework) {
        guard let res = fw.definition("Landroid/content/res/Resources;") else { return }
        res.m("getIdentifier(\(S)\(S)\(S))I") { vm, a in
            .i(identifier(vm, vm.str(a[1]) ?? "", vm.str(a[2]), vm.str(a[3])))
        }
        func name(_ vm: VM, _ id: Int32) throws -> String {
            guard let n = vm.apk.resources.names[UInt32(bitPattern: id)] else {
                throw try vm.javaException("Landroid/content/res/Resources$NotFoundException;", "Unable to find resource ID #0x\(String(UInt32(bitPattern: id), radix: 16))")
            }
            return n
        }
        res.m("getResourceName(I)\(S)") { vm, a in vm.jstr(vm.apk.packageName + ":" + (try name(vm, a[1].int))) }
        res.m("getResourceEntryName(I)\(S)") { vm, a in vm.jstr(String((try name(vm, a[1].int)).split(separator: "/").last ?? "")) }
        res.m("getResourceTypeName(I)\(S)") { vm, a in vm.jstr(String((try name(vm, a[1].int)).split(separator: "/").first ?? "")) }
        res.m("getResourcePackageName(I)\(S)") { vm, a in _ = try name(vm, a[1].int); return vm.jstr(vm.apk.packageName) }
    }

    // MARK: WindowManager / Display: one display, the iOS screen in points (see AndroidConfig)

    private static func window(_ fw: Framework) {
        let DM = AndroidConfig.DM, POINT = "Landroid/graphics/Point;"
        fw.define(DISPLAY, O) { d in
            d.statics = [("DEFAULT_DISPLAY", "I")]
            func size(_ vm: VM, _ p: JObject?) throws -> Value {
                guard let p else { return .void }
                p.setInt("x", Int32(AndroidConfig.screen.width)); p.setInt("y", Int32(AndroidConfig.screen.height))
                return .void
            }
            d.m("getDisplayId()I") { _, _ in .i(0) }
            d.m("getRotation()I") { _, _ in .i(AndroidConfig.screen.width > AndroidConfig.screen.height ? 1 : 0) }
            d.m("getOrientation()I") { _, _ in .i(AndroidConfig.screen.width > AndroidConfig.screen.height ? 1 : 0) }
            d.m("getWidth()I") { _, _ in .i(Int32(AndroidConfig.screen.width)) }
            d.m("getHeight()I") { _, _ in .i(Int32(AndroidConfig.screen.height)) }
            d.m("getSize(\(POINT))V") { vm, a in try size(vm, a[1].obj) }
            d.m("getRealSize(\(POINT))V") { vm, a in try size(vm, a[1].obj) }
            d.m("getRefreshRate()F") { _, _ in .f(60) }
            d.m("getName()\(S)") { vm, _ in vm.jstr("Built-in Screen") }
            d.m("getState()I") { _, _ in .i(2) }   // STATE_ON
            d.m("isValid()Z") { _, _ in .z(true) }
            d.m("isHdr()Z") { _, _ in .z(false) }
            for m in ["getMetrics", "getRealMetrics"] {
                d.m("\(m)(\(DM))V") { vm, a in
                    guard let to = a[1].obj else { return .void }
                    let from = try AndroidConfig.displayMetrics(vm)
                    for f in ["widthPixels", "heightPixels", "densityDpi", "density", "scaledDensity", "xdpi", "ydpi"] { to.setInt(f, from.int(f)) }
                    return .void
                }
            }
        }
        fw.interface("Landroid/view/ViewManager;",
                     "addView(Landroid/view/View;Landroid/view/ViewGroup$LayoutParams;)V", "removeView(Landroid/view/View;)V",
                     "updateViewLayout(Landroid/view/View;Landroid/view/ViewGroup$LayoutParams;)V")
        fw.interface("Landroid/view/WindowManager;", extends: ["Landroid/view/ViewManager;"],
                     "getDefaultDisplay()\(DISPLAY)", "removeViewImmediate(Landroid/view/View;)V")
        fw.define(WM, O, interfaces: ["Landroid/view/WindowManager;"]) { d in
            d.m("getDefaultDisplay()\(DISPLAY)") { vm, _ in
                if let o = vm.singletons["display"] { return .ref(o) }
                let o = try vm.new(DISPLAY); vm.singletons["display"] = o; return .ref(o)
            }
            d.noop("addView(Landroid/view/View;Landroid/view/ViewGroup$LayoutParams;)V", "removeView(Landroid/view/View;)V",
                   "removeViewImmediate(Landroid/view/View;)V", "updateViewLayout(Landroid/view/View;Landroid/view/ViewGroup$LayoutParams;)V")
        }
        if let ctx = fw.definition(CTX) {
            ctx.m("getDisplay()\(DISPLAY)") { vm, _ in
                let wm = try service(vm, "window")!
                return try vm.callVirtual(wm, "getDefaultDisplay", "()\(DISPLAY)")
            }
        }
    }
}

extension AndroidServices {
    /// NetworkRequest and its Builder (capabilities kept as given) and the NetworkCallback base apps subclass.
    static func networkRequests(_ fw: Framework) {
        final class Req { var caps: Set<Int32> = [12, 13, 14]; var transports: Set<Int32> = [] }
        let NR = "Landroid/net/NetworkRequest;", B = "Landroid/net/NetworkRequest$Builder;", O = "Ljava/lang/Object;"
        fw.define(NR, O, interfaces: ["Landroid/os/Parcelable;"]) { d in
            d.peer = { Req() }
            func r(_ v: Value) -> Req { v.obj!.peer as! Req }
            d.m("hasCapability(I)Z") { _, a in .z(r(a[0]).caps.contains(a[1].int)) }
            d.m("hasTransport(I)Z") { _, a in .z(r(a[0]).transports.contains(a[1].int)) }
            d.m("describeContents()I") { _, _ in .i(0) }
            d.noop("writeToParcel(Landroid/os/Parcel;I)V")
        }
        fw.define(B, O) { d in
            d.peer = { Req() }
            func r(_ v: Value) -> Req { v.obj!.peer as! Req }
            d.noop("<init>()V")
            d.m("<init>(\(NR))V") { _, a in r(a[0]).caps = r(a[1]).caps; r(a[0]).transports = r(a[1]).transports; return .void }
            d.m("addCapability(I)\(B)") { _, a in r(a[0]).caps.insert(a[1].int); return a[0] }
            d.m("removeCapability(I)\(B)") { _, a in r(a[0]).caps.remove(a[1].int); return a[0] }
            d.m("clearCapabilities()\(B)") { _, a in r(a[0]).caps = []; return a[0] }
            d.m("addTransportType(I)\(B)") { _, a in r(a[0]).transports.insert(a[1].int); return a[0] }
            d.m("removeTransportType(I)\(B)") { _, a in r(a[0]).transports.remove(a[1].int); return a[0] }
            for sig in ["setNetworkSpecifier(Ljava/lang/String;)", "setNetworkSpecifier(Landroid/net/NetworkSpecifier;)",
                        "setIncludeOtherUidNetworks(Z)", "addForbiddenCapability(I)", "removeForbiddenCapability(I)"] {
                d.m(sig + B) { _, a in a[0] }
            }
            d.m("build()\(NR)") { vm, a in
                let o = try vm.new(NR); let x = o.peer as! Req
                x.caps = r(a[0]).caps; x.transports = r(a[0]).transports
                return .ref(o)
            }
        }
        fw.define("Landroid/net/ConnectivityManager$NetworkCallback;", O) { d in
            let N = "Landroid/net/Network;"
            d.noop("<init>()V", "<init>(I)V", "onPreCheck(\(N))V", "onAvailable(\(N))V", "onLosing(\(N)I)V", "onLost(\(N))V",
                   "onUnavailable()V", "onCapabilitiesChanged(\(N)Landroid/net/NetworkCapabilities;)V",
                   "onLinkPropertiesChanged(\(N)Landroid/net/LinkProperties;)V", "onBlockedStatusChanged(\(N)Z)V")
        }
    }

    /// Settings.Global / Secure / System: a device with default settings (animation scales 1, nothing else set).
    static func settings(_ fw: Framework) {
        let CR = "Landroid/content/ContentResolver;", S = "Ljava/lang/String;"
        let defaults: [String: String] = ["animator_duration_scale": "1.0", "transition_animation_scale": "1.0",
                                          "window_animation_scale": "1.0", "font_scale": "1.0", "adb_enabled": "0",
                                          "development_settings_enabled": "0", "auto_time": "1", "time_12_24": "24",
                                          "android_id": "9774d56d682e549c", "airplane_mode_on": "0", "always_finish_activities": "0"]
        for (kind, table) in [("Global", "global"), ("Secure", "secure"), ("System", "system")] {
            fw.define("Landroid/provider/Settings$\(kind);", "Landroid/provider/Settings$NameValueTable;") { d in
                d.s("getUriFor(\(S))Landroid/net/Uri;") { vm, a in
                    try vm.callStatic(try vm.cls("Landroid/net/Uri;"), "parse", "(\(S))Landroid/net/Uri;", [vm.jstr("content://settings/\(table)/\(vm.str(a[0]) ?? "")")])
                }
                func value(_ vm: VM, _ v: Value) -> String? { vm.str(v).flatMap { defaults[$0] } }
                d.s("getString(\(CR)\(S))\(S)") { vm, a in value(vm, a[1]).map { vm.jstr($0) } ?? .null }
                d.s("getInt(\(CR)\(S)I)I") { vm, a in .i(value(vm, a[1]).flatMap { Int32($0) } ?? a[2].int) }
                d.s("getInt(\(CR)\(S))I") { vm, a in .i(value(vm, a[1]).flatMap { Int32($0) } ?? 0) }
                d.s("getLong(\(CR)\(S)J)J") { vm, a in .j(value(vm, a[1]).flatMap { Int64($0) } ?? a[2].long) }
                d.s("getLong(\(CR)\(S))J") { vm, a in .j(value(vm, a[1]).flatMap { Int64($0) } ?? 0) }
                d.s("getFloat(\(CR)\(S)F)F") { vm, a in .f(value(vm, a[1]).flatMap { Float($0) } ?? a[2].float) }
                d.s("getFloat(\(CR)\(S))F") { vm, a in .f(value(vm, a[1]).flatMap { Float($0) } ?? 0) }
                for t in ["String;\(S)", "IntI", "LongJ", "FloatF"] {
                    let (n, sig) = t.hasPrefix("String") ? ("putString", "(\(CR)\(S)\(S))Z") : ("put" + t.dropLast(), "(\(CR)\(S)\(t.last!))Z")
                    d.s(n + sig) { _, _ in .z(false) }
                }
            }
        }
        fw.define("Landroid/provider/Settings$NameValueTable;") { _ in }
    }

    /// ContentResolver: file: URIs open as files; content providers of other apps are absent, so queries find nothing.
    static func contentResolver(_ fw: Framework) {
        let CR = "Landroid/content/ContentResolver;", U = "Landroid/net/Uri;", S = "Ljava/lang/String;", CV = "Landroid/content/ContentValues;",
            B = "Landroid/os/Bundle;", CO = "Landroid/database/ContentObserver;", CUR = "Landroid/database/Cursor;"
        func path(_ vm: VM, _ uri: Value) throws -> String {
            guard let u = uri.obj else { throw try vm.npe("uri") }
            let scheme = try vm.str(vm.callVirtual(u, "getScheme", "()\(S)"))
            guard scheme == nil || scheme == "file", let p = try vm.str(vm.callVirtual(u, "getPath", "()\(S)")) else {
                throw try vm.javaException("Ljava/io/FileNotFoundException;", "No content provider: \(try vm.toJavaString(u))")
            }
            return p
        }
        fw.define(CR, "Ljava/lang/Object;") { d in
            d.noop("<init>(Landroid/content/Context;)V",
                   "registerContentObserver(\(U)Z\(CO))V", "unregisterContentObserver(\(CO))V",
                   "notifyChange(\(U)\(CO))V", "notifyChange(\(U)\(CO)Z)V", "notifyChange(\(U)\(CO)I)V",
                   "takePersistableUriPermission(\(U)I)V", "releasePersistableUriPermission(\(U)I)V")
            for sig in ["getType(\(U))\(S)", "query(\(U)[\(S)\(S)[\(S)\(S))\(CUR)", "query(\(U)[\(S)\(B)Landroid/os/CancellationSignal;)\(CUR)",
                        "query(\(U)[\(S)\(S)[\(S)\(S)Landroid/os/CancellationSignal;)\(CUR)", "insert(\(U)\(CV))\(U)", "insert(\(U)\(CV)\(B))\(U)",
                        "acquireContentProviderClient(\(U))Landroid/content/ContentProviderClient;",
                        "acquireContentProviderClient(\(S))Landroid/content/ContentProviderClient;",
                        "acquireUnstableContentProviderClient(\(U))Landroid/content/ContentProviderClient;",
                        "acquireUnstableContentProviderClient(\(S))Landroid/content/ContentProviderClient;",
                        "call(\(U)\(S)\(S)\(B))\(B)", "call(\(S)\(S)\(S)\(B))\(B)", "getStreamTypes(\(U)\(S))[\(S)",
                        "canonicalize(\(U))\(U)", "uncanonicalize(\(U))\(U)"] {
                d.m(sig) { _, _ in .null }
            }
            for sig in ["update(\(U)\(CV)\(S)[\(S))I", "update(\(U)\(CV)\(B))I", "delete(\(U)\(S)[\(S))I", "delete(\(U)\(B))I",
                        "bulkInsert(\(U)[\(CV))I"] {
                d.m(sig) { _, _ in .i(0) }
            }
            d.m("getPersistedUriPermissions()Ljava/util/List;") { vm, _ in
                let l = try vm.new("Ljava/util/ArrayList;"); try vm.callVirtual(l, "<init>", "()V"); return .ref(l)
            }
            d.m("openInputStream(\(U))Ljava/io/InputStream;") { vm, a in
                let o = try vm.new("Ljava/io/FileInputStream;")
                try vm.callVirtual(o, "<init>", "(\(S))V", [vm.jstr(try path(vm, a[1]))])
                return .ref(o)
            }
            d.m("openOutputStream(\(U))Ljava/io/OutputStream;") { vm, a in
                let o = try vm.new("Ljava/io/FileOutputStream;")
                try vm.callVirtual(o, "<init>", "(\(S))V", [vm.jstr(try path(vm, a[1]))])
                return .ref(o)
            }
            d.m("openOutputStream(\(U)\(S))Ljava/io/OutputStream;") { vm, a in
                let o = try vm.new("Ljava/io/FileOutputStream;")
                try vm.callVirtual(o, "<init>", "(\(S)Z)V", [vm.jstr(try path(vm, a[1])), .z(vm.str(a[2])?.contains("a") == true)])
                return .ref(o)
            }
        }
        if let c = fw.definition("Landroid/content/Context;") {
            c.m("getContentResolver()\(CR)") { vm, _ in
                if let o = vm.singletons["contentResolver"] { return .ref(o) }
                let o = try vm.new(CR); vm.singletons["contentResolver"] = o; return .ref(o)
            }
            // services of other apps (Play licensing, GMS) are absent: binding fails the way it does when none matches
            for sig in ["bindService(Landroid/content/Intent;Landroid/content/ServiceConnection;I)Z",
                        "bindService(Landroid/content/Intent;Landroid/content/ServiceConnection;Landroid/content/Context$BindServiceFlags;)Z",
                        "bindService(Landroid/content/Intent;ILjava/util/concurrent/Executor;Landroid/content/ServiceConnection;)Z",
                        "bindIsolatedService(Landroid/content/Intent;ILjava/lang/String;Ljava/util/concurrent/Executor;Landroid/content/ServiceConnection;)Z"] {
                c.m(sig) { _, _ in .z(false) }
            }
            c.noop("unbindService(Landroid/content/ServiceConnection;)V")
        }
        fw.define("Landroid/app/usage/NetworkStats$Bucket;", "Ljava/lang/Object;") { d in
            d.noop("<init>()V", "getRxBytes()J", "getTxBytes()J", "getRxPackets()J", "getTxPackets()J", "getUid()I", "getTag()I",
                   "getState()I", "getStartTimeStamp()J", "getEndTimeStamp()J", "getMetered()I", "getRoaming()I", "getDefaultNetworkStatus()I")
        }
    }

    /// NotificationManager: notifications are accepted and dropped (there is no shade); channels are remembered.
    /// SoundPool: sounds load (ids are handed out and onLoadComplete is reported) and play silently.
    static func notificationsAndSound(_ fw: Framework) {
        let NM = "Landroid/app/NotificationManager;", N = "Landroid/app/Notification;", S = "Ljava/lang/String;",
            CH = "Landroid/app/NotificationChannel;", CG = "Landroid/app/NotificationChannelGroup;"
        final class NMPeer { var channels: [JObject] = []; var groups: [JObject] = [] }
        fw.define(NM, "Ljava/lang/Object;") { d in
            d.peer = { NMPeer() }
            func p(_ v: Value) -> NMPeer { v.obj!.peer as! NMPeer }
            d.noop("notify(I\(N))V", "notify(\(S)I\(N))V", "cancel(I)V", "cancel(\(S)I)V", "cancelAll()V",
                   "deleteNotificationChannel(\(S))V", "deleteNotificationChannelGroup(\(S))V", "notifyAsPackage(\(S)\(S)I\(N))V")
            d.m("areNotificationsEnabled()Z") { _, _ in .z(true) }
            // notification delegate (API 29; FirebaseMessaging's proxy notifications): remembered, nobody delegates here
            final class Delegate { static var pkg: String? }
            d.m("setNotificationDelegate(\(S))V") { vm, a in Delegate.pkg = vm.str(a[1]); return .void }
            d.m("getNotificationDelegate()\(S)") { vm, _ in vm.jstr(Delegate.pkg) }
            d.m("canNotifyAsPackage(\(S))Z") { _, _ in .z(false) }
            d.m("areNotificationsPaused()Z") { _, _ in .z(false) }
            d.m("getImportance()I") { _, _ in .i(3) }
            d.m("getCurrentInterruptionFilter()I") { _, _ in .i(1) }
            d.m("isNotificationPolicyAccessGranted()Z") { _, _ in .z(false) }
            d.m("canPostPromotedNotifications()Z") { _, _ in .z(false) }
            d.m("createNotificationChannel(\(CH))V") { _, a in if let c = a[1].obj { p(a[0]).channels.append(c) }; return .void }
            d.m("createNotificationChannelGroup(\(CG))V") { _, a in if let c = a[1].obj { p(a[0]).groups.append(c) }; return .void }
            for (sig, list) in [("createNotificationChannels(Ljava/util/List;)V", true), ("createNotificationChannelGroups(Ljava/util/List;)V", false)] {
                d.m(sig) { vm, a in
                    guard let l = a[1].obj else { return .void }
                    let n = try vm.callVirtual(l, "size", "()I").int
                    for i in 0..<n {
                        if let c = try vm.callVirtual(l, "get", "(I)Ljava/lang/Object;", [.i(i)]).obj {
                            if list { p(a[0]).channels.append(c) } else { p(a[0]).groups.append(c) }
                        }
                    }
                    return .void
                }
            }
            func list(_ vm: VM, _ items: [JObject]) throws -> Value {
                let l = try vm.new("Ljava/util/ArrayList;"); try vm.callVirtual(l, "<init>", "()V")
                for o in items { _ = try vm.callVirtual(l, "add", "(Ljava/lang/Object;)Z", [.ref(o)]) }
                return .ref(l)
            }
            d.m("getNotificationChannels()Ljava/util/List;") { vm, a in try list(vm, p(a[0]).channels) }
            d.m("getNotificationChannelGroups()Ljava/util/List;") { vm, a in try list(vm, p(a[0]).groups) }
            d.m("getNotificationChannel(\(S))\(CH)") { vm, a in
                let id = vm.str(a[1])
                for c in p(a[0]).channels where try vm.str(vm.callVirtual(c, "getId", "()\(S)")) == id { return .ref(c) }
                return .null
            }
            d.m("getActiveNotifications()[Landroid/service/notification/StatusBarNotification;") { vm, _ in
                .ref(try vm.newArray("[Landroid/service/notification/StatusBarNotification;", 0))
            }
        }
        // AudioManager: a quiet device in normal ringer mode; focus requests are granted
        fw.define("Landroid/media/AudioManager;", "Ljava/lang/Object;") { d in
            for (sig, v) in [("getRingerMode()I", 2), ("getMode()I", 0), ("getStreamVolume(I)I", 5), ("getStreamMaxVolume(I)I", 15),
                             ("getStreamMinVolume(I)I", 0), ("isMusicActive()Z", 0), ("isSpeakerphoneOn()Z", 0), ("isMicrophoneMute()Z", 0),
                             ("isStreamMute(I)Z", 0), ("isWiredHeadsetOn()Z", 0), ("isBluetoothA2dpOn()Z", 0), ("isBluetoothScoOn()Z", 0),
                             ("requestAudioFocus(Landroid/media/AudioManager$OnAudioFocusChangeListener;II)I", 1),
                             ("requestAudioFocus(Landroid/media/AudioFocusRequest;)I", 1),
                             ("abandonAudioFocus(Landroid/media/AudioManager$OnAudioFocusChangeListener;)I", 1),
                             ("abandonAudioFocusRequest(Landroid/media/AudioFocusRequest;)I", 1)] {
                d.m(sig) { _, _ in sig.hasSuffix("Z") ? .z(v != 0) : .i(Int32(v)) }
            }
            d.m("getDevices(I)[Landroid/media/AudioDeviceInfo;") { vm, _ in .ref(try vm.newArray("[Landroid/media/AudioDeviceInfo;", 0)) }
            d.m("getProperty(Ljava/lang/String;)Ljava/lang/String;") { _, _ in .null }
            d.noop("setStreamVolume(III)V", "adjustStreamVolume(III)V", "setSpeakerphoneOn(Z)V", "setMode(I)V",
                   "registerAudioDeviceCallback(Landroid/media/AudioDeviceCallback;Landroid/os/Handler;)V",
                   "unregisterAudioDeviceCallback(Landroid/media/AudioDeviceCallback;)V")
        }
        let SP = "Landroid/media/SoundPool;", SPB = "Landroid/media/SoundPool$Builder;", L = "Landroid/media/SoundPool$OnLoadCompleteListener;"
        final class Pool { var next: Int32 = 1; var listener: JObject? }
        fw.interface(L, "onLoadComplete(\(SP)II)V")
        fw.define(SP, "Ljava/lang/Object;") { d in
            d.peer = { Pool() }
            func p(_ v: Value) -> Pool { v.obj!.peer as! Pool }
            d.noop("<init>(III)V", "release()V", "pause(I)V", "resume(I)V", "stop(I)V", "autoPause()V", "autoResume()V",
                   "setVolume(IFF)V", "setRate(IF)V", "setLoop(II)V", "setPriority(II)V")
            d.m("setOnLoadCompleteListener(\(L))V") { _, a in p(a[0]).listener = a[1].obj; return .void }
            func load(_ vm: VM, _ a: [Value]) -> Value {
                let pool = p(a[0]); let id = pool.next; pool.next += 1
                if let l = pool.listener, let me = a[0].obj {
                    DispatchQueue.main.async { [weak host = vm.host] in
                        host?.dispatch("SoundPool.onLoadComplete") { vm in try vm.callVirtual(l, "onLoadComplete", "(\(SP)II)V", [.ref(me), .i(id), .i(0)]) }
                    }
                }
                return .i(id)
            }
            for sig in ["load(Landroid/content/Context;II)I", "load(\(S)I)I", "load(Landroid/content/res/AssetFileDescriptor;I)I",
                        "load(Ljava/io/FileDescriptor;JJI)I"] {
                d.m(sig) { vm, a in load(vm, a) }
            }
            d.m("unload(I)Z") { _, _ in .z(true) }
            d.m("play(IFFIIF)I") { _, _ in .i(0) }   // 0: not playing (no audio output here)
        }
        fw.define(SPB, "Ljava/lang/Object;") { d in
            d.noop("<init>()V")
            d.m("setMaxStreams(I)\(SPB)") { _, a in a[0] }
            d.m("setAudioAttributes(Landroid/media/AudioAttributes;)\(SPB)") { _, a in a[0] }
            d.m("setContext(Landroid/content/Context;)\(SPB)") { _, a in a[0] }
            d.m("build()\(SP)") { vm, _ in .ref(try vm.new(SP)) }
        }
        // Apache's legacy verifier (apps still construct it): the platform's default hostname check
        fw.define("Lorg/apache/http/conn/ssl/BrowserCompatHostnameVerifier;", "Ljava/lang/Object;",
                  interfaces: ["Ljavax/net/ssl/HostnameVerifier;"]) { d in
            d.noop("<init>()V")
            d.m("verify(\(S)Ljavax/net/ssl/SSLSession;)Z") { vm, a in
                guard let v = try vm.callStatic(try vm.cls("Ljavax/net/ssl/HttpsURLConnection;"), "getDefaultHostnameVerifier",
                                                "()Ljavax/net/ssl/HostnameVerifier;").obj else { return .z(false) }
                return try vm.callVirtual(v, "verify", "(\(S)Ljavax/net/ssl/SSLSession;)Z", [a[1], a[2]])
            }
            d.m("toString()\(S)") { vm, _ in vm.jstr("BROWSER_COMPATIBLE") }
        }
    }

    /// The remaining system services: each a bridge whose missing methods take quiet defaults (AndroidViewExtras.lenient),
    /// with the answers that matter spelled out: no accessibility service, no keyboard shown, an empty clipboard, no vibrator.
    static func moreServices(_ fw: Framework) {
        let O = "Ljava/lang/Object;", L = "Ljava/util/List;"
        func list(_ vm: VM) throws -> Value { let l = try vm.new("Ljava/util/ArrayList;"); try vm.callVirtual(l, "<init>", "()V"); return .ref(l) }
        for (_, cls) in extraServices {
            fw.define(cls, O) { d in
                d.peer = { ServicePeer() }
                switch cls {
                case "Landroid/view/accessibility/AccessibilityManager;":
                    d.m("getEnabledAccessibilityServiceList(I)\(L)") { vm, _ in try list(vm) }
                    d.m("getInstalledAccessibilityServiceList()\(L)") { vm, _ in try list(vm) }
                    d.m("getRecommendedTimeoutMillis(II)I") { _, a in a[1] }
                    for sig in ["addAccessibilityStateChangeListener(Landroid/view/accessibility/AccessibilityManager$AccessibilityStateChangeListener;)Z",
                                "addTouchExplorationStateChangeListener(Landroid/view/accessibility/AccessibilityManager$TouchExplorationStateChangeListener;)Z",
                                "removeAccessibilityStateChangeListener(Landroid/view/accessibility/AccessibilityManager$AccessibilityStateChangeListener;)Z",
                                "removeTouchExplorationStateChangeListener(Landroid/view/accessibility/AccessibilityManager$TouchExplorationStateChangeListener;)Z"] {
                        d.m(sig) { _, _ in .z(true) }
                    }
                case "Landroid/view/inputmethod/InputMethodManager;":
                    for sig in ["hideSoftInputFromWindow(Landroid/os/IBinder;I)Z", "hideSoftInputFromWindow(Landroid/os/IBinder;ILandroid/os/ResultReceiver;)Z",
                                "showSoftInput(Landroid/view/View;I)Z", "showSoftInput(Landroid/view/View;ILandroid/os/ResultReceiver;)Z"] {
                        d.m(sig) { _, _ in .z(true) }
                    }
                    d.m("getEnabledInputMethodList()\(L)") { vm, _ in try list(vm) }
                    d.m("getInputMethodList()\(L)") { vm, _ in try list(vm) }
                case "Landroid/content/ClipboardManager;":
                    d.m("setPrimaryClip(Landroid/content/ClipData;)V") { _, a in (a[0].obj?.peer as? ServicePeer)?.props["primaryClip"] = a[1]; return .void }
                    d.m("getPrimaryClip()Landroid/content/ClipData;") { _, a in (a[0].obj?.peer as? ServicePeer)?.props["primaryClip"] ?? .null }
                    d.m("hasPrimaryClip()Z") { _, a in .z((a[0].obj?.peer as? ServicePeer)?.props["primaryClip"]?.obj != nil) }
                case "Landroid/hardware/display/DisplayManager;":
                    func display(_ vm: VM) throws -> JObject? {
                        if let o = vm.singletons["display"] { return o }
                        let o = try vm.new(DISPLAY); vm.singletons["display"] = o; return o
                    }
                    d.m("getDisplay(I)\(DISPLAY)") { vm, a in a[1].int == 0 ? .ref(try display(vm)) : .null }
                    d.m("getDisplays()[\(DISPLAY)") { vm, _ in
                        let arr = try vm.newArray("[\(DISPLAY)", 1); arr.refs[0] = try display(vm); return .ref(arr)
                    }
                    d.m("getDisplays(Ljava/lang/String;)[\(DISPLAY)") { vm, _ in
                        let arr = try vm.newArray("[\(DISPLAY)", 1); arr.refs[0] = try display(vm); return .ref(arr)
                    }
                case "Landroid/hardware/biometrics/BiometricManager;":
                    d.m("canAuthenticate()I") { _, _ in .i(12) }    // BIOMETRIC_ERROR_NO_HARDWARE
                    d.m("canAuthenticate(I)I") { _, _ in .i(12) }
                case "Landroid/os/UserManager;":
                    d.m("isUserUnlocked()Z") { _, _ in .z(true) }
                    d.m("isUserRunning(Landroid/os/UserHandle;)Z") { _, _ in .z(true) }
                    d.m("getUserProfiles()\(L)") { vm, _ in try list(vm) }
                    d.m("getApplicationRestrictions(Ljava/lang/String;)Landroid/os/Bundle;") { vm, _ in .ref(try AndroidUtil.newBundle(vm)) }
                    d.m("getUserRestrictions()Landroid/os/Bundle;") { vm, _ in .ref(try AndroidUtil.newBundle(vm)) }
                case "Landroid/app/UiModeManager;":
                    d.m("getCurrentModeType()I") { _, _ in .i(1) }   // UI_MODE_TYPE_NORMAL
                    d.m("getNightMode()I") { _, _ in .i(1) }         // MODE_NIGHT_NO
                case "Landroid/os/BatteryManager;":
                    d.m("getIntProperty(I)I") { _, a in .i(a[1].int == 4 ? 100 : 0) }   // BATTERY_PROPERTY_CAPACITY
                    d.m("isCharging()Z") { _, _ in .z(true) }
                case "Landroid/accounts/AccountManager;":
                    d.m("getAccounts()[Landroid/accounts/Account;") { vm, _ in .ref(try vm.newArray("[Landroid/accounts/Account;", 0)) }
                    d.m("getAccountsByType(Ljava/lang/String;)[Landroid/accounts/Account;") { vm, _ in .ref(try vm.newArray("[Landroid/accounts/Account;", 0)) }
                default: break
                }
            }
            AndroidViewExtras.lenientClasses.insert(cls)
        }
    }

    /// android.os.FileUtils (hidden): the permission and sync helpers SQLiteOpenHelper and others call.
    static func fileUtils(_ fw: Framework) {
        fw.define("Landroid/os/FileUtils;", "Ljava/lang/Object;") { d in
            d.s("setPermissions(Ljava/lang/String;III)I") { vm, a in
                .i(chmod(vm.str(a[0]) ?? "", mode_t(a[1].int & 0o7777)) == 0 ? 0 : errno)
            }
            d.s("setPermissions(Ljava/io/File;III)I") { vm, a in
                let path = try a[0].obj.map { try vm.toJavaString(try vm.callVirtual($0, "getPath", "()Ljava/lang/String;").obj) } ?? ""
                return .i(chmod(path, mode_t(a[1].int & 0o7777)) == 0 ? 0 : errno)
            }
            d.s("sync(Ljava/io/FileOutputStream;)Z") { _, _ in .z(true) }
        }
    }

    /// android.os.StatFs over statfs(2) of the app's sandbox volume.
    static func statFs(_ fw: Framework) {
        fileUtils(fw)
        moreServices(fw)
        // dev.apkweb.os.StrictModeHost: framework.dex's StrictMode keeps the per-thread policy mask here
        fw.define("Ldev/apkweb/os/StrictModeHost;", "Ljava/lang/Object;") { d in
            d.s("setThreadStrictModePolicy(I)V") { vm, a in StrictModeMasks.set(vm, a[0].int); return .void }
            d.s("getCurrentAnimationsCount()I") { _, _ in .i(0) }
            d.s("isConfigurationContext(Landroid/content/Context;)Z") { _, a in .z(a[0].obj != nil) }
        }
        notificationsAndSound(fw)
        contentResolver(fw)
        networkRequests(fw)
        final class Peer { var bsize: Int64 = 4096, blocks: Int64 = 0, bfree: Int64 = 0, bavail: Int64 = 0 }
        fw.define("Landroid/os/StatFs;", "Ljava/lang/Object;") { d in
            d.peer = { Peer() }
            func p(_ v: Value) -> Peer { v.obj!.peer as! Peer }
            func restat(_ vm: VM, _ a: [Value]) throws {
                let path = vm.str(a[1]) ?? "/"
                var s = statfs()
                guard statfs(path, &s) == 0 || statfs(NSHomeDirectory(), &s) == 0 else {
                    throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "Invalid path: \(path)")
                }
                let x = p(a[0])
                x.bsize = Int64(s.f_bsize); x.blocks = Int64(s.f_blocks); x.bfree = Int64(s.f_bfree); x.bavail = Int64(s.f_bavail)
            }
            d.m("<init>(Ljava/lang/String;)V") { vm, a in try restat(vm, a); return .void }
            d.m("restat(Ljava/lang/String;)V") { vm, a in try restat(vm, a); return .void }
            d.m("getBlockSizeLong()J") { _, a in .j(p(a[0]).bsize) }
            d.m("getBlockCountLong()J") { _, a in .j(p(a[0]).blocks) }
            d.m("getFreeBlocksLong()J") { _, a in .j(p(a[0]).bfree) }
            d.m("getAvailableBlocksLong()J") { _, a in .j(p(a[0]).bavail) }
            d.m("getBlockSize()I") { _, a in .i(Int32(clamping: p(a[0]).bsize)) }
            d.m("getBlockCount()I") { _, a in .i(Int32(clamping: p(a[0]).blocks)) }
            d.m("getFreeBlocks()I") { _, a in .i(Int32(clamping: p(a[0]).bfree)) }
            d.m("getAvailableBlocks()I") { _, a in .i(Int32(clamping: p(a[0]).bavail)) }
            d.m("getTotalBytes()J") { _, a in .j(p(a[0]).blocks * p(a[0]).bsize) }
            d.m("getFreeBytes()J") { _, a in .j(p(a[0]).bfree * p(a[0]).bsize) }
            d.m("getAvailableBytes()J") { _, a in .j(p(a[0]).bavail * p(a[0]).bsize) }
        }
    }
}

/// The StrictMode thread policy mask of each Java thread (BlockGuard reads it back through StrictMode).
enum StrictModeMasks {
    private static let lock = NSLock()
    private static var masks: [Int64: Int32] = [:]
    static func set(_ vm: VM, _ m: Int32) { lock.lock(); masks[vm.threads.current.id] = m; lock.unlock() }
    static func get(_ vm: VM) -> Int32 { lock.lock(); defer { lock.unlock() }; return masks[vm.threads.current.id] ?? 0 }
}

/// Peer of the quiet service bridges: setters land here and getters read them back (AndroidViewExtras.lenient).
final class ServicePeer: PropBag { var props: [String: Value] = [:] }
