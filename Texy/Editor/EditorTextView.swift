import AppKit
import TexyCore

/// The plain-text editor view. Draws the current-line highlight under the text and records its
/// first draw so startup can be timed to a real editor frame.
final class EditorTextView: NSTextView {
    private(set) var hasDrawn = false

    /// The tab's undo manager, so each tab keeps its own history whichever window shows it.
    var documentUndoManager: UndoManager?
    /// While the tab's text is loading: no undo or redo (a step applied now would be overwritten
    /// when the text arrives), and nothing is recorded.
    var blocksUndo = false
    override var undoManager: UndoManager? {
        blocksUndo || suppressesNativeUndo ? nil : documentUndoManager ?? super.undoManager
    }

    /// Line-command settings: what Indent inserts, the width Outdent removes, and the line break a
    /// duplicated last line gets.
    var indentUnit = "\t"
    var tabSize = 4
    var lineBreak = "\n"

    /// Background of the line holding the caret; nil disables the highlight.
    var currentLineColor: NSColor? {
        didSet { needsDisplay = true }
    }

    /// A keystroke or mouse click in the editor.
    var onUserInput: (() -> Void)?

    /// Find menu commands, handled by the window's find bar (created on the first one).
    var onFind: ((NSTextFinder.Action) -> Void)?
    var validateFindAction: ((NSTextFinder.Action) -> Bool)?
    /// The open find bar's matches in this text, for ⌘D and ⌃⌘G; nil when the bar is closed.
    var findMatches: (() -> [NSRange]?)?

    // MARK: Multiple cursors (state; behaviour in EditorTextView+MultiCursor.swift)

    /// All carets while there is more than one; nil in single-cursor mode (the native selection is
    /// the only caret). Change it only through `setCarets`.
    var carets: CaretSet?
    /// Observer and undo run of multi-cursor mode; nil in single-cursor mode.
    var multiCursor: MultiCursorSession?
    /// Selection changes made by `setCarets`, edits made by `applyMultiEdit`, and marked-text edits
    /// at the primary don't leave multi-cursor mode.
    var applyingCarets = false
    var applyingMultiEdit = false
    var editingMarkedText = false
    /// While set, NSTextView records no undo of its own (multi-cursor edits register their own).
    var suppressesNativeUndo = false
    /// The word selection ⌘D or ⌃⌘G last made from an empty caret, while it is the only selection: the
    /// next ⌘D or ⌃⌘G from it matches whole words. Read only by the add commands.
    var wholeWordSelection: NSRange?
    /// Multi-cursor copy, cut and paste use this pasteboard instead of the general one (checks).
    var pasteboardOverride: NSPasteboard?

    override func keyDown(with event: NSEvent) {
        onUserInput?()
        super.keyDown(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        // ⌥-click adds a caret and ⌥-drag makes a column, instead of NSTextView's rectangular selection.
        // Not while the text can't be edited (read-only or loading): a plain click there.
        if event.modifierFlags.intersection([.option, .command, .control, .shift]) == .option, isEditable, !blocksUndo {
            onUserInput?()
            return optionMouseDown(with: event)
        }
        if carets != nil { collapseCarets() }
        onUserInput?()
        super.mouseDown(with: event)
    }

    // MARK: File drops

    /// Dropped file URLs open as tabs instead of being inserted; text drags behave as usual.
    var onOpenFiles: (([URL]) -> Void)?

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        let types = super.acceptableDragTypes
        return types.contains(.fileURL) ? types : types + [.fileURL]
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if onOpenFiles != nil, FileDrop.urls(in: sender) != nil { return .copy }
        return super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if onOpenFiles != nil, FileDrop.urls(in: sender) != nil { return .copy }
        return super.draggingUpdated(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if onOpenFiles != nil, FileDrop.urls(in: sender) != nil { return true }
        return super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if let onOpenFiles, let urls = FileDrop.urls(in: sender) {
            onOpenFiles(urls)
            return true
        }
        return super.performDragOperation(sender)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if let sender, onOpenFiles != nil, FileDrop.urls(in: sender) != nil { return }
        super.concludeDragOperation(sender)
    }

    // MARK: No-wrap width

    /// Wrap off: the view keeps a width it manages itself instead of being horizontally resizable.
    /// A horizontally resizable NSTextView sizes itself from `usedRect(for:)`, which unions every
    /// laid-out line fragment on each scroll step (about 30 ms per step on a 1M-line file). Here the
    /// width grows to the widest line laid out in the visible range, and resets on a full replace.
    var managesNoWrapWidth = false {
        didSet {
            widestLine = 0
            if managesNoWrapWidth {
                startWidthObservers()
                updateNoWrapWidth()
            }
        }
    }
    private var widestLine: CGFloat = 0
    private var widthUpdatePending = false
    private var widthObserversStarted = false

    private func startWidthObservers() {
        guard !widthObserversStarted, let clip = enclosingScrollView?.contentView else { return }
        widthObserversStarted = true
        let center = NotificationCenter.default
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        center.addObserver(self, selector: #selector(clipDidChange(_:)), name: NSView.boundsDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(clipDidChange(_:)), name: NSView.frameDidChangeNotification, object: clip)
        center.addObserver(self, selector: #selector(storageDidProcessEditing(_:)),
                           name: NSTextStorage.didProcessEditingNotification, object: textStorage)
    }

    @objc private func clipDidChange(_ note: Notification) { scheduleWidthUpdate() }

    @objc private func storageDidProcessEditing(_ note: Notification) {
        guard let storage = textStorage, storage.editedMask.contains(.editedCharacters) else { return }
        // A full replace resets the width; a multi-cursor edit's range spans its first to last caret,
        // which can be the whole text without replacing it.
        if !applyingMultiEdit, storage.editedRange.location == 0, storage.editedRange.length == storage.length {
            widestLine = 0
        }
        scheduleWidthUpdate()
    }

    /// Coalesced and deferred: never resizes during layout, tiling or an edit.
    private func scheduleWidthUpdate() {
        guard managesNoWrapWidth, !widthUpdatePending else { return }
        widthUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.widthUpdatePending = false
            self.updateNoWrapWidth()
        }
    }

    /// After a user edit (the storage is done editing): widen at once and keep the caret in view,
    /// so typing past the right edge scrolls instead of leaving the caret off-screen.
    override func didChangeText() {
        super.didChangeText()
        if managesNoWrapWidth, updateNoWrapWidth() { scrollRangeToVisible(selectedRange()) }
    }

    /// Returns true when the width grew.
    @discardableResult
    private func updateNoWrapWidth() -> Bool {
        guard managesNoWrapWidth, let layoutManager, let textContainer,
              enclosingScrollView != nil, textStorage?.editedMask.isEmpty ?? true else { return false }
        let glyphs = layoutManager.glyphRange(forBoundingRect: visibleRect, in: textContainer)
        var widest = widestLine
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
            widest = max(widest, used.maxX)
        }
        widestLine = widest
        let target = fittedWidth(proposed: frame.width)
        guard frame.width != target else { return false }
        let grew = target > frame.width
        setFrameSize(NSSize(width: target, height: frame.height))
        return grew
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if carets != nil { drawExtraCarets(in: dirtyRect) }
        hasDrawn = true
    }

    override func updateInsertionPointStateAndRestartTimer(_ restartFlag: Bool) {
        super.updateInsertionPointStateAndRestartTimer(restartFlag)
        if carets != nil { syncNativeCaret() }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        if let color = currentLineColor, let lineRect = currentLineRect() {
            lastLineRect = lineRect
            if lineRect.intersects(rect) {
                color.setFill()
                lineRect.intersection(rect).fill()
            }
        }
        if carets != nil { drawExtraSelections(in: rect) }
    }

    /// The highlight rect last computed, so a selection change can invalidate it without layout.
    private var lastLineRect: NSRect?

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        // A selection change multi-cursor mode didn't make (a click, the find bar, Go to Line) leaves it.
        if carets != nil, !applyingCarets, !applyingMultiEdit, !editingMarkedText { dropCarets() }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        guard currentLineColor != nil else { return }
        // Layout (and glyph generation) is not allowed while the storage is mid-edit (the layout
        // manager moves the selection while it processes every edit): move the highlight once the
        // edit is done, before this run-loop pass draws. Invalidating the whole visible rect here
        // instead made every keystroke lay out and redraw the full screen of text.
        guard let storage = textStorage, storage.editedMask.isEmpty else {
            scheduleHighlightUpdate()
            return
        }
        updateHighlight()
    }

    private var highlightUpdatePending = false

    private func scheduleHighlightUpdate() {
        guard !highlightUpdatePending else { return }
        highlightUpdatePending = true
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.highlightUpdatePending = false
                guard self.textStorage?.editedMask.isEmpty ?? true else { return self.scheduleHighlightUpdate() }
                self.updateHighlight()
            }
        }
    }

    /// Redraws the old and new current-line rects when the caret's line fragment moved.
    private func updateHighlight() {
        guard currentLineColor != nil else { return }
        let new = currentLineRect()
        guard new != lastLineRect else { return }
        if let old = lastLineRect { setNeedsDisplay(old) }
        if let new { setNeedsDisplay(new) }
        lastLineRect = new
    }

    /// The width the view should have: the clip view's visible width (the clip extends under the
    /// line-number ruler, so its insets are subtracted), or with wrap off at least the widest line
    /// seen. Uses only cached values, never layout, so it is safe while tiling or editing.
    private func fittedWidth(proposed: CGFloat) -> CGFloat {
        guard let clip = superview as? NSClipView else { return proposed }
        let visibleWidth = clip.bounds.width - clip.contentInsets.left - clip.contentInsets.right
        guard managesNoWrapWidth else { return visibleWidth }
        let caretRoom: CGFloat = 20
        return ceil(max(visibleWidth, widestLine + 2 * textContainerInset.width + caretRoom))
    }

    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = frame.width
        // Autoresizing would size us to the whole clip view, including the part under the ruler.
        // Fixing the width here, synchronously, keeps the first frame right and avoids a second
        // layout and display pass that a deferred correction would cause.
        var newSize = NSSize(width: fittedWidth(proposed: newSize.width), height: newSize.height)
        // With non-contiguous layout, an edit makes the layout manager shrink the view to an estimated
        // height while the storage is still processing the edit, then grow it back once the edited
        // line is laid out (about 2 pt each way, on every keystroke). Each change re-displays the
        // whole visible text. A shrink is applied later, when the layout manager validates its
        // usage after the edit (before drawing); a grow is applied at once.
        if newSize.height < frame.height, let storage = textStorage, !storage.editedMask.isEmpty {
            newSize.height = frame.height
        }
        super.setFrameSize(newSize)
        // The highlight spans the full width. No layout here: this runs during tiling, which can
        // happen while the text storage is editing.
        if currentLineColor != nil, newSize.width != oldWidth, let r = lastLineRect {
            setNeedsDisplay(NSRect(x: bounds.minX, y: r.minY, width: bounds.width, height: r.height))
        }
    }

    /// Full-width rect of the line fragment holding the caret, in view coordinates. Only the caret's
    /// fragment is used (not the whole wrapped paragraph), so this never lays out long lines.
    private func currentLineRect() -> NSRect? {
        guard let layoutManager else { return nil }
        let caret = selectedRange().location
        let length = textStorage?.length ?? 0
        let fragment: NSRect
        if caret >= length, length == 0 || isLineTerminator(at: length - 1) {
            fragment = layoutManager.extraLineFragmentRect
            if fragment.isEmpty { return nil }
        } else {
            let glyph = layoutManager.glyphIndexForCharacter(at: min(caret, max(length - 1, 0)))
            fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        let origin = textContainerOrigin
        return NSRect(x: bounds.minX, y: fragment.minY + origin.y, width: bounds.width, height: fragment.height)
    }

    func isLineTerminator(at index: Int) -> Bool {
        guard let s: NSString = textStorage?.mutableString, index >= 0, index < s.length else { return false }
        let c = s.character(at: index)
        return c == 0x0A || c == 0x0D
    }
}
