import Testing
import Foundation
@testable import TexyCore

struct MultiCursorDeleteTests {
    private func apply(_ e: MultiEdit, to text: String) -> String {
        var s = text as NSString
        for r in e.replacements.reversed() { s = s.replacingCharacters(in: r.range, with: r.string) as NSString }
        return s as String
    }
    private func run(_ text: String, _ carets: [Caret], _ motion: CaretMotion) -> (String, [Int])? {
        guard let e = MultiCursor.deleteTo(motion, at: CaretSet(carets, primary: 0)!, in: text as NSString) else { return nil }
        return (apply(e, to: text), e.carets.carets.map(\.head))
    }

    @Test func deleteWordBackwardAtEveryCaret() {
        let r = run("foo bar\nbaz qux", [Caret(7), Caret(15)], .wordLeft)!
        #expect(r.0 == "foo \nbaz ")
        #expect(r.1 == [4, 9])
    }
    @Test func deleteWordForwardAtEveryCaret() {
        let r = run("foo bar\nbaz qux", [Caret(3), Caret(11)], .wordRight)!
        #expect(r.0 == "foo\nbaz")
        #expect(r.1 == [3, 7])
    }
    @Test func deleteToLineStartAndLineEnd() {
        #expect(run("ab cd\nef gh", [Caret(3), Caret(9)], .lineStart)!.0 == "cd\ngh")
        #expect(run("ab cd\nef gh", [Caret(3), Caret(9)], .lineEnd)!.0 == "ab \nef ")
    }
    @Test func deleteAtLineEdgeJoinsLines() {
        // ⌃K at a line's end removes the line break; ⌘⌫ at a line's start removes the one before it.
        #expect(run("ab\r\ncd\nef", [Caret(2), Caret(6)], .lineEnd)!.0 == "abcdef")
        #expect(run("ab\ncd\nef", [Caret(3), Caret(6)], .lineStart)!.0 == "abcdef")
    }
    @Test func deleteWordBackwardOverComposedCharacters() {
        #expect(run("a 👍🏽x", [Caret(7)], .wordLeft)!.0 == "a 👍🏽")
    }
    @Test func selectionsDeleteTheirSelection() {
        let r = run("foo bar\nbaz qux", [Caret(anchor: 0, head: 2), Caret(15)], .wordLeft)!
        #expect(r.0 == "o bar\nbaz ")
    }
    @Test func overlappingTargetsMergeAndNothingIsNil() {
        // Both carets reach back into "foo": one deletion.
        #expect(run("foo bar", [Caret(1), Caret(2)], .wordLeft)!.0 == "o bar")
        #expect(run("ab\ncd", [Caret(0), Caret(3)], .documentStart) != nil)
        #expect(run("ab", [Caret(0)], .wordLeft) == nil)
    }
}
