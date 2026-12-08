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
}
