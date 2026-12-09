import Foundation

/// UTF-16 offsets of every line start in a text. LF, CR and CRLF each end a line (CRLF counts once).
/// Text that ends with a terminator has an empty last line, so `lineStarts` then ends with the length.
///
/// Built with one full scan on load; afterwards `applyEdit` rescans only the edited range and shifts
/// the starts after it, so a keystroke never rescans the document.
public struct LineIndex: Sendable, Equatable {
    /// Always non-empty and starts with 0.
    public private(set) var lineStarts: [Int]
    /// Length of the text this index describes, used to sanity-check edits.
    public private(set) var length: Int

    public init(text: NSString) {
        length = text.length
        lineStarts = [0]
        lineStarts.append(contentsOf: Self.scanStarts(in: text, from: 1, through: length))
    }

    public var lineCount: Int { lineStarts.count }

    /// 0-based line containing `offset`; offsets past the end map to the last line.
    public func line(forOffset offset: Int) -> Int {
        // First index whose start is > offset, minus one.
        var lo = 0, hi = lineStarts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if lineStarts[mid] <= offset { lo = mid + 1 } else { hi = mid }
        }
        return max(lo - 1, 0)
    }

    /// UTF-16 offset where 0-based `line` starts, or nil when out of range.
    public func offset(forLine line: Int) -> Int? {
        lineStarts.indices.contains(line) ? lineStarts[line] : nil
    }

    /// Updates the index after the text changed. `editedRange` is in the new text (as
    /// `NSTextStorage.editedRange`); `changeInLength` is new length minus old length.
    public mutating func applyEdit(editedRange: NSRange, changeInLength delta: Int, in text: NSString) {
        let loc = editedRange.location
        let newEnd = NSMaxRange(editedRange)
        let oldEnd = newEnd - delta
        guard loc >= 0, newEnd <= text.length, oldEnd >= loc, oldEnd <= length,
              text.length == length + delta else {
            self = LineIndex(text: text)
            return
        }
        // A start s depends only on characters s-1 and s, so the starts that can change are those
        // in [loc, oldEnd] (old coordinates); their replacements lie in [loc, newEnd] (new coordinates).
        let first = Self.lowerBound(lineStarts, max(loc, 1))
        let past = Self.lowerBound(lineStarts, oldEnd + 1)
        if delta != 0, past < lineStarts.count {
            lineStarts.withUnsafeMutableBufferPointer { b in
                for i in past..<b.count { b[i] += delta }
            }
        }
        let fresh = Self.scanStarts(in: text, from: max(loc, 1), through: newEnd)
        lineStarts.replaceSubrange(first..<past, with: fresh)
        length = text.length
    }

    /// Updates the index after several replacements made as one edit (multiple carets). `replacements`
    /// are ascending, non-overlapping and in the old text's coordinates; `text` is the new text. Only
    /// the replaced text is rescanned, never the text between replacements; the line starts are
    /// shifted in one pass, as `applyEdit` shifts those after its edit.
    public mutating func applyEdits(_ replacements: [Replacement], in text: NSString) {
        var total = 0
        var previousEnd = 0
        for r in replacements {
            guard r.range.location >= previousEnd, NSMaxRange(r.range) <= length else {
                self = LineIndex(text: text)
                return
            }
            previousEnd = NSMaxRange(r.range)
            total += (r.string as NSString).length - r.range.length
        }
        guard text.length == length + total else {
            self = LineIndex(text: text)
            return
        }
        guard !replacements.isEmpty else { return }

        // A start s depends only on characters s-1 and s: for each replacement the starts in
        // [loc, oldEnd] (old coordinates) are dropped and [loc, newEnd] (new coordinates) is rescanned.
        // Replacements that touch share a window, so no start is scanned twice.
        struct Window {
            var first: Int, past: Int   // old indices of the starts it drops
            var fresh: [Int]            // its starts in the new text
            var shiftAfter: Int         // text delta of everything up to and including it
            var moveAfter: Int          // index delta of everything up to and including it
        }
        var windows: [Window] = []
        var next = 1          // old[0] == 0 is always kept
        var delta = 0, move = 0
        var i = 0
        while i < replacements.count {
            let loc = replacements[i].range.location
            let newLoc = loc + delta
            var oldEnd = NSMaxRange(replacements[i].range)
            var windowDelta = (replacements[i].string as NSString).length - replacements[i].range.length
            while i + 1 < replacements.count, replacements[i + 1].range.location <= oldEnd {
                i += 1
                oldEnd = NSMaxRange(replacements[i].range)
                windowDelta += (replacements[i].string as NSString).length - replacements[i].range.length
            }
            let first = Self.lowerBound(lineStarts, max(loc, 1), from: next)
            let past = Self.lowerBound(lineStarts, oldEnd + 1, from: first)
            delta += windowDelta
            let fresh = Self.scanStarts(in: text, from: max(newLoc, 1), through: oldEnd + delta)
            move += fresh.count - (past - first)
            windows.append(Window(first: first, past: past, fresh: fresh, shiftAfter: delta, moveAfter: move))
            next = past
            i += 1
        }

        // In place, no new array: the kept segment after window j moves by its `moveAfter` and its values
        // shift by its `shiftAfter`. Segments moving right go right to left, the others left to right
        // (a segment's destination can only overlap sources of segments moving the same way), then the
        // fresh starts are written into the gaps.
        let oldCount = lineStarts.count
        if move > 0 { lineStarts.append(contentsOf: repeatElement(0, count: move)) }
        lineStarts.withUnsafeMutableBufferPointer { b in
            func segment(_ j: Int) -> Range<Int> {
                windows[j].past..<(j + 1 < windows.count ? windows[j + 1].first : oldCount)
            }
            for j in windows.indices.reversed() where windows[j].moveAfter > 0 {
                let (by, shift) = (windows[j].moveAfter, windows[j].shiftAfter)
                for k in segment(j).reversed() { b[k + by] = b[k] + shift }
            }
            for j in windows.indices where windows[j].moveAfter <= 0 {
                let (by, shift) = (windows[j].moveAfter, windows[j].shiftAfter)
                for k in segment(j) { b[k + by] = b[k] + shift }
            }
            var moveBefore = 0
            for w in windows {
                var k = w.first + moveBefore
                for s in w.fresh { b[k] = s; k += 1 }
                moveBefore = w.moveAfter
            }
        }
        if move < 0 { lineStarts.removeLast(-move) }
        length = text.length
    }

    /// Number of decimal digits in `n` (at least 1); sizes the line-number gutter.
    public static func digitCount(of n: Int) -> Int {
        var n = max(n, 0), digits = 1
        while n >= 10 { n /= 10; digits += 1 }
        return digits
    }

    // MARK: Private

    private static func lowerBound(_ a: [Int], _ value: Int, from start: Int = 0) -> Int {
        var lo = start, hi = a.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if a[mid] < value { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Line starts s with lo <= s <= hi (and s >= 1), reading the text in chunks.
    private static func scanStarts(in text: NSString, from lo: Int, through hi: Int) -> [Int] {
        let len = text.length
        let lo = max(lo, 1), hi = min(hi, len)
        guard lo <= hi else { return [] }
        var result: [Int] = []
        let chunk = 64 * 1024
        var p = lo - 1          // index of the character before a candidate start
        let end = hi            // p runs over [lo-1, hi-1]
        var buffer = [unichar](repeating: 0, count: min(chunk, end - p) + 1)
        while p < end {
            let n = min(chunk, end - p)
            let readLength = min(n + 1, len - p)   // one character of look-ahead when available
            buffer.withUnsafeMutableBufferPointer { b in
                text.getCharacters(b.baseAddress!, range: NSRange(location: p, length: readLength))
                for k in 0..<n {
                    let c = b[k]
                    if c == 0x0A {
                        result.append(p + k + 1)
                    } else if c == 0x0D, p + k + 1 >= len || b[k + 1] != 0x0A {
                        result.append(p + k + 1)
                    }
                }
            }
            p += n
        }
        return result
    }
}
