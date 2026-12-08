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

    @Test func composedLengthFallsBackToUTF16BeyondLimit() {
        let t = String(repeating: "😀", count: 10) as NSString   // 20 UTF-16 units
        #expect(TextMetrics.composedLength(in: t, range: NSRange(location: 0, length: 20), limit: 100) == 10)
        #expect(TextMetrics.composedLength(in: t, range: NSRange(location: 0, length: 20), limit: 10) == 20)
    }
}
