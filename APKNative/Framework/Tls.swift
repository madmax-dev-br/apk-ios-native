import Foundation
import Network
import Security

/// JSSE without Conscrypt: Android's TLS provider is libjavacrypto.so (BoringSSL), which cannot run here, so
/// SSLContext / TrustManagerFactory / SSLSocketFactory.getDefault answer with the classes below, whose sockets do
/// their TLS on Network.framework (TLS 1.2/1.3, ALPN, the iOS trust store).
///
/// - A socket layered over a connected one (OkHttp: createSocket(raw, host, port, autoClose)) opens its own TLS
///   connection to host:port; the raw socket stays open beside it, and closing it (OkHttp cancels a call that way)
///   closes the TLS one too (Sockets' signalBlockedThreads tells this file).
/// - The peer chain is real: X509Certificate objects parsed by the platform's sun.security.x509.X509CertImpl, so
///   hostname verifiers and certificate pinners see the server's own certificates.
/// - Trust: the default TrustManager is the iOS evaluation of the chain for the host; a TrustManager the app gave
///   SSLContext.init judges the chain itself (checkServerTrusted), before any application data flows.
enum Tls {
    static let SOCKET = "Lapknative/TlsSocket;", FACTORY = "Lapknative/TlsSocketFactory;", SPI = "Lapknative/TlsContextSpi;"
    static let TMF_SPI = "Lapknative/TlsTrustManagerFactorySpi;", TM = "Lapknative/TlsTrustManager;", SESSION = "Lapknative/TlsSession;"
    static let IN = "Lapknative/TlsInputStream;", OUT = "Lapknative/TlsOutputStream;", PROVIDER = "Lapknative/TlsProvider;"
    static let S = "Ljava/lang/String;", SA = "[Ljava/lang/String;", X509 = "Ljava/security/cert/X509Certificate;"

    static let defaultProtocols = ["TLSv1.2", "TLSv1.3"]
    static let supportedProtocols = ["TLSv1", "TLSv1.1", "TLSv1.2", "TLSv1.3"]
    static let suiteNames: [UInt16: String] = [
        0x1301: "TLS_AES_128_GCM_SHA256", 0x1302: "TLS_AES_256_GCM_SHA384", 0x1303: "TLS_CHACHA20_POLY1305_SHA256",
        0xC02B: "TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256", 0xC02F: "TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256",
        0xC02C: "TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384", 0xC030: "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384",
        0xCCA9: "TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256", 0xCCA8: "TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256",
        0xC009: "TLS_ECDHE_ECDSA_WITH_AES_128_CBC_SHA", 0xC00A: "TLS_ECDHE_ECDSA_WITH_AES_256_CBC_SHA",
        0xC013: "TLS_ECDHE_RSA_WITH_AES_128_CBC_SHA", 0xC014: "TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA",
        0x009C: "TLS_RSA_WITH_AES_128_GCM_SHA256", 0x009D: "TLS_RSA_WITH_AES_256_GCM_SHA384",
        0x002F: "TLS_RSA_WITH_AES_128_CBC_SHA", 0x0035: "TLS_RSA_WITH_AES_256_CBC_SHA",
    ]
    static let defaultSuites = [0x1301, 0x1302, 0x1303, 0xC02B, 0xC02F, 0xC02C, 0xC030, 0xCCA9, 0xCCA8, 0xC009, 0xC00A, 0xC013, 0xC014,
                                0x009C, 0x009D, 0x002F, 0x0035].map { suiteNames[UInt16($0)]! }

    // MARK: state

    /// One TLS connection: the Swift side of a TlsSocket and of its two streams.
    final class Conn {
        var host: String?
        var port: Int32 = -1
        var raw: JObject?
        var autoClose = true
        var protocols = Tls.defaultProtocols
        var suites = Tls.defaultSuites
        var alpn: [String] = []
        var clientMode = true, needAuth = false, wantAuth = false, sessionCreation = true
        var soTimeout: Int32 = 0
        var trustManager: JObject?          // nil: the iOS trust evaluation
        var listeners: [JObject] = []
        weak var owner: JObject?
        var session: JObject?
        var input: JObject?, output: JObject?
        var handshaken = false
        var handshakeError: JavaException?

        // shared with Network.framework's queue (under cond)
        let cond = NSCondition()
        var nw: NWConnection?
        var ready = false
        var failure: Error?
        var closed = false
        var eof = false
        var buffer: [UInt8] = []
        var head = 0
        var paused = false
        var trusted = false
        var trustMessage: String?
        var chain: [Data] = []
        var rawFD: Int32 = -1

        // negotiated
        var protocolName = "NONE", suiteName = "SSL_NULL_WITH_NULL_NULL", selectedALPN: String?
    }

    final class SessionData {
        var protocolName = "NONE", suite = "SSL_NULL_WITH_NULL_NULL", host: String?, port: Int32 = -1
        var certs: JArray?
        var id: [UInt8] = []
        let created = Int64(Date().timeIntervalSince1970 * 1000)
        var values: [String: JObject] = [:]
    }

    /// Trust settings of a TlsTrustManager: the system store, or the anchors of the KeyStore given to its factory.
    final class TrustData { var anchors: [Data]? }
    final class CtxData { var trustManager: JObject? }

    /// Raw socket descriptor -> TLS connection layered on it (closing the raw socket closes the TLS one).
    private static let registryLock = NSLock()
    private static var byRawFD: [Int32: WeakConn] = [:]
    private final class WeakConn { weak var c: Conn?; init(_ c: Conn) { self.c = c } }

    /// Sockets.signalBlockedThreads: `fd` is being closed.
    static func rawClosing(_ fd: Int32) {
        registryLock.lock(); let c = byRawFD.removeValue(forKey: fd)?.c; registryLock.unlock()
        c?.shutdown()
    }

    // MARK: registration

    static func register(_ fw: Framework) {
        let O = "Ljava/lang/Object;", SOCK = "Ljava/net/Socket;", IA = "Ljava/net/InetAddress;", SSLS = "Ljavax/net/ssl/SSLSocket;"
        let SESS = "Ljavax/net/ssl/SSLSession;", PARAMS = "Ljavax/net/ssl/SSLParameters;", TMS = "[Ljavax/net/ssl/TrustManager;"
        let CTX = "Ljavax/net/ssl/SSLContext;", TMF = "Ljavax/net/ssl/TrustManagerFactory;", PROV = "Ljava/security/Provider;"
        let XA = "[\(X509)", SF = "Ljavax/net/ssl/SSLSocketFactory;"

        // ---- javax.net.ssl entry points
        fw.overlay(CTX) { d in
            for sig in ["getInstance(\(S))\(CTX)", "getInstance(\(S)\(S))\(CTX)", "getInstance(\(S)\(PROV))\(CTX)"] {
                d.s(sig) { vm, a in
                    let p = vm.str(a[0]) ?? ""
                    guard p.hasPrefix("TLS") || p.hasPrefix("SSL") || p == "Default" else {
                        throw try vm.javaException("Ljava/security/NoSuchAlgorithmException;", "\(p) SSLContext not available")
                    }
                    let c = try context(vm, p)
                    if p == "Default" { try initContext(vm, c, nil) }
                    return .ref(c)
                }
            }
            d.s("getDefault()\(CTX)") { vm, _ in .ref(try defaultContext(vm)) }
            d.s("setDefault(\(CTX))V") { vm, a in
                guard let c = a[0].obj else { throw try vm.npe("context") }
                vm.singletons["tls-default-context"] = c; return .void
            }
        }
        fw.overlay(SF) { d in
            d.s("getDefault()Ljavax/net/SocketFactory;") { vm, _ in
                try vm.callVirtual(try defaultContext(vm), "getSocketFactory", "()\(SF)")
            }
        }
        fw.overlay(TMF) { d in
            for sig in ["getInstance(\(S))\(TMF)", "getInstance(\(S)\(S))\(TMF)", "getInstance(\(S)\(PROV))\(TMF)"] {
                d.s(sig) { vm, a in
                    let alg = vm.str(a[0]) ?? "PKIX"
                    let c = try vm.cls(TMF), o = try vm.new(c), spi = try vm.new(TMF_SPI)
                    guard let m = c.methods["<init>(Ljavax/net/ssl/TrustManagerFactorySpi;\(PROV)\(S))V"] else { throw VMFailure.unimplemented("TrustManagerFactory.<init>") }
                    _ = try vm.invoke(m, [.ref(o), .ref(spi), .ref(try provider(vm)), .ref(vm.string(alg))])
                    return .ref(o)
                }
            }
            d.s("getDefaultAlgorithm()\(S)") { vm, _ in vm.jstr("PKIX") }
        }

        fw.define(PROVIDER, PROV)
        // Conscrypt's providers need libjavacrypto.so (BoringSSL): they are registered empty, so JCA lookups
        // (MessageDigest, Mac, Cipher, KeyFactory...) go on to the pure-Java BouncyCastle provider; TLS is above
        for (cls, name, info) in [("Lcom/android/org/conscrypt/OpenSSLProvider;", "AndroidOpenSSL", "Android's OpenSSL-backed security provider (empty on iOS)"),
                                  ("Lcom/android/org/conscrypt/JSSEProvider;", "HarmonyJSSE", "JSSE provider (TLS runs on Network.framework)")] {
            fw.overlay(cls) { d in
                let ctor: NativeFn = { vm, a in
                    guard let m = try vm.cls(PROV).methods["<init>(\(S)D\(S))V"] else { return .void }
                    _ = try vm.invoke(m, [a[0], vm.jstr(cls.contains("OpenSSL") ? (vm.str(a.count > 1 ? a[1] : .null) ?? name) : name), .d(1.0), vm.jstr(info)])
                    return .void
                }
                if cls.contains("OpenSSL") {
                    d.m("<init>()V", ctor); d.m("<init>(\(S))V", ctor); d.m("<init>(\(S)Z\(S))V", ctor)
                } else {
                    d.m("<init>()V", ctor)
                }
            }
        }
        // EdgeEffect's stretch draws through the hardware RenderNode of a RecordingCanvas (absent here): no overscroll effect
        fw.overlay("Landroid/widget/EdgeEffect;") { d in
            d.m("draw(Landroid/graphics/Canvas;)Z") { _, _ in .z(false) }
        }
        fw.define(SPI, "Ljavax/net/ssl/SSLContextSpi;") { d in
            d.peer = { CtxData() }
            d.m("engineInit([Ljavax/net/ssl/KeyManager;\(TMS)Ljava/security/SecureRandom;)V") { vm, a in
                (a[0].obj?.peer as? CtxData)?.trustManager = (a[2].obj as? JArray)?.refs.compactMap { $0 }.first { o in
                    (try? vm.cls("Ljavax/net/ssl/X509TrustManager;")).map { o.cls.isSubclass(of: $0) } ?? false
                }
                return .void
            }
            d.m("engineGetSocketFactory()\(SF)") { vm, a in
                let f = try vm.new(FACTORY)
                (f.peer as? CtxData)?.trustManager = (a[0].obj?.peer as? CtxData)?.trustManager
                return .ref(f)
            }
            d.m("engineGetServerSocketFactory()Ljavax/net/ssl/SSLServerSocketFactory;") { vm, _ in
                throw try vm.javaException("Ljava/lang/UnsupportedOperationException;", "TLS server sockets are not available on iOS")
            }
            d.m("engineCreateSSLEngine()Ljavax/net/ssl/SSLEngine;") { vm, _ in
                throw try vm.javaException("Ljava/lang/UnsupportedOperationException;", "SSLEngine is not available on iOS")
            }
            d.m("engineCreateSSLEngine(\(S)I)Ljavax/net/ssl/SSLEngine;") { vm, _ in
                throw try vm.javaException("Ljava/lang/UnsupportedOperationException;", "SSLEngine is not available on iOS")
            }
            d.m("engineGetServerSessionContext()Ljavax/net/ssl/SSLSessionContext;") { _, _ in .null }
            d.m("engineGetClientSessionContext()Ljavax/net/ssl/SSLSessionContext;") { _, _ in .null }
            d.m("engineGetDefaultSSLParameters()\(PARAMS)") { vm, _ in .ref(try parameters(vm, defaultSuites, defaultProtocols, [])) }
            d.m("engineGetSupportedSSLParameters()\(PARAMS)") { vm, _ in .ref(try parameters(vm, defaultSuites, supportedProtocols, [])) }
        }

        fw.define(TMF_SPI, "Ljavax/net/ssl/TrustManagerFactorySpi;") { d in
            d.peer = { TrustData() }
            d.m("engineInit(Ljava/security/KeyStore;)V") { vm, a in
                guard let ks = a[1].obj else { (a[0].obj?.peer as? TrustData)?.anchors = nil; return .void }
                var anchors: [Data] = []
                if let aliases = try? vm.callVirtual(ks, "aliases", "()Ljava/util/Enumeration;").obj {
                    while (try vm.callVirtual(aliases, "hasMoreElements", "()Z")).bool {
                        guard let alias = try vm.callVirtual(aliases, "nextElement", "()\(O)").obj,
                              let cert = try vm.callVirtual(ks, "getCertificate", "(\(S))Ljava/security/cert/Certificate;", [.ref(alias)]).obj,
                              let der = try vm.callVirtual(cert, "getEncoded", "()[B").obj as? JArray else { continue }
                        anchors.append(Data(der.prims.map { UInt8(truncatingIfNeeded: $0) }))
                    }
                }
                (a[0].obj?.peer as? TrustData)?.anchors = anchors
                return .void
            }
            d.m("engineInit(Ljavax/net/ssl/ManagerFactoryParameters;)V") { _, _ in .void }
            d.m("engineGetTrustManagers()\(TMS)") { vm, a in
                let tm = try vm.new(TM)
                (tm.peer as? TrustData)?.anchors = (a[0].obj?.peer as? TrustData)?.anchors
                let arr = try vm.newArray(TMS, 1); arr.refs[0] = tm
                return .ref(arr)
            }
        }

        fw.define(TM, "Ljavax/net/ssl/X509ExtendedTrustManager;") { d in
            d.peer = { TrustData() }
            let check: NativeFn = { vm, a in try evaluate(vm, a[0].obj, a[1].obj as? JArray, host: nil); return .void }
            d.m("checkServerTrusted(\(XA)\(S))V", check)
            d.m("checkServerTrusted(\(XA)\(S)\(SOCK))V") { vm, a in
                let host = (a[3].obj?.peer as? Conn)?.host
                try evaluate(vm, a[0].obj, a[1].obj as? JArray, host: host); return .void
            }
            d.m("checkServerTrusted(\(XA)\(S)Ljavax/net/ssl/SSLEngine;)V", check)
            d.m("checkServerTrusted(\(XA)\(S)\(S))Ljava/util/List;") { vm, a in
                try evaluate(vm, a[0].obj, a[1].obj as? JArray, host: vm.str(a[3]))
                return try asList(vm, a[1].obj)
            }
            for sig in ["checkClientTrusted(\(XA)\(S))V", "checkClientTrusted(\(XA)\(S)\(SOCK))V", "checkClientTrusted(\(XA)\(S)Ljavax/net/ssl/SSLEngine;)V"] {
                d.m(sig) { vm, a in try evaluate(vm, a[0].obj, a[1].obj as? JArray, host: nil); return .void }
            }
            d.m("getAcceptedIssuers()\(XA)") { vm, a in
                let anchors = (a[0].obj?.peer as? TrustData)?.anchors ?? []
                return .ref(try certificates(vm, anchors))
            }
        }

        // OkHttp's AndroidCertificateChainCleaner / Android10SocketAdapter use these Android-only helpers
        fw.define("Landroid/net/http/X509TrustManagerExtensions;", O) { d in
            d.fields = [("tm", "Ljavax/net/ssl/X509TrustManager;")]
            d.m("<init>(Ljavax/net/ssl/X509TrustManager;)V") { vm, a in
                guard let tm = a[1].obj else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "tm == null") }
                a[0].obj?.setRef("tm", tm); return .void
            }
            d.m("checkServerTrusted(\(XA)\(S)\(S))Ljava/util/List;") { vm, a in
                guard let tm = a[0].obj?.ref("tm") else { throw try vm.npe("tm") }
                if tm.cls.name == TM { try evaluate(vm, tm, a[1].obj as? JArray, host: vm.str(a[3])) }
                else { try vm.callVirtual(tm, "checkServerTrusted", "(\(XA)\(S))V", [a[1], a[2]]) }
                return try asList(vm, a[1].obj)
            }
            d.m("isUserAddedCertificate(\(X509))Z") { _, _ in .z(false) }
            d.m("isSameTrustConfiguration(\(S)\(S))Z") { _, _ in .z(true) }
        }
        fw.define("Landroid/net/ssl/SSLSockets;", O) { d in
            d.s("isSupportedSocket(\(SSLS))Z") { _, a in .z(a[0].obj?.peer is Conn) }
            d.s("setUseSessionTickets(\(SSLS)Z)V") { _, _ in .void }
            d.s("exportKeyingMaterial(\(SSLS)\(S)[BI)[B") { vm, _ in
                throw try vm.javaException("Ljavax/net/ssl/SSLException;", "keying material export is not available")
            }
        }

        fw.define(FACTORY, SF) { d in
            d.peer = { CtxData() }
            d.m("getDefaultCipherSuites()\(SA)") { vm, _ in .ref(try strings(vm, defaultSuites)) }
            d.m("getSupportedCipherSuites()\(SA)") { vm, _ in .ref(try strings(vm, defaultSuites)) }
            d.m("createSocket(\(SOCK)\(S)IZ)\(SOCK)") { vm, a in
                guard let raw = a[1].obj else { throw try vm.npe("socket") }
                guard (try vm.callVirtual(raw, "isConnected", "()Z")).bool else { throw try vm.javaException("Ljava/net/SocketException;", "Socket is not connected") }
                var host = vm.str(a[2])
                if host == nil, let ia = try vm.callVirtual(raw, "getInetAddress", "()\(IA)").obj {
                    host = vm.str(try vm.callVirtual(ia, "getHostAddress", "()\(S)"))
                }
                let s = try newSocket(vm, a[0].obj, host, a[3].int)
                let c = s.peer as! Conn
                c.raw = raw; c.autoClose = a[4].bool
                c.soTimeout = (try? vm.callVirtual(raw, "getSoTimeout", "()I").int) ?? 0
                if let fdo = try? vm.callVirtual(raw, "getFileDescriptor$", "()Ljava/io/FileDescriptor;").obj {
                    c.rawFD = fdo.int("descriptor")
                    if c.rawFD >= 0 { registryLock.lock(); byRawFD[c.rawFD] = WeakConn(c); registryLock.unlock() }
                }
                return .ref(s)
            }
            d.m("createSocket(\(S)I)\(SOCK)") { vm, a in .ref(try newSocket(vm, a[0].obj, vm.str(a[1]), a[2].int)) }
            d.m("createSocket(\(S)I\(IA)I)\(SOCK)") { vm, a in .ref(try newSocket(vm, a[0].obj, vm.str(a[1]), a[2].int)) }
            d.m("createSocket(\(IA)I)\(SOCK)") { vm, a in .ref(try newSocket(vm, a[0].obj, try hostOf(vm, a[1].obj), a[2].int)) }
            d.m("createSocket(\(IA)I\(IA)I)\(SOCK)") { vm, a in .ref(try newSocket(vm, a[0].obj, try hostOf(vm, a[1].obj), a[2].int)) }
            d.m("createSocket()\(SOCK)") { vm, a in .ref(try newSocket(vm, a[0].obj, nil, -1)) }
        }

        socket(fw, SSLS, SESS, PARAMS, SOCK, IA)
        session(fw, SESS)
        streams(fw)
    }

    // MARK: SSLSocket

    private static func socket(_ fw: Framework, _ SSLS: String, _ SESS: String, _ PARAMS: String, _ SOCK: String, _ IA: String) {
        let HCL = "Ljavax/net/ssl/HandshakeCompletedListener;", SADDR = "Ljava/net/SocketAddress;"
        fw.define(SOCKET, SSLS) { d in
            d.peer = { Conn() }
            func conn(_ v: Value) -> Conn { v.obj!.peer as! Conn }

            d.m("startHandshake()V") { vm, a in try handshake(vm, a[0].obj!); return .void }
            d.m("getSession()\(SESS)") { vm, a in
                let c = conn(a[0])
                if !c.handshaken && c.handshakeError == nil && !c.closed { _ = try? handshake(vm, a[0].obj!) }
                return .ref(try sessionObject(vm, c))
            }
            d.m("getHandshakeSession()\(SESS)") { _, _ in .null }
            d.m("getInputStream()Ljava/io/InputStream;") { vm, a in
                let c = conn(a[0])
                if c.closed { throw try vm.javaException("Ljava/net/SocketException;", "Socket is closed") }
                if c.input == nil { let o = try vm.new(IN); o.peer = c; c.input = o }
                return .ref(c.input)
            }
            d.m("getOutputStream()Ljava/io/OutputStream;") { vm, a in
                let c = conn(a[0])
                if c.closed { throw try vm.javaException("Ljava/net/SocketException;", "Socket is closed") }
                if c.output == nil { let o = try vm.new(OUT); o.peer = c; c.output = o }
                return .ref(c.output)
            }
            d.m("close()V") { vm, a in try close(vm, conn(a[0])); return .void }
            d.m("isClosed()Z") { _, a in .z(conn(a[0]).closed) }
            d.m("isConnected()Z") { _, a in .z(conn(a[0]).host != nil) }
            d.m("isBound()Z") { _, a in .z(conn(a[0]).host != nil) }
            d.m("isInputShutdown()Z") { _, a in .z(conn(a[0]).closed) }
            d.m("isOutputShutdown()Z") { _, a in .z(conn(a[0]).closed) }
            for n in ["shutdownInput", "shutdownOutput"] {
                d.m("\(n)()V") { vm, _ in throw try vm.javaException("Ljava/lang/UnsupportedOperationException;", "The method \(n)() is not supported in SSLSocket") }
            }
            d.m("connect(\(SADDR))V") { vm, a in try connect(vm, conn(a[0]), a[1].obj); return .void }
            d.m("connect(\(SADDR)I)V") { vm, a in try connect(vm, conn(a[0]), a[1].obj); return .void }
            d.m("getInetAddress()\(IA)") { vm, a in
                let c = conn(a[0])
                if let raw = c.raw { return try vm.callVirtual(raw, "getInetAddress", "()\(IA)") }
                guard let h = c.host else { return .null }
                return try vm.callStatic(try vm.cls(IA), "getByName", "(\(S))\(IA)", [vm.jstr(h)])
            }
            d.m("getPort()I") { _, a in .i(max(conn(a[0]).port, 0)) }
            d.m("getLocalAddress()\(IA)") { vm, a in
                if let raw = conn(a[0]).raw { return try vm.callVirtual(raw, "getLocalAddress", "()\(IA)") }
                return try vm.callStatic(try vm.cls(IA), "getByAddress", "([B)\(IA)", [.ref(try AndroidUtil.byteArray(vm, [0, 0, 0, 0]))])
            }
            d.m("getLocalPort()I") { vm, a in
                if let raw = conn(a[0]).raw { return try vm.callVirtual(raw, "getLocalPort", "()I") }
                return .i(-1)
            }
            d.m("getRemoteSocketAddress()\(SADDR)") { vm, a in
                let c = conn(a[0])
                if let raw = c.raw { return try vm.callVirtual(raw, "getRemoteSocketAddress", "()\(SADDR)") }
                guard let h = c.host else { return .null }
                return .ref(try construct(vm, "Ljava/net/InetSocketAddress;", "(\(S)I)V", [vm.jstr(h), .i(c.port)]))
            }
            d.m("getLocalSocketAddress()\(SADDR)") { vm, a in
                if let raw = conn(a[0]).raw { return try vm.callVirtual(raw, "getLocalSocketAddress", "()\(SADDR)") }
                return .null
            }
            d.m("getFileDescriptor$()Ljava/io/FileDescriptor;") { vm, a in
                if let raw = conn(a[0]).raw { return try vm.callVirtual(raw, "getFileDescriptor$", "()Ljava/io/FileDescriptor;") }
                return .null
            }
            d.m("getChannel()Ljava/nio/channels/SocketChannel;") { _, _ in .null }
            d.m("setSoTimeout(I)V") { vm, a in
                if a[1].int < 0 { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "timeout can't be negative") }
                conn(a[0]).soTimeout = a[1].int; return .void
            }
            d.m("getSoTimeout()I") { _, a in .i(conn(a[0]).soTimeout) }
            d.noop("setTcpNoDelay(Z)V", "setKeepAlive(Z)V", "setSoLinger(ZI)V", "setSendBufferSize(I)V", "setReceiveBufferSize(I)V",
                   "setTrafficClass(I)V", "setReuseAddress(Z)V", "setOOBInline(Z)V", "setPerformancePreferences(III)V",
                   "getKeepAlive()Z", "getReuseAddress()Z", "getOOBInline()Z", "getTrafficClass()I", "sendUrgentData(I)V")
            d.m("getTcpNoDelay()Z") { _, _ in .z(true) }
            d.m("getSoLinger()I") { _, _ in .i(-1) }
            d.m("getReceiveBufferSize()I") { _, _ in .i(65536) }
            d.m("getSendBufferSize()I") { _, _ in .i(65536) }
            d.m("toString()\(S)") { vm, a in
                let c = conn(a[0])
                return vm.jstr("SSLSocket[hostname=\(c.host ?? "null"), port=\(c.port), \(c.handshaken ? c.protocolName : "not connected")]")
            }

            // the SSLSocket API
            d.m("getSupportedCipherSuites()\(SA)") { vm, _ in .ref(try strings(vm, defaultSuites)) }
            d.m("getEnabledCipherSuites()\(SA)") { vm, a in .ref(try strings(vm, conn(a[0]).suites)) }
            d.m("setEnabledCipherSuites(\(SA))V") { vm, a in
                guard let list = stringList(a[1]) else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "suites == null") }
                conn(a[0]).suites = list; return .void
            }
            d.m("getSupportedProtocols()\(SA)") { vm, _ in .ref(try strings(vm, supportedProtocols)) }
            d.m("getEnabledProtocols()\(SA)") { vm, a in .ref(try strings(vm, conn(a[0]).protocols)) }
            d.m("setEnabledProtocols(\(SA))V") { vm, a in
                guard let list = stringList(a[1]) else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "protocols == null") }
                for p in list where !supportedProtocols.contains(p) && p != "SSLv3" {
                    throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "protocol \(p) is not supported")
                }
                conn(a[0]).protocols = list.filter { supportedProtocols.contains($0) }; return .void
            }
            d.m("setUseClientMode(Z)V") { vm, a in
                if !a[1].bool { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "TLS server mode is not available on iOS") }
                return .void
            }
            d.m("getUseClientMode()Z") { _, _ in .z(true) }
            d.m("setNeedClientAuth(Z)V") { _, a in conn(a[0]).needAuth = a[1].bool; return .void }
            d.m("getNeedClientAuth()Z") { _, a in .z(conn(a[0]).needAuth) }
            d.m("setWantClientAuth(Z)V") { _, a in conn(a[0]).wantAuth = a[1].bool; return .void }
            d.m("getWantClientAuth()Z") { _, a in .z(conn(a[0]).wantAuth) }
            d.m("setEnableSessionCreation(Z)V") { _, a in conn(a[0]).sessionCreation = a[1].bool; return .void }
            d.m("getEnableSessionCreation()Z") { _, a in .z(conn(a[0]).sessionCreation) }
            d.m("addHandshakeCompletedListener(\(HCL))V") { vm, a in
                guard let l = a[1].obj else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "listener is null") }
                conn(a[0]).listeners.append(l); return .void
            }
            d.m("removeHandshakeCompletedListener(\(HCL))V") { vm, a in
                let c = conn(a[0])
                guard let i = c.listeners.firstIndex(where: { $0 === a[1].obj }) else {
                    throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "listener is not registered")
                }
                c.listeners.remove(at: i); return .void
            }
            d.m("getSSLParameters()\(PARAMS)") { vm, a in
                let c = conn(a[0])
                return .ref(try parameters(vm, c.suites, c.protocols, c.alpn))
            }
            d.m("setSSLParameters(\(PARAMS))V") { vm, a in
                let c = conn(a[0])
                guard let p = a[1].obj else { return .void }
                if let s = stringList(try vm.callVirtual(p, "getCipherSuites", "()\(SA)")) { c.suites = s }
                if let s = stringList(try vm.callVirtual(p, "getProtocols", "()\(SA)")) { c.protocols = s.filter { supportedProtocols.contains($0) } }
                if let s = stringList(try vm.callVirtual(p, "getApplicationProtocols", "()\(SA)")) { c.alpn = s }
                c.needAuth = (try vm.callVirtual(p, "getNeedClientAuth", "()Z")).bool
                c.wantAuth = (try vm.callVirtual(p, "getWantClientAuth", "()Z")).bool
                return .void
            }
            d.m("getApplicationProtocol()\(S)") { vm, a in
                let c = conn(a[0])
                return c.handshaken ? vm.jstr(c.selectedALPN ?? "") : .null
            }
            d.m("getHandshakeApplicationProtocol()\(S)") { _, _ in .null }
            // Conscrypt's own methods (OkHttp 3's AndroidPlatform finds them by reflection)
            d.m("setUseSessionTickets(Z)V") { _, _ in .void }
            d.m("setHostname(\(S))V") { vm, a in if let h = vm.str(a[1]) { conn(a[0]).host = h }; return .void }
            d.m("getHostname()\(S)") { vm, a in vm.jstr(conn(a[0]).host) }
            d.m("setAlpnProtocols([B)V") { _, a in
                guard let arr = a[1].obj as? JArray else { return .void }
                let b = arr.prims.map { UInt8(truncatingIfNeeded: $0) }
                var out: [String] = [], i = 0
                while i < b.count { let n = Int(b[i]); i += 1; guard i + n <= b.count else { break }; out.append(String(decoding: b[i..<i + n], as: UTF8.self)); i += n }
                conn(a[0]).alpn = out; return .void
            }
            d.m("setAlpnProtocols(\(SA))V") { _, a in conn(a[0]).alpn = stringList(a[1]) ?? []; return .void }
            d.m("getAlpnSelectedProtocol()[B") { vm, a in
                guard let p = conn(a[0]).selectedALPN, !p.isEmpty else { return .null }
                return .ref(try AndroidUtil.byteArray(vm, Array(p.utf8)))
            }
        }
    }

    // MARK: SSLSession

    private static func session(_ fw: Framework, _ SESS: String) {
        fw.define(SESSION, "Ljava/lang/Object;", interfaces: [SESS]) { d in
            d.peer = { SessionData() }
            func data(_ v: Value) -> SessionData { v.obj!.peer as! SessionData }
            d.m("getCipherSuite()\(S)") { vm, a in vm.jstr(data(a[0]).suite) }
            d.m("getProtocol()\(S)") { vm, a in vm.jstr(data(a[0]).protocolName) }
            d.m("getPeerHost()\(S)") { vm, a in vm.jstr(data(a[0]).host) }
            d.m("getPeerPort()I") { _, a in .i(data(a[0]).port) }
            d.m("getId()[B") { vm, a in .ref(try AndroidUtil.byteArray(vm, data(a[0]).id)) }
            d.m("getCreationTime()J") { _, a in .j(data(a[0]).created) }
            d.m("getLastAccessedTime()J") { _, a in .j(data(a[0]).created) }
            d.m("invalidate()V") { _, _ in .void }
            d.m("isValid()Z") { _, a in .z(data(a[0]).certs != nil) }
            d.m("getSessionContext()Ljavax/net/ssl/SSLSessionContext;") { _, _ in .null }
            d.m("getPacketBufferSize()I") { _, _ in .i(16709) }
            d.m("getApplicationBufferSize()I") { _, _ in .i(16384) }
            d.m("getPeerCertificates()[Ljava/security/cert/Certificate;") { vm, a in
                guard let c = data(a[0]).certs, c.length > 0 else {
                    throw try vm.javaException("Ljavax/net/ssl/SSLPeerUnverifiedException;", "peer not authenticated")
                }
                let copy = try vm.newArray("[\(X509)", c.length); copy.refs = c.refs
                return .ref(copy)
            }
            d.m("getPeerCertificateChain()[Ljavax/security/cert/X509Certificate;") { vm, _ in
                throw try vm.javaException("Ljava/lang/UnsupportedOperationException;", "javax.security.cert is deprecated")
            }
            d.m("getLocalCertificates()[Ljava/security/cert/Certificate;") { _, _ in .null }
            d.m("getLocalPrincipal()Ljava/security/Principal;") { _, _ in .null }
            d.m("getPeerPrincipal()Ljava/security/Principal;") { vm, a in
                guard let c = data(a[0]).certs?.refs.first ?? nil else {
                    throw try vm.javaException("Ljavax/net/ssl/SSLPeerUnverifiedException;", "peer not authenticated")
                }
                return try vm.callVirtual(c, "getSubjectX500Principal", "()Ljavax/security/auth/x500/X500Principal;")
            }
            d.m("putValue(\(S)Ljava/lang/Object;)V") { vm, a in if let k = vm.str(a[1]), let v = a[2].obj { data(a[0]).values[k] = v }; return .void }
            d.m("getValue(\(S))Ljava/lang/Object;") { vm, a in .ref(vm.str(a[1]).flatMap { data(a[0]).values[$0] }) }
            d.m("removeValue(\(S))V") { vm, a in if let k = vm.str(a[1]) { data(a[0]).values[k] = nil }; return .void }
            d.m("getValueNames()\(SA)") { vm, a in .ref(try strings(vm, Array(data(a[0]).values.keys))) }
            d.m("toString()\(S)") { vm, a in vm.jstr("Session(\(data(a[0]).protocolName)|\(data(a[0]).suite))") }
        }
    }

    private static func sessionObject(_ vm: VM, _ c: Conn) throws -> JObject {
        if let s = c.session { return s }
        let o = try vm.new(SESSION)
        let d = o.peer as! SessionData
        d.host = c.host; d.port = c.port
        if c.handshaken {
            d.protocolName = c.protocolName; d.suite = c.suiteName
            d.certs = try certificates(vm, c.chain)
            d.id = (0..<32).map { _ in UInt8.random(in: 0...255) }
            c.session = o
        }
        return o
    }

    // MARK: streams

    private static func streams(_ fw: Framework) {
        fw.define(IN, "Ljava/io/InputStream;") { d in
            func conn(_ v: Value) -> Conn { v.obj!.peer as! Conn }
            d.m("read()I") { vm, a in
                let one = try vm.newArray("[B", 1)
                let n = try read(vm, conn(a[0]), one, 0, 1)
                return .i(n <= 0 ? -1 : Int32(UInt8(truncatingIfNeeded: one.prims[0])))
            }
            d.m("read([BII)I") { vm, a in
                guard let arr = a[1].obj as? JArray else { throw try vm.npe("buffer") }
                let off = Int(a[2].int), len = Int(a[3].int)
                guard off >= 0, len >= 0, off + len <= arr.length else { throw try vm.javaException("Ljava/lang/IndexOutOfBoundsException;") }
                if len == 0 { return .i(0) }
                return .i(Int32(try read(vm, conn(a[0]), arr, off, len)))
            }
            d.m("available()I") { _, a in
                let c = conn(a[0]); c.cond.lock(); defer { c.cond.unlock() }
                return .i(Int32(c.buffer.count - c.head))
            }
            d.m("close()V") { vm, a in try close(vm, conn(a[0])); return .void }
        }
        fw.define(OUT, "Ljava/io/OutputStream;") { d in
            func conn(_ v: Value) -> Conn { v.obj!.peer as! Conn }
            d.m("write(I)V") { vm, a in try write(vm, conn(a[0]), [UInt8(truncatingIfNeeded: a[1].int)]); return .void }
            d.m("write([BII)V") { vm, a in
                guard let arr = a[1].obj as? JArray else { throw try vm.npe("buffer") }
                let off = Int(a[2].int), len = Int(a[3].int)
                guard off >= 0, len >= 0, off + len <= arr.length else { throw try vm.javaException("Ljava/lang/IndexOutOfBoundsException;") }
                try write(vm, conn(a[0]), arr.prims[off..<off + len].map { UInt8(truncatingIfNeeded: $0) })
                return .void
            }
            d.m("flush()V") { _, _ in .void }
            d.m("close()V") { vm, a in try close(vm, conn(a[0])); return .void }
        }
    }

    // MARK: the connection

    private static let queue = DispatchQueue(label: "apknative.tls", qos: .userInitiated, attributes: .concurrent)

    private static func handshake(_ vm: VM, _ socket: JObject) throws {
        let c = socket.peer as! Conn
        if c.handshaken { return }
        if let e = c.handshakeError { throw e }
        if c.closed { throw try vm.javaException("Ljava/net/SocketException;", "Socket is closed") }
        guard let host = c.host, c.port > 0, let port = NWEndpoint.Port(rawValue: UInt16(truncatingIfNeeded: c.port)) else {
            throw try vm.javaException("Ljava/net/SocketException;", "Socket is not connected")
        }
        do {
            try open(vm, c, host, port)
            try verify(vm, c, socket)
        } catch let e as JavaException {
            c.handshakeError = e
            try? close(vm, c)
            throw e
        }
        c.handshaken = true
        if !c.listeners.isEmpty {
            let session = try sessionObject(vm, c)
            let ev = try construct(vm, "Ljavax/net/ssl/HandshakeCompletedEvent;", "(Ljavax/net/ssl/SSLSocket;Ljavax/net/ssl/SSLSession;)V", [.ref(socket), .ref(session)])
            for l in c.listeners { try vm.callVirtual(l, "handshakeCompleted", "(Ljavax/net/ssl/HandshakeCompletedEvent;)V", [.ref(ev)]) }
        }
    }

    private static func version(_ p: String) -> tls_protocol_version_t? {
        switch p { case "TLSv1": return .TLSv10; case "TLSv1.1": return .TLSv11; case "TLSv1.2": return .TLSv12; case "TLSv1.3": return .TLSv13; default: return nil }
    }

    /// TCP + TLS to host:port on Network.framework; returns once the handshake finished (the VM lock is released meanwhile).
    private static func open(_ vm: VM, _ c: Conn, _ host: String, _ port: NWEndpoint.Port) throws {
        let tls = NWProtocolTLS.Options()
        let so = tls.securityProtocolOptions
        let versions = c.protocols.compactMap(version)
        guard let lo = versions.min(by: { $0.rawValue < $1.rawValue }), let hi = versions.max(by: { $0.rawValue < $1.rawValue }) else {
            throw try vm.javaException("Ljavax/net/ssl/SSLHandshakeException;", "No appropriate protocol (protocol is disabled or cipher suites are inappropriate)")
        }
        sec_protocol_options_set_min_tls_protocol_version(so, lo)
        sec_protocol_options_set_max_tls_protocol_version(so, hi)
        for p in c.alpn where !p.isEmpty { sec_protocol_options_add_tls_application_protocol(so, p) }
        // the chain is judged after the handshake, on the Java thread (the app's TrustManager may be Java code)
        sec_protocol_options_set_verify_block(so, { [weak c] _, trust, complete in
            let t = sec_trust_copy_ref(trust).takeRetainedValue()
            var err: CFError?
            let ok = SecTrustEvaluateWithError(t, &err)
            let chain = (SecTrustCopyCertificateChain(t) as? [SecCertificate] ?? []).map { SecCertificateCopyData($0) as Data }
            if let c {
                c.cond.lock()
                c.trusted = ok; c.chain = chain
                c.trustMessage = err.map { CFErrorCopyDescription($0) as String }
                c.cond.unlock()
            }
            complete(true)
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let timeout = c.soTimeout > 0 ? Double(c.soTimeout) / 1000 : 60
        tcp.connectionTimeout = max(1, Int(timeout.rounded(.up)))
        let nw = NWConnection(host: NWEndpoint.Host(host), port: port, using: NWParameters(tls: tls, tcp: tcp))
        nw.stateUpdateHandler = { [weak c] state in
            guard let c else { return }
            c.cond.lock()
            switch state {
            case .ready: c.ready = true
            case .failed(let e): if c.failure == nil { c.failure = e }
            case .waiting(let e): if !c.ready, c.failure == nil { c.failure = e; nw.cancel() }
            case .cancelled: c.eof = true
            default: break
            }
            c.cond.broadcast()
            c.cond.unlock()
        }
        c.cond.lock(); c.nw = nw; c.cond.unlock()
        nw.start(queue: queue)

        var timedOut = false
        Net.unlocked(vm) {
            c.cond.lock()
            let deadline = Date().addingTimeInterval(max(timeout, 10))
            while !c.ready && c.failure == nil && !c.closed {
                if !c.cond.wait(until: deadline) { timedOut = true; break }
            }
            c.cond.unlock()
        }
        if timedOut { nw.cancel(); throw try vm.javaException("Ljava/net/SocketTimeoutException;", "SSL handshake timed out") }
        if c.closed && !c.ready { throw try vm.javaException("Ljava/net/SocketException;", "Socket closed") }
        if let e = c.failure, !c.ready { throw try javaError(vm, e, host, during: true) }

        if let md = nw.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata {
            let sm = md.securityProtocolMetadata
            let v = sec_protocol_metadata_get_negotiated_tls_protocol_version(sm)
            c.protocolName = v == .TLSv13 ? "TLSv1.3" : v == .TLSv12 ? "TLSv1.2" : v == .TLSv11 ? "TLSv1.1" : "TLSv1"
            let suite = sec_protocol_metadata_get_negotiated_tls_ciphersuite(sm).rawValue
            c.suiteName = suiteNames[suite] ?? (c.protocolName == "TLSv1.3" ? "TLS_AES_128_GCM_SHA256" : "TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256")
            if let p = sec_protocol_metadata_get_negotiated_protocol(sm) { c.selectedALPN = String(cString: p) }
        }
        pump(c)
    }

    /// The trust decision: the app's own TrustManager when SSLContext.init got one (or a factory with KeyStore anchors),
    /// otherwise the iOS evaluation Network.framework made for the host.
    private static func verify(_ vm: VM, _ c: Conn, _ socket: JObject) throws {
        let custom = c.trustManager.flatMap { tm -> JObject? in
            if tm.cls.name == TM, (tm.peer as? TrustData)?.anchors == nil { return nil }
            return tm
        }
        guard let tm = custom else {
            if !c.trusted {
                throw try vm.javaException("Ljavax/net/ssl/SSLHandshakeException;",
                                           "java.security.cert.CertPathValidatorException: Trust anchor for certification path not found. (\(c.trustMessage ?? "untrusted"))")
            }
            return
        }
        let chain = try certificates(vm, c.chain)
        let auth = c.protocolName == "TLSv1.3" ? "GENERIC" : c.suiteName.contains("ECDHE_RSA") ? "ECDHE_RSA"
            : c.suiteName.contains("ECDHE_ECDSA") ? "ECDHE_ECDSA" : "RSA"
        do {
            if let ext = try? vm.cls("Ljavax/net/ssl/X509ExtendedTrustManager;"), tm.cls.isSubclass(of: ext) {
                try vm.callVirtual(tm, "checkServerTrusted", "([\(X509)\(S)Ljava/net/Socket;)V", [.ref(chain), vm.jstr(auth), .ref(socket)])
            } else {
                try vm.callVirtual(tm, "checkServerTrusted", "([\(X509)\(S))V", [.ref(chain), vm.jstr(auth)])
            }
        } catch let e as JavaException {
            let msg = (try? vm.toJavaString(e.obj)) ?? "certificate rejected"
            let wrapped = try vm.javaException("Ljavax/net/ssl/SSLHandshakeException;", msg)
            _ = try? vm.callVirtual(wrapped.obj, "initCause", "(Ljava/lang/Throwable;)Ljava/lang/Throwable;", [.ref(e.obj)])
            throw wrapped
        }
    }

    /// Keeps reading from the connection into the buffer (paused while it holds 4 MB the app has not read).
    private static func pump(_ c: Conn) {
        guard let nw = c.nw else { return }
        nw.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak c] data, _, complete, error in
            guard let c else { return }
            c.cond.lock()
            if let data, !data.isEmpty { c.buffer.append(contentsOf: data) }
            if complete { c.eof = true }
            if let error, c.failure == nil { c.failure = error }
            let more = !complete && error == nil && !c.closed
            if more && c.buffer.count - c.head > 4 << 20 { c.paused = true }
            c.cond.broadcast()
            c.cond.unlock()
            if more && !c.paused { pump(c) }
        }
    }

    private static func read(_ vm: VM, _ c: Conn, _ arr: JArray, _ off: Int, _ len: Int) throws -> Int {
        if !c.handshaken, let s = socketOf(c) { try handshake(vm, s) }
        if !c.handshaken {
            if let e = c.handshakeError { throw e }
            throw try vm.javaException("Ljava/net/SocketException;", "Socket is not connected")
        }
        var chunk: [UInt8] = []
        var timedOut = false, closed = false, failure: Error?, resume = false
        Net.unlocked(vm) {
            c.cond.lock()
            let deadline = Date().addingTimeInterval(c.soTimeout > 0 ? Double(c.soTimeout) / 1000 : 1e7)
            while c.head == c.buffer.count && !c.eof && c.failure == nil && !c.closed {
                if !c.cond.wait(until: deadline) { timedOut = true; break }
            }
            if c.head < c.buffer.count {
                let n = min(len, c.buffer.count - c.head)
                chunk = Array(c.buffer[c.head..<c.head + n]); c.head += n
                if c.head == c.buffer.count { c.buffer.removeAll(keepingCapacity: true); c.head = 0 }
                else if c.head > 1 << 20 { c.buffer.removeFirst(c.head); c.head = 0 }
                if c.paused && c.buffer.count - c.head < 1 << 20 { c.paused = false; resume = true }
            } else if c.closed { closed = true }
            else if let e = c.failure { failure = e }
            c.cond.unlock()
        }
        if resume { pump(c) }
        if !chunk.isEmpty {
            for (i, b) in chunk.enumerated() { arr.prims[off + i] = Int64(Int8(bitPattern: b)) }
            return chunk.count
        }
        if timedOut { throw try vm.javaException("Ljava/net/SocketTimeoutException;", "Read timed out") }
        if closed { throw try vm.javaException("Ljava/net/SocketException;", "Socket closed") }
        if let failure { throw try javaError(vm, failure, c.host ?? "", during: false) }
        return -1
    }

    private static func write(_ vm: VM, _ c: Conn, _ bytes: [UInt8]) throws {
        if !c.handshaken, let s = socketOf(c) { try handshake(vm, s) }
        if c.closed { throw try vm.javaException("Ljava/net/SocketException;", "Socket closed") }
        guard let nw = c.nw, c.handshaken else { throw try vm.javaException("Ljava/net/SocketException;", "Socket is not connected") }
        if bytes.isEmpty { return }
        let done = DispatchSemaphore(value: 0)
        var failure: NWError?
        nw.send(content: Data(bytes), completion: .contentProcessed { e in failure = e; done.signal() })
        Net.unlocked(vm) { done.wait() }
        if c.closed { throw try vm.javaException("Ljava/net/SocketException;", "Socket closed") }
        if let failure { throw try javaError(vm, failure, c.host ?? "", during: false) }
    }

    private static func close(_ vm: VM, _ c: Conn) throws {
        if c.closed { return }
        c.shutdown()
        if c.rawFD >= 0 { registryLock.lock(); byRawFD[c.rawFD] = nil; registryLock.unlock() }
        if c.autoClose, let raw = c.raw { _ = try? vm.callVirtual(raw, "close", "()V") }
    }

    /// The TlsSocket owning `c` (the streams only know the connection).
    private static func socketOf(_ c: Conn) -> JObject? { c.owner }

    private static func connect(_ vm: VM, _ c: Conn, _ addr: JObject?) throws {
        guard let addr else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "connect: The address can't be null") }
        if c.host != nil { throw try vm.javaException("Ljava/net/SocketException;", "Already connected") }
        c.host = vm.str(try vm.callVirtual(addr, "getHostString", "()\(S)"))
        c.port = try vm.callVirtual(addr, "getPort", "()I").int
    }

    private static func javaError(_ vm: VM, _ e: Error, _ host: String, during handshake: Bool) throws -> JavaException {
        if let nw = e as? NWError {
            switch nw {
            case .tls(let status):
                let text = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
                return try vm.javaException(handshake ? "Ljavax/net/ssl/SSLHandshakeException;" : "Ljavax/net/ssl/SSLException;", text)
            case .dns:
                return try vm.javaException("Ljava/net/UnknownHostException;", "Unable to resolve host \"\(host)\": No address associated with hostname")
            case .posix(let code):
                let text = String(cString: strerror(code.rawValue))
                switch code {
                case .ECONNREFUSED, .EHOSTUNREACH, .ENETUNREACH, .ENETDOWN:
                    return try vm.javaException("Ljava/net/ConnectException;", "Failed to connect to \(host): \(text)")
                case .ETIMEDOUT: return try vm.javaException("Ljava/net/SocketTimeoutException;", handshake ? "connect timed out" : "Read timed out")
                case .ECONNRESET: return try vm.javaException("Ljava/net/SocketException;", "Connection reset")
                case .ECANCELED: return try vm.javaException("Ljava/net/SocketException;", "Socket closed")
                default: return try vm.javaException("Ljava/net/SocketException;", text)
                }
            default: break
            }
        }
        return try vm.javaException("Ljava/net/SocketException;", e.localizedDescription)
    }

    // MARK: helpers

    private static func newSocket(_ vm: VM, _ factory: JObject?, _ host: String?, _ port: Int32) throws -> JObject {
        let cls = try vm.cls(SOCKET), s = try vm.new(cls)
        if let m = try vm.cls("Ljavax/net/ssl/SSLSocket;").methods["<init>()V"] { _ = try vm.invoke(m, [.ref(s)]) }
        let c = s.peer as! Conn
        c.owner = s
        c.host = host; c.port = port
        c.trustManager = (factory?.peer as? CtxData)?.trustManager
        return s
    }

    private static func hostOf(_ vm: VM, _ ia: JObject?) throws -> String? {
        guard let ia else { return nil }
        return vm.str(try vm.callVirtual(ia, "getHostAddress", "()\(S)"))
    }

    private static func provider(_ vm: VM) throws -> JObject? {
        if let p = vm.singletons["tls-provider"] { return p }
        let c = try vm.cls(PROVIDER), o = try vm.new(c)
        guard let m = try vm.cls("Ljava/security/Provider;").methods["<init>(\(S)D\(S))V"] else { return nil }
        do { _ = try vm.invoke(m, [.ref(o), vm.jstr("AppleTLS"), .d(1.0), vm.jstr("TLS on Network.framework")]) } catch { return nil }
        vm.singletons["tls-provider"] = o
        return o
    }

    private static func context(_ vm: VM, _ protocolName: String) throws -> JObject {
        let c = try vm.cls("Ljavax/net/ssl/SSLContext;"), o = try vm.new(c), spi = try vm.new(SPI)
        guard let m = c.methods["<init>(Ljavax/net/ssl/SSLContextSpi;Ljava/security/Provider;\(S))V"] else { throw VMFailure.unimplemented("SSLContext.<init>") }
        _ = try vm.invoke(m, [.ref(o), .ref(spi), .ref(try provider(vm)), .ref(vm.string(protocolName))])
        return o
    }

    private static func initContext(_ vm: VM, _ ctx: JObject, _ tm: JObject?) throws {
        try vm.callVirtual(ctx, "init", "([Ljavax/net/ssl/KeyManager;[Ljavax/net/ssl/TrustManager;Ljava/security/SecureRandom;)V", [.null, .null, .null])
    }

    private static func defaultContext(_ vm: VM) throws -> JObject {
        if let c = vm.singletons["tls-default-context"] { return c }
        let c = try context(vm, "Default")
        try initContext(vm, c, nil)
        vm.singletons["tls-default-context"] = c
        return c
    }

    private static func parameters(_ vm: VM, _ suites: [String], _ protocols: [String], _ alpn: [String]) throws -> JObject {
        let p = try construct(vm, "Ljavax/net/ssl/SSLParameters;", "(\(SA)\(SA))V", [.ref(try strings(vm, suites)), .ref(try strings(vm, protocols))])
        try vm.callVirtual(p, "setApplicationProtocols", "(\(SA))V", [.ref(try strings(vm, alpn))])
        return p
    }

    static func construct(_ vm: VM, _ cls: String, _ desc: String, _ args: [Value]) throws -> JObject {
        let c = try vm.cls(cls), o = try vm.new(c)
        guard let m = c.methods["<init>" + desc] else { throw VMFailure.unimplemented("\(c.javaName).<init>\(desc)") }
        _ = try vm.invoke(m, [.ref(o)] + args)
        return o
    }

    private static func strings(_ vm: VM, _ list: [String]) throws -> JArray {
        let arr = try vm.newArray(SA, list.count)
        for (i, s) in list.enumerated() { arr.refs[i] = vm.string(s) }
        return arr
    }
    private static func stringList(_ v: Value) -> [String]? { (v.obj as? JArray)?.refs.map { ($0 as? JString)?.value ?? "" } }

    private static func asList(_ vm: VM, _ arr: JObject?) throws -> Value {
        try vm.callStatic(try vm.cls("Ljava/util/Arrays;"), "asList", "([Ljava/lang/Object;)Ljava/util/List;", [.ref(arr)])
    }

    /// X509Certificate[] for DER certificates, parsed by the platform's pure-Java sun.security.x509.X509CertImpl.
    static func certificates(_ vm: VM, _ ders: [Data]) throws -> JArray {
        let arr = try vm.newArray("[\(X509)", ders.count)
        for (i, der) in ders.enumerated() {
            arr.refs[i] = try construct(vm, "Lsun/security/x509/X509CertImpl;", "([B)V", [.ref(try AndroidUtil.byteArray(vm, [UInt8](der)))])
        }
        return arr
    }

    /// TlsTrustManager.checkServerTrusted: the chain evaluated by iOS (its trust store, or the factory's KeyStore anchors).
    private static func evaluate(_ vm: VM, _ tm: JObject?, _ chain: JArray?, host: String?) throws {
        guard let chain, chain.length > 0 else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "null or zero-length certificate chain") }
        var certs: [SecCertificate] = []
        for o in chain.refs {
            guard let o, let der = try vm.callVirtual(o, "getEncoded", "()[B").obj as? JArray,
                  let sc = SecCertificateCreateWithData(nil, Data(der.prims.map { UInt8(truncatingIfNeeded: $0) }) as CFData) else {
                throw try vm.javaException("Ljava/security/cert/CertificateException;", "unparseable certificate")
            }
            certs.append(sc)
        }
        let policy = host.map { SecPolicyCreateSSL(true, $0 as CFString) } ?? SecPolicyCreateBasicX509()
        var trust: SecTrust?
        guard SecTrustCreateWithCertificates(certs as CFArray, policy, &trust) == errSecSuccess, let trust else {
            throw try vm.javaException("Ljava/security/cert/CertificateException;", "cannot evaluate the chain")
        }
        if let anchors = (tm?.peer as? TrustData)?.anchors {
            let roots = anchors.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
            SecTrustSetAnchorCertificates(trust, roots as CFArray)
            SecTrustSetAnchorCertificatesOnly(trust, true)
        }
        var ok = false, message: String?
        Net.unlocked(vm) {
            var err: CFError?
            ok = SecTrustEvaluateWithError(trust, &err)
            message = err.map { CFErrorCopyDescription($0) as String }
        }
        if !ok {
            throw try vm.javaException("Ljava/security/cert/CertificateException;",
                                       "java.security.cert.CertPathValidatorException: Trust anchor for certification path not found. (\(message ?? "untrusted"))")
        }
    }
}

extension Tls.Conn {
    /// Ends the connection from any thread: wakes readers and writers, cancels the Network.framework side.
    func shutdown() {
        cond.lock()
        closed = true
        let n = nw
        cond.broadcast()
        cond.unlock()
        n?.cancel()
    }
}
