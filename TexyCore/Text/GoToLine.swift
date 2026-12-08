import Foundation

/// Go to Line: parses `line` or `line:column` (1-based) and finds the target offset.
public enum GoToLine {
    public struct Target: Equatable, Sendable {
        public var line: Int
        public var column: Int?
        public init(line: Int, column: Int?) {
            self.line = line
            self.column = column
        }
    }

    public static func parse(_ input: String) -> Target? {
        let parts = input.trimmingCharacters(in: .whitespaces).split(separator: ":", maxSplits: 1,
                                                                    omittingEmptySubsequences: false)
        guard let first = parts.first, let line = Int(first), line >= 1 else { return nil }
        guard parts.count == 2 else { return Target(line: line, column: nil) }
        let columnText = parts[1].trimmingCharacters(in: .whitespaces)
        if columnText.isEmpty { return Target(line: line, column: nil) }
        guard let column = Int(columnText), column >= 1 else { return nil }
        return Target(line: line, column: column)
    }

    /// UTF-16 offset of the target. Lines past the end go to the last line; columns count composed
    /// characters and stop at the end of the line's content.
    public static func offset(for target: Target, in text: NSString, index: LineIndex) -> Int {
        let line = min(max(target.line, 1), index.lineCount) - 1
        let start = index.offset(forLine: line) ?? 0
        guard let column = target.column, column > 1 else { return start }
        let end = LineCommands.contentEnd(in: text, from: start)
        var offset = start
        var remaining = column - 1
        while remaining > 0, offset < end {
            offset = NSMaxRange(text.rangeOfComposedCharacterSequence(at: offset))
            remaining -= 1
        }
        return min(offset, end)
    }
}
