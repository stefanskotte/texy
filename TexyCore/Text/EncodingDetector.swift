import Foundation

public enum DetectionMethod: Sendable { case bom, utf16Heuristic, utf8Valid, statistical, fallback }

public enum DetectionResult: Sendable, Equatable {
    case text(encoding: String.Encoding, hasBOM: Bool, method: DetectionMethod)
    case binary
}

public enum EncodingDetector {
    private static let statisticalLimit = 1 << 20

    /// Detects the encoding of `data` (spec 7.4): BOM, BOM-less UTF-16, binary check, strict UTF-8,
    /// then Foundation's statistical detector with all common legacy encodings suggested.
    ///
    /// A candidate is only accepted if the whole file decodes with it **losslessly**, the same
    /// standard `TextCodec.decode` enforces (whole code units, re-encoding reproduces the bytes).
    /// A failing candidate means "try the next one": statistical result, then `fallback`, then,
    /// as the final last resort, ISO-8859-1, which maps all 256 bytes and round-trips. Therefore
    /// a `.text` result always decodes with `TextCodec.decode`; only binary data yields `.binary`.
    public static func detect(
        _ data: Data,
        fallback: String.Encoding = .windowsCP1252,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> DetectionResult {
        let bytes = [UInt8](data.prefix(8192))

        // 1. BOM (UTF-32 before UTF-16: FF FE 00 00 starts with FF FE).
        if bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]) { return .text(encoding: .utf32LittleEndian, hasBOM: true, method: .bom) }
        if bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]) { return .text(encoding: .utf32BigEndian, hasBOM: true, method: .bom) }
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { return .text(encoding: .utf8, hasBOM: true, method: .bom) }
        if bytes.starts(with: [0xFF, 0xFE]) { return .text(encoding: .utf16LittleEndian, hasBOM: true, method: .bom) }
        if bytes.starts(with: [0xFE, 0xFF]) { return .text(encoding: .utf16BigEndian, hasBOM: true, method: .bom) }

        // 2. UTF-16 without BOM.
        if let e = utf16Heuristic(bytes) {
            if (try? TextCodec.decode(data, encoding: e, hasBOM: false)) != nil {
                return .text(encoding: e, hasBOM: false, method: .utf16Heuristic)
            }
        }

        // 3. Binary.
        if bytes.contains(0) { return .binary }

        // 4. Strict UTF-8 (empty data included).
        if String(data: data, encoding: .utf8) != nil {
            return .text(encoding: .utf8, hasBOM: false, method: .utf8Valid)
        }

        // 5. Statistical detection on a prefix, then verify the whole file.
        let sample = Data(data.prefix(statisticalLimit))
        for e in statisticalCandidates(sample, preferredLanguages: preferredLanguages) where decodes(data, as: e) {
            return .text(encoding: e, hasBOM: false, method: .statistical)
        }
        if decodes(data, as: fallback) { return .text(encoding: fallback, hasBOM: false, method: .fallback) }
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

    /// Candidates in preference order: ICU's charset detector first (it ranks KOI8-R, ISO-8859-x,
    /// Windows code pages and CJK encodings reliably; Foundation's detector alone mistook KOI8-R for
    /// ISO-8859-5), then Foundation's detector with the user's languages as hints.
    private static func statisticalCandidates(_ sample: Data, preferredLanguages: [String]) -> [String.Encoding] {
        var result: [String.Encoding] = []
        for e in ICUDetector.candidates(sample) where !result.contains(e) { result.append(e) }
        if let e = statistical(sample, preferredLanguages: preferredLanguages), !result.contains(e) { result.append(e) }
        return result
    }

    private static func statistical(_ sample: Data, preferredLanguages: [String]) -> String.Encoding? {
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

    /// Single-/multi-byte legacy encodings ICU considers plausible, best first.
    static func candidates(_ data: Data) -> [String.Encoding] {
        guard let api, !data.isEmpty else { return [] }
        var status: Int32 = 0
        guard let det = api.open(&status), status <= 0 else { return [] }
        defer { api.close(det) }
        data.withUnsafeBytes { raw in
            api.setText(det, raw.bindMemory(to: CChar.self).baseAddress!, Int32(clamping: data.count), &status)
        }
        guard status <= 0 else { return [] }
        var count: Int32 = 0
        guard let matches = api.detectAll(det, &count, &status), status <= 0 else { return [] }
        var result: [String.Encoding] = []
        for i in 0..<Int(count) {
            guard api.getConfidence(matches[i], &status) >= 10, status <= 0,
                  let cName = api.getName(matches[i], &status) else { continue }
            let name = String(cString: cName)
            // BOM-less UTF-16/32 and UTF-8 were already handled before this step.
            if name.hasPrefix("UTF-") || name.contains("_ltr") || name.contains("_rtl") { continue }
            if let e = EncodingCatalog.encoding(settingsName: name) { result.append(e) }
        }
        return result
    }
}
