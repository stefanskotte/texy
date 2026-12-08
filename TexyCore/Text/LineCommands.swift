import Foundation

/// One replacement that implements a line command, and the selection to set afterwards.
public struct LineEdit: Equatable, Sendable {
    public var range: NSRange
    public var replacement: String
    public var selection: NSRange

    public init(range: NSRange, replacement: String, selection: NSRange) {
        self.range = range
        self.replacement = replacement
        self.selection = selection
    }
}

/// Pure line commands (duplicate, delete, move, indent, outdent) on all lines touched by a selection.
/// Lines end at LF, CR or CRLF, as in `LineIndex`. Each command is a single replacement of the touched
/// lines only, so the editor applies it as one undo step without copying the document.
public enum LineCommands {
    // MARK: Lines

    /// Start of the line holding `offset`.
    static func lineStart(in text: NSString, at offset: Int) -> Int {
        var i = min(max(offset, 0), text.length)
        while i > 0 {
            let c = text.character(at: i - 1)
            if c == 0x0A || c == 0x0D { break }
            i -= 1
        }
        return i
    }

    /// Start of the line before the line that starts at `start` (which must be > 0).
    static func previousLineStart(in text: NSString, before start: Int) -> Int {
        var i = start - 1
        if i > 0, text.character(at: i) == 0x0A, text.character(at: i - 1) == 0x0D { i -= 1 }
        return lineStart(in: text, at: i)
    }

    /// End of the line's content starting the scan at `offset` (before its terminator).
    static func contentEnd(in text: NSString, from offset: Int) -> Int {
        var i = min(max(offset, 0), text.length)
        while i < text.length {
            let c = text.character(at: i)
            if c == 0x0A || c == 0x0D { break }
            i += 1
        }
        return i
    }

    /// Length of the line terminator at `offset` (0, 1, or 2 for CRLF).
    static func terminatorLength(in text: NSString, at offset: Int) -> Int {
        guard offset < text.length else { return 0 }
        let c = text.character(at: offset)
        if c == 0x0D { return offset + 1 < text.length && text.character(at: offset + 1) == 0x0A ? 2 : 1 }
        return c == 0x0A ? 1 : 0
    }

    /// End of the line (after its terminator) that starts the scan at `offset`.
    static func lineEnd(in text: NSString, from offset: Int) -> Int {
        let end = contentEnd(in: text, from: offset)
        return end + terminatorLength(in: text, at: end)
    }

    /// All lines touched by `selection`, including the last one's terminator. A non-empty selection that
    /// ends right at a line start does not touch that line.
    public static func lineBlock(in text: NSString, selection: NSRange) -> NSRange {
        let start = lineStart(in: text, at: selection.location)
        var last = NSMaxRange(selection)
        if selection.length > 0, last > start, lineStart(in: text, at: last) == last { last -= 1 }
        let end = lineEnd(in: text, from: max(last, start))
        return NSRange(location: start, length: end - start)
    }

    /// The block split into content and its final terminator.
    private static func split(_ text: NSString, _ block: NSRange) -> (content: String, terminator: String) {
        let contentEnd = Self.lastContentEnd(text, block)
        return (text.substring(with: NSRange(location: block.location, length: contentEnd - block.location)),
                text.substring(with: NSRange(location: contentEnd, length: NSMaxRange(block) - contentEnd)))
    }

    private static func lastContentEnd(_ text: NSString, _ block: NSRange) -> Int {
        let end = NSMaxRange(block)
        guard end > block.location else { return end }
        if text.character(at: end - 1) == 0x0A {
            return end >= 2 && end - 2 >= block.location && text.character(at: end - 2) == 0x0D ? end - 2 : end - 1
        }
        return text.character(at: end - 1) == 0x0D ? end - 1 : end
    }

    /// nil when the edit would not change the text (no undo step, no dirty mark).
    private static func changing(_ edit: LineEdit, in text: NSString) -> LineEdit? {
        guard edit.replacement.utf16.count == edit.range.length else { return edit }
        return text.substring(with: edit.range) == edit.replacement ? nil : edit
    }

    private static func shifted(_ range: NSRange, by delta: Int) -> NSRange {
        NSRange(location: range.location + delta, length: range.length)
    }

    // MARK: Commands

    /// Inserts a copy of the touched lines below them; the selection moves to the copy.
    public static func duplicate(in text: NSString, selection: NSRange, lineBreak: String = "\n") -> LineEdit {
        let block = lineBlock(in: text, selection: selection)
        let (content, terminator) = split(text, block)
        let end = NSMaxRange(block)
        if terminator.isEmpty {
            // Last line without a terminator: add one between the original and the copy.
            let insert = lineBreak + content
            return LineEdit(range: NSRange(location: end, length: 0), replacement: insert,
                            selection: shifted(selection, by: insert.utf16.count))
        }
        let copy = content + terminator
        return LineEdit(range: NSRange(location: end, length: 0), replacement: copy,
                        selection: shifted(selection, by: copy.utf16.count))
    }

    /// Removes the touched lines; the caret goes to the start of the line that takes their place.
    /// nil on an empty document.
    public static func delete(in text: NSString, selection: NSRange) -> LineEdit? {
        var block = lineBlock(in: text, selection: selection)
        if NSMaxRange(block) == text.length, lastContentEnd(text, block) == NSMaxRange(block), block.location > 0 {
            // The last line has no terminator: also remove the previous line's terminator.
            let previousStart = previousLineStart(in: text, before: block.location)
            let previousContentEnd = contentEnd(in: text, from: previousStart)
            block = NSRange(location: previousContentEnd, length: NSMaxRange(block) - previousContentEnd)
            return LineEdit(range: block, replacement: "", selection: NSRange(location: previousStart, length: 0))
        }
        return changing(LineEdit(range: block, replacement: "", selection: NSRange(location: block.location, length: 0)),
                        in: text)
    }

    /// Swaps the touched lines with the line above; nil on the first line.
    public static func moveUp(in text: NSString, selection: NSRange) -> LineEdit? {
        let block = lineBlock(in: text, selection: selection)
        guard block.location > 0 else { return nil }
        let previousStart = previousLineStart(in: text, before: block.location)
        let previous = split(text, NSRange(location: previousStart, length: block.location - previousStart))
        let moving = split(text, block)
        let replacement = moving.content + previous.terminator + previous.content + moving.terminator
        let range = NSRange(location: previousStart, length: NSMaxRange(block) - previousStart)
        return LineEdit(range: range, replacement: replacement,
                        selection: shifted(selection, by: previousStart - block.location))
    }

    /// Swaps the touched lines with the line below; nil on the last line.
    public static func moveDown(in text: NSString, selection: NSRange) -> LineEdit? {
        let block = lineBlock(in: text, selection: selection)
        let nextStart = NSMaxRange(block)
        guard nextStart < text.length else { return nil }
        let nextEnd = lineEnd(in: text, from: nextStart)
        let next = split(text, NSRange(location: nextStart, length: nextEnd - nextStart))
        let moving = split(text, block)
        let replacement = next.content + moving.terminator + moving.content + next.terminator
        let range = NSRange(location: block.location, length: nextEnd - block.location)
        let delta = (next.content + moving.terminator).utf16.count
        return LineEdit(range: range, replacement: replacement, selection: shifted(selection, by: delta))
    }

    /// Line starts in `block` (each line's start offset).
    private static func lineStarts(in text: NSString, block: NSRange) -> [Int] {
        var starts = [block.location]
        var i = block.location
        while true {
            let end = lineEnd(in: text, from: i)
            if end >= NSMaxRange(block) || end == i { break }
            starts.append(end)
            i = end
        }
        return starts
    }

    /// Inserts `unit` at the start of each touched line; empty lines are skipped when several lines
    /// are touched. nil when nothing would be indented (every touched line is empty).
    public static func indent(in text: NSString, selection: NSRange, unit: String) -> LineEdit? {
        let block = lineBlock(in: text, selection: selection)
        let starts = lineStarts(in: text, block: block)
        let unitLength = unit.utf16.count
        var inserted: [Int] = []
        var result = ""
        var cursor = block.location
        for start in starts {
            let isEmpty = contentEnd(in: text, from: start) == start
            if starts.count > 1, isEmpty { continue }
            result += text.substring(with: NSRange(location: cursor, length: start - cursor)) + unit
            cursor = start
            inserted.append(start)
        }
        result += text.substring(with: NSRange(location: cursor, length: NSMaxRange(block) - cursor))

        // A position at a line start stays before the inserted unit if it starts a selection,
        // and moves after it for a caret.
        func map(_ offset: Int, inclusive: Bool) -> Int {
            offset + inserted.filter { inclusive ? $0 <= offset : $0 < offset }.count * unitLength
        }
        let newSelection: NSRange
        if selection.length == 0 {
            newSelection = NSRange(location: map(selection.location, inclusive: true), length: 0)
        } else {
            let s = map(selection.location, inclusive: false)
            let e = map(NSMaxRange(selection), inclusive: false)
            newSelection = NSRange(location: s, length: e - s)
        }
        return changing(LineEdit(range: block, replacement: result, selection: newSelection), in: text)
    }

    /// Removes one level of indentation (a tab, or up to `tabSize` spaces) from each touched line;
    /// nil when no line is indented.
    public static func outdent(in text: NSString, selection: NSRange, tabSize: Int) -> LineEdit? {
        let block = lineBlock(in: text, selection: selection)
        var removals: [(start: Int, length: Int)] = []
        for start in lineStarts(in: text, block: block) {
            var n = 0
            if start < text.length, text.character(at: start) == 0x09 {
                n = 1
            } else {
                while n < max(tabSize, 1), start + n < text.length, text.character(at: start + n) == 0x20 { n += 1 }
            }
            if n > 0 { removals.append((start, n)) }
        }
        guard !removals.isEmpty else { return nil }
        var result = ""
        var cursor = block.location
        for r in removals {
            result += text.substring(with: NSRange(location: cursor, length: r.start - cursor))
            cursor = r.start + r.length
        }
        result += text.substring(with: NSRange(location: cursor, length: NSMaxRange(block) - cursor))

        func map(_ offset: Int) -> Int {
            var o = offset
            for r in removals where r.start < offset {
                o -= min(r.length, offset - r.start)
            }
            return o
        }
        let s = map(selection.location)
        let e = map(NSMaxRange(selection))
        return LineEdit(range: block, replacement: result, selection: NSRange(location: s, length: e - s))
    }
}
