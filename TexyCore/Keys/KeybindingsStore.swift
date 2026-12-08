import Foundation

/// `keybindings.json` and the keymap resolved from it (spec §7.5). The app reloads it from the file
/// watcher (`reloadIfChanged`) and the Settings window writes it (`save(desired:)`, `resetAll()`).
/// Writes are the minimal `Keymap.diff`, so they reload with no issues, and a map in which one
/// combination would trigger two commands is refused. Not thread-safe: use it from one thread.
public final class KeybindingsStore {
    public let url: URL
    private let catalog: [CommandSpec]
    private let file: ConfigFile<[KeyBindingEntry]>
    private var stamp: FileStamp?
    private var loaded = false

    /// The resolved keymap; defaults until the first `reloadIfChanged`.
    public private(set) var keymap: Keymap

    /// The last syntax or read error of the file (the keymap is then the last good one).
    public var lastError: ConfigError? { file.lastError }

    public init(url: URL, catalog: [CommandSpec]) {
        self.url = url
        self.catalog = catalog
        file = ConfigFile(url: url, defaults: [])
        keymap = Keymap.resolve(catalog: catalog, user: [])
    }

    /// Reads the file if it changed since the last read or write (always the first time). Returns
    /// true when the file was read (the keymap or its issues may have changed).
    @discardableResult
    public func reloadIfChanged() -> Bool {
        let current = FileIO.stamp(of: url)
        guard !loaded || current != stamp else { return false }
        loaded = true
        stamp = current
        file.reload()
        keymap = Keymap.resolve(catalog: catalog, user: file.current)
        return true
    }

    /// Writes the minimal file for `desired` (commands missing from it keep their defaults).
    /// Throws, writing nothing, when a combination is on two commands or the file has a syntax error.
    public func save(desired: [CommandID: [KeyCombo]]) throws {
        if let error = file.lastError { throw ShortcutEditError.fileHasErrors(error) }
        let duplicates = ShortcutEdit.duplicates(in: desired)
        guard duplicates.isEmpty else {
            throw ShortcutEditError.duplicates(duplicates.keys.sorted { $0.description < $1.description })
        }
        let entries = Keymap.diff(catalog: catalog, desired: desired)
        guard Self.verify(entries, desired: desired, catalog: catalog) else { throw ShortcutEditError.roundTrip }
        try write(entries)
    }

    /// True when `entries` load back as exactly `desired` (commands it leaves out at their
    /// defaults) with no issues: the check every write passes.
    public static func verify(_ entries: [KeyBindingEntry], desired: [CommandID: [KeyCombo]],
                              catalog: [CommandSpec]) -> Bool {
        let resolved = Keymap.resolve(catalog: catalog, user: entries)
        guard resolved.issues.isEmpty else { return false }
        return catalog.allSatisfy { resolved.shortcuts[$0.id] ?? [] == desired[$0.id] ?? $0.defaultKeys }
    }

    /// Every command back to its default keys: the file becomes `[]` (even if it had a syntax error).
    public func resetAll() throws {
        try write([])
    }

    private func write(_ entries: [KeyBindingEntry]) throws {
        let written = try file.save(entries)
        loaded = true
        stamp = file.stamp(ifHolding: written)
        keymap = Keymap.resolve(catalog: catalog, user: entries)
    }
}
