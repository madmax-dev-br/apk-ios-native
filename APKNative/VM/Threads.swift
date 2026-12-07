import Foundation

/// Java threads as real iOS threads under one VM lock (like CPython's GIL).
///
/// Every java.lang.Thread runs on its own Foundation Thread, but only the thread holding the VM lock executes bytecode
/// or touches VM state. The lock is a FIFO ticket lock, so a waiting thread (the UI thread with a tap) gets it at the
/// next yield point of the running one. Yield points: every few thousand calls/backward branches, and every blocking
/// wait (park, sleep, join, Object.wait, a contended monitor), which releases the lock while it waits.
/// The Android main thread is the iOS main thread: UI events take the lock before entering Java.
final class VMThreads {
    /// One Java thread.
    final class Record {
        let id: Int64
        weak var javaThread: JObject?
        var strongJavaThread: JObject?        // kept while the thread runs
        var name: String
        var permit = false                    // LockSupport.park permit
        var interrupted = false
        var alive = true
        var notified = false                  // Object.wait: set by notify
        var threadLocals: [ObjectIdentifier: (key: JObject, value: JObject?)] = [:]
        var blocker: JObject?
        var frames: [JMethod] = []            // Java call stack (bytecode methods), for Throwable stack traces
        init(id: Int64, name: String) { self.id = id; self.name = name }
    }

    /// A Java object's monitor.
    final class Monitor {
        var owner: Record?
        var count = 0
        var waiters: [Record] = []
    }

    private let cond = NSCondition()          // guards the ticket lock and every wait below
    private var nextTicket = 0
    private var serving = 0
    private var holder: Record?
    private var nextId: Int64 = 1
    private(set) var main: Record!
    private var monitors: [ObjectIdentifier: Monitor] = [:]   // weak by object identity: removed when unowned and unused
    private var monitorObjects: [ObjectIdentifier: JObject] = [:]
    var count: Int { liveThreads }
    private var liveThreads = 1
    private var key = pthread_key_t()

    init() {
        pthread_key_create(&key, nil)
        main = newRecord(name: "main")
        bind(main)
    }

    func newRecord(name: String) -> Record {
        cond.lock(); defer { cond.unlock() }
        let r = Record(id: nextId, name: name); nextId += 1
        return r
    }

    private func bind(_ r: Record) { pthread_setspecific(key, Unmanaged.passUnretained(r).toOpaque()) }

    /// The Java thread running on this OS thread.
    var current: Record {
        if let p = pthread_getspecific(key) { return Unmanaged<Record>.fromOpaque(p).takeUnretainedValue() }
        return main   // a host callback on a thread the VM did not start runs as main
    }

    // MARK: VM lock

    /// Takes the VM lock for the calling thread (re-entrant for the holder).
    func acquire() {
        let me = current
        cond.lock()
        if holder === me { cond.unlock(); return }
        let ticket = nextTicket; nextTicket += 1
        while serving != ticket || holder != nil { cond.wait() }
        holder = me
        cond.unlock()
    }

    func release() {
        cond.lock()
        holder = nil; serving += 1
        cond.broadcast()
        cond.unlock()
    }

    /// Runs `body` holding the VM lock (the entry point of UI events, timers and host callbacks).
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        let me = current
        cond.lock(); let already = holder === me; cond.unlock()
        if already { return try body() }
        acquire()
        defer { release() }
        return try body()
    }

    private var ticks = 0
    /// Called by the interpreter at calls and backward branches: lets a waiting thread in every so often.
    @inline(__always) func tick() {
        ticks &+= 1
        if ticks & 2047 == 0 { yieldIfContended() }
    }

    func yieldIfContended() {
        cond.lock()
        let contended = nextTicket > serving
        cond.unlock()
        guard contended else { return }
        release()
        acquire()
    }

    /// Releases the VM lock while `wait` blocks on `cond` (which it receives locked); re-takes it afterwards.
    private func blocking(_ wait: () -> Void) {
        cond.lock()
        holder = nil; serving += 1
        cond.broadcast()
        wait()
        let ticket = nextTicket; nextTicket += 1
        while serving != ticket || holder != nil { cond.wait() }
        holder = current
        cond.unlock()
    }

    // MARK: starting threads

    /// Thread.start(): a new OS thread that runs `run()` of the Java Thread object under the VM lock.
    func start(_ vm: VM, _ thread: JObject, name: String, run: @escaping (VM) throws -> Void) -> Record {
        let r = newRecord(name: name)
        r.javaThread = thread; r.strongJavaThread = thread
        cond.lock(); liveThreads += 1; cond.unlock()
        let t = Thread { [weak vm] in
            self.bind(r)
            self.acquire()
            if let vm {
                do { try run(vm) } catch {
                    vm.threadDied(r, error)
                }
            }
            self.cond.lock()
            r.alive = false; r.strongJavaThread = nil; self.liveThreads -= 1
            self.cond.broadcast()
            self.cond.unlock()
            self.release()
        }
        t.name = "java:" + name
        t.stackSize = 16 << 20   // the interpreter recurses per Java call
        t.start()
        return r
    }

    func join(_ r: Record, millis: Int64) throws {
        let deadline = millis > 0 ? Date(timeIntervalSinceNow: Double(millis) / 1000) : nil
        blocking {
            while r.alive && !current.interrupted {
                if let d = deadline { if !cond.wait(until: d) { break } } else { cond.wait() }
            }
        }
    }

    // MARK: park / sleep

    func park(_ vm: VM, absolute: Bool, time: Int64) throws {
        let me = current
        if me === main, liveThreads == 1, !me.permit, time == 0 {
            throw VMFailure(message: "a thread principal ficaria parada para sempre (LockSupport.park sem outra thread viva)")
        }
        let deadline: Date? = absolute ? Date(timeIntervalSince1970: Double(time) / 1000)
            : time > 0 ? Date(timeIntervalSinceNow: Double(time) / 1e9) : nil
        blocking {
            while !me.permit && !me.interrupted {
                if let d = deadline { if !cond.wait(until: d) { break } } else { cond.wait() }
            }
            me.permit = false
        }
    }

    func unpark(_ thread: JObject?) {
        guard let thread, let r = record(of: thread) else { return }
        cond.lock(); r.permit = true; cond.broadcast(); cond.unlock()
    }

    func sleep(millis: Int64) throws -> Bool {
        let me = current
        let deadline = Date(timeIntervalSinceNow: Double(max(0, millis)) / 1000)
        var interrupted = false
        blocking {
            while !me.interrupted { if !cond.wait(until: deadline) { break } }
            interrupted = me.interrupted
            if interrupted { me.interrupted = false }
        }
        return !interrupted
    }

    func interrupt(_ r: Record) {
        cond.lock(); r.interrupted = true; cond.broadcast(); cond.unlock()
    }

    private var records: [ObjectIdentifier: Record] = [:]
    /// Debug aid (env APKNATIVE_STACKS=<seconds>): every few seconds, takes the VM lock and prints each live thread's
    /// innermost Java frames, to see where a busy or stuck app is.
    func startStackDumps(every seconds: Double) {
        let me = newRecord(name: "stack-dump")
        Thread.detachNewThread { [self] in
            bind(me)
            while true {
                Thread.sleep(forTimeInterval: seconds)
                acquire()
                let text = "[vm] pilhas Java:" + stacksText(depth: 8)
                release()
                print(text)
            }
        }
    }

    /// The innermost Java frames of every live thread. Call it holding the VM lock.
    func stacksText(depth: Int) -> String {
        var text = ""
        for r in [main!] + records.values.filter({ $0.alive && $0 !== main }) {
            text += "\n  [\(r.name)]" + r.frames.suffix(depth).reversed().map { "\n    \($0.pretty)" }.joined()
        }
        return text
    }

    /// The Java thread holding the VM lock now, if any (debug panel, watchdog).
    var holderName: String? { cond.lock(); defer { cond.unlock() }; return holder?.name }

    /// Debug panel: runs `body` holding the VM lock if it frees up within `timeout`, without queueing behind the
    /// running threads for longer (a hung app must not hang the panel). Returns false when it gave up.
    func lockedIfFree(timeout: TimeInterval, _ body: () -> Void) -> Bool {
        let me = current
        cond.lock()
        if holder === me { cond.unlock(); body(); return true }
        let deadline = Date().addingTimeInterval(timeout)
        while !(holder == nil && serving == nextTicket) {
            if !cond.wait(until: deadline) { cond.unlock(); return false }
        }
        nextTicket += 1; holder = me
        cond.unlock()
        body()
        release()
        return true
    }

    /// The Java Thread objects of the threads still running (for Thread.getAllStackTraces / enumerate).
    var liveJavaThreads: [JObject] { records.values.filter(\.alive).compactMap(\.javaThread) }
    func record(of thread: JObject) -> Record? { records[ObjectIdentifier(thread)] }
    func register(_ r: Record, for thread: JObject) { records[ObjectIdentifier(thread)] = r; r.javaThread = thread }

    // MARK: monitors (synchronized, Object.wait/notify)

    private func monitor(_ o: JObject) -> Monitor {
        let k = ObjectIdentifier(o)
        if let m = monitors[k] { return m }
        let m = Monitor(); monitors[k] = m; monitorObjects[k] = o
        return m
    }

    func monitorEnter(_ o: JObject) { take(o, count: nil) }

    /// Takes o's monitor for the current thread: one more level (count nil) or exactly `count` levels (after wait).
    /// After blocking, the monitor is looked up again: the owner's last exit may have dropped the old entry, and
    /// owning that stale entry would make this thread's own monitor-exit fail (and the synchronized block's catch-all
    /// handler, which exits again, spin forever).
    private func take(_ o: JObject, count: Int?) {
        let me = current
        while true {
            let m = monitor(o)
            if m.owner == nil || m.owner === me {
                m.owner = me
                if let count { m.count = count } else { m.count += 1 }
                return
            }
            blocking { while m.owner != nil { cond.wait() } }
        }
    }

    func monitorExit(_ vm: VM, _ o: JObject) throws {
        let k = ObjectIdentifier(o)
        guard let m = monitors[k], m.owner === current else {
            throw try vm.javaException("Ljava/lang/IllegalMonitorStateException;", "monitor-exit by a thread that does not own it")
        }
        m.count -= 1
        if m.count == 0 {
            m.owner = nil
            if m.waiters.isEmpty { monitors[k] = nil; monitorObjects[k] = nil }
            cond.lock(); cond.broadcast(); cond.unlock()
        }
    }

    func holdsLock(_ o: JObject) -> Bool { monitors[ObjectIdentifier(o)]?.owner === current }

    func wait(_ vm: VM, _ o: JObject, millis: Int64) throws {
        let me = current
        guard let m = monitors[ObjectIdentifier(o)], m.owner === me else {
            throw try vm.javaException("Ljava/lang/IllegalMonitorStateException;", "wait() without holding the lock")
        }
        if me === main, liveThreads == 1, millis == 0 {
            throw VMFailure(message: "a thread principal ficaria esperando para sempre (Object.wait sem outra thread viva)")
        }
        let saved = m.count
        m.owner = nil; m.count = 0
        me.notified = false
        m.waiters.append(me)
        let deadline = millis > 0 ? Date(timeIntervalSinceNow: Double(millis) / 1000) : nil
        blocking {
            while !me.notified && !me.interrupted {
                if let d = deadline { if !cond.wait(until: d) { break } } else { cond.wait() }
            }
        }
        m.waiters.removeAll { $0 === me }
        take(o, count: saved)
        if me.interrupted {
            me.interrupted = false
            throw try vm.javaException("Ljava/lang/InterruptedException;")
        }
    }

    func notify(_ vm: VM, _ o: JObject, all: Bool) throws {
        guard let m = monitors[ObjectIdentifier(o)], m.owner === current else {
            throw try vm.javaException("Ljava/lang/IllegalMonitorStateException;", "notify() without holding the lock")
        }
        cond.lock()
        if all { m.waiters.forEach { $0.notified = true }; m.waiters.removeAll() }
        else if !m.waiters.isEmpty { m.waiters.removeFirst().notified = true }
        cond.broadcast()
        cond.unlock()
    }
}

extension VM {
    /// An uncaught throwable on a background thread: Thread's handler (or the default one), else the app stops with it.
    func threadDied(_ r: VMThreads.Record, _ error: Error) {
        if let e = error as? JavaException {
            let msg = (try? callVirtual(e.obj, "toString", "()Ljava/lang/String;")).flatMap { str($0) } ?? e.obj.cls.javaName
            let stack = JavaStack.text(e.obj, limit: 6)
            trace("thread \(r.name) terminou com \(msg)\n\(stack)")
        } else {
            trace("thread \(r.name) terminou com \(error)")
        }
        if let e = error as? JavaException, let t = r.javaThread {
            if let h = (try? JavaThreads.uncaughtHandler(self, t)) ?? nil {
                _ = try? callVirtual(h, "uncaughtException", "(Ljava/lang/Thread;Ljava/lang/Throwable;)V", [.ref(t), .ref(e.obj)])
                return
            }
        }
        let host = self.host
        DispatchQueue.main.async { host?.crash(error, during: "thread \(r.name)") }
    }
}
