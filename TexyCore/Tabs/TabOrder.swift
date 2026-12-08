import Foundation

/// Order and activation of tabs, independent of what a tab holds.
public struct TabOrder<ID: Hashable> {
    public private(set) var ids: [ID] = []
    public private(set) var activeID: ID?

    public init() {}

    public var activeIndex: Int? { activeID.flatMap { ids.firstIndex(of: $0) } }

    /// Appends `id`. The first tab is always active.
    public mutating func add(_ id: ID, activate: Bool) {
        if !ids.contains(id) { ids.append(id) }
        if activate || activeID == nil { activeID = id }
    }

    public mutating func activate(_ id: ID) {
        if ids.contains(id) { activeID = id }
    }

    /// Removes `id`. If it was active, its right neighbour (else the left one) becomes active.
    public mutating func remove(_ id: ID) {
        guard let index = ids.firstIndex(of: id) else { return }
        ids.remove(at: index)
        guard activeID == id else { return }
        activeID = ids.isEmpty ? nil : ids[min(index, ids.count - 1)]
    }

    /// Moves the tab at `from` to `to` (clamped).
    public mutating func move(from: Int, to: Int) {
        guard ids.indices.contains(from) else { return }
        let id = ids.remove(at: from)
        ids.insert(id, at: min(max(to, 0), ids.count))
    }

    public mutating func next() { step(1) }
    public mutating func previous() { step(-1) }

    private mutating func step(_ delta: Int) {
        guard let index = activeIndex, !ids.isEmpty else { return }
        activeID = ids[(index + delta + ids.count) % ids.count]
    }

    /// Activates the tab at 0-based `index`. Index 8 (the ⌘9 slot) means the last tab; other indexes
    /// past the end do nothing.
    public mutating func goto(index: Int) {
        if index == 8, let last = ids.last {
            activeID = last
        } else if ids.indices.contains(index) {
            activeID = ids[index]
        }
    }
}

/// `Untitled`, `Untitled 2`, …: the lowest number not in use.
public enum UntitledName {
    public static let base = "Untitled"

    /// `base`: another family of names, e.g. "Recovered" (session recovery).
    public static func next(existing: [String], base: String = UntitledName.base) -> String {
        var used = Set<Int>()
        for name in existing {
            if name == base { used.insert(1) }
            else if name.hasPrefix(base + " "), let n = Int(name.dropFirst(base.count + 1)), n >= 2 { used.insert(n) }
        }
        var n = 1
        while used.contains(n) { n += 1 }
        return n == 1 ? base : "\(base) \(n)"
    }
}
