import Foundation

/// libcore's POSIX layer (libcore.io.Linux, java.io.UnixFileSystem, android.system.OsConstants) on Darwin's own
/// POSIX calls. Files and directories are real ones in the app's sandbox; OsConstants carries Darwin's values, so
/// flags and errno numbers pass straight through.
enum Posix {
    static func natives() -> [String: NativeMethods.Impl] {
        var t: [String: NativeMethods.Impl] = [:]
        linux(&t)
        unixFileSystem(&t)
        t["Landroid/system/OsConstants;.initConstants()V"] = { vm, _ in
            let c = try vm.cls("Landroid/system/OsConstants;")
            for (name, f) in c.staticFields where f.type == "I" {
                if let v = constants[name] { c.staticPrims[f.slot] = Int64(v) }
            }
            return .void
        }
        t["Ljava/io/FileDescriptor;.isSocket(I)Z"] = { _, a in
            var st = stat()
            return .z(fstat(a[0].int, &st) == 0 && (st.st_mode & S_IFMT) == S_IFSOCK)
        }
        // java.io.FileInputStream's own natives (io_util_md.c handleAvailable / FileInputStream.skip0; ported from apk-browser-lab).
        // available0 on a regular file is size - offset; on a pipe, socket or tty it is FIONREAD.
        func streamFD(_ vm: VM, _ v: Value) throws -> Int32 {
            let n = v.obj?.ref("fd").map { $0.int("descriptor") } ?? -1
            if n < 0 { throw try ioException(vm, "Stream Closed") }
            return n
        }
        t["Ljava/io/FileInputStream;.initIDs()V"] = { _, _ in .void }
        t["Ljava/io/FileInputStream;.available0()I"] = { vm, a in
            let n = try streamFD(vm, a[0])
            var st = stat()
            if fstat(n, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                let pos = Darwin.lseek(n, 0, SEEK_CUR)
                if pos < 0 { throw try ioException(vm, String(cString: strerror(errno))) }
                return .i(Int32(clamping: max(0, st.st_size - pos)))
            }
            var avail: Int32 = 0
            if ioctl(n, 0x4004667F /* FIONREAD */, &avail) < 0 { return .i(0) }
            return .i(max(0, avail))
        }
        t["Ljava/io/FileInputStream;.skip0(J)J"] = { vm, a in
            let n = try streamFD(vm, a[0])
            let cur = Darwin.lseek(n, 0, SEEK_CUR)
            if cur < 0 {   // ESPIPE: not seekable, FileInputStream.skip falls back to reading
                throw try vm.javaException("Ljava/io/FileInputStream$UseManualSkipException;")
            }
            let end = Darwin.lseek(n, off_t(a[1].long), SEEK_CUR)
            if end < 0 { throw try ioException(vm, "Seek error") }
            return .j(Int64(end - cur))
        }
        t["Ljava/io/FileDescriptor;.sync()V"] = { vm, a in
            if fsync(a[0].obj!.int("descriptor")) != 0 { throw try ioException(vm, "sync failed") }
            return .void
        }
        return t
    }

    // MARK: helpers

    static func errnoException(_ vm: VM, _ function: String, _ err: Int32 = errno) throws -> JavaException {
        let c = try vm.cls("Landroid/system/ErrnoException;")
        let o = try vm.new(c)
        if let m = c.methods["<init>(Ljava/lang/String;I)V"] { _ = try vm.invoke(m, [.ref(o), .ref(vm.string(function)), .i(err)]) }
        return JavaException(obj: o)
    }
    static func ioException(_ vm: VM, _ msg: String) throws -> JavaException {
        try vm.javaException("Ljava/io/IOException;", msg)
    }
    static func fd(_ v: Value) -> Int32 { v.obj?.int("descriptor") ?? -1 }
    static func newFD(_ vm: VM, _ n: Int32) throws -> JObject {
        let o = try vm.new("Ljava/io/FileDescriptor;")
        try vm.callVirtual(o, "<init>", "()V")
        o.setInt("descriptor", n)
        return o
    }
    /// The file the running APK was read from: /data/app/<pkg>/base.apk (sourceDir) resolves to it.
    static var apkFile: String?
    static func path(_ vm: VM, _ v: Value) throws -> String {
        guard let s = vm.str(v) else { throw try vm.npe("path == null") }
        if let f = apkFile, s.hasPrefix("/data/app/"), s == "/data/app/\(vm.apk.packageName)/base.apk" { return f }
        if s == "/data/app/\(vm.apk.packageName)" || s == "/data/app" { return apkFile.map { ($0 as NSString).deletingLastPathComponent } ?? s }
        return s
    }
    static func filePath(_ vm: VM, _ v: Value) throws -> String {
        guard let f = v.obj else { throw try vm.npe("file == null") }
        return vm.str(try vm.callVirtual(f, "getPath", "()Ljava/lang/String;")) ?? ""
    }
    /// byte[] argument of read/write (direct ByteBuffers are not here yet).
    static func byteArray(_ vm: VM, _ v: Value) throws -> JArray {
        guard let o = v.obj else { throw try vm.npe("buffer == null") }
        guard let a = o as? JArray else { throw VMFailure.unimplemented("E/S com \(o.cls.javaName) (só byte[] por enquanto)") }
        return a
    }

    static func structStat(_ vm: VM, _ s: stat) throws -> JObject {
        let c = try vm.cls("Landroid/system/StructStat;")
        let o = try vm.new(c)
        let args: [Value] = [.ref(o), .j(Int64(s.st_dev)), .j(Int64(bitPattern: UInt64(s.st_ino))), .i(Int32(s.st_mode)),
                             .j(Int64(s.st_nlink)), .i(Int32(bitPattern: s.st_uid)), .i(Int32(bitPattern: s.st_gid)),
                             .j(Int64(s.st_rdev)), .j(s.st_size), .j(Int64(s.st_atimespec.tv_sec)),
                             .j(Int64(s.st_mtimespec.tv_sec)), .j(Int64(s.st_ctimespec.tv_sec)), .j(Int64(s.st_blksize)), .j(s.st_blocks)]
        guard let m = c.methods["<init>(JJIJIIJJJJJJJ)V"] else { throw VMFailure.unimplemented("StructStat.<init>") }
        _ = try vm.invoke(m, args)
        return o
    }
    static func structStatVfs(_ vm: VM, _ s: statvfs) throws -> JObject {
        let c = try vm.cls("Landroid/system/StructStatVfs;")
        let o = try vm.new(c)
        let args: [Value] = [.ref(o), .j(Int64(s.f_bsize)), .j(Int64(s.f_frsize)), .j(Int64(s.f_blocks)), .j(Int64(s.f_bfree)),
                             .j(Int64(s.f_bavail)), .j(Int64(s.f_files)), .j(Int64(s.f_ffree)), .j(Int64(s.f_favail)),
                             .j(Int64(s.f_fsid)), .j(Int64(s.f_flag)), .j(Int64(s.f_namemax))]
        guard let m = c.methods["<init>(JJJJJJJJJJJ)V"] else { throw VMFailure.unimplemented("StructStatVfs.<init>") }
        _ = try vm.invoke(m, args)
        return o
    }

    // MARK: libcore.io.Linux

    private static func linux(_ t: inout [String: NativeMethods.Impl]) {
        let L = "Llibcore/io/Linux;.", FD = "Ljava/io/FileDescriptor;", S = "Ljava/lang/String;"
        t[L + "open(\(S)II)\(FD)"] = { vm, a in
            let p = try path(vm, a[1])
            let n = Darwin.open(p, a[2].int, mode_t(truncatingIfNeeded: a[3].int))
            if n < 0 { throw try errnoException(vm, "open") }
            return .ref(try newFD(vm, n))
        }
        t[L + "close(\(FD))V"] = { vm, a in
            let n = fd(a[1])
            if n >= 0 { a[1].obj?.setInt("descriptor", -1); if Darwin.close(n) != 0 { throw try errnoException(vm, "close") } }
            return .void
        }
        t[L + "readBytes(\(FD)Ljava/lang/Object;II)I"] = { vm, a in
            let arr = try byteArray(vm, a[2]), off = Int(a[3].int), n = Int(a[4].int)
            var buf = [UInt8](repeating: 0, count: n)
            let r = Darwin.read(fd(a[1]), &buf, n)
            if r < 0 { throw try errnoException(vm, "read") }
            for i in 0..<r { arr.prims[off + i] = Int64(Int8(bitPattern: buf[i])) }
            return .i(Int32(r))
        }
        t[L + "preadBytes(\(FD)Ljava/lang/Object;IIJ)I"] = { vm, a in
            let arr = try byteArray(vm, a[2]), off = Int(a[3].int), n = Int(a[4].int)
            var buf = [UInt8](repeating: 0, count: n)
            let r = Darwin.pread(fd(a[1]), &buf, n, off_t(a[5].long))
            if r < 0 { throw try errnoException(vm, "pread") }
            for i in 0..<r { arr.prims[off + i] = Int64(Int8(bitPattern: buf[i])) }
            return .i(Int32(r))
        }
        t[L + "writeBytes(\(FD)Ljava/lang/Object;II)I"] = { vm, a in
            let arr = try byteArray(vm, a[2]), off = Int(a[3].int), n = Int(a[4].int)
            let buf = (off..<off + n).map { UInt8(truncatingIfNeeded: arr.prims[$0]) }
            let r = Darwin.write(fd(a[1]), buf, n)
            if r < 0 { throw try errnoException(vm, "write") }
            return .i(Int32(r))
        }
        t[L + "pwriteBytes(\(FD)Ljava/lang/Object;IIJ)I"] = { vm, a in
            let arr = try byteArray(vm, a[2]), off = Int(a[3].int), n = Int(a[4].int)
            let buf = (off..<off + n).map { UInt8(truncatingIfNeeded: arr.prims[$0]) }
            let r = Darwin.pwrite(fd(a[1]), buf, n, off_t(a[5].long))
            if r < 0 { throw try errnoException(vm, "pwrite") }
            return .i(Int32(r))
        }
        t[L + "lseek(\(FD)JI)J"] = { vm, a in
            let r = Darwin.lseek(fd(a[1]), off_t(a[2].long), a[3].int)
            if r < 0 { throw try errnoException(vm, "lseek") }
            return .j(Int64(r))
        }
        t[L + "fstat(\(FD))Landroid/system/StructStat;"] = { vm, a in
            var s = stat()
            if Darwin.fstat(fd(a[1]), &s) != 0 { throw try errnoException(vm, "fstat") }
            return .ref(try structStat(vm, s))
        }
        t[L + "stat(\(S))Landroid/system/StructStat;"] = { vm, a in
            var s = stat()
            if stat(try path(vm, a[1]), &s) != 0 { throw try errnoException(vm, "stat") }
            return .ref(try structStat(vm, s))
        }
        t[L + "lstat(\(S))Landroid/system/StructStat;"] = { vm, a in
            var s = stat()
            if Darwin.lstat(try path(vm, a[1]), &s) != 0 { throw try errnoException(vm, "lstat") }
            return .ref(try structStat(vm, s))
        }
        t[L + "statvfs(\(S))Landroid/system/StructStatVfs;"] = { vm, a in
            var s = statvfs()
            if statvfs(try path(vm, a[1]), &s) != 0 { throw try errnoException(vm, "statvfs") }
            return .ref(try structStatVfs(vm, s))
        }
        t[L + "fstatvfs(\(FD))Landroid/system/StructStatVfs;"] = { vm, a in
            var s = statvfs()
            if Darwin.fstatvfs(fd(a[1]), &s) != 0 { throw try errnoException(vm, "fstatvfs") }
            return .ref(try structStatVfs(vm, s))
        }
        t[L + "access(\(S)I)Z"] = { vm, a in
            if Darwin.access(try path(vm, a[1]), a[2].int) != 0 { throw try errnoException(vm, "access") }
            return .z(true)
        }
        t[L + "mkdir(\(S)I)V"] = { vm, a in
            if Darwin.mkdir(try path(vm, a[1]), mode_t(truncatingIfNeeded: a[2].int)) != 0 { throw try errnoException(vm, "mkdir") }
            return .void
        }
        t[L + "remove(\(S))V"] = { vm, a in
            if Darwin.remove(try path(vm, a[1])) != 0 { throw try errnoException(vm, "remove") }
            return .void
        }
        t[L + "unlink(\(S))V"] = { vm, a in
            if Darwin.unlink(try path(vm, a[1])) != 0 { throw try errnoException(vm, "unlink") }
            return .void
        }
        t[L + "rename(\(S)\(S))V"] = { vm, a in
            if Darwin.rename(try path(vm, a[1]), try path(vm, a[2])) != 0 { throw try errnoException(vm, "rename") }
            return .void
        }
        t[L + "chmod(\(S)I)V"] = { vm, a in
            if Darwin.chmod(try path(vm, a[1]), mode_t(truncatingIfNeeded: a[2].int)) != 0 { throw try errnoException(vm, "chmod") }
            return .void
        }
        t[L + "fchmod(\(FD)I)V"] = { vm, a in
            if Darwin.fchmod(fd(a[1]), mode_t(truncatingIfNeeded: a[2].int)) != 0 { throw try errnoException(vm, "fchmod") }
            return .void
        }
        for name in ["fsync", "fdatasync"] {
            t[L + "\(name)(\(FD))V"] = { vm, a in
                if Darwin.fsync(fd(a[1])) != 0 { throw try errnoException(vm, name) }
                return .void
            }
        }
        t[L + "ftruncate(\(FD)J)V"] = { vm, a in
            if Darwin.ftruncate(fd(a[1]), off_t(a[2].long)) != 0 { throw try errnoException(vm, "ftruncate") }
            return .void
        }
        t[L + "readlink(\(S))\(S)"] = { vm, a in
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            let n = Darwin.readlink(try path(vm, a[1]), &buf, Int(PATH_MAX))
            if n < 0 { throw try errnoException(vm, "readlink") }
            return vm.jstr(String(decoding: buf[0..<n].map { UInt8(bitPattern: $0) }, as: UTF8.self))
        }
        t[L + "realpath(\(S))\(S)"] = { vm, a in
            guard let r = Darwin.realpath(try path(vm, a[1]), nil) else { throw try errnoException(vm, "realpath") }
            defer { free(r) }
            return vm.jstr(String(cString: r))
        }
        t[L + "symlink(\(S)\(S))V"] = { vm, a in
            if Darwin.symlink(try path(vm, a[1]), try path(vm, a[2])) != 0 { throw try errnoException(vm, "symlink") }
            return .void
        }
        t[L + "link(\(S)\(S))V"] = { vm, a in
            if Darwin.link(try path(vm, a[1]), try path(vm, a[2])) != 0 { throw try errnoException(vm, "link") }
            return .void
        }
        t[L + "isatty(\(FD))Z"] = { _, a in .z(Darwin.isatty(fd(a[1])) == 1) }
        t[L + "umaskImpl(I)I"] = { _, a in .i(Int32(Darwin.umask(mode_t(truncatingIfNeeded: a[1].int)))) }
        t[L + "fcntlVoid(\(FD)I)I"] = { vm, a in
            let r = Darwin.fcntl(fd(a[1]), a[2].int)
            if r < 0 { throw try errnoException(vm, "fcntl") }
            return .i(r)
        }
        t[L + "fcntlInt(\(FD)II)I"] = { vm, a in
            let r = Darwin.fcntl(fd(a[1]), a[2].int, a[3].int)
            if r < 0 { throw try errnoException(vm, "fcntl") }
            return .i(r)
        }
        t[L + "dup(\(FD))\(FD)"] = { vm, a in
            let r = Darwin.dup(fd(a[1]))
            if r < 0 { throw try errnoException(vm, "dup") }
            return .ref(try newFD(vm, r))
        }
        t[L + "getpid()I"] = { _, _ in .i(getpid()) }
        t[L + "getppid()I"] = { _, _ in .i(getppid()) }
        t[L + "gettid()I"] = { vm, _ in .i(Int32(truncatingIfNeeded: vm.threads.current.id)) }
        for n in ["getuid", "geteuid", "getgid", "getegid"] { t[L + "\(n)()I"] = { _, _ in .i(10_000) } }
        t[L + "getenv(\(S))\(S)"] = { _, _ in .null }
        t[L + "sysconf(I)J"] = { _, a in .j(Int64(Darwin.sysconf(a[1].int))) }
        t[L + "strerror(I)\(S)"] = { vm, a in vm.jstr(String(cString: Darwin.strerror(a[1].int))) }
        t[L + "uname()Landroid/system/StructUtsname;"] = { vm, _ in
            let c = try vm.cls("Landroid/system/StructUtsname;")
            let o = try vm.new(c)
            guard let m = c.methods["<init>(\(S)\(S)\(S)\(S)\(S))V"] else { throw VMFailure.unimplemented("StructUtsname.<init>") }
            _ = try vm.invoke(m, [.ref(o), vm.jstr("Linux"), vm.jstr("localhost"), vm.jstr("6.1.0-android14"), vm.jstr("#1 SMP PREEMPT"), vm.jstr("aarch64")])
            return .ref(o)
        }
        t[L + "android_fdsan_exchange_owner_tag(\(FD)JJ)V"] = { _, _ in .void }
        t[L + "android_fdsan_get_owner_tag(\(FD))J"] = { _, _ in .j(0) }
        t[L + "android_fdsan_get_tag_type(J)\(S)"] = { vm, _ in vm.jstr("unowned") }
        t[L + "android_fdsan_get_tag_value(J)J"] = { _, _ in .j(0) }
    }

    // MARK: java.io.UnixFileSystem

    private static func unixFileSystem(_ t: inout [String: NativeMethods.Impl]) {
        let U = "Ljava/io/UnixFileSystem;.", F = "Ljava/io/File;", S = "Ljava/lang/String;"
        t[U + "initIDs()V"] = { _, _ in .void }
        t[U + "getBooleanAttributes0(\(S))I"] = { vm, a in
            var s = stat()
            guard stat(try path(vm, a[1]), &s) == 0 else { return .i(0) }
            let type = s.st_mode & S_IFMT
            return .i(0x01 | (type == S_IFREG ? 0x02 : 0) | (type == S_IFDIR ? 0x04 : 0))
        }
        t[U + "canonicalize0(\(S))\(S)"] = { vm, a in
            let p = try path(vm, a[1])
            if let r = Darwin.realpath(p, nil) { defer { free(r) }; return vm.jstr(String(cString: r)) }
            return vm.jstr((p as NSString).standardizingPath)
        }
        t[U + "createFileExclusively0(\(S))Z"] = { vm, a in
            let n = Darwin.open(try path(vm, a[1]), O_RDWR | O_CREAT | O_EXCL, 0o666)
            if n < 0 {
                if errno == EEXIST { return .z(false) }
                throw try ioException(vm, String(cString: strerror(errno)))
            }
            Darwin.close(n)
            return .z(true)
        }
        t[U + "createDirectory0(\(F))Z"] = { vm, a in .z(Darwin.mkdir(try filePath(vm, a[1]), 0o777) == 0) }
        t[U + "list0(\(F))[Ljava/lang/String;"] = { vm, a in
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: try filePath(vm, a[1])) else { return .null }
            let arr = try vm.newArray("[Ljava/lang/String;", names.count)
            for (i, n) in names.enumerated() { arr.refs[i] = vm.string(n) }
            return .ref(arr)
        }
        t[U + "getLastModifiedTime0(\(F))J"] = { vm, a in
            var s = stat()
            guard stat(try filePath(vm, a[1]), &s) == 0 else { return .j(0) }
            return .j(Int64(s.st_mtimespec.tv_sec) * 1000 + Int64(s.st_mtimespec.tv_nsec) / 1_000_000)
        }
        t[U + "setLastModifiedTime0(\(F)J)Z"] = { vm, a in
            let ms = a[2].long
            var times = [timeval(tv_sec: Int(ms / 1000), tv_usec: Int32((ms % 1000) * 1000)),
                         timeval(tv_sec: Int(ms / 1000), tv_usec: Int32((ms % 1000) * 1000))]
            return .z(Darwin.utimes(try filePath(vm, a[1]), &times) == 0)
        }
        t[U + "getSpace0(\(F)I)J"] = { vm, a in
            var s = statvfs()
            guard statvfs(try filePath(vm, a[1]), &s) == 0 else { return .j(0) }
            let unit = Int64(s.f_frsize)
            switch a[2].int {
            case 0: return .j(Int64(s.f_blocks) * unit)
            case 1: return .j(Int64(s.f_bfree) * unit)
            default: return .j(Int64(s.f_bavail) * unit)
            }
        }
        t[U + "setPermission0(\(F)IZZ)Z"] = { vm, a in
            let p = try filePath(vm, a[1])
            var s = stat()
            guard stat(p, &s) == 0 else { return .z(false) }
            // ACCESS_READ 4, ACCESS_WRITE 2, ACCESS_EXECUTE 1 -> owner bits, and group/other unless ownerOnly
            let bits = mode_t(a[2].int & 7)
            let mask: mode_t = a[4].bool ? bits << 6 : (bits << 6) | (bits << 3) | bits
            let mode = a[3].bool ? s.st_mode | mask : s.st_mode & ~mask
            return .z(Darwin.chmod(p, mode & 0o7777) == 0)
        }
        t[U + "setReadOnly0(\(F))Z"] = { vm, a in
            let p = try filePath(vm, a[1])
            var s = stat()
            guard stat(p, &s) == 0 else { return .z(false) }
            return .z(Darwin.chmod(p, s.st_mode & 0o7555) == 0)
        }
    }

    // MARK: Darwin values for android.system.OsConstants (generated from the framework's field names)

    static let constants: [String: Int64] = [
        "AF_INET": 2,
        "AF_INET6": 30,
        "AF_UNIX": 1,
        "AF_UNSPEC": 0,
        "AF_VSOCK": 40,
        "AI_ADDRCONFIG": 1024,
        "AI_ALL": 256,
        "AI_CANONNAME": 2,
        "AI_NUMERICHOST": 4,
        "AI_NUMERICSERV": 4096,
        "AI_PASSIVE": 1,
        "AI_V4MAPPED": 2048,
        "E2BIG": 7,
        "EACCES": 13,
        "EADDRINUSE": 48,
        "EADDRNOTAVAIL": 49,
        "EAFNOSUPPORT": 47,
        "EAGAIN": 35,
        "EAI_AGAIN": 2,
        "EAI_BADFLAGS": 3,
        "EAI_FAIL": 4,
        "EAI_FAMILY": 5,
        "EAI_MEMORY": 6,
        "EAI_NODATA": 7,
        "EAI_NONAME": 8,
        "EAI_OVERFLOW": 14,
        "EAI_SERVICE": 9,
        "EAI_SOCKTYPE": 10,
        "EAI_SYSTEM": 11,
        "EALREADY": 37,
        "EBADF": 9,
        "EBADMSG": 94,
        "EBUSY": 16,
        "ECANCELED": 89,
        "ECHILD": 10,
        "ECONNABORTED": 53,
        "ECONNREFUSED": 61,
        "ECONNRESET": 54,
        "EDEADLK": 11,
        "EDESTADDRREQ": 39,
        "EDOM": 33,
        "EDQUOT": 69,
        "EEXIST": 17,
        "EFAULT": 14,
        "EFBIG": 27,
        "EHOSTUNREACH": 65,
        "EIDRM": 90,
        "EILSEQ": 92,
        "EINPROGRESS": 36,
        "EINTR": 4,
        "EINVAL": 22,
        "EIO": 5,
        "EISCONN": 56,
        "EISDIR": 21,
        "ELOOP": 62,
        "EMFILE": 24,
        "EMLINK": 31,
        "EMSGSIZE": 40,
        "EMULTIHOP": 95,
        "ENAMETOOLONG": 63,
        "ENETDOWN": 50,
        "ENETRESET": 52,
        "ENETUNREACH": 51,
        "ENFILE": 23,
        "ENOBUFS": 55,
        "ENODATA": 96,
        "ENODEV": 19,
        "ENOENT": 2,
        "ENOEXEC": 8,
        "ENOLCK": 77,
        "ENOLINK": 97,
        "ENOMEM": 12,
        "ENOMSG": 91,
        "ENOPROTOOPT": 42,
        "ENOSPC": 28,
        "ENOSR": 98,
        "ENOSTR": 99,
        "ENOSYS": 78,
        "ENOTCONN": 57,
        "ENOTDIR": 20,
        "ENOTEMPTY": 66,
        "ENOTSOCK": 38,
        "ENOTSUP": 45,
        "ENOTTY": 25,
        "ENXIO": 6,
        "EOPNOTSUPP": 102,
        "EOVERFLOW": 84,
        "EPERM": 1,
        "EPIPE": 32,
        "EPROTO": 100,
        "EPROTONOSUPPORT": 43,
        "EPROTOTYPE": 41,
        "ERANGE": 34,
        "EROFS": 30,
        "ESPIPE": 29,
        "ESRCH": 3,
        "ESTALE": 70,
        "ETIME": 101,
        "ETIMEDOUT": 60,
        "ETXTBSY": 26,
        "EUSERS": 68,
        "EXDEV": 18,
        "FD_CLOEXEC": 1,
        "FIONREAD": 1074030207,
        "F_DUPFD": 0,
        "F_DUPFD_CLOEXEC": 67,
        "F_GETFD": 1,
        "F_GETFL": 3,
        "F_GETLK": 7,
        "F_GETOWN": 5,
        "F_OK": 0,
        "F_RDLCK": 1,
        "F_SETFD": 2,
        "F_SETFL": 4,
        "F_SETLK": 8,
        "F_SETLKW": 9,
        "F_SETOWN": 6,
        "F_UNLCK": 2,
        "F_WRLCK": 3,
        "IFF_ALLMULTI": 512,
        "IFF_BROADCAST": 2,
        "IFF_DEBUG": 4,
        "IFF_LOOPBACK": 8,
        "IFF_MULTICAST": 32768,
        "IFF_NOARP": 128,
        "IFF_NOTRAILERS": 32,
        "IFF_POINTOPOINT": 16,
        "IFF_PROMISC": 256,
        "IFF_RUNNING": 64,
        "IFF_UP": 1,
        "IPPROTO_ICMP": 1,
        "IPPROTO_ICMPV6": 58,
        "IPPROTO_IP": 0,
        "IPPROTO_IPV6": 41,
        "IPPROTO_RAW": 255,
        "IPPROTO_TCP": 6,
        "IPPROTO_UDP": 17,
        "IPV6_CHECKSUM": 26,
        "IPV6_MULTICAST_HOPS": 10,
        "IPV6_MULTICAST_IF": 9,
        "IPV6_MULTICAST_LOOP": 11,
        "IPV6_RECVTCLASS": 35,
        "IPV6_TCLASS": 36,
        "IPV6_UNICAST_HOPS": 4,
        "IPV6_V6ONLY": 27,
        "IP_MULTICAST_IF": 9,
        "IP_MULTICAST_LOOP": 11,
        "IP_MULTICAST_TTL": 10,
        "IP_RECVTOS": 27,
        "IP_TOS": 3,
        "IP_TTL": 4,
        "MAP_ANONYMOUS": 4096,
        "MAP_FIXED": 16,
        "MAP_PRIVATE": 2,
        "MAP_SHARED": 1,
        "MCAST_BLOCK_SOURCE": 84,
        "MCAST_JOIN_GROUP": 80,
        "MCAST_JOIN_SOURCE_GROUP": 82,
        "MCAST_LEAVE_GROUP": 81,
        "MCAST_LEAVE_SOURCE_GROUP": 83,
        "MCAST_UNBLOCK_SOURCE": 85,
        "MCL_CURRENT": 1,
        "MCL_FUTURE": 2,
        "MSG_CTRUNC": 32,
        "MSG_DONTROUTE": 4,
        "MSG_EOR": 8,
        "MSG_OOB": 1,
        "MSG_PEEK": 2,
        "MSG_TRUNC": 16,
        "MSG_WAITALL": 64,
        "MS_ASYNC": 1,
        "MS_INVALIDATE": 2,
        "MS_SYNC": 16,
        "NI_DGRAM": 16,
        "NI_NAMEREQD": 4,
        "NI_NOFQDN": 1,
        "NI_NUMERICHOST": 2,
        "NI_NUMERICSERV": 8,
        "O_ACCMODE": 3,
        "O_APPEND": 8,
        "O_CLOEXEC": 16777216,
        "O_CREAT": 512,
        "O_DSYNC": 4194304,
        "O_EXCL": 2048,
        "O_NOCTTY": 131072,
        "O_NOFOLLOW": 256,
        "O_NONBLOCK": 4,
        "O_RDONLY": 0,
        "O_RDWR": 2,
        "O_SYNC": 128,
        "O_TRUNC": 1024,
        "O_WRONLY": 1,
        "POLLERR": 8,
        "POLLHUP": 16,
        "POLLIN": 1,
        "POLLNVAL": 32,
        "POLLOUT": 4,
        "POLLPRI": 2,
        "POLLRDBAND": 128,
        "POLLRDNORM": 64,
        "POLLWRBAND": 256,
        "POLLWRNORM": 4,
        "PROT_EXEC": 4,
        "PROT_NONE": 0,
        "PROT_READ": 1,
        "PROT_WRITE": 2,
        "RLIMIT_NOFILE": 8,
        "R_OK": 4,
        "SEEK_CUR": 1,
        "SEEK_END": 2,
        "SEEK_SET": 0,
        "SHUT_RD": 0,
        "SHUT_RDWR": 2,
        "SHUT_WR": 1,
        "SIGABRT": 6,
        "SIGALRM": 14,
        "SIGBUS": 10,
        "SIGCHLD": 20,
        "SIGCONT": 19,
        "SIGFPE": 8,
        "SIGHUP": 1,
        "SIGILL": 4,
        "SIGINT": 2,
        "SIGIO": 23,
        "SIGKILL": 9,
        "SIGPIPE": 13,
        "SIGPROF": 27,
        "SIGQUIT": 3,
        "SIGSEGV": 11,
        "SIGSTOP": 17,
        "SIGSYS": 12,
        "SIGTERM": 15,
        "SIGTRAP": 5,
        "SIGTSTP": 18,
        "SIGTTIN": 21,
        "SIGTTOU": 22,
        "SIGURG": 16,
        "SIGUSR1": 30,
        "SIGUSR2": 31,
        "SIGVTALRM": 26,
        "SIGWINCH": 28,
        "SIGXCPU": 24,
        "SIGXFSZ": 25,
        "SIOCGIFADDR": 3223349537,
        "SIOCGIFBRDADDR": 3223349539,
        "SIOCGIFDSTADDR": 3223349538,
        "SIOCGIFNETMASK": 3223349541,
        "SOCK_DGRAM": 2,
        "SOCK_RAW": 3,
        "SOCK_SEQPACKET": 5,
        "SOCK_STREAM": 1,
        "SOL_SOCKET": 65535,
        "SO_BINDTODEVICE": 4404,
        "SO_BROADCAST": 32,
        "SO_DEBUG": 1,
        "SO_DONTROUTE": 16,
        "SO_ERROR": 4103,
        "SO_KEEPALIVE": 8,
        "SO_LINGER": 128,
        "SO_OOBINLINE": 256,
        "SO_RCVBUF": 4098,
        "SO_RCVLOWAT": 4100,
        "SO_RCVTIMEO": 4102,
        "SO_REUSEADDR": 4,
        "SO_SNDBUF": 4097,
        "SO_SNDLOWAT": 4099,
        "SO_SNDTIMEO": 4101,
        "SO_TYPE": 4104,
        "STDERR_FILENO": 2,
        "STDIN_FILENO": 0,
        "STDOUT_FILENO": 1,
        "ST_NOSUID": 2,
        "ST_RDONLY": 1,
        "S_IFBLK": 24576,
        "S_IFCHR": 8192,
        "S_IFDIR": 16384,
        "S_IFIFO": 4096,
        "S_IFLNK": 40960,
        "S_IFMT": 61440,
        "S_IFREG": 32768,
        "S_IFSOCK": 49152,
        "S_IRGRP": 32,
        "S_IROTH": 4,
        "S_IRUSR": 256,
        "S_IRWXG": 56,
        "S_IRWXO": 7,
        "S_IRWXU": 448,
        "S_ISGID": 1024,
        "S_ISUID": 2048,
        "S_ISVTX": 512,
        "S_IWGRP": 16,
        "S_IWOTH": 2,
        "S_IWUSR": 128,
        "S_IXGRP": 8,
        "S_IXOTH": 1,
        "S_IXUSR": 64,
        "TCP_NODELAY": 1,
        "TIOCOUTQ": 1074033779,
        "WCONTINUED": 16,
        "WEXITED": 4,
        "WNOHANG": 1,
        "WNOWAIT": 32,
        "WSTOPPED": 8,
        "WUNTRACED": 2,
        "W_OK": 2,
        "XATTR_CREATE": 2,
        "XATTR_REPLACE": 4,
        "X_OK": 1,
        "_SC_2_CHAR_TERM": 20,
        "_SC_2_C_BIND": 18,
        "_SC_2_C_DEV": 19,
        "_SC_2_FORT_DEV": 21,
        "_SC_2_FORT_RUN": 22,
        "_SC_2_LOCALEDEF": 23,
        "_SC_2_SW_DEV": 24,
        "_SC_2_UPE": 25,
        "_SC_2_VERSION": 17,
        "_SC_AIO_LISTIO_MAX": 42,
        "_SC_AIO_MAX": 43,
        "_SC_AIO_PRIO_DELTA_MAX": 44,
        "_SC_ARG_MAX": 1,
        "_SC_ASYNCHRONOUS_IO": 28,
        "_SC_ATEXIT_MAX": 107,
        "_SC_BC_BASE_MAX": 9,
        "_SC_BC_DIM_MAX": 10,
        "_SC_BC_SCALE_MAX": 11,
        "_SC_BC_STRING_MAX": 12,
        "_SC_CHILD_MAX": 2,
        "_SC_CLK_TCK": 3,
        "_SC_COLL_WEIGHTS_MAX": 13,
        "_SC_DELAYTIMER_MAX": 45,
        "_SC_EXPR_NEST_MAX": 14,
        "_SC_FSYNC": 38,
        "_SC_GETGR_R_SIZE_MAX": 70,
        "_SC_GETPW_R_SIZE_MAX": 71,
        "_SC_IOV_MAX": 56,
        "_SC_JOB_CONTROL": 6,
        "_SC_LINE_MAX": 15,
        "_SC_LOGIN_NAME_MAX": 73,
        "_SC_MAPPED_FILES": 47,
        "_SC_MEMLOCK": 30,
        "_SC_MEMLOCK_RANGE": 31,
        "_SC_MEMORY_PROTECTION": 32,
        "_SC_MESSAGE_PASSING": 33,
        "_SC_MQ_OPEN_MAX": 46,
        "_SC_MQ_PRIO_MAX": 75,
        "_SC_NGROUPS_MAX": 4,
        "_SC_NPROCESSORS_CONF": 57,
        "_SC_NPROCESSORS_ONLN": 58,
        "_SC_OPEN_MAX": 5,
        "_SC_PAGESIZE": 29,
        "_SC_PAGE_SIZE": 29,
        "_SC_PASS_MAX": 131,
        "_SC_PHYS_PAGES": 200,
        "_SC_PRIORITIZED_IO": 34,
        "_SC_PRIORITY_SCHEDULING": 35,
        "_SC_REALTIME_SIGNALS": 36,
        "_SC_RE_DUP_MAX": 16,
        "_SC_RTSIG_MAX": 48,
        "_SC_SAVED_IDS": 7,
        "_SC_SEMAPHORES": 37,
        "_SC_SEM_NSEMS_MAX": 49,
        "_SC_SEM_VALUE_MAX": 50,
        "_SC_SHARED_MEMORY_OBJECTS": 39,
        "_SC_SIGQUEUE_MAX": 51,
        "_SC_STREAM_MAX": 26,
        "_SC_SYNCHRONIZED_IO": 40,
        "_SC_THREADS": 96,
        "_SC_THREAD_ATTR_STACKADDR": 82,
        "_SC_THREAD_ATTR_STACKSIZE": 83,
        "_SC_THREAD_DESTRUCTOR_ITERATIONS": 85,
        "_SC_THREAD_KEYS_MAX": 86,
        "_SC_THREAD_PRIORITY_SCHEDULING": 89,
        "_SC_THREAD_PRIO_INHERIT": 87,
        "_SC_THREAD_PRIO_PROTECT": 88,
        "_SC_THREAD_SAFE_FUNCTIONS": 91,
        "_SC_THREAD_STACK_MIN": 93,
        "_SC_THREAD_THREADS_MAX": 94,
        "_SC_TIMERS": 41,
        "_SC_TIMER_MAX": 52,
        "_SC_TTY_NAME_MAX": 101,
        "_SC_TZNAME_MAX": 27,
        "_SC_VERSION": 8,
        "_SC_XBS5_ILP32_OFF32": 122,
        "_SC_XBS5_ILP32_OFFBIG": 123,
        "_SC_XBS5_LP64_OFF64": 124,
        "_SC_XBS5_LPBIG_OFFBIG": 125,
        "_SC_XOPEN_CRYPT": 108,
        "_SC_XOPEN_ENH_I18N": 109,
        "_SC_XOPEN_LEGACY": 110,
        "_SC_XOPEN_REALTIME": 111,
        "_SC_XOPEN_REALTIME_THREADS": 112,
        "_SC_XOPEN_SHM": 113,
        "_SC_XOPEN_UNIX": 115,
        "_SC_XOPEN_VERSION": 116,
        "_SC_XOPEN_XCU_VERSION": 121,
    ]
}
