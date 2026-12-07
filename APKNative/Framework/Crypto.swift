import Foundation
import CryptoKit

/// MessageDigest and Mac on CryptoKit: on Android they come from Conscrypt (libjavacrypto.so, BoringSSL), which
/// cannot run here, and the platform's trimmed BouncyCastle has no SHA-2. getInstance answers the common
/// algorithms with the Swift classes below; any other name goes on to the providers (BouncyCastle).
enum Crypto {
    static let DIGEST = "Lapknative/Digest;", MAC_SPI = "Lapknative/MacSpi;"

    /// Running hash state (value types, so clone() copies it).
    enum Hash {
        case md5(Insecure.MD5), sha1(Insecure.SHA1), sha256(SHA256), sha384(SHA384), sha512(SHA512)
        init?(_ name: String) {
            switch name.uppercased().replacingOccurrences(of: "-", with: "") {
            case "MD5": self = .md5(Insecure.MD5())
            case "SHA1", "SHA": self = .sha1(Insecure.SHA1())
            case "SHA256": self = .sha256(SHA256())
            case "SHA384": self = .sha384(SHA384())
            case "SHA512": self = .sha512(SHA512())
            default: return nil
            }
        }
        var length: Int { switch self { case .md5: 16; case .sha1: 20; case .sha256: 32; case .sha384: 48; case .sha512: 64 } }
        mutating func update(_ b: [UInt8]) {
            switch self {
            case .md5(var h): h.update(data: b); self = .md5(h)
            case .sha1(var h): h.update(data: b); self = .sha1(h)
            case .sha256(var h): h.update(data: b); self = .sha256(h)
            case .sha384(var h): h.update(data: b); self = .sha384(h)
            case .sha512(var h): h.update(data: b); self = .sha512(h)
            }
        }
        func finish() -> [UInt8] {
            switch self {
            case .md5(let h): Array(h.finalize())
            case .sha1(let h): Array(h.finalize())
            case .sha256(let h): Array(h.finalize())
            case .sha384(let h): Array(h.finalize())
            case .sha512(let h): Array(h.finalize())
            }
        }
    }
    final class DigestState { var name = "SHA-256"; var hash = Hash("SHA-256")! }
    final class MacState { var name = ""; var key: [UInt8]?; var data: [UInt8] = [] }

    static func register(_ fw: Framework) {
        let S = "Ljava/lang/String;", MD = "Ljava/security/MessageDigest;", PROV = "Ljava/security/Provider;", MAC = "Ljavax/crypto/Mac;"
        fw.overlay(MD) { d in
            for sig in ["getInstance(\(S))\(MD)", "getInstance(\(S)\(S))\(MD)", "getInstance(\(S)\(PROV))\(MD)"] {
                d.s(sig) { vm, a in
                    let name = vm.str(a[0]) ?? ""
                    guard let h = Hash(name) else {
                        // not ours: the providers' lookup (original bytecode of getInstance(String,Provider) etc. is gone,
                        // so answer as Android does for an unknown name)
                        throw try vm.javaException("Ljava/security/NoSuchAlgorithmException;", "\(name) MessageDigest not available")
                    }
                    let c = try vm.cls(DIGEST), o = try vm.new(c)
                    if let m = try vm.cls(MD).methods["<init>(\(S))V"] { _ = try vm.invoke(m, [.ref(o), vm.jstr(name)]) }
                    let st = o.peer as! DigestState
                    st.name = name; st.hash = h
                    return .ref(o)
                }
            }
        }
        fw.define(DIGEST, MD, interfaces: ["Ljava/lang/Cloneable;"]) { d in
            d.peer = { DigestState() }
            func st(_ v: Value) -> DigestState { v.obj!.peer as! DigestState }
            d.m("engineUpdate(B)V") { _, a in st(a[0]).hash.update([UInt8(truncatingIfNeeded: a[1].int)]); return .void }
            d.m("engineUpdate([BII)V") { vm, a in
                guard let arr = a[1].obj as? JArray else { throw try vm.npe("input") }
                let off = Int(a[2].int), n = Int(a[3].int)
                st(a[0]).hash.update(arr.prims[off..<off + n].map { UInt8(truncatingIfNeeded: $0) })
                return .void
            }
            d.m("engineDigest()[B") { vm, a in
                let s = st(a[0]); let out = s.hash.finish(); s.hash = Hash(s.name)!
                return .ref(try AndroidUtil.byteArray(vm, out))
            }
            d.m("engineDigest([BII)I") { vm, a in
                let s = st(a[0]); let out = s.hash.finish(); s.hash = Hash(s.name)!
                guard let arr = a[1].obj as? JArray, Int(a[3].int) >= out.count else {
                    throw try vm.javaException("Ljava/security/DigestException;", "partial digests not returned")
                }
                for (i, b) in out.enumerated() { arr.prims[Int(a[2].int) + i] = Int64(Int8(bitPattern: b)) }
                return .i(Int32(out.count))
            }
            d.m("engineReset()V") { _, a in let s = st(a[0]); s.hash = Hash(s.name)!; return .void }
            d.m("engineGetDigestLength()I") { _, a in .i(Int32(st(a[0]).hash.length)) }
            d.m("clone()Ljava/lang/Object;") { vm, a in
                let src = a[0].obj!, o = try vm.new(src.cls)
                o.prims = src.prims; o.refs = src.refs
                let s = DigestState(); s.name = st(a[0]).name; s.hash = st(a[0]).hash
                o.peer = s
                return .ref(o)
            }
        }

        // Mac: HmacMD5 / HmacSHA1 / HmacSHA256 / HmacSHA384 / HmacSHA512
        fw.overlay(MAC) { d in
            for sig in ["getInstance(\(S))\(MAC)", "getInstance(\(S)\(S))\(MAC)", "getInstance(\(S)\(PROV))\(MAC)"] {
                d.s(sig) { vm, a in
                    let name = vm.str(a[0]) ?? ""
                    guard name.uppercased().hasPrefix("HMAC"), Hash(String(name.dropFirst(4))) != nil else {
                        throw try vm.javaException("Ljava/security/NoSuchAlgorithmException;", "\(name) Mac not available")
                    }
                    let spi = try vm.new(MAC_SPI)
                    (spi.peer as! MacState).name = String(name.dropFirst(4))
                    let c = try vm.cls(MAC), o = try vm.new(c)
                    guard let m = c.methods["<init>(Ljavax/crypto/MacSpi;\(PROV)\(S))V"] else { throw VMFailure.unimplemented("Mac.<init>") }
                    _ = try vm.invoke(m, [.ref(o), .ref(spi), .null, vm.jstr(name)])
                    return .ref(o)
                }
            }
        }
        fw.define(MAC_SPI, "Ljavax/crypto/MacSpi;", interfaces: ["Ljava/lang/Cloneable;"]) { d in
            d.peer = { MacState() }
            func st(_ v: Value) -> MacState { v.obj!.peer as! MacState }
            d.m("engineGetMacLength()I") { _, a in .i(Int32(Hash(st(a[0]).name)!.length)) }
            d.m("engineInit(Ljava/security/Key;Ljava/security/spec/AlgorithmParameterSpec;)V") { vm, a in
                guard let k = a[1].obj, let enc = try vm.callVirtual(k, "getEncoded", "()[B").obj as? JArray else {
                    throw try vm.javaException("Ljava/security/InvalidKeyException;", "key has no encoding")
                }
                st(a[0]).key = enc.prims.map { UInt8(truncatingIfNeeded: $0) }; st(a[0]).data = []
                return .void
            }
            d.m("engineUpdate(B)V") { _, a in st(a[0]).data.append(UInt8(truncatingIfNeeded: a[1].int)); return .void }
            d.m("engineUpdate([BII)V") { vm, a in
                guard let arr = a[1].obj as? JArray else { throw try vm.npe("input") }
                let off = Int(a[2].int), n = Int(a[3].int)
                st(a[0]).data += arr.prims[off..<off + n].map { UInt8(truncatingIfNeeded: $0) }
                return .void
            }
            d.m("engineDoFinal()[B") { vm, a in
                let s = st(a[0])
                guard let k = s.key else { throw try vm.javaException("Ljava/lang/IllegalStateException;", "MAC not initialized") }
                let key = SymmetricKey(data: k)
                let out: [UInt8]
                switch s.name.uppercased().replacingOccurrences(of: "-", with: "") {
                case "MD5": out = Array(HMAC<Insecure.MD5>.authenticationCode(for: s.data, using: key))
                case "SHA1", "SHA": out = Array(HMAC<Insecure.SHA1>.authenticationCode(for: s.data, using: key))
                case "SHA384": out = Array(HMAC<SHA384>.authenticationCode(for: s.data, using: key))
                case "SHA512": out = Array(HMAC<SHA512>.authenticationCode(for: s.data, using: key))
                default: out = Array(HMAC<SHA256>.authenticationCode(for: s.data, using: key))
                }
                s.data = []
                return .ref(try AndroidUtil.byteArray(vm, out))
            }
            d.m("engineReset()V") { _, a in st(a[0]).data = []; return .void }
            d.m("clone()Ljava/lang/Object;") { vm, a in
                let src = a[0].obj!, o = try vm.new(src.cls)
                let s = MacState(); s.name = st(a[0]).name; s.key = st(a[0]).key; s.data = st(a[0]).data
                o.peer = s
                return .ref(o)
            }
        }
    }
}
