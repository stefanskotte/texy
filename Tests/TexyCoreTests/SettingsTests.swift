import Testing
import Foundation
@testable import TexyCore

@Suite struct SettingsTests {
    private func configURL() throws -> URL {
        try TempDir.make().appending(path: "settings.json")
    }

    @Test func partialSettingsUseDefaults() throws {
        let url = try configURL()
        try Data(#"{"fontSize": 15}"#.utf8).write(to: url)
        let file = ConfigFile(url: url, defaults: Settings())
        #expect(file.reload() == .success(Settings(fontSize: 15)))
        #expect(file.current.fontSize == 15)
        #expect(file.current.tabSize == 4)
        #expect(file.current.theme == "system")
    }

    @Test func unknownKeysIgnored() throws {
        let url = try configURL()
        try Data(#"{"fontSize": 11, "bogus": [1,2], "agent": {"zzz": 1}}"#.utf8).write(to: url)
        let file = ConfigFile(url: url, defaults: Settings())
        file.reload()
        #expect(file.current.fontSize == 11)
        #expect(file.current.agent == AgentSettings())
        #expect(file.lastError == nil)
    }

    @Test func invalidJSONKeepsLastGood() throws {
        let url = try configURL()
        let file = ConfigFile(url: url, defaults: Settings())
        try file.save(Settings(fontSize: 20))
        #expect(file.reload() == .success(Settings(fontSize: 20)))
        try Data(#"{ "fontSize": "#.utf8).write(to: url)
        let result = file.reload()
        guard case .failure(let error) = result else {
            Issue.record("expected failure"); return
        }
        #expect(error.line == 1)
        #expect(file.lastError == error)
        #expect(file.current.fontSize == 20)
    }

    @Test func errorLineIsOneBased() throws {
        let url = try configURL()
        try Data("{\n  \"fontSize\": 1,\n  oops\n}".utf8).write(to: url)
        let file = ConfigFile(url: url, defaults: Settings())
        guard case .failure(let error) = file.reload() else { Issue.record("expected failure"); return }
        #expect(error.line == 3)
    }

    @Test func missingFileIsDefaults() throws {
        let file = ConfigFile(url: try configURL(), defaults: Settings())
        #expect(file.reload() == .success(Settings()))
        #expect(file.current == Settings())
        #expect(file.lastError == nil)
    }

    @Test func successfulReloadClearsError() throws {
        let url = try configURL()
        let file = ConfigFile(url: url, defaults: Settings())
        try Data("{".utf8).write(to: url)
        file.reload()
        #expect(file.lastError != nil)
        try Data("{}".utf8).write(to: url)
        file.reload()
        #expect(file.lastError == nil)
    }

    @Test func saveRoundTripsSortedAndPretty() throws {
        let url = try configURL()
        let file = ConfigFile(url: url, defaults: Settings())
        var s = Settings()
        s.wordWrap = true
        s.agent.maxTokens = 1000
        try file.save(s)
        let text = try String(contentsOf: url, encoding: .utf8)
        #expect(text.contains("\n"))
        let a = try #require(text.range(of: "\"agent\""))
        let f = try #require(text.range(of: "\"fontName\""))
        #expect(a.lowerBound < f.lowerBound)
        let other = ConfigFile(url: url, defaults: Settings())
        #expect(other.reload() == .success(s))
    }

    @Test func agentDefaults() {
        let a = AgentSettings()
        #expect(a.model == "claude-haiku-5-5")
        #expect(a.maxTokens == nil)
        #expect(a.systemPromptExtra == "")
    }

    @Test func settingsDefaults() {
        let s = Settings()
        #expect(s.fontName == "SFMono-Regular")
        #expect(s.fontSize == 13)
        #expect(s.tabSize == 4)
        #expect(s.insertSpaces == false)
        #expect(s.wordWrap == false)
        #expect(s.showLineNumbers)
        #expect(s.reopenSessionOnLaunch)
        #expect(s.defaultEncoding == "utf-8")
        #expect(s.fallbackEncoding == "windows-1252")
        #expect(s.defaultLineEnding == .lf)
    }
}
