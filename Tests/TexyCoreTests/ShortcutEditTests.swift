import Testing
import Foundation
@testable import TexyCore

@Suite struct ShortcutEditTests {
    func combo(_ s: String) -> KeyCombo { KeyCombo(s)! }
    var defaults: [CommandID: [KeyCombo]] {
        Dictionary(uniqueKeysWithValues: CommandCatalog.all.map { ($0.id, $0.defaultKeys) })
    }

    // MARK: Conflicts

    @Test func freeComboHasNoConflict() {
        #expect(ShortcutEdit.conflicts(assigning: [combo("cmd+shift+y")], to: .lineDuplicate, in: defaults).isEmpty)
    }

    @Test func comboOfAnotherCommandConflicts() {
        let conflicts = ShortcutEdit.conflicts(assigning: [combo("cmd+k")], to: .lineDuplicate, in: defaults)
        #expect(conflicts == [ShortcutConflict(combo: combo("cmd+k"), command: .agentOpen)])
    }

    @Test func ownComboIsNotAConflict() {
        #expect(ShortcutEdit.conflicts(assigning: [combo("cmd+t")], to: .fileNew, in: defaults).isEmpty)
    }

    @Test func conflictMessageNamesTheOtherCommand() {
        let conflict = ShortcutConflict(combo: combo("cmd+k"), command: .agentOpen)
        #expect(conflict.message(catalog: CommandCatalog.all) == "⌘K is used by Ask Agent…")
    }

    // MARK: Assign

    @Test func assignWithoutConflictReplacesAllOfTheCommandsCombos() {
        guard case let .applied(map) = ShortcutEdit.assign([combo("cmd+shift+y")], to: .fileNew, in: defaults,
                                                            reassign: false) else {
            Issue.record("expected applied"); return
        }
        #expect(map[.fileNew] == [combo("cmd+shift+y")])
        #expect(map[.agentOpen] == [combo("cmd+k")])
    }

    @Test func assignWithConflictIsRefusedUnlessReassigning() {
        let outcome = ShortcutEdit.assign([combo("cmd+k")], to: .lineDuplicate, in: defaults, reassign: false)
        #expect(outcome == .conflict([ShortcutConflict(combo: combo("cmd+k"), command: .agentOpen)]))
    }

    @Test func reassignTakesTheComboFromTheOtherCommand() {
        guard case let .applied(map) = ShortcutEdit.assign([combo("cmd+t")], to: .lineDuplicate, in: defaults,
                                                            reassign: true) else {
            Issue.record("expected applied"); return
        }
        #expect(map[.lineDuplicate] == [combo("cmd+t")])
        #expect(map[.fileNew] == [combo("cmd+n")])   // keeps its other combo
        #expect(ShortcutEdit.duplicates(in: map).isEmpty)
    }

    @Test func reassignCanLeaveTheOtherCommandUnbound() {
        guard case let .applied(map) = ShortcutEdit.assign([combo("cmd+k")], to: .lineDuplicate, in: defaults,
                                                            reassign: true) else {
            Issue.record("expected applied"); return
        }
        #expect(map[.agentOpen] == [])
    }

    @Test func clearingUnbindsTheCommand() {
        guard case let .applied(map) = ShortcutEdit.assign([], to: .agentOpen, in: defaults, reassign: false) else {
            Issue.record("expected applied"); return
        }
        #expect(map[.agentOpen] == [])
        // The file written for it reloads to the same map, with no issues.
        let file = Keymap.diff(catalog: CommandCatalog.all, desired: map)
        let back = Keymap.resolve(catalog: CommandCatalog.all, user: file)
        #expect(back.shortcuts == map)
        #expect(back.issues.isEmpty)
    }

    /// Reset to default goes through the same check: the default may now belong to another command.
    @Test func resetToDefaultCanConflict() {
        var map = defaults
        map[.agentOpen] = [combo("cmd+alt+j")]
        map[.lineDelete] = [combo("cmd+k")]
        let spec = CommandCatalog.all.first { $0.id == .agentOpen }!
        let outcome = ShortcutEdit.assign(spec.defaultKeys, to: .agentOpen, in: map, reassign: false)
        #expect(outcome == .conflict([ShortcutConflict(combo: combo("cmd+k"), command: .lineDelete)]))
    }

    @Test func everyReassignedMapRoundTripsThroughTheFile() {
        // Assign each default combo of every command to line.duplicate, one at a time, with reassign.
        for spec in CommandCatalog.all where spec.id != .lineDuplicate {
            for c in spec.defaultKeys {
                guard case let .applied(map) = ShortcutEdit.assign([c], to: .lineDuplicate, in: defaults,
                                                                    reassign: true) else {
                    Issue.record("expected applied for \(c)"); continue
                }
                #expect(ShortcutEdit.duplicates(in: map).isEmpty)
                let back = Keymap.resolve(catalog: CommandCatalog.all,
                                          user: Keymap.diff(catalog: CommandCatalog.all, desired: map))
                #expect(back.shortcuts == map, "\(c)")
                #expect(back.issues.isEmpty, "\(c)")
            }
        }
    }

    // MARK: Validation

    @Test func duplicatesAreFound() {
        var map = defaults
        map[.lineDuplicate] = [combo("cmd+k")]
        #expect(ShortcutEdit.duplicates(in: map) == [combo("cmd+k"): [.agentOpen, .lineDuplicate]])
        #expect(ShortcutEdit.duplicates(in: defaults).isEmpty)
    }

    @Test func printableKeysNeedCommandOrControl() {
        #expect(ShortcutEdit.isAcceptable(combo("cmd+k")))
        #expect(ShortcutEdit.isAcceptable(combo("ctrl+k")))
        #expect(!ShortcutEdit.isAcceptable(combo("k")))
        #expect(!ShortcutEdit.isAcceptable(combo("shift+k")))
        #expect(!ShortcutEdit.isAcceptable(combo("alt+k")))   // types a character (˚)
        #expect(ShortcutEdit.isAcceptable(combo("f5")))
        #expect(ShortcutEdit.isAcceptable(combo("alt+up")))
        #expect(!ShortcutEdit.isAcceptable(combo("alt+space")))        // types a non-breaking space
        #expect(!ShortcutEdit.isAcceptable(combo("alt+shift+space")))
        #expect(ShortcutEdit.isAcceptable(combo("ctrl+space")))
        #expect(!ShortcutEdit.isAcceptable(combo("up")))
        #expect(!ShortcutEdit.isAcceptable(combo("enter")))
        #expect(!ShortcutEdit.isAcceptable(combo("shift+tab")))
    }

    // MARK: Key events

    @Test func eventLettersAreLowercased() {
        #expect(KeyCombo.fromKeyEvent(keyCode: 2, characters: "D", modifiers: [.cmd, .shift]) == combo("cmd+shift+d"))
        #expect(KeyCombo.fromKeyEvent(keyCode: 40, characters: "k", modifiers: [.cmd]) == combo("cmd+k"))
    }

    @Test func eventShiftedSymbolsMapBackToTheirKey() {
        #expect(KeyCombo.fromKeyEvent(keyCode: 30, characters: "}", modifiers: [.cmd, .shift]) == combo("cmd+shift+]"))
        #expect(KeyCombo.fromKeyEvent(keyCode: 24, characters: "+", modifiers: [.cmd, .shift]) == combo("cmd+shift+="))
        #expect(KeyCombo.fromKeyEvent(keyCode: 24, characters: "=", modifiers: [.cmd]) == combo("cmd+="))
    }

    @Test func eventSpecialKeysUseTheirNames() {
        #expect(KeyCombo.fromKeyEvent(keyCode: 126, characters: "\u{F700}", modifiers: [.cmd, .ctrl]) == combo("cmd+ctrl+up"))
        #expect(KeyCombo.fromKeyEvent(keyCode: 36, characters: "\r", modifiers: [.cmd]) == combo("cmd+enter"))
        #expect(KeyCombo.fromKeyEvent(keyCode: 96, characters: "\u{F708}", modifiers: []) == combo("f5"))
        #expect(KeyCombo.fromKeyEvent(keyCode: 49, characters: " ", modifiers: [.ctrl]) == combo("ctrl+space"))
        #expect(KeyCombo.fromKeyEvent(keyCode: 51, characters: "\u{7f}", modifiers: [.cmd]) == combo("cmd+backspace"))
    }

    @Test func eventWithNoUsableCharacterIsNil() {
        #expect(KeyCombo.fromKeyEvent(keyCode: 0, characters: nil, modifiers: [.cmd]) == nil)
        #expect(KeyCombo.fromKeyEvent(keyCode: 0, characters: "", modifiers: [.cmd]) == nil)
    }

    // MARK: Key mask

    @Test func keyMaskShowsOnlyTheLastFour() {
        let masked = KeyMask.mask("sk-ant-api03-abcdefghijklmnopWXYZ")
        #expect(masked == "sk-ant-…••••WXYZ")
        #expect(!masked.contains("abcdefgh"))
        #expect(KeyMask.mask("short") == "••••")
        #expect(KeyMask.mask("abcdefghijklmnop") == "••••mnop")
    }
}

@Suite struct KeybindingsStoreTests {
    func combo(_ s: String) -> KeyCombo { KeyCombo(s)! }

    private func store() throws -> KeybindingsStore {
        KeybindingsStore(url: try TempDir.make().appending(path: "keybindings.json"), catalog: CommandCatalog.all)
    }

    @Test func missingFileResolvesToDefaults() throws {
        let s = try store()
        #expect(s.reloadIfChanged() == true)
        #expect(s.keymap.shortcuts[.agentOpen] == [combo("cmd+k")])
        #expect(s.reloadIfChanged() == false)   // nothing changed on disk
    }

    @Test func saveWritesTheMinimalFileAndUpdatesTheKeymap() throws {
        let s = try store()
        s.reloadIfChanged()
        var desired = s.keymap.shortcuts
        desired[.lineDuplicate] = [combo("cmd+shift+y")]
        try s.save(desired: desired)
        #expect(s.keymap.shortcuts[.lineDuplicate] == [combo("cmd+shift+y")])
        let written = try JSONDecoder().decode([KeyBindingEntry].self, from: Data(contentsOf: s.url))
        #expect(written == [KeyBindingEntry(keys: "cmd+shift+y", command: "line.duplicate")])
        // The watcher's reload after our own write changes nothing.
        #expect(s.reloadIfChanged() == false)
    }

    /// A dotfiles-style keybindings.json that is a symlink: a save writes through to the target and
    /// the link stays a link.
    @Test func saveWritesThroughASymlink() throws {
        let target = try TempDir.make().appending(path: "real-keybindings.json")
        try Data("[]".utf8).write(to: target)
        let link = try TempDir.make().appending(path: "keybindings.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let s = KeybindingsStore(url: link, catalog: CommandCatalog.all)
        s.reloadIfChanged()
        var desired = s.keymap.shortcuts
        desired[.lineDuplicate] = [combo("cmd+shift+y")]
        try s.save(desired: desired)
        let type = try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType
        #expect(type == .typeSymbolicLink)
        let written = try JSONDecoder().decode([KeyBindingEntry].self, from: Data(contentsOf: target))
        #expect(written == [KeyBindingEntry(keys: "cmd+shift+y", command: "line.duplicate")])
        #expect(s.reloadIfChanged() == false)
    }

    @Test func saveRefusesAMapWithOneComboOnTwoCommands() throws {
        let s = try store()
        s.reloadIfChanged()
        var desired = s.keymap.shortcuts
        desired[.lineDuplicate] = [combo("cmd+k")]
        #expect(throws: ShortcutEditError.self) { try s.save(desired: desired) }
        #expect(!FileManager.default.fileExists(atPath: s.url.path))
        #expect(s.keymap.shortcuts[.lineDuplicate] == [combo("cmd+shift+d")])
    }

    @Test func resetAllWritesAnEmptyList() throws {
        let s = try store()
        try Data(#"[{"keys":"cmd+shift+y","command":"line.duplicate"}]"#.utf8).write(to: s.url)
        s.reloadIfChanged()
        try s.resetAll()
        #expect(try JSONDecoder().decode([KeyBindingEntry].self, from: Data(contentsOf: s.url)) == [])
        #expect(s.keymap.shortcuts[.lineDuplicate] == [combo("cmd+shift+d")])
    }

    @Test func externalEditIsPickedUpWithItsIssues() throws {
        let s = try store()
        s.reloadIfChanged()
        try Data(#"[{"keys":"cmd+shift+y","command":"nope"}]"#.utf8).write(to: s.url)
        #expect(s.reloadIfChanged() == true)
        #expect(s.keymap.issues.count == 1)
    }

    @Test func savingIsRefusedWhileTheFileHasASyntaxError() throws {
        let s = try store()
        try Data(#"[{"keys": "#.utf8).write(to: s.url)
        s.reloadIfChanged()
        #expect(s.lastError != nil)
        #expect(throws: ShortcutEditError.self) { try s.save(desired: s.keymap.shortcuts) }
        #expect(try String(contentsOf: s.url, encoding: .utf8) == #"[{"keys": "#)
    }

    /// From a non-default file: reassign, reset the displaced command (reassigning back), clear.
    /// After every step the written file reloads to exactly the desired map, with no issues.
    @Test func multiStepEditsRoundTripCleanly() throws {
        let s = try store()
        try Data(#"[{"keys":"cmd+shift+y","command":"line.duplicate"},{"keys":"cmd+t","command":null}]"#.utf8).write(to: s.url)
        s.reloadIfChanged()
        #expect(s.keymap.issues.isEmpty)

        func step(_ id: CommandID, _ combos: [KeyCombo]) throws {
            guard case let .applied(map) = ShortcutEdit.assign(combos, to: id, in: s.keymap.shortcuts, reassign: true) else {
                Issue.record("expected applied"); return
            }
            try s.save(desired: map)
            let fresh = KeybindingsStore(url: s.url, catalog: CommandCatalog.all)
            fresh.reloadIfChanged()
            #expect(fresh.keymap.shortcuts == map)
            #expect(fresh.keymap.issues.isEmpty)
        }
        try step(.lineDuplicate, [combo("cmd+k")])                       // takes ⌘K from Ask Agent
        let agentDefaults = CommandCatalog.all.first { $0.id == .agentOpen }!.defaultKeys
        try step(.agentOpen, agentDefaults)                              // reset, taking ⌘K back
        #expect(s.keymap.shortcuts[.lineDuplicate] == [])
        try step(.fileNew, [])                                           // clear
        try step(.lineDuplicate, [combo("cmd+t")])
    }

    /// The write check itself: entries that don't reload to the desired map are refused.
    @Test func entriesThatDontRoundTripAreRefused() {
        var desired = Dictionary(uniqueKeysWithValues: CommandCatalog.all.map { ($0.id, $0.defaultKeys) })
        desired[.lineDuplicate] = [combo("cmd+shift+y")]
        let good = Keymap.diff(catalog: CommandCatalog.all, desired: desired)
        #expect(KeybindingsStore.verify(good, desired: desired, catalog: CommandCatalog.all))
        #expect(!KeybindingsStore.verify([], desired: desired, catalog: CommandCatalog.all))
        let withIssue = good + [KeyBindingEntry(keys: "cmd+shift+y", command: "nope")]
        #expect(!KeybindingsStore.verify(withIssue, desired: desired, catalog: CommandCatalog.all))
    }

    @Test func oversizedKeybindingsFileIsExplained() {
        let tooLarge = ConfigError(message: "The file is too large (over 1 MB), so it wasn’t read.", isTooLarge: true)
        let text = ShortcutEditError.fileHasErrors(tooLarge).errorDescription ?? ""
        #expect(text.contains("keybindings.json is too large"))
        #expect(!text.contains("has an error"))
        let broken = ShortcutEditError.fileHasErrors(ConfigError(message: "x", line: 3)).errorDescription ?? ""
        #expect(broken.contains("has an error on line 3"))
    }
}
