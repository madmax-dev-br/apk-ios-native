import Foundation
import UIKit
import CoreText

/// android.graphics.fonts (Font, FontFamily, FontStyle), Typeface.CustomFallbackBuilder and android.graphics.ColorSpace.
/// A font file from res/font or assets is registered with CoreText and drawn by its PostScript name.
enum Fonts {
    static let FONT = "Landroid/graphics/fonts/Font;", FB = "Landroid/graphics/fonts/Font$Builder;",
               FAM = "Landroid/graphics/fonts/FontFamily;", FAMB = "Landroid/graphics/fonts/FontFamily$Builder;",
               STYLE = "Landroid/graphics/fonts/FontStyle;", CFB = "Landroid/graphics/Typeface$CustomFallbackBuilder;"

    final class FontModel: PropBag {
        var name: String?          // PostScript name once registered
        var weight: Int32 = 400, slant: Int32 = 0
        var props: [String: Value] = [:]
    }
    final class FamilyModel: PropBag { var fonts: [JObject] = []; var props: [String: Value] = [:] }

    private static var registered = [String: String]()   // source key -> PostScript name

    /// Registers the font bytes (once per source) and gives its PostScript name.
    static func register(_ key: String, _ bytes: [UInt8]) -> String? {
        if let n = registered[key] { return n }
        guard let provider = CGDataProvider(data: Data(bytes) as CFData), let cg = CGFont(provider),
              let ps = cg.postScriptName as String? else { return nil }
        var err: Unmanaged<CFError>?
        if !CTFontManagerRegisterGraphicsFont(cg, &err) {
            // Already registered (same font from another source) is fine; anything else still lets UIFont try the name.
            err?.release()
        }
        registered[key] = ps
        return ps
    }

    static func register(_ fw: Framework) {
        let O = "Ljava/lang/Object;", S = "Ljava/lang/String;", T = Graphics.TYPEFACE
        func font(_ v: Value) -> FontModel? { v.obj?.peer as? FontModel }
        func fam(_ v: Value) -> FamilyModel? { v.obj?.peer as? FamilyModel }

        fw.define(STYLE, O) { d in
            d.peer = { FontModel() }
            d.m("<init>()V") { _, _ in .void }
            d.m("<init>(II)V") { _, a in font(a[0])?.weight = a[1].int; font(a[0])?.slant = a[2].int; return .void }
            d.m("getWeight()I") { _, a in .i(font(a[0])?.weight ?? 400) }
            d.m("getSlant()I") { _, a in .i(font(a[0])?.slant ?? 0) }
        }
        AndroidViewExtras.lenientClasses.insert(STYLE)

        fw.define(FONT, O) { d in
            d.peer = { FontModel() }
            d.m("getStyle()\(STYLE)") { vm, a in
                let s = try vm.new(STYLE)
                (s.peer as? FontModel)?.weight = font(a[0])?.weight ?? 400; (s.peer as? FontModel)?.slant = font(a[0])?.slant ?? 0
                return .ref(s)
            }
            d.m("getTtcIndex()I") { _, _ in .i(0) }
        }
        AndroidViewExtras.lenientClasses.insert(FONT)

        fw.define(FB, O) { d in
            d.peer = { FontModel() }
            func load(_ vm: VM, _ o: Value, _ key: String, _ bytes: [UInt8]?) throws {
                guard let bytes, let ps = register(key, bytes) else {
                    throw try vm.javaException("Ljava/io/IOException;", "fonte não carregada: \(key)")
                }
                font(o)?.name = ps
            }
            d.m("<init>(Landroid/content/res/Resources;I)V") { vm, a in
                let res = vm.apk.resources
                guard let v = res.resolve(UInt32(bitPattern: a[2].int)), v.type == ResValue.TYPE_STRING, let path = res.stringValue(v) else {
                    throw try vm.javaException("Ljava/io/IOException;", "recurso de fonte não encontrado")
                }
                try load(vm, a[0], path, try? vm.apk.archive.read(path))
                return .void
            }
            d.m("<init>(Landroid/content/res/AssetManager;\(S))V") { vm, a in
                let name = vm.str(a[2]) ?? ""
                try load(vm, a[0], "assets/" + name, try? vm.apk.archive.read("assets/" + name))
                return .void
            }
            d.m("<init>(Ljava/io/File;)V") { vm, a in
                let path = a[1].obj.flatMap { try? vm.callVirtual($0, "getAbsolutePath", "()\(S)") }.flatMap { vm.str($0) } ?? ""
                try load(vm, a[0], path, (try? Data(contentsOf: URL(fileURLWithPath: path))).map { [UInt8]($0) })
                return .void
            }
            d.m("<init>(Landroid/graphics/fonts/Font;)V") { _, a in
                if let src = font(a[1]), let m = font(a[0]) { m.name = src.name; m.weight = src.weight; m.slant = src.slant }
                return .void
            }
            d.m("setWeight(I)\(FB)") { _, a in font(a[0])?.weight = a[1].int; return a[0] }
            d.m("setSlant(I)\(FB)") { _, a in font(a[0])?.slant = a[1].int; return a[0] }
            for sig in ["setTtcIndex(I)", "setFontVariationSettings(\(S))", "setFontVariationSettings([Landroid/graphics/fonts/FontVariationAxis;)"] {
                d.m(sig + FB) { _, a in a[0] }
            }
            d.m("build()\(FONT)") { vm, a in
                let f = try vm.new(FONT), m = f.peer as! FontModel, b = font(a[0])!
                m.name = b.name; m.weight = b.weight; m.slant = b.slant
                return .ref(f)
            }
        }

        fw.define(FAM, O) { d in
            d.peer = { FamilyModel() }
            d.m("getSize()I") { _, a in .i(Int32(fam(a[0])?.fonts.count ?? 0)) }
            d.m("getFont(I)\(FONT)") { _, a in .ref(fam(a[0])?.fonts[Int(a[1].int)]) }
        }
        fw.define(FAMB, O) { d in
            d.peer = { FamilyModel() }
            d.m("<init>(\(FONT))V") { _, a in if let f = a[1].obj { fam(a[0])?.fonts = [f] }; return .void }
            d.m("addFont(\(FONT))\(FAMB)") { _, a in if let f = a[1].obj { fam(a[0])?.fonts.append(f) }; return a[0] }
            d.m("build()\(FAM)") { vm, a in
                let f = try vm.new(FAM); (f.peer as? FamilyModel)?.fonts = fam(a[0])?.fonts ?? []; return .ref(f)
            }
        }

        fw.define(CFB, O) { d in
            d.peer = { FamilyModel() }
            d.m("<init>(\(FAM))V") { _, a in fam(a[0])?.fonts = fam(a[1])?.fonts ?? []; return .void }
            d.m("setStyle(\(STYLE))\(CFB)") { _, a in fam(a[0])?.props["style"] = a[1]; return a[0] }
            d.m("setSystemFallback(\(S))\(CFB)") { _, a in a[0] }
            d.m("addCustomFallback(\(FAM))\(CFB)") { _, a in a[0] }
            d.m("build()\(T)") { vm, a in
                let b = fam(a[0])!
                let want = (b.props["style"]?.obj?.peer as? FontModel) ?? FontModel()
                // the family's font closest to the wanted weight and slant
                let models = b.fonts.compactMap { $0.peer as? FontModel }
                let best = models.min { x, y in
                    abs(x.weight - want.weight) + (x.slant == want.slant ? 0 : 1000) < abs(y.weight - want.weight) + (y.slant == want.slant ? 0 : 1000)
                }
                let o = try vm.new(T), m = o.peer as! Graphics.TypefaceModel
                m.family = "font"; m.fontName = best?.name; m.weight = want.weight
                m.style = (want.weight >= 600 ? 1 : 0) | (want.slant != 0 ? 2 : 0)
                return .ref(o)
            }
        }

        colorSpace(fw)
    }

    // MARK: ColorSpace

    static let CS = "Landroid/graphics/ColorSpace;", NAMED = "Landroid/graphics/ColorSpace$Named;",
               MODEL = "Landroid/graphics/ColorSpace$Model;", RGB = "Landroid/graphics/ColorSpace$Rgb;"
    static let named = ["SRGB", "LINEAR_SRGB", "EXTENDED_SRGB", "LINEAR_EXTENDED_SRGB", "BT709", "BT2020", "DCI_P3", "DISPLAY_P3",
                        "NTSC_1953", "SMPTE_C", "ADOBE_RGB", "PRO_PHOTO_RGB", "ACES", "ACESCG", "CIE_XYZ", "CIE_LAB", "BT2020_HLG", "BT2020_PQ"]

    final class SpaceModel: PropBag { var id: Int32 = 0; var props: [String: Value] = [:] }

    /// The color space objects, one per Named constant. Drawing is in sRGB whatever the space says.
    static func space(_ vm: VM, _ id: Int32) throws -> JObject {
        let key = "colorspace:\(id)"
        if let o = vm.singletons[key] { return o }
        let o = try vm.new(id == 14 || id == 15 ? CS : RGB)
        (o.peer as? SpaceModel)?.id = id
        vm.singletons[key] = o
        return o
    }

    private static func colorSpace(_ fw: Framework) {
        let S = "Ljava/lang/String;"
        fw.enumeration(NAMED, named)
        fw.enumeration(MODEL, ["RGB", "XYZ", "LAB", "CMYK"])
        func sp(_ v: Value) -> SpaceModel? { v.obj?.peer as? SpaceModel }
        fw.define(CS, "Ljava/lang/Object;") { d in
            d.peer = { SpaceModel() }
            d.s("get(\(NAMED))\(CS)") { vm, a in
                guard let n = a[0].obj else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "named == null") }
                let ord = try vm.callVirtual(n, "ordinal", "()I").int
                return .ref(try space(vm, ord))
            }
            d.s("get(I)\(CS)") { vm, a in .ref(try space(vm, a[0].int)) }
            d.s("match([FLandroid/graphics/ColorSpace$Rgb$TransferParameters;)\(CS)") { vm, _ in .ref(try space(vm, 0)) }
            d.m("getId()I") { _, a in .i(sp(a[0])?.id ?? 0) }
            d.m("getName()\(S)") { vm, a in vm.jstr(named[Int(sp(a[0])?.id ?? 0)].lowercased()) }
            d.m("isSrgb()Z") { _, a in .z(sp(a[0])?.id == 0) }
            d.m("isWideGamut()Z") { _, a in .z([5, 6, 7, 10, 11, 12, 13, 16, 17].contains(sp(a[0])?.id ?? 0)) }
            d.m("getComponentCount()I") { _, _ in .i(3) }
            d.m("getModel()\(MODEL)") { vm, a in
                let c = try vm.cls(MODEL); try vm.ensureInit(c)
                let id = sp(a[0])?.id ?? 0
                return .ref(c.staticRefs[id == 14 ? 1 : id == 15 ? 2 : 0])
            }
            d.m("getMinValue(I)F") { _, _ in .f(0) }
            d.m("getMaxValue(I)F") { _, _ in .f(1) }
            d.m("equals(Ljava/lang/Object;)Z") { _, a in .z(a[0].obj === a[1].obj) }
            d.m("hashCode()I") { _, a in .i(sp(a[0])?.id ?? 0) }
            d.m("toString()\(S)") { vm, a in vm.jstr(named[Int(sp(a[0])?.id ?? 0)]) }
        }
        AndroidViewExtras.lenientClasses.insert(CS)
        fw.define(RGB, CS) { d in
            d.m("getTransferParameters()Landroid/graphics/ColorSpace$Rgb$TransferParameters;") { _, _ in .null }
            d.m("getWhitePoint()[F") { vm, _ in
                let arr = try vm.newArray("[F", 2)
                for (i, f) in [Float(0.3127), 0.3290].enumerated() { arr.prims[i] = Int64(Int32(bitPattern: f.bitPattern)) }
                return .ref(arr)
            }
            d.m("getPrimaries()[F") { vm, _ in
                let arr = try vm.newArray("[F", 6)
                for (i, f) in [Float(0.64), 0.33, 0.30, 0.60, 0.15, 0.06].enumerated() { arr.prims[i] = Int64(Int32(bitPattern: f.bitPattern)) }
                return .ref(arr)
            }
        }
        AndroidViewExtras.lenientClasses.insert(RGB)
    }
}
