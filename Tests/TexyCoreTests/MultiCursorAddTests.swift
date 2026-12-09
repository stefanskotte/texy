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
    @Test func selectAllMatchesFromWordMatchesWholeWordsOnly() {
        // From an empty caret: "foofoo" holds no whole-word "foo".
        let t = "foo bar foo foofoo foo" as NSString
        let s = MultiCursor.selectAllMatches(CaretSet([Caret(9)], primary: 0)!, in: t)!
        #expect(s.carets.map(\.range) == [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
                                          NSRange(location: 19, length: 3)])
        #expect(s.primary == 1)
        #expect(s.wholeWord)
    }
    @Test func selectAllMatchesFromUserSelectionMatchesInsideWords() {
        let t = "foo bar foo foofoo" as NSString
        let s = MultiCursor.selectAllMatches(CaretSet([Caret(anchor: 0, head: 3)], primary: 0)!, in: t)!
        #expect(s.carets.map(\.range) == [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
                                          NSRange(location: 12, length: 3), NSRange(location: 15, length: 3)])
        #expect(!s.wholeWord)
    }
    @Test func selectAllMatchesOnIdLeavesWidthAndValidAlone() {
        let t = "id = width + valid(id)" as NSString
        let s = MultiCursor.selectAllMatches(CaretSet([Caret(1)], primary: 0)!, in: t)!
        #expect(s.carets.map(\.range) == [NSRange(location: 0, length: 2), NSRange(location: 19, length: 2)])
    }
    @Test func nextMatchFromEmptyCaretSkipsInWordMatches() {
        let t = "foo foobar foo xfoo foo_ foo" as NSString
        let word = MultiCursor.addNextMatch(CaretSet([Caret(1)], primary: 0)!, in: t)!
        #expect(word.wholeWord)
        let two = MultiCursor.addNextMatch(word, in: t)!
        #expect(two.carets.last!.range == NSRange(location: 11, length: 3))
        let three = MultiCursor.addNextMatch(two, in: t)!
        #expect(three.carets.last!.range == NSRange(location: 25, length: 3))
        #expect(three.wholeWord)
        #expect(MultiCursor.addNextMatch(three, in: t) == nil)
    }
    @Test func nextMatchFromUserSelectionMatchesInsideWords() {
        let s = MultiCursor.addNextMatch(CaretSet([Caret(anchor: 0, head: 3)], primary: 0)!, in: "foo foobar")!
        #expect(s.carets.map(\.range) == [NSRange(location: 0, length: 3), NSRange(location: 4, length: 3)])
    }
    @Test func wholeWordSurvivesAddingAndDropsOnMoveAndEdit() {
        var s = CaretSet([Caret(anchor: 0, head: 3)], primary: 0)!
        s.wholeWord = true
        #expect(s.adding(Caret(5))!.wholeWord)
        #expect(!MultiCursor.move(s, .right, extend: false, in: "foo bar").wholeWord)
        #expect(!MultiCursor.insert("x", at: s, in: "foo bar").carets.wholeWord)
    }
    @Test func selectAllMatchesNonOverlapping() {
        let s = MultiCursor.selectAllMatches(CaretSet([Caret(anchor: 0, head: 2)], primary: 0)!, in: "aaaaa")!
        #expect(s.carets.map(\.range) == [NSRange(location: 0, length: 2), NSRange(location: 2, length: 2)])
    }
    @Test func selectAllMatchesNilWhenNothingNewOrOverLimit() {
        #expect(MultiCursor.selectAllMatches(CaretSet([Caret(anchor: 0, head: 3)], primary: 0)!, in: "foo bar") == nil)
        let many = String(repeating: "x ", count: 10_001) as NSString
        #expect(MultiCursor.selectAllMatches(CaretSet([Caret(anchor: 0, head: 1)], primary: 0)!, in: many) == nil)
    }
    @Test func selectAllMatchesUniqueWordIsSelected() {
        let s = MultiCursor.selectAllMatches(CaretSet([Caret(5)], primary: 0)!, in: "foo bar baz")!
        #expect(s.carets == [Caret(anchor: 4, head: 7)])
        #expect(MultiCursor.selectAllMatches(CaretSet([Caret(3)], primary: 0)!, in: "a  b") != nil)
        #expect(MultiCursor.selectAllMatches(CaretSet([Caret(2)], primary: 0)!, in: "a  b") == nil)
    }
    @Test func selectAllMatchesKeepsOtherCarets() {
        let t = "foo bar foo\nxyz" as NSString
        let s = MultiCursor.selectAllMatches(CaretSet([Caret(13), Caret(1)], primary: 1)!, in: t)!
        #expect(s.carets.map(\.range) == [NSRange(location: 0, length: 3), NSRange(location: 8, length: 3),
                                          NSRange(location: 13, length: 0)])
        #expect(s.carets[s.primary].range == NSRange(location: 0, length: 3))
    }
    @Test func selectAllMatchesAllowsExactlyTheLimit() {
        let text = String(repeating: "x ", count: CaretSet.limit) as NSString
        let s = MultiCursor.selectAllMatches(CaretSet([Caret(anchor: 0, head: 1)], primary: 0)!, in: text)
        #expect(s?.carets.count == CaretSet.limit)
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
    @Test func rectangleDisplayColumnsMatchTabAndSpaceIndent() {
        // Line 1: tab then "abcdef"; line 2: four spaces then "abcdef". Tab width 4: both start "a" at cell 4.
        let t = "\tabcdef\n    abcdef" as NSString
        let r = MultiCursor.rectangle(in: t, anchor: 0, head: 8, anchorColumn: 4, headColumn: 6, tabWidth: 4)!
        #expect(r.carets.map { t.substring(with: $0.range) } == ["ab", "ab"])
        #expect(r.carets.map(\.range) == [NSRange(location: 1, length: 2), NSRange(location: 12, length: 2)])
    }
    @Test func rectangleTabsStraddlingEdgesSnapOutward() {
        // "ab\tcd" with tab width 4: a=0 b=1 tab=2..3 c=4 d=5.
        let t = "ab\tcd\nab\tcd" as NSString
        // Left edge in the tab (cell 3) snaps to the tab's start; right edge in a tab snaps to its end.
        let left = MultiCursor.rectangle(in: t, anchor: 0, head: 6, anchorColumn: 3, headColumn: 5, tabWidth: 4)!
        #expect(left.carets.map(\.range) == [NSRange(location: 2, length: 2), NSRange(location: 8, length: 2)])
        let right = MultiCursor.rectangle(in: t, anchor: 0, head: 6, anchorColumn: 1, headColumn: 3, tabWidth: 4)!
        #expect(right.carets.map(\.range) == [NSRange(location: 1, length: 2), NSRange(location: 7, length: 2)])
        // Leftward drag: the right edge is the anchor, it still snaps to the tab's end.
        let back = MultiCursor.rectangle(in: t, anchor: 6, head: 0, anchorColumn: 3, headColumn: 1, tabWidth: 4)!
        #expect(back.carets.map(\.anchor) == [3, 9])
        #expect(back.carets.map(\.head) == [1, 7])
        // Past the line's end: content end.
        let past = MultiCursor.rectangle(in: t, anchor: 0, head: 6, anchorColumn: 5, headColumn: 40, tabWidth: 4)!
        #expect(past.carets.map(\.range) == [NSRange(location: 4, length: 1), NSRange(location: 10, length: 1)])
    }
    @Test func displayColumnExpandsTabs() {
        let t = "x\nab\tc\td" as NSString
        #expect(MultiCursor.displayColumn(at: 2, in: t, tabWidth: 4) == 0)
        #expect(MultiCursor.displayColumn(at: 5, in: t, tabWidth: 4) == 4)
        #expect(MultiCursor.displayColumn(at: 7, in: t, tabWidth: 4) == 8)
        #expect(MultiCursor.displayColumn(at: 7, in: t, tabWidth: 1) == 5)
    }
    @Test func rectangleTabWidthOneMatchesUTF16Columns() {
        let t = "a\tbcd\nab\tcd\n\t\tx" as NSString
        for (a, h) in [(0, 0), (1, 3), (3, 1), (2, 9)] {
            let one = MultiCursor.rectangle(in: t, anchor: 0, head: t.length, anchorColumn: a, headColumn: h, tabWidth: 1)
            let plain = MultiCursor.rectangle(in: t, anchor: 0, head: t.length, anchorColumn: a, headColumn: h)
            #expect(one == plain)
        }
        let r = MultiCursor.rectangle(in: t, anchor: 0, head: t.length, anchorColumn: 1, headColumn: 3, tabWidth: 1)!
        #expect(r.carets.map(\.range) == [NSRange(location: 1, length: 2), NSRange(location: 7, length: 2),
                                          NSRange(location: 13, length: 2)])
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
    @Test func rectanglePastEndPads() {
        let doc = "ab\nabcd\na" as NSString
        // drag at display column 6 from line 0 to line 2, zero width
        let s = MultiCursor.rectangle(in: doc, anchor: 2, head: 9, anchorColumn: 6, headColumn: 6, virtualSpace: true)!
        #expect(s.carets.map(\.head) == [2, 7, 9])
        #expect(s.carets.map(\.pad) == [4, 2, 5])
        #expect(s.carets.allSatisfy { $0.isEmpty })
    }
    @Test func rectangleWithWidthClampsShortLines() {
        let doc = "abcdefgh\nab" as NSString
        let s = MultiCursor.rectangle(in: doc, anchor: 2, head: 11, anchorColumn: 2, headColumn: 6, virtualSpace: true)!
        #expect(s.carets.map(\.range) == [NSRange(location: 2, length: 4), NSRange(location: 11, length: 0)])
        #expect(s.carets.map(\.pad) == [0, 0])
    }
    @Test func rectangleWithoutVirtualSpaceNeverPads() {
        let doc = "ab\nabcd\na" as NSString
        let s = MultiCursor.rectangle(in: doc, anchor: 2, head: 9, anchorColumn: 6, headColumn: 6)!
        #expect(s.carets.map(\.head) == [2, 7, 9])
        #expect(s.carets.map(\.pad) == [0, 0, 0])
    }
    @Test func rectangleVirtualSpacePadsPastTabExpandedWidth() {
        // "\tx" is 5 cells wide at tab width 4: column 8 is 3 past its end.
        let doc = "\tx\nabcdefghij" as NSString
        let s = MultiCursor.rectangle(in: doc, anchor: 0, head: 3, anchorColumn: 8, headColumn: 8, tabWidth: 4,
                                      virtualSpace: true)!
        #expect(s.carets.map(\.head) == [2, 11])
        #expect(s.carets.map(\.pad) == [3, 0])
    }
    @Test func mergingPaddedCaretsKeepsTheLaterOnesPad() {
        let s = CaretSet([Caret(anchor: 2, head: 2, pad: 4)], primary: 0)!.adding(Caret(anchor: 2, head: 2, pad: 7))!
        #expect(s.carets == [Caret(anchor: 2, head: 2, pad: 7)])
        let t = CaretSet([Caret(anchor: 2, head: 2, pad: 4)], primary: 0)!.adding(Caret(2))!
        #expect(t.carets == [Caret(2)])
    }
    @Test func addingKeepsPadOfAPaddedCaret() {
        let s = CaretSet([Caret(0)], primary: 0)!.adding(Caret(anchor: 2, head: 2, pad: 3))!
        #expect(s.primaryCaret.pad == 3)
        #expect(Caret(anchor: 2, head: 2, pad: 3) != Caret(2))
    }
    @Test func clickCaretPadsOnlyPastTheLineEnd() {
        let doc = "ab\n\tx\nabcd" as NSString
        #expect(MultiCursor.clickCaret(at: 2, column: 6, tabWidth: 4, in: doc) == Caret(anchor: 2, head: 2, pad: 4))
        #expect(MultiCursor.clickCaret(at: 2, column: 2, tabWidth: 4, in: doc) == Caret(2))
        #expect(MultiCursor.clickCaret(at: 1, column: 6, tabWidth: 4, in: doc) == Caret(1))   // not at content end
        #expect(MultiCursor.clickCaret(at: 5, column: 7, tabWidth: 4, in: doc) == Caret(anchor: 5, head: 5, pad: 2))
        #expect(MultiCursor.clickCaret(at: 10, column: 9, tabWidth: 4, in: doc) == Caret(anchor: 10, head: 10, pad: 5))
    }
}
