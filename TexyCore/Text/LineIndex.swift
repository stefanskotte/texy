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

    /// Number of decimal digits in `n` (at least 1); sizes the line-number gutter.
    public static func digitCount(of n: Int) -> Int {
        var n = max(n, 0), digits = 1
        while n >= 10 { n /= 10; digits += 1 }
        return digits
    }

    // MARK: Private

    private static func lowerBound(_ a: [Int], _ value: Int) -> Int {
        var lo = 0, hi = a.count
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
