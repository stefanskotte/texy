import Foundation
@testable import TexyCore

/// Scripted `AgentProvider` for offline tests.
final class FakeProvider: AgentProvider, @unchecked Sendable {
    enum Step: Sendable {
        case delta(String)
        case fail(AgentError)
        /// Suspends until the consuming task is cancelled, then finishes WITHOUT throwing
        /// (the real AsyncThrowingStream behaviour the contract warns about).
        case hangUntilCancelled
    }

    let id = "fake"
    private let lock = NSLock()
    private var _calls = 0
    private let steps: [Step]

    init(_ steps: [Step]) { self.steps = steps }

    var callCount: Int { lock.lock(); defer { lock.unlock() }; return _calls }

    func transform(text: String, instruction: String, context: AgentContext) -> AsyncThrowingStream<String, Error> {
        lock.lock(); _calls += 1; lock.unlock()
        let steps = self.steps
        return AsyncThrowingStream { continuation in
            let task = Task {
                for step in steps {
                    switch step {
                    case let .delta(s):
                        continuation.yield(s)
                        await Task.yield()
                    case let .fail(e):
                        continuation.finish(throwing: e)
                        return
                    case .hangUntilCancelled:
                        while !Task.isCancelled { try? await Task.sleep(nanoseconds: 5_000_000) }
                        continuation.finish()
                        return
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
