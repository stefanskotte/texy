import Foundation

/// A combination the user wants for one command that another command already uses.
public struct ShortcutConflict: Equatable, Sendable {
    public let combo: KeyCombo
    /// The command that has it now.
    public let command: CommandID

    public init(combo: KeyCombo, command: CommandID) {
        self.combo = combo
        self.command = command
    }

    /// "⌘K is used by Ask Agent…"
    public func message(catalog: [CommandSpec]) -> String {
        let title = catalog.first { $0.id == command }?.title ?? command.rawValue
        return "\(combo.displayString) is used by \(title)"
    }
}

public enum ShortcutEditError: Error, Equatable, LocalizedError {
    /// The map has combinations that would trigger more than one command.
    case duplicates([KeyCombo])
    /// keybindings.json has a syntax error; it is not overwritten.
    case fileHasErrors(ConfigError)
    /// The file for this map wouldn't load back as the same map (a bug guard; nothing is written).
    case roundTrip

    public var errorDescription: String? {
        switch self {
        case let .duplicates(combos):
            return "\(combos.map(\.displayString).joined(separator: ", ")) would trigger more than one command."
        case let .fileHasErrors(error) where error.isTooLarge:
            return "keybindings.json is too large, so it wasn’t read. Make the file smaller, or use Reset All."
        case let .fileHasErrors(error):
            return "keybindings.json has an error" + (error.line.map { " on line \($0)" } ?? "")
                + ". Fix it, or use Reset All."
        case .roundTrip:
            return "These shortcuts couldn’t be saved: keybindings.json wouldn’t load back the same. Nothing was changed."
        }
    }
}

/// Editing a keymap from the Settings window (spec §7.5b): the recorder, Reset and Reset All all go
/// through `assign`, which never produces a map where one combination triggers two commands.
public enum ShortcutEdit {
    public enum Outcome: Equatable, Sendable {
        case applied([CommandID: [KeyCombo]])
        /// Nothing changed: other commands use these combinations. Ask, then `assign(…, reassign: true)`.
        case conflict([ShortcutConflict])
    }

    /// Commands other than `id` that use any of `combos`, in `combos` order.
    public static func conflicts(assigning combos: [KeyCombo], to id: CommandID,
                                 in shortcuts: [CommandID: [KeyCombo]]) -> [ShortcutConflict] {
        var result: [ShortcutConflict] = []
        for combo in combos {
            let owners = shortcuts.filter { $0.key != id && $0.value.contains(combo) }.map(\.key)
            for owner in owners.sorted(by: { $0.rawValue < $1.rawValue }) {
                result.append(ShortcutConflict(combo: combo, command: owner))
            }
        }
        return result
    }

    /// `id` gets exactly `combos` (an empty list unbinds it). With conflicts, nothing changes unless
    /// `reassign` is true; then the combinations are taken from the other commands, which keep the rest.
    public static func assign(_ combos: [KeyCombo], to id: CommandID, in shortcuts: [CommandID: [KeyCombo]],
                              reassign: Bool) -> Outcome {
        let found = conflicts(assigning: combos, to: id, in: shortcuts)
        if !found.isEmpty, !reassign { return .conflict(found) }
        var map = shortcuts
        for conflict in found { map[conflict.command]?.removeAll { $0 == conflict.combo } }
        var unique: [KeyCombo] = []
        for combo in combos where !unique.contains(combo) { unique.append(combo) }
        map[id] = unique
        return .applied(map)
    }

    /// Combinations bound to more than one command, with those commands sorted by id.
    public static func duplicates(in shortcuts: [CommandID: [KeyCombo]]) -> [KeyCombo: [CommandID]] {
        var owners: [KeyCombo: [CommandID]] = [:]
        for (id, combos) in shortcuts {
            for combo in Set(combos) { owners[combo, default: []].append(id) }
        }
        return owners.filter { $0.value.count > 1 }.mapValues { $0.sorted { $0.rawValue < $1.rawValue } }
    }

    /// A shortcut must not steal typing: a character key or Space needs ⌘ or ⌃ (⌥ and ⇧ alone type
    /// characters), and navigation or editing keys need a modifier other than ⇧. Function keys are fine alone.
    public static func isAcceptable(_ combo: KeyCombo) -> Bool {
        let key = combo.key
        if key.count > 1, key.hasPrefix("f"), Int(key.dropFirst()) != nil { return true }
        if combo.modifiers.contains(.cmd) || combo.modifiers.contains(.ctrl) { return true }
        // ⌥Space types a non-breaking space; "plus" is a character.
        let isNamed = KeyCombo.namedKeys.contains(key) && key != "plus" && key != "space"
        return isNamed && combo.modifiers.contains(.alt)
    }
}

extension KeyCombo {
    /// The combination a key-down event stands for. `characters` is the event's
    /// `charactersIgnoringModifiers` (which still has Shift applied); special keys are found by
    /// `keyCode`. Shifted symbols map back to their key on the US layout (`}` → `]` with Shift), the
    /// same table `menuKeyEquivalent` uses the other way. Nil when the event has no usable key.
    public static func fromKeyEvent(keyCode: UInt16, characters: String?, modifiers: Modifiers) -> KeyCombo? {
        if let name = specialKeyNames[keyCode] { return KeyCombo(modifiers: modifiers, key: name) }
        guard let characters, characters.count == 1 else { return nil }
        var key = characters.lowercased()
        if modifiers.contains(.shift), let base = usUnshifted[key] { key = base }
        if key == "+" { key = "plus" }
        guard let base = KeyCombo(key) else { return nil }   // rejects control characters and the like
        return KeyCombo(modifiers: modifiers, key: base.key)
    }

    /// Virtual key codes (Carbon `kVK_*`) of keys that have a name in the text form.
    static let specialKeyNames: [UInt16: String] = [
        36: "enter", 76: "enter", 48: "tab", 49: "space", 51: "backspace", 53: "escape", 117: "delete",
        115: "home", 119: "end", 116: "pageup", 121: "pagedown",
        123: "left", 124: "right", 125: "down", 126: "up",
        122: "f1", 120: "f2", 99: "f3", 118: "f4", 96: "f5", 97: "f6", 98: "f7", 100: "f8", 101: "f9",
        109: "f10", 103: "f11", 111: "f12", 105: "f13", 107: "f14", 113: "f15", 106: "f16", 64: "f17",
        79: "f18", 80: "f19", 90: "f20",
    ]

    static let usUnshifted: [String: String] = Dictionary(uniqueKeysWithValues: usShifted.map { ($0.value, $0.key) })
}

/// How the Settings window shows a stored API key: never more than its last four characters.
public enum KeyMask {
    public static func mask(_ key: String) -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 12 else { return "••••" }
        let prefix = trimmed.hasPrefix("sk-ant-") ? "sk-ant-…" : ""
        return prefix + "••••" + String(trimmed.suffix(4))
    }
}
