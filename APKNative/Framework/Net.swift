import Foundation

/// Networking natives.
///
/// - libcore.io.Linux.android_getaddrinfo: name resolution through getaddrinfo(3), like bionic.
/// - dev.apkweb.net.NetBridge: the transport under java.net.HttpURLConnection (framework.dex's BridgeHttpEngine keeps
///   the Android-visible HTTP behaviour; the exchange itself runs on URLSession, which also does TLS and HTTP/2).
///
/// Every wait releases the VM lock, so other Java threads run while a request is in flight.
enum Net {
    static func natives() -> [String: NativeMethods.Impl] {
        var t: [String: NativeMethods.Impl] = [:]
        t["Llibcore/io/Linux;.android_getaddrinfo(Ljava/lang/String;Landroid/system/StructAddrinfo;I)[Ljava/net/InetAddress;"] = getaddrinfo
        let N = "Ldev/apkweb/net/NetBridge;."
        t[N + "reserve()I"] = { _, _ in .i(Exchange.reserve()) }
        t[N + "open(ILjava/lang/String;Ljava/lang/String;[Ljava/lang/String;[BIII)I"] = open
        t[N + "head(I)[Ljava/lang/String;"] = { vm, a in
            guard let x = Exchange.get(a[0].int), let r = x.response else { return .null }
            var items = ["HTTP/1.1", String(r.statusCode), HTTPURLResponse.localizedString(forStatusCode: r.statusCode).capitalized,
                         r.url?.absoluteString ?? ""]
            for (k, v) in r.allHeaderFields {
                let name = "\(k)"
                // URLSession hands the body over decoded: drop what described the encoded form (as OkHttp's transparent gzip does)
                if x.decoded, ["content-encoding", "content-length"].contains(name.lowercased()) { continue }
                items += [name, "\(v)"]
            }
            let arr = try vm.newArray("[Ljava/lang/String;", items.count)
            for (i, s) in items.enumerated() { arr.refs[i] = vm.string(s) }
            return .ref(arr)
        }
        t[N + "read(I[BIII)I"] = { vm, a in
            guard let x = Exchange.get(a[0].int), let buf = a[1].obj as? JArray else { return .i(-1) }
            let off = Int(a[2].int), len = Int(a[3].int), timeout = a[4].int
            var chunk: [UInt8] = []
            var failure: Error?
            var timedOut = false
            unlocked(vm) {
                x.cond.lock()
                let deadline = Date().addingTimeInterval(timeout > 0 ? Double(timeout) / 1000 : 3600)
                while x.buffer.isEmpty && !x.done && x.error == nil {
                    if !x.cond.wait(until: deadline) { timedOut = true; break }
                }
                if !x.buffer.isEmpty {
                    let n = min(len, x.buffer.count)
                    chunk = Array(x.buffer.prefix(n)); x.buffer.removeFirst(n)
                } else if let e = x.error { failure = e }
                x.cond.unlock()
            }
            if !chunk.isEmpty {
                for (i, b) in chunk.enumerated() { buf.prims[off + i] = Int64(Int8(bitPattern: b)) }
                return .i(Int32(chunk.count))
            }
            if timedOut { throw try vm.javaException("Ljava/net/SocketTimeoutException;", "timeout") }
            if let failure { throw try exception(vm, failure, x.url) }
            return .i(-1)
        }
        t[N + "available(I)I"] = { _, a in
            guard let x = Exchange.get(a[0].int) else { return .i(0) }
            x.cond.lock(); defer { x.cond.unlock() }
            return .i(Int32(x.buffer.count))
        }
        t[N + "cleartextPermitted(Ljava/lang/String;)Z"] = { vm, _ in
            let app = vm.apk.manifest.children.first { $0.name == "application" }
            if let c = app?.attr("usesCleartextTraffic") { return .z(c.value.data != 0) }
            return .z(vm.apk.targetSdk <= 27)
        }
        t[N + "close(I)V"] = { _, a in Exchange.close(a[0].int); return .void }
        return t
    }

    /// Runs `body` with the VM lock released (it must not touch Java objects).
    static func unlocked(_ vm: VM, _ body: () -> Void) {
        vm.threads.release()
        body()
        vm.threads.acquire()
    }

    // MARK: DNS

    private static func getaddrinfo(_ vm: VM, _ a: [Value]) throws -> Value {
        // an instance method of libcore.io.Linux: a[0] is the Linux object
        guard let node = vm.str(a[1]) else { throw try vm.npe("node == null") }
        var hints = addrinfo()
        if let h = a[2].obj {
            hints.ai_flags = h.int("ai_flags"); hints.ai_family = h.int("ai_family")
            hints.ai_socktype = h.int("ai_socktype"); hints.ai_protocol = h.int("ai_protocol")
        }
        var result: UnsafeMutablePointer<addrinfo>?
        var rc: Int32 = 0
        unlocked(vm) { rc = Darwin.getaddrinfo(node, nil, &hints, &result) }
        guard rc == 0 else {
            // android.system.GaiException(functionName, error): libcore turns it into UnknownHostException
            let e = try vm.new("Landroid/system/GaiException;")
            try vm.callVirtual(e, "<init>", "(Ljava/lang/String;I)V", [vm.jstr("android_getaddrinfo"), .i(gaiToBionic(rc))])
            throw JavaException(obj: e)
        }
        defer { freeaddrinfo(result) }
        var addrs: [[UInt8]] = [], seen = Set<[UInt8]>()
        var p = result
        while let ai = p?.pointee {
            if let sa = ai.ai_addr {
                var bytes: [UInt8] = []
                if ai.ai_family == AF_INET {
                    sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { s in
                        var v = s.pointee.sin_addr
                        bytes = withUnsafeBytes(of: &v) { Array($0) }
                    }
                } else if ai.ai_family == AF_INET6 {
                    sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { s in
                        var v = s.pointee.sin6_addr
                        bytes = withUnsafeBytes(of: &v) { Array($0) }
                    }
                }
                if !bytes.isEmpty, seen.insert(bytes).inserted { addrs.append(bytes) }
            }
            p = ai.ai_next
        }
        let ia = try vm.cls("Ljava/net/InetAddress;")
        let arr = try vm.newArray("[Ljava/net/InetAddress;", addrs.count)
        for (i, b) in addrs.enumerated() {
            arr.refs[i] = try vm.callStatic(ia, "getByAddress", "(Ljava/lang/String;[B)Ljava/net/InetAddress;",
                                            [vm.jstr(node), .ref(try AndroidUtil.byteArray(vm, b))]).obj
        }
        return .ref(arr)
    }

    /// Darwin EAI_* codes to bionic's (OsConstants.EAI_*).
    private static func gaiToBionic(_ rc: Int32) -> Int32 {
        switch rc {
        case EAI_AGAIN: return 2
        case EAI_BADFLAGS: return 3
        case EAI_FAIL: return 4
        case EAI_FAMILY: return 5
        case EAI_MEMORY: return 6
        case EAI_NONAME: return 8
        case EAI_SERVICE: return 9
        case EAI_SOCKTYPE: return 10
        case EAI_SYSTEM: return 11
        default: return 7   // EAI_NODATA
        }
    }

    // MARK: HTTP exchanges

    final class Exchange: NSObject, URLSessionDataDelegate {
        private static let lock = NSLock()
        private static var table: [Int32: Exchange] = [:]
        private static var next: Int32 = 1
        static let session: URLSession = {
            let c = URLSessionConfiguration.ephemeral
            c.httpCookieAcceptPolicy = .never; c.httpShouldSetCookies = false   // java.net.CookieHandler manages cookies
            c.urlCache = nil
            return URLSession(configuration: c, delegate: Delegate.shared, delegateQueue: nil)
        }()

        let cond = NSCondition()
        var url = ""
        var follow = true
        var task: URLSessionDataTask?
        var response: HTTPURLResponse?
        var buffer: [UInt8] = []
        var done = false
        var error: Error?
        var decoded = false

        static func reserve() -> Int32 {
            lock.lock(); defer { lock.unlock() }
            let id = next; next += 1
            table[id] = Exchange()
            return id
        }
        static func get(_ id: Int32) -> Exchange? { lock.lock(); defer { lock.unlock() }; return table[id] }
        static func close(_ id: Int32) {
            lock.lock(); let x = table.removeValue(forKey: id); lock.unlock()
            x?.task?.cancel()
            x?.cond.lock(); x?.done = true; x?.cond.broadcast(); x?.cond.unlock()
        }
    }

    /// One delegate for the shared session, routing events to the exchange that owns each task.
    final class Delegate: NSObject, URLSessionDataDelegate {
        static let shared = Delegate()
        private let lock = NSLock()
        private var byTask: [Int: Exchange] = [:]
        func bind(_ t: URLSessionTask, _ x: Exchange) { lock.lock(); byTask[t.taskIdentifier] = x; lock.unlock() }
        private func x(_ t: URLSessionTask) -> Exchange? { lock.lock(); defer { lock.unlock() }; return byTask[t.taskIdentifier] }

        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            if let x = x(dataTask) {
                x.cond.lock()
                x.response = response as? HTTPURLResponse
                let enc = (x.response?.value(forHTTPHeaderField: "Content-Encoding") ?? "").lowercased()
                x.decoded = ["gzip", "deflate", "br", "x-gzip"].contains(enc)
                x.cond.broadcast(); x.cond.unlock()
            }
            completionHandler(.allow)
        }
        func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard let x = x(dataTask) else { return }
            x.cond.lock(); x.buffer.append(contentsOf: data); x.cond.broadcast(); x.cond.unlock()
        }
        func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(x(task)?.follow == true ? request : nil)
        }
        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let x = x(task) else { return }
            lock.lock(); byTask[task.taskIdentifier] = nil; lock.unlock()
            x.cond.lock()
            if x.response == nil, let r = task.response as? HTTPURLResponse { x.response = r }
            x.error = error; x.done = true
            x.cond.broadcast(); x.cond.unlock()
        }
    }

    private static func open(_ vm: VM, _ a: [Value]) throws -> Value {
        let id = a[0].int
        guard let x = Exchange.get(id) else { throw try vm.javaException("Ljava/net/SocketException;", "Socket closed") }
        let method = vm.str(a[1]) ?? "GET", urlText = vm.str(a[2]) ?? ""
        guard let url = URL(string: urlText) else { throw try vm.javaException("Ljava/net/MalformedURLException;", urlText) }
        var req = URLRequest(url: url)
        req.httpMethod = method
        if let h = a[3].obj as? JArray {
            var i = 0
            while i + 1 < h.length {
                let k = try vm.toJavaString(h.refs[i]), v = try vm.toJavaString(h.refs[i + 1])
                req.addValue(v, forHTTPHeaderField: k)
                i += 2
            }
        }
        if a[4].obj != nil { req.httpBody = Data(AndroidUtil.bytes(a[4])) }
        let connect = a[6].int, read = a[7].int
        let limit = max(connect, read)
        req.timeoutInterval = limit > 0 ? Double(limit) / 1000 : 120
        x.url = urlText
        x.follow = a[5].int != 0
        let task = Exchange.session.dataTask(with: req)
        x.task = task
        Delegate.shared.bind(task, x)
        task.resume()
        var failure: Error?
        unlocked(vm) {
            x.cond.lock()
            while x.response == nil && x.error == nil && !(x.done) { x.cond.wait() }
            if x.response == nil { failure = x.error ?? URLError(.cancelled) }
            x.cond.unlock()
        }
        if let failure { Exchange.close(id); throw try exception(vm, failure, urlText) }
        return .i(id)
    }

    /// The exception an Android device throws for a failed exchange.
    static func exception(_ vm: VM, _ e: Error, _ url: String) throws -> JavaException {
        let host = URL(string: url)?.host ?? url
        guard let u = e as? URLError else { return try vm.javaException("Ljava/io/IOException;", e.localizedDescription) }
        switch u.code {
        case .cannotFindHost, .dnsLookupFailed:
            return try vm.javaException("Ljava/net/UnknownHostException;", "Unable to resolve host \"\(host)\": No address associated with hostname")
        case .notConnectedToInternet, .networkConnectionLost, .internationalRoamingOff, .dataNotAllowed:
            return try vm.javaException("Ljava/net/UnknownHostException;", "Unable to resolve host \"\(host)\": No address associated with hostname")
        case .timedOut: return try vm.javaException("Ljava/net/SocketTimeoutException;", "timeout")
        case .cannotConnectToHost: return try vm.javaException("Ljava/net/ConnectException;", "Failed to connect to \(host)")
        case .cancelled: return try vm.javaException("Ljava/net/SocketException;", "Socket closed")
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired:
            return try vm.javaException("Ljavax/net/ssl/SSLHandshakeException;", u.localizedDescription)
        case .appTransportSecurityRequiresSecureConnection:
            return try vm.javaException("Ljava/io/IOException;", "Cleartext HTTP traffic to \(host) not permitted")
        default: return try vm.javaException("Ljava/io/IOException;", u.localizedDescription)
        }
    }
}
