import Foundation

/// One agent transformation. Streams into a preview; the caller decides whether to apply the
/// result. The run never touches a document, so cancel, error, truncation or empty output
/// cannot leave half-transformed text behind.
@MainActor
public final class AgentRun {
    public enum State: Equatable {
        case idle
        case streaming(preview: String)
        case succeeded(result: String)
        case failed(AgentError)

        var isTerminal: Bool {
            switch self {
            case .succeeded, .failed: return true
            case .idle, .streaming: return false
            }
        }
    }

    public private(set) var state: State = .idle
    public var onChange: ((State) -> Void)?

    private let provider: any AgentProvider
    private let text: String
    private let instruction: String
    private let context: AgentContext
    private let maxOutputTokens: Int
    private var task: Task<Void, Never>?

    public init(provider: any AgentProvider, text: String, instruction: String,
                context: AgentContext, maxOutputTokens: Int) {
        self.provider = provider
        self.text = text
        self.instruction = instruction
        self.context = context
        self.maxOutputTokens = maxOutputTokens
    }

    public func start() {
        guard case .idle = state, task == nil else { return }
        if let error = SizeGuard.check(text: text, maxOutputTokens: maxOutputTokens) {
            set(.failed(error))
            return
        }
        set(.streaming(preview: ""))
        let stream = provider.transform(text: text, instruction: instruction, context: context)
        task = Task { [weak self] in
            var accumulated = ""
            do {
                for try await delta in stream {
                    try Task.checkCancellation()
                    accumulated += delta
                    self?.set(.streaming(preview: accumulated))
                }
                // A cancelled consumer may see the stream end without a throw.
                try Task.checkCancellation()
                self?.complete(accumulated)
            } catch is CancellationError {
                self?.set(.failed(.cancelled))
            } catch let error as AgentError {
                self?.set(.failed(error))
            } catch {
                self?.set(.failed(.network(error.localizedDescription)))
            }
        }
    }

    public func cancel() {
        guard !state.isTerminal else { return }
        task?.cancel()
        set(.failed(.cancelled))
    }

    /// Suspends until the stream task has ended. For tests and shutdown.
    func finished() async { await task?.value }

    private func complete(_ output: String) {
        let cleaned = OutputPostProcessor.clean(output, original: text)
        if cleaned.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            set(.failed(.emptyOutput))
        } else {
            set(.succeeded(result: cleaned))
        }
    }

    /// Terminal states are final: a late write from the stream task cannot override a cancel.
    private func set(_ new: State) {
        guard !state.isTerminal else { return }
        state = new
        onChange?(new)
    }
}
