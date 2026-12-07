import Foundation

/// Dates and their text: OpenJDK's Date / Calendar / GregorianCalendar (libcore.dex) on time zones that iOS answers
/// (an IOSTimeZone subclass with the real DST rules), and java.text's DateFormat / SimpleDateFormat / NumberFormat /
/// DecimalFormat on Foundation's formatters (ICU patterns read the same as Java's).
enum JavaTime {
    static let TZ = "Ljava/util/TimeZone;", IOSTZ = "Lapknative/IOSTimeZone;", DATE = "Ljava/util/Date;",
               LOCALE = "Ljava/util/Locale;", S = "Ljava/lang/String;", O = "Ljava/lang/Object;"
    static let FORMAT = "Ljava/text/Format;", DF = "Ljava/text/DateFormat;", SDF = "Ljava/text/SimpleDateFormat;",
               NF = "Ljava/text/NumberFormat;", DECF = "Ljava/text/DecimalFormat;", DFS = "Ljava/text/DecimalFormatSymbols;",
               SB = "Ljava/lang/StringBuffer;", FP = "Ljava/text/FieldPosition;", PP = "Ljava/text/ParsePosition;"

    static func register(_ fw: Framework) {
        // OpenJDK's class-data-sharing archive: never present here, so every query says "not in use"
        fw.define("Ljdk/internal/misc/CDS;", O) { d in
            d.s("initializeFromArchive(Ljava/lang/Class;)V") { _, _ in .void }
            for m in ["isDumpingClassList()Z", "isDumpingArchive()Z", "isSharingEnabled()Z", "isDumpingStaticArchive()Z",
                      "isDumpingDynamicArchive()Z", "isDumping()Z", "isUsingArchive()Z"] { d.s(m) { _, _ in .z(false) } }
            d.s("getRandomSeedForDumping()J") { _, _ in .j(0) }
            d.s("defineArchivedModules(Ljava/lang/ClassLoader;Ljava/lang/ClassLoader;)V") { _, _ in .void }
            d.s("logLambdaFormInvoker(\(S))V") { _, _ in .void }
        }
        // JDK's cached copies of system properties, read from the VM's table
        fw.define("Ljdk/internal/util/StaticProperty;", O) { d in
            let props: [(String, String)] = [
                ("javaHome", "java.home"), ("userHome", "user.home"), ("userDir", "user.dir"), ("userName", "user.name"),
                ("javaLibraryPath", "java.library.path"), ("sunBootLibraryPath", "sun.boot.library.path"),
                ("jdkSerialFilter", "jdk.serialFilter"), ("jdkSerialFilterFactory", "jdk.serialFilterFactory"),
                ("javaIoTmpDir", "java.io.tmpdir"), ("nativeEncoding", "native.encoding"), ("fileEncoding", "file.encoding"),
                ("javaPropertiesDate", "java.properties.date"), ("sunJnuEncoding", "sun.jnu.encoding"),
                ("javaLocaleUseOldISOCodes", "java.locale.useOldISOCodes"), ("osName", "os.name"), ("osArch", "os.arch"),
                ("osVersion", "os.version"), ("userLanguage", "user.language"), ("userScript", "user.script"),
                ("userCountry", "user.country"), ("userVariant", "user.variant"), ("userExtensions", "user.extensions"),
                ("fileSeparator", "file.separator"), ("pathSeparator", "path.separator"), ("lineSeparator", "line.separator")]
            for (m, key) in props {
                d.s("\(m)()\(S)") { vm, _ in
                    if let v = vm.systemProperties[key] { return vm.jstr(v) }
                    switch key {
                    case "java.locale.useOldISOCodes", "user.script", "user.variant", "user.extensions": return vm.jstr("")
                    case "file.encoding", "native.encoding", "sun.jnu.encoding": return vm.jstr("UTF-8")
                    default: return .null
                    }
                }
            }
        }
        timeZones(fw)
        calendar(fw)
        dateFormats(fw)
        numberFormats(fw)
    }

    // MARK: Date <-> milliseconds

    static func millis(_ vm: VM, _ date: JObject) throws -> Int64 { try vm.callVirtual(date, "getTime", "()J").long }
    static func newDate(_ vm: VM, _ ms: Int64) throws -> JObject {
        let d = try vm.new(DATE); try vm.callVirtual(d, "<init>", "(J)V", [.j(ms)]); return d
    }
    static func foundationLocale(_ vm: VM, _ v: Value) throws -> Foundation.Locale {
        guard let l = v.obj else { return .current }
        let tag = vm.str(try vm.callVirtual(l, "toLanguageTag", "()\(S)")) ?? "en-US"
        return Foundation.Locale(identifier: tag)
    }

    // MARK: TimeZone

    static func timeZone(_ vm: VM, _ tz: Foundation.TimeZone) throws -> JObject {
        let o = try vm.new(IOSTZ)
        o.peer = Box(tz)
        try vm.callVirtual(o, "setID", "(\(S))V", [vm.jstr(tz.identifier)])
        return o
    }
    static func zone(_ v: Value) -> Foundation.TimeZone? { (v.obj?.peer as? Box<Foundation.TimeZone>)?.value }
    /// A Java TimeZone object as a Foundation zone (IOSTimeZone directly; others by ID or raw offset).
    static func foundationZone(_ vm: VM, _ v: Value) throws -> Foundation.TimeZone {
        if let z = zone(v) { return z }
        guard let o = v.obj else { return .current }
        if let id = vm.str(try vm.callVirtual(o, "getID", "()\(S)")), let z = Foundation.TimeZone(identifier: id) { return z }
        let raw = try vm.callVirtual(o, "getRawOffset", "()I").int
        return Foundation.TimeZone(secondsFromGMT: Int(raw / 1000)) ?? .current
    }
    static func parseZone(_ id: String) -> Foundation.TimeZone? {
        if let z = Foundation.TimeZone(identifier: id) { return z }
        // GMT+h, GMT+hh:mm, GMT-hhmm
        guard id.hasPrefix("GMT"), id.count > 4 else { return id == "UTC" || id == "GMT" ? Foundation.TimeZone(secondsFromGMT: 0) : nil }
        let sign = id.dropFirst(3).first == "-" ? -1 : 1
        let digits = id.dropFirst(4).replacingOccurrences(of: ":", with: "")
        guard let n = Int(digits) else { return nil }
        let (h, m) = digits.count <= 2 ? (n, 0) : (n / 100, n % 100)
        return Foundation.TimeZone(secondsFromGMT: sign * (h * 3600 + m * 60))
    }

    private static func timeZones(_ fw: Framework) {
        var defaultZone: JObject?
        func defaultRef(_ vm: VM) throws -> JObject {
            if let z = defaultZone { return z }
            let z = try timeZone(vm, .current); defaultZone = z; return z
        }
        fw.overlay(TZ) { d in
            d.s("getDefault()\(TZ)") { vm, _ in try vm.callVirtual(try defaultRef(vm), "clone", "()\(O)") }
            d.s("getDefaultRef()\(TZ)") { vm, _ in .ref(try defaultRef(vm)) }
            d.s("setDefault(\(TZ))V") { _, a in defaultZone = a[0].obj; return .void }
            d.s("getTimeZone(\(S))\(TZ)") { vm, a in
                .ref(try timeZone(vm, parseZone(vm.str(a[0]) ?? "GMT") ?? Foundation.TimeZone(secondsFromGMT: 0)!))
            }
            d.s("getTimeZone(\(S)Z)\(TZ)") { vm, a in
                guard let z = parseZone(vm.str(a[0]) ?? "") else { return a[1].bool ? .ref(try timeZone(vm, Foundation.TimeZone(secondsFromGMT: 0)!)) : .null }
                return .ref(try timeZone(vm, z))
            }
            d.s("getAvailableIDs()[\(S)") { vm, _ in
                let ids = Foundation.TimeZone.knownTimeZoneIdentifiers
                let arr = try vm.newArray("[\(S)", ids.count)
                for (i, id) in ids.enumerated() { arr.refs[i] = vm.string(id) }
                return .ref(arr)
            }
            d.s("getAvailableIDs(I)[\(S)") { vm, a in
                let now = Date()
                let ids = Foundation.TimeZone.knownTimeZoneIdentifiers.filter {
                    guard let z = Foundation.TimeZone(identifier: $0) else { return false }
                    return Int32((z.secondsFromGMT(for: now) - Int(z.daylightSavingTimeOffset(for: now))) * 1000) == a[0].int
                }
                let arr = try vm.newArray("[\(S)", ids.count)
                for (i, id) in ids.enumerated() { arr.refs[i] = vm.string(id) }
                return .ref(arr)
            }
        }
        fw.define(IOSTZ, TZ) { d in
            d.peer = { Box(Foundation.TimeZone.current) }
            func z(_ v: Value) -> Foundation.TimeZone { zone(v) ?? .current }
            d.noop("<init>()V", "setRawOffset(I)V")
            d.m("getOffset(J)I") { _, a in .i(Int32(z(a[0]).secondsFromGMT(for: Date(timeIntervalSince1970: Double(a[1].long) / 1000)) * 1000)) }
            d.m("getOffset(IIIIII)I") { _, a in
                // era, year, month (0-based), day, dayOfWeek, millis in day: the offset in effect at that local wall time
                var c = DateComponents()
                c.year = a[1].int == 0 ? 1 - Int(a[2].int) : Int(a[2].int); c.month = Int(a[3].int) + 1; c.day = Int(a[4].int)
                var cal = Calendar(identifier: .gregorian); cal.timeZone = Foundation.TimeZone(secondsFromGMT: 0)!
                let utc = (cal.date(from: c) ?? Date()).addingTimeInterval(Double(a[6].int) / 1000)
                let tz = z(a[0])
                return .i(Int32(tz.secondsFromGMT(for: utc.addingTimeInterval(-Double(tz.secondsFromGMT(for: utc))))) * 1000)
            }
            d.m("getRawOffset()I") { _, a in
                let now = Date(), tz = z(a[0])
                return .i(Int32((tz.secondsFromGMT(for: now) - Int(tz.daylightSavingTimeOffset(for: now))) * 1000))
            }
            d.m("useDaylightTime()Z") { _, a in .z(z(a[0]).nextDaylightSavingTimeTransition != nil) }
            d.m("observesDaylightTime()Z") { _, a in .z(z(a[0]).nextDaylightSavingTimeTransition != nil) }
            d.m("inDaylightTime(\(DATE))Z") { vm, a in
                .z(z(a[0]).isDaylightSavingTime(for: Date(timeIntervalSince1970: Double(try millis(vm, a[1].obj!)) / 1000)))
            }
            d.m("getDSTSavings()I") { _, a in
                let tz = z(a[0])
                guard let next = tz.nextDaylightSavingTimeTransition else { return .i(0) }
                let off = max(tz.daylightSavingTimeOffset(for: next.addingTimeInterval(86_400)), tz.daylightSavingTimeOffset(for: Date()))
                return .i(Int32(off * 1000 == 0 ? 3_600_000 : off * 1000))
            }
            d.m("getDisplayName(ZI\(LOCALE))\(S)") { vm, a in
                let style: Foundation.TimeZone.NameStyle = a[2].int == 0 ? (a[1].bool ? .shortDaylightSaving : .shortStandard) : (a[1].bool ? .daylightSaving : .standard)
                return vm.jstr(z(a[0]).localizedName(for: style, locale: try foundationLocale(vm, a[3])) ?? z(a[0]).identifier)
            }
            d.m("hasSameRules(\(TZ))Z") { vm, a in
                guard a[1].obj != nil else { return .z(false) }
                return .z(z(a[0]) == (try foundationZone(vm, a[1])))
            }
            d.m("clone()\(O)") { vm, a in .ref(try timeZone(vm, z(a[0]))) }
        }
    }

    // MARK: Calendar: locale data without the JDK's locale providers

    private static func calendar(_ fw: Framework) {
        fw.overlay("Ljava/util/Calendar;") { d in
            d.s("createCalendar(\(TZ)\(LOCALE))Ljava/util/Calendar;") { vm, a in
                let c = try vm.new("Ljava/util/GregorianCalendar;")
                try vm.callVirtual(c, "<init>", "(\(TZ)\(LOCALE))V", [a[0], a[1]])
                return .ref(c)
            }
            d.m("setWeekCountData(\(LOCALE))V") { vm, a in
                var cal = Foundation.Calendar(identifier: .gregorian)
                cal.locale = try foundationLocale(vm, a[1])
                a[0].obj!.setInt("firstDayOfWeek", Int32(cal.firstWeekday))
                a[0].obj!.setInt("minimalDaysInFirstWeek", Int32(cal.minimumDaysInFirstWeek))
                return .void
            }
            d.s("getAvailableLocales()[\(LOCALE)") { vm, _ in .ref(try vm.newArray("[\(LOCALE)", 0)) }
        }
    }

    // MARK: DateFormat / SimpleDateFormat

    final class DateFormatPeer {
        let f = DateFormatter()
        var pattern: String
        init(pattern: String, locale: Foundation.Locale = .current) {
            self.pattern = pattern
            f.locale = locale; f.dateFormat = pattern; f.timeZone = .current; f.isLenient = true
        }
    }

    static func newDateFormat(_ vm: VM, dateStyle: Int32?, timeStyle: Int32?, locale: Foundation.Locale = .current) throws -> JObject {
        func style(_ s: Int32?) -> DateFormatter.Style {
            switch s { case nil: return .none; case 0: return .full; case 1: return .long; case 2: return .medium; default: return .short }
        }
        let tmp = DateFormatter()
        tmp.locale = locale; tmp.dateStyle = style(dateStyle); tmp.timeStyle = style(timeStyle)
        let o = try vm.new(SDF)
        o.peer = DateFormatPeer(pattern: tmp.dateFormat, locale: locale)
        return o
    }

    private static func dateFormats(_ fw: Framework) {
        fw.define(FORMAT, O, interfaces: ["Ljava/io/Serializable;", "Ljava/lang/Cloneable;"]) { d in
            d.noop("<init>()V")
            d.m("format(\(O))\(S)") { vm, a in
                let sb = try vm.new(SB); try vm.callVirtual(sb, "<init>", "()V")
                let pos = try vm.new(FP); try vm.callVirtual(pos, "<init>", "(I)V", [.i(0)])
                _ = try vm.callVirtual(a[0].obj!, "format", "(\(O)\(SB)\(FP))\(SB)", [a[1], .ref(sb), .ref(pos)])
                return .ref(vm.string(try vm.toJavaString(sb)))
            }
            d.m("parseObject(\(S))\(O)") { vm, a in
                try vm.callVirtual(a[0].obj!, "parse", "(\(S))\(O)", [a[1]])
            }
        }
        fw.define(DF, FORMAT) { d in
            d.statics = [("ERA_FIELD", "I"), ("YEAR_FIELD", "I"), ("MONTH_FIELD", "I"), ("DATE_FIELD", "I")]
            d.noop("<init>()V")
            for (name, date, time) in [("getDateInstance", true, false), ("getTimeInstance", false, true), ("getDateTimeInstance", true, true)] {
                let def: Int32 = 2   // MEDIUM
                if date && time {
                    d.s("\(name)()\(DF)") { vm, _ in .ref(try newDateFormat(vm, dateStyle: def, timeStyle: def)) }
                    d.s("\(name)(II)\(DF)") { vm, a in .ref(try newDateFormat(vm, dateStyle: a[0].int, timeStyle: a[1].int)) }
                    d.s("\(name)(II\(LOCALE))\(DF)") { vm, a in
                        .ref(try newDateFormat(vm, dateStyle: a[0].int, timeStyle: a[1].int, locale: try foundationLocale(vm, a[2])))
                    }
                } else {
                    d.s("\(name)()\(DF)") { vm, _ in .ref(try newDateFormat(vm, dateStyle: date ? def : nil, timeStyle: time ? def : nil)) }
                    d.s("\(name)(I)\(DF)") { vm, a in .ref(try newDateFormat(vm, dateStyle: date ? a[0].int : nil, timeStyle: time ? a[0].int : nil)) }
                    d.s("\(name)(I\(LOCALE))\(DF)") { vm, a in
                        .ref(try newDateFormat(vm, dateStyle: date ? a[0].int : nil, timeStyle: time ? a[0].int : nil, locale: try foundationLocale(vm, a[1])))
                    }
                }
            }
            d.s("getInstance()\(DF)") { vm, _ in .ref(try newDateFormat(vm, dateStyle: 3, timeStyle: 3)) }
        }
        fw.define(SDF, DF) { d in
            d.peer = { DateFormatPeer(pattern: "M/d/yy, h:mm a") }
            func p(_ v: Value) -> DateFormatPeer { v.obj!.peer as! DateFormatPeer }
            func set(_ a: [Value], _ pattern: String, _ locale: Foundation.Locale = .current) -> Value {
                a[0].obj!.peer = DateFormatPeer(pattern: pattern, locale: locale); return .void
            }
            d.noop("<init>()V")
            d.m("<init>(\(S))V") { vm, a in set(a, vm.str(a[1]) ?? "") }
            d.m("<init>(\(S)\(LOCALE))V") { vm, a in set(a, vm.str(a[1]) ?? "", try foundationLocale(vm, a[2])) }
            d.m("<init>(\(S)Ljava/text/DateFormatSymbols;)V") { vm, a in set(a, vm.str(a[1]) ?? "") }
            d.m("format(\(DATE))\(S)") { vm, a in
                guard let date = a[1].obj else { throw try vm.npe("format(null)") }
                return vm.jstr(p(a[0]).f.string(from: Date(timeIntervalSince1970: Double(try millis(vm, date)) / 1000)))
            }
            d.m("format(\(O)\(SB)\(FP))\(SB)") { vm, a in
                guard let o = a[1].obj else { throw try vm.npe("format(null)") }
                let ms: Int64 = o.cls.name == "Ljava/lang/Long;" || o.cls.name == "Ljava/lang/Integer;" ? o.prims[0] : try millis(vm, o)
                let text = p(a[0]).f.string(from: Date(timeIntervalSince1970: Double(ms) / 1000))
                return try vm.callVirtual(a[2].obj!, "append", "(\(S))\(SB)", [vm.jstr(text)])
            }
            d.m("format(\(DATE)\(SB)\(FP))\(SB)") { vm, a in
                let text = p(a[0]).f.string(from: Date(timeIntervalSince1970: Double(try millis(vm, a[1].obj!)) / 1000))
                return try vm.callVirtual(a[2].obj!, "append", "(\(S))\(SB)", [vm.jstr(text)])
            }
            let parse: NativeFn = { vm, a in
                let text = vm.str(a[1]) ?? ""
                guard let date = p(a[0]).f.date(from: text) else {
                    let e = try vm.new("Ljava/text/ParseException;")
                    try vm.callVirtual(e, "<init>", "(\(S)I)V", [vm.jstr("Unparseable date: \"\(text)\""), .i(0)])
                    throw JavaException(obj: e)
                }
                return .ref(try newDate(vm, Int64((date.timeIntervalSince1970 * 1000).rounded())))
            }
            d.m("parse(\(S))\(DATE)", parse)
            d.m("parse(\(S))\(O)", parse)
            d.m("parse(\(S)\(PP))\(DATE)") { vm, a in
                let pos = a[2].obj!
                let start = Int(try vm.callVirtual(pos, "getIndex", "()I").int)
                let full = vm.str(a[1]) ?? ""
                let text = String(full.utf16.dropFirst(start)).map { $0 } ?? ""
                guard let date = p(a[0]).f.date(from: text) else {
                    try vm.callVirtual(pos, "setErrorIndex", "(I)V", [.i(Int32(start))]); return .null
                }
                try vm.callVirtual(pos, "setIndex", "(I)V", [.i(Int32(full.utf16.count))])
                return .ref(try newDate(vm, Int64((date.timeIntervalSince1970 * 1000).rounded())))
            }
            d.m("setTimeZone(\(TZ))V") { vm, a in p(a[0]).f.timeZone = try foundationZone(vm, a[1]); return .void }
            d.m("getTimeZone()\(TZ)") { vm, a in .ref(try timeZone(vm, p(a[0]).f.timeZone)) }
            d.m("setLenient(Z)V") { _, a in p(a[0]).f.isLenient = a[1].bool; return .void }
            d.m("isLenient()Z") { _, a in .z(p(a[0]).f.isLenient) }
            d.m("toPattern()\(S)") { vm, a in vm.jstr(p(a[0]).pattern) }
            d.m("toLocalizedPattern()\(S)") { vm, a in vm.jstr(p(a[0]).pattern) }
            d.m("applyPattern(\(S))V") { vm, a in let x = p(a[0]); x.pattern = vm.str(a[1]) ?? ""; x.f.dateFormat = x.pattern; return .void }
            d.m("applyLocalizedPattern(\(S))V") { vm, a in let x = p(a[0]); x.pattern = vm.str(a[1]) ?? ""; x.f.dateFormat = x.pattern; return .void }
            d.m("set2DigitYearStart(\(DATE))V") { vm, a in
                p(a[0]).f.twoDigitStartDate = Date(timeIntervalSince1970: Double(try millis(vm, a[1].obj!)) / 1000); return .void
            }
            d.m("setCalendar(Ljava/util/Calendar;)V") { vm, a in
                if let c = a[1].obj { p(a[0]).f.timeZone = try foundationZone(vm, try vm.callVirtual(c, "getTimeZone", "()\(TZ)")) }
                return .void
            }
            d.m("getCalendar()Ljava/util/Calendar;") { vm, a in
                let tz = try timeZone(vm, p(a[0]).f.timeZone)
                return try vm.callStatic(vm.cls("Ljava/util/Calendar;"), "getInstance", "(\(TZ))Ljava/util/Calendar;", [.ref(tz)])
            }
            d.m("clone()\(O)") { vm, a in
                let o = try vm.new(SDF); let x = p(a[0])
                let c = DateFormatPeer(pattern: x.pattern, locale: x.f.locale); c.f.timeZone = x.f.timeZone; c.f.isLenient = x.f.isLenient
                o.peer = c; return .ref(o)
            }
            d.m("equals(\(O))Z") { _, a in .z((a[1].obj?.peer as? DateFormatPeer)?.pattern == p(a[0]).pattern) }
            d.m("hashCode()I") { _, a in .i(AndroidFramework.javaHash(p(a[0]).pattern as String)) }
        }
    }

    // MARK: NumberFormat / DecimalFormat

    static func newNumberFormat(_ vm: VM, _ style: NumberFormatter.Style, _ locale: Foundation.Locale = .current, integer: Bool = false) throws -> JObject {
        let o = try vm.new(DECF)
        let f = NumberFormatter()
        f.locale = locale; f.numberStyle = style
        if integer { f.maximumFractionDigits = 0; f.roundingMode = .halfEven }
        if style == .decimal { f.maximumFractionDigits = integer ? 0 : 3 }
        o.peer = Box(f)
        return o
    }
    static func number(_ vm: VM, _ o: JObject) throws -> NSNumber {
        switch o.cls.name {
        case "Ljava/lang/Integer;", "Ljava/lang/Long;", "Ljava/lang/Short;", "Ljava/lang/Byte;": return NSNumber(value: o.prims[0])
        case "Ljava/lang/Double;": return NSNumber(value: Double(bitPattern: UInt64(bitPattern: o.prims[0])))
        case "Ljava/lang/Float;": return NSNumber(value: Float(bitPattern: UInt32(truncatingIfNeeded: o.prims[0])))
        default: return NSDecimalNumber(string: try vm.toJavaString(o))
        }
    }

    private static func numberFormats(_ fw: Framework) {
        fw.define(NF, FORMAT) { d in
            d.peer = { Box(NumberFormatter()) }
            func f(_ v: Value) -> NumberFormatter { (v.obj!.peer as! Box<NumberFormatter>).value }
            d.noop("<init>()V", "setCurrency(Ljava/util/Currency;)V")
            for (name, style, integer) in [("getInstance", NumberFormatter.Style.decimal, false), ("getNumberInstance", .decimal, false),
                                           ("getIntegerInstance", .decimal, true), ("getPercentInstance", .percent, false),
                                           ("getCurrencyInstance", .currency, false)] {
                d.s("\(name)()\(NF)") { vm, _ in .ref(try newNumberFormat(vm, style, integer: integer)) }
                d.s("\(name)(\(LOCALE))\(NF)") { vm, a in .ref(try newNumberFormat(vm, style, try foundationLocale(vm, a[0]), integer: integer)) }
            }
            d.m("format(J)\(S)") { vm, a in vm.jstr(f(a[0]).string(from: NSNumber(value: a[1].long))) }
            d.m("format(D)\(S)") { vm, a in vm.jstr(f(a[0]).string(from: NSNumber(value: a[1].double))) }
            d.m("format(\(O)\(SB)\(FP))\(SB)") { vm, a in
                guard let o = a[1].obj else { throw try vm.javaException("Ljava/lang/IllegalArgumentException;", "Cannot format null") }
                return try vm.callVirtual(a[2].obj!, "append", "(\(S))\(SB)", [vm.jstr(f(a[0]).string(from: try number(vm, o)))])
            }
            d.m("parse(\(S))Ljava/lang/Number;") { vm, a in
                let text = vm.str(a[1]) ?? ""
                guard let n = f(a[0]).number(from: text) else {
                    let e = try vm.new("Ljava/text/ParseException;")
                    try vm.callVirtual(e, "<init>", "(\(S)I)V", [vm.jstr("Unparseable number: \"\(text)\""), .i(0)])
                    throw JavaException(obj: e)
                }
                let d = n.doubleValue
                if d == d.rounded(), abs(d) < 9e18 { return .ref(try Reflection.box(vm, .j(Int64(d)), "J")) }
                return .ref(try Reflection.box(vm, .d(d), "D"))
            }
            d.m("setMaximumFractionDigits(I)V") { _, a in f(a[0]).maximumFractionDigits = Int(a[1].int); return .void }
            d.m("setMinimumFractionDigits(I)V") { _, a in f(a[0]).minimumFractionDigits = Int(a[1].int); return .void }
            d.m("setMaximumIntegerDigits(I)V") { _, a in f(a[0]).maximumIntegerDigits = Int(a[1].int); return .void }
            d.m("setMinimumIntegerDigits(I)V") { _, a in f(a[0]).minimumIntegerDigits = Int(a[1].int); return .void }
            d.m("getMaximumFractionDigits()I") { _, a in .i(Int32(f(a[0]).maximumFractionDigits)) }
            d.m("getMinimumFractionDigits()I") { _, a in .i(Int32(f(a[0]).minimumFractionDigits)) }
            d.m("getMaximumIntegerDigits()I") { _, a in .i(Int32(min(f(a[0]).maximumIntegerDigits, Int(Int32.max)))) }
            d.m("getMinimumIntegerDigits()I") { _, a in .i(Int32(f(a[0]).minimumIntegerDigits)) }
            d.m("setGroupingUsed(Z)V") { _, a in f(a[0]).usesGroupingSeparator = a[1].bool; return .void }
            d.m("isGroupingUsed()Z") { _, a in .z(f(a[0]).usesGroupingSeparator) }
            d.m("setParseIntegerOnly(Z)V") { _, a in f(a[0]).allowsFloats = !a[1].bool; return .void }
            d.m("setRoundingMode(Ljava/math/RoundingMode;)V") { vm, a in
                let name = vm.str(try vm.callVirtual(a[1].obj!, "name", "()\(S)")) ?? "HALF_EVEN"
                let modes: [String: NumberFormatter.RoundingMode] = ["UP": .up, "DOWN": .down, "CEILING": .ceiling, "FLOOR": .floor,
                                                                    "HALF_UP": .halfUp, "HALF_DOWN": .halfDown, "HALF_EVEN": .halfEven]
                f(a[0]).roundingMode = modes[name] ?? .halfEven
                return .void
            }
            d.m("clone()\(O)") { vm, a in
                let o = try vm.new(a[0].obj!.cls); o.peer = Box(f(a[0]).copy() as! NumberFormatter); return .ref(o)
            }
        }
        fw.define(DECF, NF) { d in
            func f(_ v: Value) -> NumberFormatter { (v.obj!.peer as! Box<NumberFormatter>).value }
            func apply(_ a: [Value], _ pattern: String) {
                let nf = NumberFormatter(); nf.locale = .current; nf.numberStyle = .decimal
                nf.positiveFormat = pattern
                if let semi = pattern.firstIndex(of: ";") {
                    nf.positiveFormat = String(pattern[..<semi]); nf.negativeFormat = String(pattern[pattern.index(after: semi)...])
                }
                a[0].obj!.peer = Box(nf)
            }
            d.m("<init>()V") { _, a in apply(a, "#,##0.###"); return .void }
            d.m("<init>(\(S))V") { vm, a in apply(a, vm.str(a[1]) ?? "#,##0.###"); return .void }
            d.m("<init>(\(S)\(DFS))V") { vm, a in apply(a, vm.str(a[1]) ?? "#,##0.###"); return .void }
            d.m("applyPattern(\(S))V") { vm, a in apply(a, vm.str(a[1]) ?? "#,##0.###"); return .void }
            d.m("toPattern()\(S)") { vm, a in vm.jstr(f(a[0]).positiveFormat) }
            d.m("setDecimalFormatSymbols(\(DFS))V") { _, _ in .void }
            d.m("getDecimalFormatSymbols()\(DFS)") { vm, a in
                let o = try vm.new(DFS); o.peer = Box(f(a[0]).locale ?? .current); return .ref(o)
            }
            d.m("setPositivePrefix(\(S))V") { vm, a in f(a[0]).positivePrefix = vm.str(a[1]); return .void }
            d.m("setNegativePrefix(\(S))V") { vm, a in f(a[0]).negativePrefix = vm.str(a[1]); return .void }
            d.m("setPositiveSuffix(\(S))V") { vm, a in f(a[0]).positiveSuffix = vm.str(a[1]); return .void }
            d.m("setNegativeSuffix(\(S))V") { vm, a in f(a[0]).negativeSuffix = vm.str(a[1]); return .void }
            d.m("setDecimalSeparatorAlwaysShown(Z)V") { _, a in f(a[0]).alwaysShowsDecimalSeparator = a[1].bool; return .void }
            d.m("setGroupingSize(I)V") { _, a in f(a[0]).groupingSize = Int(a[1].int); return .void }
            d.m("setParseBigDecimal(Z)V") { _, _ in .void }
        }
        fw.define(DFS, O, interfaces: ["Ljava/lang/Cloneable;", "Ljava/io/Serializable;"]) { d in
            d.peer = { Box(Foundation.Locale.current) }
            func l(_ v: Value) -> Foundation.Locale { (v.obj!.peer as! Box<Foundation.Locale>).value }
            d.noop("<init>()V")
            d.m("<init>(\(LOCALE))V") { vm, a in a[0].obj!.peer = Box(try foundationLocale(vm, a[1])); return .void }
            d.s("getInstance()\(DFS)") { vm, _ in .ref(try vm.new(DFS)) }
            d.s("getInstance(\(LOCALE))\(DFS)") { vm, a in let o = try vm.new(DFS); o.peer = Box(try foundationLocale(vm, a[0])); return .ref(o) }
            func ch(_ s: String?) -> Value { .i(Int32(s?.utf16.first ?? 0)) }
            d.m("getDecimalSeparator()C") { _, a in ch(l(a[0]).decimalSeparator) }
            d.m("getGroupingSeparator()C") { _, a in ch(l(a[0]).groupingSeparator) }
            d.m("getMinusSign()C") { _, _ in .i(45) }
            d.m("getZeroDigit()C") { _, _ in .i(48) }
            d.m("getPercent()C") { _, _ in .i(37) }
            d.m("getCurrencySymbol()\(S)") { vm, a in vm.jstr(l(a[0]).currencySymbol) }
            d.noop("setDecimalSeparator(C)V", "setGroupingSeparator(C)V", "setMinusSign(C)V", "setCurrencySymbol(\(S))V")
        }
    }
}
