import AppKit
import TexyCore

/// State that exists only in multi-cursor mode: created on entering it, dropped on leaving it.
@MainActor
final class MultiCursorSession {
    /// `NSTextStorage.didProcessEditingNotification`: edits made outside `applyMultiEdit` collapse.
    var observer: NSObjectProtocol?
    /// The undo step that typing (or deleting) is currently extending.
    var run: MultiUndoRun?
    /// The primary's text before marked text replaced it, restored by undo of the committed text.
    var markedOrigin: String?
    /// The native insertion point is hidden: the primary is in virtual space.
    var hidesNativeCaret = false
    /// Every insertion indicator hidden for it, restored on leaving even if no longer a subview then.
    let hiddenIndicators = NSHashTable<NSTextInsertionIndicator>.weakObjects()
}

/// One undo step of multi-cursor edits: a run of keystrokes at every caret undoes as one.
@MainActor
final class MultiUndoRun {
    enum Kind { case typing, deleting }

    struct Step {
        /// Ascending, in the coordinates before the step.
        var forward: [Replacement]
        /// Ascending, in the coordinates after the step.
        var inverse: [Replacement]
        /// The primary after the step.
        var primary: NSRange
    }

    let kind: Kind?
    let actionName: String
    weak var undoManager: UndoManager?
    var steps: [Step] = []

    init(kind: Kind?, actionName: String, undoManager: UndoManager) {
        self.kind = kind
        self.actionName = actionName
        self.undoManager = undoManager
    }

    /// Undoes (or redoes) the whole run on `storage` and registers the opposite. After it the editor
    /// is in single-cursor mode.
    func replay(undo: Bool, in storage: NSTextStorage) {
        let view = storage.layoutManagers.first?.firstTextView as? EditorTextView
        view?.setCarets(nil)
        if let view, view.hasMarkedText() {
            // Marked text left over in single-cursor mode: make it plain text before replacing under it.
            view.suppressesNativeUndo = true
            view.unmarkText()
            view.suppressesNativeUndo = false
        }
        let sets = undo ? steps.reversed().map(\.inverse) : steps.map(\.forward)
        for set in sets where !set.isEmpty {
            if let view {
                view.suppressesNativeUndo = true
                let allowed = view.shouldChangeText(inRanges: set.map { NSValue(range: $0.range) },
                                                    replacementStrings: set.map(\.string))
                view.suppressesNativeUndo = false
                // Refused (the editor is read-only; that holds for every set, so it is the first one
                // that is refused and nothing has changed yet): leave the text alone.
                guard allowed else { return NSSound.beep() }
            }
            EditorTextView.replace(set, in: storage, view: view)
            view?.didChangeText()
        }
        if let undoManager {
            undoManager.registerUndo(withTarget: storage) { [self] storage in
                MainActor.assumeIsolated { self.replay(undo: !undo, in: storage) }
            }
            undoManager.setActionName(actionName)
        }
        guard let view else { return }
        let selection: NSRange
        if undo, let first = steps.first?.inverse.first {
            selection = NSRange(location: first.range.location, length: (first.string as NSString).length)
        } else {
            selection = steps.last?.primary ?? view.selectedRange()
        }
        view.setSelectedRange(selection)
        view.scrollRangeToVisible(selection)
    }
}

/// Multi-cursor editing. Every hook in EditorTextView checks `carets != nil` first, so single-cursor
/// mode runs NSTextView's own paths untouched. In multi-cursor mode the text work is done by
/// `MultiCursor` (TexyCore) and applied by `applyMultiEdit`, the only path that edits text here.
extension EditorTextView {
    // MARK: Caret state

    /// Sets the carets; the native selection becomes the primary. One caret (or nil) is single-cursor
    /// mode, unless that caret is in virtual space (pad > 0): the native selection can't stand there.
    func setCarets(_ set: CaretSet?) {
        let native = set?.primaryCaret.range
        let wasPadded = primaryIsPadded
        if let set, Self.needsMultiMode(set) {
            if carets == nil { startMultiCursor() }
            carets = set
            setNeedsDisplay(visibleRect)
        } else if carets != nil {
            dropCarets()
        }
        if let native {
            applyingCarets = true
            setSelectedRange(native)
            applyingCarets = false
        }
        // The native insertion point hides while the primary is in virtual space (drawn by us there).
        // (`dropCarets` restores it when leaving multi-cursor mode.)
        if carets != nil, wasPadded != primaryIsPadded { updateInsertionPointStateAndRestartTimer(true) }
    }

    /// More than one caret, or one in virtual space.
    static func needsMultiMode(_ set: CaretSet) -> Bool {
        set.carets.count > 1 || set.primaryCaret.pad > 0
    }

    /// The primary caret stands in virtual space (multi-cursor mode only).
    var primaryIsPadded: Bool { (carets?.primaryCaret.pad ?? 0) > 0 }

    /// The native insertion point would stand at the primary's offset (its line's content end) in
    /// virtual space, so it hides there; `drawExtraCarets` draws the primary instead. Since macOS 14
    /// NSTextView draws it with an `NSTextInsertionIndicator` subview (which ignores
    /// `shouldDrawInsertionPoint`), made only once the window is key: so this runs after every
    /// insertion point update in multi-cursor mode (`updateInsertionPointStateAndRestartTimer`).
    func syncNativeCaret() {
        guard let session = multiCursor else { return }
        let hide = primaryIsPadded
        guard hide || session.hidesNativeCaret else { return }
        if hide {
            for case let indicator as NSTextInsertionIndicator in subviews {
                indicator.displayMode = .hidden
                session.hiddenIndicators.add(indicator)
            }
        } else {
            restoreNativeCaret(session)
        }
        session.hidesNativeCaret = hide
    }

    /// Shows every indicator hidden for virtual space, whether or not it is still a subview (AppKit may
    /// put it back later, and the editor may leave multi-cursor mode while not key or not in a window).
    private func restoreNativeCaret(_ session: MultiCursorSession) {
        for indicator in session.hiddenIndicators.allObjects { indicator.displayMode = .automatic }
        session.hiddenIndicators.removeAllObjects()
        session.hidesNativeCaret = false
    }

    /// Whether the native insertion point is hidden for virtual space (checks).
    var hidesNativeCaret: Bool { multiCursor?.hidesNativeCaret ?? false }

    /// Keeps only the primary, as the native selection (out of virtual space).
    func collapseCarets() {
        guard let carets else { return }
        setCarets(CaretSet([Caret(anchor: carets.primaryCaret.anchor, head: carets.primaryCaret.head)], primary: 0))
    }

    /// Leaves multi-cursor mode without touching the native selection (it is already the primary).
    func dropCarets() {
        guard carets != nil else { return }
        _ = commitMarkedText()
        let hidden = hidesNativeCaret
        if let session = multiCursor, hidden { restoreNativeCaret(session) }
        carets = nil
        if let observer = multiCursor?.observer { NotificationCenter.default.removeObserver(observer) }
        multiCursor = nil
        setNeedsDisplay(visibleRect)
        if hidden { updateInsertionPointStateAndRestartTimer(true) }
    }

    /// Marked text at the primary was put in without undo (its undo comes with the commit, in
    /// multi-cursor mode). Leaving the mode mid-composition, or a composition the input method ends
    /// without inserting (`unmarkText`), commits it as it stands, at the primary only, with an undo
    /// step back to the primary's text before marking, so undo history stays consistent. Not while
    /// the storage is mid-edit (the observer): no attribute changes there. False when nothing was done.
    private func commitMarkedText() -> Bool {
        guard hasMarkedText(), let origin = multiCursor?.markedOrigin, let storage = textStorage,
              storage.editedMask.isEmpty, !(undoManager?.isUndoing ?? false), !(undoManager?.isRedoing ?? false)
        else { return false }
        multiCursor?.markedOrigin = nil
        let marked = markedRange()
        let text = document.substring(with: marked)
        editingMarkedText = true
        suppressesNativeUndo = true
        unmarkText()
        inputContext?.discardMarkedText()
        suppressesNativeUndo = false
        editingMarkedText = false
        breakUndoCoalescing()
        let step = MultiUndoRun.Step(
            forward: [Replacement(range: NSRange(location: marked.location, length: (origin as NSString).length),
                                  string: text)],
            inverse: [Replacement(range: marked, string: origin)],
            primary: NSRange(location: NSMaxRange(marked), length: 0))
        _ = registerUndoRun(step, kind: nil, actionName: "Typing")
        return true
    }

    private func startMultiCursor() {
        let session = MultiCursorSession()
        session.observer = NotificationCenter.default.addObserver(
            forName: NSTextStorage.didProcessEditingNotification, object: textStorage, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.storageDidEdit() }
        }
        multiCursor = session
    }

    /// Marked text at the primary shifts the carets; any other edit not made by `applyMultiEdit`
    /// (undo, redo, find/replace, the agent, a reload) collapses. Runs inside `processEditing`: no layout.
    private func storageDidEdit() {
        guard let set = carets, !applyingMultiEdit, let storage = textStorage,
              storage.editedMask.contains(.editedCharacters) else { return }
        guard editingMarkedText else { return dropCarets() }
        let delta = storage.changeInLength
        let edited = storage.editedRange
        let shifted = set.shiftedForEdit(at: NSRange(location: edited.location, length: edited.length - delta),
                                         changeInLength: delta, in: storage.mutableString)
        carets = shifted
        setNeedsDisplay(visibleRect)
        if !Self.needsMultiMode(shifted) {
            // Merged into one: leave multi-cursor mode once the edit is done (not inside processEditing).
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let carets = self.carets, !Self.needsMultiMode(carets) else { return }
                    self.dropCarets()
                }
            }
        }
    }

    /// The storage's backing string: no copy.
    private var document: NSString { textStorage?.mutableString ?? NSString() }

    private var canEditMulti: Bool { isEditable && !blocksUndo }

    private var multiPasteboard: NSPasteboard { pasteboardOverride ?? .general }

    // MARK: Editing

    /// Replaces `changes` (ascending, in the current text's coordinates) from last to first in one
    /// storage edit. The line index is updated from the replacements themselves, so nothing rescans
    /// the text between the first and the last one; `view.applyingMultiEdit` also keeps the edit from
    /// collapsing carets or resetting the no-wrap width.
    static func replace(_ changes: [Replacement], in storage: NSTextStorage, view: EditorTextView?) {
        let lines = storage.delegate as? DocumentLines
        lines?.skipsStorageEdits = true
        view?.applyingMultiEdit = true
        storage.beginEditing()
        for r in changes.reversed() { storage.replaceCharacters(in: r.range, with: r.string) }
        storage.endEditing()
        view?.applyingMultiEdit = false
        lines?.skipsStorageEdits = false
        lines?.applyEdits(changes, in: storage.mutableString)
    }

    func applyMultiEdit(_ edit: MultiEdit, actionName: String) {
        applyMultiEdit(edit, actionName: actionName, run: nil)
    }

    /// Applies `edit` as one storage edit. Edits of the same `run` kind in a row extend one undo step
    /// (as single-cursor typing does); `restoring` gives the text undo puts back at a replacement
    /// starting at that location (committed marked text: the text before it was marked).
    private func applyMultiEdit(_ edit: MultiEdit, actionName: String, run kind: MultiUndoRun.Kind?,
                                restoring: (location: Int, string: String)? = nil) {
        guard canEditMulti, let storage = textStorage else {
            NSSound.beep()
            return
        }
        let changes = edit.replacements.filter { $0.range.length > 0 || !$0.string.isEmpty }
        guard !changes.isEmpty else { return setCarets(edit.carets) }
        // Undo maps the text after the edit back to the text before it (with `restoring` applied);
        // redo maps that back again, so both are built against those two texts.
        let doc = storage.mutableString
        var forward: [Replacement] = [], inverse: [Replacement] = []
        forward.reserveCapacity(changes.count)
        inverse.reserveCapacity(changes.count)
        var delta = 0, restoredDelta = 0
        for r in changes {
            let old = restoring?.location == r.range.location ? restoring!.string : doc.substring(with: r.range)
            let oldLength = (old as NSString).length, newLength = (r.string as NSString).length
            let location = r.range.location + delta
            inverse.append(Replacement(range: NSRange(location: location, length: newLength), string: old))
            forward.append(Replacement(range: NSRange(location: location - restoredDelta, length: oldLength),
                                       string: r.string))
            delta += newLength - r.range.length
            restoredDelta += newLength - oldLength
        }

        let undo = undoManager
        let current = multiCursor?.run
        let continuing = kind != nil && current?.kind == kind && current?.undoManager === undo && undo != nil
        if !continuing { breakUndoCoalescing() }

        suppressesNativeUndo = true
        let allowed = shouldChangeText(inRanges: changes.map { NSValue(range: $0.range) },
                                       replacementStrings: changes.map(\.string))
        suppressesNativeUndo = false
        guard allowed else { return }
        Self.replace(changes, in: storage, view: self)
        didChangeText()

        let step = MultiUndoRun.Step(forward: forward, inverse: inverse, primary: edit.carets.primaryCaret.range)
        if continuing, let current {
            current.steps.append(step)
        } else if let run = registerUndoRun(step, kind: kind, actionName: actionName), kind != nil {
            multiCursor?.run = run
        }
        setCarets(edit.carets)
        scrollRangeToVisible(NSRange(location: edit.carets.primaryCaret.head, length: 0))
    }

    /// Registers a new undo step holding `step`; nil when there is no undo manager.
    private func registerUndoRun(_ step: MultiUndoRun.Step, kind: MultiUndoRun.Kind?,
                                 actionName: String) -> MultiUndoRun? {
        guard let undo = undoManager, let storage = textStorage else { return nil }
        let run = MultiUndoRun(kind: kind, actionName: actionName, undoManager: undo)
        run.steps.append(step)
        undo.registerUndo(withTarget: storage) { storage in
            MainActor.assumeIsolated { run.replay(undo: true, in: storage) }
        }
        undo.setActionName(actionName)
        return run
    }

    override func breakUndoCoalescing() {
        super.breakUndoCoalescing()
        multiCursor?.run = nil
    }

    // MARK: Intercepts (multi-cursor mode only)

    override func insertText(_ string: Any, replacementRange: NSRange) {
        // While our own commit paths unmark (`editingMarkedText`), NSTextView may re-insert the marked
        // text as it stands: that goes straight to it, with its undo suppressed.
        guard let set = carets, !editingMarkedText else {
            return super.insertText(string, replacementRange: replacementRange)
        }
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        guard canEditMulti else { return NSSound.beep() }
        if hasMarkedText() {
            // Committed marked text: the marked range at the primary is replaced, the others get the text.
            let marked = markedRange()
            var list = set.carets
            list[set.primary] = Caret(anchor: marked.location, head: NSMaxRange(marked))
            guard let withMarked = CaretSet(list, primary: set.primary) else {
                collapseCarets()
                return super.insertText(string, replacementRange: replacementRange)
            }
            let origin = multiCursor?.markedOrigin ?? ""
            multiCursor?.markedOrigin = nil
            editingMarkedText = true
            suppressesNativeUndo = true
            unmarkText()
            suppressesNativeUndo = false
            editingMarkedText = false
            applyMultiEdit(MultiCursor.insert(text, at: withMarked, in: document), actionName: "Typing",
                           run: .typing, restoring: (marked.location, origin))
            return
        }
        if replacementRange.location != NSNotFound {
            // An input method replacing text it chose (e.g. the accent menu): single-cursor.
            collapseCarets()
            return super.insertText(string, replacementRange: replacementRange)
        }
        applyMultiEdit(MultiCursor.insert(text, at: set, in: document), actionName: "Typing", run: .typing)
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        guard let set = carets else {
            return super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        }
        guard canEditMulti else { return NSSound.beep() }
        let (wasEditing, wasSuppressing) = (editingMarkedText, suppressesNativeUndo)
        if !wasEditing, !hasMarkedText(), replacementRange.location != NSNotFound {
            // Reconversion: the input method marks text it chose, as insertText's replacement does. (Not
            // mid-composition: some input methods pass a replacement range with every update.)
            collapseCarets()
            return super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        }
        if !wasEditing, !hasMarkedText(), set.primaryCaret.pad > 0,
           let padded = MultiCursor.applyingPads(set, in: document) {
            // Composing (a dead key) at a primary in virtual space: pad every padded line first, as
            // typing would, with its own undo; then mark at the primary's new place.
            applyMultiEdit(padded, actionName: "Typing", run: .typing)
            // Refused (nothing changed): mark nothing rather than at the wrong place.
            guard carets?.primaryCaret.pad ?? 0 == 0 else { return NSSound.beep() }
            // One caret left: single-cursor mode now, so NSTextView marks it.
            return setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        }
        let wasMarked = hasMarkedText()
        let location = wasMarked ? markedRange().location : set.primaryCaret.range.location
        if !wasMarked { multiCursor?.markedOrigin = document.substring(with: set.primaryCaret.range) }
        // Marked text goes in at the primary only; the observer shifts the other carets. No undo is
        // recorded for it: the committed text's undo restores the text from before it was marked.
        // `unmarkText` calls this too, so the flags are restored rather than cleared.
        editingMarkedText = true
        suppressesNativeUndo = true
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        (editingMarkedText, suppressesNativeUndo) = (wasEditing, wasSuppressing)
        // Composition cancelled (the marked text set to ""): the primary's text before marking is gone
        // with no undo of its own. Record one, so older steps still apply to the text they expect.
        if !wasEditing, !hasMarkedText(), let origin = multiCursor?.markedOrigin {
            multiCursor?.markedOrigin = nil
            guard !origin.isEmpty else { return }
            breakUndoCoalescing()
            let length = (origin as NSString).length
            let step = MultiUndoRun.Step(
                forward: [Replacement(range: NSRange(location: location, length: length), string: "")],
                inverse: [Replacement(range: NSRange(location: location, length: 0), string: origin)],
                primary: NSRange(location: location, length: 0))
            _ = registerUndoRun(step, kind: nil, actionName: "Typing")
        }
    }

    /// An input method ending the composition without inserting it: commit the marked text as it
    /// stands, with its undo step (multi-cursor mode only; `insertText` and the commit paths unmark
    /// with `editingMarkedText` set and go straight to NSTextView).
    override func unmarkText() {
        guard carets != nil else { return super.unmarkText() }
        if editingMarkedText || !commitMarkedText() { super.unmarkText() }
    }

    override func doCommand(by selector: Selector) {
        guard let set = carets else { return super.doCommand(by: selector) }
        if let (motion, extend) = Self.motion(for: selector) {
            multiCursor?.run = nil
            let moved = MultiCursor.move(set, motion, extend: extend, in: document)
            setCarets(moved)
            scrollRangeToVisible(NSRange(location: moved.primaryCaret.head, length: 0))
            return
        }
        switch selector {
        case #selector(deleteBackward(_:)):
            guard canEditMulti else { return NSSound.beep() }
            if let edit = MultiCursor.deleteBackward(at: set, in: document) {
                applyMultiEdit(edit, actionName: "Typing", run: .deleting)
            }
        case #selector(deleteForward(_:)):
            guard canEditMulti else { return NSSound.beep() }
            if let edit = MultiCursor.deleteForward(at: set, in: document) {
                applyMultiEdit(edit, actionName: "Typing", run: .deleting)
            }
        case #selector(deleteBackwardByDecomposingPreviousCharacter(_:)):
            doCommand(by: #selector(deleteBackward(_:)))
        case #selector(deleteWordBackward(_:)):
            deleteToMotion(.wordLeft, in: set)
        case #selector(deleteWordForward(_:)):
            deleteToMotion(.wordRight, in: set)
        case #selector(deleteToBeginningOfLine(_:)), #selector(deleteToBeginningOfParagraph(_:)):
            deleteToMotion(.lineStart, in: set)
        case #selector(deleteToEndOfLine(_:)), #selector(deleteToEndOfParagraph(_:)):
            deleteToMotion(.lineEnd, in: set)
        case #selector(scrollPageUp(_:)), #selector(scrollPageDown(_:)), #selector(scrollLineUp(_:)),
             #selector(scrollLineDown(_:)), #selector(scrollToBeginningOfDocument(_:)),
             #selector(scrollToEndOfDocument(_:)), #selector(centerSelectionInVisibleArea(_:)):
            // Scrolling only: NSTextView leaves the selection alone, so the carets stay.
            super.doCommand(by: selector)
        case #selector(insertNewline(_:)):
            applyMultiEdit(MultiCursor.insert(lineBreak, at: set, in: document), actionName: "Typing", run: .typing)
        case #selector(insertTab(_:)):
            applyMultiEdit(MultiCursor.insert(indentUnit, at: set, in: document), actionName: "Typing", run: .typing)
        case #selector(cancelOperation(_:)):
            collapseCarets()
        default:
            collapseCarets()
            super.doCommand(by: selector)
        }
    }

    /// ⌥⌫, ⌥⌦, ⌘⌫ and ⌃K at every caret.
    private func deleteToMotion(_ motion: CaretMotion, in set: CaretSet) {
        guard canEditMulti else { return NSSound.beep() }
        if let edit = MultiCursor.deleteTo(motion, at: set, in: document) {
            applyMultiEdit(edit, actionName: "Typing", run: .deleting)
        }
    }

    private static func motion(for selector: Selector) -> (CaretMotion, Bool)? {
        switch selector {
        case #selector(moveLeft(_:)), #selector(moveBackward(_:)): return (.left, false)
        case #selector(moveRight(_:)), #selector(moveForward(_:)): return (.right, false)
        case #selector(moveUp(_:)): return (.up, false)
        case #selector(moveDown(_:)): return (.down, false)
        case #selector(moveWordLeft(_:)), #selector(moveWordBackward(_:)): return (.wordLeft, false)
        case #selector(moveWordRight(_:)), #selector(moveWordForward(_:)): return (.wordRight, false)
        case #selector(moveToBeginningOfLine(_:)), #selector(moveToLeftEndOfLine(_:)),
             #selector(moveToBeginningOfParagraph(_:)): return (.lineStart, false)
        case #selector(moveToEndOfLine(_:)), #selector(moveToRightEndOfLine(_:)),
             #selector(moveToEndOfParagraph(_:)): return (.lineEnd, false)
        case #selector(moveToBeginningOfDocument(_:)): return (.documentStart, false)
        case #selector(moveToEndOfDocument(_:)): return (.documentEnd, false)
        case #selector(moveLeftAndModifySelection(_:)), #selector(moveBackwardAndModifySelection(_:)): return (.left, true)
        case #selector(moveRightAndModifySelection(_:)), #selector(moveForwardAndModifySelection(_:)): return (.right, true)
        case #selector(moveUpAndModifySelection(_:)): return (.up, true)
        case #selector(moveDownAndModifySelection(_:)): return (.down, true)
        case #selector(moveWordLeftAndModifySelection(_:)), #selector(moveWordBackwardAndModifySelection(_:)):
            return (.wordLeft, true)
        case #selector(moveWordRightAndModifySelection(_:)), #selector(moveWordForwardAndModifySelection(_:)):
            return (.wordRight, true)
        case #selector(moveToBeginningOfLineAndModifySelection(_:)), #selector(moveToLeftEndOfLineAndModifySelection(_:)),
             #selector(moveToBeginningOfParagraphAndModifySelection(_:)): return (.lineStart, true)
        case #selector(moveToEndOfLineAndModifySelection(_:)), #selector(moveToRightEndOfLineAndModifySelection(_:)),
             #selector(moveToEndOfParagraphAndModifySelection(_:)): return (.lineEnd, true)
        case #selector(moveToBeginningOfDocumentAndModifySelection(_:)): return (.documentStart, true)
        case #selector(moveToEndOfDocumentAndModifySelection(_:)): return (.documentEnd, true)
        default: return nil
        }
    }

    override func cancelOperation(_ sender: Any?) {
        guard carets != nil else { return super.cancelOperation(sender) }
        collapseCarets()
    }

    override func copy(_ sender: Any?) {
        guard let set = carets else { return super.copy(sender) }
        multiCursor?.run = nil
        // Every caret empty: nothing happens (the menu item is disabled then).
        guard let text = MultiCursor.copyText(at: set, in: document, lineBreak: lineBreak) else { return }
        let pasteboard = multiPasteboard
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard let set = carets else { return super.cut(sender) }
        guard canEditMulti else { return NSSound.beep() }
        guard let text = MultiCursor.copyText(at: set, in: document, lineBreak: lineBreak) else { return }
        let pasteboard = multiPasteboard
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        applyMultiEdit(MultiCursor.insert("", at: set, in: document), actionName: "Cut")
    }

    override func paste(_ sender: Any?) {
        guard let set = carets else { return super.paste(sender) }
        guard canEditMulti, let clip = multiPasteboard.string(forType: .string),
              let edit = MultiCursor.paste(clip, at: set, in: document) else { return NSSound.beep() }
        applyMultiEdit(edit, actionName: "Paste")
    }

    /// NSTextView enables Copy and Cut from the native selection (the primary) only; another caret may
    /// hold the selected text. They are disabled when no caret has any.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if let find = validateFind(item) { return find }
        if let set = carets, item.action == #selector(copy(_:)) || item.action == #selector(cut(_:)) {
            guard set.carets.contains(where: { !$0.isEmpty }) else { return false }
            return item.action == #selector(copy(_:)) || canEditMulti
        }
        return super.validateUserInterfaceItem(item)
    }

    /// Undo and Redo reach the editor first (the window handles them otherwise). Composing in
    /// multi-cursor mode, the marked text is committed with its own undo step before the undo manager
    /// runs, so ⌘Z undoes it first and every older step applies to the text it was recorded against.
    /// Otherwise, and always in single-cursor mode, they go straight on to the window as before.
    @objc(undo:) func undo(_ sender: Any?) {
        if carets != nil, hasMarkedText() { collapseCarets() }
        _ = window?.tryToPerform(#selector(undo(_:)), with: sender)
    }

    @objc(redo:) func redo(_ sender: Any?) {
        if carets != nil, hasMarkedText() { collapseCarets() }
        _ = window?.tryToPerform(#selector(redo(_:)), with: sender)
    }

    /// The Undo and Redo menu items now target the editor: the window validates them and sets their
    /// titles, as it did when it was their target. Copy and Cut as in `validateUserInterfaceItem`.
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if let find = validateFind(menuItem) { return find }
        if menuItem.action == #selector(undo(_:)) || menuItem.action == #selector(redo(_:)) {
            return window?.validateMenuItem(menuItem) ?? false
        }
        if carets != nil, menuItem.action == #selector(copy(_:)) || menuItem.action == #selector(cut(_:)) {
            return validateUserInterfaceItem(menuItem)
        }
        return super.validateMenuItem(menuItem)
    }

    override func selectAll(_ sender: Any?) {
        if carets != nil { collapseCarets() }
        super.selectAll(sender)
    }

    // MARK: Adding carets

    /// The carets, or the native selection as one caret in single-cursor mode. NSTextView has no public
    /// selection direction (`selectionAffinity` is about line wrapping), so the caret is forward.
    /// A single word selection that ⌘D or ⌃⌘G made from an empty caret (still a whole word, at the
    /// same place) keeps matching whole words only.
    var currentCarets: CaretSet {
        if let carets { return carets }
        let r = selectedRange()
        var set = CaretSet([Caret(anchor: r.location, head: NSMaxRange(r))], primary: 0)!
        if r.length > 0, r == wholeWordSelection, MultiCursor.isWholeWord(r, in: document) { set.wholeWord = true }
        return set
    }

    /// Composing when caret commands run (menu key equivalents fire with marked text, and ⌥-click skips
    /// NSTextView's mouse-down, which would commit it): commit first, in the current mode, so its undo
    /// (NSTextView's in single-cursor mode, `commitMarkedText`'s in multi-cursor mode) stays consistent.
    private func commitMarkedTextBeforeAdding() {
        guard hasMarkedText() else { return }
        unmarkText()
        inputContext?.discardMarkedText()
    }

    /// Runs an add command on the current carets and sets its result (nil beeps), showing its primary.
    private func applyAdded(_ make: (CaretSet) -> CaretSet?) {
        commitMarkedTextBeforeAdding()
        applyAdded(make(currentCarets))
    }

    private func applyAdded(_ set: CaretSet?) {
        guard let set else { return NSSound.beep() }
        breakUndoCoalescing()
        wholeWordSelection = set.wholeWord && set.carets.count == 1 ? set.primaryCaret.range : nil
        setCarets(set)
        scrollRangeToVisible(NSRange(location: set.primaryCaret.head, length: 0))
    }

    /// ⌥⌘↑ / ⌥⌘↓.
    func addCursor(above: Bool) {
        applyAdded { MultiCursor.addVertical($0, up: above, in: document) }
    }

    /// ⌘D.
    func addNextMatch() {
        if let matches = findMatches?() { return applyAdded { MultiCursor.addingNextMatch($0, from: matches) } }
        applyAdded { MultiCursor.addNextMatch($0, in: document) }
    }

    /// ⌃⌘G. With the find bar open: every match of its search (regex or not).
    func selectAllMatches() {
        if let matches = findMatches?() { return applyAdded(MultiCursor.selectingMatches(matches)) }
        applyAdded { MultiCursor.selectAllMatches($0, in: document) }
    }

    /// ⌘⇧L.
    func splitIntoLines() {
        applyAdded { MultiCursor.splitIntoLines($0, in: document) }
    }

    /// The Find menu goes to Texy's find bar (`FindBar`), which works on the native selection: one caret
    /// first, except for the commands that only move between matches or show the bar.
    override func performFindPanelAction(_ sender: Any?) {
        performFind(sender)
    }

    override func performTextFinderAction(_ sender: Any?) {
        performFind(sender)
    }

    private func performFind(_ sender: Any?) {
        guard let onFind, let action = Self.finderAction(sender) else { return NSSound.beep() }
        onFind(action)
    }

    static func finderAction(_ sender: Any?) -> NSTextFinder.Action? {
        guard let tag = (sender as? NSValidatedUserInterfaceItem)?.tag ?? (sender as? NSControl)?.tag else { return nil }
        return NSTextFinder.Action(rawValue: tag)
    }

    /// Whether `item` is a find command, and if so whether it is enabled.
    func validateFind(_ item: NSValidatedUserInterfaceItem) -> Bool? {
        guard item.action == #selector(performFindPanelAction(_:)) || item.action == #selector(performTextFinderAction(_:)) else {
            return nil
        }
        guard let action = Self.finderAction(item) else { return false }
        return validateFindAction?(action) ?? (action == .showFindInterface || action == .showReplaceInterface)
    }

    // MARK: Mouse

    /// ⌥-click adds an empty caret where the mouse went down; ⌥-drag replaces the carets with a column
    /// from the mouse-down point to the mouse, updated as the mouse moves (and as the view autoscrolls
    /// while the mouse is held still outside it). Columns are display columns (tabs expanded).
    func optionMouseDown(with event: NSEvent) {
        guard let window else { return }
        if window.firstResponder !== self { window.makeFirstResponder(self) }
        commitMarkedTextBeforeAdding()
        let start = convert(event.locationInWindow, from: nil)
        let (anchor, anchorColumn) = columnPoint(at: start)
        let base = currentCarets
        var dragged = false, beeped = false
        var lastDrag: NSEvent?
        defer { if dragged { NSEvent.stopPeriodicEvents() } }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic],
                                          until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseUp { break }
            if next.type == .leftMouseDragged {
                lastDrag = next
                if !dragged {
                    // A few points of slack, so a click that wobbles is still a click.
                    let point = convert(next.locationInWindow, from: nil)
                    guard hypot(point.x - start.x, point.y - start.y) >= 3 else { continue }
                    dragged = true
                    // Periodic events keep autoscrolling while the mouse is held still past an edge.
                    NSEvent.startPeriodicEvents(afterDelay: 0.1, withPeriod: 0.05)
                }
            }
            guard dragged, let lastDrag else { continue }
            autoscroll(with: lastDrag)
            // After scrolling: the mouse's window location in the view's new coordinates.
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let (head, headColumn) = columnPoint(at: point)
            if !setRectangle(anchor: anchor, head: head, anchorColumn: anchorColumn, headColumn: headColumn),
               !beeped {
                beeped = true
                NSSound.beep()
            }
        }
        // Past a line's end the caret stands in virtual space, at the mouse's column.
        if !dragged {
            applyAdded(base.adding(MultiCursor.clickCaret(at: anchor, column: anchorColumn, tabWidth: tabSize,
                                                          in: document)))
        }
    }

    /// ⌥-drag's column from `anchor` to `head` at the given display columns, with virtual space past
    /// line ends. False (nothing changes) past the caret limit.
    @discardableResult
    func setRectangle(anchor: Int, head: Int, anchorColumn: Int, headColumn: Int) -> Bool {
        guard let set = MultiCursor.rectangle(in: document, anchor: anchor, head: head, anchorColumn: anchorColumn,
                                              headColumn: headColumn, tabWidth: tabSize, virtualSpace: true)
        else { return false }
        breakUndoCoalescing()
        setCarets(set)
        return true
    }

    /// The insertion offset under `point` (view coordinates), for the line, and the display column under
    /// the mouse: whole space widths from the start of its line fragment, plus the display columns of
    /// the logical line before that fragment (word wrap). From the mouse x rather than the offset, so the
    /// column stays under the mouse past a line's end and inside tabs.
    private func columnPoint(at point: NSPoint) -> (offset: Int, column: Int) {
        let doc = document
        let offset = characterIndexForInsertion(at: point)
        let lineStart = MultiCursor.lineStart(at: offset, in: doc)
        guard let layoutManager, let textContainer, let space = spaceWidth else { return (offset, offset - lineStart) }
        var segmentStart = lineStart
        var fragmentX: CGFloat = 0
        if offset > lineStart, doc.length > 0 {
            var glyphs = NSRange()
            let glyph = layoutManager.glyphIndexForCharacter(at: min(offset, doc.length - 1))
            fragmentX = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs).minX
            let chars = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            segmentStart = min(max(lineStart, chars.location), offset)
        }
        let x = point.x - textContainerOrigin.x - fragmentX - textContainer.lineFragmentPadding
        let before = MultiCursor.displayColumn(at: segmentStart, in: doc, tabWidth: tabSize)
        return (offset, before + max(0, Int((x / space).rounded())))
    }

    // MARK: Drawing

    /// Width of one space in the editor font: one column of virtual space. Nil without a usable font.
    private var spaceWidth: CGFloat? {
        guard let font else { return nil }
        let width = (" " as NSString).size(withAttributes: [.font: font]).width
        return width > 0 ? width : nil
    }

    /// Indices of the carets whose characters fall in the visible character range (binary search).
    private func visibleCaretIndices(_ set: CaretSet) -> (indices: Range<Int>, chars: NSRange)? {
        guard let layoutManager, let textContainer else { return nil }
        let origin = textContainerOrigin
        let rect = visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: rect, in: textContainer)
        let chars = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let list = set.carets
        var lo = 0, hi = list.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(list[mid].range) < chars.location { lo = mid + 1 } else { hi = mid }
        }
        var end = lo
        while end < list.count, list[end].range.location <= NSMaxRange(chars) { end += 1 }
        return (lo..<end, chars)
    }

    /// Fills the extra (non-primary) selections; NSTextView draws the primary's.
    func drawExtraSelections(in rect: NSRect) {
        guard let set = carets, let layoutManager, let textContainer,
              let (indices, visibleChars) = visibleCaretIndices(set) else { return }
        let color = selectedTextAttributes[.backgroundColor] as? NSColor ?? .selectedTextBackgroundColor
        color.setFill()
        let origin = textContainerOrigin
        for i in indices where i != set.primary && !set.carets[i].isEmpty {
            // Only the visible part, clipped before mapping to glyphs: a selection can span far more text
            // than the screen shows, and mapping all of it would generate its glyphs.
            let chars = NSIntersectionRange(set.carets[i].range, visibleChars)
            guard chars.length > 0 else { continue }
            let glyphs = layoutManager.glyphRange(forCharacterRange: chars, actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs,
                                                  in: textContainer) { r, _ in
                let fill = r.offsetBy(dx: origin.x, dy: origin.y).intersection(rect)
                if !fill.isEmpty { fill.fill() }
            }
        }
    }

    /// Draws the extra (non-primary) carets, 1 pt wide and not blinking; NSTextView draws the primary,
    /// except in virtual space (it is hidden then, and drawn here). A caret in virtual space is drawn
    /// pad space widths past its line's end.
    func drawExtraCarets(in rect: NSRect) {
        guard let set = carets, let (indices, _) = visibleCaretIndices(set) else { return }
        insertionPointColor.setFill()
        let origin = textContainerOrigin
        let space = spaceWidth ?? 0
        for i in indices where i != set.primary || set.carets[i].pad > 0 {
            guard let r = caretRect(at: set.carets[i].head) else { continue }
            let caret = r.offsetBy(dx: origin.x + CGFloat(set.carets[i].pad) * space, dy: origin.y)
            if caret.intersects(rect) { caret.fill() }
        }
    }

    /// A 1 pt wide caret rect at `offset`, in container coordinates.
    private func caretRect(at offset: Int) -> NSRect? {
        guard let layoutManager, let textContainer else { return nil }
        let length = textStorage?.length ?? 0
        if offset >= length, length == 0 || isLineTerminator(at: length - 1) {
            let fragment = layoutManager.extraLineFragmentRect
            if fragment.isEmpty { return nil }
            return NSRect(x: fragment.minX + textContainer.lineFragmentPadding, y: fragment.minY,
                          width: 1, height: fragment.height)
        }
        let glyph = layoutManager.glyphIndexForCharacter(at: min(offset, length - 1))
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let x: CGFloat
        if offset >= length {
            x = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).maxX
        } else {
            x = fragment.minX + layoutManager.location(forGlyphAt: glyph).x
        }
        return NSRect(x: x, y: fragment.minY, width: 1, height: fragment.height)
    }
}
