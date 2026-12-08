import Testing
import Foundation
@testable import TexyCore

@MainActor
struct AgentRunTests {
    private let ctx = AgentContext(fileName: "a.txt", isSelection: false, lineCount: 1)

    private func run(_ provider: FakeProvider, text: String = "a b\n", max: Int = 128_000) -> AgentRun {
        AgentRun(provider: provider, text: text, instruction: "x", context: ctx, maxOutputTokens: max)
    }

    @Test func tooLargeRefusesWithoutCallingProvider() async {
        let p = FakeProvider([.delta("x")])
        let r = run(p, text: String(repeating: "a", count: 600 * 1024))
        r.start()
        await r.finished()
        guard case .failed(.tooLarge) = r.state else { Issue.record("got \(r.state)"); return }
        #expect(p.callCount == 0)
    }

    @Test func streamsPreviewThenSucceeds() async {
        let p = FakeProvider([.delta("a"), .delta("b")])
        let r = run(p, text: "q")
        var seen: [AgentRun.State] = []
        r.onChange = { seen.append($0) }
        r.start()
        await r.finished()
        #expect(seen.contains(.streaming(preview: "a")))
        #expect(seen.contains(.streaming(preview: "ab")))
        #expect(r.state == .succeeded(result: "ab"))
        #expect(p.callCount == 1)
    }

    @Test func resultIsPostProcessed() async {
        let p = FakeProvider([.delta("```csv\na,b\n```")])
        let r = run(p, text: "a b\n")
        r.start(); await r.finished()
        #expect(r.state == .succeeded(result: "a,b\n"))
    }

    @Test func emptyOutputIsAnError() async {
        let p = FakeProvider([])
        let r = run(p, text: "keep me")
        r.start(); await r.finished()
        #expect(r.state == .failed(.emptyOutput))
    }

    @Test func whitespaceOnlyOutputIsAnError() async {
        let p = FakeProvider([.delta("  "), .delta("\n\n")])
        let r = run(p, text: "keep me")
        r.start(); await r.finished()
        #expect(r.state == .failed(.emptyOutput))
    }

    @Test func emptyFenceIsAnError() async {
        let p = FakeProvider([.delta("```\n```")])
        let r = run(p, text: "keep me")
        r.start(); await r.finished()
        #expect(r.state == .failed(.emptyOutput))
    }

    @Test func truncationFails() async {
        let p = FakeProvider([.delta("part"), .fail(.truncated)])
        let r = run(p)
        r.start(); await r.finished()
        #expect(r.state == .failed(.truncated))
    }

    @Test func otherErrorsMapToFailed() async {
        struct Boom: Error {}
        let p = FakeProvider([.fail(.refused(category: "x"))])
        let r = run(p)
        r.start(); await r.finished()
        #expect(r.state == .failed(.refused(category: "x")))
    }

    @Test func cancelFails() async {
        let p = FakeProvider([.delta("par"), .hangUntilCancelled])
        let r = run(p)
        r.start()
        let deadline = ContinuousClock.now + .seconds(2)
        while case .streaming(let s) = r.state, s.isEmpty {
            if ContinuousClock.now > deadline {
                Issue.record("timed out waiting for the first delta")
                break
            }
            await Task.yield()
        }
        r.cancel()
        #expect(r.state == .failed(.cancelled))
        await r.finished()
        // The provider's stream ended without throwing; that must not become a result.
        #expect(r.state == .failed(.cancelled))
    }

    @Test func cancelBeforeAnyDeltaStaysCancelled() async {
        let p = FakeProvider([.hangUntilCancelled])
        let r = run(p)
        r.start()
        r.cancel()
        await r.finished()
        #expect(r.state == .failed(.cancelled))
    }

    @Test func cancelAfterSuccessDoesNotChangeResult() async {
        let p = FakeProvider([.delta("done")])
        let r = run(p, text: "q")
        r.start(); await r.finished()
        r.cancel()
        #expect(r.state == .succeeded(result: "done"))
    }

    @Test func startTwiceCallsProviderOnce() async {
        let p = FakeProvider([.delta("a")])
        let r = run(p, text: "q")
        r.start(); r.start()
        await r.finished()
        #expect(p.callCount == 1)
    }
}
