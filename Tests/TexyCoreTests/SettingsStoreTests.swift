import Testing
import Foundation
@testable import TexyCore

@Suite struct SettingsStoreTests {
    /// Records every notification the store sends.
    final class Spy {
        var changes: [(old: Settings, new: Settings)] = []
    }

    private func makeStore(_ text: String? = nil) throws -> (SettingsStore, Spy) {
        let url = try TempDir.make().appending(path: "settings.json")
        if let text { try Data(text.utf8).write(to: url) }
        let store = SettingsStore(url: url)
        let spy = Spy()
        store.observe { old, new in spy.changes.append((old, new)) }
        return (store, spy)
    }

    private func onDisk(_ store: SettingsStore) throws -> Settings {
        try JSONDecoder().decode(Settings.self, from: Data(contentsOf: store.url))
    }

    @Test func loadsTheFileAtInit() throws {
        let (store, spy) = try makeStore(#"{"fontSize": 17, "theme": "Paper"}"#)
        #expect(store.settings.fontSize == 17)
        #expect(store.settings.theme == "Paper")
        #expect(spy.changes.isEmpty)
    }

    @Test func missingFileMeansDefaults() throws {
        let (store, _) = try makeStore()
        #expect(store.settings == Settings())
        #expect(store.lastError == nil)
    }

    @Test func updateWritesTheFileAndNotifiesOnce() throws {
        let (store, spy) = try makeStore()
        let problem = store.update { $0.tabSize = 2 }
        #expect(problem == nil)
        #expect(store.settings.tabSize == 2)
        #expect(try onDisk(store).tabSize == 2)
        #expect(spy.changes.count == 1)
        #expect(spy.changes.first?.old.tabSize == 4)
        #expect(spy.changes.first?.new.tabSize == 2)
    }

    @Test func updateThatChangesNothingIsSilent() throws {
        let (store, spy) = try makeStore()
        #expect(store.update { $0.tabSize = 4 } == nil)
        #expect(spy.changes.isEmpty)
    }

    /// The watcher fires for Texy's own writes too: reloading them must not apply anything twice.
    @Test func reloadAfterOwnWriteIsSilent() throws {
        let (store, spy) = try makeStore()
        store.update { $0.wordWrap = true }
        #expect(store.reloadIfChanged() == false)
        #expect(spy.changes.count == 1)
    }

    @Test func externalEditNotifies() throws {
        let (store, spy) = try makeStore(#"{"fontSize": 13}"#)
        try Data(#"{"fontSize": 21, "wordWrap": true}"#.utf8).write(to: store.url)
        #expect(store.reloadIfChanged() == true)
        #expect(store.settings.fontSize == 21)
        #expect(store.settings.wordWrap)
        #expect(spy.changes.count == 1)
        // Nothing new on disk: nothing read, nothing sent.
        #expect(store.reloadIfChanged() == false)
        #expect(spy.changes.count == 1)
    }

    @Test func badFileKeepsTheLastGoodValue() throws {
        let (store, spy) = try makeStore(#"{"fontSize": 15}"#)
        try Data(#"{"fontSize": "#.utf8).write(to: store.url)
        store.reloadIfChanged()
        #expect(store.settings.fontSize == 15)
        #expect(store.lastError?.line == 1)
        #expect(spy.changes.isEmpty)
    }

    /// The user's half-edited file is never replaced: the change applies in memory and is reported.
    @Test func updateDoesNotOverwriteABrokenFile() throws {
        let (store, spy) = try makeStore(#"{"fontSize": 15}"#)
        try Data(#"{"fontSize": "#.utf8).write(to: store.url)
        store.reloadIfChanged()
        let problem = store.update { $0.wordWrap = true }
        #expect(problem != nil)
        #expect(store.settings.wordWrap)
        #expect(spy.changes.count == 1)
        #expect(try String(contentsOf: store.url, encoding: .utf8) == #"{"fontSize": "#)
    }

    /// The refusal names the real problem: the file is too large, not "has an error".
    @Test func updateExplainsAnOversizedFile() throws {
        let url = try TempDir.make().appending(path: "settings.json")
        let big = Data(count: ConfigFile<Settings>.defaultMaxBytes + 1)
        try big.write(to: url)
        let store = SettingsStore(url: url)
        let problem = store.update { $0.wordWrap = true }
        #expect(problem?.contains("too large") == true)
        #expect(problem?.contains("has an error") == false)
        #expect(store.settings.wordWrap)
        #expect(try Data(contentsOf: url) == big)   // never overwritten
    }

    @Test func fixingTheFileAppliesIt() throws {
        let (store, _) = try makeStore(#"{"fontSize": "#)
        #expect(store.lastError != nil)
        try Data(#"{"fontSize": 19}"#.utf8).write(to: store.url)
        #expect(store.reloadIfChanged())
        #expect(store.lastError == nil)
        #expect(store.settings.fontSize == 19)
    }

    // MARK: Session font size (View → Zoom In / Zoom Out / Actual Size)

    @Test func fontZoomIsForThisSessionOnly() throws {
        let (store, spy) = try makeStore(#"{"fontSize": 13}"#)
        store.setSessionFontSize(16)
        #expect(store.settings.fontSize == 16)
        #expect(store.savedSettings.fontSize == 13)
        #expect(try onDisk(store).fontSize == 13)
        #expect(spy.changes.count == 1)
        // Another change is written with the saved size, not the zoomed one.
        store.update { $0.tabSize = 8 }
        #expect(try onDisk(store).fontSize == 13)
        #expect(store.settings.fontSize == 16)
    }

    @Test func actualSizeReturnsToTheSavedSize() throws {
        let (store, spy) = try makeStore(#"{"fontSize": 13}"#)
        store.setSessionFontSize(16)
        store.setSessionFontSize(nil)
        #expect(store.settings.fontSize == 13)
        #expect(spy.changes.count == 2)
    }

    /// Choosing a size in Settings (or in the file) replaces the zoom.
    @Test func savedFontSizeChangeEndsTheZoom() throws {
        let (store, _) = try makeStore(#"{"fontSize": 13}"#)
        store.setSessionFontSize(16)
        store.update { $0.fontSize = 18 }
        #expect(store.settings.fontSize == 18)
        store.setSessionFontSize(20)
        try Data(#"{"fontSize": 11}"#.utf8).write(to: store.url)
        store.reloadIfChanged()
        #expect(store.settings.fontSize == 11)
    }

    @Test func zoomSurvivesUnrelatedFileChanges() throws {
        let (store, _) = try makeStore(#"{"fontSize": 13}"#)
        store.setSessionFontSize(16)
        try Data(#"{"fontSize": 13, "tabSize": 2}"#.utf8).write(to: store.url)
        store.reloadIfChanged()
        #expect(store.settings.fontSize == 16)
        #expect(store.settings.tabSize == 2)
    }

    @Test func updateEditsTheSavedValueNotTheZoomedOne() throws {
        let (store, _) = try makeStore(#"{"fontSize": 13}"#)
        store.setSessionFontSize(16)
        var seen: Double?
        store.update { seen = $0.fontSize; $0.wordWrap = true }
        #expect(seen == 13)
    }

    // MARK: Writes keep what Texy doesn't know, and never clobber an unread edit

    private func onDiskObject(_ store: SettingsStore) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: Data(contentsOf: store.url)) as! [String: Any]
    }

    @Test func unknownKeysSurviveAnUpdate() throws {
        let (store, _) = try makeStore(#"{"fontSize": 13, "futureKey": [1, 2], "agent": {"model": "claude-haiku-5-5", "futureAgent": true}}"#)
        #expect(store.update { $0.wordWrap = true } == nil)
        let object = try onDiskObject(store)
        #expect(object["futureKey"] as? [Int] == [1, 2])
        #expect((object["agent"] as? [String: Any])?["futureAgent"] as? Bool == true)
        #expect(object["wordWrap"] as? Bool == true)
        #expect(try onDisk(store).wordWrap)
    }

    /// A known key the new value leaves out (maxTokens nil = model maximum) is removed, not kept.
    @Test func clearedKnownAgentKeyIsRemoved() throws {
        let (store, _) = try makeStore(#"{"agent": {"maxTokens": 4000, "futureAgent": 1}}"#)
        store.update { $0.agent.maxTokens = nil }
        let agent = try onDiskObject(store)["agent"] as? [String: Any]
        #expect(agent?["maxTokens"] == nil)
        #expect(agent?["futureAgent"] as? Int == 1)
    }

    /// The watcher hasn't delivered yet (50 ms debounce): the UI change lands on top of the edit.
    @Test func updateMergesWithAnUnreadExternalEdit() throws {
        let (store, _) = try makeStore(#"{"fontSize": 13}"#)
        try Data(#"{"fontSize": 13, "tabSize": 2, "custom": "x"}"#.utf8).write(to: store.url)
        #expect(store.update { $0.wordWrap = true } == nil)
        let s = try onDisk(store)
        #expect(s.tabSize == 2)
        #expect(s.wordWrap)
        #expect(try onDiskObject(store)["custom"] as? String == "x")
        #expect(store.settings.tabSize == 2)
    }

    /// A half-typed file that the watcher hasn't read yet is never overwritten.
    @Test func updateNeverOverwritesAnUnreadBrokenFile() throws {
        let (store, _) = try makeStore(#"{"fontSize": 13}"#)
        try Data(#"{"fontSize": 1"#.utf8).write(to: store.url)
        #expect(store.update { $0.wordWrap = true } != nil)
        #expect(try String(contentsOf: store.url, encoding: .utf8) == #"{"fontSize": 1"#)
        #expect(store.settings.wordWrap)
    }

    /// A refused write reaches the user with its reason, not a generic Foundation message.
    @Test func refusedWriteNamesTheReason() throws {
        let support = try TempDir.make()
        let link = support.appending(path: "settings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: support.appending(path: "gone.json"))
        let store = SettingsStore(url: link)
        let problem = try #require(store.update { $0.wordWrap = true })
        #expect(problem.contains("settings.json is a symbolic link to a file that doesn’t exist"))
        #expect(!problem.contains("ConfigError"))
        #expect(!problem.contains("couldn’t be completed"))
        #expect(try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType
            == .typeSymbolicLink)
    }

    /// A dotfiles-style settings.json that is a symlink: an update writes through to the target and
    /// the link stays a link.
    @Test func updateWritesThroughASymlink() throws {
        let support = try TempDir.make()
        let target = try TempDir.make().appending(path: "real-settings.json")
        try Data(#"{"fontSize": 13}"#.utf8).write(to: target)
        let link = support.appending(path: "settings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let store = SettingsStore(url: link)
        #expect(store.update { $0.wordWrap = true } == nil)
        let type = try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType
        #expect(type == .typeSymbolicLink)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == target.path)
        let written = try JSONDecoder().decode(Settings.self, from: Data(contentsOf: target))
        #expect(written.wordWrap)
        #expect(store.reloadIfChanged() == false)
    }
}
