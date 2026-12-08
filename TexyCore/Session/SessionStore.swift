import Foundation

public protocol BufferWriting: Sendable {
    func writeBuffer(id: UUID, text: String) throws
    func deleteBuffer(id: UUID)
}

/// Persists the tab session (`session.json`) and per-tab unsaved buffers (`<uuid>.txt`).
public final class SessionStore: BufferWriting, Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    public static var defaultRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        return base.appending(path: "Texy", directoryHint: .isDirectory)
            .appending(path: "Session", directoryHint: .isDirectory)
    }

    private var sessionURL: URL { root.appending(path: "session.json") }

    private func bufferURL(_ id: UUID) -> URL { root.appending(path: "\(id.uuidString).txt") }

    private func ensureRoot() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    // MARK: Session

    /// Returns nil when missing or corrupt. A corrupt file is renamed aside, never deleted.
    public func loadSession() -> SessionSnapshot? {
        guard let data = try? Data(contentsOf: sessionURL) else { return nil }
        if let snap = try? JSONDecoder().decode(SessionSnapshot.self, from: data) { return snap }
        setAsideCorruptSession()
        return nil
    }

    private func setAsideCorruptSession() {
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
        try? FileManager.default.moveItem(at: sessionURL, to: dest)
    }

    public func saveSession(_ snapshot: SessionSnapshot) throws {
        try ensureRoot()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try enc.encode(snapshot).write(to: sessionURL, options: .atomic)
    }

    // MARK: Buffers

    public func writeBuffer(id: UUID, text: String) throws {
        try ensureRoot()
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
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        for name in names where name.hasSuffix(".txt") {
            guard let id = UUID(uuidString: String(name.dropLast(4))), !keeping.contains(id) else { continue }
            try? FileManager.default.removeItem(at: root.appending(path: name))
        }
    }
}
