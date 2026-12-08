import Foundation

/// Recent agent instructions, newest first, persisted as a JSON array. Best effort: a failed
/// save never throws into the editing path.
public final class AgentHistory {
    private let url: URL
    private let limit: Int
    public private(set) var items: [String]

    public init(url: URL, limit: Int = 50) {
        self.url = url
        self.limit = max(0, limit)
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            items = Array(decoded.prefix(self.limit))
        } else {
            items = []
        }
    }

    public func add(_ s: String) {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        items.removeAll { $0 == t }
        items.insert(t, at: 0)
        if items.count > limit { items.removeLast(items.count - limit) }
        save()
    }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(items).write(to: url, options: .atomic)
        } catch {
            // History is a convenience; losing a save must not disturb the user.
        }
    }
}
