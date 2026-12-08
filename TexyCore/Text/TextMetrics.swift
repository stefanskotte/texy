import Foundation

/// Character counts for the status bar, measured in composed character sequences
/// (grapheme clusters, as NSString defines them).
public enum TextMetrics {
    /// Ranges longer than this (in UTF-16 units) are reported by UTF-16 length, so the status bar
    /// never walks a huge selection or line on each selection change.
    public static let defaultLimit = 65_536

    /// Number of composed characters in `range`, or `range.length` when it exceeds `limit`.
    /// CR LF counts as one character.
    public static func composedLength(in text: NSString, range: NSRange, limit: Int = defaultLimit) -> Int {
        guard range.length > 0 else { return 0 }
        guard range.length <= limit else { return range.length }
        if isSimple(text, range) { return range.length }
        var count = 0
        var i = range.location
        let end = NSMaxRange(range)
        while i < end {
            if text.character(at: i) == 0x0D, i + 1 < end, text.character(at: i + 1) == 0x0A {
                i += 2
            } else {
                i = NSMaxRange(text.rangeOfComposedCharacterSequence(at: i))
            }
            count += 1
        }
        return count
    }

    /// 1-based column of `offset` on the line starting at `lineStart`.
    public static func column(in text: NSString, lineStart: Int, offset: Int) -> Int {
        composedLength(in: text, range: NSRange(location: lineStart, length: max(0, offset - lineStart))) + 1
    }

    /// True when no character can combine with or join a neighbour and there is no CR LF pair:
    /// then each UTF-16 unit is its own grapheme cluster and the count is the length. Plain Latin,
    /// Cyrillic, Greek and CJK take this path. Combining marks, joiners, variation selectors,
    /// anything outside the BMP (emoji, flags), Hangul jamo and scripts with dependent vowel signs
    /// (Hebrew through Tibetan, Myanmar, Southeast Asian) do not. Both scans run in Foundation's
    /// C code, so the check costs a few nanoseconds per unit even in unoptimized builds.
    private static func isSimple(_ text: NSString, _ range: NSRange) -> Bool {
        text.rangeOfCharacter(from: mayCombine, options: .literal, range: range).location == NSNotFound
            && text.range(of: "\r\n", options: .literal, range: range).location == NSNotFound
    }

    /// Characters that may extend or join a grapheme cluster.
    private static let mayCombine: CharacterSet = {
        let ranges: [ClosedRange<UInt32>] = [
            0x0300...0x036F,      // combining diacritical marks
            0x0483...0x0489,      // Cyrillic combining marks
            0x0591...0x0FFF,      // Hebrew, Arabic, Syriac, Thaana, NKo, Indic, Thai, Lao, Tibetan
            0x1000...0x11FF,      // Myanmar, Georgian, Hangul jamo
            0x1700...0x1CFF,      // Philippine, Khmer, Mongolian, Tai, Balinese, …, Vedic
            0x1DC0...0x1DFF,      // combining diacritical marks supplement
            0x200B...0x200F,      // zero-width space and joiners, directional marks
            0x20D0...0x20FF,      // combining marks for symbols (keycap)
            0x2CEF...0x2CF1, 0x2D7F...0x2D7F, 0x2DE0...0x2DFF,
            0x302A...0x302F, 0x3099...0x309A,
            0xA66F...0xA6FF,      // Cyrillic extended-B combining, Bamum
            0xA800...0xABFF,      // Syloti Nagri … Meetei Mayek
            0xD7B0...0xD7FF,      // Hangul jamo extended-B
            0xFB1E...0xFB1E,
            0xFE00...0xFE0F,      // variation selectors
            0xFE20...0xFE2F,      // combining half marks
            0xFF9E...0xFF9F,      // halfwidth voiced sound marks
            0x1_0000...0x10_FFFF, // everything outside the BMP: emoji, regional indicators, tags
        ]
        var set = CharacterSet()
        for r in ranges {
            set.insert(charactersIn: Unicode.Scalar(r.lowerBound)!...Unicode.Scalar(r.upperBound)!)
        }
        return set
    }()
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
