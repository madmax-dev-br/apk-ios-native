import Foundation
import Darwin

/// java.nio.file on the default (Unix) provider: the natives of sun.nio.fs.UnixNativeDispatcher over Darwin, and
/// the Unsafe raw-memory calls its NativeBuffer paths go through (memory lives in NativeHeap).
enum UnixFS {
    static let D = "Lsun/nio/fs/UnixNativeDispatcher;", ATTRS = "Lsun/nio/fs/UnixFileAttributes;"

    static func register(_ fw: Framework) {
        for name in ["Ljdk/internal/misc/Unsafe;", "Lsun/misc/Unsafe;"] {
            if let d = fw.definition(name) { rawMemory(d) }
        }
        dispatcher(fw)
    }

    // MARK: Unsafe raw memory

    private static func rawMemory(_ d: Framework.Def) {
        let heap = NativeHeap.shared
        func le(_ b: [UInt8]) -> Int64 { b.enumerated().reduce(Int64(0)) { $0 | Int64($1.element) << (8 * Int64($1.offset)) } }
        func leBytes(_ v: Int64, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
        func signed(_ v: Int64, _ n: Int) -> Int64 { let s = Int64(64 - 8 * n); return (v << s) >> s }
        d.m("allocateMemory(J)J") { vm, a in .j(try heap.malloc(vm, Int(a[1].long))) }
        d.m("freeMemory(J)V") { _, a in heap.free(a[1].long); return .void }
        d.m("reallocateMemory(JJ)J") { vm, a in
            let n = Int(a[2].long), p = try heap.malloc(vm, n)
            if a[1].long != 0 {
                var old: [UInt8] = []
                for i in 0..<n { guard let b = try? heap.read(vm, a[1].long + Int64(i), 1) else { break }; old += b }
                try heap.write(vm, p, old); heap.free(a[1].long)
            }
            return .j(p)
        }
        d.m("setMemory(JJB)V") { vm, a in
            try heap.write(vm, a[1].long, [UInt8](repeating: UInt8(truncatingIfNeeded: a[3].int), count: Int(a[2].long))); return .void
        }
        d.m("setMemory(Ljava/lang/Object;JJB)V") { vm, a in
            let v = UInt8(truncatingIfNeeded: a[4].int), n = Int(a[3].long)
            if let arr = a[1].obj as? JArray { for i in 0..<n { arr.prims[Int(a[2].long) + i] = Int64(Int8(bitPattern: v)) } }
            else { try heap.write(vm, a[2].long, [UInt8](repeating: v, count: n)) }
            return .void
        }
        for (t, n) in [("Byte", 1), ("Short", 2), ("Char", 2), ("Int", 4), ("Long", 8)] {
            let jt = ["Byte": "B", "Short": "S", "Char": "C", "Int": "I", "Long": "J"][t]!
            d.m("get\(t)(J)\(jt)") { vm, a in
                let v = le(try heap.read(vm, a[1].long, n))
                switch jt { case "J": return .j(v); case "C": return .i(Int32(v & 0xffff)); default: return .i(Int32(truncatingIfNeeded: signed(v, n))) }
            }
            d.m("put\(t)(J\(jt))V") { vm, a in
                try heap.write(vm, a[1].long, leBytes(jt == "J" ? a[2].long : Int64(a[2].int), n)); return .void
            }
        }
        // copies between byte[] (offsets are indexes) and raw memory (null base)
        d.m("copyMemory(Ljava/lang/Object;JLjava/lang/Object;JJ)V") { vm, a in
            let n = Int(a[5].long)
            guard n > 0 else { return .void }
            var bytes: [UInt8]
            if let src = a[1].obj as? JArray { bytes = NativeHeap.bytes(of: src, Int(a[2].long), n) } else { bytes = try heap.read(vm, a[2].long, n) }
            if let dst = a[3].obj as? JArray { NativeHeap.store(bytes, into: dst, at: Int(a[4].long)) } else { try heap.write(vm, a[4].long, bytes) }
            return .void
        }
        d.m("copyMemory(JJJ)V") { vm, a in
            try heap.write(vm, a[2].long, try heap.read(vm, a[1].long, Int(a[3].long))); return .void
        }
    }

    // MARK: UnixNativeDispatcher

    private static func dispatcher(_ fw: Framework) {
        let heap = NativeHeap.shared
        func path(_ vm: VM, _ v: Value) throws -> String {
            let p = try heap.readCString(vm, v.long)
            return Posix.apkFile.flatMap { p == "/data/app/\(vm.apk.packageName)/base.apk" ? $0 : nil } ?? p
        }
        func unixError(_ vm: VM, _ err: Int32 = errno) throws -> JavaException {
            let c = try vm.cls("Lsun/nio/fs/UnixException;")
            let o = try vm.new(c)
            if let m = c.methods["<init>(I)V"] { _ = try vm.invoke(m, [.ref(o), .i(err)]) }
            o.peer = JavaStack(frames: vm.threads.current.frames.reversed().map(\.pretty))
            return JavaException(obj: o)
        }
        func bytes(_ vm: VM, _ b: [UInt8]) throws -> Value {
            let arr = try vm.newArray("[B", b.count)
            for (i, x) in b.enumerated() { arr.prims[i] = Int64(Int8(bitPattern: x)) }
            return .ref(arr)
        }
        func fill(_ o: JObject?, _ s: stat) {
            guard let o else { return }
            o.setInt("st_mode", Int32(s.st_mode)); o.setLong("st_ino", Int64(bitPattern: s.st_ino)); o.setLong("st_dev", Int64(s.st_dev))
            o.setLong("st_rdev", Int64(s.st_rdev)); o.setInt("st_nlink", Int32(s.st_nlink)); o.setInt("st_uid", Int32(bitPattern: s.st_uid))
            o.setInt("st_gid", Int32(bitPattern: s.st_gid)); o.setLong("st_size", s.st_size)
            o.setLong("st_atime_sec", Int64(s.st_atimespec.tv_sec)); o.setLong("st_atime_nsec", Int64(s.st_atimespec.tv_nsec))
            o.setLong("st_mtime_sec", Int64(s.st_mtimespec.tv_sec)); o.setLong("st_mtime_nsec", Int64(s.st_mtimespec.tv_nsec))
            o.setLong("st_ctime_sec", Int64(s.st_ctimespec.tv_sec)); o.setLong("st_ctime_nsec", Int64(s.st_ctimespec.tv_nsec))
            o.setLong("st_birthtime_sec", Int64(s.st_birthtimespec.tv_sec))
        }
        final class Dir { let p: UnsafeMutablePointer<DIR>; init(_ p: UnsafeMutablePointer<DIR>) { self.p = p } }
        var dirs = [Int64: Dir](), nextDir: Int64 = 1
        let lock = NSLock()

        _ = fw.overlay(D) { d in
            d.s("init()I") { _, _ in .i(0) }   // no openat family: the plain path calls are used
            d.s("getcwd()[B") { vm, _ in try bytes(vm, Array(FileManager.default.currentDirectoryPath.utf8)) }
            d.s("strerror(I)[B") { vm, a in try bytes(vm, Array(String(cString: Darwin.strerror(a[0].int)).utf8)) }
            d.s("dup(I)I") { vm, a in let r = Darwin.dup(a[0].int); if r < 0 { throw try unixError(vm) }; return .i(r) }
            d.s("open0(JII)I") { vm, a in
                let r = Darwin.open(try path(vm, a[0]), a[1].int, mode_t(truncatingIfNeeded: a[2].int))
                if r < 0 { throw try unixError(vm) }; return .i(r)
            }
            d.s("close(I)V") { _, a in Darwin.close(a[0].int); return .void }
            d.s("close0(I)V") { _, a in Darwin.close(a[0].int); return .void }
            d.s("read(IJI)I") { vm, a in
                var buf = [UInt8](repeating: 0, count: Int(a[2].int))
                let n = Darwin.read(a[0].int, &buf, buf.count)
                if n < 0 { throw try unixError(vm) }
                try heap.write(vm, a[1].long, Array(buf[0..<n])); return .i(Int32(n))
            }
            d.s("write(IJI)I") { vm, a in
                let b = try heap.read(vm, a[1].long, Int(a[2].int))
                let n = Darwin.write(a[0].int, b, b.count)
                if n < 0 { throw try unixError(vm) }; return .i(Int32(n))
            }
            d.s("stat0(J\(ATTRS))V") { vm, a in
                var s = Darwin.stat()
                if stat(try path(vm, a[0]), &s) != 0 { throw try unixError(vm) }
                fill(a[1].obj, s); return .void
            }
            d.s("lstat0(J\(ATTRS))V") { vm, a in
                var s = Darwin.stat()
                if Darwin.lstat(try path(vm, a[0]), &s) != 0 { throw try unixError(vm) }
                fill(a[1].obj, s); return .void
            }
            d.s("stat1(J)I") { vm, a in var s = Darwin.stat(); return .i(stat(try path(vm, a[0]), &s) == 0 ? Int32(s.st_mode) : 0) }
            d.s("fstat(I\(ATTRS))V") { vm, a in
                var s = Darwin.stat(); if Darwin.fstat(a[0].int, &s) != 0 { throw try unixError(vm) }
                fill(a[1].obj, s); return .void
            }
            d.s("access0(JI)V") { vm, a in if Darwin.access(try path(vm, a[0]), a[1].int) != 0 { throw try unixError(vm) }; return .void }
            d.s("exists0(J)Z") { vm, a in .z(Darwin.access(try path(vm, a[0]), F_OK) == 0) }
            d.s("mkdir0(JI)V") { vm, a in if Darwin.mkdir(try path(vm, a[0]), mode_t(truncatingIfNeeded: a[1].int)) != 0 { throw try unixError(vm) }; return .void }
            d.s("rmdir0(J)V") { vm, a in if Darwin.rmdir(try path(vm, a[0])) != 0 { throw try unixError(vm) }; return .void }
            d.s("unlink0(J)V") { vm, a in if Darwin.unlink(try path(vm, a[0])) != 0 { throw try unixError(vm) }; return .void }
            d.s("rename0(JJ)V") { vm, a in if Darwin.rename(try path(vm, a[0]), try path(vm, a[1])) != 0 { throw try unixError(vm) }; return .void }
            d.s("link0(JJ)V") { vm, a in if Darwin.link(try path(vm, a[0]), try path(vm, a[1])) != 0 { throw try unixError(vm) }; return .void }
            d.s("symlink0(JJ)V") { vm, a in if Darwin.symlink(try path(vm, a[0]), try path(vm, a[1])) != 0 { throw try unixError(vm) }; return .void }
            d.s("chmod0(JI)V") { vm, a in if Darwin.chmod(try path(vm, a[0]), mode_t(truncatingIfNeeded: a[1].int)) != 0 { throw try unixError(vm) }; return .void }
            d.s("fchmod(II)V") { vm, a in if Darwin.fchmod(a[0].int, mode_t(truncatingIfNeeded: a[1].int)) != 0 { throw try unixError(vm) }; return .void }
            d.s("chown0(JII)V") { _, _ in .void }
            d.s("lchown0(JII)V") { _, _ in .void }
            d.s("fchown(III)V") { _, _ in .void }
            d.s("utimes0(JJJ)V") { vm, a in
                var tv = [timeval(tv_sec: Int(a[1].long / 1_000_000), tv_usec: Int32(a[1].long % 1_000_000)),
                          timeval(tv_sec: Int(a[2].long / 1_000_000), tv_usec: Int32(a[2].long % 1_000_000))]
                if Darwin.utimes(try path(vm, a[0]), &tv) != 0 { throw try unixError(vm) }; return .void
            }
            d.s("futimes(IJJ)V") { _, _ in .void }
            d.s("readlink0(J)[B") { vm, a in
                var buf = [Int8](repeating: 0, count: Int(PATH_MAX))
                let n = Darwin.readlink(try path(vm, a[0]), &buf, buf.count)
                if n < 0 { throw try unixError(vm) }
                return try bytes(vm, buf[0..<n].map { UInt8(bitPattern: $0) })
            }
            d.s("realpath0(J)[B") { vm, a in
                guard let r = Darwin.realpath(try path(vm, a[0]), nil) else { throw try unixError(vm) }
                defer { Darwin.free(r) }
                return try bytes(vm, Array(String(cString: r).utf8))
            }
            d.s("opendir0(J)J") { vm, a in
                guard let p = Darwin.opendir(try path(vm, a[0])) else { throw try unixError(vm) }
                lock.lock(); defer { lock.unlock() }
                nextDir += 1; dirs[nextDir] = Dir(p); return .j(nextDir)
            }
            d.s("fdopendir(I)J") { vm, a in
                guard let p = Darwin.fdopendir(a[0].int) else { throw try unixError(vm) }
                lock.lock(); defer { lock.unlock() }
                nextDir += 1; dirs[nextDir] = Dir(p); return .j(nextDir)
            }
            d.s("closedir(J)V") { _, a in
                lock.lock(); let dir = dirs.removeValue(forKey: a[0].long); lock.unlock()
                if let dir { Darwin.closedir(dir.p) }
                return .void
            }
            d.s("readdir(J)[B") { vm, a in
                lock.lock(); let dir = dirs[a[0].long]; lock.unlock()
                guard let dir else { throw try unixError(vm, EBADF) }
                while let e = Darwin.readdir(dir.p) {
                    let name = withUnsafePointer(to: e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: 1024) { String(cString: $0) } }
                    if name == "." || name == ".." { continue }
                    return try bytes(vm, Array(name.utf8))
                }
                return .null
            }
            d.s("getpwuid(I)[B") { vm, _ in try bytes(vm, Array("u0_a100".utf8)) }
            d.s("getgrgid(I)[B") { vm, _ in try bytes(vm, Array("u0_a100".utf8)) }
            d.s("getpwnam0(J)I") { _, _ in .i(10100) }
            d.s("getgrnam0(J)I") { _, _ in .i(10100) }
            d.s("pathconf0(JI)J") { vm, a in .j(Int64(Darwin.pathconf(try path(vm, a[0]), a[1].int))) }
            d.s("fpathconf(II)J") { _, a in .j(Int64(Darwin.fpathconf(a[0].int, a[1].int))) }
            d.s("statvfs0(JLsun/nio/fs/UnixFileStoreAttributes;)V") { vm, a in
                var s = Darwin.statvfs()
                if statvfs(try path(vm, a[0]), &s) != 0 { throw try unixError(vm) }
                if let o = a[1].obj {
                    o.setLong("f_frsize", Int64(s.f_frsize)); o.setLong("f_blocks", Int64(s.f_blocks))
                    o.setLong("f_bfree", Int64(s.f_bfree)); o.setLong("f_bavail", Int64(s.f_bavail))
                }
                return .void
            }
            d.s("mknod0(JIJ)V") { vm, _ in throw try unixError(vm, EPERM) }
        }
    }
}
