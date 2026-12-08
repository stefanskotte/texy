import Foundation

/// Dirty state from an undo manager: a change count that top-level undo groups raise and undo lowers,
/// compared with the count at the last save or load, plus an external mark (e.g. a reload from disk
/// that could not be undone). After a save, undoing past the saved point and then editing makes the
/// saved state unreachable, so the document stays dirty until the next save.
@MainActor
public final class DirtyTracker {
    public private(set) var changeCount = 0
    private var savedCount: Int? = 0
    private var marked = false
    private let undoManager: UndoManager
    private var observers: [NSObjectProtocol] = []

    /// Called with the new `isDirty` when it changes.
    public var onChange: ((Bool) -> Void)?

    public var isDirty: Bool { marked || savedCount != changeCount }

    public init(undoManager: UndoManager) {
        self.undoManager = undoManager
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ body: @escaping @MainActor (DirtyTracker) -> Void) {
            observers.append(center.addObserver(forName: name, object: undoManager, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let before = self.isDirty
                    body(self)
                    if self.isDirty != before { self.onChange?(self.isDirty) }
                }
            })
        }
        observe(.NSUndoManagerDidCloseUndoGroup) { tracker in
            // Nested groups close too; count only the outermost one. Undo and redo close the groups
            // they record for the opposite stack; those are counted by the undo/redo notifications.
            let undo = tracker.undoManager
            guard undo.groupingLevel == 0, !undo.isUndoing, !undo.isRedoing else { return }
            if let saved = tracker.savedCount, tracker.changeCount < saved { tracker.savedCount = nil }
            tracker.changeCount += 1
        }
        observe(.NSUndoManagerDidUndoChange) { $0.changeCount -= 1 }
        observe(.NSUndoManagerDidRedoChange) { $0.changeCount += 1 }
    }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    public func markSaved() {
        let before = isDirty
        savedCount = changeCount
        marked = false
        if isDirty != before { onChange?(isDirty) }
    }

    public func markDirty() {
        let before = isDirty
        marked = true
        if isDirty != before { onChange?(isDirty) }
    }
}
