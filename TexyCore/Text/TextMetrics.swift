import Foundation

/// Character counts for the status bar, measured in composed character sequences
/// (grapheme clusters, as NSString defines them).
public enum TextMetrics {
    /// Ranges longer than this (in UTF-16 units) are reported by UTF-16 length, so selecting a
    /// 50 MB document never walks every character on each selection change.
    public static let defaultLimit = 1_000_000

    /// Number of composed characters in `range`, or `range.length` when it exceeds `limit`.
    public static func composedLength(in text: NSString, range: NSRange, limit: Int = defaultLimit) -> Int {
        guard range.length > 0 else { return 0 }
        guard range.length <= limit else { return range.length }
        if isSimple(text, range) { return range.length }
        var count = 0
        var i = range.location
        let end = NSMaxRange(range)
        while i < end {
            i = NSMaxRange(text.rangeOfComposedCharacterSequence(at: i))
            count += 1
        }
        return count
    }

    /// 1-based column of `offset` on the line starting at `lineStart`.
    public static func column(in text: NSString, lineStart: Int, offset: Int) -> Int {
        composedLength(in: text, range: NSRange(location: lineStart, length: max(0, offset - lineStart))) + 1
    }

    /// True when every UTF-16 unit is below U+0300 and there is no CR LF pair: then each unit is
    /// its own grapheme cluster and the count is the length.
    private static func isSimple(_ text: NSString, _ range: NSRange) -> Bool {
        let chunk = 64 * 1024
        var buffer = [unichar](repeating: 0, count: min(chunk, range.length))
        var p = range.location
        let end = NSMaxRange(range)
        var previousCR = false
        while p < end {
            let n = min(chunk, end - p)
            let simple = buffer.withUnsafeMutableBufferPointer { b -> Bool in
                text.getCharacters(b.baseAddress!, range: NSRange(location: p, length: n))
                for k in 0..<n {
                    let c = b[k]
                    if c >= 0x300 || (previousCR && c == 0x0A) { return false }
                    previousCR = c == 0x0D
                }
                return true
            }
            if !simple { return false }
            p += n
        }
        return true
    }
}

/// Labels shown in the status bar.
public enum StatusFormat {
    public static func lineColumn(line: Int, column: Int) -> String { "Ln \(line), Col \(column)" }

    /// nil when nothing is selected.
    public static func selection(_ count: Int) -> String? { count > 0 ? "\(count) selected" : nil }

    public static func lineEnding(_ ending: LineEnding) -> String {
        switch ending {
        case .lf: "LF"
        case .crlf: "CRLF"
        case .cr: "CR"
        case .mixed: "Mixed"
        }
    }

    /// Document size in characters: exact below 10,000, then compact (12.3K, 52.4M).
    public static func size(characters n: Int) -> String {
        if n == 1 { return "1 char" }
        if n < 10_000 { return "\(n) chars" }
        if n < 1_000_000 { return String(format: "%.1fK chars", floor(Double(n) / 100) / 10) }
        return String(format: "%.1fM chars", floor(Double(n) / 100_000) / 10)
    }
}
