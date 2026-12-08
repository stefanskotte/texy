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

    /// settings.json is read before the first frame: a huge file must not slow launch.
    @Test func oversizedFileIsNotReadAndKeepsLastGood() throws {
        let url = try configURL()
        let file = ConfigFile(url: url, defaults: Settings(), maxBytes: 4096)
        try file.save(Settings(fontSize: 20))
        #expect(file.reload() == .success(Settings(fontSize: 20)))
        // Valid JSON, but over the limit: refused without parsing.
        let padded = #"{"fontSize": 9, "pad": ""# + String(repeating: "x", count: 5000) + #""}"#
        try Data(padded.utf8).write(to: url)
        guard case .failure(let error) = file.reload() else {
            Issue.record("expected failure"); return
        }
        #expect(error.message.contains("too large"))
        #expect(error.line == nil)
        #expect(file.lastError == error)
        #expect(file.current.fontSize == 20)
    }

    @Test func settingsLimitIsOneMegabyte() throws {
        #expect(ConfigFile<Settings>.defaultMaxBytes == 1024 * 1024)
        let url = try configURL()
        // Just under the default limit still loads.
        let json = #"{"fontSize": 12, "pad": ""# + String(repeating: "x", count: 1024 * 1024 - 40) + #""}"#
        try Data(json.utf8).write(to: url)
        let file = ConfigFile(url: url, defaults: Settings())
        #expect(file.reload() == .success(Settings(fontSize: 12)))
    }

    @Test func sizeLimitBoundary() throws {
        let url = try configURL()
        let file = ConfigFile(url: url, defaults: Settings(), maxBytes: 4096)
        func write(bytes: Int) throws {
            let head = #"{"fontSize": 14, "pad": ""#, tail = #""}"#
            let json = head + String(repeating: "x", count: bytes - head.utf8.count - tail.utf8.count) + tail
            try Data(json.utf8).write(to: url)
            #expect(try Data(contentsOf: url).count == bytes)
        }
        try write(bytes: 4096)
        #expect(file.reload() == .success(Settings(fontSize: 14)))   // exactly the limit: read
        try write(bytes: 4097)
        guard case .failure(let error) = file.reload() else {
            Issue.record("expected failure one byte over the limit"); return
        }
        #expect(error.message.contains("too large"))
    }

    /// A dotfiles-style settings.json that is a symlink: the size of the target counts.
    @Test func sizeGuardFollowsSymlinks() throws {
        let dir = try TempDir.make()
        let target = dir.appending(path: "dotfiles-settings.json")
        try Data((#"{"fontSize": 9, "pad": ""# + String(repeating: "x", count: 5000) + #""}"#).utf8).write(to: target)
        let link = dir.appending(path: "settings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let file = ConfigFile(url: link, defaults: Settings(), maxBytes: 4096)
        guard case .failure(let error) = file.reload() else {
            Issue.record("expected the symlinked file to be refused"); return
        }
        #expect(error.message.contains("too large"))
        #expect(file.current == Settings())
    }

    @Test func oversizedSettingsAtLaunchUseDefaults() throws {
        let url = try configURL()
        try Data(count: 2 * 1024 * 1024).write(to: url)
        let store = SettingsStore(url: url)
        #expect(store.settings == Settings())
        #expect(store.lastError?.message.contains("too large") == true)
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

    /// The target's permissions survive a save through a symlink.
    @Test func saveThroughSymlinkKeepsTargetPermissions() throws {
        let target = try TempDir.make().appending(path: "real.json")
        try Data("{}".utf8).write(to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        let link = try TempDir.make().appending(path: "settings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let file = ConfigFile(url: link, defaults: Settings())
        try file.save(Settings(wordWrap: true))
        let fm = FileManager.default
        #expect(try fm.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect((try fm.attributesOfItem(atPath: target.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #expect(try JSONDecoder().decode(Settings.self, from: Data(contentsOf: target)).wordWrap)
    }

    /// A symlink whose target is missing is refused: the link stays a link, and nothing is created.
    @Test func saveThroughDanglingSymlinkIsRefused() throws {
        let missing = try TempDir.make().appending(path: "gone.json")
        let link = try TempDir.make().appending(path: "settings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: missing)
        let file = ConfigFile(url: link, defaults: Settings())
        #expect(throws: ConfigError.danglingSymlink(link)) { try file.save(Settings(wordWrap: true)) }
        let fm = FileManager.default
        #expect(try fm.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType == .typeSymbolicLink)
        #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == missing.path)
        #expect(!fm.fileExists(atPath: missing.path))
        #expect(file.current == Settings())
    }

    /// A symlink loop is refused and both links stay.
    @Test func saveThroughSymlinkLoopIsRefused() throws {
        let dir = try TempDir.make()
        let link = dir.appending(path: "settings.json")
        let other = dir.appending(path: "other.json")
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: link.path, withDestinationPath: other.path)
        try fm.createSymbolicLink(atPath: other.path, withDestinationPath: link.path)
        let file = ConfigFile(url: link, defaults: Settings())
        #expect(throws: ConfigError.symlinkLoop(link)) { try file.save(Settings(wordWrap: true)) }
        #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == other.path)
        #expect(try fm.destinationOfSymbolicLink(atPath: other.path) == link.path)
    }

    /// A read-only file, or a symlink's read-only target, is never replaced (as `FileIO.save`).
    @Test func saveToReadOnlyTargetIsRefused() throws {
        let fm = FileManager.default
        let plain = try TempDir.make().appending(path: "settings.json")
        try Data("{}".utf8).write(to: plain)
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: plain.path)
        #expect(throws: ConfigError.readOnly(plain)) { try ConfigFile(url: plain, defaults: Settings()).save(Settings()) }
        #expect(try Data(contentsOf: plain) == Data("{}".utf8))
        #expect((try fm.attributesOfItem(atPath: plain.path)[.posixPermissions] as? NSNumber)?.intValue == 0o444)

        let target = try TempDir.make().appending(path: "real.json")
        try Data("{}".utf8).write(to: target)
        try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: target.path)
        let link = try TempDir.make().appending(path: "settings.json")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: ConfigError.readOnly(target)) { try ConfigFile(url: link, defaults: Settings()).save(Settings()) }
        #expect(try Data(contentsOf: target) == Data("{}".utf8))
        #expect(try fm.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType == .typeSymbolicLink)
    }

    /// A file created where nothing was before gets 0644 (set explicitly, not left to the umask).
    @Test func newFileIsCreatedWith0644() throws {
        let url = try TempDir.make().appending(path: "sub/settings.json")
        try ConfigFile(url: url, defaults: Settings()).save(Settings(wordWrap: true))
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.type] as? FileAttributeType == .typeRegular)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o644)
    }

    /// The error's own message is what a user sees (not "TexyCore.ConfigError error 1").
    @Test func configErrorDescribesItself() {
        let url = URL(filePath: "/tmp/settings.json")
        for error in [ConfigError(message: "Unexpected end of file"), ConfigError(message: "x", line: 3),
                      ConfigError(message: "too big", isTooLarge: true), .danglingSymlink(url), .symlinkLoop(url),
                      .readOnly(url), .readOnlyFolder(url)] {
            #expect((error as Error).localizedDescription.hasPrefix(error.message))
        }
        #expect((ConfigError(message: "x", line: 3) as Error).localizedDescription == "x (line 3)")
        #expect(ConfigError.danglingSymlink(url).message.contains("doesn’t exist"))
        #expect(ConfigError.symlinkLoop(url).message.contains("loops"))
        #expect(ConfigError.readOnly(url).message == "settings.json is read-only, so it wasn’t written.")
    }

    /// Existing bytes that aren't a JSON object are never replaced by `{}` plus Texy's keys.
    @Test func mergeRefusesUnparsableExistingData() throws {
        let encoded = try JSONEncoder().encode(Settings())
        #expect(throws: (any Error).self) { try Settings.merge(encoded: encoded, into: Data(#"{"fontSize": 1"#.utf8)) }
        #expect(throws: (any Error).self) { try Settings.merge(encoded: encoded, into: Data("[1, 2]".utf8)) }
        // Missing or empty file: nothing to keep, so the write goes ahead.
        #expect(throws: Never.self) { try Settings.merge(encoded: encoded, into: nil) }
        #expect(throws: Never.self) { try Settings.merge(encoded: encoded, into: Data()) }
    }

    @Test func agentDefaults() {
        let a = AgentSettings()
        #expect(a.model == "claude-haiku-5-5")
        #expect(a.maxTokens == nil)
        #expect(a.systemPromptExtra == "")
    }

    @Test func rememberWindowFrameDefaultsTrueAndRoundTrips() throws {
        #expect(Settings().rememberWindowFrame)
        let old = try JSONDecoder().decode(Settings.self, from: Data("{\"fontSize\": 14}".utf8))
        #expect(old.rememberWindowFrame)
        var off = Settings()
        off.rememberWindowFrame = false
        let data = try JSONEncoder().encode(off)
        #expect(String(decoding: data, as: UTF8.self).contains("\"rememberWindowFrame\":false"))
        #expect(try JSONDecoder().decode(Settings.self, from: data).rememberWindowFrame == false)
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
