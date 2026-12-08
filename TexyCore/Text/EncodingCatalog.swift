import Foundation

public struct EncodingInfo: Sendable, Hashable {
    public let encoding: String.Encoding
    public let name: String
    public let script: String

    public init(encoding: String.Encoding, name: String, script: String) {
        self.encoding = encoding
        self.name = name
        self.script = script
    }
}

public enum EncodingCatalog {
    // MARK: Conversions

    static func cfEncoding(_ e: String.Encoding) -> CFStringEncoding {
        CFStringConvertNSStringEncodingToEncoding(numericCast(e.rawValue))
    }

    static func nsEncoding(_ e: CFStringEncodings) -> String.Encoding {
        String.Encoding(rawValue: UInt(CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(e.rawValue))))
    }

    private static func ns(_ cf: CFStringEncoding) -> String.Encoding {
        String.Encoding(rawValue: UInt(CFStringConvertEncodingToNSStringEncoding(cf)))
    }

    // MARK: Public catalog

    /// The short section shown first in encoding menus.
    public static var common: [EncodingInfo] {
        [.utf8, .utf16LittleEndian, .utf16BigEndian, .windowsCP1252, .windowsCP1251, .isoLatin1, .shiftJIS,
         nsEncoding(.GB_18030_2000)].map(info(for:))
    }

    /// Every encoding Foundation supports, grouped by script, sorted by name within a script.
    public static var all: [EncodingInfo] { allCached }

    private static let allCached: [EncodingInfo] = {
        var seen = Set<UInt>()
        var result: [EncodingInfo] = []
        var p = CFStringGetListOfAvailableEncodings()
        while let ptr = p, ptr.pointee != kCFStringEncodingInvalidId {
            let e = ns(ptr.pointee)
            if seen.insert(e.rawValue).inserted { result.append(info(for: e)) }
            p = ptr + 1
        }
        return result.sorted {
            $0.script == $1.script
                ? $0.name.localizedStandardCompare($1.name) == .orderedAscending
                : $0.script.localizedStandardCompare($1.script) == .orderedAscending
        }
    }()

    public static func info(for encoding: String.Encoding) -> EncodingInfo {
        let cf = cfEncoding(encoding)
        let name = CFStringGetNameOfEncoding(cf) as String? ?? "Encoding \(encoding.rawValue)"
        return EncodingInfo(encoding: encoding, name: name, script: script(of: cf, ianaName: ianaName(cf)))
    }

    /// A compact name for the status bar ("Windows-1251", "UTF-16 LE", "Shift_JIS"); the full name
    /// when there is no well-known short form. `hasBOM` adds "with BOM" for UTF-8 (UTF-16/32 files
    /// normally carry one, so it isn't shown for them).
    public static func shortName(for encoding: String.Encoding, hasBOM: Bool = false) -> String {
        let base = shortBaseName(for: encoding)
        return hasBOM && encoding == .utf8 ? base + " with BOM" : base
    }

    private static func shortBaseName(for encoding: String.Encoding) -> String {
        guard let iana = ianaName(cfEncoding(encoding))?.lowercased() else { return info(for: encoding).name }
        switch iana {
        case "us-ascii": return "ASCII"
        case "macintosh": return "Mac Roman"
        case "shift_jis", "cp932", "windows-31j", "x-sjis": return "Shift_JIS"
        case "big5": return "Big5"
        case "big5-hkscs": return "Big5-HKSCS"
        default: break
        }
        if iana.hasPrefix("x-") || iana.hasPrefix("cp") || iana.hasPrefix("ibm") { return info(for: encoding).name }
        if iana.hasPrefix("windows-") { return "Windows-" + iana.dropFirst("windows-".count) }
        if iana.hasPrefix("utf-"), iana.hasSuffix("le") || iana.hasSuffix("be") {
            return iana.dropLast(2).uppercased() + " " + iana.suffix(2).uppercased()
        }
        return iana.uppercased()
    }

    // MARK: Settings names

    /// IANA charset name (e.g. "utf-8", "windows-1251") used in settings.json.
    public static func settingsName(_ encoding: String.Encoding) -> String {
        let cf = cfEncoding(encoding)
        return (ianaName(cf) ?? "encoding-\(encoding.rawValue)").lowercased()
    }

    public static func encoding(settingsName: String) -> String.Encoding? {
        let name = settingsName.lowercased()
        if name.hasPrefix("encoding-"), let raw = UInt(name.dropFirst("encoding-".count)) {
            let e = String.Encoding(rawValue: raw)
            return String.localizedName(of: e).isEmpty ? nil : e
        }
        let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        return ns(cf)
    }

    private static func ianaName(_ cf: CFStringEncoding) -> String? {
        CFStringConvertEncodingToIANACharSetName(cf) as String?
    }

    // MARK: Scripts

    private static func script(of cf: CFStringEncoding, ianaName: String?) -> String {
        let n = (ianaName ?? "").lowercased()
        if n.hasPrefix("utf-") || n == "us-ascii" || n.hasPrefix("ucs") { return "Unicode" }
        switch n {
        case "windows-1250", "iso-8859-2", "iso-8859-3", "iso-8859-4", "iso-8859-10", "iso-8859-13", "iso-8859-14",
             "iso-8859-16", "windows-1257", "ibm852", "x-mac-centraleurroman", "x-mac-croatian", "x-mac-icelandic",
             "x-mac-romanian", "x-mac-turkish", "windows-1254", "iso-8859-9", "iso-8859-15", "iso-8859-1",
             "windows-1252", "macintosh", "windows-1258", "iso-8859-11", "ibm437", "ibm850", "ibm858", "ibm860",
             "ibm861", "ibm863", "ibm865", "x-mac-roman":
            return n == "iso-8859-11" ? "Thai" : "Western and Central European"
        case "windows-1251", "koi8-r", "koi8-u", "iso-8859-5", "ibm855", "ibm866", "x-mac-cyrillic",
             "x-mac-ukrainian":
            return "Cyrillic"
        case "windows-1253", "iso-8859-7", "x-mac-greek", "ibm737", "ibm869":
            return "Greek"
        case "windows-1255", "iso-8859-8", "iso-8859-8-i", "x-mac-hebrew", "ibm862":
            return "Hebrew"
        case "windows-1256", "iso-8859-6", "x-mac-arabic", "ibm864":
            return "Arabic"
        case "windows-874", "tis-620", "x-mac-thai":
            return "Thai"
        case "shift_jis", "euc-jp", "iso-2022-jp", "iso-2022-jp-2", "x-mac-japanese", "cp932", "windows-31j",
             "iso-2022-jp-1", "x-sjis", "x-euc-jp":
            return "Japanese"
        case "gb2312", "gbk", "gb18030", "hz-gb-2312", "x-mac-chinesesimp", "iso-2022-cn", "euc-cn", "x-gbk":
            return "Chinese (Simplified)"
        case "big5", "big5-hkscs", "x-mac-chinesetrad", "euc-tw", "cp950", "windows-950", "big5-e":
            return "Chinese (Traditional)"
        case "euc-kr", "iso-2022-kr", "x-mac-korean", "cp949", "windows-949", "johab":
            return "Korean"
        default: break
        }
        // Fall back on CoreFoundation's script families for encodings not named above.
        if n.contains("jp") || n.contains("jis") { return "Japanese" }
        if n.contains("kr") { return "Korean" }
        if n.contains("koi8") || n.contains("cyrillic") { return "Cyrillic" }
        return "Other"
    }

    // MARK: Detector support

    /// All legacy encodings the statistical detector may suggest (spec 7.4), with those
    /// matching the user's preferred languages first.
    static func suggested(preferredLanguages: [String]) -> [String.Encoding] {
        var ordered: [String.Encoding] = []
        func add(_ list: [String.Encoding]) { for e in list where !ordered.contains(e) { ordered.append(e) } }

        for lang in preferredLanguages {
            let code = lang.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
            guard let primary = code.first else { continue }
            switch primary {
            case "ru", "uk", "be", "bg", "sr", "mk", "kk": add(cyrillic)
            case "pl", "cs", "sk", "hu", "sl", "hr", "ro": add(centralEuropean)
            case "el": add(greek)
            case "tr": add(turkish)
            case "he": add(hebrew)
            case "ar", "fa": add(arabic)
            case "th": add(thai)
            case "ja": add(japanese)
            case "ko": add(korean)
            case "zh":
                let traditional = code.contains("hant") || code.contains("tw") || code.contains("hk") || code.contains("mo")
                add(traditional ? traditionalChinese + simplifiedChinese : simplifiedChinese + traditionalChinese)
            case "lt", "lv", "et": add(baltic)
            case "vi": add([iso(.windowsVietnamese)])
            default: break
            }
        }
        add(western)
        add(cyrillic); add(centralEuropean); add(greek); add(turkish); add(japanese); add(simplifiedChinese)
        add(traditionalChinese); add(korean); add(hebrew); add(arabic); add(thai); add(baltic)
        add([iso(.windowsVietnamese)])
        return ordered
    }

    private static func iso(_ cf: CFStringEncodings) -> String.Encoding { nsEncoding(cf) }

    private static let western: [String.Encoding] = [
        .windowsCP1252, .isoLatin1, iso(.isoLatin9), .macOSRoman,
    ]
    private static let cyrillic: [String.Encoding] = [
        .windowsCP1251, iso(.KOI8_R), iso(.KOI8_U), iso(.isoLatinCyrillic), iso(.macCyrillic), iso(.dosCyrillic),
    ]
    private static let centralEuropean: [String.Encoding] = [
        .windowsCP1250, .isoLatin2, iso(.isoLatin3), iso(.isoLatin4), iso(.isoLatin10), iso(.macCentralEurRoman),
        iso(.dosLatin2),
    ]
    private static let greek: [String.Encoding] = [.windowsCP1253, iso(.isoLatinGreek), iso(.macGreek)]
    private static let turkish: [String.Encoding] = [.windowsCP1254, iso(.isoLatin5), iso(.macTurkish)]
    private static let hebrew: [String.Encoding] = [iso(.windowsHebrew), iso(.isoLatinHebrew), iso(.macHebrew)]
    private static let arabic: [String.Encoding] = [iso(.windowsArabic), iso(.isoLatinArabic), iso(.macArabic)]
    private static let thai: [String.Encoding] = [iso(.isoLatinThai), iso(.macThai), iso(.dosThai)]
    private static let baltic: [String.Encoding] = [iso(.windowsBalticRim), iso(.isoLatin6), iso(.isoLatin7), iso(.isoLatin8)]
    private static let japanese: [String.Encoding] = [.shiftJIS, .japaneseEUC, .iso2022JP]
    private static let simplifiedChinese: [String.Encoding] = [iso(.GB_18030_2000), iso(.GB_2312_80), iso(.GBK_95)]
    private static let traditionalChinese: [String.Encoding] = [iso(.big5), iso(.big5_HKSCS_1999), iso(.EUC_TW)]
    private static let korean: [String.Encoding] = [iso(.EUC_KR), iso(.dosKorean)]
}
