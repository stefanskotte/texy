import Foundation

/// Right-to-left detection for drawing decisions (TextKit 1 lays such runs out in visual order, so
/// glyph positions along a line are no longer increasing).
public enum TextDirection {
    /// True when `range` holds a strong right-to-left character (Hebrew, Arabic, Syriac, Thaana,
    /// N'Ko and the other scripts of U+0590–U+08FF, the Hebrew and Arabic presentation forms, and
    /// the right-to-left blocks of the supplementary planes) or an explicit right-to-left mark or
    /// embedding. Conservative: a false positive only costs the caller its fast path. One pass in
    /// UTF-16 units, buffered.
    public static func containsRightToLeft(_ text: NSString, range: NSRange) -> Bool {
        let chunk = 4096
        var buffer = [unichar](repeating: 0, count: chunk)
        var location = range.location
        let end = NSMaxRange(range)
        while location < end {
            let length = min(chunk, end - location)
            text.getCharacters(&buffer, range: NSRange(location: location, length: length))
            for i in 0..<length where isRightToLeft(buffer[i]) { return true }
            location += length
        }
        return false
    }

    private static func isRightToLeft(_ c: unichar) -> Bool {
        switch c {
        case 0x0590...0x08FF: true                        // Hebrew … Arabic Extended-A (incl. ALM U+061C)
        case 0xFB1D...0xFDFF, 0xFE70...0xFEFE: true       // presentation forms (U+FEFF is the BOM)
        case 0x200F, 0x202B, 0x202E, 0x2067: true         // RLM, RLE, RLO, RLI
        case 0xD802, 0xD803, 0xD83A, 0xD83B: true         // high surrogates of U+10800–10FFF, U+1E800–1EFFF
        default: false
        }
    }
}
