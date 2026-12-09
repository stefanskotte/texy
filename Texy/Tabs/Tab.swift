import AppKit
import TexyCore

/// The line index of one document, kept current from each edit. Owned by the tab, read by the
/// line-number ruler, the status bar and Go to Line.
///
/// It is the text storage's delegate and updates the index in `textStorage(_:didProcessEditing:…)`.
/// Ordering: `NSTextStorage.processEditing` posts `didProcessEditingNotification` *before* it calls
/// that delegate method, so notification observers still see the pre-edit index. Read the index only
/// after the edit has finished (e.g. on `NSText.didChangeNotification`, which comes later, or in a
/// deferred block), never from `didProcessEditingNotification`.
@MainActor
final class DocumentLines: NSObject, NSTextStorageDelegate {
    private(set) var index: LineIndex
    /// After each edit of the characters, once the index is current (session autosave).
    var onEdit: (() -> Void)?
    /// A multi-cursor edit is being applied: it updates the index from its replacements
    /// (`applyEdits`), so the storage's single edited range (the union of all of them) is not rescanned.
    var skipsStorageEdits = false

    init(storage: NSTextStorage) {
        index = LineIndex(text: storage.mutableString)   // mutableString: no copy
        super.init()
        storage.delegate = self
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        // Text storages of editor documents are only edited on the main thread.
        nonisolated(unsafe) let text: NSString = textStorage.mutableString
        MainActor.assumeIsolated {
            guard !skipsStorageEdits else { return }
            index.applyEdit(editedRange: editedRange, changeInLength: delta, in: text)
            onEdit?()
        }
    }

    /// The index update for a multi-cursor edit: `replacements` ascending, in the old text's coordinates.
    func applyEdits(_ replacements: [Replacement], in text: NSString) {
        index.applyEdits(replacements, in: text)
        onEdit?()
    }
}

/// One open document. Its text lives in `storage` from creation; the editor views are created on
/// first activation and kept while the tab is open, so switching tabs swaps views and never copies text.
@MainActor
final class Tab {
    /// Also the name of its hot-exit buffer, `buffers/<id>.txt`; a restored tab keeps its id.
    let id: UUID
    var fileURL: URL?
    var untitledName: String
    let storage: NSTextStorage
    let undoManager = UndoManager()
    var encoding: String.Encoding = .utf8
    var hasBOM = false
    var lineEnding: LineEnding = .lf
    var diskStamp: FileStamp?
    /// Selection and scroll position while the tab is not shown (and for the session).
    var savedSelection = NSRange(location: 0, length: 0)
    var savedScrollY: CGFloat = 0
    /// False while a restored tab's text has not been read yet (session restore).
    var isLoaded: Bool
    /// A keystroke or click went into this tab's editor (the launch page gives way to the restored
    /// tabs only while untouched).
    var isTouched = false
    /// A background load (large file, reload, reopen) is in flight: the editor is read-only and
    /// shows a progress bar until the text is installed.
    var isLoading = false
    /// A background save is in flight.
    var isSaving = false
    /// An agent run targets this tab: the editor is read-only and undo is off until it ends, so the
    /// text the result replaces can't change under it (spec 7.6, builder's call: the whole buffer).
    var isAgentLocked = false
    /// Set by "Reopen with Encoding": reload and revert decode with it instead of detecting.
    var forcedEncoding: String.Encoding?
    /// The user chose "Open Anyway" for a binary-looking file: reloads accept it too.
    var allowsBinary = false
    /// Word wrap stays off for this tab (it has lines over `LongLines.limit`).
    var forceNoWrap = false
    var longLineMessageShown = false
    /// The text has a right-to-left line this long (over `LongLines.rightToLeftLimit`): it is kept,
    /// saved and backed up as usual, but never given to a layout manager (it would hang the main
    /// thread); a notice takes the editor's place. Nil: displayed.
    var rightToLeftLineLength: Int?
    /// The change banner this tab shows, if any.
    var banner: ChangeBanner.Kind?
    /// Watches `fileURL` for external changes.
    var watcher: FileWatcher?
    /// Created on first activation.
    var view: (scroll: NSScrollView, text: EditorTextView)?
    var ruler: LineNumberRulerView?

    let lines: DocumentLines
    let dirtyTracker: DirtyTracker

    /// Undo change count against the last save or load, plus external marking. Setting true marks
    /// the tab dirty until the next save; setting false records a save or load point.
    var isDirty: Bool {
        get { dirtyTracker.isDirty }
        set { newValue ? dirtyTracker.markDirty() : markSavedPoint() }
    }

    var title: String { fileURL?.lastPathComponent ?? untitledName }

    init(id: UUID = UUID(), untitledName: String, storage: NSTextStorage = NSTextStorage(), isLoaded: Bool = true) {
        self.id = id
        self.untitledName = untitledName
        self.storage = storage
        self.isLoaded = isLoaded
        lines = DocumentLines(storage: storage)
        dirtyTracker = DirtyTracker(undoManager: undoManager)
    }

    /// After a save or load: the current text is the clean state. Typing after this starts a new
    /// undo step, so the dirty state follows the next keystroke.
    private func markSavedPoint() {
        view?.text.breakUndoCoalescing()
        dirtyTracker.markSaved()
    }

    /// Saves selection and scroll position from the view.
    func captureViewState() {
        guard let view else { return }
        savedSelection = view.text.selectedRange()
        savedScrollY = view.scroll.contentView.bounds.origin.y
    }

    /// Breaks the storage ↔ layout manager ↔ view references (the tab closes, or its text is about
    /// to become one the editor can't display). The views are created again on the next activation.
    func dropView() {
        if let view {
            view.text.setCarets(nil)   // removes the multi-cursor observer
            NotificationCenter.default.removeObserver(view.text)
            view.scroll.removeFromSuperview()
            if let layoutManager = view.text.layoutManager { storage.removeLayoutManager(layoutManager) }
        }
        if let ruler { NotificationCenter.default.removeObserver(ruler) }
        view = nil
        ruler = nil
    }

    /// When the tab closes.
    func tearDown() {
        dropView()
        watcher?.stop()
        watcher = nil
        undoManager.removeAllActions()
    }
}
