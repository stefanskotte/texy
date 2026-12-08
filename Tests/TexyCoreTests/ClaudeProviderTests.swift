import Testing
import Foundation
@testable import TexyCore

@Suite struct ClaudeProviderTests {
    private let context = AgentContext(fileName: "notes.txt", isSelection: true, lineCount: 3)

    private struct Fixture {
        let provider: ClaudeProvider
        let stub: StubResponse
        let key: String
    }

    private func makeProvider(
        _ stub: StubResponse,
        model: String = "claude-haiku-5-5",
        maxTokens: Int? = nil,
        extra: String = "",
        key: String = "k"
    ) -> Fixture {
        // Unique key per test keeps parallel tests apart; "k" appears only as a prefix.
        let unique = key + "-" + UUID().uuidString
        MockURLProtocol.register(stub, key: unique)
        let provider = ClaudeProvider(
            apiKey: { unique },
            settings: AgentSettings(model: model, maxTokens: maxTokens, systemPromptExtra: extra),
            session: MockURLProtocol.session()
        )
        return Fixture(provider: provider, stub: stub, key: unique)
    }

    private func collect(_ f: Fixture, text: String = "hello", instruction: String = "uppercase") async throws -> String {
        var out = ""
        for try await d in f.provider.transform(text: text, instruction: instruction, context: context) { out += d }
        return out
    }

    private func failure(_ f: Fixture, text: String = "hello") async -> AgentError? {
        do { _ = try await collect(f, text: text); return nil } catch { return error as? AgentError }
    }

    // MARK: - Prompt

    @Test func userMessageFormat() {
        let msg = PromptBuilder.userMessage(text: "a\nb", instruction: "sort", context: AgentContext(fileName: "x.csv", isSelection: false, lineCount: 2))
        #expect(msg == "Instruction: sort\nFile: x.csv · Scope: whole document · Lines: 2\n<text>\na\nb\n</text>")
        let untitled = PromptBuilder.userMessage(text: "", instruction: "i", context: AgentContext(fileName: nil, isSelection: true, lineCount: 1))
        #expect(untitled == "Instruction: i\nFile: untitled · Scope: selection · Lines: 1\n<text>\n\n</text>")
    }

    @Test func systemPromptAppendsExtra() {
        #expect(PromptBuilder.system(extra: "") == PromptBuilder.baseSystemPrompt)
        #expect(PromptBuilder.system(extra: "  \n") == PromptBuilder.baseSystemPrompt)
        #expect(PromptBuilder.system(extra: "Use British spelling.") == PromptBuilder.baseSystemPrompt + "\n\nUse British spelling.")
        #expect(PromptBuilder.baseSystemPrompt.hasPrefix("You transform plain text."))
    }

    // MARK: - Catalog

    @Test func catalogMatchesBrief() {
        #expect(ModelCatalog.all.map(\.id) == ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5"])
        #expect(ModelCatalog.all.map(\.supportsServerFallback) == [false, true, true])
        #expect(ModelCatalog.all.allSatisfy { $0.maxOutputTokens == 128_000 })
        #expect(ModelCatalog.defaultID == "claude-haiku-5-5")
        #expect(ModelCatalog.info("nope") == nil)
        #expect(AgentSettings().model == ModelCatalog.defaultID)
    }

    // MARK: - Request shape

    @Test func requestShapeHaiku() async throws {
        let f = makeProvider(StubResponse(body: SSEFixtures.hello))
        _ = try await collect(f)

        let req = try #require(f.stub.requests.first)
        #expect(req.httpMethod == "POST")
        #expect(req.url?.absoluteString == "https://api.anthropic.com/v1/messages")
        #expect(req.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        #expect(req.value(forHTTPHeaderField: "x-api-key") == f.key)
        #expect(req.value(forHTTPHeaderField: "content-type") == "application/json")
        #expect(req.value(forHTTPHeaderField: "anthropic-beta") == nil)

        let body = try f.stub.jsonBody()
        #expect(body["model"] as? String == "claude-haiku-5-5")
        #expect(body["max_tokens"] as? Int == 128_000)
        #expect(body["stream"] as? Bool == true)
        #expect((body["output_config"] as? [String: Any])?["effort"] as? String == "low")
        #expect(body["system"] as? String == PromptBuilder.baseSystemPrompt)
        let messages = try #require(body["messages"] as? [[String: Any]])
        #expect(messages.count == 1)
        #expect(messages[0]["role"] as? String == "user")
        #expect(messages[0]["content"] as? String == PromptBuilder.userMessage(text: "hello", instruction: "uppercase", context: context))
        for forbidden in ["fallbacks", "temperature", "top_p", "top_k", "thinking"] {
            #expect(body[forbidden] == nil, "\(forbidden) must not be sent")
        }
        #expect(Set(body.keys) == ["model", "max_tokens", "stream", "system", "messages", "output_config"])
    }

    @Test func requestShapeSonnetHasFallback() async throws {
        for model in ["claude-sonnet-5-5", "claude-opus-5-5"] {
            let f = makeProvider(StubResponse(body: SSEFixtures.hello), model: model)
            _ = try await collect(f)
            let req = try #require(f.stub.requests.first)
            #expect(req.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
            let body = try f.stub.jsonBody()
            #expect(body["model"] as? String == model)
            #expect(body["fallbacks"] as? String == "default")
            for forbidden in ["temperature", "top_p", "top_k", "thinking"] {
                #expect(body[forbidden] == nil)
            }
        }
    }

    @Test func unknownModelIsSentWithSmallBudgetAndNoFallback() async throws {
        let f = makeProvider(StubResponse(body: SSEFixtures.hello), model: "claude-future-9")
        _ = try await collect(f)
        let body = try f.stub.jsonBody()
        #expect(body["model"] as? String == "claude-future-9")
        #expect(body["max_tokens"] as? Int == 32_000)
        #expect(body["fallbacks"] == nil)
        #expect(f.stub.requests.first?.value(forHTTPHeaderField: "anthropic-beta") == nil)
    }

    @Test func maxTokensOverride() async throws {
        let f = makeProvider(StubResponse(body: SSEFixtures.hello), maxTokens: 4096, extra: "Be terse.")
        _ = try await collect(f)
        let body = try f.stub.jsonBody()
        #expect(body["max_tokens"] as? Int == 4096)
        #expect(body["system"] as? String == PromptBuilder.system(extra: "Be terse."))
    }

    // MARK: - Streaming

    @Test func streamsTextDeltasIgnoringThinking() async throws {
        let sse = SSEFixtures.messageStart + SSEFixtures.thinkingBlock + SSEFixtures.ping
            + SSEFixtures.textStart(1) + SSEFixtures.textDelta("Hel", index: 1) + SSEFixtures.textDelta("lo", index: 1)
            + SSEFixtures.blockStop(1) + SSEFixtures.stop("end_turn") + SSEFixtures.messageStop
        let f = makeProvider(StubResponse(body: sse))
        var deltas: [String] = []
        for try await d in f.provider.transform(text: "x", instruction: "y", context: context) { deltas.append(d) }
        #expect(deltas == ["Hel", "lo"])
    }

    @Test func handlesChunksSplitMidLineAndMidEvent() async throws {
        for size in [1, 2, 3, 7, 13, 50] {
            let f = makeProvider(StubResponse(body: SSEFixtures.hello, chunkSize: size))
            #expect(try await collect(f) == "Hello", "chunk size \(size)")
        }
    }

    @Test func handlesCRLFCommentsAndUnknownEvents() async throws {
        let sse = ": comment\r\n\r\n"
            + "event: message_start\r\ndata: {\"type\":\"message_start\"}\r\n\r\n"
            + "event: ping\r\ndata: {\"type\":\"ping\"}\r\n\r\n"
            + "event: brand_new_event\r\ndata: {\"type\":\"brand_new_event\",\"x\":1}\r\n\r\n"
            + "event: content_block_delta\r\ndata: {\"type\":\"content_block_delta\",\"index\":0,\r\n"
            + "data: \"delta\":{\"type\":\"text_delta\",\"text\":\"Hi\"}}\r\n\r\n"
            + "event: content_block_delta\r\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"future_delta\"}}\r\n\r\n"
            + SSEFixtures.stop("end_turn").replacingOccurrences(of: "\n", with: "\r\n")
        let f = makeProvider(StubResponse(body: sse, chunkSize: 5))
        #expect(try await collect(f) == "Hi")
    }

    @Test func preservesNewlinesAndUnicodeInDeltas() async throws {
        let sse = SSEFixtures.textDelta(#"line1\nline2 é "#) + SSEFixtures.textDelta("—ok") + SSEFixtures.stop("end_turn")
        let f = makeProvider(StubResponse(body: sse, chunkSize: 3))
        #expect(try await collect(f) == "line1\nline2 é —ok")
    }

    @Test func finishesImmediatelyOnEndTurnWithoutMessageStop() async throws {
        let f = makeProvider(StubResponse(body: SSEFixtures.textDelta("A") + SSEFixtures.stop("end_turn")))
        #expect(try await collect(f) == "A")
    }

    @Test func maxTokensStopIsTruncated() async {
        let f = makeProvider(StubResponse(body: SSEFixtures.textDelta("partial") + SSEFixtures.stop("max_tokens")))
        #expect(await failure(f) == .truncated)
    }

    @Test func refusalMapsCategory() async {
        let f = makeProvider(StubResponse(body: SSEFixtures.stop("refusal", details: #"{"type":"refusal","category":"cyber"}"#)))
        #expect(await failure(f) == .refused(category: "cyber"))
        let g = makeProvider(StubResponse(body: SSEFixtures.stop("refusal")))
        #expect(await failure(g) == .refused(category: nil))
    }

    @Test func unexpectedStopReasonMaps() async {
        let f = makeProvider(StubResponse(body: SSEFixtures.stop("pause_turn")))
        #expect(await failure(f) == .stream(type: "unexpected_stop", message: "pause_turn"))
    }

    @Test func errorEventMaps() async {
        let sse = SSEFixtures.textDelta("x") + SSEFixtures.event("error", #"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#)
        let f = makeProvider(StubResponse(body: sse))
        #expect(await failure(f) == .stream(type: "overloaded_error", message: "Overloaded"))
    }

    @Test func streamEndingWithoutStopIsAnError() async {
        let f = makeProvider(StubResponse(body: SSEFixtures.textDelta("x")))
        let err = await failure(f)
        guard case .stream(let type, _)? = err else { Issue.record("got \(String(describing: err))"); return }
        #expect(type == "incomplete")
    }

    // MARK: - HTTP errors

    private func errorBody(_ type: String, _ message: String) -> String {
        #"{"type":"error","error":{"type":"\#(type)","message":"\#(message)"}}"#
    }

    @Test func http401Maps() async {
        let f = makeProvider(StubResponse(status: 401, body: errorBody("authentication_error", "invalid x-api-key")))
        #expect(await failure(f) == .http(status: 401, type: "authentication_error", message: "invalid x-api-key"))
    }

    @Test func httpStatusesMapWithReadableMessages() async {
        let cases: [(Int, String, String)] = [
            (403, "permission_error", "no access"),
            (404, "not_found_error", "model: nope"),
            (413, "request_too_large", "too big"),
            (429, "rate_limit_error", "slow down"),
            (500, "api_error", "boom"),
            (503, "api_error", "down"),
            (529, "overloaded_error", "Overloaded"),
        ]
        for (status, type, message) in cases {
            let f = makeProvider(StubResponse(status: status, body: errorBody(type, message)))
            let err = await failure(f)
            #expect(err == .http(status: status, type: type, message: message), "status \(status)")
            #expect(err?.userMessage.isEmpty == false)
            #expect(err?.userMessage.contains("{") == false)
        }
    }

    @Test func nonJSONErrorBodyStillMaps() async {
        let f = makeProvider(StubResponse(status: 502, body: "<html>Bad Gateway</html>"))
        let err = await failure(f)
        guard case .http(let status, let type, _)? = err else { Issue.record("got \(String(describing: err))"); return }
        #expect(status == 502)
        #expect(type == "unknown")
    }

    @Test func retryAfterIsReported() async {
        let f = makeProvider(StubResponse(status: 429, headers: ["retry-after": "30"], body: errorBody("rate_limit_error", "slow down")))
        let err = await failure(f)
        guard case .http(429, "rate_limit_error", let message)? = err else { Issue.record("got \(String(describing: err))"); return }
        #expect(message.contains("retry after 30"))
        #expect(err?.userMessage.contains("retry after 30") == true)
    }

    @Test func userMessagesAreShortAndPlain() {
        #expect(AgentError.http(status: 401, type: "authentication_error", message: "m").userMessage.contains("API key"))
        #expect(AgentError.http(status: 529, type: "overloaded_error", message: "m").userMessage.contains("overloaded"))
        #expect(AgentError.tooLarge(estimatedKB: 900, limitKB: 500).userMessage.contains("900"))
        #expect(AgentError.missingAPIKey.userMessage.contains("API key"))
        #expect(AgentError.truncated.userMessage.contains("token limit"))
        #expect(AgentError.refused(category: "cyber").userMessage.contains("cyber"))
        #expect(AgentError.emptyOutput.userMessage.isEmpty == false)
        #expect(AgentError.cancelled.userMessage.isEmpty == false)
        #expect(AgentError.network("offline").userMessage.contains("offline"))
        #expect(AgentError.stream(type: "overloaded_error", message: "m").userMessage.contains("overloaded"))
    }

    // MARK: - Key handling

    @Test func missingKeyMakesNoRequest() async {
        let before = MockURLProtocol.unkeyedRequests.count
        for key in [nil, ""] as [String?] {
            let provider = ClaudeProvider(apiKey: { key }, settings: AgentSettings(), session: MockURLProtocol.session())
            do {
                for try await _ in provider.transform(text: "x", instruction: "y", context: context) {}
                Issue.record("expected failure")
            } catch {
                #expect(error as? AgentError == .missingAPIKey)
            }
        }
        #expect(MockURLProtocol.unkeyedRequests.count == before)
    }

    @Test func throwingKeyLookupMapsToMissingKey() async {
        struct Boom: Error {}
        let provider = ClaudeProvider(apiKey: { throw Boom() }, settings: AgentSettings(), session: MockURLProtocol.session())
        do {
            for try await _ in provider.transform(text: "x", instruction: "y", context: context) {}
            Issue.record("expected failure")
        } catch {
            #expect(error as? AgentError == .missingAPIKey)
        }
    }

    @Test func errorDescriptionsNeverContainTheKey() async {
        let secret = "sk-ant-SECRET-" + UUID().uuidString
        // A hostile or sloppy server echoes the key back in every error path.
        let bodies: [(Int, String)] = [
            (401, errorBody("authentication_error", "invalid x-api-key: \(secret)")),
            (500, errorBody("api_error", "oops \(secret)")),
        ]
        var errors: [AgentError] = []
        for (status, body) in bodies {
            MockURLProtocol.register(StubResponse(status: status, body: body), key: secret)
            let provider = ClaudeProvider(apiKey: { secret }, settings: AgentSettings(), session: MockURLProtocol.session())
            do { for try await _ in provider.transform(text: "x", instruction: "y", context: context) {} } catch {
                if let e = error as? AgentError { errors.append(e) }
            }
        }
        MockURLProtocol.register(
            StubResponse(body: SSEFixtures.event("error", #"{"type":"error","error":{"type":"api_error","message":"bad \#(secret)"}}"#)),
            key: secret)
        let provider = ClaudeProvider(apiKey: { secret }, settings: AgentSettings(), session: MockURLProtocol.session())
        do { for try await _ in provider.transform(text: "x", instruction: "y", context: context) {} } catch {
            if let e = error as? AgentError { errors.append(e) }
        }
        errors += [.network("x"), .missingAPIKey, .truncated, .cancelled, .emptyOutput]

        #expect(errors.count >= 8)
        for e in errors {
            #expect(!e.userMessage.contains(secret))
            #expect(!e.localizedDescription.contains(secret))
            #expect(!String(describing: e).contains(secret))
            #expect(!"\(e)".contains(secret))
        }
    }

    // MARK: - Size limit

    @Test func tooLargeInputIsRefusedBeforeAnyRequest() async {
        let stub = StubResponse(body: SSEFixtures.hello)
        let f = makeProvider(stub, maxTokens: 1000) // ~4 KB of output budget
        let err = await failure(f, text: String(repeating: "a", count: 40_000))
        guard case .tooLarge(let est, let limit)? = err else { Issue.record("got \(String(describing: err))"); return }
        #expect(est >= 39 && est <= 40)
        #expect(limit == 4 || limit == 3)
        #expect(stub.requests.isEmpty)
    }

    @Test func inputWithinBudgetIsSent() async throws {
        let f = makeProvider(StubResponse(body: SSEFixtures.hello), maxTokens: 1000)
        _ = try await collect(f, text: String(repeating: "a", count: 3000))
        #expect(f.stub.requests.count == 1)
    }

    // MARK: - Network and cancellation

    @Test func urlErrorMapsToNetwork() async {
        // No stub registered for this key: the protocol fails the load with a URLError.
        let key = "unregistered-" + UUID().uuidString
        let provider = ClaudeProvider(apiKey: { key }, settings: AgentSettings(), session: MockURLProtocol.session())
        do {
            for try await _ in provider.transform(text: "x", instruction: "y", context: context) {}
            Issue.record("expected failure")
        } catch {
            guard case .network? = error as? AgentError else { Issue.record("got \(error)"); return }
        }
    }

    @Test func cancellingTheConsumerCancelsTheURLSessionTask() async throws {
        // URLSession.AsyncBytes hands bytes over in batches; pad so the first delta is delivered
        // while the response is still open.
        let padding = String(repeating: ": padding padding padding padding padding padding\n", count: 400)
        let first = Data((SSEFixtures.messageStart + SSEFixtures.textDelta("Hi") + padding).utf8)
        let stub = StubResponse(chunks: [first], hangs: true)
        let f = makeProvider(stub)

        let got = Locked<[String]>([])
        let task = Task {
            for try await d in f.provider.transform(text: "x", instruction: "y", context: context) {
                got.withLock { $0.append(d) }
            }
        }
        try await waitUntil { !got.withLock { $0 }.isEmpty }
        #expect(stub.stopped == false)
        task.cancel()
        try await waitUntil { stub.stopped }
        #expect(stub.stopped)
        #expect(got.withLock { $0 } == ["Hi"])
    }

    /// Pins the documented contract: when the consumer's Task is cancelled, the stream may end
    /// without throwing, so consumers must check cancellation after the loop.
    @Test func cancelledConsumerMustCheckCancellationAfterLoop() async throws {
        enum Outcome: Equatable { case completed(String), cancelled }
        let padding = String(repeating: ": padding padding padding padding padding padding\n", count: 400)
        let first = Data((SSEFixtures.messageStart + SSEFixtures.textDelta("Partial") + padding).utf8)
        let stub = StubResponse(chunks: [first], hangs: true)
        let f = makeProvider(stub)

        let loopExited = Locked(false)
        let sawCancelledAfterLoop = Locked<Bool?>(nil)
        let gotDelta = Locked(false)
        let task = Task<Outcome, Error> {
            var text = ""
            for try await d in f.provider.transform(text: "x", instruction: "y", context: context) {
                text += d
                gotDelta.withLock { $0 = true }
            }
            loopExited.withLock { $0 = true }
            sawCancelledAfterLoop.withLock { $0 = Task.isCancelled }
            // Documented pattern: check cancellation before using the accumulated text.
            do { try Task.checkCancellation() } catch { return .cancelled }
            return .completed(text)
        }
        try await waitUntil { gotDelta.withLock { $0 } }
        task.cancel()
        let outcome = try await task.value
        #expect(loopExited.withLock { $0 })
        #expect(sawCancelledAfterLoop.withLock { $0 } == true)
        #expect(outcome == .cancelled)
    }

    @Test func cancelledBeforeFirstByteStopsTheRequest() async throws {
        let stub = StubResponse(chunks: [], hangs: true)
        let f = makeProvider(stub)
        let task = Task {
            for try await _ in f.provider.transform(text: "x", instruction: "y", context: context) {}
        }
        try await waitUntil { !stub.requests.isEmpty }
        task.cancel()
        try await waitUntil { stub.stopped }
        #expect(stub.stopped)
    }

    private func waitUntil(timeout: Double = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { Issue.record("timed out waiting for condition"); return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func withLock<R>(_ body: (inout T) -> R) -> R { lock.withLock { body(&value) } }
}
