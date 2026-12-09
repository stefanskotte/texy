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

    // MARK: Virtual space

    @Test func insertPads() {
        let doc = "ab\nabcd\na" as NSString
        let set = MultiCursor.rectangle(in: doc, anchor: 2, head: 9, anchorColumn: 6, headColumn: 6, virtualSpace: true)!
        let e = MultiCursor.insert("x", at: set, in: doc)
        #expect(apply(e, to: "ab\nabcd\na") == "ab    x\nabcd  x\na     x")
        #expect(e.carets.carets.allSatisfy { $0.pad == 0 })
        #expect(e.carets.carets.map(\.head) == [7, 15, 23])
    }
    @Test func pastePads() {
        let doc = "ab\nabcd" as NSString
        let set = CaretSet([Caret(anchor: 2, head: 2, pad: 2), Caret(anchor: 7, head: 7, pad: 1)], primary: 1)!
        let one = MultiCursor.paste("1\n2", at: set, in: doc)!
        #expect(apply(one, to: doc as String) == "ab  1\nabcd 2")
        let all = MultiCursor.paste("z", at: set, in: doc)!
        #expect(apply(all, to: doc as String) == "ab  z\nabcd z")
        #expect(all.carets.carets.allSatisfy { $0.pad == 0 })
    }
    @Test func backspaceInVirtualSpaceMovesLeft() {
        let doc = "ab\nabcd" as NSString
        let set = CaretSet([Caret(anchor: 2, head: 2, pad: 3), Caret(anchor: 7, head: 7, pad: 1)], primary: 0)!
        let e = MultiCursor.deleteBackward(at: set, in: doc)!
        #expect(e.replacements.isEmpty)
        #expect(e.carets.carets.map(\.pad) == [2, 0])
        #expect(e.carets.carets.map(\.head) == [2, 7])
    }
    @Test func backspaceMixesPadAndText() {
        // A plain caret deletes "a" on the padded caret's line; the padded caret stays at content end.
        let doc = "abcd" as NSString
        let set = CaretSet([Caret(1), Caret(anchor: 4, head: 4, pad: 2)], primary: 1)!
        let e = MultiCursor.deleteBackward(at: set, in: doc)!
        #expect(apply(e, to: "abcd") == "bcd")
        #expect(e.carets.carets == [Caret(0), Caret(anchor: 3, head: 3, pad: 1)])
    }
    @Test func deleteForwardAndDeleteToInVirtualSpaceClearPadOnly() {
        let doc = "ab\ncd" as NSString
        let set = CaretSet([Caret(anchor: 2, head: 2, pad: 3), Caret(anchor: 5, head: 5, pad: 1)], primary: 1)!
        let fwd = MultiCursor.deleteForward(at: set, in: doc)!
        #expect(fwd.replacements.isEmpty)
        #expect(fwd.carets.carets == [Caret(2), Caret(5)])
        for motion in [CaretMotion.wordLeft, .wordRight, .lineStart, .lineEnd] {
            let e = MultiCursor.deleteTo(motion, at: set, in: doc)!
            #expect(e.replacements.isEmpty)
            #expect(e.carets.carets == [Caret(2), Caret(5)])
        }
        // Nothing padded and nothing to delete: still nil.
        #expect(MultiCursor.deleteForward(at: CaretSet([Caret(5)], primary: 0)!, in: doc) == nil)
    }
    @Test func deleteThatJoinsAPaddedCaretsLineDropsItsPad() {
        // The caret at the start of line 1 deletes the line break the padded caret on line 0 sits before.
        let doc = "ab\ncd" as NSString
        let set = CaretSet([Caret(anchor: 2, head: 2, pad: 3), Caret(3)], primary: 1)!
        let e = MultiCursor.deleteBackward(at: set, in: doc)!
        #expect(apply(e, to: "ab\ncd") == "abcd")
        #expect(e.carets.carets == [Caret(2)])
    }
    @Test func copyWithPaddedEmptyCaretsIsNil() {
        let set = CaretSet([Caret(anchor: 2, head: 2, pad: 3), Caret(anchor: 5, head: 5, pad: 1)], primary: 1)!
        #expect(MultiCursor.copyText(at: set, in: "ab\ncd", lineBreak: "\n") == nil)
        // Cut's empty insert adds no spaces.
        #expect(MultiCursor.insert("", at: set, in: "ab\ncd").replacements.allSatisfy { $0.string.isEmpty })
    }
    @Test func shiftKeepsPadOnlyAtContentEnd() {
        let set = CaretSet([Caret(0), Caret(anchor: 2, head: 2, pad: 3), Caret(anchor: 5, head: 5, pad: 1)], primary: 0)!
        // "X" inserted at 0 of "ab\ncd": both padded carets are still at their lines' content end.
        let before = MultiCursor.insert("X", at: CaretSet([Caret(0)], primary: 0)!, in: "ab\ncd")
        let doc1 = apply(before, to: "ab\ncd") as NSString
        let kept = set.shiftedForEdit(at: NSRange(location: 0, length: 0), changeInLength: 1, in: doc1)
        #expect(kept.carets.map(\.head) == [1, 3, 6])
        #expect(kept.carets.map(\.pad) == [0, 3, 1])
        // The line break after the first padded caret deleted: it is no longer at its line's content end.
        let doc2 = "abcd" as NSString
        let dropped = set.shiftedForEdit(at: NSRange(location: 2, length: 1), changeInLength: -1, in: doc2)
        #expect(dropped.carets.map(\.head) == [0, 2, 4])
        #expect(dropped.carets.map(\.pad) == [0, 0, 1])
        // Without the text, pads drop.
        #expect(set.shiftedForEdit(at: NSRange(location: 0, length: 0), changeInLength: 1).carets.allSatisfy { $0.pad == 0 })
    }
    @Test func lineBreakInVirtualSpaceDoesNotPad() {
        let doc = "ab\ncd" as NSString
        let set = CaretSet([Caret(anchor: 2, head: 2, pad: 3), Caret(anchor: 5, head: 5, pad: 1)], primary: 1)!
        for br in ["\n", "\r", "\r\n", "\nx"] {
            let e = MultiCursor.insert(br, at: set, in: doc)
            #expect(e.replacements.map(\.string) == [br, br])
            #expect(e.carets.carets.allSatisfy { $0.pad == 0 })
        }
        // A tab (or anything else) still pads.
        #expect(apply(MultiCursor.insert("\t", at: set, in: doc), to: "ab\ncd") == "ab   \t\ncd \t")
    }
    @Test func applyingPadsInsertsSpacesAtPaddedCaretsOnly() {
        let doc = "ab\ncd\nef" as NSString
        let set = CaretSet([Caret(anchor: 2, head: 2, pad: 3), Caret(4), Caret(anchor: 8, head: 8, pad: 1)],
                           primary: 2)!
        let e = MultiCursor.applyingPads(set, in: doc)!
        #expect(apply(e, to: "ab\ncd\nef") == "ab   \ncd\nef ")
        #expect(e.carets.carets == [Caret(5), Caret(7), Caret(12)])
        #expect(e.carets.primary == 2)
        #expect(MultiCursor.applyingPads(CaretSet([Caret(1), Caret(4)], primary: 0)!, in: doc) == nil)
    }
}
