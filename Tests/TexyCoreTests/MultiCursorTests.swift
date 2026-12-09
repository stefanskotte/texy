import Testing
import Foundation
@testable import TexyCore

struct MultiCursorTests {
    /// Applies the replacements from the end backwards.
    private func apply(_ e: MultiEdit, to text: String) -> String {
        var s = text as NSString
        for r in e.replacements.reversed() { s = s.replacingCharacters(in: r.range, with: r.string) as NSString }
        return s as String
    }

    @Test func insertAtThreeCarets() {
        let s = CaretSet([Caret(0), Caret(3), Caret(6)], primary: 2)!
        let e = MultiCursor.insert("X", at: s, in: "ab\ncd\nef")
        #expect(apply(e, to: "ab\ncd\nef") == "Xab\nXcd\nXef")
        #expect(e.carets.carets.map(\.head) == [1, 5, 9])
        #expect(e.carets.primary == 2)
    }

    @Test func insertReplacesSelections() {
        let s = CaretSet([Caret(anchor: 0, head: 2), Caret(anchor: 6, head: 8)], primary: 0)!
        #expect(apply(MultiCursor.insert("-", at: s, in: "ab\ncd\nef"), to: "ab\ncd\nef") == "-\ncd\n-")
    }

    @Test func insertLeavesEmptyCaretsAfterText() {
        let s = CaretSet([Caret(anchor: 2, head: 0), Caret(4)], primary: 0)!
        let e = MultiCursor.insert("xy", at: s, in: "ab\ncd")
        #expect(e.carets.carets == [Caret(2), Caret(6)])
    }

    @Test func normalizeMergesOverlapsAndDuplicates() {
        let s = CaretSet([Caret(4), Caret(anchor: 1, head: 5), Caret(4), Caret(8)], primary: 3)!
        #expect(s.carets.map(\.range) == [NSRange(location: 1, length: 4), NSRange(location: 8, length: 0)])
        #expect(s.primary == 1)
    }

    @Test func normalizeSortsAndKeepsTouchingSelectionsApart() {
        let s = CaretSet([Caret(anchor: 2, head: 4), Caret(anchor: 0, head: 2)], primary: 0)!
        #expect(s.carets.map(\.range) == [NSRange(location: 0, length: 2), NSRange(location: 2, length: 2)])
        #expect(s.primary == 1)   // follows the caret it was
    }

    @Test func normalizeMergesEmptyCaretTouchingSelectionEnd() {
        let s = CaretSet([Caret(anchor: 5, head: 1), Caret(5)], primary: 1)!
        #expect(s.carets.count == 1)
        #expect(s.carets[0].range == NSRange(location: 1, length: 4))
        #expect(s.carets[0].head == 1 && s.carets[0].anchor == 5)   // keeps the selection's direction
        #expect(s.primary == 0)
    }

    @Test func mergedCaretTakesHeadDirectionOfTheLaterOne() {
        let s = CaretSet([Caret(anchor: 0, head: 3), Caret(anchor: 5, head: 2)], primary: 0)!
        #expect(s.carets == [Caret(anchor: 5, head: 0)])
    }

    @Test func limit() {
        #expect(CaretSet((0..<10_001).map { Caret($0) }, primary: 0) == nil)
        let full = CaretSet((0..<10_000).map { Caret($0 * 2) }, primary: 0)!
        #expect(full.adding(Caret(20_001)) == nil)
    }

    @Test func addingMakesNewCaretPrimary() {
        let s = CaretSet([Caret(5)], primary: 0)!.adding(Caret(1))!
        #expect(s.carets.map(\.head) == [1, 5])
        #expect(s.primaryCaret == Caret(1))
    }

    @Test func deleteBackwardRemovesCRLFAsOne() {
        let s = CaretSet([Caret(4)], primary: 0)!
        #expect(apply(MultiCursor.deleteBackward(at: s, in: "ab\r\ncd")!, to: "ab\r\ncd") == "abcd")
    }

    @Test func deleteForwardRemovesCRLFAsOne() {
        let s = CaretSet([Caret(2)], primary: 0)!
        let e = MultiCursor.deleteForward(at: s, in: "ab\r\ncd")!
        #expect(apply(e, to: "ab\r\ncd") == "abcd")
        #expect(e.carets.carets == [Caret(2)])
    }

    @Test func deleteBackwardRemovesComposedCharacter() {
        let t = "a👍🏽b" as NSString
        let s = CaretSet([Caret(5)], primary: 0)!
        #expect(apply(MultiCursor.deleteBackward(at: s, in: t)!, to: t as String) == "ab")
    }

    @Test func deleteForwardRemovesComposedCharacter() {
        let t = "a👍🏽b" as NSString
        let s = CaretSet([Caret(1)], primary: 0)!
        #expect(apply(MultiCursor.deleteForward(at: s, in: t)!, to: t as String) == "ab")
    }

    @Test func deleteRemovesSelectionsAndCollapsesCarets() {
        let s = CaretSet([Caret(anchor: 0, head: 2), Caret(anchor: 6, head: 4)], primary: 1)!
        let e = MultiCursor.deleteBackward(at: s, in: "ab\ncd\nef")!
        #expect(apply(e, to: "ab\ncd\nef") == "\ncef")
        #expect(e.carets.carets == [Caret(0), Caret(2)])
        #expect(e.carets.primary == 1)
    }

    @Test func adjacentDeletesMergeWithoutOverlap() {
        let s = CaretSet([Caret(1), Caret(2)], primary: 1)!
        let e = MultiCursor.deleteBackward(at: s, in: "abc")!
        #expect(apply(e, to: "abc") == "c")
        #expect(e.carets.carets == [Caret(0)])
        #expect(e.replacements.count == 1)
    }

    @Test func deleteAtEdgesIsNilOrSkips() {
        #expect(MultiCursor.deleteBackward(at: CaretSet([Caret(0)], primary: 0)!, in: "ab") == nil)
        #expect(MultiCursor.deleteForward(at: CaretSet([Caret(2)], primary: 0)!, in: "ab") == nil)
        let mixed = MultiCursor.deleteBackward(at: CaretSet([Caret(0), Caret(2)], primary: 0)!, in: "ab")!
        #expect(apply(mixed, to: "ab") == "a")
        #expect(mixed.carets.carets == [Caret(0), Caret(1)])
    }

    @Test func pasteDistributesOneLinePerCaret() {
        let s = CaretSet([Caret(0), Caret(3)], primary: 0)!
        #expect(apply(MultiCursor.paste("1\n2\n", at: s, in: "ab\ncd")!, to: "ab\ncd") == "1ab\n2cd")
        #expect(apply(MultiCursor.paste("1\n2\n3", at: s, in: "ab\ncd")!, to: "ab\ncd") == "1\n2\n3ab\n1\n2\n3cd")
        #expect(apply(MultiCursor.paste("1\r\n2", at: s, in: "ab\ncd")!, to: "ab\ncd") == "1ab\n2cd")
        #expect(apply(MultiCursor.paste("1\r2", at: s, in: "ab\ncd")!, to: "ab\ncd") == "1ab\n2cd")
    }

    @Test func copyJoinsSelectionsSkippingEmpty() {
        let s = CaretSet([Caret(anchor: 0, head: 2), Caret(4), Caret(anchor: 6, head: 8)], primary: 0)!
        #expect(MultiCursor.copyText(at: s, in: "ab\ncd\nef", lineBreak: "\n") == "ab\nef")
        #expect(MultiCursor.copyText(at: s, in: "ab\ncd\nef", lineBreak: "\r\n") == "ab\r\nef")
        #expect(MultiCursor.copyText(at: CaretSet([Caret(1), Caret(4)], primary: 0)!, in: "ab\ncd", lineBreak: "\n") == nil)
    }

    @Test func shiftForOutsideEdit() {
        let s = CaretSet([Caret(1), Caret(5)], primary: 0)!
        let shifted = s.shiftedForEdit(at: NSRange(location: 1, length: 0), changeInLength: 1)
        #expect(shifted.carets.map(\.head) == [2, 6])
    }

    @Test func shiftMovesCaretsInsideEditToItsNewEnd() {
        let s = CaretSet([Caret(0), Caret(3), Caret(9)], primary: 0)!
        // Range 2..6 replaced by 1 unit (change -3): caret 3 is inside, caret 9 shifts.
        let shifted = s.shiftedForEdit(at: NSRange(location: 2, length: 4), changeInLength: -3)
        #expect(shifted.carets.map(\.head) == [0, 3, 6])
    }

    @Test func pastePastTheSizeCapIsRefused() {
        let doc = String(repeating: "a", count: 1_000) as NSString
        let set = CaretSet((0..<1_000).map { Caret($0) }, primary: 0)!
        let clip = String(repeating: "x", count: MultiCursor.pasteLimit / 1_000 + 1)
        #expect(MultiCursor.paste(clip, at: set, in: doc) == nil)
        let small = String(repeating: "x", count: MultiCursor.pasteLimit / 1_000)
        #expect(MultiCursor.paste(small, at: set, in: doc) != nil)
    }
}
