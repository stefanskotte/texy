import Foundation

public struct AgentContext: Sendable, Equatable {
    public var fileName: String?
    public var isSelection: Bool
    public var lineCount: Int

    public init(fileName: String?, isSelection: Bool, lineCount: Int) {
        self.fileName = fileName
        self.isSelection = isSelection
        self.lineCount = lineCount
    }
}

public enum AgentError: Error, Equatable, Sendable {
    case missingAPIKey
    case tooLarge(estimatedKB: Int, limitKB: Int)
    case http(status: Int, type: String, message: String)
    case stream(type: String, message: String)
    case truncated
    case refused(category: String?)
    case emptyOutput
    case cancelled
    case network(String)

    /// Short, plain text for the status bar. Never contains the API key.
    public var userMessage: String {
        switch self {
        case .missingAPIKey:
            return "No API key. Add one in Settings > Agent."
        case let .tooLarge(estimatedKB, limitKB):
            return "Too large for the agent (about \(estimatedKB) KB, limit \(limitKB) KB). Select a smaller range."
        case let .http(status, _, message):
            switch status {
            case 401: return "The API key was rejected. Check it in Settings > Agent."
            case 403: return "This API key is not allowed to do that."
            case 404: return "Model not found. Pick another model in Settings > Agent."
            case 413: return "The request was too large for the API."
            case 429: return "Rate limited. Try again shortly." + Self.retrySuffix(message)
            case 529: return "Claude is overloaded. Try again shortly." + Self.retrySuffix(message)
            case 500...599: return "Claude had a server error (\(status)). Try again."
            default: return "Request failed (\(status)): \(message)"
            }
        case let .stream(type, message):
            if type == "overloaded_error" { return "Claude is overloaded. Try again shortly." }
            return "Claude stopped with an error: \(message)"
        case .truncated:
            return "The reply was cut off at the token limit. Nothing was changed."
        case let .refused(category):
            if let category { return "Claude declined this request (\(category)). Nothing was changed." }
            return "Claude declined this request. Nothing was changed."
        case .emptyOutput:
            return "Claude returned nothing. Nothing was changed."
        case .cancelled:
            return "Cancelled."
        case let .network(message):
            return "Network problem: \(message)"
        }
    }

    /// The provider appends " (retry after Ns)" to the message when the server sent `retry-after`.
    private static func retrySuffix(_ message: String) -> String {
        guard let range = message.range(of: "(retry after ") else { return "" }
        let tail = message[range.lowerBound...]
        return " " + tail
    }
}

extension AgentError: LocalizedError {
    public var errorDescription: String? { userMessage }
}

public protocol AgentProvider: Sendable {
    var id: String { get }
    /// Yields text deltas. The stream finishes normally only when the model ends its turn;
    /// every other outcome throws an `AgentError`.
    ///
    /// Exception: if the consumer's Task is cancelled, `AsyncThrowingStream` may end iteration
    /// without throwing. Consumers MUST call `try Task.checkCancellation()` (or check
    /// `Task.isCancelled`) after the loop, before using the accumulated text, and treat
    /// cancellation as a rollback.
    func transform(text: String, instruction: String, context: AgentContext) -> AsyncThrowingStream<String, Error>
}
