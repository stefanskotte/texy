import Foundation

/// Streams a transformation from the Anthropic Messages API.
///
/// Cancelling the consuming Task cancels the underlying URLSession task. The returned stream
/// may then end without throwing (an `AsyncThrowingStream` behavior), so consumers must check
/// `Task.isCancelled` / `try Task.checkCancellation()` after the loop before using the text.
public struct ClaudeProvider: AgentProvider {
    public let id = "claude"

    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2026-10-21"
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    /// Rough size estimate used for the pre-flight check (spec 7.6).
    static let charsPerToken = 4
    private static let maxErrorBodyBytes = 64 * 1024

    private let apiKey: @Sendable () throws -> String?
    private let settings: AgentSettings
    private let session: URLSession

    public init(apiKey: @escaping @Sendable () throws -> String?, settings: AgentSettings, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.settings = settings
        self.session = session
    }

    public func transform(text: String, instruction: String, context: AgentContext) -> AsyncThrowingStream<String, Error> {
        let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
        let task = Task {
            do {
                try await run(text: text, instruction: instruction, context: context) { continuation.yield($0) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: Self.map(error))
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    // MARK: - Request

    private func run(text: String, instruction: String, context: AgentContext, yield: (String) -> Void) async throws {
        let key: String
        do {
            guard let k = try apiKey(), !k.isEmpty else { throw AgentError.missingAPIKey }
            key = k
        } catch {
            throw AgentError.missingAPIKey
        }

        let model = ModelCatalog.info(settings.model)
        let maxTokens = AgentLimits.maxOutputTokens(settings)   // the same budget AgentRun's size guard uses
        // The reply is roughly as long as the input, so the output budget is the binding limit.
        let estimatedTokens = (text.utf8.count + Self.charsPerToken - 1) / Self.charsPerToken
        if estimatedTokens > maxTokens {
            throw AgentError.tooLarge(
                estimatedKB: (text.utf8.count + 1023) / 1024,
                limitKB: maxTokens * Self.charsPerToken / 1024)
        }

        var body: [String: Any] = [
            "model": settings.model,
            "max_tokens": maxTokens,
            "stream": true,
            "system": PromptBuilder.system(extra: settings.systemPromptExtra),
            "messages": [["role": "user", "content": PromptBuilder.userMessage(text: text, instruction: instruction, context: context)]],
            "output_config": ["effort": "low"],
        ]
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        if model?.supportsServerFallback == true {
            request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
            body["fallbacks"] = "default"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AgentError.network("Unexpected response")
            }
            guard http.statusCode == 200 else {
                throw try await Self.httpError(http, bytes: bytes)
            }
            try await Self.consume(bytes, yield: yield)
        } catch {
            throw Self.redact(Self.map(error), key: key)
        }
    }

    /// Never let the key travel into an error, even if a server echoes it back.
    private static func redact(_ error: Error, key: String) -> Error {
        func clean(_ s: String) -> String { s.replacingOccurrences(of: key, with: "[redacted]") }
        switch error as? AgentError {
        case let .http(status, type, message)?: return AgentError.http(status: status, type: clean(type), message: clean(message))
        case let .stream(type, message)?: return AgentError.stream(type: clean(type), message: clean(message))
        case let .network(message)?: return AgentError.network(clean(message))
        default: return error
        }
    }

    // MARK: - Response

    private static func consume(_ bytes: URLSession.AsyncBytes, yield: (String) -> Void) async throws {
        var splitter = SSELineSplitter()
        var parser = SSEParser()
        for try await byte in bytes {
            guard let line = splitter.feed(byte), let event = parser.feed(line: line) else { continue }
            if try handle(event, yield: yield) { return }
        }
        if let line = splitter.finish(), let event = parser.feed(line: line), try handle(event, yield: yield) { return }
        if let event = parser.finish(), try handle(event, yield: yield) { return }
        throw AgentError.stream(type: "incomplete", message: "The connection closed before the reply finished.")
    }

    /// Returns true when the turn ended normally.
    private static func handle(_ event: SSEEvent, yield: (String) -> Void) throws -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: Data(event.data.utf8)) as? [String: Any] else {
            return false // not JSON (or a non-object): nothing we understand
        }
        switch (json["type"] as? String) ?? event.event {
        case "content_block_delta":
            if let delta = json["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
               let text = delta["text"] as? String, !text.isEmpty {
                yield(text)
            }
            return false
        case "message_delta":
            guard let delta = json["delta"] as? [String: Any], let reason = delta["stop_reason"] as? String else { return false }
            switch reason {
            case "end_turn": return true
            case "max_tokens": throw AgentError.truncated
            case "refusal":
                throw AgentError.refused(category: (delta["stop_details"] as? [String: Any])?["category"] as? String)
            default: throw AgentError.stream(type: "unexpected_stop", message: reason)
            }
        case "error":
            let err = json["error"] as? [String: Any]
            throw AgentError.stream(type: err?["type"] as? String ?? "error", message: err?["message"] as? String ?? "Unknown error")
        default:
            return false // ping, message_start, content_block_start/stop, message_stop, unknown future events
        }
    }

    private static func httpError(_ http: HTTPURLResponse, bytes: URLSession.AsyncBytes) async throws -> AgentError {
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count >= maxErrorBodyBytes { break }
        }
        var type = "unknown"
        var message = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let err = json["error"] as? [String: Any] {
            type = err["type"] as? String ?? type
            message = err["message"] as? String ?? message
        }
        if let retry = http.value(forHTTPHeaderField: "retry-after"),
           let seconds = Int(retry.trimmingCharacters(in: .whitespaces)) {
            message += " (retry after \(seconds)s)"
        }
        return .http(status: http.statusCode, type: type, message: message)
    }

    private static func map(_ error: Error) -> Error {
        if let e = error as? AgentError { return e }
        if error is CancellationError { return AgentError.cancelled }
        if let e = error as? URLError {
            return e.code == .cancelled ? AgentError.cancelled : AgentError.network(e.localizedDescription)
        }
        return AgentError.network(error.localizedDescription)
    }
}
