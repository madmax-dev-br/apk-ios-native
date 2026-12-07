import Foundation

/// Pure static helpers of framework classes this runtime does not otherwise carry. Obfuscators (DexGuard) call them as
/// opaque predicates in class initializers, so they must answer exactly as AOSP (android-13.0.0_r1) does. Ported from
/// apk-browser-lab's src/system-services-host.js.
enum PlatformStatics {
    static func register(_ fw: Framework) {
        // android.widget.ExpandableListView packed positions (ExpandableListView.java)
        let VALUE_NULL: Int64 = 0x0000_0000_FFFF_FFFF
        let MASK_TYPE = Int64(bitPattern: 0x8000_0000_0000_0000), MASK_GROUP: Int64 = 0x7FFF_FFFF_0000_0000, MASK_CHILD: Int64 = 0x0000_0000_FFFF_FFFF
        fw.define("Landroid/widget/ExpandableListView;", "Landroid/widget/ListView;") { d in
            d.statics = [("PACKED_POSITION_TYPE_GROUP", "I"), ("PACKED_POSITION_TYPE_CHILD", "I"), ("PACKED_POSITION_TYPE_NULL", "I"),
                         ("PACKED_POSITION_VALUE_NULL", "J"), ("CHILD_INDICATOR_INHERIT", "I")]
            d.staticInit = { _, c in c.staticPrims = [0, 1, 2, VALUE_NULL, -1] }
            d.s("getPackedPositionType(J)I") { _, a in
                let p = a[0].long
                return .i(p == VALUE_NULL ? 2 : (p & MASK_TYPE) == MASK_TYPE ? 1 : 0)
            }
            d.s("getPackedPositionGroup(J)I") { _, a in
                let p = a[0].long
                return .i(p == VALUE_NULL ? -1 : Int32(truncatingIfNeeded: (p & MASK_GROUP) >> 32))
            }
            d.s("getPackedPositionChild(J)I") { _, a in
                let p = a[0].long
                if p == VALUE_NULL || (p & MASK_TYPE) != MASK_TYPE { return .i(-1) }
                return .i(Int32(truncatingIfNeeded: p & MASK_CHILD))
            }
            d.s("getPackedPositionForChild(II)J") { _, a in
                .j(MASK_TYPE | ((Int64(a[0].int) & 0x7FFF_FFFF) << 32) | (Int64(a[1].int) & 0xFFFF_FFFF))
            }
            d.s("getPackedPositionForGroup(I)J") { _, a in .j((Int64(a[0].int) & 0x7FFF_FFFF) << 32) }
        }

        // android.telephony.cdma.CdmaCellLocation.convertQuartSecToDecDegrees (CdmaCellLocation.java)
        fw.define("Landroid/telephony/cdma/CdmaCellLocation;", "Landroid/telephony/CellLocation;") { d in
            d.s("convertQuartSecToDecDegrees(I)D") { vm, a in
                let q = a[0].int
                if q < -2_592_000 || q > 2_592_000 {
                    throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "Invalid coordiante value:\(q)")
                }
                return .d(Double(q) / (3600 * 4))
            }
        }
    }
}
