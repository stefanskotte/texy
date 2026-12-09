import Testing
import Foundation
@testable import TexyCore

struct MultiCursorAddTests {
    @Test func nextMatchSelectsWordThenAddsMatches() {
        let t = "foo bar foo foo" as NSString
        let word = MultiCursor.addNextMatch(CaretSet([Caret(1)], primary: 0)!, in: t)!
        #expect(word.carets == [Caret(anchor: 0, head: 3)])
        let two = MultiCursor.addNextMatch(word, in: t)!
        #expect(two.carets.map(\.range) == [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3)])
        #expect(two.primary == 1)
        let three = MultiCursor.addNextMatch(two, in: t)!
        #expect(MultiCursor.addNextMatch(three, in: t) == nil)  // all three taken
    }
    @Test func nextMatchWraps() {
        let s = CaretSet([Caret(anchor: 8, head: 11)], primary: 0)!
        #expect(MultiCursor.addNextMatch(s, in: "foo bar foo")!.carets.count == 2)
    }
    @Test func nextMatchWordNextToCaretAndNoWord() {
        #expect(MultiCursor.addNextMatch(CaretSet([Caret(3)], primary: 0)!, in: "foo bar")!.carets
                == [Caret(anchor: 0, head: 3)])
        #expect(MultiCursor.addNextMatch(CaretSet([Caret(1)], primary: 0)!, in: "a  b")!.carets
                == [Caret(anchor: 0, head: 1)])
        #expect(MultiCursor.addNextMatch(CaretSet([Caret(2)], primary: 0)!, in: "a  b") == nil)
    }
    @Test func nextMatchIsCaseSensitiveAndLiteral() {
        let s = CaretSet([Caret(anchor: 0, head: 3)], primary: 0)!
        #expect(MultiCursor.addNextMatch(s, in: "foo FOO f.o") == nil)
    }
    @Test func nextMatchStopsAtLimit() {
        let n = CaretSet.limit
        let doc = String(repeating: "a ", count: n + 1) as NSString
        let carets = (0..<n).map { Caret(anchor: $0 * 2, head: $0 * 2 + 1) }
        #expect(MultiCursor.addNextMatch(CaretSet(carets, primary: n - 1)!, in: doc) == nil)
    }
    @Test func splitIntoLines() {
        let s = CaretSet([Caret(anchor: 1, head: 7)], primary: 0)!   // "ab\ncd\nef", from b to e
        #expect(MultiCursor.splitIntoLines(s, in: "ab\ncd\nef")!.carets.map(\.head) == [2, 5, 7])
    }
    @Test func splitIntoLinesSkipsLineAfterTrailingBreakAndKeepsEmpty() {
        let s = CaretSet([Caret(anchor: 0, head: 6), Caret(8)], primary: 0)!
        #expect(MultiCursor.splitIntoLines(s, in: "ab\ncd\nef")!.carets.map(\.head) == [2, 5, 8])
    }
    @Test func splitIntoLinesOverLimitIsNil() {
        let doc = String(repeating: "\n", count: CaretSet.limit + 5) as NSString
        let s = CaretSet([Caret(anchor: 0, head: doc.length)], primary: 0)!
        #expect(MultiCursor.splitIntoLines(s, in: doc) == nil)
    }
    @Test func addBelowUsesColumnAndStopsAtLastLine() {
        let t = "abc\nabc\nabc" as NSString
        let one = MultiCursor.addVertical(CaretSet([Caret(2)], primary: 0)!, up: false, in: t)!
        #expect(one.carets.map(\.head) == [2, 6])
        let two = MultiCursor.addVertical(one, up: false, in: t)!
        #expect(MultiCursor.addVertical(two, up: false, in: t) == nil)
    }
    @Test func addAboveClampsToShortLineAndKeepsGoalColumn() {
        let t = "abcd\na\nabcd" as NSString
        let one = MultiCursor.addVertical(CaretSet([Caret(10)], primary: 0)!, up: true, in: t)!
        #expect(one.carets.map(\.head) == [6, 10])
        let two = MultiCursor.addVertical(one, up: true, in: t)!
        #expect(two.carets.map(\.head) == [3, 6, 10])
        #expect(MultiCursor.addVertical(two, up: true, in: t) == nil)
    }
    @Test func rectangleClampsShortLines() {
        let t = "abcd\na\nabcd" as NSString
        let r = MultiCursor.rectangle(in: t, anchor: 1, head: 10, anchorColumn: 1, headColumn: 3)!
        #expect(r.carets.map(\.range) == [NSRange(location: 1, length: 2), NSRange(location: 6, length: 0),
                                          NSRange(location: 8, length: 2)])
        #expect(r.primary == 2)
    }
    @Test func rectangleUpwardAndZeroWidth() {
        let t = "abcd\nabcd\nabcd" as NSString
        let r = MultiCursor.rectangle(in: t, anchor: 12, head: 2, anchorColumn: 2, headColumn: 2)!
        #expect(r.carets.map(\.head) == [2, 7, 12])
        #expect(r.primary == 0)
    }
    @Test func rectanglePastLimitIsNil() {
        let doc = String(repeating: "\n", count: CaretSet.limit + 5) as NSString
        #expect(MultiCursor.rectangle(in: doc, anchor: 0, head: doc.length, anchorColumn: 0, headColumn: 0) == nil)
    }
    @Test func addVerticalStepsFromSelectionEdge() {
        let t = "aaa\nbbb\nccc\nddd" as NSString
        // Selection from line 1 start to line 2 col 2, head on the lower line.
        let sel = CaretSet([Caret(anchor: 4, head: 10)], primary: 0)!
        let up = MultiCursor.addVertical(sel, up: true, in: t)!
        #expect(up.carets.map(\.range) == [NSRange(location: 2, length: 0), NSRange(location: 4, length: 6)])
        let down = MultiCursor.addVertical(CaretSet([Caret(anchor: 10, head: 4)], primary: 0)!, up: false, in: t)!
        #expect(down.carets.last!.range == NSRange(location: 12, length: 0))
    }
    @Test func rectangleLeftwardDragKeepsDirection() {
        let t = "abcd\nabcd" as NSString
        let r = MultiCursor.rectangle(in: t, anchor: 3, head: 6, anchorColumn: 3, headColumn: 1)!
        #expect(r.carets.map(\.anchor) == [3, 8])
        #expect(r.carets.map(\.head) == [1, 6])
        #expect(r.primary == 1)
    }
    @Test func addBelowSelectionEndingAtLineStartUsesNextLine() {
        let t = "aaa\nbbb\nccc\nddd" as NSString
        // Head at column 1 of line 1; the selection ends at the start of line 2, which it does not cover.
        let s = CaretSet([Caret(anchor: 8, head: 5)], primary: 0)!
        #expect(MultiCursor.addVertical(s, up: false, in: t)!.carets.last!.range == NSRange(location: 9, length: 0))
    }
    @Test func addBelowSkipsLineWhoseCaretWouldMergeIntoSelectionEnd() {
        let t = "aaa\nbbb\nccc\nddd" as NSString
        // Column 0 on line 2 (offset 8) touches the selection end and would merge, so the next line is used.
        let z = CaretSet([Caret(anchor: 4, head: 8)], primary: 0)!
        let r = MultiCursor.addVertical(z, up: false, in: t)!
        #expect(r.carets.map(\.range) == [NSRange(location: 4, length: 4), NSRange(location: 12, length: 0)])
    }
    @Test func addBelowIsNilWhenOnlyMergingLinesRemain() {
        let t = "aaa\nbbb\nccc" as NSString
        // Only line 2 is left and its column-0 caret merges into the selection end: nothing to add.
        let z = CaretSet([Caret(anchor: 4, head: 8)], primary: 0)!
        #expect(MultiCursor.addVertical(z, up: false, in: t) == nil)
    }
}
