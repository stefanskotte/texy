import Testing
import Foundation
@testable import TexyCore

@Suite struct TextDirectionTests {
    private func rtl(_ s: String) -> Bool {
        let ns = s as NSString
        return TextDirection.containsRightToLeft(ns, range: NSRange(location: 0, length: ns.length))
    }

    @Test func leftToRightScriptsHaveNoRTL() {
        #expect(!rtl(String(repeating: "abc 123, ", count: 2000)))
        #expect(!rtl("漢字かなカナ한국어 Ελληνικά Кириллица"))
        #expect(!rtl("😀 emoji 𝔘𝔫𝔦𝔠𝔬𝔡𝔢"))
        #expect(!rtl(""))
    }

    @Test func hebrewArabicAndOthersAreRTL() {
        #expect(rtl("שלום"))
        #expect(rtl("مرحبا"))
        #expect(rtl("ܫܠܡܐ"))          // Syriac
        #expect(rtl("ހެލޯ"))           // Thaana
        #expect(rtl("ﭐ"))             // Arabic presentation form
        #expect(rtl("𐤀"))             // Phoenician (supplementary plane)
        #expect(rtl("𞤀"))             // Adlam (supplementary plane)
    }

    @Test func explicitDirectionMarksCount() {
        #expect(rtl("abc\u{200F}def"))   // RLM
        #expect(rtl("abc\u{202B}def"))   // RLE
        #expect(rtl("abc\u{202E}def"))   // RLO
        #expect(rtl("abc\u{2067}def"))   // RLI
        #expect(rtl("abc\u{061C}def"))   // ALM
    }

    @Test func onlyTheGivenRangeIsScanned() {
        let ns = ("a" + String(repeating: "x", count: 10_000) + "ש") as NSString
        #expect(!TextDirection.containsRightToLeft(ns, range: NSRange(location: 0, length: ns.length - 1)))
        #expect(TextDirection.containsRightToLeft(ns, range: NSRange(location: ns.length - 1, length: 1)))
        #expect(TextDirection.containsRightToLeft(ns, range: NSRange(location: 0, length: ns.length)))
    }

    @Test func rtlFoundInLaterChunks() {
        // Past the scan's internal buffer size.
        let ns = (String(repeating: "a", count: 100_000) + "م" + String(repeating: "b", count: 10)) as NSString
        #expect(TextDirection.containsRightToLeft(ns, range: NSRange(location: 0, length: ns.length)))
    }

    // MARK: UTF-8 (the fast check on a freshly read text)

    private func rtl8(_ s: String) -> Bool {
        var copy = s
        copy.makeContiguousUTF8()
        return copy.utf8.withContiguousStorageIfAvailable { TextDirection.containsRightToLeft(utf8: $0) }!
    }

    /// The UTF-8 check finds exactly what the UTF-16 one finds.
    @Test func utf8AgreesWithUTF16() {
        let samples = [
            "", "abc", String(repeating: "abc 123, ", count: 2000), "漢字かなカナ한국어 Ελληνικά Кириллица",
            "😀 emoji 𝔘𝔫𝔦𝔠𝔬𝔡𝔢", "é “smart” — dash … ‘q’", "Ֆ Armenian", "שלום", "مرحبا", "ܫܠܡܐ", "ހެލޯ", "ﭐ", "ﻼ",
            "𐤀", "𞤀", "abc\u{200F}def", "abc\u{202B}def", "abc\u{202E}def", "abc\u{2067}def",
            "abc\u{200E}def", "\u{FEFF}bom", String(repeating: "x", count: 4095) + "ש",
            String(repeating: "x", count: 13) + "ש" + String(repeating: "y", count: 9),
        ]
        for sample in samples {
            #expect(rtl8(sample) == rtl(sample), "\(sample.prefix(20))")
        }
    }

    /// A multi-byte sequence cut off at the end of the buffer is not read past the end.
    @Test func utf8TruncatedSequenceAtEnd() {
        let bytes: [UInt8] = Array("abc".utf8) + [0xD7]   // lead byte of a Hebrew letter, no continuation
        #expect(bytes.withUnsafeBufferPointer { TextDirection.containsRightToLeft(utf8: $0) } == false)
        let four: [UInt8] = [0x61, 0xF0, 0x90]
        #expect(four.withUnsafeBufferPointer { TextDirection.containsRightToLeft(utf8: $0) } == false)
    }

    /// A String: the UTF-8 path for native strings, the UTF-16 path for bridged ones.
    @Test func stringCheckUsesEitherPath() {
        #expect(TextDirection.containsRightToLeft("abc שלום"))
        #expect(!TextDirection.containsRightToLeft("abc def"))
        let bridged = NSString(string: "abc مرحبا") as String
        #expect(TextDirection.containsRightToLeft(bridged))
        #expect(!TextDirection.containsRightToLeft(NSString(string: "abc def") as String))
    }
}
