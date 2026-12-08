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
    /// `markSaved()` ran inside an open undo group: the save point is the count once it closes.
    private var savePending = false
    /// The change count of a save in flight, and whether that state is still reachable by undo/redo.
    private var snapshot: (count: Int, reachable: Bool, markedSince: Bool)?
    private let undoManager: UndoManager
    private var observers: [NSObjectProtocol] = []

    /// Called with the new `isDirty` when it changes.
    public var onChange: ((Bool) -> Void)?

    public var isDirty: Bool { marked || (!savePending && savedCount != changeCount) }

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
            if let snap = tracker.snapshot, tracker.changeCount < snap.count { tracker.snapshot?.reachable = false }
            tracker.changeCount += 1
            if tracker.savePending {
                tracker.savePending = false
                tracker.savedCount = tracker.changeCount
            }
        }
        observe(.NSUndoManagerDidUndoChange) { $0.changeCount -= 1 }
        observe(.NSUndoManagerDidRedoChange) { $0.changeCount += 1 }
    }

    isolated deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    /// Records the current text as saved. Inside an open undo group (e.g. AppKit's event group, which
    /// an explicit group at level 0 nests in), the save point is the count once that group closes:
    /// the change being made in it is part of the saved state.
    public func markSaved() {
        let before = isDirty
        savedCount = changeCount
        savePending = undoManager.groupingLevel > 0
        marked = false
        if isDirty != before { onChange?(isDirty) }
    }

    /// Call when a background save snapshots the text; pass the result to `markSaved(atChangeCount:)`
    /// when the write succeeded.
    public func snapshotForSave() -> Int {
        snapshot = (changeCount, true, false)
        return changeCount
    }

    /// A save of the text as it was at `count`: edits made since stay dirty, and undoing back to
    /// `count` is clean. If the user undid below `count` and edited while the save ran, that state is
    /// unreachable and the document stays dirty until the next save.
    public func markSaved(atChangeCount count: Int) {
        let before = isDirty
        let reachable = snapshot.map { $0.count != count || $0.reachable } ?? true
        let markedSince = snapshot?.markedSince ?? false   // e.g. an encoding change while saving
        snapshot = nil
        savePending = false
        savedCount = reachable ? count : nil
        marked = markedSince
        if isDirty != before { onChange?(isDirty) }
    }

    public func markDirty() {
        let before = isDirty
        marked = true
        snapshot?.markedSince = true
        if isDirty != before { onChange?(isDirty) }
    }
}
