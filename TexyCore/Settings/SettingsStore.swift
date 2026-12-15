import Foundation

/// The one copy of the settings the app runs with (spec §7.5, §7.5b). Everything that reads settings
/// reads `settings` at use time; everything that changes them goes through `update` (Settings window,
/// View menu toggles) or `reloadIfChanged` (the file watcher), and every observer hears about each
/// change exactly once, with the old and new value.
///
/// - `settings.json` stays the source of truth: `update` writes it through `ConfigFile`, and the
///   watcher's reload of that write finds the same value and stays silent (no double apply, no fight
///   with the window that made the change).
/// - A file with a syntax error is never overwritten: the change still applies in memory and `update`
///   returns the problem, so the user's half-finished hand edit survives.
/// - View → Zoom In / Zoom Out is a session-only font size (`setSessionFontSize`), never written. A saved
///   font size change (window or file) ends it.
///
/// Not thread-safe: use it from one thread (the app's main thread).
public final class SettingsStore {
    public typealias Observer = (_ old: Settings, _ new: Settings) -> Void

    public let url: URL
    private let file: ConfigFile<Settings>
    private var stamp: FileStamp?
    private var observers: [(token: Int, observer: Observer)] = []
    private var nextToken = 0

    /// What `settings.json` holds (or would hold, when it couldn't be written).
    public private(set) var savedSettings: Settings
    /// View → Zoom In / Zoom Out for this session; nil = the saved size.
    public private(set) var sessionFontSize: Double?

    /// The settings in effect: the saved ones with the session font size.
    public var settings: Settings {
        var s = savedSettings
        if let sessionFontSize { s.fontSize = sessionFontSize }
        return s
    }

    /// The last syntax or read error of `settings.json`; nil when it was read cleanly (or is missing).
    public var lastError: ConfigError? { file.lastError }

    /// Reads `settings.json` now (a missing file means defaults).
    public init(url: URL) {
        self.url = url
        file = ConfigFile(url: url, defaults: Settings())
        stamp = FileIO.stamp(of: url)
        file.reload()
        savedSettings = file.current
    }

    /// `observer` is called after every change, on the thread that made it. Returns a token for `removeObserver`.
    @discardableResult
    public func observe(_ observer: @escaping Observer) -> Int {
        nextToken += 1
        observers.append((nextToken, observer))
        return nextToken
    }

    public func removeObserver(_ token: Int) {
        observers.removeAll { $0.token == token }
    }

    /// Changes the saved settings and writes `settings.json`. Returns nil when written, else why it
    /// wasn't (the change is in effect for this session either way).
    ///
    /// The file is re-read first if it changed on disk and the watcher hasn't delivered yet, so an
    /// external edit is merged, not overwritten (and a half-typed, broken file is left alone).
    @discardableResult
    public func update(_ change: (inout Settings) -> Void) -> String? {
        reloadIfChanged()
        var next = savedSettings
        change(&next)
        guard next != savedSettings else { return nil }
        let old = settings
        if next.fontSize != savedSettings.fontSize { sessionFontSize = nil }
        savedSettings = next
        let problem = write(next)
        notify(old)
        return problem
    }

    /// The session font size (nil = back to the saved size). Not written.
    public func setSessionFontSize(_ size: Double?) {
        let target = size == savedSettings.fontSize ? nil : size
        guard target != sessionFontSize else { return }
        let old = settings
        sessionFontSize = target
        notify(old)
    }

    /// Re-reads `settings.json` if it changed on disk since the last read or write. Returns true when
    /// the settings in effect changed (observers were told). A bad file keeps the last good value.
    @discardableResult
    public func reloadIfChanged() -> Bool {
        let current = FileIO.stamp(of: url)
        guard current != stamp else { return false }
        stamp = current
        guard case let .success(value) = file.reload(), value != savedSettings else { return false }
        let old = settings
        if value.fontSize != savedSettings.fontSize { sessionFontSize = nil }
        savedSettings = value
        notify(old)
        return settings != old
    }

    private func write(_ value: Settings) -> String? {
        if let error = file.lastError, error.isTooLarge {
            let limit = ByteCountFormatter.string(fromByteCount: Int64(file.maxBytes), countStyle: .file)
            return "settings.json is too large (over \(limit)), so it wasn’t read and the change wasn’t saved. "
                + "Make the file smaller to save changes."
        }
        if let error = file.lastError {
            return "settings.json has an error" + (error.line.map { " on line \($0)" } ?? "")
                + ", so the change wasn’t saved. Fix the file to save changes."
        }
        do {
            let url = self.url
            let written = try file.save(value) { encoded in
                // Only a missing file counts as "nothing to keep"; any other read error refuses the write.
                let existing = FileManager.default.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
                return try Settings.merge(encoded: encoded, into: existing)
            }
            stamp = file.stamp(ifHolding: written)
            return nil
        } catch {
            return "Couldn’t save settings.json: \(error.localizedDescription)"
        }
    }

    private func notify(_ old: Settings) {
        let new = settings
        guard new != old else { return }
        for entry in observers { entry.observer(old, new) }
    }
}
