import Foundation
import UIKit
import ImageIO

/// android.graphics.BitmapFactory (and its Options) on ImageIO / UIKit: byte arrays, streams, files and resources.
enum BitmapFactories {
    static let BF = "Landroid/graphics/BitmapFactory;", OPT = "Landroid/graphics/BitmapFactory$Options;"

    static func register(_ fw: Framework) {
        let O = "Ljava/lang/Object;", S = "Ljava/lang/String;", B = Graphics.BITMAP
        fw.define(OPT, O) { d in
            d.fields = [("inJustDecodeBounds", "Z"), ("inSampleSize", "I"), ("inPreferredConfig", "Landroid/graphics/Bitmap$Config;"),
                        ("inPreferredColorSpace", "Landroid/graphics/ColorSpace;"), ("inMutable", "Z"), ("inScaled", "Z"),
                        ("inDensity", "I"), ("inTargetDensity", "I"), ("inScreenDensity", "I"), ("inBitmap", B),
                        ("inPremultiplied", "Z"), ("inDither", "Z"), ("inPurgeable", "Z"), ("inInputShareable", "Z"),
                        ("inPreferQualityOverSpeed", "Z"), ("inTempStorage", "[B"), ("mCancel", "Z"),
                        ("outWidth", "I"), ("outHeight", "I"), ("outMimeType", S), ("outConfig", "Landroid/graphics/Bitmap$Config;"),
                        ("outColorSpace", "Landroid/graphics/ColorSpace;")]
            d.m("<init>()V") { _, a in
                a[0].obj?.setInt("inSampleSize", 1); a[0].obj?.setBool("inScaled", true); a[0].obj?.setBool("inPremultiplied", true)
                return .void
            }
            d.m("requestCancelDecode()V") { _, a in a[0].obj?.setBool("mCancel", true); return .void }
        }

        fw.define(BF, O) { d in
            d.m("<init>()V") { _, _ in .void }
            d.s("decodeByteArray([BII)\(B)") { vm, a in try decode(vm, bytes(a[0], a[1].int, a[2].int), nil) }
            d.s("decodeByteArray([BII\(OPT))\(B)") { vm, a in try decode(vm, bytes(a[0], a[1].int, a[2].int), a[3].obj) }
            d.s("decodeStream(Ljava/io/InputStream;)\(B)") { vm, a in try decode(vm, try stream(vm, a[0]), nil) }
            d.s("decodeStream(Ljava/io/InputStream;Landroid/graphics/Rect;\(OPT))\(B)") { vm, a in try decode(vm, try stream(vm, a[0]), a[2].obj) }
            d.s("decodeFile(\(S))\(B)") { vm, a in try decode(vm, file(vm.str(a[0])), nil) }
            d.s("decodeFile(\(S)\(OPT))\(B)") { vm, a in try decode(vm, file(vm.str(a[0])), a[1].obj) }
            d.s("decodeFileDescriptor(Ljava/io/FileDescriptor;)\(B)") { vm, a in try decode(vm, fd(a[0]), nil) }
            d.s("decodeFileDescriptor(Ljava/io/FileDescriptor;Landroid/graphics/Rect;\(OPT))\(B)") { vm, a in try decode(vm, fd(a[0]), a[2].obj) }
            d.s("decodeResource(Landroid/content/res/Resources;I)\(B)") { vm, a in try decode(vm, resource(vm, a[1].int), nil) }
            d.s("decodeResource(Landroid/content/res/Resources;I\(OPT))\(B)") { vm, a in try decode(vm, resource(vm, a[1].int), a[2].obj) }
            d.s("decodeResourceStream(Landroid/content/res/Resources;Landroid/util/TypedValue;Ljava/io/InputStream;Landroid/graphics/Rect;\(OPT))\(B)") { vm, a in
                try decode(vm, try stream(vm, a[2]), a[4].obj)
            }
        }
    }

    private static func bytes(_ v: Value, _ off: Int32, _ len: Int32) -> Data? {
        guard let arr = v.obj as? JArray else { return nil }
        let o = Int(off), n = Int(len)
        guard o >= 0, n >= 0, o + n <= arr.prims.count else { return nil }
        return Data(arr.prims[o..<(o + n)].map { UInt8(truncatingIfNeeded: $0) })
    }

    /// Reads the whole stream through its Java read([B)I.
    private static func stream(_ vm: VM, _ v: Value) throws -> Data? {
        guard let s = v.obj else { return nil }
        let buf = try vm.newArray("[B", 16384)
        var out = Data()
        while true {
            let n = try vm.callVirtual(s, "read", "([B)I", [.ref(buf)]).int
            if n < 0 { break }
            if n == 0 { continue }
            out.append(contentsOf: buf.prims[0..<Int(n)].map { UInt8(truncatingIfNeeded: $0) })
        }
        return out
    }

    private static func file(_ path: String?) -> Data? { path.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) } }

    private static func fd(_ v: Value) -> Data? {
        let n = Posix.fd(v)
        guard n >= 0 else { return nil }
        let h = FileHandle(fileDescriptor: n, closeOnDealloc: false)
        let cur = lseek(n, 0, SEEK_CUR)
        lseek(n, 0, SEEK_SET)
        let data = try? h.readToEnd()
        lseek(n, cur, SEEK_SET)
        return data
    }

    private static func resource(_ vm: VM, _ id: Int32) -> Data? {
        let res = vm.apk.resources
        guard let v = res.resolve(UInt32(bitPattern: id)), v.type == ResValue.TYPE_STRING, let path = res.stringValue(v),
              let b = try? vm.apk.archive.read(path) else { return nil }
        return Data(b)
    }

    private static func mime(_ src: CGImageSource) -> String? {
        guard let t = CGImageSourceGetType(src) as String? else { return nil }
        switch t {
        case "public.png": return "image/png"
        case "public.jpeg": return "image/jpeg"
        case "org.webmproject.webp": return "image/webp"
        case "com.compuserve.gif": return "image/gif"
        case "public.heic", "public.heif": return "image/heif"
        default: return "image/" + (t.split(separator: ".").last.map(String.init) ?? "unknown")
        }
    }

    /// Decodes `data` as BitmapFactory does: bounds only when asked, inSampleSize as a power-of-two reduction.
    private static func decode(_ vm: VM, _ data: Data?, _ opts: JObject?) throws -> Value {
        if let o = opts { o.setInt("outWidth", -1); o.setInt("outHeight", -1); o.setRef("outMimeType", nil) }
        guard let data else { return .null }
        var sample = Int(opts?.int("inSampleSize") ?? 1)
        if sample < 1 { sample = 1 }
        let boundsOnly = opts.map { $0.int("inJustDecodeBounds") != 0 } ?? false
        // ImageIO works on Swift data only: decode with the VM lock released (Coil/Glide decode on worker threads,
        // so other Java threads, the UI one included, run meanwhile), and decode now rather than at first draw
        var size: (Int, Int)?, mimeType: String?, image: CGImage?
        Net.unlocked(vm) {
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  var w = props[kCGImagePropertyPixelWidth] as? Int, var h = props[kCGImagePropertyPixelHeight] as? Int else { return }
            if let orient = props[kCGImagePropertyOrientation] as? Int, orient >= 5 { swap(&w, &h) }
            var p = 1; while p * 2 <= sample { p *= 2 }
            let ow = max(1, w / p), oh = max(1, h / p)
            size = (ow, oh); mimeType = mime(src)
            if boundsOnly { return }
            let thumbOpts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                              kCGImageSourceThumbnailMaxPixelSize: max(ow, oh), kCGImageSourceShouldCacheImmediately: true]
            let full: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
            image = (p == 1 ? CGImageSourceCreateImageAtIndex(src, 0, full as CFDictionary) : nil)
                ?? CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
        }
        guard let (ow, oh) = size else { return .null }
        if let o = opts {
            o.setInt("outWidth", Int32(ow)); o.setInt("outHeight", Int32(oh))
            o.setRef("outMimeType", mimeType.map { vm.string($0) })
            if boundsOnly { return .null }
        }
        guard let cg = image else { return .null }
        let b = try vm.new(Graphics.BITMAP)
        (b.peer as? Graphics.BitmapModel)?.set(UIImage(cgImage: cg), width: Int32(ow), height: Int32(oh))
        return .ref(b)
    }
}
