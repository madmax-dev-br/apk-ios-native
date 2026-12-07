import Foundation

/// sun.nio.ch natives (FileChannel over POSIX: reads and writes through the NativeHeap addresses of direct buffers,
/// fcntl locks) and java.util.logging (Logger and Level as bridges that print to the console).
enum JavaNio {
    // sun.nio.ch.IOStatus
    static let EOF: Int64 = -1, UNAVAILABLE: Int64 = -2, INTERRUPTED: Int64 = -3

    static func natives() -> [String: NativeMethods.Impl] {
        let D = "Lsun/nio/ch/FileDispatcherImpl;.", C = "Lsun/nio/ch/FileChannelImpl;.", U = "Lsun/nio/ch/IOUtil;.",
            FD = "Ljava/io/FileDescriptor;", heap = NativeHeap.shared
        func fd(_ v: Value) -> Int32 { Posix.fd(v) }
        /// A byte count, EOF or UNAVAILABLE from a read/write result; any other failure becomes an IOException.
        func status(_ vm: VM, _ n: Int, _ what: String, eofOnZero: Bool) throws -> Int64 {
            if n > 0 { return Int64(n) }
            if n == 0 { return eofOnZero ? EOF : 0 }
            if errno == EAGAIN { return UNAVAILABLE }
            if errno == EINTR { return INTERRUPTED }
            throw try Posix.ioException(vm, "\(what): \(String(cString: strerror(errno)))")
        }
        func read(_ vm: VM, _ f: Int32, _ address: Int64, _ len: Int, at pos: Int64?) throws -> Int64 {
            guard len > 0 else { return 0 }
            var buf = [UInt8](repeating: 0, count: len)
            let n = buf.withUnsafeMutableBytes { p in pos.map { pread(f, p.baseAddress, len, off_t($0)) } ?? Darwin.read(f, p.baseAddress, len) }
            if n > 0 { try heap.write(vm, address, Array(buf[0..<n])) }
            return try status(vm, n, "read", eofOnZero: true)
        }
        func write(_ vm: VM, _ f: Int32, _ address: Int64, _ len: Int, at pos: Int64?) throws -> Int64 {
            guard len > 0 else { return 0 }
            let bytes = try heap.read(vm, address, len)
            let n = bytes.withUnsafeBytes { p in pos.map { pwrite(f, p.baseAddress, len, off_t($0)) } ?? Darwin.write(f, p.baseAddress, len) }
            return try status(vm, n, "write", eofOnZero: false)
        }
        /// struct iovec[] at `address`: (base, len) pairs of 8-byte little-endian words.
        func iovecs(_ vm: VM, _ address: Int64, _ count: Int) throws -> [(Int64, Int)] {
            let raw = try heap.read(vm, address, count * 16)
            func word(_ i: Int) -> Int64 { (0..<8).reduce(Int64(0)) { $0 | Int64(raw[i + $1]) << (8 * Int64($1)) } }
            return (0..<count).map { (word($0 * 16), Int(word($0 * 16 + 8))) }
        }
        return [
            C + "initIDs()J": { _, _ in .j(Int64(getpagesize())) },   // allocation granularity
            C + "position0(\(FD)J)J": { vm, a in
                let f = fd(a[1]), off = a[2].long
                let r = off < 0 ? lseek(f, 0, SEEK_CUR) : lseek(f, off_t(off), SEEK_SET)
                if r < 0 { throw try Posix.ioException(vm, "lseek failed") }
                return .j(Int64(r))
            },
            C + "map0(IJJ)J": { vm, _ in throw try Posix.ioException(vm, "FileChannel.map: memória mapeada não suportada no APK Native") },
            C + "unmap0(JJ)I": { _, _ in .i(0) },
            C + "transferTo0(\(FD)JJ\(FD))J": { _, _ in .j(-4) },   // IOStatus.UNSUPPORTED: the Java fallback copies
            D + "read0(\(FD)JI)I": { vm, a in .i(Int32(try read(vm, fd(a[0]), a[1].long, Int(a[2].int), at: nil))) },
            D + "pread0(\(FD)JIJ)I": { vm, a in .i(Int32(try read(vm, fd(a[0]), a[1].long, Int(a[2].int), at: a[3].long))) },
            D + "write0(\(FD)JI)I": { vm, a in .i(Int32(try write(vm, fd(a[0]), a[1].long, Int(a[2].int), at: nil))) },
            D + "pwrite0(\(FD)JIJ)I": { vm, a in .i(Int32(try write(vm, fd(a[0]), a[1].long, Int(a[2].int), at: a[3].long))) },
            D + "readv0(\(FD)JI)J": { vm, a in
                var total: Int64 = 0
                for (base, len) in try iovecs(vm, a[1].long, Int(a[2].int)) {
                    let n = try read(vm, fd(a[0]), base, len, at: nil)
                    if n < 0 { return .j(total > 0 ? total : n) }
                    total += n
                    if n < len { break }
                }
                return .j(total)
            },
            D + "writev0(\(FD)JI)J": { vm, a in
                var total: Int64 = 0
                for (base, len) in try iovecs(vm, a[1].long, Int(a[2].int)) {
                    let n = try write(vm, fd(a[0]), base, len, at: nil)
                    if n < 0 { return .j(total > 0 ? total : n) }
                    total += n
                    if n < len { break }
                }
                return .j(total)
            },
            D + "size0(\(FD))J": { vm, a in
                var st = stat()
                if fstat(fd(a[0]), &st) != 0 { throw try Posix.ioException(vm, "fstat failed") }
                return .j(Int64(st.st_size))
            },
            D + "truncate0(\(FD)J)I": { vm, a in
                if ftruncate(fd(a[0]), off_t(a[1].long)) != 0 { throw try Posix.ioException(vm, "ftruncate failed") }
                return .i(0)
            },
            D + "force0(\(FD)Z)I": { _, a in .i(fsync(fd(a[0]))) },
            // fcntl record locks: LOCKED 0, NO_LOCK -1. Locks are per process, and only this process uses the file.
            D + "lock0(\(FD)ZJJZ)I": { vm, a in
                var fl = flock()
                fl.l_type = Int16(a[4].bool ? F_RDLCK : F_WRLCK); fl.l_whence = Int16(SEEK_SET)
                fl.l_start = off_t(a[2].long); fl.l_len = a[3].long == Int64.max ? 0 : off_t(a[3].long)
                if fcntl(fd(a[0]), a[1].bool ? F_SETLKW : F_SETLK, &fl) == 0 { return .i(0) }
                if errno == EAGAIN || errno == EACCES { return .i(-1) }
                if errno == EINTR { return .i(2) }
                throw try Posix.ioException(vm, "lock failed")
            },
            D + "release0(\(FD)JJ)V": { _, a in
                var fl = flock()
                fl.l_type = Int16(F_UNLCK); fl.l_whence = Int16(SEEK_SET)
                fl.l_start = off_t(a[1].long); fl.l_len = a[2].long == Int64.max ? 0 : off_t(a[2].long)
                _ = fcntl(fd(a[0]), F_SETLK, &fl)
                return .void
            },
            D + "close0(\(FD))V": { _, a in
                let f = fd(a[0]); if f >= 0 { Darwin.close(f); a[0].obj?.setInt("descriptor", -1) }; return .void
            },
            D + "preClose0(\(FD))V": { _, _ in .void },
            D + "closeIntFD(I)V": { _, a in Darwin.close(a[0].int); return .void },
            U + "fdVal(\(FD))I": { _, a in .i(fd(a[0])) },
            U + "setfdVal(\(FD)I)V": { _, a in a[0].obj?.setInt("descriptor", a[1].int); return .void },
            U + "fdLimit()I": { _, _ in .i(Int32(getdtablesize())) },
            U + "iovMax()I": { _, _ in .i(1024) },
            U + "configureBlocking(\(FD)Z)V": { _, a in
                let f = fd(a[0]), flags = fcntl(f, F_GETFL)
                _ = fcntl(f, F_SETFL, a[1].bool ? flags & ~O_NONBLOCK : flags | O_NONBLOCK)
                return .void
            },
            U + "makePipe(Z)J": { vm, a in
                var p: [Int32] = [0, 0]
                if pipe(&p) != 0 { throw try Posix.ioException(vm, "pipe failed") }
                if !a[0].bool { for f in p { _ = fcntl(f, F_SETFL, fcntl(f, F_GETFL) | O_NONBLOCK) } }
                return .j(Int64(p[0]) << 32 | Int64(p[1]))
            },
            U + "drain(I)Z": { _, a in
                var buf = [UInt8](repeating: 0, count: 128), any = false
                while buf.withUnsafeMutableBytes({ Darwin.read(a[0].int, $0.baseAddress, 128) }) > 0 { any = true }
                return .z(any)
            },
            U + "randomBytes([B)Z": { _, _ in .z(false) },
            "Lsun/nio/ch/NativeThread;.current()J": { _, _ in .j(0) },   // 0: no signal needed to interrupt
            "Lsun/nio/ch/NativeThread;.signal(J)V": { _, _ in .void },
            "Lsun/nio/ch/FileKey;.init(\(FD))V": { vm, a in
                var st = stat()
                if fstat(fd(a[1]), &st) != 0 { throw try Posix.ioException(vm, "fstat failed") }
                a[0].obj?.setLong("st_dev", Int64(st.st_dev)); a[0].obj?.setLong("st_ino", Int64(bitPattern: UInt64(st.st_ino)))
                return .void
            },
        ]
    }

    // MARK: java.util.logging

    static let LOGGER = "Ljava/util/logging/Logger;", LEVEL = "Ljava/util/logging/Level;", S = "Ljava/lang/String;",
               O = "Ljava/lang/Object;", T = "Ljava/lang/Throwable;"
    static let levels: [(String, Int32)] = [("OFF", Int32.max), ("SEVERE", 1000), ("WARNING", 900), ("INFO", 800),
                                            ("CONFIG", 700), ("FINE", 500), ("FINER", 400), ("FINEST", 300), ("ALL", Int32.min)]

    final class LevelPeer { let name: String; let value: Int32; init(_ n: String, _ v: Int32) { name = n; value = v } }
    final class LoggerPeer { let name: String; var level: Int32? = nil; init(_ n: String) { name = n } }

    static func register(_ fw: Framework) {
        fw.define(LEVEL, O, interfaces: ["Ljava/io/Serializable;"]) { d in
            d.statics = levels.map { ($0.0, LEVEL) }
            d.staticInit = { vm, c in
                for (i, (n, v)) in levels.enumerated() { let o = try vm.new(c); o.peer = LevelPeer(n, v); c.staticRefs[i] = o }
            }
            func p(_ v: Value) -> LevelPeer { v.obj?.peer as? LevelPeer ?? LevelPeer("INFO", 800) }
            d.m("intValue()I") { _, a in .i(p(a[0]).value) }
            d.m("getName()\(S)") { vm, a in vm.jstr(p(a[0]).name) }
            d.m("getLocalizedName()\(S)") { vm, a in vm.jstr(p(a[0]).name) }
            d.m("toString()\(S)") { vm, a in vm.jstr(p(a[0]).name) }
            d.m("hashCode()I") { _, a in .i(p(a[0]).value) }
            d.m("equals(\(O))Z") { _, a in .z((a[1].obj?.peer as? LevelPeer)?.value == p(a[0]).value) }
            d.s("parse(\(S))\(LEVEL)") { vm, a in
                let s = (vm.str(a[0]) ?? "").uppercased()
                guard let i = levels.firstIndex(where: { $0.0 == s || String($0.1) == s }) else {
                    throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "Bad level \"\(s)\"")
                }
                return .ref(try vm.cls(LEVEL).staticRefs[i])
            }
        }
        // libcore.dex's OpenJDK Handler reads LogManager (absent: loggers are the bridge above) in its constructor
        fw.overlay("Ljava/util/logging/Handler;") { d in
            d.m("<init>()V") { vm, a in
                let c = try vm.cls(LEVEL); try vm.ensureInit(c)
                a[0].obj?.setRef("logLevel", c.staticRefs[levels.count - 1])
                return .void
            }
            d.m("checkPermission()V") { _, _ in .void }
        }
        fw.define(LOGGER, O) { d in
            d.statics = [("GLOBAL_LOGGER_NAME", S)]
            d.staticInit = { vm, c in c.staticRefs[0] = vm.string("global") }
            func p(_ v: Value) -> LoggerPeer { v.obj!.peer as! LoggerPeer }
            func logger(_ vm: VM, _ name: String) throws -> Value {
                if let o = vm.singletons["logger:" + name] { return .ref(o) }
                let o = try vm.new(LOGGER); o.peer = LoggerPeer(name)
                vm.singletons["logger:" + name] = o
                return .ref(o)
            }
            func enabled(_ v: Value, _ level: Int32) -> Bool { level >= (p(v).level ?? 800) }   // INFO and up by default
            func emit(_ vm: VM, _ v: Value, _ level: Int32, _ msg: Value, _ thrown: Value = .null) throws {
                guard enabled(v, level) else { return }
                let name = levels.first { $0.1 == level }?.0 ?? String(level)
                var text = "[vm] \(name)/\(p(v).name): \(try vm.toJavaString(msg.obj))"
                if let t = thrown.obj { text += " — " + (try vm.toJavaString(t)) }
                print(text)
            }
            func level(_ v: Value) -> Int32 { (v.obj?.peer as? LevelPeer)?.value ?? 800 }
            d.s("getLogger(\(S))\(LOGGER)") { vm, a in try logger(vm, vm.str(a[0]) ?? "") }
            d.s("getLogger(\(S)\(S))\(LOGGER)") { vm, a in try logger(vm, vm.str(a[0]) ?? "") }
            d.s("getGlobal()\(LOGGER)") { vm, _ in try logger(vm, "global") }
            d.s("getAnonymousLogger()\(LOGGER)") { vm, _ in let o = try vm.new(LOGGER); o.peer = LoggerPeer(""); return .ref(o) }
            d.m("getName()\(S)") { vm, a in vm.jstr(p(a[0]).name) }
            d.m("isLoggable(\(LEVEL))Z") { _, a in .z(enabled(a[0], level(a[1]))) }
            d.m("setLevel(\(LEVEL))V") { _, a in p(a[0]).level = a[1].obj == nil ? nil : level(a[1]); return .void }
            d.m("getLevel()\(LEVEL)") { vm, a in
                guard let l = p(a[0]).level, let i = levels.firstIndex(where: { $0.1 == l }) else { return .null }
                return .ref(try vm.cls(LEVEL).staticRefs[i])
            }
            d.m("getParent()\(LOGGER)") { _, _ in .null }
            d.noop("setParent(\(LOGGER))V", "setUseParentHandlers(Z)V", "addHandler(Ljava/util/logging/Handler;)V",
                   "removeHandler(Ljava/util/logging/Handler;)V", "setFilter(Ljava/util/logging/Filter;)V")
            d.m("getHandlers()[Ljava/util/logging/Handler;") { vm, _ in .ref(try vm.newArray("[Ljava/util/logging/Handler;", 0)) }
            d.m("getUseParentHandlers()Z") { _, _ in .z(true) }
            d.m("log(\(LEVEL)\(S))V") { vm, a in try emit(vm, a[0], level(a[1]), a[2]); return .void }
            d.m("log(\(LEVEL)\(S)\(O))V") { vm, a in try emit(vm, a[0], level(a[1]), a[2]); return .void }
            d.m("log(\(LEVEL)\(S)[\(O))V") { vm, a in try emit(vm, a[0], level(a[1]), a[2]); return .void }
            d.m("log(\(LEVEL)\(S)\(T))V") { vm, a in try emit(vm, a[0], level(a[1]), a[2], a[3]); return .void }
            d.m("logp(\(LEVEL)\(S)\(S)\(S))V") { vm, a in try emit(vm, a[0], level(a[1]), a[4]); return .void }
            d.m("logp(\(LEVEL)\(S)\(S)\(S)\(T))V") { vm, a in try emit(vm, a[0], level(a[1]), a[4], a[5]); return .void }
            d.m("logp(\(LEVEL)\(S)\(S)\(S)\(O))V") { vm, a in try emit(vm, a[0], level(a[1]), a[4]); return .void }
            for (m, v) in [("severe", Int32(1000)), ("warning", 900), ("info", 800), ("config", 700), ("fine", 500),
                           ("finer", 400), ("finest", 300)] {
                d.m("\(m)(\(S))V") { vm, a in try emit(vm, a[0], v, a[1]); return .void }
            }
            d.noop("entering(\(S)\(S))V", "entering(\(S)\(S)\(O))V", "exiting(\(S)\(S))V", "exiting(\(S)\(S)\(O))V",
                   "throwing(\(S)\(S)\(T))V")
        }
    }
}
