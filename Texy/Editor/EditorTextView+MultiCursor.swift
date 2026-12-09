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
        let sets = undo ? steps.reversed().map(\.inverse) : steps.map(\.forward)
        for set in sets where !set.isEmpty {
            if let view {
                view.suppressesNativeUndo = true
                _ = view.shouldChangeText(inRanges: set.map { NSValue(range: $0.range) },
                                          replacementStrings: set.map(\.string))
                view.suppressesNativeUndo = false
            }
            storage.beginEditing()
            for r in set.reversed() { storage.replaceCharacters(in: r.range, with: r.string) }
            storage.endEditing()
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

    /// Sets the carets; the native selection becomes the primary. One caret (or nil) is single-cursor mode.
    func setCarets(_ set: CaretSet?) {
        let native = set?.primaryCaret.range
        if let set, set.carets.count > 1 {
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
    }

    /// Keeps only the primary, as the native selection.
    func collapseCarets() {
        guard let carets else { return }
        setCarets(CaretSet([carets.primaryCaret], primary: 0))
    }

    /// Leaves multi-cursor mode without touching the native selection (it is already the primary).
    func dropCarets() {
        guard carets != nil else { return }
        carets = nil
        if let observer = multiCursor?.observer { NotificationCenter.default.removeObserver(observer) }
        multiCursor = nil
        setNeedsDisplay(visibleRect)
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
        carets = set.shiftedForEdit(at: NSRange(location: edited.location, length: edited.length - delta),
                                    changeInLength: delta)
        setNeedsDisplay(visibleRect)
    }

    /// The storage's backing string: no copy.
    private var document: NSString { textStorage?.mutableString ?? NSString() }

    private var canEditMulti: Bool { isEditable && !blocksUndo }

    private var multiPasteboard: NSPasteboard { pasteboardOverride ?? .general }

    // MARK: Editing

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
        applyingMultiEdit = true
        storage.beginEditing()
        for r in changes.reversed() { storage.replaceCharacters(in: r.range, with: r.string) }
        storage.endEditing()
        applyingMultiEdit = false
        didChangeText()

        let step = MultiUndoRun.Step(forward: forward, inverse: inverse, primary: edit.carets.primaryCaret.range)
        if continuing, let current {
            current.steps.append(step)
        } else if let undo {
            let run = MultiUndoRun(kind: kind, actionName: actionName, undoManager: undo)
            run.steps.append(step)
            undo.registerUndo(withTarget: storage) { storage in
                MainActor.assumeIsolated { run.replay(undo: true, in: storage) }
            }
            undo.setActionName(actionName)
            if kind != nil { multiCursor?.run = run }
        }
        setCarets(edit.carets)
        scrollRangeToVisible(NSRange(location: edit.carets.primaryCaret.head, length: 0))
    }

    override func breakUndoCoalescing() {
        super.breakUndoCoalescing()
        multiCursor?.run = nil
    }

    // MARK: Intercepts (multi-cursor mode only)

    override func insertText(_ string: Any, replacementRange: NSRange) {
        guard let set = carets else { return super.insertText(string, replacementRange: replacementRange) }
        let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        guard canEditMulti else { return NSSound.beep() }
        if hasMarkedText() {
            // Committed marked text: the marked range at the primary is replaced, the others get the text.
            let marked = markedRange()
            var list = set.carets
            list[set.primary] = Caret(anchor: marked.location, head: NSMaxRange(marked))
            let origin = multiCursor?.markedOrigin ?? ""
            multiCursor?.markedOrigin = nil
            editingMarkedText = true
            suppressesNativeUndo = true
            unmarkText()
            suppressesNativeUndo = false
            editingMarkedText = false
            guard let withMarked = CaretSet(list, primary: set.primary) else { return }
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
        if !hasMarkedText() { multiCursor?.markedOrigin = document.substring(with: set.primaryCaret.range) }
        // Marked text goes in at the primary only; the observer shifts the other carets. No undo is
        // recorded for it: the committed text's undo restores the text from before it was marked.
        // `unmarkText` calls this too, so the flags are restored rather than cleared.
        let (wasEditing, wasSuppressing) = (editingMarkedText, suppressesNativeUndo)
        editingMarkedText = true
        suppressesNativeUndo = true
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        (editingMarkedText, suppressesNativeUndo) = (wasEditing, wasSuppressing)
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
        guard let text = MultiCursor.copyText(at: set, in: document, lineBreak: lineBreak) else { return NSSound.beep() }
        let pasteboard = multiPasteboard
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    override func cut(_ sender: Any?) {
        guard let set = carets else { return super.cut(sender) }
        guard canEditMulti, let text = MultiCursor.copyText(at: set, in: document, lineBreak: lineBreak) else {
            return NSSound.beep()
        }
        let pasteboard = multiPasteboard
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        applyMultiEdit(MultiCursor.insert("", at: set, in: document), actionName: "Cut")
    }

    override func paste(_ sender: Any?) {
        guard let set = carets else { return super.paste(sender) }
        guard canEditMulti, let clip = multiPasteboard.string(forType: .string) else { return NSSound.beep() }
        applyMultiEdit(MultiCursor.paste(clip, at: set, in: document), actionName: "Paste")
    }

    /// NSTextView enables Copy and Cut from the native selection (the primary) only; another caret may
    /// hold the selected text. They beep when no caret has any.
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if carets != nil, item.action == #selector(copy(_:)) || item.action == #selector(cut(_:)) {
            return item.action == #selector(copy(_:)) || isEditable
        }
        return super.validateUserInterfaceItem(item)
    }

    override func selectAll(_ sender: Any?) {
        if carets != nil { collapseCarets() }
        super.selectAll(sender)
    }

    // MARK: Drawing

    /// Indices of the carets whose characters fall in the visible character range (binary search).
    private func visibleCaretIndices(_ set: CaretSet) -> Range<Int>? {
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
        return lo..<end
    }

    /// Fills the extra (non-primary) selections; NSTextView draws the primary's.
    func drawExtraSelections(in rect: NSRect) {
        guard let set = carets, let layoutManager, let textContainer,
              let indices = visibleCaretIndices(set) else { return }
        let color = selectedTextAttributes[.backgroundColor] as? NSColor ?? .selectedTextBackgroundColor
        color.setFill()
        let origin = textContainerOrigin
        for i in indices where i != set.primary && !set.carets[i].isEmpty {
            let glyphs = layoutManager.glyphRange(forCharacterRange: set.carets[i].range, actualCharacterRange: nil)
            layoutManager.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: glyphs,
                                                  in: textContainer) { r, _ in
                let fill = r.offsetBy(dx: origin.x, dy: origin.y).intersection(rect)
                if !fill.isEmpty { fill.fill() }
            }
        }
    }

    /// Draws the extra (non-primary) carets, 1 pt wide and not blinking; NSTextView draws the primary.
    func drawExtraCarets(in rect: NSRect) {
        guard let set = carets, let indices = visibleCaretIndices(set) else { return }
        insertionPointColor.setFill()
        let origin = textContainerOrigin
        for i in indices where i != set.primary {
            guard let r = caretRect(at: set.carets[i].head) else { continue }
            let caret = r.offsetBy(dx: origin.x, dy: origin.y)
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
