import AppKit
import TexyCore

/// Line commands. The text work is done by `LineCommands` (TexyCore) on the touched lines only; each
/// command is applied as one replacement through `shouldChangeText`/`didChangeText`, so it is one
/// undo step, keeps the find bar and the line index in sync, and never copies the document.
extension EditorTextView {
    func duplicateLine() {
        apply(LineCommands.duplicate(in: text, selection: selectedRange(), lineBreak: lineBreak), name: "Duplicate Line")
    }

    func deleteLine() {
        apply(LineCommands.delete(in: text, selection: selectedRange()), name: "Delete Line")
    }

    func moveLine(up: Bool) {
        let edit = up ? LineCommands.moveUp(in: text, selection: selectedRange())
                      : LineCommands.moveDown(in: text, selection: selectedRange())
        apply(edit, name: up ? "Move Line Up" : "Move Line Down")
    }

    func indent() {
        apply(LineCommands.indent(in: text, selection: selectedRange(), unit: indentUnit), name: "Indent")
    }

    func outdent() {
        apply(LineCommands.outdent(in: text, selection: selectedRange(), tabSize: tabSize), name: "Outdent")
    }

    /// The storage's backing string: no copy.
    private var text: NSString { textStorage?.mutableString ?? NSString() }

    private func apply(_ edit: LineEdit?, name: String) {
        guard isEditable, let edit, let storage = textStorage else {
            NSSound.beep()
            return
        }
        // Not merged into a typing run before or after it.
        breakUndoCoalescing()
        guard shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        storage.replaceCharacters(in: edit.range, with: edit.replacement)
        didChangeText()
        undoManager?.setActionName(name)
        breakUndoCoalescing()
        setSelectedRange(edit.selection)
        scrollRangeToVisible(edit.selection)
    }
}
