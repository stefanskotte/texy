import Foundation

public enum LineEnding: String, Codable, Sendable {
    case lf, crlf, cr, mixed

    /// No line breaks -> `.lf`; exactly one style -> that style; otherwise `.mixed`.
    public static func detect(in text: String) -> LineEnding {
        var lf = false, crlf = false, cr = false
        var previousCR = false
        for byte in text.utf8 {
            if previousCR {
                if byte == 0x0A { crlf = true } else { cr = true }
                previousCR = false
                if byte == 0x0A { continue }
            }
            switch byte {
            case 0x0D: previousCR = true
            case 0x0A: lf = true
            default: break
            }
        }
        if previousCR { cr = true }
        switch (lf, crlf, cr) {
        case (false, false, false), (true, false, false): return .lf
        case (false, true, false): return .crlf
        case (false, false, true): return .cr
        default: return .mixed
        }
    }

    public static func normalizeToLF(_ text: String, detected: LineEnding) -> String {
        switch detected {
        case .lf, .mixed: return text
        case .crlf, .cr: return normalizeAllToLF(text)
        }
    }

    public func apply(toLF text: String) -> String {
        switch self {
        case .lf, .mixed: return text
        case .crlf: return text.replacingOccurrences(of: "\n", with: "\r\n")
        case .cr: return text.replacingOccurrences(of: "\n", with: "\r")
        }
    }

    public static func convert(_ text: String, to target: LineEnding) -> String {
        target.apply(toLF: normalizeAllToLF(text))
    }

    private static func normalizeAllToLF(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }
}
