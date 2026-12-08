import Testing
import Foundation
@testable import TexyCore

struct LineIndexTests {
    private func index(_ s: String) -> LineIndex { LineIndex(text: s as NSString) }

    @Test func emptyTextHasOneLine() {
        let i = index("")
        #expect(i.lineCount == 1)
        #expect(i.lineStarts == [0])
        #expect(i.line(forOffset: 0) == 0)
    }

    @Test func lineStartsForLF() {
        let i = index("ab\ncd\n\nef")
        #expect(i.lineStarts == [0, 3, 6, 7])
        #expect(i.lineCount == 4)
    }

    @Test func trailingTerminatorStartsAnEmptyLastLine() {
        #expect(index("Hello, Texy\n").lineStarts == [0, 12])
        #expect(index("a\r\n").lineStarts == [0, 3])
        #expect(index("a\r").lineStarts == [0, 2])
    }

    @Test func crlfIsOneTerminator() {
        #expect(index("a\r\nb\r\nc").lineStarts == [0, 3, 6])
    }

    @Test func loneCRIsATerminator() {
        #expect(index("a\rb\rc").lineStarts == [0, 2, 4])
    }

    @Test func mixedTerminators() {
        // a CR LF b LF c CR d CR CR e
        #expect(index("a\r\nb\nc\rd\r\re").lineStarts == [0, 3, 5, 7, 9, 10])
    }

    @Test func lineForOffset() {
        let i = index("ab\ncd\n\nef")   // starts 0,3,6,7; length 9
        #expect(i.line(forOffset: 0) == 0)
        #expect(i.line(forOffset: 2) == 0)   // the LF belongs to line 0
        #expect(i.line(forOffset: 3) == 1)
        #expect(i.line(forOffset: 5) == 1)
        #expect(i.line(forOffset: 6) == 2)
        #expect(i.line(forOffset: 7) == 3)
        #expect(i.line(forOffset: 9) == 3)   // end of text
        #expect(i.line(forOffset: 99) == 3)  // clamped
    }

    @Test func offsetBetweenCRAndLFBelongsToTheLineBefore() {
        let i = index("a\r\nb")
        #expect(i.line(forOffset: 2) == 0)
        #expect(i.line(forOffset: 3) == 1)
    }

    @Test func offsetForLine() {
        let i = index("ab\ncd\n\nef")
        #expect(i.offset(forLine: 0) == 0)
        #expect(i.offset(forLine: 1) == 3)
        #expect(i.offset(forLine: 3) == 7)
        #expect(i.offset(forLine: 4) == nil)
        #expect(i.offset(forLine: -1) == nil)
    }

    @Test func utf16OffsetsWithSurrogatePairs() {
        // "😀" is two UTF-16 units.
        let i = index("😀\nx")
        #expect(i.lineStarts == [0, 3])
    }

    // MARK: Incremental updates

    /// Applies `replace` to `text`, updates `idx` incrementally, and checks it against a full rebuild.
    private func check(_ initial: String, replace range: NSRange, with insert: String,
                       sourceLocation: SourceLocation = #_sourceLocation) {
        let text = NSMutableString(string: initial)
        var idx = LineIndex(text: text)
        text.replaceCharacters(in: range, with: insert)
        let insertLength = (insert as NSString).length
        idx.applyEdit(editedRange: NSRange(location: range.location, length: insertLength),
                      changeInLength: insertLength - range.length, in: text)
        #expect(idx.lineStarts == LineIndex(text: text).lineStarts,
                "\(initial.debugDescription) replace \(range) with \(insert.debugDescription)",
                sourceLocation: sourceLocation)
    }

    @Test func insertNewlineInMiddle() {
        check("abc\ndef", replace: NSRange(location: 1, length: 0), with: "\n")
    }

    @Test func insertPlainTextShiftsLaterLines() {
        check("a\nb\nc\n", replace: NSRange(location: 0, length: 0), with: "xyz")
    }

    @Test func deleteNewlineJoinsLines() {
        check("ab\ncd\nef", replace: NSRange(location: 2, length: 1), with: "")
    }

    @Test func pasteManyLines() {
        let lines = (1...10_000).map(String.init).joined(separator: "\n") + "\n"
        check("start\nend\n", replace: NSRange(location: 6, length: 0), with: lines)
    }

    @Test func insertingLFAfterCRMergesIntoCRLF() {
        check("a\rb", replace: NSRange(location: 2, length: 0), with: "\n")
    }

    @Test func insertingBetweenCRAndLFSplitsCRLF() {
        check("a\r\nb", replace: NSRange(location: 2, length: 0), with: "x")
    }

    @Test func deletingBetweenCRAndLFJoinsThemIntoCRLF() {
        check("a\rx\nb", replace: NSRange(location: 2, length: 1), with: "")
    }

    @Test func insertingCRBeforeLF() {
        check("a\nb", replace: NSRange(location: 1, length: 0), with: "\r")
    }

    @Test func editAtEndOfText() {
        check("a\nb", replace: NSRange(location: 3, length: 0), with: "\n")
        check("a\nb\n", replace: NSRange(location: 3, length: 1), with: "")
        check("a\r", replace: NSRange(location: 2, length: 0), with: "\n")
    }

    @Test func replaceEverything() {
        check("a\nb\nc", replace: NSRange(location: 0, length: 5), with: "x\r\ny")
        check("a\nb\nc", replace: NSRange(location: 0, length: 5), with: "")
        check("", replace: NSRange(location: 0, length: 0), with: "Hello, Texy\n")
    }

    @Test func randomEditsMatchFullRebuild() {
        var rng = SplitMix64(seed: 0x7E57)
        let alphabet: [String] = ["a", "b", "\n", "\r", "\r\n", "😀", "é"]
        let text = NSMutableString(string: "one\ntwo\r\nthree\rfour")
        var idx = LineIndex(text: text)
        for step in 0..<2_000 {
            let len = text.length
            let loc = Int(rng.next() % UInt64(len + 1))
            let del = min(Int(rng.next() % 4), len - loc)
            var insert = ""
            for _ in 0..<Int(rng.next() % 4) { insert += alphabet[Int(rng.next() % UInt64(alphabet.count))] }
            text.replaceCharacters(in: NSRange(location: loc, length: del), with: insert)
            let insLen = (insert as NSString).length
            idx.applyEdit(editedRange: NSRange(location: loc, length: insLen), changeInLength: insLen - del, in: text)
            let expected = LineIndex(text: text).lineStarts
            if idx.lineStarts != expected {
                Issue.record("step \(step): mismatch after replacing \(NSRange(location: loc, length: del)) with \(insert.debugDescription)")
                return
            }
        }
    }

    @Test func digitCount() {
        #expect(LineIndex.digitCount(of: 1) == 1)
        #expect(LineIndex.digitCount(of: 9) == 1)
        #expect(LineIndex.digitCount(of: 10) == 2)
        #expect(LineIndex.digitCount(of: 999_999) == 6)
        #expect(LineIndex.digitCount(of: 1_000_000) == 7)
    }
}

/// Small deterministic PRNG so the random-edit test is reproducible.
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
