import Testing
import Foundation
@testable import TexyCore

@Suite struct KeymapTests {
    func combo(_ s: String) -> KeyCombo { KeyCombo(s)! }
    func entry(_ keys: String, _ command: String?) -> KeyBindingEntry { KeyBindingEntry(keys: keys, command: command) }

    @Test func defaultsResolveCleanly() {
        let km = Keymap.resolve(catalog: CommandCatalog.all, user: [])
        #expect(km.issues.isEmpty)
        #expect(km.command(for: combo("cmd+k")) == .agentOpen)
        #expect(km.command(for: combo("cmd+t")) == .fileNew)
        #expect(km.primaryShortcut(for: .fileNew) == combo("cmd+n"))
        #expect(km.primaryShortcut(for: .appAbout) == nil)
    }

    @Test func multiCursorDefaults() {
        let km = Keymap.resolve(catalog: CommandCatalog.all, user: [])
        #expect(km.command(for: combo("cmd+d")) == .cursorAddNextMatch)
        #expect(km.command(for: combo("cmd+alt+up")) == .cursorAddAbove)
        #expect(km.command(for: combo("cmd+alt+down")) == .cursorAddBelow)
        #expect(km.command(for: combo("cmd+shift+l")) == .cursorSplitLines)
        #expect(km.command(for: combo("ctrl+cmd+g")) == .cursorSelectAllMatches)
        #expect(km.command(for: combo("ctrl+shift+up")) == .cursorAddAbove)
        #expect(km.command(for: combo("ctrl+shift+down")) == .cursorAddBelow)
    }

    @Test func noDuplicateDefaultKeys() {
        var owners: [KeyCombo: [CommandID]] = [:]
        for spec in CommandCatalog.all {
            for key in spec.defaultKeys { owners[key, default: []].append(spec.id) }
        }
        let duplicates = owners.filter { $0.value.count > 1 }
        #expect(duplicates.isEmpty, "\(duplicates)")
    }

    @Test func userBindingReplacesDefault() {
        let km = Keymap.resolve(catalog: CommandCatalog.all, user: [entry("cmd+shift+y", "line.duplicate")])
        #expect(km.shortcuts[.lineDuplicate] == [combo("cmd+shift+y")])
        #expect(km.command(for: combo("cmd+shift+d")) == nil)
        #expect(km.command(for: combo("cmd+shift+y")) == .lineDuplicate)
        #expect(km.issues.isEmpty)
    }

    @Test func multipleEntriesForOneCommandAccumulate() {
        let km = Keymap.resolve(catalog: CommandCatalog.all, user: [
            entry("cmd+shift+y", "line.duplicate"), entry("cmd+alt+l", "line.duplicate")])
        #expect(km.shortcuts[.lineDuplicate] == [combo("cmd+shift+y"), combo("cmd+alt+l")])
    }

    @Test func nullUnbinds() {
        let km = Keymap.resolve(catalog: CommandCatalog.all, user: [entry("cmd+k", nil)])
        #expect(km.command(for: combo("cmd+k")) == nil)
        #expect(km.shortcuts[.agentOpen] == [])
        #expect(km.issues.isEmpty)
    }

    @Test func conflictUserWins() {
        let km = Keymap.resolve(catalog: CommandCatalog.all, user: [entry("cmd+k", "line.delete")])
        #expect(km.command(for: combo("cmd+k")) == .lineDelete)
        #expect(km.shortcuts[.agentOpen] == [])
        #expect(km.issues.count == 1)
        #expect(km.issues.first?.message == "⌘K was bound to Ask Agent…, now Delete Line")
        // line.delete lost its own default since the user bound it explicitly.
        #expect(km.shortcuts[.lineDelete] == [combo("cmd+k")])
    }

    @Test func rebindingAwayFromDefaultIsNotAConflict() {
        let km = Keymap.resolve(catalog: CommandCatalog.all, user: [
            entry("cmd+alt+j", "agent.open"), entry("cmd+k", "line.delete")])
        #expect(km.issues.isEmpty)
        #expect(km.command(for: combo("cmd+k")) == .lineDelete)
    }

    @Test func unknownCommandIsIssue() {
        let km = Keymap.resolve(catalog: CommandCatalog.all, user: [entry("cmd+shift+y", "nope.nothing")])
        #expect(km.issues.count == 1)
        #expect(km.command(for: combo("cmd+shift+y")) == nil)
        #expect(km.command(for: combo("cmd+shift+d")) == .lineDuplicate)
    }

    @Test func unparseableKeysIsIssue() {
        let km = Keymap.resolve(catalog: CommandCatalog.all, user: [entry("hyper+x", "line.duplicate"), entry("cmd+", nil)])
        #expect(km.issues.count == 2)
        #expect(km.shortcuts[.lineDuplicate] == [combo("cmd+shift+d")])
    }

    @Test func entryCodableUsesExplicitNull() throws {
        let data = try JSONEncoder().encode([entry("cmd+k", nil)])
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"command\":null"))
        let back = try JSONDecoder().decode([KeyBindingEntry].self, from: data)
        #expect(back == [entry("cmd+k", nil)])
        let absent = try JSONDecoder().decode([KeyBindingEntry].self, from: Data(#"[{"keys":"cmd+k"}]"#.utf8))
        #expect(absent == [entry("cmd+k", nil)])
    }

    @Test func diffOfDefaultsIsEmpty() {
        let defaults = Dictionary(uniqueKeysWithValues: CommandCatalog.all.map { ($0.id, $0.defaultKeys) })
        #expect(Keymap.diff(catalog: CommandCatalog.all, desired: defaults).isEmpty)
        #expect(Keymap.diff(catalog: CommandCatalog.all, desired: [:]).isEmpty)
    }

    func defaultsMap() -> [CommandID: [KeyCombo]] {
        Dictionary(uniqueKeysWithValues: CommandCatalog.all.map { ($0.id, $0.defaultKeys) })
    }

    func assertRoundTrip(_ desired: [CommandID: [KeyCombo]], sourceLocation: SourceLocation = #_sourceLocation) {
        var full = defaultsMap()
        for (k, v) in desired { full[k] = v }
        let entries = Keymap.diff(catalog: CommandCatalog.all, desired: desired)
        let km = Keymap.resolve(catalog: CommandCatalog.all, user: entries)
        #expect(km.shortcuts == full, sourceLocation: sourceLocation)
        #expect(km.issues.isEmpty, "\(km.issues)", sourceLocation: sourceLocation)
        // Nulls come first.
        let firstBind = entries.firstIndex { $0.command != nil } ?? entries.count
        #expect(entries[firstBind...].allSatisfy { $0.command != nil }, sourceLocation: sourceLocation)
    }

    @Test func diffRoundTrips() {
        var desired = defaultsMap()
        desired[.lineDuplicate] = [combo("cmd+shift+y")]
        desired[.agentOpen] = [combo("cmd+alt+j"), combo("cmd+shift+j")]
        desired[.lineDelete] = []
        desired[.viewToggleLineNumbers] = [combo("cmd+shift+k")]
        assertRoundTrip(desired)
    }

    @Test func diffEmptiedCommandHandsDefaultToAnother() {
        assertRoundTrip([.lineDelete: [], .viewToggleLineNumbers: [combo("cmd+shift+k")]])
    }

    @Test func diffSwapsDefaults() {
        assertRoundTrip([.fileSave: [combo("cmd+o")], .fileOpen: [combo("cmd+s")]])
    }

    @Test func diffOwnerRebindsWhileDefaultGoesElsewhere() {
        assertRoundTrip([.lineDelete: [combo("cmd+alt+d")], .viewToggleLineNumbers: [combo("cmd+shift+k")]])
    }

    @Test func diffOrdersNullsBeforeBinds() {
        var desired = defaultsMap()
        desired[.fileSave] = [combo("cmd+o")]
        desired[.fileOpen] = [combo("cmd+s")]
        let entries = Keymap.diff(catalog: CommandCatalog.all, desired: desired)
        #expect(entries == [entry("cmd+o", nil), entry("cmd+s", nil),
                            entry("cmd+s", "file.open"), entry("cmd+o", "file.save")])
    }

    @Test func nullThenBindOfSameComboHasNoIssue() {
        let km = Keymap.resolve(catalog: CommandCatalog.all, user: [entry("cmd+k", nil), entry("cmd+k", "line.delete")])
        #expect(km.issues.isEmpty)
        #expect(km.command(for: combo("cmd+k")) == .lineDelete)
    }

    @Test func diffEmitsNullForRemovedUnreassignedDefault() {
        var desired = Dictionary(uniqueKeysWithValues: CommandCatalog.all.map { ($0.id, $0.defaultKeys) })
        desired[.lineDelete] = []
        let entries = Keymap.diff(catalog: CommandCatalog.all, desired: desired)
        #expect(entries == [entry("cmd+shift+k", nil)])
    }

    @Test func diffIsMinimalAndSorted() {
        var desired = Dictionary(uniqueKeysWithValues: CommandCatalog.all.map { ($0.id, $0.defaultKeys) })
        desired[.lineDuplicate] = [combo("cmd+shift+y")]
        desired[.agentOpen] = [combo("cmd+alt+j")]
        let entries = Keymap.diff(catalog: CommandCatalog.all, desired: desired)
        #expect(entries == [entry("cmd+alt+j", "agent.open"), entry("cmd+shift+y", "line.duplicate")])
    }
}
