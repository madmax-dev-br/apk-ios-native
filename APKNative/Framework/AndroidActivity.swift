import Foundation

/// The rest of android.app.Activity that AndroidX's ComponentActivity / AppCompatActivity and real apps touch, and
/// android.view.Window over the activity's content frame. Lifecycle callbacks are defaults (the host drives the
/// lifecycle); system features with no iOS counterpart (picture-in-picture, options menu panels, task management)
/// answer as a device without them would.
enum AndroidActivity {
    static let A = "Landroid/app/Activity;", WIN = "Landroid/view/Window;", V = "Landroid/view/View;", S = "Ljava/lang/String;",
               I = "Landroid/content/Intent;", B = "Landroid/os/Bundle;", CN = "Landroid/content/ComponentName;",
               CFG = "Landroid/content/res/Configuration;", O = "Ljava/lang/Object;", BID = "Landroid/window/OnBackInvokedDispatcher;"

    static func peer(_ v: Value) -> AndroidFramework.ActivityPeer? { v.obj?.peer as? AndroidFramework.ActivityPeer }

    /// The Java View object for the activity's content frame (created on first use, wrapping the host's frame).
    static func decorView(_ vm: VM, _ activity: JObject) throws -> JObject? {
        guard let r = (activity.peer as? AndroidFramework.ActivityPeer)?.record else { return nil }
        if let o = r.window.obj { return o }
        let o = try vm.new("Landroid/widget/FrameLayout;")
        o.peer = r.window
        r.window.obj = o; r.window.host = vm.host; r.window.context = activity
        return o
    }

    static func register(_ fw: Framework) {
        fw.interface(BID, "registerOnBackInvokedCallback(ILandroid/window/OnBackInvokedCallback;)V",
                     "unregisterOnBackInvokedCallback(Landroid/window/OnBackInvokedCallback;)V")
        fw.define("Lapknative/BackInvokedDispatcher;", O, interfaces: [BID]) { d in
            d.noop("registerOnBackInvokedCallback(ILandroid/window/OnBackInvokedCallback;)V",
                   "unregisterOnBackInvokedCallback(Landroid/window/OnBackInvokedCallback;)V")
        }
        window(fw)
        guard let d = fw.definition(A) else { return }
        d.m("getWindow()\(WIN)") { vm, a in
            let key = "window:\(ObjectIdentifier(a[0].obj!).hashValue)"
            if let w = vm.singletons[key] { return .ref(w) }
            let w = try vm.new(WIN); w.setRef("activity", a[0].obj); vm.singletons[key] = w
            return .ref(w)
        }
        d.m("getWindowManager()Landroid/view/WindowManager;") { vm, _ in .ref(try AndroidServices.service(vm, "window")) }
        d.m("registerActivityLifecycleCallbacks(Landroid/app/Application$ActivityLifecycleCallbacks;)V") { _, a in
            if let cb = a[1].obj { (a[0].obj?.peer as? AndroidFramework.ActivityPeer)?.callbacks.append(cb) }
            return .void
        }
        d.m("unregisterActivityLifecycleCallbacks(Landroid/app/Application$ActivityLifecycleCallbacks;)V") { _, a in
            (a[0].obj?.peer as? AndroidFramework.ActivityPeer)?.callbacks.removeAll { $0 === a[1].obj }
            return .void
        }
        d.m("getOnBackInvokedDispatcher()\(BID)") { vm, _ in
            if let o = vm.singletons["backDispatcher"] { return .ref(o) }
            let o = try vm.new("Lapknative/BackInvokedDispatcher;"); vm.singletons["backDispatcher"] = o; return .ref(o)
        }
        d.m("getComponentName()\(CN)") { vm, a in
            let c = try vm.new(CN)
            try vm.callVirtual(c, "<init>", "(\(S)\(S))V", [vm.jstr(vm.apk.packageName), vm.jstr(a[0].obj!.cls.javaName)])
            return .ref(c)
        }
        d.m("getLocalClassName()\(S)") { vm, a in
            let n = a[0].obj!.cls.javaName, p = vm.apk.packageName + "."
            return vm.jstr(n.hasPrefix(p) ? String(n.dropFirst(p.count)) : n)
        }
        d.m("getTitle()Ljava/lang/CharSequence;") { vm, a in peer(a[0])?.title.map { vm.jstr($0) } ?? .null }
        d.m("isDestroyed()Z") { _, a in .z(peer(a[0])?.record == nil) }
        d.m("isTaskRoot()Z") { vm, a in .z(vm.host?.stack.first?.obj === a[0].obj) }
        d.m("getTaskId()I") { _, _ in .i(1) }
        for (sig, v) in [("isChangingConfigurations()Z", 0), ("getChangingConfigurations()I", 0), ("isInMultiWindowMode()Z", 0),
                         ("isInPictureInPictureMode()Z", 0), ("isChild()Z", 0), ("getRequestedOrientation()I", -1),
                         ("shouldShowRequestPermissionRationale(\(S))Z", 0), ("requestWindowFeature(I)Z", 1),
                         ("moveTaskToBack(Z)Z", 1), ("navigateUpTo(\(I))Z", 0), ("shouldUpRecreateTask(\(I))Z", 0),
                         ("onKeyDown(ILandroid/view/KeyEvent;)Z", 0), ("onKeyUp(ILandroid/view/KeyEvent;)Z", 0),
                         ("dispatchKeyEvent(Landroid/view/KeyEvent;)Z", 0), ("dispatchKeyShortcutEvent(Landroid/view/KeyEvent;)Z", 0),
                         ("dispatchTouchEvent(Landroid/view/MotionEvent;)Z", 0), ("onCreatePanelMenu(ILandroid/view/Menu;)Z", 0),
                         ("onPreparePanel(ILandroid/view/View;Landroid/view/Menu;)Z", 1), ("onMenuOpened(ILandroid/view/Menu;)Z", 1),
                         ("onMenuItemSelected(ILandroid/view/MenuItem;)Z", 0), ("onOptionsItemSelected(Landroid/view/MenuItem;)Z", 0),
                         ("onCreateOptionsMenu(Landroid/view/Menu;)Z", 1), ("onPrepareOptionsMenu(Landroid/view/Menu;)Z", 1),
                         ("enterPictureInPictureMode(Landroid/app/PictureInPictureParams;)Z", 0),
                         ("onNavigateUp()Z", 0), ("hasWindowFocus()Z", 1), ("isVoiceInteraction()Z", 0),
                         ("isLaunchedFromBubble()Z", 0), ("isActivityTransitionRunning()Z", 0)] {
            d.m(sig) { _, _ in sig.hasSuffix("I") ? .i(Int32(v)) : .z(v != 0) }
        }
        for sig in ["getLastNonConfigurationInstance()\(O)", "getCurrentFocus()\(V)", "getCallingPackage()\(S)",
                    "getCallingActivity()\(CN)", "getReferrer()Landroid/net/Uri;", "getActionBar()Landroid/app/ActionBar;",
                    "getFragmentManager()Landroid/app/FragmentManager;", "getParentActivityIntent()\(I)",
                    "onCreateView(\(S)Landroid/content/Context;Landroid/util/AttributeSet;)\(V)",
                    "onCreateView(\(V)\(S)Landroid/content/Context;Landroid/util/AttributeSet;)\(V)",
                    "onRetainNonConfigurationInstance()\(O)",
                    "requestDragAndDropPermissions(Landroid/view/DragEvent;)Landroid/view/DragAndDropPermissions;",
                    "createPendingResult(I\(I)I)Landroid/app/PendingIntent;"] {
            d.m(sig) { _, _ in .null }
        }
        d.noop("setRequestedOrientation(I)V", "setResult(I)V", "setResult(I\(I))V", "recreate()V",
               "onActivityResult(II\(I))V", "onConfigurationChanged(\(CFG))V", "onTrimMemory(I)V", "onLowMemory()V",
               "onRequestPermissionsResult(I[\(S)[I)V", "onAttachedToWindow()V", "onDetachedFromWindow()V", "onUserLeaveHint()V",
               "onTitleChanged(Ljava/lang/CharSequence;I)V", "onPanelClosed(ILandroid/view/Menu;)V", "onContentChanged()V",
               "onWindowFocusChanged(Z)V", "onCreateContextMenu(Landroid/view/ContextMenu;\(V)Landroid/view/ContextMenu$ContextMenuInfo;)V",
               "onPictureInPictureModeChanged(Z\(CFG))V", "onPictureInPictureModeChanged(Z)V",
               "onPictureInPictureUiStateChanged(Landroid/app/PictureInPictureUiState;)V", "onMultiWindowModeChanged(Z\(CFG))V",
               "onMultiWindowModeChanged(Z)V", "onProvideKeyboardShortcuts(Ljava/util/List;Landroid/view/Menu;I)V",
               "postponeEnterTransition()V", "startPostponedEnterTransition()V", "reportFullyDrawn()V", "invalidateOptionsMenu()V",
               "openOptionsMenu()V", "closeOptionsMenu()V", "setVisible(Z)V", "setShowWhenLocked(Z)V", "setTurnScreenOn(Z)V",
               "registerScreenCaptureCallback(Ljava/util/concurrent/Executor;Landroid/app/Activity$ScreenCaptureCallback;)V",
               "unregisterScreenCaptureCallback(Landroid/app/Activity$ScreenCaptureCallback;)V",
               "setExitSharedElementCallback(Landroid/app/SharedElementCallback;)V",
               "setEnterSharedElementCallback(Landroid/app/SharedElementCallback;)V",
               "setPictureInPictureParams(Landroid/app/PictureInPictureParams;)V", "setTaskDescription(Landroid/app/ActivityManager$TaskDescription;)V",
               "dump(\(S)Ljava/io/FileDescriptor;Ljava/io/PrintWriter;[\(S))V", "requestPermissions([\(S)I)V",
               "startIntentSenderForResult(Landroid/content/IntentSender;I\(I)III\(B))V",
               "startIntentSenderForResult(Landroid/content/IntentSender;I\(I)III)V",
               "setDefaultKeyMode(I)V", "setFinishOnTouchOutside(Z)V", "setVolumeControlStream(I)V", "setRecentsScreenshotEnabled(Z)V",
               "onEnterAnimationComplete()V", "onTopResumedActivityChanged(Z)V", "overrideActivityTransition(III)V",
               "overrideActivityTransition(IIII)V", "clearOverrideActivityTransition(I)V")
        d.m("startActivity(\(I)\(B))V") { vm, a in try vm.callVirtual(a[0].obj!, "startActivity", "(\(I))V", [a[1]]); return .void }
        d.m("startActivityForResult(\(I)I\(B))V") { vm, a in
            try vm.callVirtual(a[0].obj!, "startActivityForResult", "(\(I)I)V", [a[1], a[2]]); return .void
        }
        d.m("finishAffinity()V") { vm, a in vm.host?.finish(a[0].obj!); return .void }
        d.m("finishAfterTransition()V") { vm, a in vm.host?.finish(a[0].obj!); return .void }
        d.m("setContentView(\(V)Landroid/view/ViewGroup$LayoutParams;)V") { vm, a in
            try vm.callVirtual(a[0].obj!, "setContentView", "(\(V))V", [a[1]])
            if let v = a[1].obj { try vm.callVirtual(v, "setLayoutParams", "(Landroid/view/ViewGroup$LayoutParams;)V", [a[2]]) }
            return .void
        }
        d.m("addContentView(\(V)Landroid/view/ViewGroup$LayoutParams;)V") { vm, a in
            guard let r = peer(a[0])?.record, let v = a[1].obj?.peer as? AView else { return .void }
            r.window.addChild(v)
            if let lp = a[2].obj { try vm.callVirtual(a[1].obj!, "setLayoutParams", "(Landroid/view/ViewGroup$LayoutParams;)V", [.ref(lp)]) }
            return .void
        }
    }

    /// android.view.Window for an activity: the decor view is its content frame; flags and colors are accepted.
    static func window(_ fw: Framework) {
        let WM = "Landroid/view/WindowManager;", LP = "Landroid/view/WindowManager$LayoutParams;"
        // WindowManager.LayoutParams: plain window attributes (accepted, not applied to the iOS window)
        fw.define(LP, "Landroid/view/ViewGroup$LayoutParams;", interfaces: ["Landroid/os/Parcelable;"]) { d in
            let ints = ["x", "y", "type", "flags", "privateFlags", "softInputMode", "gravity", "format", "windowAnimations",
                        "layoutInDisplayCutoutMode", "systemUiVisibility", "rotationAnimation", "screenOrientation",
                        "preferredDisplayModeId", "memoryType", "fitInsetsTypes", "fitInsetsSides"]
            let floats = ["horizontalMargin", "verticalMargin", "alpha", "dimAmount", "screenBrightness", "buttonBrightness",
                          "preferredRefreshRate", "horizontalWeight", "verticalWeight"]
            d.fields = ints.map { ($0, "I") } + floats.map { ($0, "F") } + [("token", "Landroid/os/IBinder;"), ("packageName", S),
                       ("mTitle", "Ljava/lang/CharSequence;")]
            func setup(_ o: JObject, _ w: Int32, _ h: Int32, _ type: Int32, _ flags: Int32, _ format: Int32) {
                o.setInt("width", w); o.setInt("height", h); o.setInt("type", type); o.setInt("flags", flags); o.setInt("format", format)
                for f in ["alpha"] { o.setInt(f, Int32(bitPattern: Float(1).bitPattern)) }
                for f in ["screenBrightness", "buttonBrightness"] { o.setInt(f, Int32(bitPattern: Float(-1).bitPattern)) }
            }
            d.m("<init>()V") { _, a in setup(a[0].obj!, -1, -1, 2, 0, -1); return .void }
            d.m("<init>(I)V") { _, a in setup(a[0].obj!, -1, -1, a[1].int, 0, -1); return .void }
            d.m("<init>(II)V") { _, a in setup(a[0].obj!, -1, -1, a[1].int, a[2].int, -1); return .void }
            d.m("<init>(III)V") { _, a in setup(a[0].obj!, -1, -1, a[1].int, a[2].int, a[3].int); return .void }
            d.m("<init>(IIIII)V") { _, a in setup(a[0].obj!, a[1].int, a[2].int, a[3].int, a[4].int, a[5].int); return .void }
            d.m("<init>(IIIIIII)V") { _, a in
                setup(a[0].obj!, a[1].int, a[2].int, a[5].int, a[6].int, a[7].int); a[0].obj!.setInt("x", a[3].int); a[0].obj!.setInt("y", a[4].int)
                return .void
            }
            d.m("setTitle(Ljava/lang/CharSequence;)V") { _, a in a[0].obj!.setRef("mTitle", a[1].obj); return .void }
            d.m("getTitle()Ljava/lang/CharSequence;") { _, a in .ref(a[0].obj!.ref("mTitle")) }
            d.m("copyFrom(\(LP))I") { _, a in
                guard let from = a[1].obj else { return .i(0) }
                for f in ints + floats + ["width", "height"] { a[0].obj!.setInt(f, from.int(f)) }
                return .i(0)
            }
            d.m("setFitInsetsTypes(I)V") { _, a in a[0].obj!.setInt("fitInsetsTypes", a[1].int); return .void }
            d.m("setFitInsetsSides(I)V") { _, a in a[0].obj!.setInt("fitInsetsSides", a[1].int); return .void }
            d.noop("setFitInsetsIgnoringVisibility(Z)V", "setBlurBehindRadius(I)V", "setColorMode(I)V", "setCanPlayMoveAnimation(Z)V")
        }
        fw.define(WIN, O) { d in
            d.fields = [("activity", A), ("attributes", LP)]
            func activity(_ v: Value) -> JObject? { v.obj?.ref("activity") }
            d.m("getDecorView()\(V)") { vm, a in .ref(try activity(a[0]).flatMap { try decorView(vm, $0) }) }
            d.m("peekDecorView()\(V)") { vm, a in .ref(try activity(a[0]).flatMap { try decorView(vm, $0) }) }
            // PhoneWindow searches its own decor; going through Activity.findViewById would re-enter AppCompat's
            // ensureSubDecor while it is building the sub-decor.
            func frame(_ v: Value) -> AFrame? { (activity(v)?.peer as? AndroidFramework.ActivityPeer)?.record?.window }
            d.m("findViewById(I)\(V)") { _, a in .ref(frame(a[0])?.findView(id: a[1].int)?.obj) }
            d.m("getContext()Landroid/content/Context;") { _, a in .ref(activity(a[0])) }
            d.m("getCallback()Landroid/view/Window$Callback;") { _, a in .ref(activity(a[0])) }
            d.m("getWindowManager()\(WM)") { vm, _ in .ref(try AndroidServices.service(vm, "window")) }
            d.m("getAttributes()\(LP)") { vm, a in
                if let lp = a[0].obj!.ref("attributes") { return .ref(lp) }
                guard let c = try? vm.cls(LP), !c.isPhantom else { return .null }
                let lp = try vm.new(c); try vm.callVirtual(lp, "<init>", "()V"); a[0].obj!.setRef("attributes", lp)
                return .ref(lp)
            }
            d.m("setContentView(\(V))V") { vm, a in
                guard let w = frame(a[0]), let v = AndroidViewExtras.view(a[1]) else { return .void }
                w.removeAll()
                if v.lpObj == nil && v.lp == nil { v.lp = LayoutParams(width: LayoutParams.MATCH, height: LayoutParams.MATCH) }
                w.addChild(v)
                vm.host?.setNeedsLayout()
                return .void
            }
            d.m("setContentView(\(V)Landroid/view/ViewGroup$LayoutParams;)V") { vm, a in
                try vm.callVirtual(a[0].obj!, "setContentView", "(\(V))V", [a[1]])
            }
            d.m("setContentView(I)V") { vm, a in
                guard let w = frame(a[0]), let act = activity(a[0]) else { return .void }
                w.removeAll()
                _ = try LayoutInflaterBridge.inflate(vm, a[1].int, context: act, parent: w, attach: true)
                return .void
            }
            for (sig, v) in [("getStatusBarColor()I", 0), ("getNavigationBarColor()I", 0), ("isFloating()Z", 0),
                             ("hasFeature(I)Z", 0), ("requestFeature(I)Z", 1), ("isActive()Z", 1), ("getFeatures()I", 0),
                             ("isStatusBarContrastEnforced()Z", 0), ("isNavigationBarContrastEnforced()Z", 0),
                             ("getNavigationBarDividerColor()I", 0)] {
                d.m(sig) { _, _ in sig.hasSuffix("I") ? .i(Int32(v)) : .z(v != 0) }
            }
            d.m("getInsetsController()Landroid/view/WindowInsetsController;") { _, _ in .null }
            d.m("getCurrentFocus()\(V)") { _, _ in .null }
            d.noop("addFlags(I)V", "clearFlags(I)V", "setFlags(II)V", "setStatusBarColor(I)V", "setNavigationBarColor(I)V",
                   "setNavigationBarDividerColor(I)V", "setSoftInputMode(I)V", "setBackgroundDrawable(Landroid/graphics/drawable/Drawable;)V",
                   "setBackgroundDrawableResource(I)V", "setDecorFitsSystemWindows(Z)V", "setStatusBarContrastEnforced(Z)V",
                   "setNavigationBarContrastEnforced(Z)V", "setLayout(II)V", "setGravity(I)V", "setDimAmount(F)V",
                   "setAttributes(\(LP))V", "setWindowAnimations(I)V", "setSharedElementsUseOverlay(Z)V",
                   "setAllowEnterTransitionOverlap(Z)V", "setAllowReturnTransitionOverlap(Z)V",
                   "setEnterTransition(Landroid/transition/Transition;)V", "setExitTransition(Landroid/transition/Transition;)V",
                   "setReturnTransition(Landroid/transition/Transition;)V", "setReenterTransition(Landroid/transition/Transition;)V",
                   "setSharedElementEnterTransition(Landroid/transition/Transition;)V",
                   "setSharedElementExitTransition(Landroid/transition/Transition;)V",
                   "setSharedElementReturnTransition(Landroid/transition/Transition;)V",
                   "setSharedElementReenterTransition(Landroid/transition/Transition;)V", "setTransitionBackgroundFadeDuration(J)V",
                   "setCallback(Landroid/view/Window$Callback;)V", "setFormat(I)V", "setType(I)V", "setTitle(Ljava/lang/CharSequence;)V",
                   "setHideOverlayWindows(Z)V", "setColorMode(I)V", "setSustainedPerformanceMode(Z)V",
                   "setNavigationBarColor(I)V", "setElevation(F)V", "setClipToOutline(Z)V", "makeActive()V",
                   "setFrameRateBoostOnTouchEnabled(Z)V", "setDecorCaptionShade(I)V", "takeSurface(Landroid/view/SurfaceHolder$Callback2;)V")
        }
    }
}
