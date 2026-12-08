import Testing
@testable import TexyCore

struct LineEndingTests {
    @Test func detectsStyles() {
        #expect(LineEnding.detect(in: "a\nb\n") == .lf)
        #expect(LineEnding.detect(in: "a\r\nb\r\n") == .crlf)
        #expect(LineEnding.detect(in: "a\rb\r") == .cr)
        #expect(LineEnding.detect(in: "a\r\nb\nc") == .mixed)
        #expect(LineEnding.detect(in: "no breaks") == .lf)
    }

    @Test func mixedIsKeptByteExact() {
        let t = "a\r\nb\nc\r"
        #expect(LineEnding.normalizeToLF(t, detected: .mixed) == t)
        #expect(LineEnding.mixed.apply(toLF: t) == t)
    }

    @Test func normalizeAndApplyRoundTrip() {
        #expect(LineEnding.normalizeToLF("a\r\nb\r\n", detected: .crlf) == "a\nb\n")
        #expect(LineEnding.normalizeToLF("a\rb\r", detected: .cr) == "a\nb\n")
        #expect(LineEnding.crlf.apply(toLF: "a\nb\n") == "a\r\nb\r\n")
        #expect(LineEnding.cr.apply(toLF: "a\nb\n") == "a\rb\r")
        #expect(LineEnding.lf.apply(toLF: "a\nb\n") == "a\nb\n")
    }

    @Test func convertMixedToCRLF() {
        #expect(LineEnding.convert("a\r\nb\nc\r", to: .crlf) == "a\r\nb\r\nc\r\n")
    }
}
