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
    /// Callers must not prune buffers unless the result is `.none`, `.loaded` or `.corrupt`
    /// (and even then only when they have decided no session means no buffers are needed).
    public func loadSession() -> SessionLoadResult {
        guard FileManager.default.fileExists(atPath: sessionURL.path) else { return .none }
        let data: Data
        do { data = try Data(contentsOf: sessionURL) } catch { return .unreadable }
        if let snap = try? JSONDecoder().decode(SessionSnapshot.self, from: data) { return .loaded(snap) }
        return .corrupt(renamedTo: setAsideCorruptSession())
    }

    private func setAsideCorruptSession() -> URL? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: Date())
        var dest = root.appending(path: "session.corrupt-\(stamp).json")
        var n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = root.appending(path: "session.corrupt-\(stamp)-\(n).json")
            n += 1
        }
        do { try FileManager.default.moveItem(at: sessionURL, to: dest) } catch { return nil }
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

    /// Removes only `<uuid>.txt` files not in `keeping`; other files are never touched.
    public func pruneBuffers(keeping: Set<UUID>) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: buffersDir.path) else { return }
        for name in names where name.hasSuffix(".txt") {
            guard let id = UUID(uuidString: String(name.dropLast(4))), !keeping.contains(id) else { continue }
            try? FileManager.default.removeItem(at: buffersDir.appending(path: name))
        }
    }
}
