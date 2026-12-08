import Testing
import Foundation
@testable import TexyCore

struct GoToLineTests {
    @Test func parsesLineAndColumn() {
        #expect(GoToLine.parse("12") == GoToLine.Target(line: 12, column: nil))
        #expect(GoToLine.parse("  7:3 ") == GoToLine.Target(line: 7, column: 3))
        #expect(GoToLine.parse("7:") == GoToLine.Target(line: 7, column: nil))
    }

    @Test func rejectsGarbage() {
        #expect(GoToLine.parse("") == nil)
        #expect(GoToLine.parse("abc") == nil)
        #expect(GoToLine.parse("0") == nil)
        #expect(GoToLine.parse("-3") == nil)
        #expect(GoToLine.parse("3:x") == nil)
        #expect(GoToLine.parse("3:0") == nil)
    }

    @Test func offsetForLineAndColumn() {
        let text = "ab\ncdef\n\ng" as NSString
        let index = LineIndex(text: text)
        #expect(GoToLine.offset(for: .init(line: 1, column: nil), in: text, index: index) == 0)
        #expect(GoToLine.offset(for: .init(line: 2, column: nil), in: text, index: index) == 3)
        #expect(GoToLine.offset(for: .init(line: 2, column: 3), in: text, index: index) == 5)
        // Column past the end of the line stops before the line break.
        #expect(GoToLine.offset(for: .init(line: 2, column: 99), in: text, index: index) == 7)
        // Line past the end goes to the last line.
        #expect(GoToLine.offset(for: .init(line: 99, column: nil), in: text, index: index) == 9)
    }

    @Test func columnsCountComposedCharacters() {
        let text = "e\u{301}x\u{1F600}y" as NSString   // é (2 units), x, 😀 (2 units), y
        let index = LineIndex(text: text)
        #expect(GoToLine.offset(for: .init(line: 1, column: 2), in: text, index: index) == 2)
        #expect(GoToLine.offset(for: .init(line: 1, column: 4), in: text, index: index) == 5)
    }
}
