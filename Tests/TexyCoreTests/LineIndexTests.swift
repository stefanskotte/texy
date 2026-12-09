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

    // MARK: applyEdits (several replacements as one edit)

    /// Applies `replacements` (old coordinates, ascending) to `text`, updates an index of the old text
    /// with `applyEdits`, and returns it with a fresh index of the new text.
    private func edited(_ text: String, _ replacements: [Replacement]) -> (updated: [Int], fresh: [Int]) {
        let doc = NSMutableString(string: text)
        var idx = LineIndex(text: doc)
        for r in replacements.reversed() { doc.replaceCharacters(in: r.range, with: r.string) }
        idx.applyEdits(replacements, in: doc)
        #expect(idx.length == doc.length)
        return (idx.lineStarts, LineIndex(text: doc).lineStarts)
    }

    private func at(_ location: Int, _ length: Int, _ string: String) -> Replacement {
        Replacement(range: NSRange(location: location, length: length), string: string)
    }

    private func at(_ location: Int, _ string: String) -> Replacement { at(location, 0, string) }

    @Test func applyEditsAtFirstAndLastLineOfALongText() {
        let text = (0..<1000).map { "line \($0)" }.joined(separator: "\n")
        let lastLine = (text as NSString).range(of: "line 999").location
        let length = (text as NSString).length
        let cases: [[Replacement]] = [
            [at(0, "X"), at(lastLine, "X")],
            [at(0, "X\n"), at(length, "\nY")],                  // splits lines at both ends
            [at(4, 1, ""), at(lastLine - 1, 1, "")],              // joins line 998 and 999
            [at(0, 6, ""), at(length - 3, 3, "a\r\nb\rc")],       // deletes, CRLF and CR
        ]
        for c in cases {
            let r = edited(text, c)
            #expect(r.updated == r.fresh)
        }
    }

    @Test func applyEditsWithCRLF() {
        // Splitting and forming CRLF pairs at the edges of replacements.
        let cases: [(String, [Replacement])] = [
            ("a\r\nb\r\nc", [at(1, 1, ""), at(5, 1, "")]),     // CR removed: the LF alone ends the line
            ("a\rb\rc", [at(2, "\n"), at(4, "\n")]),            // LF after CR: CR LF counts once
            ("a\r\nb\r\nc", [at(2, "x"), at(5, "y")]),          // between CR and LF: both break
            ("ab\ncd\nef", [at(1, 1, "\r"), at(2, 1, "\n"), at(6, "\r\n")]),  // touching replacements
        ]
        for (text, c) in cases {
            let r = edited(text, c)
            #expect(r.updated == r.fresh, "\(text.debugDescription)")
        }
    }

    @Test func applyEditsJoinsAndSplitsLines() {
        let text = "ab\ncd\nef\ngh"
        for c in [[at(2, 1, ""), at(8, 1, "")],                    // joins two pairs of lines
                  [at(1, "\n"), at(4, "\n\n"), at(10, "\r")],     // splits three lines
                  [at(0, 11, "")],                                   // one replacement, everything
                  [at(2, 4, " "), at(9, 2, "\n\n")]] {
            let r = edited(text, c)
            #expect(r.updated == r.fresh)
        }
    }

    @Test func applyEditsMatchesAFreshIndexForRandomCaretEdits() {
        var rng = SplitMix64(seed: 42)
        let alphabet: [String] = ["a", "b", "\n", "\r", "\r\n", " "]
        for step in 0..<500 {
            var text = ""
            for _ in 0..<Int(rng.next() % 40) { text += alphabet[Int(rng.next() % UInt64(alphabet.count))] }
            let length = (text as NSString).length
            var replacements: [Replacement] = []
            var position = 0
            while position <= length, replacements.count < 6 {
                position += Int(rng.next() % 6)
                guard position <= length else { break }
                let deleted = min(Int(rng.next() % 3), length - position)
                var insert = ""
                for _ in 0..<Int(rng.next() % 3) { insert += alphabet[Int(rng.next() % UInt64(alphabet.count))] }
                replacements.append(at(position, deleted, insert))
                position += deleted + Int(rng.next() % 2)   // sometimes touching the next one
            }
            let r = edited(text, replacements)
            if r.updated != r.fresh {
                Issue.record("step \(step): \(text.debugDescription) \(replacements)")
                return
            }
        }
    }

    @Test func applyEditsWithInconsistentInputRebuilds() {
        var idx = LineIndex(text: "ab\ncd")
        idx.applyEdits([at(0, "x")], in: "x\nyy\nzz")   // length doesn't match the replacements
        #expect(idx.lineStarts == LineIndex(text: "x\nyy\nzz").lineStarts)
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
