import Testing
import Foundation
@testable import TexyCore

struct StatusFormatTests {
    @Test func lineColumnLabel() {
        #expect(StatusFormat.lineColumn(line: 1, column: 1) == "Ln 1, Col 1")
        #expect(StatusFormat.lineColumn(line: 120, column: 37) == "Ln 120, Col 37")
    }

    @Test func selectionLabelOnlyWhenNonEmpty() {
        #expect(StatusFormat.selection(0) == nil)
        #expect(StatusFormat.selection(1) == "1 selected")
        #expect(StatusFormat.selection(42) == "42 selected")
    }

    @Test func lineEndingLabels() {
        #expect(StatusFormat.lineEnding(.lf) == "LF")
        #expect(StatusFormat.lineEnding(.crlf) == "CRLF")
        #expect(StatusFormat.lineEnding(.cr) == "CR")
        #expect(StatusFormat.lineEnding(.mixed) == "Mixed")
    }

    @Test func sizeLabel() {
        #expect(StatusFormat.size(characters: 0) == "0 chars")
        #expect(StatusFormat.size(characters: 1) == "1 char")
        #expect(StatusFormat.size(characters: 9_999) == "9999 chars")
        #expect(StatusFormat.size(characters: 12_345) == "12.3K chars")
        #expect(StatusFormat.size(characters: 999_949) == "999.9K chars")
        #expect(StatusFormat.size(characters: 52_428_800) == "52.4M chars")
    }

    // MARK: Text metrics

    @Test func columnIsOneBasedCharacterCount() {
        let t = "abc\ndef" as NSString
        #expect(TextMetrics.column(in: t, lineStart: 0, offset: 0) == 1)
        #expect(TextMetrics.column(in: t, lineStart: 0, offset: 3) == 4)
        #expect(TextMetrics.column(in: t, lineStart: 4, offset: 6) == 3)
    }

    @Test func columnCountsGraphemeClusters() {
        // "e" + combining acute, a surrogate-pair emoji, and a ZWJ family: three characters.
        let t = "e\u{301}😀👨‍👩‍👧x" as NSString
        let beforeX = t.length - 1
        #expect(TextMetrics.column(in: t, lineStart: 0, offset: beforeX) == 4)
        #expect(TextMetrics.column(in: t, lineStart: 0, offset: t.length) == 5)
    }

    @Test func composedLengthOfRange() {
        let t = "ab😀c" as NSString
        #expect(TextMetrics.composedLength(in: t, range: NSRange(location: 0, length: t.length)) == 4)
        #expect(TextMetrics.composedLength(in: t, range: NSRange(location: 0, length: 0)) == 0)
        #expect(TextMetrics.composedLength(in: "hello" as NSString, range: NSRange(location: 1, length: 3)) == 3)
    }

    @Test func limitIsAbout64KUnits() {
        #expect(TextMetrics.defaultLimit <= 65_536)
        #expect(TextMetrics.defaultLimit >= 16_384)
    }

    /// Plain Cyrillic, Greek and CJK never combine: they must take the fast path.
    @Test func cyrillicGreekCJKColumnsAreFast() {
        for unit in ["ж", "λ", "漢"] {
            // Within the limit: exact count via the fast path.
            // NSMutableString, like the text storage's `mutableString` the app reads.
            let within = NSMutableString(string: String(repeating: unit, count: 60_000))
            var start = ContinuousClock.now
            #expect(TextMetrics.column(in: within, lineStart: 0, offset: within.length) == 60_001)
            #expect(ContinuousClock.now - start < .milliseconds(5), "\(unit) within limit")
            // A 500K-unit line: correct column, still fast.
            let line = NSMutableString(string: String(repeating: unit, count: 500_000))
            start = ContinuousClock.now
            #expect(TextMetrics.column(in: line, lineStart: 0, offset: line.length) == 500_001)
            #expect(TextMetrics.composedLength(in: line, range: NSRange(location: 0, length: line.length)) == 500_000)
            #expect(ContinuousClock.now - start < .milliseconds(5), "\(unit) 500K line")
            // The fast path itself (no limit) is also fast on 500K units.
            start = ContinuousClock.now
            #expect(TextMetrics.composedLength(in: line, range: NSRange(location: 0, length: line.length), limit: .max) == 500_000)
            #expect(ContinuousClock.now - start < .milliseconds(5), "\(unit) 500K fast path")
        }
    }

    @Test func combiningAndJoiningSequencesCountOnce() {
        func count(_ s: String) -> Int {
            let t = s as NSString
            return TextMetrics.composedLength(in: t, range: NSRange(location: 0, length: t.length))
        }
        #expect(count("и\u{306}x") == 2)              // decomposed й + x
        #expect(count("λ\u{301}") == 1)               // Greek + combining acute
        #expect(count("\u{1100}\u{1161}") == 1)       // Hangul jamo L+V
        #expect(count("क\u{93F}") == 1)               // Devanagari ka + vowel sign i
        #expect(count("1\u{FE0F}\u{20E3}") == 1)      // keycap
        #expect(count("👍🏽") == 1)                       // emoji + skin tone
        #expect(count("🇩🇰") == 1)                       // flag
        #expect(count("a\r\nb") == 3)                  // CR LF is one cluster
        #expect(count("ж漢λ") == 3)
    }

    @Test func composedLengthFallsBackToUTF16BeyondLimit() {
        let t = String(repeating: "😀", count: 10) as NSString   // 20 UTF-16 units
        #expect(TextMetrics.composedLength(in: t, range: NSRange(location: 0, length: 20), limit: 100) == 10)
        #expect(TextMetrics.composedLength(in: t, range: NSRange(location: 0, length: 20), limit: 10) == 20)
    }
}
