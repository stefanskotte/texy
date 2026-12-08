import Foundation
import Testing
@testable import TexyCore

struct EncodingDetectorTests {
    @Test func samplesAreLongEnough() {
        for s in [Samples.english, Samples.russian, Samples.ukrainian, Samples.danish, Samples.german, Samples.polish,
                  Samples.czech, Samples.greek, Samples.japanese, Samples.chineseSimplified,
                  Samples.chineseTraditional, Samples.korean] {
            #expect(s.count >= 400)
        }
    }

    @Test func emptyDataIsUTF8() {
        #expect(EncodingDetector.detect(Data()) == .text(encoding: .utf8, hasBOM: false, method: .utf8Valid))
    }

    @Test func bomOnlyFile() {
        #expect(EncodingDetector.detect(Data([0xEF, 0xBB, 0xBF])) == .text(encoding: .utf8, hasBOM: true, method: .bom))
    }

    @Test func utf16BOMs() {
        #expect(EncodingDetector.detect(Data([0xFF, 0xFE, 0x68, 0x00])) == .text(encoding: .utf16LittleEndian, hasBOM: true, method: .bom))
        #expect(EncodingDetector.detect(Data([0xFE, 0xFF, 0x00, 0x68])) == .text(encoding: .utf16BigEndian, hasBOM: true, method: .bom))
    }

    @Test func utf32LEBOMBeatsUTF16() {
        let d = Data([0xFF, 0xFE, 0, 0]) + "hi".data(using: .utf32LittleEndian)!
        #expect(EncodingDetector.detect(d) == .text(encoding: .utf32LittleEndian, hasBOM: true, method: .bom))
    }

    @Test func utf32BEBOM() {
        let d = Data([0, 0, 0xFE, 0xFF]) + "hi".data(using: .utf32BigEndian)!
        #expect(EncodingDetector.detect(d) == .text(encoding: .utf32BigEndian, hasBOM: true, method: .bom))
    }

    @Test func utf16LEWithoutBOM() {
        #expect(EncodingDetector.detect(Samples.english.data(using: .utf16LittleEndian)!)
            == .text(encoding: .utf16LittleEndian, hasBOM: false, method: .utf16Heuristic))
    }

    @Test func utf16BEWithoutBOM() {
        #expect(EncodingDetector.detect(Samples.english.data(using: .utf16BigEndian)!)
            == .text(encoding: .utf16BigEndian, hasBOM: false, method: .utf16Heuristic))
    }

    @Test func binaryIsDetected() {
        #expect(EncodingDetector.detect(Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0x0D, 0x49, 0x48, 0x44, 0x52])) == .binary)
    }

    @Test func plainUTF8() {
        #expect(EncodingDetector.detect(Data(Samples.danish.utf8)) == .text(encoding: .utf8, hasBOM: false, method: .utf8Valid))
    }

    @Test func asciiIsUTF8() {
        #expect(EncodingDetector.detect(Data(Samples.english.utf8)) == .text(encoding: .utf8, hasBOM: false, method: .utf8Valid))
    }

    @Test(arguments: [
        (Samples.russian, String.Encoding.windowsCP1251), (Samples.ukrainian, .windowsCP1251),
        (Samples.russian, cf(.KOI8_R)),
        (Samples.danish, .windowsCP1252), (Samples.german, .isoLatin1),
        (Samples.polish, .windowsCP1250), (Samples.czech, .windowsCP1250),
        (Samples.greek, .windowsCP1253),
        (Samples.japanese, .shiftJIS), (Samples.japanese, .japaneseEUC),
        (Samples.chineseSimplified, cf(.GB_18030_2000)), (Samples.chineseTraditional, cf(.big5)),
        (Samples.korean, cf(.EUC_KR)),
    ])
    func legacyRoundTrips(text: String, encoding: String.Encoding) throws {
        let data = try #require(text.data(using: encoding))
        guard case let .text(found, false, _) = EncodingDetector.detect(data, preferredLanguages: ["en"]) else {
            Issue.record("not text"); return
        }
        #expect(String(data: data, encoding: found) == text, "detected \(found.rawValue) for \(encoding.rawValue)")
    }

    @Test func detectedResultAlwaysDecodesLosslessly() throws {
        // Windows-1252 leaves 0x81 etc. undefined; the last resort must still decode.
        let data = Data([0x81, 0x8D, 0x8F, 0x90, 0x9D, 0x41, 0x42, 0x43])
        guard case let .text(enc, _, _) = EncodingDetector.detect(data) else { Issue.record("not text"); return }
        _ = try TextCodec.decode(data, encoding: enc, hasBOM: false)
    }

    @Test func catalogNamesRoundTrip() {
        #expect(EncodingCatalog.encoding(settingsName: "windows-1251") == .windowsCP1251)
        #expect(EncodingCatalog.settingsName(.utf8) == "utf-8")
        #expect(EncodingCatalog.settingsName(.windowsCP1251) == "windows-1251")
        #expect(EncodingCatalog.encoding(settingsName: "nonsense-charset") == nil)
    }

    @Test func catalogListsAreConsistent() {
        #expect(EncodingCatalog.common.first?.encoding == .utf8)
        #expect(EncodingCatalog.all.count > 30)
        #expect(EncodingCatalog.all.contains { $0.encoding == .windowsCP1251 })
        #expect(EncodingCatalog.info(for: .shiftJIS).script == "Japanese")
    }

    // MARK: Fix round 1

    private func expectDecodes(_ data: Data, _ r: DetectionResult, sourceLocation: SourceLocation = #_sourceLocation) {
        guard case let .text(e, _, _) = r else { Issue.record("not text", sourceLocation: sourceLocation); return }
        #expect((try? TextCodec.decode(data, encoding: e, hasBOM: false)) != nil, sourceLocation: sourceLocation)
    }

    @Test func utf8BOMWithInvalidBytesIsNotBOM() {
        let d = Data([0xEF, 0xBB, 0xBF, 0x41, 0xFF, 0xFE, 0x42])
        let r = EncodingDetector.detect(d)
        expectDecodes(d, r)
        if case let .text(_, hasBOM, method) = r { #expect(!hasBOM && method != .bom) }
    }

    @Test func utf16LEBOMWithOddLengthIsNotBOM() {
        let d = Data([0xFF, 0xFE, 0x68, 0x00, 0x69, 0x00, 0x21])
        let r = EncodingDetector.detect(d)
        #expect(r != .binary)
        expectDecodes(d, r)
        if case let .text(_, hasBOM, method) = r { #expect(!hasBOM && method != .bom) }
    }

    @Test func latin1StartingWithYThornIsNotBOM() {
        // "ÿþ" then normal Latin-1 text, odd total length (so it cannot be UTF-16).
        let d = "ÿþ Smørrebrød og rødgrød med fløden".data(using: .isoLatin1)!
        #expect(d.count % 2 == 1)
        let r = EncodingDetector.detect(d)
        expectDecodes(d, r)
        if case let .text(_, hasBOM, method) = r { #expect(!hasBOM && method != .bom) }
    }

    @Test func shortRussianUsesLanguageHintsAndFallback() throws {
        let d = try #require("Москва".data(using: .windowsCP1251))
        guard case let .text(e, _, _) = EncodingDetector.detect(d, fallback: .windowsCP1251, preferredLanguages: ["ru"]) else {
            Issue.record("not text"); return
        }
        #expect(String(data: d, encoding: e) == "Москва")
    }

    @Test func shortDanishReportsWindows1252() throws {
        let d = try #require("Smørrebrød".data(using: .windowsCP1252))
        guard case let .text(e, _, _) = EncodingDetector.detect(d, fallback: .windowsCP1252, preferredLanguages: ["da"]) else {
            Issue.record("not text"); return
        }
        #expect(e == .windowsCP1252)
        #expect(String(data: d, encoding: e) == "Smørrebrød")
    }

    @Test func tinyInlineDataDoesNotCrash() {
        for n in 1...14 {
            let d = Data((0..<n).map { UInt8(0xC0 &+ UInt8($0)) })
            expectDecodes(d, EncodingDetector.detect(d))
        }
    }

    @Test func largeWindows1251FileIsDetected() throws {
        var d = Data()
        let chunk = try #require(Samples.russian.data(using: .windowsCP1251))
        while d.count <= (1 << 20) + 1000 { d.append(chunk) }
        let start = Date()
        let r = EncodingDetector.detect(d, preferredLanguages: ["en"])
        let t = Date().timeIntervalSince(start)
        guard case let .text(e, _, _) = r else { Issue.record("not text"); return }
        #expect(e == .windowsCP1251)
        #expect(t < 1.0, "took \(t)s")
    }

    @Test func danishSampleReportsWindows1252() throws {
        let d = try #require(Samples.danish.data(using: .windowsCP1252))
        guard case let .text(e, _, _) = EncodingDetector.detect(d, preferredLanguages: ["en"]) else {
            Issue.record("not text"); return
        }
        #expect(e == .windowsCP1252)
    }

    @Test func shortDanishSentenceReportsWindows1252() throws {
        let d = try #require("Smørrebrød og rødgrød med fløde, tak skal du have".data(using: .windowsCP1252))
        #expect(d.count == 49)
        guard case let .text(e, _, _) = EncodingDetector.detect(d, preferredLanguages: ["en"]) else {
            Issue.record("not text"); return
        }
        #expect(e == .windowsCP1252)
    }
}
