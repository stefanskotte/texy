import Testing
import Foundation
@testable import TexyCore

@MainActor
struct DirtyTrackerTests {
    private final class Box { var value = 0 }

    /// Sets the value and registers the inverse, so undo registers a redo (like NSTextView does).
    private static func set(_ box: Box, _ value: Int, _ undo: UndoManager) {
        let old = box.value
        box.value = value
        undo.registerUndo(withTarget: box) { set($0, old, undo) }
    }

    /// One top-level undo group that changes `box`, like one user edit.
    private func edit(_ undo: UndoManager, _ box: Box) {
        undo.beginUndoGrouping()
        Self.set(box, box.value + 1, undo)
        undo.endUndoGrouping()
    }

    private func make() -> (UndoManager, DirtyTracker, Box) {
        let undo = UndoManager()
        undo.groupsByEvent = false
        return (undo, DirtyTracker(undoManager: undo), Box())
    }

    @Test func cleanUntilEdited() {
        let (undo, tracker, box) = make()
        #expect(!tracker.isDirty)
        edit(undo, box)
        #expect(tracker.isDirty)
    }

    @Test func undoBackToSavedPointIsClean() {
        let (undo, tracker, box) = make()
        edit(undo, box)
        tracker.markSaved()
        #expect(!tracker.isDirty)
        edit(undo, box)
        #expect(tracker.isDirty)
        undo.undo()
        #expect(!tracker.isDirty)
        undo.undo()
        #expect(tracker.isDirty)
        undo.redo()
        #expect(!tracker.isDirty)
    }

    @Test func nestedGroupsCountOnce() {
        let (undo, tracker, box) = make()
        undo.beginUndoGrouping()
        edit(undo, box)
        edit(undo, box)
        undo.endUndoGrouping()
        tracker.markSaved()
        edit(undo, box)
        undo.undo()
        #expect(!tracker.isDirty)
    }

    @Test func savedPointLostAfterUndoThenNewEdit() {
        let (undo, tracker, box) = make()
        edit(undo, box)
        tracker.markSaved()
        undo.undo()
        #expect(tracker.isDirty)
        edit(undo, box)   // the redo stack (holding the saved state) is gone
        #expect(tracker.isDirty)
        undo.undo()
        #expect(tracker.isDirty)
    }

    @Test func externalMarkStaysUntilSaved() {
        let (_, tracker, _) = make()
        tracker.markDirty()
        #expect(tracker.isDirty)
        tracker.markSaved()
        #expect(!tracker.isDirty)
    }

    @Test func reportsChanges() {
        let (undo, tracker, box) = make()
        var changes: [Bool] = []
        tracker.onChange = { changes.append($0) }
        edit(undo, box)
        edit(undo, box)
        undo.undo()
        undo.undo()
        #expect(changes == [true, false])
    }
}
