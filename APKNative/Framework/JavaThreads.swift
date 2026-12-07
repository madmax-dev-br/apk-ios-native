import Foundation

/// java.lang.Thread, ThreadLocal, LockSupport and Object's monitor methods over VMThreads.
enum JavaThreads {
    static let T = "Ljava/lang/Thread;"

    static func register(_ fw: Framework) {
        // Thread.State: an enum of the JDK's six states (Thread.java's nested enum, made here)
        let states = ["NEW", "RUNNABLE", "BLOCKED", "WAITING", "TIMED_WAITING", "TERMINATED"]
        fw.define("Ljava/lang/Thread$State;", "Ljava/lang/Enum;") { d in
            d.access = 0x4019   // public static final enum
            d.statics = states.map { ($0, "Ljava/lang/Thread$State;") } + [("$VALUES", "[Ljava/lang/Thread$State;")]
            d.staticInit = { vm, c in
                let enumInit = try vm.cls("Ljava/lang/Enum;").methods["<init>(Ljava/lang/String;I)V"]
                let all = try vm.newArray("[Ljava/lang/Thread$State;", states.count)
                for (i, n) in states.enumerated() {
                    let o = try vm.new(c)
                    if let m = enumInit { _ = try vm.invoke(m, [.ref(o), .ref(vm.string(n)), .i(Int32(i))]) }
                    c.staticRefs[i] = o; all.refs[i] = o
                }
                c.staticRefs[states.count] = all
            }
            d.s("values()[Ljava/lang/Thread$State;") { vm, _ in
                let c = try vm.cls("Ljava/lang/Thread$State;"); try vm.ensureInit(c)
                let src = c.staticRefs[states.count] as! JArray
                let out = try vm.newArray("[Ljava/lang/Thread$State;", src.length); out.refs = src.refs
                return .ref(out)
            }
            d.s("valueOf(Ljava/lang/String;)Ljava/lang/Thread$State;") { vm, a in
                let c = try vm.cls("Ljava/lang/Thread$State;"); try vm.ensureInit(c)
                guard let i = states.firstIndex(of: vm.str(a[0]) ?? "") else {
                    throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "No enum constant java.lang.Thread.State.\(vm.str(a[0]) ?? "null")")
                }
                return .ref(c.staticRefs[i])
            }
        }
        // jdk.internal.vm.SharedThreadContainer (JDK 21 executors): only start() matters without virtual threads.
        fw.define("Ljdk/internal/vm/SharedThreadContainer;", "Ljava/lang/Object;") { d in
            d.s("create(Ljava/lang/String;)Ljdk/internal/vm/SharedThreadContainer;") { vm, _ in .ref(try vm.new("Ljdk/internal/vm/SharedThreadContainer;")) }
            d.s("create(Ljdk/internal/vm/ThreadContainer;Ljava/lang/String;)Ljdk/internal/vm/SharedThreadContainer;") { vm, _ in
                .ref(try vm.new("Ljdk/internal/vm/SharedThreadContainer;"))
            }
            d.m("start(Ljava/lang/Thread;)V") { vm, a in
                if let t = a[1].obj { try vm.callVirtual(t, "start", "()V") }
                return .void
            }
            d.m("close()V") { _, _ in .void }
            d.m("onStart(Ljava/lang/Thread;)V") { _, _ in .void }
            d.m("onExit(Ljava/lang/Thread;)V") { _, _ in .void }
        }
        fw.interface("Ljava/lang/Thread$UncaughtExceptionHandler;", "uncaughtException(Ljava/lang/Thread;Ljava/lang/Throwable;)V")
        fw.define("Lapknative/ThreadGroupHandler;", "Ljava/lang/Object;", interfaces: ["Ljava/lang/Thread$UncaughtExceptionHandler;"]) { d in
            d.m("uncaughtException(Ljava/lang/Thread;Ljava/lang/Throwable;)V") { vm, a in
                if let h = try vm.cls("Ljava/lang/Thread;").staticRefs[0] {
                    return try vm.callVirtual(h, "uncaughtException", "(Ljava/lang/Thread;Ljava/lang/Throwable;)V", [a[1], a[2]])
                }
                guard let t = a[2].obj else { return .void }
                throw JavaException(obj: t)
            }
        }

        fw.define(T, interfaces: ["Ljava/lang/Runnable;"]) { d in
            d.fields = [("name", "Ljava/lang/String;"), ("target", "Ljava/lang/Runnable;"), ("priority", "I"), ("daemon", "Z"),
                        ("uncaughtExceptionHandler", "Ljava/lang/Thread$UncaughtExceptionHandler;"), ("contextClassLoader", "Ljava/lang/ClassLoader;"),
                        ("threadLocalRandomSeed", "J"), ("threadLocalRandomProbe", "I"), ("threadLocalRandomSecondarySeed", "I"),
                        ("group", "Ljava/lang/ThreadGroup;"), ("tid", "J"), ("started", "Z"),
                        // looked up by name (Unsafe.objectFieldOffset) in ThreadLocalRandom and friends; ThreadLocal itself is in Swift
                        ("threadLocals", "Ljava/lang/Object;"), ("inheritableThreadLocals", "Ljava/lang/Object;"),
                        ("inheritedAccessControlContext", "Ljava/lang/Object;"), ("contextClassLoaderField", "Ljava/lang/Object;")]
            d.statics = [("defaultUncaughtExceptionHandler", "Ljava/lang/Thread$UncaughtExceptionHandler;"), ("threadSeq", "J")]

            func setup(_ vm: VM, _ t: JObject, target: JObject?, name: String?) throws {
                let c = try vm.cls(T)
                let seq = c.staticPrims[1] + 1; c.staticPrims[1] = seq
                t.setRef("target", target)
                t.setRef("name", vm.string(name ?? "Thread-\(seq)"))
                t.setInt("priority", 5)
                let cur = try currentThread(vm)
                if cur !== t { t.setInt("daemon", cur.int("daemon")) }
                let r = vm.threads.newRecord(name: name ?? "Thread-\(seq)")
                r.alive = false   // not started yet
                vm.threads.register(r, for: t)
                t.prims[t.cls.instanceField("tid")!.slot] = r.id
            }
            d.m("<init>()V") { vm, a in try setup(vm, a[0].obj!, target: nil, name: nil); return .void }
            d.m("<init>(Ljava/lang/Runnable;)V") { vm, a in try setup(vm, a[0].obj!, target: a[1].obj, name: nil); return .void }
            d.m("<init>(Ljava/lang/String;)V") { vm, a in try setup(vm, a[0].obj!, target: nil, name: vm.str(a[1])); return .void }
            d.m("<init>(Ljava/lang/Runnable;Ljava/lang/String;)V") { vm, a in try setup(vm, a[0].obj!, target: a[1].obj, name: vm.str(a[2])); return .void }
            d.m("<init>(Ljava/lang/ThreadGroup;Ljava/lang/Runnable;)V") { vm, a in try setup(vm, a[0].obj!, target: a[2].obj, name: nil); return .void }
            d.m("<init>(Ljava/lang/ThreadGroup;Ljava/lang/String;)V") { vm, a in try setup(vm, a[0].obj!, target: nil, name: vm.str(a[2])); return .void }
            d.m("<init>(Ljava/lang/ThreadGroup;Ljava/lang/Runnable;Ljava/lang/String;)V") { vm, a in try setup(vm, a[0].obj!, target: a[2].obj, name: vm.str(a[3])); return .void }
            d.m("<init>(Ljava/lang/ThreadGroup;Ljava/lang/Runnable;Ljava/lang/String;J)V") { vm, a in try setup(vm, a[0].obj!, target: a[2].obj, name: vm.str(a[3])); return .void }

            d.s("currentThread()Ljava/lang/Thread;") { vm, _ in .ref(try currentThread(vm)) }
            // interruptible NIO channels: interrupting a thread blocked in a channel is not wired, so nothing to record
            d.s("blockedOn(Lsun/nio/ch/Interruptible;)V") { _, _ in .void }
            d.m("run()V") { vm, a in
                if let t = a[0].obj!.refField("target") { try vm.callVirtual(t, "run", "()V") }
                return .void
            }
            d.m("start()V") { vm, a in
                let t = a[0].obj!
                if t.int("started") != 0 { throw try vm.javaException("Ljava/lang/IllegalThreadStateException;", "already started") }
                t.setInt("started", 1)
                let name = (t.refField("name") as? JString)?.value ?? "Thread"
                let r = vm.threads.start(vm, t, name: name) { vm in try vm.callVirtual(t, "run", "()V") }
                vm.threads.register(r, for: t)
                t.prims[t.cls.instanceField("tid")!.slot] = r.id
                return .void
            }
            d.m("getName()Ljava/lang/String;") { _, a in .ref(a[0].obj!.refField("name")) }
            d.m("setName(Ljava/lang/String;)V") { _, a in a[0].obj!.setRef("name", a[1].obj); return .void }
            d.m("getId()J") { _, a in .j(a[0].obj!.prims[a[0].obj!.cls.instanceField("tid")!.slot]) }
            d.m("threadId()J") { _, a in .j(a[0].obj!.prims[a[0].obj!.cls.instanceField("tid")!.slot]) }
            d.m("getPriority()I") { _, a in .i(a[0].obj!.int("priority")) }
            d.m("setPriority(I)V") { _, a in a[0].obj!.setInt("priority", a[1].int); return .void }
            d.m("isDaemon()Z") { _, a in .i(a[0].obj!.int("daemon")) }
            d.m("setDaemon(Z)V") { _, a in a[0].obj!.setInt("daemon", a[1].int); return .void }
            d.m("getState()Ljava/lang/Thread$State;") { vm, a in
                let t = a[0].obj!
                let state: String
                if t.int("started") == 0 { state = "NEW" }
                else if let r = vm.threads.record(of: t), r.alive { state = r === vm.threads.current ? "RUNNABLE" : "WAITING" }
                else { state = "TERMINATED" }
                let c = try vm.cls("Ljava/lang/Thread$State;")
                try vm.ensureInit(c)
                return .ref(c.staticRefs[c.staticFields[state]!.slot])
            }
            d.m("isAlive()Z") { vm, a in .z(vm.threads.record(of: a[0].obj!).map { $0.alive && a[0].obj!.int("started") != 0 } ?? false) }
            d.m("isVirtual()Z") { _, _ in .z(false) }
            d.m("interrupt()V") { vm, a in if let r = vm.threads.record(of: a[0].obj!) { vm.threads.interrupt(r) }; return .void }
            d.m("isInterrupted()Z") { vm, a in .z(vm.threads.record(of: a[0].obj!)?.interrupted ?? false) }
            d.s("interrupted()Z") { vm, _ in
                let r = vm.threads.current; let was = r.interrupted; r.interrupted = false; return .z(was)
            }
            d.m("join()V") { vm, a in if let r = vm.threads.record(of: a[0].obj!) { try vm.threads.join(r, millis: 0) }; return .void }
            d.m("join(J)V") { vm, a in if let r = vm.threads.record(of: a[0].obj!) { try vm.threads.join(r, millis: a[1].long) }; return .void }
            let sleep: NativeFn = { vm, a in
                if !(try vm.threads.sleep(millis: a[0].long)) { throw try vm.javaException("Ljava/lang/InterruptedException;", "sleep interrupted") }
                return .void
            }
            d.s("sleep(J)V", sleep)
            d.s("sleep(JI)V", sleep)
            d.s("yield()V") { vm, _ in vm.threads.yieldIfContended(); return .void }
            d.s("onSpinWait()V") { vm, _ in vm.threads.yieldIfContended(); return .void }
            d.s("holdsLock(Ljava/lang/Object;)Z") { vm, a in .z(a[0].obj.map { vm.threads.holdsLock($0) } ?? false) }
            d.m("getContextClassLoader()Ljava/lang/ClassLoader;") { vm, a in
                .ref(try a[0].obj!.refField("contextClassLoader") ?? ClassLoaders.appLoader(vm))
            }
            d.m("setContextClassLoader(Ljava/lang/ClassLoader;)V") { _, a in a[0].obj!.setRef("contextClassLoader", a[1].obj); return .void }
            // no handler of its own: the thread group's, which hands over to the default handler (or dies as uncaught)
            d.m("getUncaughtExceptionHandler()Ljava/lang/Thread$UncaughtExceptionHandler;") { vm, a in
                if let h = a[0].obj!.refField("uncaughtExceptionHandler") { return .ref(h) }
                if let g = vm.singletons["threadgroup-handler"] { return .ref(g) }
                let g = try vm.new("Lapknative/ThreadGroupHandler;"); vm.singletons["threadgroup-handler"] = g
                return .ref(g)
            }
            d.m("setUncaughtExceptionHandler(Ljava/lang/Thread$UncaughtExceptionHandler;)V") { _, a in a[0].obj!.setRef("uncaughtExceptionHandler", a[1].obj); return .void }
            d.s("getDefaultUncaughtExceptionHandler()Ljava/lang/Thread$UncaughtExceptionHandler;") { vm, _ in .ref(try vm.cls(T).staticRefs[0]) }
            d.s("setDefaultUncaughtExceptionHandler(Ljava/lang/Thread$UncaughtExceptionHandler;)V") { vm, a in try vm.cls(T).staticRefs[0] = a[0].obj; return .void }
            d.s("getAllStackTraces()Ljava/util/Map;") { vm, _ in
                let m = try vm.new("Ljava/util/HashMap;"); try vm.callVirtual(m, "<init>", "()V")
                _ = try currentThread(vm)
                for t in vm.threads.liveJavaThreads {
                    try vm.callVirtual(m, "put", "(Ljava/lang/Object;Ljava/lang/Object;)Ljava/lang/Object;",
                                       [.ref(t), .ref(try vm.newArray("[Ljava/lang/StackTraceElement;", 0))])
                }
                return .ref(m)
            }
            d.m("getStackTrace()[Ljava/lang/StackTraceElement;") { vm, _ in .ref(try vm.newArray("[Ljava/lang/StackTraceElement;", 0)) }
            d.m("checkAccess()V") { _, _ in .void }
            d.m("toString()Ljava/lang/String;") { vm, a in vm.jstr("Thread[\((a[0].obj!.refField("name") as? JString)?.value ?? ""),\(a[0].obj!.int("priority")),main]") }
            d.m("getThreadGroup()Ljava/lang/ThreadGroup;") { _, a in .ref(a[0].obj!.refField("group")) }
        }

        // ThreadLocal: values live in the VM thread record, keyed by the ThreadLocal object.
        fw.define("Ljava/lang/ThreadLocal;") { d in
            d.noop("<init>()V")
            d.m("initialValue()Ljava/lang/Object;") { _, _ in .null }
            d.m("get()Ljava/lang/Object;") { vm, a in
                let tl = a[0].obj!, r = vm.threads.current, k = ObjectIdentifier(tl)
                if let e = r.threadLocals[k] { return .ref(e.value) }
                let v = try vm.callVirtual(tl, "initialValue", "()Ljava/lang/Object;").obj
                r.threadLocals[k] = (tl, v)
                return .ref(v)
            }
            d.m("set(Ljava/lang/Object;)V") { vm, a in vm.threads.current.threadLocals[ObjectIdentifier(a[0].obj!)] = (a[0].obj!, a[1].obj); return .void }
            d.m("remove()V") { vm, a in vm.threads.current.threadLocals[ObjectIdentifier(a[0].obj!)] = nil; return .void }
            d.s("withInitial(Ljava/util/function/Supplier;)Ljava/lang/ThreadLocal;") { vm, a in
                let tl = try vm.new("Ljava/lang/ThreadLocal$SuppliedThreadLocal;")
                tl.setRef("supplier", a[0].obj)
                return .ref(tl)
            }
        }
        fw.define("Ljava/lang/ThreadLocal$SuppliedThreadLocal;", "Ljava/lang/ThreadLocal;") { d in
            d.fields = [("supplier", "Ljava/util/function/Supplier;")]
            d.m("initialValue()Ljava/lang/Object;") { vm, a in
                guard let s = a[0].obj!.refField("supplier") else { return .null }
                return try vm.callVirtual(s, "get", "()Ljava/lang/Object;")
            }
        }
        fw.define("Ljava/lang/InheritableThreadLocal;", "Ljava/lang/ThreadLocal;") { d in d.noop("<init>()V") }

        fw.define("Ljava/util/concurrent/locks/LockSupport;") { d in
            d.s("park()V") { vm, _ in try vm.threads.park(vm, absolute: false, time: 0); return .void }
            d.s("park(Ljava/lang/Object;)V") { vm, a in
                vm.threads.current.blocker = a[0].obj
                defer { vm.threads.current.blocker = nil }
                try vm.threads.park(vm, absolute: false, time: 0); return .void
            }
            d.s("parkNanos(J)V") { vm, a in if a[0].long > 0 { try vm.threads.park(vm, absolute: false, time: a[0].long) }; return .void }
            d.s("parkNanos(Ljava/lang/Object;J)V") { vm, a in if a[1].long > 0 { try vm.threads.park(vm, absolute: false, time: a[1].long) }; return .void }
            d.s("parkUntil(J)V") { vm, a in try vm.threads.park(vm, absolute: true, time: a[0].long); return .void }
            d.s("parkUntil(Ljava/lang/Object;J)V") { vm, a in try vm.threads.park(vm, absolute: true, time: a[1].long); return .void }
            d.s("unpark(Ljava/lang/Thread;)V") { vm, a in vm.threads.unpark(a[0].obj); return .void }
            d.s("getBlocker(Ljava/lang/Thread;)Ljava/lang/Object;") { vm, a in .ref(a[0].obj.flatMap { vm.threads.record(of: $0)?.blocker }) }
            d.s("setCurrentBlocker(Ljava/lang/Object;)V") { vm, a in vm.threads.current.blocker = a[0].obj; return .void }
        }
    }

    /// The java.lang.Thread object of the running thread (the main one is made on first use).
    static func currentThread(_ vm: VM) throws -> JObject { try threadObject(vm, vm.threads.current) }

    /// The java.lang.Thread for a VM thread, made on first use for threads Java did not start (the main thread).
    static func threadObject(_ vm: VM, _ r: VMThreads.Record) throws -> JObject {
        if let t = r.javaThread { return t }
        let c = try vm.cls(T)
        let t = try vm.new(c)
        t.setRef("name", vm.string(r.name))
        t.setInt("priority", 5)
        t.setInt("started", 1)
        t.prims[c.instanceField("tid")!.slot] = r.id
        r.strongJavaThread = t
        vm.threads.register(r, for: t)
        return t
    }

    static func uncaughtHandler(_ vm: VM, _ t: JObject) throws -> JObject? {
        if let h = t.refField("uncaughtExceptionHandler") { return h }
        return try vm.cls(T).staticRefs[0]
    }

    /// Object.wait/notify (registered into the Object bridge).
    static func objectMonitorMethods(_ d: Framework.Def) {
        d.m("wait()V") { vm, a in try vm.threads.wait(vm, a[0].obj!, millis: 0); return .void }
        d.m("wait(J)V") { vm, a in try vm.threads.wait(vm, a[0].obj!, millis: a[1].long); return .void }
        d.m("wait(JI)V") { vm, a in try vm.threads.wait(vm, a[0].obj!, millis: max(a[1].long, 1)); return .void }
        d.m("notify()V") { vm, a in try vm.threads.notify(vm, a[0].obj!, all: false); return .void }
        d.m("notifyAll()V") { vm, a in try vm.threads.notify(vm, a[0].obj!, all: true); return .void }
    }
}
