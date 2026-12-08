import Foundation

public protocol BufferWriting: Sendable {
    func writeBuffer(id: UUID, text: String) throws
    func deleteBuffer(id: UUID)
}

public enum SessionLoadResult: Equatable, Sendable {
    case none
    case loaded(SessionSnapshot)
    case unreadable
    case corrupt(renamedTo: URL?)
}

/// Persists the tab session (`session.json`) and per-tab unsaved buffers (`buffers/<uuid>.txt`).
public final class SessionStore: BufferWriting, Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return base.appending(path: "Texy", directoryHint: .isDirectory)
    }

    private var buffersDir: URL { root.appending(path: "buffers", directoryHint: .isDirectory) }

    private var sessionURL: URL { root.appending(path: "session.json") }

    private func bufferURL(_ id: UUID) -> URL { buffersDir.appending(path: "\(id.uuidString).txt") }

    private func ensureRoot() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func ensureBuffersDir() throws {
        try FileManager.default.createDirectory(at: buffersDir, withIntermediateDirectories: true)
    }

    // MARK: Session

    /// `.none` only when `session.json` does not exist. An existing file that cannot be read is
    /// `.unreadable` (left untouched); a corrupt one is renamed aside and reported as `.corrupt`.
    /// Callers prune buffers only after `.loaded` (see `SessionPrune`).
    public func loadSession() -> SessionLoadResult {
        guard FileManager.default.fileExists(atPath: sessionURL.path) else { return .none }
        let data: Data
        do { data = try Data(contentsOf: sessionURL) } catch { return .unreadable }
        if let snap = try? JSONDecoder().decode(SessionSnapshot.self, from: data) { return .loaded(snap) }
        return .corrupt(renamedTo: setAsideSession(prefix: "corrupt"))
    }

    /// Moves `session.json` to `session.<prefix>-<date>.json` (e.g. an unreadable one, before a new
    /// session is written over it). Returns the new location, or nil if nothing was moved.
    public func setAsideSession(prefix: String) -> URL? {
        guard FileManager.default.fileExists(atPath: sessionURL.path) else { return nil }
        return moveAside(sessionURL, name: "session.\(prefix)", suffix: ".json")
    }

    /// Moves `src` to `<name>-<date><suffix>` (with a counter if taken) in the root folder.
    private func moveAside(_ src: URL, name: String, suffix: String) -> URL? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: Date())
        var dest = root.appending(path: "\(name)-\(stamp)\(suffix)")
        var n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = root.appending(path: "\(name)-\(stamp)-\(n)\(suffix)")
            n += 1
        }
        do { try FileManager.default.moveItem(at: src, to: dest) } catch { return nil }
        return dest
    }

    public func saveSession(_ snapshot: SessionSnapshot) throws {
        try ensureRoot()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(snapshot).write(to: sessionURL, options: .atomic)
    }

    // MARK: Buffers

    public func writeBuffer(id: UUID, text: String) throws {
        try ensureBuffersDir()
        try Data(text.utf8).write(to: bufferURL(id), options: .atomic)
    }

    public func readBuffer(id: UUID) -> String? {
        guard let data = try? Data(contentsOf: bufferURL(id)) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public func deleteBuffer(id: UUID) {
        try? FileManager.default.removeItem(at: bufferURL(id))
    }

    /// `buffers/` holds at least one `<uuid>.txt`.
    public func hasBufferFiles() -> Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: buffersDir.path)) ?? []
        return names.contains { $0.hasSuffix(".txt") && UUID(uuidString: String($0.dropLast(4))) != nil }
    }

    /// Moves the whole `buffers/` folder to `buffers.recovered-<date>` (buffers of a session that
    /// couldn't be restored, kept out of reach of `pruneBuffers`). Nil if there was nothing to move.
    public func setAsideBuffers() -> URL? {
        guard hasBufferFiles() else { return nil }
        return moveAside(buffersDir, name: "buffers.recovered", suffix: "")
    }

    /// Removes only `<uuid>.txt` files not in `keeping` and not newer than the session loaded at
    /// launch (`SessionPrune.mayPrune`); other files are never touched.
    public func pruneBuffers(keeping: Set<UUID>, sessionModifiedAtLaunch: Date) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: buffersDir.path) else { return }
        for name in names where name.hasSuffix(".txt") {
            guard let id = UUID(uuidString: String(name.dropLast(4))), !keeping.contains(id) else { continue }
            let url = buffersDir.appending(path: name)
            let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
            guard SessionPrune.mayPrune(bufferModified: modified, sessionModifiedAtLaunch: sessionModifiedAtLaunch)
            else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Every `<uuid>.txt` in `buffers/` with its modification date.
    public func bufferDates() -> [(id: UUID, modified: Date?)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: buffersDir.path)) ?? []
        return names.compactMap { name in
            guard name.hasSuffix(".txt"), let id = UUID(uuidString: String(name.dropLast(4))) else { return nil }
            let path = buffersDir.appending(path: name).path
            return (id, (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)
        }
    }

    // MARK: Restore marker (`RestoreMarker`)

    public static let restoreMarkerName = "restoring"

    private var restoreMarkerURL: URL { root.appending(path: Self.restoreMarkerName) }

    /// Written synchronously, just before the launch page gives way to a restored tab.
    public func markRestoreInProgress() throws {
        try ensureRoot()
        try Data().write(to: restoreMarkerURL)
    }

    public func clearRestoreMarker() {
        try? FileManager.default.removeItem(at: restoreMarkerURL)
    }

    /// One `stat`; cheap enough for before the first frame.
    public func restoreMarkerExists() -> Bool {
        FileManager.default.fileExists(atPath: restoreMarkerURL.path)
    }

    /// When `session.json` was last written, or nil if it doesn't exist.
    public func sessionModificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: sessionURL.path))?[.modificationDate] as? Date
    }
}
