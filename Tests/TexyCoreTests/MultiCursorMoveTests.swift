import Testing
import Foundation
@testable import TexyCore

struct MultiCursorMoveTests {
    @Test func rightCollapsesSelectionThenSteps() {
        let s = CaretSet([Caret(anchor: 0, head: 2)], primary: 0)!
        #expect(MultiCursor.move(s, .right, extend: false, in: "abc").carets == [Caret(2)])
    }
    @Test func rightStepsOverCRLFAndEmoji() {
        #expect(MultiCursor.move(CaretSet([Caret(2)], primary: 0)!, .right, extend: false, in: "ab\r\ncd").carets == [Caret(4)])
        #expect(MultiCursor.move(CaretSet([Caret(1)], primary: 0)!, .right, extend: false, in: "a👍🏽b").carets == [Caret(5)])
    }
    @Test func leftCollapsesToStartAndStepsOverCRLF() {
        let s = CaretSet([Caret(anchor: 3, head: 1)], primary: 0)!
        #expect(MultiCursor.move(s, .left, extend: false, in: "abcd").carets == [Caret(1)])
        #expect(MultiCursor.move(CaretSet([Caret(4)], primary: 0)!, .left, extend: false, in: "ab\r\ncd").carets == [Caret(2)])
    }
    @Test func downKeepsGoalColumnThroughShortLine() {
        let t = "abcdef\nab\nabcdef" as NSString
        let one = MultiCursor.move(CaretSet([Caret(5)], primary: 0)!, .down, extend: false, in: t)
        #expect(one.carets.map(\.head) == [9])
        let two = MultiCursor.move(one, .down, extend: false, in: t)
        #expect(two.carets.map(\.head) == [15])
    }
    @Test func goalColumnClearedByOtherMotion() {
        let t = "abcdef\nab\nabcdef" as NSString
        let one = MultiCursor.move(CaretSet([Caret(5)], primary: 0)!, .down, extend: false, in: t)
        #expect(one.carets[0].goalColumn == 5)
        #expect(MultiCursor.move(one, .left, extend: false, in: t).carets[0].goalColumn == nil)
    }
    @Test func upOnFirstLineGoesToStart() {
        #expect(MultiCursor.move(CaretSet([Caret(2)], primary: 0)!, .up, extend: false, in: "abc\nd").carets == [Caret(0)])
    }
    @Test func downOnLastLineGoesToEnd() {
        #expect(MultiCursor.move(CaretSet([Caret(5)], primary: 0)!, .down, extend: false, in: "abc\nde").carets == [Caret(6)])
    }
    @Test func verticalClampSnapsToCharacterBoundary() {
        // Goal column 2 would fall inside the emoji on the next line.
        let t = "abcd\na👍b" as NSString
        let s = MultiCursor.move(CaretSet([Caret(2)], primary: 0)!, .down, extend: false, in: t)
        #expect(s.carets.map(\.head) == [6])
    }
    @Test func caretsMergeWhenMovesMeet() {
        let s = CaretSet([Caret(0), Caret(1)], primary: 1)!
        #expect(MultiCursor.move(s, .left, extend: false, in: "ab").carets == [Caret(0)])
    }
    @Test func extendMovesHeadOnly() {
        let s = MultiCursor.move(CaretSet([Caret(1)], primary: 0)!, .lineEnd, extend: true, in: "abc\nd")
        #expect(s.carets == [Caret(anchor: 1, head: 3)])
    }
    @Test func wordMoves() {
        let t = "foo_bar, baz" as NSString
        #expect(MultiCursor.move(CaretSet([Caret(0)], primary: 0)!, .wordRight, extend: false, in: t).carets == [Caret(7)])
        #expect(MultiCursor.move(CaretSet([Caret(12)], primary: 0)!, .wordLeft, extend: false, in: t).carets == [Caret(9)])
    }
    @Test func lineStartEndAroundCRLF() {
        let t = "ab\r\ncd" as NSString
        #expect(MultiCursor.move(CaretSet([Caret(1)], primary: 0)!, .lineEnd, extend: false, in: t).carets == [Caret(2)])
        #expect(MultiCursor.move(CaretSet([Caret(5)], primary: 0)!, .lineStart, extend: false, in: t).carets == [Caret(4)])
    }
    @Test func documentStartEndAndPrimaryKept() {
        let s = CaretSet([Caret(1), Caret(4)], primary: 0)!
        let e = MultiCursor.move(s, .documentEnd, extend: false, in: "abcdef")
        #expect(e.carets == [Caret(6)])
        #expect(e.primary == 0)
        #expect(MultiCursor.move(e, .documentStart, extend: true, in: "abcdef").carets == [Caret(anchor: 6, head: 0)])
    }
    @Test func leftInVirtualSpaceDecrementsPad() {
        let s = CaretSet([Caret(anchor: 2, head: 2, pad: 2)], primary: 0)!
        let one = MultiCursor.move(s, .left, extend: false, in: "ab\ncd")
        #expect(one.carets == [Caret(anchor: 2, head: 2, pad: 1)])
        let two = MultiCursor.move(one, .left, extend: false, in: "ab\ncd")
        #expect(two.carets == [Caret(2)])
        #expect(MultiCursor.move(two, .left, extend: false, in: "ab\ncd").carets == [Caret(1)])
    }
    @Test func otherMotionsDropPadThenMove() {
        let s = CaretSet([Caret(anchor: 2, head: 2, pad: 2)], primary: 0)!
        #expect(MultiCursor.move(s, .right, extend: false, in: "ab\ncd").carets == [Caret(3)])
        #expect(MultiCursor.move(s, .down, extend: false, in: "ab\ncd").carets.map(\.head) == [5])
        #expect(MultiCursor.move(s, .down, extend: false, in: "ab\ncd").carets[0].pad == 0)
        #expect(MultiCursor.move(s, .lineEnd, extend: false, in: "ab\ncd").carets == [Caret(2)])
    }
}
