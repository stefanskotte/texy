import Testing
import Foundation
@testable import TexyCore

struct LineCommandsTests {
    /// Applies `edit` to `text` and returns the new text.
    private func apply(_ edit: LineEdit, to text: String) -> String {
        (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
    }

    private func r(_ location: Int, _ length: Int = 0) -> NSRange { NSRange(location: location, length: length) }

    // MARK: Touched lines

    @Test func blockCoversAllLinesTouchedBySelection() {
        let t = "ab\ncd\nef" as NSString
        #expect(LineCommands.lineBlock(in: t, selection: r(0)) == r(0, 3))
        #expect(LineCommands.lineBlock(in: t, selection: r(4)) == r(3, 3))
        #expect(LineCommands.lineBlock(in: t, selection: r(7)) == r(6, 2))
        #expect(LineCommands.lineBlock(in: t, selection: r(1, 4)) == r(0, 6))
        // A selection ending right after a line break does not touch the next line.
        #expect(LineCommands.lineBlock(in: t, selection: r(0, 3)) == r(0, 3))
        #expect(LineCommands.lineBlock(in: t, selection: r(0, 6)) == r(0, 6))
        // Caret at end of text that ends in a break: the empty last line.
        #expect(LineCommands.lineBlock(in: "ab\n", selection: r(3)) == r(3, 0))
        #expect(LineCommands.lineBlock(in: "", selection: r(0)) == r(0, 0))
    }

    @Test func blockHandlesCRLFAndCR() {
        #expect(LineCommands.lineBlock(in: "ab\r\ncd", selection: r(1)) == r(0, 4))
        #expect(LineCommands.lineBlock(in: "ab\r\ncd", selection: r(4)) == r(4, 2))
        #expect(LineCommands.lineBlock(in: "ab\rcd", selection: r(4)) == r(3, 2))
    }

    // MARK: Duplicate

    @Test func duplicateLineWithTerminator() {
        let text = "one\ntwo\nthree"
        let e = LineCommands.duplicate(in: text as NSString, selection: r(5))
        #expect(apply(e, to: text) == "one\ntwo\ntwo\nthree")
        #expect(e.selection == r(9))   // caret moves to the copy, same column
    }

    @Test func duplicateLastLineWithoutTerminatorUsesGivenBreak() {
        let text = "a\r\nlast"
        let e = LineCommands.duplicate(in: text as NSString, selection: r(4, 2), lineBreak: "\r\n")
        #expect(apply(e, to: text) == "a\r\nlast\r\nlast")
        #expect(e.selection == r(10, 2))
    }

    @Test func duplicateMultiLineSelection() {
        let text = "a\nb\nc\n"
        let e = LineCommands.duplicate(in: text as NSString, selection: r(0, 3))
        #expect(apply(e, to: text) == "a\nb\na\nb\nc\n")
        #expect(e.selection == r(4, 3))
    }

    @Test func duplicateEmptyDocument() {
        let e = LineCommands.duplicate(in: "", selection: r(0))
        #expect(apply(e, to: "") == "\n")
        #expect(e.selection == r(1))
    }

    // MARK: Delete

    @Test func deleteOnEmptyDocumentIsNil() {
        #expect(LineCommands.delete(in: "", selection: r(0)) == nil)
    }

    @Test func indentWhenEveryTouchedLineIsEmptyIsNil() {
        #expect(LineCommands.indent(in: "\n\n\n", selection: r(0, 2), unit: "\t") == nil)
    }

    @Test func deleteMiddleLine() throws {
        let text = "one\ntwo\nthree"
        let e = try #require(LineCommands.delete(in: text as NSString, selection: r(5)))
        #expect(apply(e, to: text) == "one\nthree")
        #expect(e.selection == r(4))
    }

    @Test func deleteLastLineRemovesPrecedingBreak() throws {
        let text = "one\ntwo"
        let e = try #require(LineCommands.delete(in: text as NSString, selection: r(6)))
        #expect(apply(e, to: text) == "one")
        #expect(e.selection == r(0))
    }

    @Test func deleteSelectedLinesAndOnlyLine() throws {
        let text = "a\nb\nc"
        let e = try #require(LineCommands.delete(in: text as NSString, selection: r(1, 2)))
        #expect(apply(e, to: text) == "c")
        let only = try #require(LineCommands.delete(in: "solo", selection: r(2)))
        #expect(apply(only, to: "solo") == "")
        #expect(only.selection == r(0))
    }

    // MARK: Move

    @Test func moveUpSwapsWithPreviousLine() throws {
        let text = "one\ntwo\nthree"
        let e = try #require(LineCommands.moveUp(in: text as NSString, selection: r(6)))
        #expect(apply(e, to: text) == "two\none\nthree")
        #expect(e.selection == r(2))
    }

    @Test func moveUpLastLineWithoutTerminator() throws {
        let text = "one\ntwo"
        let e = try #require(LineCommands.moveUp(in: text as NSString, selection: r(5, 2)))
        #expect(apply(e, to: text) == "two\none")
        #expect(e.selection == r(1, 2))
    }

    @Test func moveUpAtTopIsNil() {
        #expect(LineCommands.moveUp(in: "one\ntwo", selection: r(1)) == nil)
    }

    @Test func moveDownSwapsWithNextLine() throws {
        let text = "one\ntwo\nthree"
        let e = try #require(LineCommands.moveDown(in: text as NSString, selection: r(1)))
        #expect(apply(e, to: text) == "two\none\nthree")
        #expect(e.selection == r(5))
    }

    @Test func moveDownIntoLastLineWithoutTerminator() throws {
        let text = "one\ntwo"
        let e = try #require(LineCommands.moveDown(in: text as NSString, selection: r(0, 3)))
        #expect(apply(e, to: text) == "two\none")
        #expect(e.selection == r(4, 3))
    }

    @Test func moveDownAtBottomIsNil() {
        #expect(LineCommands.moveDown(in: "one\ntwo", selection: r(5)) == nil)
        #expect(LineCommands.moveDown(in: "one\n", selection: r(1)) == nil)
    }

    @Test func moveBlockOfLines() throws {
        let text = "a\nb\nc\nd\n"
        let e = try #require(LineCommands.moveDown(in: text as NSString, selection: r(2, 3)))
        #expect(apply(e, to: text) == "a\nd\nb\nc\n")
        #expect(e.selection == r(4, 3))
    }

    @Test func movePreservesCRLF() throws {
        let text = "a\r\nb\r\nc"
        let e = try #require(LineCommands.moveUp(in: text as NSString, selection: r(3)))
        #expect(apply(e, to: text) == "b\r\na\r\nc")
    }

    // MARK: Indent / outdent

    @Test func indentCaretLine() throws {
        let text = "ab\ncd"
        let e = try #require(LineCommands.indent(in: text as NSString, selection: r(4), unit: "\t"))
        #expect(apply(e, to: text) == "ab\n\tcd")
        #expect(e.selection == r(5))
    }

    @Test func indentSkipsEmptyLinesInMultiLineSelection() throws {
        let text = "a\n\nb\n"
        let e = try #require(LineCommands.indent(in: text as NSString, selection: r(0, 4), unit: "  "))
        #expect(apply(e, to: text) == "  a\n\n  b\n")
        #expect(e.selection == r(0, 8))
    }

    @Test func indentSingleEmptyLine() throws {
        let e = try #require(LineCommands.indent(in: "", selection: r(0), unit: "\t"))
        #expect(apply(e, to: "") == "\t")
        #expect(e.selection == r(1))
    }

    @Test func outdentRemovesTabOrUpToTabSizeSpaces() throws {
        let text = "\ta\n      b\n  c\nd"
        let e = try #require(LineCommands.outdent(in: text as NSString, selection: r(0, text.utf16.count), tabSize: 4))
        #expect(apply(e, to: text) == "a\n  b\nc\nd")
    }

    @Test func outdentCaretKeepsColumnRelative() throws {
        let text = "    abc"
        let e = try #require(LineCommands.outdent(in: text as NSString, selection: r(6), tabSize: 4))
        #expect(apply(e, to: text) == "abc")
        #expect(e.selection == r(2))
        let inIndent = try #require(LineCommands.outdent(in: text as NSString, selection: r(2), tabSize: 4))
        #expect(inIndent.selection == r(0))
    }

    @Test func outdentWithNothingToRemoveIsNil() {
        #expect(LineCommands.outdent(in: "abc\ndef", selection: r(0, 5), tabSize: 4) == nil)
    }

    @Test func editTouchesOnlyTheBlock() throws {
        let text = "keep\nx\nkeep"
        let e = try #require(LineCommands.delete(in: text as NSString, selection: r(5)))
        #expect(e.range == r(5, 2))
    }
}
