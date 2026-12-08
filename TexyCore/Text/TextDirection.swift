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
            // Most text is below U+0590: one comparison per unit before the full check.
            for i in 0..<length where buffer[i] >= 0x0590 && isRightToLeft(buffer[i]) { return true }
            location += length
        }
        return false
    }

    /// The same check on UTF-8 bytes (a text just read, before it is bridged to UTF-16): eight ASCII
    /// bytes at a time, and only a lead byte of U+0590 or above is decoded. A sequence cut off at the
    /// end is ignored. About 7 ms for 50 MB of mostly ASCII text.
    public static func containsRightToLeft(utf8 bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let base = bytes.baseAddress else { return false }
        let raw = UnsafeRawPointer(base)
        let n = bytes.count
        var i = 0
        while i < n {
            if i + 8 <= n, raw.loadUnaligned(fromByteOffset: i, as: UInt64.self) & 0x8080_8080_8080_8080 == 0 {
                i += 8
                continue
            }
            let lead = bytes[i]
            // Below 0xD6: ASCII, a continuation byte, or a scalar under U+0580.
            guard lead >= 0xD6 else { i += 1; continue }
            let scalar: UInt32
            if lead < 0xE0 {
                guard i + 1 < n else { return false }
                scalar = UInt32(lead & 0x1F) << 6 | UInt32(bytes[i + 1] & 0x3F)
                i += 2
            } else if lead < 0xF0 {
                guard i + 2 < n else { return false }
                scalar = UInt32(lead & 0x0F) << 12 | UInt32(bytes[i + 1] & 0x3F) << 6 | UInt32(bytes[i + 2] & 0x3F)
                i += 3
            } else {
                guard i + 3 < n else { return false }
                scalar = UInt32(lead & 0x07) << 18 | UInt32(bytes[i + 1] & 0x3F) << 12
                    | UInt32(bytes[i + 2] & 0x3F) << 6 | UInt32(bytes[i + 3] & 0x3F)
                i += 4
            }
            if isRightToLeft(scalar: scalar) { return true }
        }
        return false
    }

    /// The UTF-8 check for a native string, the UTF-16 one for a bridged string.
    public static func containsRightToLeft(_ string: String) -> Bool {
        if let found = string.utf8.withContiguousStorageIfAvailable({ containsRightToLeft(utf8: $0) }) { return found }
        let text = string as NSString
        return containsRightToLeft(text, range: NSRange(location: 0, length: text.length))
    }

    /// `isRightToLeft` for a whole scalar (the supplementary blocks by range, not by surrogate).
    private static func isRightToLeft(scalar: UInt32) -> Bool {
        switch scalar {
        case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFE: true
        case 0x200F, 0x202B, 0x202E, 0x2067: true
        case 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
        default: false
        }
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
