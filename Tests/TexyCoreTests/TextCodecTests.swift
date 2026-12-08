import Foundation
import Testing
@testable import TexyCore

struct TextCodecTests {
    @Test func crlfRoundTrip() throws {
        let bytes = Data("æø\r\nå\r\n".utf8)
        let d = try TextCodec.decode(bytes, encoding: .utf8, hasBOM: false)
        #expect(d.text == "æø\nå\n" && d.lineEnding == .crlf)
        #expect(try TextCodec.encode(d.text, encoding: .utf8, hasBOM: false, lineEnding: .crlf) == bytes)
    }

    @Test func utf16LEWithBOMRoundTrip() throws {
        let bytes = Data([0xFF, 0xFE]) + "Привет\n".data(using: .utf16LittleEndian)!
        let d = try TextCodec.decode(bytes, encoding: .utf16LittleEndian, hasBOM: true)
        #expect(d.text == "Привет\n")
        #expect(try TextCodec.encode(d.text, encoding: .utf16LittleEndian, hasBOM: true, lineEnding: .lf) == bytes)
    }

    @Test func bomOnlyRoundTrip() throws {
        let bytes = Data([0xEF, 0xBB, 0xBF])
        let d = try TextCodec.decode(bytes, encoding: .utf8, hasBOM: true)
        #expect(d.text == "")
        #expect(try TextCodec.encode("", encoding: .utf8, hasBOM: true, lineEnding: .lf) == bytes)
    }

    @Test func unrepresentableReportsPosition() {
        #expect(throws: CodecError.unrepresentable(character: "€", line: 2, column: 3, encoding: .isoLatin1)) {
            try TextCodec.encode("ab\ncd€", encoding: .isoLatin1, hasBOM: false, lineEnding: .lf)
        }
    }

    @Test func undecodableThrows() {
        #expect(throws: CodecError.undecodable(.utf8)) {
            try TextCodec.decode(Data([0xFF, 0xFE, 0xFD]), encoding: .utf8, hasBOM: false)
        }
    }

    @Test func mixedDecodeKeepsText() throws {
        let bytes = Data("a\r\nb\nc".utf8)
        let d = try TextCodec.decode(bytes, encoding: .utf8, hasBOM: false)
        #expect(d.lineEnding == .mixed && d.text == "a\r\nb\nc")
        #expect(try TextCodec.encode(d.text, encoding: .utf8, hasBOM: false, lineEnding: .mixed) == bytes)
    }

    @Test func otherBOMs() throws {
        #expect(try TextCodec.encode("a", encoding: .utf16BigEndian, hasBOM: true, lineEnding: .lf)
            == Data([0xFE, 0xFF, 0x00, 0x61]))
        #expect(try TextCodec.encode("a", encoding: .utf32LittleEndian, hasBOM: true, lineEnding: .lf)
            == Data([0xFF, 0xFE, 0, 0, 0x61, 0, 0, 0]))
        #expect(try TextCodec.encode("a", encoding: .utf32BigEndian, hasBOM: true, lineEnding: .lf)
            == Data([0, 0, 0xFE, 0xFF, 0, 0, 0, 0x61]))
    }

    @Test func oddLengthUTF16Throws() {
        #expect(throws: CodecError.undecodable(.utf16LittleEndian)) {
            try TextCodec.decode(Data([0x61, 0, 0x62]), encoding: .utf16LittleEndian, hasBOM: false)
        }
    }

    @Test func utf32LERoundTrip() throws {
        let bytes = "a€\n".data(using: .utf32LittleEndian)!
        let d = try TextCodec.decode(bytes, encoding: .utf32LittleEndian, hasBOM: false)
        #expect(d.text == "a€\n")
        #expect(try TextCodec.encode(d.text, encoding: .utf32LittleEndian, hasBOM: false, lineEnding: .lf) == bytes)
    }

    @Test func truncatedUTF32Throws() {
        #expect(throws: CodecError.undecodable(.utf32LittleEndian)) {
            try TextCodec.decode(Data([0x61, 0, 0, 0, 0x62, 0]), encoding: .utf32LittleEndian, hasBOM: false)
        }
    }

    @Test func bomDetectedFromBytesNotArgument() throws {
        let bytes = Data([0xEF, 0xBB, 0xBF]) + Data("hi\n".utf8)
        let d = try TextCodec.decode(bytes, encoding: .utf8, hasBOM: false)
        #expect(d.hasBOM && d.text == "hi\n")
        #expect(try TextCodec.encode(d.text, encoding: .utf8, hasBOM: d.hasBOM, lineEnding: d.lineEnding) == bytes)
    }

    @Test func claimedBOMAbsentIsFalse() throws {
        let d = try TextCodec.decode(Data("hi".utf8), encoding: .utf8, hasBOM: true)
        #expect(!d.hasBOM && d.text == "hi")
    }

    @Test func latin1RoundTripsLosslessly() throws {
        let bytes = Data(0...255)
        let d = try TextCodec.decode(bytes, encoding: .isoLatin1, hasBOM: false)
        #expect(try TextCodec.encode(d.text, encoding: .isoLatin1, hasBOM: false, lineEnding: d.lineEnding) == bytes)
    }
}
