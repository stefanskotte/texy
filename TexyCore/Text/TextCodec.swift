import Foundation

public struct DecodedFile: Sendable, Equatable {
    public var text: String
    public var encoding: String.Encoding
    public var hasBOM: Bool
    public var lineEnding: LineEnding

    public init(text: String, encoding: String.Encoding, hasBOM: Bool, lineEnding: LineEnding) {
        self.text = text
        self.encoding = encoding
        self.hasBOM = hasBOM
        self.lineEnding = lineEnding
    }
}

public enum CodecError: Error, Equatable {
    case undecodable(String.Encoding)
    case unrepresentable(character: String, line: Int, column: Int, encoding: String.Encoding)
}

public enum TextCodec {
    /// Decodes `data`. The `hasBOM` argument is advisory only: the result's `hasBOM`
    /// reflects whether the bytes actually start with the BOM for `encoding`.
    /// Non-UTF-8 decodes are verified lossless (whole code units, and re-encoding
    /// reproduces the body bytes), otherwise `.undecodable` is thrown.
    public static func decode(_ data: Data, encoding: String.Encoding, hasBOM: Bool) throws(CodecError) -> DecodedFile {
        var body = data
        var foundBOM = false
        let bom = bomBytes(for: encoding)
        if !bom.isEmpty, data.starts(with: bom) {
            body = data.dropFirst(bom.count)
            foundBOM = true
        }
        let target = explicit(encoding)
        guard let raw = String(data: body, encoding: target) else {
            throw .undecodable(encoding)
        }
        if target != .utf8 {
            if let unit = codeUnitSize(target), body.count % unit != 0 { throw .undecodable(encoding) }
            guard let again = raw.data(using: target, allowLossyConversion: false), again == body else {
                throw .undecodable(encoding)
            }
        }
        let ending = LineEnding.detect(in: raw)
        return DecodedFile(
            text: LineEnding.normalizeToLF(raw, detected: ending),
            encoding: encoding, hasBOM: foundBOM, lineEnding: ending)
    }

    private static func codeUnitSize(_ e: String.Encoding) -> Int? {
        switch e {
        case .utf16LittleEndian, .utf16BigEndian: return 2
        case .utf32LittleEndian, .utf32BigEndian: return 4
        default: return nil
        }
    }

    public static func encode(_ text: String, encoding: String.Encoding, hasBOM: Bool, lineEnding: LineEnding) throws(CodecError) -> Data {
        let target = explicit(encoding)
        guard let body = lineEnding.apply(toLF: text).data(using: target, allowLossyConversion: false) else {
            throw locateUnrepresentable(in: text, encoding: encoding, target: target)
        }
        return hasBOM ? Data(bomBytes(for: encoding)) + body : body
    }

    /// Maps the generic UTF-16/32 encodings to explicit little-endian so Foundation never adds its own BOM.
    private static func explicit(_ encoding: String.Encoding) -> String.Encoding {
        switch encoding {
        case .utf16: return .utf16LittleEndian
        case .utf32: return .utf32LittleEndian
        default: return encoding
        }
    }

    private static func bomBytes(for encoding: String.Encoding) -> [UInt8] {
        switch encoding {
        case .utf8: return [0xEF, 0xBB, 0xBF]
        case .utf16LittleEndian, .utf16: return [0xFF, 0xFE]
        case .utf16BigEndian: return [0xFE, 0xFF]
        case .utf32LittleEndian, .utf32: return [0xFF, 0xFE, 0x00, 0x00]
        case .utf32BigEndian: return [0x00, 0x00, 0xFE, 0xFF]
        default: return []
        }
    }

    private static func locateUnrepresentable(in text: String, encoding: String.Encoding, target: String.Encoding) -> CodecError {
        var line = 1, column = 1
        for c in text {
            let s = String(c)
            if s.data(using: target, allowLossyConversion: false) == nil {
                return .unrepresentable(character: s, line: line, column: column, encoding: encoding)
            }
            if c == "\n" { line += 1; column = 1 } else { column += 1 }
        }
        // Whole-string encode failed but no single character did; report the start.
        return .unrepresentable(character: "", line: 1, column: 1, encoding: encoding)
    }
}
