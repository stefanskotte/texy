import Testing
import Foundation
@testable import TexyCore

@Suite struct SSEParserTests {
    private func run(_ lines: [String]) -> [SSEEvent] {
        var p = SSEParser()
        return lines.compactMap { p.feed(line: $0) }
    }

    @Test func parserDispatchesOnBlankLine() {
        var p = SSEParser()
        #expect(p.feed(line: "event: message_start") == nil)
        #expect(p.feed(line: #"data: {"a":1}"#) == nil)
        #expect(p.feed(line: "") == SSEEvent(event: "message_start", data: #"{"a":1}"#))
        // State is reset after dispatch.
        #expect(p.feed(line: "data: x") == nil)
        #expect(p.feed(line: "") == SSEEvent(event: nil, data: "x"))
    }

    @Test func parserHandlesMultiDataAndComments() {
        let events = run([": keep-alive", "data: one", ": mid comment", "data: two", "data:three", ""])
        #expect(events == [SSEEvent(event: nil, data: "one\ntwo\nthree")])
    }

    @Test func blankLineWithoutDataDispatchesNothing() {
        #expect(run(["", "event: ping", "", ": c", ""]).isEmpty)
    }

    @Test func onlyOneLeadingSpaceIsStripped() {
        #expect(run(["data:  two spaces", ""]) == [SSEEvent(event: nil, data: " two spaces")])
        #expect(run(["data", ""]) == [SSEEvent(event: nil, data: "")])
    }

    @Test func pingAndUnknownFieldsAreHarmless() {
        let events = run(["event: ping", #"data: {"type":"ping"}"#, "", "id: 7", "retry: 100", "data: x", ""])
        #expect(events.count == 2)
        #expect(events[0].event == "ping")
        #expect(events[1] == SSEEvent(event: nil, data: "x"))
    }

    @Test func finishFlushesUnterminatedEvent() {
        var p = SSEParser()
        _ = p.feed(line: "data: tail")
        #expect(p.finish() == SSEEvent(event: nil, data: "tail"))
        #expect(p.finish() == nil)
    }

    private func split(_ chunks: [String]) -> [String] {
        var s = SSELineSplitter()
        var lines: [String] = []
        for chunk in chunks { for b in chunk.utf8 { if let l = s.feed(b) { lines.append(l) } } }
        if let l = s.finish() { lines.append(l) }
        return lines
    }

    @Test func splitterHandlesCRLFAndLFAndCR() {
        #expect(split(["a\r\nb\nc\rd\n"]) == ["a", "b", "c", "d"])
        #expect(split(["data: x\r\n\r\ndata: y\n\n"]) == ["data: x", "", "data: y", ""])
    }

    @Test func splitterHandlesCRLFSplitAcrossChunks() {
        #expect(split(["a\r", "\nb\r\n", "\r", "\n"]) == ["a", "b", ""])
    }

    @Test func splitterKeepsMultibyteSplitAcrossChunks() {
        let bytes = Array("é—\n".utf8)
        var s = SSELineSplitter()
        var out: [String] = []
        for b in bytes { if let l = s.feed(b) { out.append(l) } }
        #expect(out == ["é—"])
    }
}
