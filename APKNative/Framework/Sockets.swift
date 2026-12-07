import Foundation

/// TCP/UDP sockets under java.net.Socket / ServerSocket / DatagramSocket: libcore.io.Linux's socket calls and the
/// OpenJDK socket stream natives on Darwin's BSD sockets. OsConstants carries Darwin's values (Posix.swift), so
/// families, options and errno numbers pass straight through. Every call that can block releases the VM lock.
enum Sockets {
    static func natives() -> [String: NativeMethods.Impl] {
        var t: [String: NativeMethods.Impl] = [:]
        let L = "Llibcore/io/Linux;.", FD = "Ljava/io/FileDescriptor;", IA = "Ljava/net/InetAddress;", SA = "Ljava/net/SocketAddress;"
        let ISA = "Ljava/net/InetSocketAddress;"
        let fd = Posix.fd, fail = Posix.errnoException

        t[L + "socket(III)\(FD)"] = { vm, a in
            let n = Darwin.socket(a[1].int, a[2].int, a[3].int)
            if n < 0 { throw try fail(vm, "socket", errno) }
            var one: Int32 = 1
            setsockopt(n, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            return .ref(try Posix.newFD(vm, n))
        }
        t[L + "socketpair(III\(FD)\(FD))V"] = { vm, a in
            var sv: [Int32] = [0, 0]
            if Darwin.socketpair(a[1].int, a[2].int, a[3].int, &sv) != 0 { throw try fail(vm, "socketpair", errno) }
            a[4].obj?.setInt("descriptor", sv[0]); a[5].obj?.setInt("descriptor", sv[1])
            return .void
        }
        t[L + "connect(\(FD)\(IA)I)V"] = { vm, a in try connect(vm, fd(a[1]), a[2].obj, a[3].int); return .void }
        t[L + "connect(\(FD)\(SA))V"] = { vm, a in
            let (addr, port) = try inetSocket(vm, a[2].obj)
            try connect(vm, fd(a[1]), addr, port); return .void
        }
        t[L + "bind(\(FD)\(IA)I)V"] = { vm, a in try bind(vm, fd(a[1]), a[2].obj, a[3].int); return .void }
        t[L + "bind(\(FD)\(SA))V"] = { vm, a in
            let (addr, port) = try inetSocket(vm, a[2].obj)
            try bind(vm, fd(a[1]), addr, port); return .void
        }
        t[L + "listen(\(FD)I)V"] = { vm, a in
            if Darwin.listen(fd(a[1]), a[2].int) != 0 { throw try fail(vm, "listen", errno) }
            return .void
        }
        t[L + "accept(\(FD)\(SA))\(FD)"] = { vm, a in
            var ss = sockaddr_storage(), len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            var n: Int32 = -1, err: Int32 = 0
            let s = fd(a[1])
            Net.unlocked(vm) {
                repeat { n = withUnsafeMutablePointer(to: &ss) { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { Darwin.accept(s, $0, &len) } }; err = errno }
                while n < 0 && err == EINTR
            }
            if n < 0 { throw try fail(vm, "accept", err) }
            var one: Int32 = 1
            setsockopt(n, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            if let peer = a[2].obj, let (addr, port) = try? fromSockaddr(vm, &ss) {
                try fillInetSocketAddress(vm, peer, addr, port)
            }
            return .ref(try Posix.newFD(vm, n))
        }
        t[L + "getsockname(\(FD))\(SA)"] = { vm, a in
            var ss = sockaddr_storage(), len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let r = withUnsafeMutablePointer(to: &ss) { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { Darwin.getsockname(fd(a[1]), $0, &len) } }
            if r != 0 { throw try fail(vm, "getsockname", errno) }
            return .ref(try socketAddress(vm, &ss))
        }
        t[L + "getpeername(\(FD))\(SA)"] = { vm, a in
            var ss = sockaddr_storage(), len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let r = withUnsafeMutablePointer(to: &ss) { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { Darwin.getpeername(fd(a[1]), $0, &len) } }
            if r != 0 { throw try fail(vm, "getpeername", errno) }
            return .ref(try socketAddress(vm, &ss))
        }
        t[L + "shutdown(\(FD)I)V"] = { vm, a in
            if Darwin.shutdown(fd(a[1]), a[2].int) != 0, errno != ENOTCONN { throw try fail(vm, "shutdown", errno) }
            return .void
        }

        // options
        t[L + "getsockoptInt(\(FD)II)I"] = { vm, a in
            var v: Int32 = 0, len = socklen_t(MemoryLayout<Int32>.size)
            if getsockopt(fd(a[1]), a[2].int, a[3].int, &v, &len) != 0 { throw try fail(vm, "getsockopt", errno) }
            return .i(v)
        }
        t[L + "setsockoptInt(\(FD)III)V"] = { vm, a in
            var v = a[4].int
            if setsockopt(fd(a[1]), a[2].int, a[3].int, &v, socklen_t(MemoryLayout<Int32>.size)) != 0 {
                // options Darwin lacks (Linux-only numbers end up here) are not worth failing a socket for
                if errno == ENOPROTOOPT || errno == EINVAL { return .void }
                throw try fail(vm, "setsockopt", errno)
            }
            return .void
        }
        t[L + "getsockoptByte(\(FD)II)I"] = { vm, a in
            var v: UInt8 = 0, len = socklen_t(1)
            if getsockopt(fd(a[1]), a[2].int, a[3].int, &v, &len) != 0 { throw try fail(vm, "getsockopt", errno) }
            return .i(Int32(v))
        }
        t[L + "setsockoptByte(\(FD)III)V"] = { vm, a in
            var v = UInt8(truncatingIfNeeded: a[4].int)
            if setsockopt(fd(a[1]), a[2].int, a[3].int, &v, 1) != 0 { throw try fail(vm, "setsockopt", errno) }
            return .void
        }
        t[L + "getsockoptTimeval(\(FD)II)Landroid/system/StructTimeval;"] = { vm, a in
            var tv = timeval(), len = socklen_t(MemoryLayout<timeval>.size)
            if getsockopt(fd(a[1]), a[2].int, a[3].int, &tv, &len) != 0 { throw try fail(vm, "getsockopt", errno) }
            let c = try vm.cls("Landroid/system/StructTimeval;")
            return try vm.callStatic(c, "fromMillis", "(J)Landroid/system/StructTimeval;", [.j(Int64(tv.tv_sec) * 1000 + Int64(tv.tv_usec) / 1000)])
        }
        t[L + "setsockoptTimeval(\(FD)IILandroid/system/StructTimeval;)V"] = { vm, a in
            guard let o = a[4].obj else { throw try vm.npe("timeval") }
            var tv = timeval(tv_sec: Int(long(o, "tv_sec")), tv_usec: Int32(long(o, "tv_usec")))
            if setsockopt(fd(a[1]), a[2].int, a[3].int, &tv, socklen_t(MemoryLayout<timeval>.size)) != 0 { throw try fail(vm, "setsockopt", errno) }
            return .void
        }
        t[L + "getsockoptLinger(\(FD)II)Landroid/system/StructLinger;"] = { vm, a in
            var l = linger(), len = socklen_t(MemoryLayout<linger>.size)
            if getsockopt(fd(a[1]), a[2].int, a[3].int, &l, &len) != 0 { throw try fail(vm, "getsockopt", errno) }
            let c = try vm.cls("Landroid/system/StructLinger;"), o = try vm.new(c)
            if let m = c.methods["<init>(II)V"] { _ = try vm.invoke(m, [.ref(o), .i(l.l_onoff), .i(l.l_linger)]) }
            return .ref(o)
        }
        t[L + "setsockoptLinger(\(FD)IILandroid/system/StructLinger;)V"] = { vm, a in
            guard let o = a[4].obj else { throw try vm.npe("linger") }
            var l = linger(l_onoff: o.int("l_onoff"), l_linger: o.int("l_linger"))
            if setsockopt(fd(a[1]), a[2].int, a[3].int, &l, socklen_t(MemoryLayout<linger>.size)) != 0 { throw try fail(vm, "setsockopt", errno) }
            return .void
        }
        t[L + "ioctlInt(\(FD)I)I"] = { vm, a in
            var v: Int32 = 0
            if Darwin.ioctl(fd(a[1]), UInt(UInt32(bitPattern: a[2].int)), &v) != 0 { throw try fail(vm, "ioctl", errno) }
            return .i(v)
        }

        // poll / data
        t[L + "poll([Landroid/system/StructPollfd;I)I"] = { vm, a in
            guard let arr = a[1].obj as? JArray else { throw try vm.npe("fds") }
            var fds = arr.refs.map { o -> pollfd in
                pollfd(fd: o?.ref("fd")?.int("descriptor") ?? -1, events: Int16(truncatingIfNeeded: o?.int("events") ?? 0), revents: 0)
            }
            let timeout = a[2].int
            var r: Int32 = 0, err: Int32 = 0
            Net.unlocked(vm) { r = Darwin.poll(&fds, nfds_t(fds.count), timeout); err = errno }
            if r < 0 { throw try fail(vm, "poll", err) }
            for (i, o) in arr.refs.enumerated() { o?.setInt("revents", Int32(fds[i].revents)) }
            return .i(r)
        }
        t[L + "recvfromBytes(\(FD)Ljava/lang/Object;III\(ISA))I"] = { vm, a in
            let arr = try Posix.byteArray(vm, a[2]), off = Int(a[3].int), n = Int(a[4].int), flags = a[5].int
            let s = fd(a[1])
            var buf = [UInt8](repeating: 0, count: max(n, 1))
            var ss = sockaddr_storage(), len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            var r = 0, err: Int32 = 0
            Net.unlocked(vm) {
                repeat {
                    r = withUnsafeMutablePointer(to: &ss) { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { Darwin.recvfrom(s, &buf, n, flags, $0, &len) } }
                    err = errno
                } while r < 0 && err == EINTR
            }
            if r < 0 { throw try fail(vm, "recvfrom", err) }
            for i in 0..<r { arr.prims[off + i] = Int64(Int8(bitPattern: buf[i])) }
            if let src = a[6].obj, len > 0, let (addr, port) = try? fromSockaddr(vm, &ss) { try fillInetSocketAddress(vm, src, addr, port) }
            return .i(Int32(r))
        }
        t[L + "sendtoBytes(\(FD)Ljava/lang/Object;III\(IA)I)I"] = { vm, a in
            try send(vm, fd(a[1]), a[2], a[3].int, a[4].int, a[5].int, a[6].obj, a[7].int)
        }
        t[L + "sendtoBytes(\(FD)Ljava/lang/Object;III\(SA))I"] = { vm, a in
            if a[6].obj == nil { return try send(vm, fd(a[1]), a[2], a[3].int, a[4].int, a[5].int, nil, 0) }
            let (addr, port) = try inetSocket(vm, a[6].obj)
            return try send(vm, fd(a[1]), a[2], a[3].int, a[4].int, a[5].int, addr, port)
        }

        // OpenJDK's socket streams (java.net.SocketInputStream / SocketOutputStream)
        t["Ljava/net/SocketInputStream;.socketRead0(\(FD)[BIII)I"] = { vm, a in
            let s = fd(a[1])
            guard s >= 0 else { throw try vm.javaException("Ljava/net/SocketException;", "Socket closed") }
            let arr = try Posix.byteArray(vm, a[2]), off = Int(a[3].int), n = Int(a[4].int), timeout = a[5].int
            var buf = [UInt8](repeating: 0, count: max(n, 1))
            var r = 0, err: Int32 = 0, timedOut = false
            Net.unlocked(vm) {
                if timeout > 0 {
                    var p = pollfd(fd: s, events: Int16(POLLIN), revents: 0)
                    var pr: Int32
                    repeat { pr = Darwin.poll(&p, 1, timeout) } while pr < 0 && errno == EINTR
                    if pr == 0 { timedOut = true; return }
                }
                repeat { r = Darwin.recv(s, &buf, n, 0); err = errno } while r < 0 && err == EINTR
            }
            if timedOut { throw try vm.javaException("Ljava/net/SocketTimeoutException;", "Read timed out") }
            if r < 0 {
                switch err {
                case ECONNRESET: throw try vm.javaException("Ljava/net/SocketException;", "Connection reset")
                case EBADF, ENOTCONN, EINVAL: throw try vm.javaException("Ljava/net/SocketException;", "Socket closed")
                case EAGAIN: throw try vm.javaException("Ljava/net/SocketTimeoutException;", "Read timed out")
                default: throw try vm.javaException("Ljava/net/SocketException;", String(cString: strerror(err)))
                }
            }
            if r == 0 { return .i(-1) }
            for i in 0..<r { arr.prims[off + i] = Int64(Int8(bitPattern: buf[i])) }
            return .i(Int32(r))
        }
        t["Ljava/net/SocketOutputStream;.socketWrite0(\(FD)[BII)V"] = { vm, a in
            let s = fd(a[1])
            guard s >= 0 else { throw try vm.javaException("Ljava/net/SocketException;", "Socket closed") }
            let arr = try Posix.byteArray(vm, a[2]), off = Int(a[3].int), n = Int(a[4].int)
            let buf = (off..<off + n).map { UInt8(truncatingIfNeeded: arr.prims[$0]) }
            var sent = 0, err: Int32 = 0
            Net.unlocked(vm) {
                while sent < n {
                    let r = buf.withUnsafeBytes { Darwin.send(s, $0.baseAddress! + sent, n - sent, 0) }
                    if r < 0 { if errno == EINTR { continue }; err = errno; break }
                    sent += r
                }
            }
            if err != 0 {
                let msg = err == EPIPE ? "Broken pipe" : err == ECONNRESET ? "Connection reset by peer" : String(cString: strerror(err))
                throw try vm.javaException("Ljava/net/SocketException;", msg)
            }
            return .void
        }
        // close() from another thread (Okio's timeouts, Socket.close) must wake a thread blocked in recv/poll on the
        // descriptor, as bionic's signal does: shutting the socket down does that on Darwin
        t["Llibcore/io/AsynchronousCloseMonitor;.signalBlockedThreads(\(FD))V"] = { _, a in
            let s = fd(a[0])
            if s >= 0 { Tls.rawClosing(s) }
            if s >= 0 { var st = stat(); if fstat(s, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK { Darwin.shutdown(s, SHUT_RDWR) } }
            return .void
        }
        return t
    }

    private static func long(_ o: JObject, _ f: String) -> Int64 { o.cls.instanceField(f).map { o.prims[$0.slot] } ?? 0 }

    // MARK: addresses

    /// (InetAddress, port) of a java.net.InetSocketAddress.
    private static func inetSocket(_ vm: VM, _ o: JObject?) throws -> (JObject?, Int32) {
        guard let o else { throw try vm.npe("address") }
        let addr = try vm.callVirtual(o, "getAddress", "()Ljava/net/InetAddress;").obj
        let port = try vm.callVirtual(o, "getPort", "()I").int
        return (addr, port)
    }

    /// sockaddr for `addr`:`port` on socket `s`: an IPv4 address on an IPv6 socket becomes ::ffff:a.b.c.d, as bionic's
    /// inetAddressToSockaddr does (java.net.Socket's sockets are AF_INET6 dual-stack).
    private static func makeSockaddr(_ vm: VM, _ s: Int32, _ addr: JObject?, _ port: Int32) throws -> (sockaddr_storage, socklen_t) {
        var bytes: [UInt8] = [0, 0, 0, 0]
        var scope: UInt32 = 0
        if let addr {
            if let arr = try vm.callVirtual(addr, "getAddress", "()[B").obj as? JArray { bytes = arr.prims.map { UInt8(truncatingIfNeeded: $0) } }
            if bytes.count == 16 { scope = UInt32(bitPattern: (try? vm.callVirtual(addr, "getScopeId", "()I").int) ?? 0) }
        }
        var family: Int32 = AF_INET6
        var cur = sockaddr_storage(), clen = socklen_t(MemoryLayout<sockaddr_storage>.size)
        if withUnsafeMutablePointer(to: &cur, { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { getsockname(s, $0, &clen) } }) == 0 {
            family = Int32(cur.ss_family)
        }
        var ss = sockaddr_storage()
        if family == AF_INET6 {
            if bytes.count == 4 { bytes = [UInt8](repeating: 0, count: 10) + [0xff, 0xff] + bytes }
            var sin6 = sockaddr_in6()
            sin6.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); sin6.sin6_family = sa_family_t(AF_INET6)
            sin6.sin6_port = UInt16(truncatingIfNeeded: port).bigEndian; sin6.sin6_scope_id = scope
            withUnsafeMutableBytes(of: &sin6.sin6_addr) { $0.copyBytes(from: bytes.prefix(16)) }
            withUnsafeMutableBytes(of: &ss) { $0.copyBytes(from: withUnsafeBytes(of: &sin6) { Array($0) }) }
            return (ss, socklen_t(MemoryLayout<sockaddr_in6>.size))
        }
        if bytes.count == 16 {   // IPv4-mapped IPv6 on an IPv4 socket
            guard bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff else {
                throw try Posix.errnoException(vm, "connect", EAFNOSUPPORT)
            }
            bytes = Array(bytes[12...])
        }
        var sin = sockaddr_in()
        sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); sin.sin_family = sa_family_t(AF_INET)
        sin.sin_port = UInt16(truncatingIfNeeded: port).bigEndian
        withUnsafeMutableBytes(of: &sin.sin_addr) { $0.copyBytes(from: bytes.prefix(4)) }
        withUnsafeMutableBytes(of: &ss) { $0.copyBytes(from: withUnsafeBytes(of: &sin) { Array($0) }) }
        return (ss, socklen_t(MemoryLayout<sockaddr_in>.size))
    }

    /// InetAddress (IPv4-mapped addresses become Inet4Address) and port of a sockaddr.
    private static func fromSockaddr(_ vm: VM, _ ss: inout sockaddr_storage) throws -> (JObject?, Int32) {
        var bytes: [UInt8] = [], port: UInt16 = 0, scope: UInt32 = 0
        if Int32(ss.ss_family) == AF_INET6 {
            let sin6 = withUnsafeBytes(of: &ss) { $0.load(as: sockaddr_in6.self) }
            var a = sin6.sin6_addr
            bytes = withUnsafeBytes(of: &a) { Array($0) }
            port = UInt16(bigEndian: sin6.sin6_port); scope = sin6.sin6_scope_id
            if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff { bytes = Array(bytes[12...]) }
        } else if Int32(ss.ss_family) == AF_INET {
            let sin = withUnsafeBytes(of: &ss) { $0.load(as: sockaddr_in.self) }
            var a = sin.sin_addr
            bytes = withUnsafeBytes(of: &a) { Array($0) }
            port = UInt16(bigEndian: sin.sin_port)
        } else {
            return (nil, 0)
        }
        let ia = try vm.cls("Ljava/net/InetAddress;")
        let arr = try AndroidUtil.byteArray(vm, bytes)
        let addr: JObject?
        if bytes.count == 16, scope != 0 {
            addr = try vm.callStatic(try vm.cls("Ljava/net/Inet6Address;"), "getByAddress", "(Ljava/lang/String;[BI)Ljava/net/Inet6Address;",
                                     [.null, .ref(arr), .i(Int32(bitPattern: scope))]).obj
        } else {
            addr = try vm.callStatic(ia, "getByAddress", "([B)Ljava/net/InetAddress;", [.ref(arr)]).obj
        }
        return (addr, Int32(port))
    }

    private static func socketAddress(_ vm: VM, _ ss: inout sockaddr_storage) throws -> JObject {
        let (addr, port) = try fromSockaddr(vm, &ss)
        let c = try vm.cls("Ljava/net/InetSocketAddress;"), o = try vm.new(c)
        if let addr, let m = c.methods["<init>(Ljava/net/InetAddress;I)V"] {
            _ = try vm.invoke(m, [.ref(o), .ref(addr), .i(port)])
        } else if let m = c.methods["<init>(I)V"] {
            _ = try vm.invoke(m, [.ref(o), .i(port)])
        }
        return o
    }

    /// Fills an InetSocketAddress that libcore passes in to receive the peer (recvfrom / accept): its holder gets the
    /// fields a fresh InetSocketAddress(addr, port) would have.
    private static func fillInetSocketAddress(_ vm: VM, _ target: JObject, _ addr: JObject?, _ port: Int32) throws {
        guard let addr else { return }
        let c = try vm.cls("Ljava/net/InetSocketAddress;"), fresh = try vm.new(c)
        guard let m = c.methods["<init>(Ljava/net/InetAddress;I)V"] else { return }
        _ = try vm.invoke(m, [.ref(fresh), .ref(addr), .i(port)])
        target.setRef("holder", fresh.ref("holder"))
    }

    // MARK: calls

    private static func connect(_ vm: VM, _ s: Int32, _ addr: JObject?, _ port: Int32) throws {
        let (ss0, len) = try makeSockaddr(vm, s, addr, port)
        var ss = ss0
        var r: Int32 = 0, err: Int32 = 0
        Net.unlocked(vm) {
            r = withUnsafePointer(to: &ss) { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { Darwin.connect(s, $0, len) } }
            err = errno
        }
        if r != 0 { throw try Posix.errnoException(vm, "connect", err) }
    }

    private static func bind(_ vm: VM, _ s: Int32, _ addr: JObject?, _ port: Int32) throws {
        var (ss, len) = try makeSockaddr(vm, s, addr, port)
        let r = withUnsafePointer(to: &ss) { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { Darwin.bind(s, $0, len) } }
        if r != 0 { throw try Posix.errnoException(vm, "bind", errno) }
    }

    private static func send(_ vm: VM, _ s: Int32, _ bytes: Value, _ off: Int32, _ n: Int32, _ flags: Int32, _ addr: JObject?, _ port: Int32) throws -> Value {
        let arr = try Posix.byteArray(vm, bytes)
        let buf = (Int(off)..<Int(off + n)).map { UInt8(truncatingIfNeeded: arr.prims[$0]) }
        var dest: (sockaddr_storage, socklen_t)?
        if let addr { dest = try makeSockaddr(vm, s, addr, port) }
        var r = 0, err: Int32 = 0
        Net.unlocked(vm) {
            repeat {
                if var d = dest {
                    r = withUnsafePointer(to: &d.0) { $0.withMemoryRebound(to: Darwin.sockaddr.self, capacity: 1) { p in buf.withUnsafeBytes { Darwin.sendto(s, $0.baseAddress, Int(n), flags, p, d.1) } } }
                } else {
                    r = buf.withUnsafeBytes { Darwin.send(s, $0.baseAddress, Int(n), flags) }
                }
                err = errno
            } while r < 0 && err == EINTR
        }
        if r < 0 { throw try Posix.errnoException(vm, "sendto", err) }
        return .i(Int32(r))
    }
}
