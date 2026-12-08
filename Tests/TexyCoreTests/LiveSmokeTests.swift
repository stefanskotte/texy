import Foundation
import Testing
@testable import TexyCore

/// Live call to the Anthropic API. Spends a few tokens, so it is off by default.
/// Run: TEST_RUNNER_TEXY_LIVE=1 scripts/test.sh LiveSmokeTests
/// Uses the key in the Keychain (the same item Texy uses), or ANTHROPIC_API_KEY.
@MainActor
struct LiveSmokeTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["TEXY_LIVE"] == "1"))
    func uppercaseHelloThroughAgentRun() async throws {
        let env = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"]
        let stored = try? KeychainSecretStore().read()
        let key = try #require(stored ?? env, "no API key in the Keychain or ANTHROPIC_API_KEY")
        let settings = AgentSettings()
        let provider = ClaudeProvider(apiKey: { key }, settings: settings)
        let max = settings.maxTokens ?? ModelCatalog.info(settings.model)?.maxOutputTokens ?? 32000
        let run = AgentRun(provider: provider, text: "hello", instruction: "uppercase this",
                           context: AgentContext(fileName: nil, isSelection: false, lineCount: 1),
                           maxOutputTokens: max)
        run.start()
        let deadline = ContinuousClock.now + .seconds(60)
        while !run.state.isTerminal, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(run.state == .succeeded(result: "HELLO"))
    }
}
