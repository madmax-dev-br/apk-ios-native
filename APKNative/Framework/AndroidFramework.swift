import UIKit

/// android.* bridges. Views are backed by native AView peers (UIKit); app classes extend them like any Java class.
enum AndroidFramework {
    static let CTX = "Landroid/content/Context;", VIEW = "Landroid/view/View;", CS = "Ljava/lang/CharSequence;"
    static let ATTRS = "Landroid/util/AttributeSet;"

    final class ActivityPeer { var intent: JObject?; weak var record: AndroidHost.ActivityRecord?; var title: String?; var callbacks: [JObject] = [] }
    final class HandlerPeer {
        var callback: JObject?
        var looper: JObject?          // nil: the main looper
        struct Pending { let id: Int; let runnable: JObject?; let message: JObject?; let token: JObject? }
        var pending: [Pending] = []
        var nextId = 0
    }
    final class ToastPeer { var text = ""; var long = false }

    static func register(_ fw: Framework) {
        registerContext(fw)
        registerViews(fw)
        registerOS(fw)
        registerMisc(fw)
        registerContent(fw)
        Binders.register(fw)
        TrafficStatsBridge.register(fw)
    }

    // MARK: - Context, Application, Activity, Intent, Bundle, Resources

    static func registerContext(_ fw: Framework) {
        fw.define(CTX, "Ljava/lang/Object;") { d in
            d.noop("<init>()V")
            d.m("getApplicationContext()Landroid/content/Context;") { vm, _ in .ref(vm.host?.application) }
            d.m("getPackageName()Ljava/lang/String;") { vm, _ in vm.jstr(vm.apk.packageName) }
            d.m("getOpPackageName()Ljava/lang/String;") { vm, _ in vm.jstr(vm.apk.packageName) }
            // one storage area: device-protected storage is the same directory, the context itself
            d.noop("setTheme(I)V")
            d.m("getColor(I)I") { vm, a in .i(try resColor(vm, a[1].int)) }
            d.m("getColorStateList(I)Landroid/content/res/ColorStateList;") { vm, a in
                try vm.callStatic(vm.cls("Landroid/content/res/ColorStateList;"), "valueOf", "(I)Landroid/content/res/ColorStateList;",
                                  [.i(try resColor(vm, a[1].int))])
            }
            d.m("isDeviceProtectedStorage()Z") { _, _ in .z(false) }
            d.m("isCredentialProtectedStorage()Z") { _, _ in .z(true) }
            d.m("createDeviceProtectedStorageContext()Landroid/content/Context;") { _, a in .ref(a[0].obj) }
            d.m("moveDatabaseFrom(Landroid/content/Context;Ljava/lang/String;)Z") { _, _ in .z(true) }
            d.m("moveSharedPreferencesFrom(Landroid/content/Context;Ljava/lang/String;)Z") { _, _ in .z(true) }
            d.m("isRestricted()Z") { _, _ in .z(false) }
            d.m("getAttributionTag()Ljava/lang/String;") { _, _ in .null }
            d.m("getAttributionSource()Landroid/content/AttributionSource;") { _, _ in .null }
            d.m("getMainExecutor()Ljava/util/concurrent/Executor;") { vm, _ in
                if let e = vm.singletons["mainExecutor"] { return .ref(e) }
                let e = try vm.new("Lapknative/MainExecutor;"); vm.singletons["mainExecutor"] = e; return .ref(e)
            }
            d.m("getPackageManager()Landroid/content/pm/PackageManager;") { vm, _ in .ref(try AndroidPackages.packageManager(vm)) }
            d.m("getApplicationInfo()Landroid/content/pm/ApplicationInfo;") { vm, _ in .ref(try AndroidPackages.applicationInfo(vm)) }
            // storage: real directories under Application Support/android/<package>/ (the app's /data/data/<package>)
            let F = "Ljava/io/File;"
            for (name, sub) in [("getFilesDir", "files"), ("getCacheDir", "cache"), ("getCodeCacheDir", "code_cache"),
                                ("getNoBackupFilesDir", "no_backup"), ("getDataDir", ""), ("getObbDir", "obb"),
                                ("getExternalCacheDir", "external/cache")] {
                d.m("\(name)()\(F)") { vm, _ in .ref(try file(vm, dataDir(vm, sub))) }
            }
            d.m("getDir(Ljava/lang/String;I)\(F)") { vm, a in .ref(try file(vm, dataDir(vm, "app_" + (vm.str(a[1]) ?? "")))) }
            d.m("getDatabasePath(Ljava/lang/String;)\(F)") { vm, a in
                let n = vm.str(a[1]) ?? ""
                return .ref(try file(vm, n.hasPrefix("/") ? n : dataDir(vm, "databases") + "/" + n))
            }
            d.m("getExternalFilesDir(Ljava/lang/String;)\(F)") { vm, a in
                .ref(try file(vm, dataDir(vm, "external/files" + (vm.str(a[1]).map { "/" + $0 } ?? ""))))
            }
            d.m("getExternalFilesDirs(Ljava/lang/String;)[\(F)") { vm, a in
                let arr = try vm.newArray("[\(F)", 1)
                arr.refs[0] = try file(vm, dataDir(vm, "external/files" + (vm.str(a[1]).map { "/" + $0 } ?? "")))
                return .ref(arr)
            }
            d.m("getExternalCacheDirs()[\(F)") { vm, _ in
                let arr = try vm.newArray("[\(F)", 1); arr.refs[0] = try file(vm, dataDir(vm, "external/cache")); return .ref(arr)
            }
            d.m("fileList()[Ljava/lang/String;") { vm, _ in
                let names = (try? FileManager.default.contentsOfDirectory(atPath: dataDir(vm, "files"))) ?? []
                let arr = try vm.newArray("[Ljava/lang/String;", names.count)
                for (i, n) in names.enumerated() { arr.refs[i] = vm.string(n) }
                return .ref(arr)
            }
            d.m("deleteFile(Ljava/lang/String;)Z") { vm, a in
                .z((try? FileManager.default.removeItem(atPath: dataDir(vm, "files") + "/" + (vm.str(a[1]) ?? ""))) != nil)
            }
            // files/ streams and paths (ContextImpl.openFileInput / openFileOutput / getFileStreamPath; ported from apk-browser-lab).
            // A name with a path separator is refused as on Android; a missing file throws FileNotFoundException from FileInputStream.
            func fileName(_ vm: VM, _ v: Value) throws -> String {
                guard let n = vm.str(v) else { throw try vm.npe("name") }
                if n.contains("/") { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "File \(n) contains a path separator") }
                return n
            }
            d.m("getFileStreamPath(Ljava/lang/String;)\(F)") { vm, a in .ref(try file(vm, dataDir(vm, "files") + "/" + fileName(vm, a[1]))) }
            d.m("openFileInput(Ljava/lang/String;)Ljava/io/FileInputStream;") { vm, a in
                let f = try file(vm, dataDir(vm, "files") + "/" + fileName(vm, a[1]))
                let s = try vm.new("Ljava/io/FileInputStream;")
                try vm.callVirtual(s, "<init>", "(\(F))V", [.ref(f)])
                return .ref(s)
            }
            d.m("openFileOutput(Ljava/lang/String;I)Ljava/io/FileOutputStream;") { vm, a in
                let mode = a[2].int
                if mode & 3 != 0 { throw try vm.javaException("Ljava/lang/SecurityException;", "MODE_WORLD_READABLE no longer supported") }
                let f = try file(vm, dataDir(vm, "files") + "/" + fileName(vm, a[1]))
                let s = try vm.new("Ljava/io/FileOutputStream;")
                try vm.callVirtual(s, "<init>", "(\(F)Z)V", [.ref(f), .z(mode & 0x8000 != 0)])   // MODE_APPEND
                return .ref(s)
            }
            d.m("getSharedPreferencesPath(Ljava/lang/String;)\(F)") { vm, a in
                .ref(try file(vm, dataDir(vm, "shared_prefs") + "/" + (vm.str(a[1]) ?? "null") + ".xml"))
            }
            for name in ["getObbDirs", "getExternalMediaDirs"] {
                d.m("\(name)()[\(F)") { vm, _ in
                    let arr = try vm.newArray("[\(F)", 1)
                    arr.refs[0] = try file(vm, dataDir(vm, name == "getObbDirs" ? "obb" : "external/media"))
                    return .ref(arr)
                }
            }
            // databases/: the framework's own SQLiteDatabase opens them (ContextImpl.openOrCreateDatabase / deleteDatabase)
            let DB = "Landroid/database/sqlite/SQLiteDatabase;", CF = "Landroid/database/sqlite/SQLiteDatabase$CursorFactory;",
                EH = "Landroid/database/DatabaseErrorHandler;"
            func dbPath(_ vm: VM, _ v: Value) -> String {
                let n = vm.str(v) ?? ""
                return n.hasPrefix("/") ? n : dataDir(vm, "databases") + "/" + n
            }
            func openDB(_ vm: VM, _ a: [Value], _ handler: Value) throws -> Value {
                var flags: Int32 = 0x10000000                                    // CREATE_IF_NECESSARY
                if a[2].int & 0x8 != 0 { flags |= 0x20000000 }                    // ENABLE_WRITE_AHEAD_LOGGING
                if a[2].int & 0x10 != 0 { flags |= 0x10 }                         // NO_LOCALIZED_COLLATORS
                return try vm.callStatic(vm.cls(DB), "openDatabase", "(Ljava/lang/String;\(CF)I\(EH))\(DB)",
                                         [vm.jstr(dbPath(vm, a[1])), a[3], .i(flags), handler])
            }
            d.m("openOrCreateDatabase(Ljava/lang/String;I\(CF))\(DB)") { vm, a in try openDB(vm, a, .null) }
            d.m("openOrCreateDatabase(Ljava/lang/String;I\(CF)\(EH))\(DB)") { vm, a in try openDB(vm, a, a[4]) }
            d.m("deleteDatabase(Ljava/lang/String;)Z") { vm, a in
                try vm.callStatic(vm.cls(DB), "deleteDatabase", "(\(F))Z", [.ref(try file(vm, dbPath(vm, a[1])))])
            }
            d.m("databaseList()[Ljava/lang/String;") { vm, _ in
                let names = (try? FileManager.default.contentsOfDirectory(atPath: dataDir(vm, "databases"))) ?? []
                let arr = try vm.newArray("[Ljava/lang/String;", names.count)
                for (i, n) in names.enumerated() { arr.refs[i] = vm.string(n) }
                return .ref(arr)
            }
            d.m("getPackageCodePath()Ljava/lang/String;") { vm, _ in vm.jstr("/data/app/\(vm.apk.packageName)/base.apk") }
            d.m("getPackageResourcePath()Ljava/lang/String;") { vm, _ in vm.jstr("/data/app/\(vm.apk.packageName)/base.apk") }
            d.m("getString(I)Ljava/lang/String;") { vm, a in vm.jstr(try resString(vm, a[1].int)) }
            d.m("getText(I)Ljava/lang/CharSequence;") { vm, a in vm.jstr(try resString(vm, a[1].int)) }
            d.m("getString(I[Ljava/lang/Object;)Ljava/lang/String;") { vm, a in
                vm.jstr(try javaFormat(vm, try resString(vm, a[1].int), a[2].obj as? JArray))
            }
            d.m("getResources()Landroid/content/res/Resources;") { vm, _ in .ref(try vm.new("Landroid/content/res/Resources;")) }
            d.m("getMainLooper()Landroid/os/Looper;") { vm, _ in try mainLooper(vm) }
            d.m("getSystemService(Ljava/lang/String;)Ljava/lang/Object;") { vm, a in
                throw VMFailure.unimplemented("Context.getSystemService(\"\(vm.str(a[1]) ?? "")\")")
            }
        }
        // Activity, Application, Service and ContentProvider are ComponentCallbacks2 (Koin's `by inject()` casts to ComponentCallbacks)
        fw.interface("Landroid/content/ComponentCallbacks;", "onConfigurationChanged(Landroid/content/res/Configuration;)V", "onLowMemory()V")
        fw.interface("Landroid/content/ComponentCallbacks2;", extends: ["Landroid/content/ComponentCallbacks;"], "onTrimMemory(I)V")
        fw.define("Landroid/content/ContextWrapper;", CTX) { d in
            d.noop("<init>(Landroid/content/Context;)V", "attachBaseContext(Landroid/content/Context;)V")
            d.m("getBaseContext()Landroid/content/Context;") { _, a in a[0] }
        }
        fw.define("Landroid/view/ContextThemeWrapper;", "Landroid/content/ContextWrapper;") { d in d.noop("<init>()V", "setTheme(I)V") }
        fw.define("Landroid/app/Application;", "Landroid/content/ContextWrapper;", interfaces: ["Landroid/content/ComponentCallbacks2;"]) { d in
            d.noop("<init>()V", "onCreate()V", "onTerminate()V", "onLowMemory()V", "onTrimMemory(I)V",
                   "onConfigurationChanged(Landroid/content/res/Configuration;)V",
                   "unregisterActivityLifecycleCallbacks(Landroid/app/Application$ActivityLifecycleCallbacks;)V",
                   "registerComponentCallbacks(Landroid/content/ComponentCallbacks;)V",
                   "unregisterComponentCallbacks(Landroid/content/ComponentCallbacks;)V",
                   "registerOnProvideAssistDataListener(Landroid/app/Application$OnProvideAssistDataListener;)V")
            d.m("getApplicationContext()Landroid/content/Context;") { _, a in a[0] }
            // kept so the host can tell them about activities (onActivityCreated...) once that lifecycle is wired
            d.m("registerActivityLifecycleCallbacks(Landroid/app/Application$ActivityLifecycleCallbacks;)V") { vm, a in
                if let cb = a[1].obj { vm.host?.lifecycleCallbacks.append(cb) }
                return .void
            }
            d.s("getProcessName()Ljava/lang/String;") { vm, _ in vm.jstr(vm.apk.packageName) }
        }
        fw.define("Landroid/app/Activity;", "Landroid/view/ContextThemeWrapper;", interfaces: ["Landroid/content/ComponentCallbacks2;"]) { d in
            d.noop("onConfigurationChanged(Landroid/content/res/Configuration;)V", "onLowMemory()V", "onTrimMemory(I)V")
            d.peer = { ActivityPeer() }
            func rec(_ v: Value) throws -> AndroidHost.ActivityRecord {
                guard let r = (v.obj?.peer as? ActivityPeer)?.record else { throw VMFailure(message: "Activity fora da pilha") }
                return r
            }
            d.noop("<init>()V", "onCreate(Landroid/os/Bundle;)V", "onStart()V", "onRestart()V", "onResume()V", "onPause()V", "onStop()V",
                   "onDestroy()V", "onPostCreate(Landroid/os/Bundle;)V", "onPostResume()V", "onSaveInstanceState(Landroid/os/Bundle;)V",
                   "onRestoreInstanceState(Landroid/os/Bundle;)V", "onNewIntent(Landroid/content/Intent;)V", "setTheme(I)V",
                   "overridePendingTransition(II)V", "onUserInteraction()V")
            d.m("setContentView(Landroid/view/View;)V") { vm, a in
                let w = try rec(a[0]).window
                w.removeAll()
                let v = try view(a[1])
                if v.lpObj == nil && v.lp == nil { v.lp = LayoutParams(width: LayoutParams.MATCH, height: LayoutParams.MATCH) }
                w.addChild(v)
                return .void
            }
            d.m("setContentView(I)V") { vm, a in
                let w = try rec(a[0]).window
                w.removeAll()
                _ = try LayoutInflaterBridge.inflate(vm, a[1].int, context: a[0].obj!, parent: w, attach: true)
                return .void
            }
            d.m("findViewById(I)Landroid/view/View;") { _, a in .ref(try rec(a[0]).window.findView(id: a[1].int)?.obj) }
            d.m("getApplication()Landroid/app/Application;") { vm, _ in .ref(vm.host?.application) }
            d.m("getIntent()Landroid/content/Intent;") { _, a in .ref((a[0].obj?.peer as? ActivityPeer)?.intent) }
            d.m("setIntent(Landroid/content/Intent;)V") { _, a in (a[0].obj?.peer as? ActivityPeer)?.intent = a[1].obj; return .void }
            d.m("startActivity(Landroid/content/Intent;)V") { vm, a in try startFromIntent(vm, a[1]); return .void }
            d.m("startActivityForResult(Landroid/content/Intent;I)V") { vm, a in try startFromIntent(vm, a[1]); return .void }
            d.m("finish()V") { vm, a in vm.host?.finish(a[0].obj!); return .void }
            d.m("onBackPressed()V") { vm, a in vm.host?.finish(a[0].obj!); return .void }
            d.m("isFinishing()Z") { _, a in .z((a[0].obj?.peer as? ActivityPeer)?.record?.finished ?? true) }
            d.m("setTitle(Ljava/lang/CharSequence;)V") { vm, a in (a[0].obj?.peer as? ActivityPeer)?.title = try vm.text(a[1]); return .void }
            d.m("setTitle(I)V") { vm, a in (a[0].obj?.peer as? ActivityPeer)?.title = try resString(vm, a[1].int); return .void }
            d.m("runOnUiThread(Ljava/lang/Runnable;)V") { vm, a in
                // on the UI thread it runs now; from another thread it is posted to the UI thread, as Activity does
                let runnable = a[1].obj!
                if vm.threads.current === vm.threads.main { try vm.callVirtual(runnable, "run", "()V") }
                else { let host = vm.host; DispatchQueue.main.async { host?.dispatch("runOnUiThread") { vm in try vm.callVirtual(runnable, "run", "()V") } } }
                return .void
            }
            d.m("getLayoutInflater()Landroid/view/LayoutInflater;") { vm, a in
                let i = try vm.new("Landroid/view/LayoutInflater;"); i.setRef("context", a[0].obj); return .ref(i)
            }
        }
        // Context.getMainExecutor: runs each task on the main looper, like Handler(mainLooper).post
        fw.define("Lapknative/MainExecutor;", "Ljava/lang/Object;", interfaces: ["Ljava/util/concurrent/Executor;"]) { d in
            d.m("execute(Ljava/lang/Runnable;)V") { vm, a in
                guard let r = a[1].obj else { throw try vm.npe("Executor.execute(null)") }
                schedule(vm, runnable: r, delayMs: 0, handler: nil); return .void
            }
        }
        fw.define("Landroid/view/LayoutInflater;", "Ljava/lang/Object;") { d in
            d.fields = [("context", CTX), ("factory", "Landroid/view/LayoutInflater$Factory;"), ("factory2", "Landroid/view/LayoutInflater$Factory2;")]
            // factories are stored (AppCompat installs one); this inflater builds native widgets and does not consult them yet
            d.m("getFactory()Landroid/view/LayoutInflater$Factory;") { _, a in .ref(a[0].obj!.ref("factory")) }
            d.m("getFactory2()Landroid/view/LayoutInflater$Factory2;") { _, a in .ref(a[0].obj!.ref("factory2")) }
            d.m("setFactory(Landroid/view/LayoutInflater$Factory;)V") { _, a in a[0].obj!.setRef("factory", a[1].obj); return .void }
            d.m("setFactory2(Landroid/view/LayoutInflater$Factory2;)V") { _, a in
                a[0].obj!.setRef("factory2", a[1].obj); a[0].obj!.setRef("factory", a[1].obj); return .void
            }
            d.m("getContext()\(CTX)") { _, a in .ref(a[0].obj!.ref("context")) }
            d.m("cloneInContext(\(CTX))Landroid/view/LayoutInflater;") { vm, a in
                let i = try vm.new("Landroid/view/LayoutInflater;"); i.setRef("context", a[1].obj)
                i.setRef("factory", a[0].obj!.ref("factory")); i.setRef("factory2", a[0].obj!.ref("factory2")); return .ref(i)
            }
            d.s("from(Landroid/content/Context;)Landroid/view/LayoutInflater;") { vm, a in
                let i = try vm.new("Landroid/view/LayoutInflater;"); i.setRef("context", a[0].obj); return .ref(i)
            }
            d.m("inflate(ILandroid/view/ViewGroup;)Landroid/view/View;") { vm, a in
                let parent = a[2].obj.flatMap { $0.peer as? AGroup }
                return .ref(try LayoutInflaterBridge.inflate(vm, a[1].int, context: a[0].obj!.ref("context")!, parent: parent, attach: parent != nil))
            }
            d.m("inflate(ILandroid/view/ViewGroup;Z)Landroid/view/View;") { vm, a in
                let parent = a[2].obj.flatMap { $0.peer as? AGroup }
                return .ref(try LayoutInflaterBridge.inflate(vm, a[1].int, context: a[0].obj!.ref("context")!, parent: parent, attach: a[3].bool))
            }
        }
        fw.define("Landroid/content/res/Resources;", "Ljava/lang/Object;") { d in
            d.m("getXml(I)Landroid/content/res/XmlResourceParser;") { vm, a in
                guard let p = try XmlParserBridge.open(vm, id: UInt32(bitPattern: a[1].int)) else { throw try notFound(vm, a[1].int) }
                return .ref(p)
            }
            d.m("getString(I)Ljava/lang/String;") { vm, a in vm.jstr(try resString(vm, a[1].int)) }
            d.m("getColor(I)I") { vm, a in .i(try resColor(vm, a[1].int)) }
            d.m("getColor(ILandroid/content/res/Resources$Theme;)I") { vm, a in .i(try resColor(vm, a[1].int)) }
            d.m("getDimension(I)F") { vm, a in
                guard let v = vm.apk.resources.resolve(UInt32(bitPattern: a[1].int)), v.type == ResValue.TYPE_DIMENSION else { throw try notFound(vm, a[1].int) }
                return .f(Float(v.dimensionDp))
            }
            d.m("getInteger(I)I") { vm, a in
                guard let v = vm.apk.resources.resolve(UInt32(bitPattern: a[1].int)) else { throw try notFound(vm, a[1].int) }
                return .i(Int32(bitPattern: v.data))
            }
            d.m("getBoolean(I)Z") { vm, a in
                guard let v = vm.apk.resources.resolve(UInt32(bitPattern: a[1].int)) else { throw try notFound(vm, a[1].int) }
                return .z(v.data != 0)
            }
            // dp = points here, so pixel sizes are the dp value (rounded as Android does: size at least 1 when nonzero)
            func dimension(_ vm: VM, _ id: Int32) throws -> Double {
                guard let v = vm.apk.resources.resolve(UInt32(bitPattern: id)), v.type == ResValue.TYPE_DIMENSION else { throw try notFound(vm, id) }
                return v.dimensionDp
            }
            d.m("getDimensionPixelSize(I)I") { vm, a in
                let f = try dimension(vm, a[1].int), r = Int32(f.rounded())
                return .i(r != 0 ? r : f == 0 ? 0 : f > 0 ? 1 : -1)
            }
            d.m("getDimensionPixelOffset(I)I") { vm, a in .i(Int32(try dimension(vm, a[1].int))) }
            d.m("getText(I)Ljava/lang/CharSequence;") { vm, a in vm.jstr(try resString(vm, a[1].int)) }
        }
    }

    /// The app's data directory (or a subdirectory of it), created on first use.
    static func dataDir(_ vm: VM, _ sub: String) -> String {
        let base = NSSearchPathForDirectoriesInDomains(.applicationSupportDirectory, .userDomainMask, true).first ?? NSTemporaryDirectory()
        var p = base + "/android/" + vm.apk.packageName
        if !sub.isEmpty { p += "/" + sub }
        try? FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true)
        return p
    }
    static func file(_ vm: VM, _ path: String) throws -> JObject {
        let f = try vm.new("Ljava/io/File;")
        try vm.callVirtual(f, "<init>", "(Ljava/lang/String;)V", [vm.jstr(path)])
        return f
    }

    static func notFound(_ vm: VM, _ id: Int32) throws -> JavaException {
        try vm.javaException("Landroid/content/res/Resources$NotFoundException;", String(format: "Resource ID #0x%x", id))
    }

    static func resString(_ vm: VM, _ id: Int32) throws -> String {
        guard let s = vm.apk.resources.string(UInt32(bitPattern: id)) else { throw try notFound(vm, id) }
        return s
    }

    static func resColor(_ vm: VM, _ id: Int32) throws -> Int32 {
        guard let v = vm.apk.resources.resolve(UInt32(bitPattern: id)), (0x1c...0x1f).contains(v.type) else { throw try notFound(vm, id) }
        return Int32(bitPattern: v.data)
    }

    /// String.format for the specifiers resource strings use (%s %d %1$s ...).
    static func javaFormat(_ vm: VM, _ fmt: String, _ args: JArray?) throws -> String {
        try JavaStrings.format(vm, fmt, args)
    }

    // MARK: - Views

    static func view(_ v: Value) throws -> AView {
        guard let o = v.obj, let p = o.peer as? AView else { throw VMFailure(message: "View sem peer nativo") }
        return p
    }

    static func registerViews(_ fw: Framework) {
        fw.interface("Landroid/view/View$OnClickListener;", "onClick(Landroid/view/View;)V")
        fw.interface("Landroid/view/View$OnLongClickListener;", "onLongClick(Landroid/view/View;)Z")
        fw.define("Lapknative/WindowToken;", interfaces: ["Landroid/os/IBinder;"]) { d in
            d.m("isBinderAlive()Z") { _, _ in .z(true) }
            d.m("pingBinder()Z") { _, _ in .z(true) }
        }
        fw.interface("Landroid/view/View$OnAttachStateChangeListener;", "onViewAttachedToWindow(Landroid/view/View;)V", "onViewDetachedFromWindow(Landroid/view/View;)V")
        fw.interface("Landroid/widget/CompoundButton$OnCheckedChangeListener;", "onCheckedChanged(Landroid/widget/CompoundButton;Z)V")
        // android.text (Editable, Spanned, SpannableStringBuilder, TextWatcher, Html) comes from the boot DEX as is.
        fw.interface(ATTRS)
        fw.interface("Landroid/view/ViewParent;", "onDescendantInvalidated(Landroid/view/View;Landroid/view/View;)V", "invalidateChild(Landroid/view/View;Landroid/graphics/Rect;)V")

        // android.view.View: the AView peer is created with the object; the constructor ties it to the object and host.
        func ctor(_ d: Framework.Def) {
            let attach: NativeFn = { vm, a in
                let v = try view(a[0]); v.obj = a[0].obj; v.host = vm.host; v.context = a[1].obj
                if a.count > 3, v.props["_defStyleAttr"] == nil { v.props["_defStyleAttr"] = a[3] }   // the most derived class's
                if a.count > 4, v.props["_defStyleRes"] == nil { v.props["_defStyleRes"] = a[4] }
                // View(Context, AttributeSet) reads android:id itself: subclasses (FragmentContainerView) use getId() in theirs
                if a.count > 2, v.id == -1 || v.id == 0, let el = a[2].obj?.peer as? XMLElement,
                   let idA = el.attributes.first(where: { $0.name == "id" && $0.namespace == XMLElement.androidNS }),
                   idA.value.type == ResValue.TYPE_REFERENCE {
                    v.id = Int32(bitPattern: idA.value.data)
                }
                return .void
            }
            d.m("<init>(\(CTX))V", attach)
            d.m("<init>(\(CTX)\(ATTRS))V", attach)
            d.m("<init>(\(CTX)\(ATTRS)I)V", attach)
            d.m("<init>(\(CTX)\(ATTRS)II)V", attach)
        }
        fw.define(VIEW, "Ljava/lang/Object;") { d in
            d.peer = { AView(kind: .view) }
            ctor(d)
            d.m("setOnClickListener(Landroid/view/View$OnClickListener;)V") { _, a in try view(a[0]).setClickListener(a[1].obj); return .void }
            d.m("getId()I") { _, a in .i(try view(a[0]).id) }
            d.m("getAutofillId()Landroid/view/autofill/AutofillId;") { vm, a in
                let v = try view(a[0])
                if let o = v.props["_autofillId"] { return o }
                let o = try vm.new("Landroid/view/autofill/AutofillId;")
                if let m = o.cls.findMethod("<init>(I)V") { _ = try vm.invoke(m, [.ref(o), .i(Int32(truncatingIfNeeded: ObjectIdentifier(v).hashValue & 0x3fff_ffff))]) }
                v.props["_autofillId"] = .ref(o); return .ref(o)
            }
            d.m("setId(I)V") { _, a in try view(a[0]).id = a[1].int; return .void }
            d.m("getVisibility()I") { _, a in .i(try view(a[0]).visibility) }
            d.m("setVisibility(I)V") { _, a in try view(a[0]).setVisibility(a[1].int); return .void }
            d.m("isEnabled()Z") { _, a in .z(try view(a[0]).enabled) }
            d.m("setEnabled(Z)V") { _, a in let v = try view(a[0]); v.enabled = a[1].bool; v.ui.alpha = a[1].bool ? 1 : 0.5; return .void }
            d.m("setPadding(IIII)V") { _, a in
                let v = try view(a[0]); v.padding = UIEdgeInsets(top: CGFloat(a[2].int), left: CGFloat(a[1].int), bottom: CGFloat(a[4].int), right: CGFloat(a[3].int)); v.changed(); return .void
            }
            d.m("setBackgroundColor(I)V") { _, a in try view(a[0]).setBackgroundColor(a[1].int); return .void }
            d.m("setAlpha(F)V") { _, a in try view(a[0]).ui.alpha = CGFloat(a[1].float); return .void }
            d.m("setMinimumHeight(I)V") { _, a in try view(a[0]).minSize.height = CGFloat(a[1].int); return .void }
            d.m("setMinimumWidth(I)V") { _, a in try view(a[0]).minSize.width = CGFloat(a[1].int); return .void }
            d.m("setLayoutParams(Landroid/view/ViewGroup$LayoutParams;)V") { _, a in let v = try view(a[0]); v.lpObj = a[1].obj; v.changed(); return .void }
            d.m("getLayoutParams()Landroid/view/ViewGroup$LayoutParams;") { vm, a in
                let v = try view(a[0])
                if v.lpObj == nil, let lp = v.lp { v.lpObj = try layoutParamsObject(vm, lp, parent: v.parent?.obj) }
                return .ref(v.lpObj)
            }
            d.m("getContext()Landroid/content/Context;") { _, a in .ref(try view(a[0]).context) }
            d.m("getParent()Landroid/view/ViewParent;") { _, a in .ref(try view(a[0]).parent?.obj) }
            d.m("setTag(Ljava/lang/Object;)V") { _, a in try view(a[0]).tag = a[1].obj; return .void }
            d.m("getTag()Ljava/lang/Object;") { _, a in .ref(try view(a[0]).tag) }
            d.m("performClick()Z") { _, a in let v = try view(a[0]); v.performClick(); return .z(v.clickListener != nil) }
            d.m("callOnClick()Z") { _, a in let v = try view(a[0]); v.performClick(); return .z(v.clickListener != nil) }
            d.m("findViewById(I)Landroid/view/View;") { _, a in .ref(try view(a[0]).findView(id: a[1].int)?.obj) }
            d.m("getWidth()I") { _, a in .i(Int32(try view(a[0]).ui.bounds.width)) }
            d.m("getHeight()I") { _, a in .i(Int32(try view(a[0]).ui.bounds.height)) }
            d.m("post(Ljava/lang/Runnable;)Z") { vm, a in schedule(vm, runnable: a[1].obj, delayMs: 0, handler: nil); return .z(true) }
            d.m("postDelayed(Ljava/lang/Runnable;J)Z") { vm, a in schedule(vm, runnable: a[1].obj, delayMs: a[2].long, handler: nil); return .z(true) }
            d.m("invalidate()V") { _, a in let v = try view(a[0]); if v.canvasView != nil { v.invalidateDrawing() } else { v.changed() }; return .void }
            for sig in ["invalidate(IIII)V", "invalidate(Landroid/graphics/Rect;)V", "postInvalidate()V", "postInvalidateOnAnimation()V", "postInvalidateDelayed(J)V"] {
                d.m(sig) { _, a in try view(a[0]).invalidateDrawing(); return .void }
            }
            d.m("isHardwareAccelerated()Z") { _, _ in .z(true) }
            d.m("requestLayout()V") { _, a in try view(a[0]).changed(); return .void }
            d.noop("setOnLongClickListener(Landroid/view/View$OnLongClickListener;)V", "setClickable(Z)V", "setFocusable(Z)V", "setElevation(F)V",
                   "setContentDescription(Ljava/lang/CharSequence;)V", "setTextAlignment(I)V", "setImportantForAccessibility(I)V",
                   "setSaveEnabled(Z)V", "setHapticFeedbackEnabled(Z)V", "requestFocus()Z", "setSelected(Z)V")
        }
        fw.define("Landroid/widget/TextView;", VIEW) { d in
            d.peer = { ATextView() }
            func t(_ v: Value) throws -> ATextView { try view(v) as! ATextView }
            d.m("setText(\(CS))V") { vm, a in try t(a[0]).setText(try vm.text(a[1]) ?? ""); return .void }
            d.m("setText(I)V") { vm, a in try t(a[0]).setText(try resString(vm, a[1].int)); return .void }
            d.m("getText()\(CS)") { vm, a in vm.jstr(try t(a[0]).text) }
            d.m("append(\(CS))V") { vm, a in let v = try t(a[0]); v.setText(v.text + (try vm.text(a[1]) ?? "")); return .void }
            d.m("length()I") { _, a in .i(Int32(try t(a[0]).text.utf16.count)) }
            d.m("getPaint()Landroid/text/TextPaint;") { vm, a in
                let v = try t(a[0])
                let p: JObject
                if let o = v.props["paint"]?.obj { p = o } else {
                    p = try vm.new("Landroid/text/TextPaint;"); _ = try vm.callVirtual(p, "<init>", "()V"); v.props["paint"] = .ref(p)
                }
                (p.peer as? PaintModel)?.textSize = Float(v.textSize)
                (p.peer as? PaintModel)?.props["bold"] = .z(v.bold)
                return .ref(p)
            }
            d.m("getTextSize()F") { _, a in .f(Float(try t(a[0]).textSize)) }
            d.m("setTextSize(F)V") { _, a in let v = try t(a[0]); v.textSize = CGFloat(a[1].float); v.style(); v.changed(); return .void }
            d.m("setTextSize(IF)V") { _, a in let v = try t(a[0]); v.textSize = CGFloat(a[2].float); v.style(); v.changed(); return .void }
            d.m("setTextColor(I)V") { _, a in let v = try t(a[0]); v.textColor = Theme.color(a[1].int); v.style(); return .void }
            d.m("setGravity(I)V") { _, a in let v = try t(a[0]); v.gravity = a[1].int; v.style(); v.changed(); return .void }
            d.m("setHint(\(CS))V") { vm, a in let v = try t(a[0]); v.hint = try vm.text(a[1]); v.style(); return .void }
            d.m("setAllCaps(Z)V") { _, a in let v = try t(a[0]); v.allCaps = a[1].bool; v.style(); v.changed(); return .void }
            d.noop("setSingleLine()V", "setSingleLine(Z)V", "setMaxLines(I)V", "setLines(I)V", "setEllipsize(Landroid/text/TextUtils$TruncateAt;)V",
                   "setTypeface(Landroid/graphics/Typeface;)V", "setTypeface(Landroid/graphics/Typeface;I)V", "setInputType(I)V", "setImeOptions(I)V")
        }
        fw.define("Landroid/widget/Button;", "Landroid/widget/TextView;") { d in d.peer = { AButton() } }
        fw.define("Landroid/widget/EditText;", "Landroid/widget/TextView;") { d in
            d.peer = { AEditText() }
            func e(_ v: Value) throws -> AEditText { try view(v) as! AEditText }
            d.m("getText()Landroid/text/Editable;") { vm, a in .ref(try editable(vm, try e(a[0]).text, owner: a[0].obj!)) }
            d.m("addTextChangedListener(Landroid/text/TextWatcher;)V") { _, a in if let w = a[1].obj { try e(a[0]).watchers.append(w) }; return .void }
            d.m("removeTextChangedListener(Landroid/text/TextWatcher;)V") { _, a in try e(a[0]).watchers.removeAll { $0 === a[1].obj }; return .void }
            d.noop("setSelection(I)V")
        }
        fw.define("Landroid/widget/CompoundButton;", "Landroid/widget/Button;") { d in
            d.peer = { ACompound(switchStyle: false) }
            func c(_ v: Value) throws -> ACompound { try view(v) as! ACompound }
            d.m("isChecked()Z") { _, a in .z(try c(a[0]).checked) }
            d.m("setChecked(Z)V") { _, a in try c(a[0]).setChecked(a[1].bool); return .void }
            d.m("toggle()V") { _, a in let v = try c(a[0]); v.setChecked(!v.checked); return .void }
            d.m("setOnCheckedChangeListener(Landroid/widget/CompoundButton$OnCheckedChangeListener;)V") { _, a in try c(a[0]).listener = a[1].obj; return .void }
        }
        fw.define("Landroid/widget/CheckBox;", "Landroid/widget/CompoundButton;") { d in d.peer = { ACompound(switchStyle: false) } }
        fw.define("Landroid/widget/Switch;", "Landroid/widget/CompoundButton;") { d in d.peer = { ACompound(switchStyle: true) } }
        fw.define("Landroid/widget/ProgressBar;", VIEW) { d in
            d.peer = { AProgress() }
            func p(_ v: Value) throws -> AProgress { try view(v) as! AProgress }
            d.m("setProgress(I)V") { _, a in let v = try p(a[0]); v.progress = min(max(0, a[1].int), v.max); return .void }
            d.m("getProgress()I") { _, a in .i(try p(a[0]).progress) }
            d.m("setMax(I)V") { _, a in try p(a[0]).max = a[1].int; return .void }
            d.m("getMax()I") { _, a in .i(try p(a[0]).max) }
            d.m("setIndeterminate(Z)V") { _, a in try p(a[0]).horizontal = !a[1].bool; return .void }
        }
        fw.define("Landroid/widget/ImageView;", VIEW) { d in
            d.peer = { AImage() }
            func im(_ v: Value) -> AImage? { v.obj?.peer as? AImage }
            let D = "Landroid/graphics/drawable/Drawable;"
            d.m("setImageDrawable(\(D))V") { _, a in im(a[0])?.drawable = a[1].obj; return .void }
            d.m("getDrawable()\(D)") { _, a in .ref(im(a[0])?.drawable) }
            d.m("setImageResource(I)V") { vm, a in
                guard let v = im(a[0]) else { return .void }
                v.drawable = a[1].int == 0 ? nil : try Drawables.resource(vm, a[1].int, view: v).obj; return .void
            }
            d.m("setImageBitmap(Landroid/graphics/Bitmap;)V") { vm, a in
                guard let v = im(a[0]) else { return .void }
                guard let b = a[1].obj else { v.drawable = nil; return .void }
                let o = try vm.new(Graphics.BITMAPD); try Graphics.superInit(vm, .ref(o))
                if let m = o.peer as? DrawableModel, let bm = b.peer as? Graphics.BitmapModel {
                    m.bitmap = b; m.image = bm.image; m.width = bm.width; m.height = bm.height
                }
                v.drawable = o; return .void
            }
            d.m("setImageURI(Landroid/net/Uri;)V") { _, _ in .void }
            d.m("setScaleType(Landroid/widget/ImageView$ScaleType;)V") { vm, a in
                if let st = a[1].obj { im(a[0])?.scaleType = try vm.callVirtual(st, "ordinal", "()I").int }; return .void
            }
            d.m("setAdjustViewBounds(Z)V") { _, a in im(a[0])?.adjustViewBounds = a[1].bool; return .void }
            d.m("getAdjustViewBounds()Z") { _, a in .z(im(a[0])?.adjustViewBounds ?? false) }
            d.m("setImageTintList(Landroid/content/res/ColorStateList;)V") { vm, a in
                im(a[0])?.tint = try a[1].obj.map { try vm.callVirtual($0, "getDefaultColor", "()I").int }; return .void
            }
            d.m("setColorFilter(I)V") { _, a in im(a[0])?.tint = a[1].int; return .void }
            d.m("setColorFilter(ILandroid/graphics/PorterDuff$Mode;)V") { _, a in im(a[0])?.tint = a[1].int; return .void }
            d.m("clearColorFilter()V") { _, a in im(a[0])?.tint = nil; return .void }
            d.m("setImageAlpha(I)V") { _, a in im(a[0])?.imageView.alpha = CGFloat(a[1].int) / 255; return .void }
            d.noop("setMaxWidth(I)V", "setMaxHeight(I)V", "setImageLevel(I)V", "setCropToPadding(Z)V", "setImageMatrix(Landroid/graphics/Matrix;)V")
        }
        fw.define("Landroid/widget/Space;", VIEW)

        // ViewGroup and layouts
        fw.define("Landroid/view/ViewGroup;", VIEW, interfaces: ["Landroid/view/ViewParent;"]) { d in
            d.peer = { AFrame() }
            func g(_ v: Value) throws -> AGroup { try view(v) as! AGroup }
            d.m("addView(\(VIEW))V") { _, a in try g(a[0]).addChild(try view(a[1])); return .void }
            d.m("addView(\(VIEW)I)V") { _, a in try g(a[0]).addChild(try view(a[1]), at: Int(a[2].int)); return .void }
            d.m("addView(\(VIEW)Landroid/view/ViewGroup$LayoutParams;)V") { _, a in
                let c = try view(a[1]); c.lpObj = a[2].obj; try g(a[0]).addChild(c); return .void
            }
            d.m("addView(\(VIEW)ILandroid/view/ViewGroup$LayoutParams;)V") { _, a in
                let c = try view(a[1]); c.lpObj = a[3].obj; try g(a[0]).addChild(c, at: Int(a[2].int)); return .void
            }
            d.m("addView(\(VIEW)II)V") { _, a in
                let c = try view(a[1]); c.lp = LayoutParams(width: a[2].int, height: a[3].int); try g(a[0]).addChild(c); return .void
            }
            d.m("removeView(\(VIEW))V") { _, a in try g(a[0]).removeChild(try view(a[1])); return .void }
            d.m("removeAllViews()V") { _, a in try g(a[0]).removeAll(); return .void }
            d.m("getChildCount()I") { _, a in .i(Int32(try g(a[0]).children.count)) }
            d.m("getChildAt(I)\(VIEW)") { _, a in
                let c = try g(a[0]).children; let i = Int(a[1].int); return .ref(i >= 0 && i < c.count ? c[i].obj : nil)
            }
            d.m("indexOfChild(\(VIEW))I") { _, a in
                guard let c = a[1].obj?.peer as? AView else { return .i(-1) }
                return .i(Int32(try g(a[0]).children.firstIndex { $0 === c } ?? -1))
            }
            let LPD = "Landroid/view/ViewGroup$LayoutParams;"
            func removeAt(_ a: [Value], _ i: Int, _ n: Int) throws {
                let gr = try g(a[0]); let c = gr.children
                for k in stride(from: min(i + n, c.count) - 1, through: max(i, 0), by: -1) { gr.removeChild(c[k]) }
            }
            d.m("removeViewAt(I)V") { _, a in try removeAt(a, Int(a[1].int), 1); return .void }
            d.m("removeViewInLayout(\(VIEW))V") { _, a in try g(a[0]).removeChild(try view(a[1])); return .void }
            d.m("removeViews(II)V") { _, a in try removeAt(a, Int(a[1].int), Int(a[2].int)); return .void }
            d.m("removeViewsInLayout(II)V") { _, a in try removeAt(a, Int(a[1].int), Int(a[2].int)); return .void }
            d.m("removeAllViewsInLayout()V") { _, a in try g(a[0]).removeAll(); return .void }
            d.m("detachViewFromParent(\(VIEW))V") { _, a in try g(a[0]).removeChild(try view(a[1])); return .void }
            d.m("detachViewFromParent(I)V") { _, a in try removeAt(a, Int(a[1].int), 1); return .void }
            d.m("detachViewsFromParent(II)V") { _, a in try removeAt(a, Int(a[1].int), Int(a[2].int)); return .void }
            d.m("detachAllViewsFromParent()V") { _, a in try g(a[0]).removeAll(); return .void }
            d.m("attachViewToParent(\(VIEW)I\(LPD))V") { _, a in
                let c = try view(a[1]); c.lpObj = a[3].obj; try g(a[0]).addChild(c, at: Int(a[2].int), notify: false); return .void
            }
            d.m("addViewInLayout(\(VIEW)I\(LPD))Z") { _, a in
                let c = try view(a[1]); c.lpObj = a[3].obj; try g(a[0]).addChild(c, at: Int(a[2].int)); return .z(true)
            }
            d.m("addViewInLayout(\(VIEW)I\(LPD)Z)Z") { _, a in
                let c = try view(a[1]); c.lpObj = a[3].obj; try g(a[0]).addChild(c, at: Int(a[2].int)); return .z(true)
            }
        }
        fw.define("Landroid/widget/LinearLayout;", "Landroid/view/ViewGroup;") { d in
            d.peer = { ALinear() }
            func l(_ v: Value) throws -> ALinear { try view(v) as! ALinear }
            d.m("setOrientation(I)V") { _, a in let v = try l(a[0]); v.vertical = a[1].int == 1; v.changed(); return .void }
            d.m("getOrientation()I") { _, a in .i(try l(a[0]).vertical ? 1 : 0) }
            d.m("setGravity(I)V") { _, a in let v = try l(a[0]); v.gravity = a[1].int; v.changed(); return .void }
            d.noop("setWeightSum(F)V", "setBaselineAligned(Z)V", "setShowDividers(I)V")
        }
        fw.define("Landroid/widget/FrameLayout;", "Landroid/view/ViewGroup;") { d in d.peer = { AFrame() } }
        fw.define("Landroid/widget/ScrollView;", "Landroid/widget/FrameLayout;") { d in
            d.peer = { AScroll() }
            d.noop("setFillViewport(Z)V", "fullScroll(I)Z", "smoothScrollTo(II)V", "scrollTo(II)V")
        }

        // Layout params: the fields apps read and write (ViewGroup.LayoutParams, MarginLayoutParams, LinearLayout/FrameLayout params).
        fw.define("Landroid/view/ViewGroup$LayoutParams;", "Ljava/lang/Object;") { d in
            d.fields = [("width", "I"), ("height", "I")]
            d.m("<init>(II)V") { _, a in a[0].obj!.setInt("width", a[1].int); a[0].obj!.setInt("height", a[2].int); return .void }
        }
        fw.define("Landroid/view/ViewGroup$MarginLayoutParams;", "Landroid/view/ViewGroup$LayoutParams;") { d in
            d.fields = [("leftMargin", "I"), ("topMargin", "I"), ("rightMargin", "I"), ("bottomMargin", "I")]
            d.m("<init>(II)V") { _, a in a[0].obj!.setInt("width", a[1].int); a[0].obj!.setInt("height", a[2].int); return .void }
            d.m("setMargins(IIII)V") { _, a in
                let o = a[0].obj!
                o.setInt("leftMargin", a[1].int); o.setInt("topMargin", a[2].int); o.setInt("rightMargin", a[3].int); o.setInt("bottomMargin", a[4].int)
                return .void
            }
        }
        fw.define("Landroid/widget/LinearLayout$LayoutParams;", "Landroid/view/ViewGroup$MarginLayoutParams;") { d in
            d.fields = [("weight", "F"), ("gravity", "I")]
            let initWH: NativeFn = { _, a in
                let o = a[0].obj!; o.setInt("width", a[1].int); o.setInt("height", a[2].int); o.setInt("gravity", -1)
                if a.count > 3 { o.prims[o.cls.instanceField("weight")!.slot] = Int64(Int32(bitPattern: a[3].float.bitPattern)) }
                return .void
            }
            d.m("<init>(II)V", initWH)
            d.m("<init>(IIF)V", initWH)
        }
        fw.define("Landroid/widget/FrameLayout$LayoutParams;", "Landroid/view/ViewGroup$MarginLayoutParams;") { d in
            d.fields = [("gravity", "I")]
            d.m("<init>(II)V") { _, a in let o = a[0].obj!; o.setInt("width", a[1].int); o.setInt("height", a[2].int); o.setInt("gravity", -1); return .void }
            d.m("<init>(III)V") { _, a in let o = a[0].obj!; o.setInt("width", a[1].int); o.setInt("height", a[2].int); o.setInt("gravity", a[3].int); return .void }
        }
    }

    static func editable(_ vm: VM, _ text: String, owner: JObject) throws -> JObject {
        let e = try vm.new("Landroid/text/SpannableStringBuilder;")
        _ = try vm.callVirtual(e, "<init>", "(Ljava/lang/CharSequence;)V", [.ref(vm.string(text))])
        return e
    }

    // MARK: - Looper, Handler, Message

    static func mainLooper(_ vm: VM) throws -> Value {
        let c = try vm.cls("Landroid/os/Looper;")
        try vm.ensureInit(c)
        return .ref(c.staticRefs[0])
    }

    /// The Java LayoutParams of a view whose params came from XML: the parent's own LayoutParams class (as
    /// generateLayoutParams makes it), else MarginLayoutParams; later reads and writes go through this object.
    static func layoutParamsObject(_ vm: VM, _ lp: LayoutParams, parent: JObject?) throws -> JObject {
        let o: JObject
        // A parent of the app's own makes its own kind (ConstraintLayout's carries its solver widget)
        if let p = parent, let m = p.cls.findMethod("generateDefaultLayoutParams()Landroid/view/ViewGroup$LayoutParams;"),
           !m.cls.isFramework, !VM.isPlatformName(m.cls.name), let made = try vm.invoke(m, [.ref(p)]).obj {
            o = made
            o.setInt("width", lp.width); o.setInt("height", lp.height)
        } else {
            var cls: JClass?
            var k = parent?.cls
            while let c = k, cls == nil {
                if let lc = try? vm.cls(String(c.name.dropLast()) + "$LayoutParams;"), !lc.isPhantom,
                   let m = lc.findMethod("<init>(II)V"), m.cls === lc || lc.isFramework { cls = lc }
                k = c.superclass
            }
            let c = try cls ?? vm.cls("Landroid/view/ViewGroup$MarginLayoutParams;")
            o = try vm.new(c)
            _ = try vm.invoke(c.findMethod("<init>(II)V")!, [.ref(o), .i(lp.width), .i(lp.height)])
        }
        let c = o.cls
        if c.instanceField("leftMargin") != nil {
            o.setInt("leftMargin", Int32(lp.margins.left)); o.setInt("topMargin", Int32(lp.margins.top))
            o.setInt("rightMargin", Int32(lp.margins.right)); o.setInt("bottomMargin", Int32(lp.margins.bottom))
        }
        if c.instanceField("weight") != nil { o.setInt("weight", Int32(bitPattern: Float(lp.weight).bitPattern)) }
        if c.instanceField("gravity") != nil, lp.gravity != -1 { o.setInt("gravity", lp.gravity) }
        return o
    }

    /// Posts work to the main thread's queue: Handler.post/postDelayed/sendMessage, View.post.
    static func schedule(_ vm: VM, runnable: JObject?, message: JObject? = nil, delayMs: Int64, handler: JObject?) {
        let hp = handler?.peer as? HandlerPeer
        let id = (hp?.nextId ?? 0)
        hp?.nextId += 1
        hp?.pending.append(.init(id: id, runnable: runnable, message: message, token: nil))
        let deliver = { [weak host = vm.host] in
            if let hp {
                guard hp.pending.contains(where: { $0.id == id }) else { return }   // removed with removeCallbacks / removeMessages
                hp.pending.removeAll { $0.id == id }
            }
            host?.dispatch(message != nil ? "Handler.handleMessage" : "Runnable.run") { vm in
                if let message, let handler { try vm.callVirtual(handler, "dispatchMessage", "(Landroid/os/Message;)V", [.ref(message)]) }
                else if let runnable { try vm.callVirtual(runnable, "run", "()V") }
            }
        }
        // a handler of a background Looper (HandlerThread): its own thread runs the work, in Looper.loop()
        if let q = hp?.looper?.peer as? LooperQueue {
            q.post(delayMs: delayMs) { vm in
                if let hp {
                    guard hp.pending.contains(where: { $0.id == id }) else { return }
                    hp.pending.removeAll { $0.id == id }
                }
                if let message, let handler { try vm.callVirtual(handler, "dispatchMessage", "(Landroid/os/Message;)V", [.ref(message)]) }
                else if let runnable { try vm.callVirtual(runnable, "run", "()V") }
            }
            return
        }
        if delayMs <= 0 { DispatchQueue.main.async(execute: deliver) }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Int(delayMs)), execute: deliver) }
    }

    /// The message queue of a background Looper: work items in time order, run by that thread's Looper.loop().
    final class LooperQueue {
        let cond = NSCondition()
        private var items: [(due: UInt64, seq: Int, work: (VM) throws -> Void)] = []
        private var seq = 0
        var quitting = false
        func post(delayMs: Int64, _ work: @escaping (VM) throws -> Void) {
            cond.lock()
            let due = DispatchTime.now().uptimeNanoseconds + UInt64(max(0, delayMs)) * 1_000_000
            seq += 1
            items.append((due, seq, work))
            items.sort { ($0.due, $0.seq) < ($1.due, $1.seq) }
            cond.broadcast(); cond.unlock()
        }
        /// The next due item, waiting for it with the VM lock released; nil once quit.
        func next(_ vm: VM) -> ((VM) throws -> Void)? {
            vm.threads.release()
            defer { vm.threads.acquire() }
            cond.lock(); defer { cond.unlock() }
            while true {
                if quitting { return nil }
                let now = DispatchTime.now().uptimeNanoseconds
                if let first = items.first, first.due <= now { items.removeFirst(); return first.work }
                if let first = items.first { _ = cond.wait(until: Date().addingTimeInterval(Double(first.due - now) / 1e9)) }
                else { cond.wait() }
            }
        }
        func quit() { cond.lock(); quitting = true; cond.broadcast(); cond.unlock() }
    }

    static func registerOS(_ fw: Framework) {
        fw.define("Landroid/os/Looper;", "Ljava/lang/Object;") { d in
            d.statics = [("sMainLooper", "Landroid/os/Looper;")]
            d.fields = [("mThread", "Ljava/lang/Thread;")]
            d.staticInit = { vm, c in
                let l = JObject(cls: c)
                l.setRef("mThread", try JavaThreads.threadObject(vm, vm.threads.main))
                c.staticRefs[0] = l
            }
            d.s("getMainLooper()Landroid/os/Looper;") { vm, _ in try mainLooper(vm) }
            // The main thread's looper on the main thread; elsewhere the looper prepare() made for that thread, or null
            d.s("myLooper()Landroid/os/Looper;") { vm, _ in
                if vm.threads.current === vm.threads.main { return try mainLooper(vm) }
                return .ref(vm.singletons["looper:\(vm.threads.current.id)"])
            }
            d.s("prepare()V") { vm, _ in
                let r = vm.threads.current
                guard r !== vm.threads.main, vm.singletons["looper:\(r.id)"] == nil else { return .void }
                let l = try vm.new("Landroid/os/Looper;")
                l.setRef("mThread", try JavaThreads.currentThread(vm))
                l.peer = LooperQueue()
                vm.singletons["looper:\(r.id)"] = l
                return .void
            }
            d.s("prepare(Z)V") { vm, _ in try vm.callStatic(try vm.cls("Landroid/os/Looper;"), "prepare", "()V") }
            d.s("prepareMainLooper()V") { _, _ in .void }
            // A background looper runs the work its Handlers post until quit(); the main looper is the main queue.
            d.s("loop()V") { vm, _ in
                guard vm.threads.current !== vm.threads.main, let l = vm.singletons["looper:\(vm.threads.current.id)"],
                      let q = l.peer as? LooperQueue else { return .void }
                while let work = q.next(vm) { try work(vm) }
                return .void
            }
            d.m("getThread()Ljava/lang/Thread;") { _, a in .ref(a[0].obj?.ref("mThread")) }
            d.m("isCurrentThread()Z") { vm, a in .z(a[0].obj?.ref("mThread") === (try JavaThreads.currentThread(vm))) }
            d.m("quit()V") { _, a in (a[0].obj?.peer as? LooperQueue)?.quit(); return .void }
            d.m("quitSafely()V") { _, a in (a[0].obj?.peer as? LooperQueue)?.quit(); return .void }
            d.m("getQueue()Landroid/os/MessageQueue;") { _, _ in .null }
        }
        fw.interface("Landroid/os/Handler$Callback;", "handleMessage(Landroid/os/Message;)Z")
        fw.define("Landroid/os/Handler;", "Ljava/lang/Object;") { d in
            d.peer = { HandlerPeer() }
            func h(_ v: Value) -> HandlerPeer { v.obj!.peer as! HandlerPeer }
            d.noop("handleMessage(Landroid/os/Message;)V")
            /// The calling thread's looper (Handler() binds to it); nil means the main one.
            func myLooper(_ vm: VM) -> JObject? {
                vm.threads.current === vm.threads.main ? nil : vm.singletons["looper:\(vm.threads.current.id)"]
            }
            func bind(_ vm: VM, _ hp: HandlerPeer, _ l: JObject?) throws {
                hp.looper = l === (try mainLooper(vm)).obj ? nil : l
            }
            d.m("<init>()V") { vm, a in h(a[0]).looper = myLooper(vm); return .void }
            d.m("<init>(Landroid/os/Looper;)V") { vm, a in try bind(vm, h(a[0]), a[1].obj); return .void }
            d.m("<init>(Landroid/os/Looper;Landroid/os/Handler$Callback;)V") { vm, a in
                try bind(vm, h(a[0]), a[1].obj); h(a[0]).callback = a[2].obj; return .void
            }
            d.m("<init>(Landroid/os/Looper;Landroid/os/Handler$Callback;Z)V") { vm, a in
                try bind(vm, h(a[0]), a[1].obj); h(a[0]).callback = a[2].obj; return .void
            }
            d.m("<init>(Landroid/os/Handler$Callback;)V") { vm, a in h(a[0]).looper = myLooper(vm); h(a[0]).callback = a[1].obj; return .void }
            // async handlers skip sync barriers on Android; with none here they are plain handlers
            d.s("createAsync(Landroid/os/Looper;)Landroid/os/Handler;") { vm, a in
                let o = try vm.new("Landroid/os/Handler;"); try bind(vm, h(.ref(o)), a[0].obj); return .ref(o)
            }
            d.s("createAsync(Landroid/os/Looper;Landroid/os/Handler$Callback;)Landroid/os/Handler;") { vm, a in
                let o = try vm.new("Landroid/os/Handler;"); try bind(vm, h(.ref(o)), a[0].obj); h(.ref(o)).callback = a[1].obj; return .ref(o)
            }
            d.m("getLooper()Landroid/os/Looper;") { vm, a in
                if let l = h(a[0]).looper { return .ref(l) }
                return try mainLooper(vm)
            }
            d.m("post(Ljava/lang/Runnable;)Z") { vm, a in schedule(vm, runnable: a[1].obj, delayMs: 0, handler: a[0].obj); return .z(true) }
            d.m("postDelayed(Ljava/lang/Runnable;J)Z") { vm, a in schedule(vm, runnable: a[1].obj, delayMs: a[2].long, handler: a[0].obj); return .z(true) }
            d.m("removeCallbacks(Ljava/lang/Runnable;)V") { _, a in h(a[0]).pending.removeAll { $0.runnable === a[1].obj && $0.message == nil }; return .void }
            d.m("removeCallbacksAndMessages(Ljava/lang/Object;)V") { _, a in h(a[0]).pending.removeAll(); return .void }
            d.m("removeMessages(I)V") { _, a in h(a[0]).pending.removeAll { $0.message?.int("what") == a[1].int }; return .void }
            d.m("hasMessages(I)Z") { _, a in .z(h(a[0]).pending.contains { $0.message?.int("what") == a[1].int }) }
            func send(_ vm: VM, _ handler: JObject, _ msg: JObject, _ delay: Int64) -> Value {
                msg.setRef("target", handler)
                schedule(vm, runnable: nil, message: msg, delayMs: delay, handler: handler)
                return .z(true)
            }
            d.m("sendMessage(Landroid/os/Message;)Z") { vm, a in send(vm, a[0].obj!, a[1].obj!, 0) }
            d.m("sendMessageDelayed(Landroid/os/Message;J)Z") { vm, a in send(vm, a[0].obj!, a[1].obj!, a[2].long) }
            d.m("sendEmptyMessage(I)Z") { vm, a in
                let m = try vm.new("Landroid/os/Message;"); m.setInt("what", a[1].int); return send(vm, a[0].obj!, m, 0)
            }
            d.m("sendEmptyMessageDelayed(IJ)Z") { vm, a in
                let m = try vm.new("Landroid/os/Message;"); m.setInt("what", a[1].int); return send(vm, a[0].obj!, m, a[2].long)
            }
            d.m("obtainMessage()Landroid/os/Message;") { vm, a in let m = try vm.new("Landroid/os/Message;"); m.setRef("target", a[0].obj); return .ref(m) }
            d.m("obtainMessage(I)Landroid/os/Message;") { vm, a in
                let m = try vm.new("Landroid/os/Message;"); m.setRef("target", a[0].obj); m.setInt("what", a[1].int); return .ref(m)
            }
            d.m("obtainMessage(ILjava/lang/Object;)Landroid/os/Message;") { vm, a in
                let m = try vm.new("Landroid/os/Message;"); m.setRef("target", a[0].obj); m.setInt("what", a[1].int); m.setRef("obj", a[2].obj); return .ref(m)
            }
            // Handler.dispatchMessage, as AOSP: the message's callback, then the Handler's Callback, then handleMessage.
            d.m("dispatchMessage(Landroid/os/Message;)V") { vm, a in
                let msg = a[1].obj!
                if let r = msg.ref("callback") { try vm.callVirtual(r, "run", "()V"); return .void }
                if let cb = h(a[0]).callback, try vm.callVirtual(cb, "handleMessage", "(Landroid/os/Message;)Z", [a[1]]).bool { return .void }
                try vm.callVirtual(a[0].obj!, "handleMessage", "(Landroid/os/Message;)V", [a[1]])
                return .void
            }
        }
        fw.define("Landroid/os/Message;", "Ljava/lang/Object;") { d in
            d.fields = [("what", "I"), ("arg1", "I"), ("arg2", "I"), ("obj", "Ljava/lang/Object;"), ("target", "Landroid/os/Handler;"), ("callback", "Ljava/lang/Runnable;"),
                        ("replyTo", "Landroid/os/Messenger;"), ("sendingUid", "I"), ("workSourceUid", "I"), ("data", "Landroid/os/Bundle;")]
            d.m("getData()Landroid/os/Bundle;") { vm, a in
                if let b = a[0].obj!.ref("data") { return .ref(b) }
                let b = try vm.new("Landroid/os/Bundle;"); try vm.callVirtual(b, "<init>", "()V"); a[0].obj!.setRef("data", b); return .ref(b)
            }
            d.m("peekData()Landroid/os/Bundle;") { _, a in .ref(a[0].obj!.ref("data")) }
            d.m("setData(Landroid/os/Bundle;)V") { _, a in a[0].obj!.setRef("data", a[1].obj); return .void }
            d.m("getWhen()J") { _, _ in .j(0) }
            d.m("getCallback()Ljava/lang/Runnable;") { _, a in .ref(a[0].obj!.ref("callback")) }
            d.m("setTarget(Landroid/os/Handler;)V") { _, a in a[0].obj!.setRef("target", a[1].obj); return .void }
            d.m("isAsynchronous()Z") { _, _ in .z(false) }
            d.noop("setAsynchronous(Z)V")
            d.noop("<init>()V", "recycle()V")
            d.s("obtain()Landroid/os/Message;") { vm, _ in .ref(try vm.new("Landroid/os/Message;")) }
            d.s("obtain(Landroid/os/Handler;)Landroid/os/Message;") { vm, a in let m = try vm.new("Landroid/os/Message;"); m.setRef("target", a[0].obj); return .ref(m) }
            d.s("obtain(Landroid/os/Handler;I)Landroid/os/Message;") { vm, a in
                let m = try vm.new("Landroid/os/Message;"); m.setRef("target", a[0].obj); m.setInt("what", a[1].int); return .ref(m)
            }
            // the remaining Message.obtain overloads (what / arg1 / arg2 / obj), and obtain(Message) copying one
            func obtain(_ vm: VM, _ h: JObject?, _ what: Int32, _ a1: Int32, _ a2: Int32, _ obj: JObject?) throws -> Value {
                let m = try vm.new("Landroid/os/Message;")
                m.setRef("target", h); m.setInt("what", what); m.setInt("arg1", a1); m.setInt("arg2", a2); m.setRef("obj", obj)
                return .ref(m)
            }
            d.s("obtain(Landroid/os/Handler;III)Landroid/os/Message;") { vm, a in try obtain(vm, a[0].obj, a[1].int, a[2].int, a[3].int, nil) }
            d.s("obtain(Landroid/os/Handler;IIILjava/lang/Object;)Landroid/os/Message;") { vm, a in try obtain(vm, a[0].obj, a[1].int, a[2].int, a[3].int, a[4].obj) }
            d.s("obtain(Landroid/os/Handler;ILjava/lang/Object;)Landroid/os/Message;") { vm, a in try obtain(vm, a[0].obj, a[1].int, 0, 0, a[2].obj) }
            d.s("obtain(Landroid/os/Message;)Landroid/os/Message;") { vm, a in
                guard let o = a[0].obj else { throw try vm.npe("Message.obtain(null)") }
                let m = try vm.new("Landroid/os/Message;")
                for f in ["what", "arg1", "arg2", "sendingUid", "workSourceUid"] { m.setInt(f, o.int(f)) }
                for f in ["obj", "target", "callback", "replyTo"] { m.setRef(f, o.ref(f)) }
                if let data = o.ref("data") {
                    let b = try vm.new("Landroid/os/Bundle;"); try vm.callVirtual(b, "<init>", "(Landroid/os/Bundle;)V", [.ref(data)]); m.setRef("data", b)
                }
                return .ref(m)
            }
            d.m("copyFrom(Landroid/os/Message;)V") { _, a in
                guard let m = a[0].obj, let o = a[1].obj else { return .void }
                for f in ["what", "arg1", "arg2", "sendingUid", "workSourceUid"] { m.setInt(f, o.int(f)) }
                for f in ["obj", "replyTo"] { m.setRef(f, o.ref(f)) }
                m.setRef("data", o.ref("data")); return .void
            }
            d.s("obtain(Landroid/os/Handler;Ljava/lang/Runnable;)Landroid/os/Message;") { vm, a in
                let m = try vm.new("Landroid/os/Message;"); m.setRef("target", a[0].obj); m.setRef("callback", a[1].obj); return .ref(m)
            }
            d.m("sendToTarget()V") { vm, a in
                guard let t = a[0].obj!.ref("target") else { throw try vm.npe("Message.sendToTarget without target") }
                try vm.callVirtual(t, "sendMessage", "(Landroid/os/Message;)Z", [a[0]]); return .void
            }
            d.m("getTarget()Landroid/os/Handler;") { _, a in .ref(a[0].obj!.ref("target")) }
        }
        // android.os.Debug: no debugger attaches to the VM; memory figures come from the host process
        fw.define("Landroid/os/Debug;", "Ljava/lang/Object;") { d in
            d.s("isDebuggerConnected()Z") { _, _ in .z(false) }
            d.s("waitingForDebugger()Z") { _, _ in .z(false) }
            d.noop("waitForDebugger()V", "startMethodTracing()V", "startMethodTracing(Ljava/lang/String;)V", "stopMethodTracing()V",
                   "startNativeTracing()V", "stopNativeTracing()V", "changeDebugPort(I)V")
            func resident() -> Int64 {
                var info = mach_task_basic_info(), n = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
                let r = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &n) } }
                return r == KERN_SUCCESS ? Int64(info.resident_size) : 0
            }
            d.s("getNativeHeapSize()J") { _, _ in .j(resident()) }
            d.s("getNativeHeapAllocatedSize()J") { _, _ in .j(resident()) }
            d.s("getNativeHeapFreeSize()J") { _, _ in .j(0) }
            d.s("getPss()J") { _, _ in .j(resident() / 1024) }
            d.s("threadCpuTimeNanos()J") { _, _ in .j(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))) }
            d.s("getGlobalAllocCount()I") { _, _ in .i(0) }
            d.s("getGlobalAllocSize()I") { _, _ in .i(0) }
            d.s("getLoadedClassCount()I") { _, _ in .i(0) }
            d.s("isVmapStack()Z") { _, _ in .z(false) }
        }
        fw.define("Landroid/os/SystemClock;", "Ljava/lang/Object;") { d in
            d.s("uptimeMillis()J") { _, _ in .j(Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)) }
            d.s("elapsedRealtime()J") { _, _ in .j(Int64(ProcessInfo.processInfo.systemUptime * 1000)) }
            d.s("elapsedRealtimeNanos()J") { _, _ in .j(Int64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)) }
            d.s("uptimeNanos()J") { _, _ in .j(Int64(DispatchTime.now().uptimeNanoseconds)) }
            d.s("currentThreadTimeMicro()J") { _, _ in .j(Int64(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) / 1_000)) }
            d.s("currentTimeMicro()J") { _, _ in .j(Int64(Date().timeIntervalSince1970 * 1_000_000)) }
            d.s("currentThreadTimeMillis()J") { _, _ in .j(Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)) }
        }
        // The virtual device's identity: Android 13 (SDK 33), as the lab reports.
        fw.define("Landroid/os/Build$VERSION;", "Ljava/lang/Object;") { d in
            // every public field of Build.VERSION (Firebase's FirebaseInitProvider reads INCREMENTAL, others SECURITY_PATCH, BASE_OS...)
            let strings: [(String, String)] = [("RELEASE", "13"), ("CODENAME", "REL"), ("INCREMENTAL", "1"), ("SDK", "33"),
                                               ("RELEASE_OR_CODENAME", "13"), ("RELEASE_OR_PREVIEW_DISPLAY", "13"), ("BASE_OS", ""),
                                               ("SECURITY_PATCH", "2022-08-05")]
            let ints: [(String, Int64)] = [("SDK_INT", 33), ("PREVIEW_SDK_INT", 0), ("MEDIA_PERFORMANCE_CLASS", 0), ("SDK_INT_FULL", 3_300_000)]
            d.statics = ints.map { ($0.0, "I") } + strings.map { ($0.0, "Ljava/lang/String;") } + [("ALL_CODENAMES", "[Ljava/lang/String;")]
            d.staticInit = { vm, c in
                for (n, v) in ints { if let f = c.staticFields[n] { c.staticPrims[f.slot] = v } }
                for (n, v) in strings { if let f = c.staticFields[n] { c.staticRefs[f.slot] = vm.string(v) } }
                let arr = try vm.newArray("[Ljava/lang/String;", 1); arr.refs[0] = vm.string("REL")
                if let f = c.staticFields["ALL_CODENAMES"] { c.staticRefs[f.slot] = arr }
            }
        }
        fw.define("Landroid/os/Build;", "Ljava/lang/Object;") { d in
            let fields = ["MODEL": "APK Native", "MANUFACTURER": "APK Native", "BRAND": "apknative", "DEVICE": "apknative", "PRODUCT": "apknative",
                          "HARDWARE": "apknative", "TYPE": "user", "TAGS": "release-keys", "FINGERPRINT": "apknative/apknative/apknative:13/TQ1A/1:user/release-keys"]
            let more = ["BOARD": "apknative", "BOOTLOADER": "unknown", "DISPLAY": "TQ1A", "HOST": "apknative", "ID": "TQ1A",
                        "USER": "apknative", "SERIAL": "unknown", "RADIO": "unknown", "CPU_ABI": "arm64-v8a", "CPU_ABI2": "",
                        "SOC_MANUFACTURER": "Apple", "SOC_MODEL": "unknown", "ODM_SKU": "unknown", "SKU": "unknown"]
            let all = fields.merging(more) { a, _ in a }
            let keys = Array(all.keys)
            // ABIs: the APK's .so files are never loaded, but apps pick a split/library name from these
            let abis: [(String, [String])] = [("SUPPORTED_ABIS", ["arm64-v8a"]), ("SUPPORTED_64_BIT_ABIS", ["arm64-v8a"]),
                                              ("SUPPORTED_32_BIT_ABIS", [])]
            d.statics = keys.map { ($0, "Ljava/lang/String;") } + abis.map { ($0.0, "[Ljava/lang/String;") } + [("TIME", "J"), ("IS_DEBUGGABLE", "Z")]
            d.staticInit = { vm, c in
                for (i, k) in keys.enumerated() { c.staticRefs[i] = vm.string(all[k]!) }
                for (j, (_, list)) in abis.enumerated() {
                    let arr = try vm.newArray("[Ljava/lang/String;", list.count)
                    for (i, x) in list.enumerated() { arr.refs[i] = vm.string(x) }
                    c.staticRefs[keys.count + j] = arr
                }
                c.staticPrims[keys.count + abis.count] = 1_700_000_000_000
            }
            d.s("getSerial()Ljava/lang/String;") { vm, _ in vm.jstr("unknown") }
            d.s("getRadioVersion()Ljava/lang/String;") { _, _ in .null }
        }
    }

    // MARK: - Log, Toast, TextUtils, Color

    static func registerMisc(_ fw: Framework) {
        fw.define("Landroid/util/Log;", "Ljava/lang/Object;") { d in
            let levels = [2: "V", 3: "D", 4: "I", 5: "W", 6: "E", 7: "A"]
            d.s("println(ILjava/lang/String;Ljava/lang/String;)I") { vm, a in
                vm.trace("\(levels[Int(a[0].int)] ?? "?")/\(vm.str(a[1]) ?? ""): \(vm.str(a[2]) ?? "")"); return .i(0)
            }
            d.s("isLoggable(Ljava/lang/String;I)Z") { _, a in .z(a[1].int >= 4) }
            d.s("getStackTraceString(Ljava/lang/Throwable;)Ljava/lang/String;") { vm, a in
                guard let t = a[0].obj else { return vm.jstr("") }
                return vm.jstr(try vm.toJavaString(t) + JavaStack.text(t, limit: 40).replacingOccurrences(of: "\n  em ", with: "\n\tat "))
            }
            d.s("w(Ljava/lang/String;Ljava/lang/Throwable;)I") { vm, a in vm.trace("W/\(vm.str(a[0]) ?? ""): \(try vm.toJavaString(a[1].obj))"); return .i(0) }
            for (lvl, name) in [("V", "v"), ("D", "d"), ("I", "i"), ("W", "w"), ("E", "e"), ("A", "wtf")] {
                d.s("\(name)(Ljava/lang/String;Ljava/lang/String;)I") { vm, a in vm.trace("\(lvl)/\(vm.str(a[0]) ?? ""): \(vm.str(a[1]) ?? "")"); return .i(0) }
                d.s("\(name)(Ljava/lang/String;Ljava/lang/String;Ljava/lang/Throwable;)I") { vm, a in
                    vm.trace("\(lvl)/\(vm.str(a[0]) ?? ""): \(vm.str(a[1]) ?? "") \(try vm.toJavaString(a[2].obj))"); return .i(0)
                }
            }
        }
        fw.define("Landroid/widget/Toast;", "Ljava/lang/Object;") { d in
            d.peer = { ToastPeer() }
            d.s("makeText(\(CTX)\(CS)I)Landroid/widget/Toast;") { vm, a in
                let t = try vm.new("Landroid/widget/Toast;"); let p = t.peer as! ToastPeer
                p.text = try vm.text(a[1]) ?? ""; p.long = a[2].int == 1; return .ref(t)
            }
            d.s("makeText(\(CTX)II)Landroid/widget/Toast;") { vm, a in
                let t = try vm.new("Landroid/widget/Toast;"); let p = t.peer as! ToastPeer
                p.text = try resString(vm, a[1].int); p.long = a[2].int == 1; return .ref(t)
            }
            d.m("setText(\(CS))V") { vm, a in (a[0].obj!.peer as! ToastPeer).text = try vm.text(a[1]) ?? ""; return .void }
            d.m("show()V") { vm, a in let p = a[0].obj!.peer as! ToastPeer; vm.host?.toast(p.text, long: p.long); return .void }
            d.noop("cancel()V", "setGravity(III)V")
        }
        // com.android.internal.util.XmlUtils (not in the boot DEX): the value parsers Html and resources use
        fw.define("Lcom/android/internal/util/XmlUtils;", "Ljava/lang/Object;") { d in
            func parse(_ t: String) -> Int64? {
                var s = Substring(t.trimmingCharacters(in: .whitespaces)), sign: Int64 = 1
                if s.hasPrefix("-") { sign = -1; s = s.dropFirst() }
                if s.hasPrefix("#") { return Int64(s.dropFirst(), radix: 16).map { sign * $0 } }
                if s.hasPrefix("0x") || s.hasPrefix("0X") { return Int64(s.dropFirst(2), radix: 16).map { sign * $0 } }
                if s.hasPrefix("0"), s.count > 1 { return Int64(s.dropFirst(), radix: 8).map { sign * $0 } }
                return Int64(s).map { sign * $0 }
            }
            d.s("convertValueToInt(\(CS)I)I") { vm, a in
                guard let t = try vm.text(a[0]) else { return a[1] }
                guard let v = parse(t) else { throw try vm.javaException("Ljava/lang/NumberFormatException;", "For input string: \"\(t)\"") }
                return .i(Int32(truncatingIfNeeded: v))
            }
            d.s("convertValueToUnsignedInt(Ljava/lang/String;I)I") { vm, a in
                guard let t = vm.str(a[0]) else { return a[1] }
                return .i(Int32(truncatingIfNeeded: parse(t) ?? Int64(a[1].int)))
            }
            d.s("convertValueToBoolean(\(CS)Z)Z") { vm, a in
                guard let t = try vm.text(a[0]) else { return a[1] }
                return .z(t == "1" || t.lowercased() == "true" || t.lowercased() == "yes")
            }
        }
        // the AOSP class runs; these few stay Swift
        _ = fw.overlay("Landroid/text/TextUtils;") { d in
            d.s("getLayoutDirectionFromLocale(Ljava/util/Locale;)I") { vm, a in
                guard let l = a[0].obj, let lang = vm.str(try vm.callVirtual(l, "getLanguage", "()Ljava/lang/String;")) else { return .i(0) }
                return .i(["ar", "fa", "he", "iw", "ur", "yi", "ji", "ps", "sd", "ug", "dv"].contains(lang) ? 1 : 0)
            }
            d.s("join(Ljava/lang/CharSequence;Ljava/lang/Iterable;)Ljava/lang/String;") { vm, a in
                let sep = try vm.text(a[0]) ?? "null"
                guard let it = try vm.callVirtual(a[1].obj!, "iterator", "()Ljava/util/Iterator;").obj else { return vm.jstr("") }
                var parts: [String] = []
                while try vm.callVirtual(it, "hasNext", "()Z").bool {
                    parts.append(try vm.toJavaString(try vm.callVirtual(it, "next", "()Ljava/lang/Object;").obj))
                }
                return vm.jstr(parts.joined(separator: sep))
            }
            d.s("join(Ljava/lang/CharSequence;[Ljava/lang/Object;)Ljava/lang/String;") { vm, a in
                let sep = try vm.text(a[0]) ?? "null"
                let items = (a[1].obj as? JArray)?.refs ?? []
                return vm.jstr(try items.map { try vm.toJavaString($0) }.joined(separator: sep))
            }
            d.s("isEmpty(\(CS))Z") { vm, a in .z((try vm.text(a[0]) ?? "").isEmpty) }
            d.s("equals(\(CS)\(CS))Z") { vm, a in .z(try vm.text(a[0]) == vm.text(a[1])) }
        }
        // the AOSP class runs (alpha/red/HSV/ColorSpace...); these stay Swift for speed and the natives are in NativeMethods
        fw.overlay("Landroid/graphics/Color;") { d in
            d.s("rgb(III)I") { _, a in .i(Int32(bitPattern: 0xff00_0000 | UInt32(a[0].int & 0xff) << 16 | UInt32(a[1].int & 0xff) << 8 | UInt32(a[2].int & 0xff))) }
            d.s("argb(IIII)I") { _, a in .i(Int32(bitPattern: UInt32(a[0].int & 0xff) << 24 | UInt32(a[1].int & 0xff) << 16 | UInt32(a[2].int & 0xff) << 8 | UInt32(a[3].int & 0xff))) }
            d.s("parseColor(Ljava/lang/String;)I") { vm, a in
                guard var s = vm.str(a[0]), s.hasPrefix("#"), let v = UInt32(s.dropFirst(), radix: 16) else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "Unknown color") }
                s.removeFirst()
                return .i(Int32(bitPattern: s.count == 6 ? 0xff00_0000 | v : v))
            }
        }
    }
}
