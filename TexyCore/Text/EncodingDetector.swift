import Foundation

public enum DetectionMethod: Sendable { case bom, utf16Heuristic, utf8Valid, statistical, fallback }

public enum DetectionResult: Sendable, Equatable {
    case text(encoding: String.Encoding, hasBOM: Bool, method: DetectionMethod)
    case binary
}

public enum EncodingDetector {
    private static let statisticalLimit = 1 << 20
    private static let minStatisticalBytes = 32
    private static let foundationLimit = 256 << 10

    /// Detects the encoding of `data` (spec 7.4). Order:
    /// 1. BOM (UTF-32 before UTF-16),
    /// 2. BOM-less UTF-16 heuristic,
    /// 3. binary check (a NUL in the first 8 KB), skipped if a UTF-16/32 BOM was present but failed to decode,
    /// 4. strict UTF-8 (empty data is UTF-8),
    /// 5. statistical detection, in this candidate order:
    ///    a. ICU charset detector candidates with confidence >= 30, highest first,
    ///    b. Foundation's `stringEncoding(for:)` on a prefix of at most 256 KB with the user's language
    ///       hints (computed lazily, only if (a) produced nothing; skipped for inputs under 32 bytes,
    ///       where it is noise and the caller's `fallback` should decide),
    ///    c. the caller's `fallback`,
    ///    d. the remaining low-confidence ICU candidates,
    ///    e. ISO-8859-1.
    ///
    /// Finally, any `.isoLatin1` result (from any step) is reported as Windows-1252, with the same
    /// method, when the whole file also decodes losslessly as Windows-1252.
    ///
    /// Every candidate, BOM results included, is only accepted if the whole file decodes with it
    /// **losslessly**, the standard `TextCodec.decode` enforces (whole code units, re-encoding
    /// reproduces the bytes). A failing candidate means "try the next one". ISO-8859-1 maps all 256
    /// bytes and round-trips, so a `.text` result always decodes with `TextCodec.decode`; only
    /// binary data yields `.binary`.
    public static func detect(
        _ data: Data,
        fallback: String.Encoding = .windowsCP1252,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> DetectionResult {
        let result = detectRaw(data, fallback: fallback, preferredLanguages: preferredLanguages)
        // Whatever step produced it, ISO-8859-1 is reported as Windows-1252 when the whole file
        // also decodes losslessly as that (a superset for printable text); the method is kept.
        if case let .text(.isoLatin1, hasBOM, method) = result, decodes(data, as: .windowsCP1252) {
            return .text(encoding: .windowsCP1252, hasBOM: hasBOM, method: method)
        }
        return result
    }

    private static func detectRaw(
        _ data: Data, fallback: String.Encoding, preferredLanguages: [String]
    ) -> DetectionResult {
        let bytes = [UInt8](data.prefix(8192))

        // 1. BOM (UTF-32 before UTF-16: FF FE 00 00 starts with FF FE).
        var bomEncoding: String.Encoding?
        if bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]) { bomEncoding = .utf32LittleEndian }
        else if bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]) { bomEncoding = .utf32BigEndian }
        else if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bomEncoding = .utf8 }
        else if bytes.starts(with: [0xFF, 0xFE]) { bomEncoding = .utf16LittleEndian }
        else if bytes.starts(with: [0xFE, 0xFF]) { bomEncoding = .utf16BigEndian }
        if let e = bomEncoding, decodes(data, as: e) { return .text(encoding: e, hasBOM: true, method: .bom) }

        // 2. UTF-16 without BOM.
        if let e = utf16Heuristic(bytes), decodes(data, as: e) {
            return .text(encoding: e, hasBOM: false, method: .utf16Heuristic)
        }

        // 3. Binary (but not UTF-16/32-looking data whose BOM failed, e.g. odd length).
        if bomEncoding == nil || bomEncoding == .utf8, bytes.contains(0) { return .binary }

        // 4. Strict UTF-8 (empty data included).
        if String(data: data, encoding: .utf8) != nil {
            return .text(encoding: .utf8, hasBOM: false, method: .utf8Valid)
        }

        // 5. Statistical detection.
        let icu = ICUDetector.candidates(Data(data.prefix(statisticalLimit)))
        for c in icu where c.confidence >= 30 && decodes(data, as: c.encoding) {
            return .text(encoding: c.encoding, hasBOM: false, method: .statistical)
        }
        // Foundation's detector ignores language hints and is noise on tiny inputs, so below
        // `minStatisticalBytes` the caller's fallback (normally derived from the language) decides.
        if data.count >= minStatisticalBytes,
           let e = foundationStatistical(Data(data.prefix(foundationLimit)), preferredLanguages: preferredLanguages),
           decodes(data, as: e) {
            return .text(encoding: e, hasBOM: false, method: .statistical)
        }
        if decodes(data, as: fallback) { return .text(encoding: fallback, hasBOM: false, method: .fallback) }
        for c in icu where c.confidence < 30 && decodes(data, as: c.encoding) {
            return .text(encoding: c.encoding, hasBOM: false, method: .statistical)
        }
        return .text(encoding: .isoLatin1, hasBOM: false, method: .fallback)
    }

    private static func decodes(_ data: Data, as e: String.Encoding) -> Bool {
        (try? TextCodec.decode(data, encoding: e, hasBOM: false)) != nil
    }

    private static func utf16Heuristic(_ all: [UInt8]) -> String.Encoding? {
        var n = min(all.count, 4096)
        n -= n % 2
        guard n >= 2 else { return nil }
        var evenZero = 0, oddZero = 0
        for i in 0..<n where all[i] == 0 { if i % 2 == 0 { evenZero += 1 } else { oddZero += 1 } }
        let half = Double(n / 2)
        let even = Double(evenZero) / half, odd = Double(oddZero) / half
        if odd >= 0.30 && even < 0.05 { return .utf16LittleEndian }
        if even >= 0.30 && odd < 0.05 { return .utf16BigEndian }
        return nil
    }

    private static func foundationStatistical(_ sample: Data, preferredLanguages: [String]) -> String.Encoding? {
        let suggested = EncodingCatalog.suggested(preferredLanguages: preferredLanguages).map { NSNumber(value: $0.rawValue) }
        var converted: NSString?
        var lossy = ObjCBool(false)
        let raw = NSString.stringEncoding(
            for: sample,
            encodingOptions: [
                .suggestedEncodingsKey: suggested,
                .allowLossyKey: false,
                .useOnlySuggestedEncodingsKey: false,
            ],
            convertedString: &converted,
            usedLossyConversion: &lossy)
        guard raw != 0, !lossy.boolValue else { return nil }
        return String.Encoding(rawValue: raw)
    }
}

/// Thin wrapper over ICU's `ucsdet_*` charset detector in the system `libicucore`, resolved with
/// `dlsym` (no headers ship in the SDK). Returns nothing if the library or symbols are unavailable.
private enum ICUDetector {
    private typealias Open = @convention(c) (UnsafeMutablePointer<Int32>) -> OpaquePointer?
    private typealias Close = @convention(c) (OpaquePointer?) -> Void
    private typealias SetText = @convention(c) (OpaquePointer?, UnsafePointer<CChar>, Int32, UnsafeMutablePointer<Int32>) -> Void
    private typealias DetectAll = @convention(c) (OpaquePointer?, UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> UnsafeMutablePointer<OpaquePointer?>?
    private typealias GetName = @convention(c) (OpaquePointer?, UnsafeMutablePointer<Int32>) -> UnsafePointer<CChar>?
    private typealias GetConfidence = @convention(c) (OpaquePointer?, UnsafeMutablePointer<Int32>) -> Int32

    private struct API: @unchecked Sendable {
        let open: Open, close: Close, setText: SetText, detectAll: DetectAll, getName: GetName, getConfidence: GetConfidence
    }

    private static let api: API? = {
        guard let h = dlopen("/usr/lib/libicucore.dylib", RTLD_NOW) else { return nil }
        func sym<T>(_ n: String, _: T.Type) -> T? { dlsym(h, n).map { unsafeBitCast($0, to: T.self) } }
        guard let o = sym("ucsdet_open", Open.self), let c = sym("ucsdet_close", Close.self),
              let t = sym("ucsdet_setText", SetText.self), let d = sym("ucsdet_detectAll", DetectAll.self),
              let n = sym("ucsdet_getName", GetName.self), let f = sym("ucsdet_getConfidence", GetConfidence.self)
        else { return nil }
        return API(open: o, close: c, setText: t, detectAll: d, getName: n, getConfidence: f)
    }()

    /// Legacy encodings ICU considers plausible, best first, with ICU's confidence (0-100).
    static func candidates(_ data: Data) -> [(encoding: String.Encoding, confidence: Int32)] {
        guard let api, !data.isEmpty else { return [] }
        var status: Int32 = 0
        guard let det = api.open(&status), status <= 0 else { return [] }
        defer { api.close(det) }
        // ICU keeps the text pointer without copying: everything that reads it stays inside the closure.
        return data.withUnsafeBytes { raw -> [(encoding: String.Encoding, confidence: Int32)] in
            api.setText(det, raw.bindMemory(to: CChar.self).baseAddress!, Int32(clamping: data.count), &status)
            guard status <= 0 else { return [] }
            var count: Int32 = 0
            guard let matches = api.detectAll(det, &count, &status), status <= 0 else { return [] }
            var result: [(encoding: String.Encoding, confidence: Int32)] = []
            for i in 0..<Int(count) {
                var st: Int32 = 0
                let conf = api.getConfidence(matches[i], &st)
                guard st <= 0, conf >= 10 else { continue }
                st = 0
                guard let cName = api.getName(matches[i], &st), st <= 0 else { continue }
                let name = String(cString: cName)
                // BOM-less UTF-16/32 and UTF-8 were already handled before this step.
                if name.hasPrefix("UTF-") || name.contains("_ltr") || name.contains("_rtl") { continue }
                if let e = EncodingCatalog.encoding(settingsName: name) { result.append((e, conf)) }
            }
            return result
        }
    }
}
