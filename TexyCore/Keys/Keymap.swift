import Foundation

/// One line of `keybindings.json`. `command == nil` (JSON `null`) unbinds `keys` from whatever has it.
public struct KeyBindingEntry: Codable, Equatable, Sendable {
    public var keys: String
    public var command: String?

    public init(keys: String, command: String?) {
        self.keys = keys
        self.command = command
    }

    private enum CodingKeys: String, CodingKey { case keys, command }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(keys, forKey: .keys)
        try c.encode(command, forKey: .command)   // explicit null
    }
}

public struct KeymapIssue: Equatable, Sendable {
    public let message: String
    public init(message: String) { self.message = message }
}

public struct Keymap: Sendable {
    public let shortcuts: [CommandID: [KeyCombo]]
    public let issues: [KeymapIssue]
    private let byCombo: [KeyCombo: CommandID]

    init(shortcuts: [CommandID: [KeyCombo]], issues: [KeymapIssue]) {
        self.shortcuts = shortcuts
        self.issues = issues
        var map: [KeyCombo: CommandID] = [:]
        for (id, combos) in shortcuts { for c in combos { map[c] = id } }
        self.byCombo = map
    }

    public func command(for combo: KeyCombo) -> CommandID? { byCombo[combo] }
    public func primaryShortcut(for id: CommandID) -> KeyCombo? { shortcuts[id]?.first }

    public static func resolve(catalog: [CommandSpec], user: [KeyBindingEntry]) -> Keymap {
        var shortcuts: [CommandID: [KeyCombo]] = [:]
        var titles: [CommandID: String] = [:]
        for spec in catalog {
            shortcuts[spec.id] = spec.defaultKeys
            titles[spec.id] = spec.title
        }
        var issues: [KeymapIssue] = []

        enum Action { case bind(KeyCombo, CommandID), unbind(KeyCombo) }
        var actions: [Action] = []
        for entry in user {
            guard let combo = KeyCombo(entry.keys) else {
                issues.append(KeymapIssue(message: "Invalid key combination \"\(entry.keys)\""))
                continue
            }
            if let name = entry.command {
                let id = CommandID(rawValue: name)
                guard titles[id] != nil else {
                    issues.append(KeymapIssue(message: "Unknown command \"\(name)\" for \(combo.displayString)"))
                    continue
                }
                actions.append(.bind(combo, id))
            } else {
                actions.append(.unbind(combo))
            }
        }

        // A command the user binds loses all its default keys.
        for case .bind(_, let id) in actions { shortcuts[id] = [] }

        for action in actions {
            switch action {
            case .unbind(let combo):
                for id in shortcuts.keys { shortcuts[id]?.removeAll { $0 == combo } }
            case .bind(let combo, let id):
                for other in catalog.map(\.id) where other != id {
                    if shortcuts[other]?.contains(combo) == true {
                        shortcuts[other]?.removeAll { $0 == combo }
                        issues.append(KeymapIssue(message:
                            "\(combo.displayString) was bound to \(titles[other] ?? other.rawValue), now \(titles[id] ?? id.rawValue)"))
                    }
                }
                if shortcuts[id]?.contains(combo) != true { shortcuts[id, default: []].append(combo) }
            }
        }
        return Keymap(shortcuts: shortcuts, issues: issues)
    }

    /// Minimal user file that resolves to `desired` with no issues. Commands missing from `desired` keep their
    /// defaults. Output order: `null` entries (sorted by combo), then binds (sorted by command id).
    public static func diff(catalog: [CommandSpec], desired: [CommandID: [KeyCombo]]) -> [KeyBindingEntry] {
        var effective: [CommandID: [KeyCombo]] = [:]
        for spec in catalog { effective[spec.id] = desired[spec.id] ?? spec.defaultKeys }

        var nullCombos = Set<String>()
        for spec in catalog where effective[spec.id] != spec.defaultKeys {
            for combo in spec.defaultKeys where effective[spec.id]?.contains(combo) != true {
                let takenElsewhere = catalog.contains { $0.id != spec.id && effective[$0.id]?.contains(combo) == true }
                // An emptied command has no bind entry to replace its defaults, so it needs explicit nulls.
                if takenElsewhere || effective[spec.id]?.isEmpty == true { nullCombos.insert(combo.description) }
            }
        }
        var entries = nullCombos.sorted().map { KeyBindingEntry(keys: $0, command: nil) }
        for spec in catalog.sorted(by: { $0.id.rawValue < $1.id.rawValue }) {
            guard let want = effective[spec.id], want != spec.defaultKeys, !want.isEmpty else { continue }
            for combo in want { entries.append(KeyBindingEntry(keys: combo.description, command: spec.id.rawValue)) }
        }
        return entries
    }
}
