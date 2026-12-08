import AppKit
import TexyCore

/// File URLs (and only file URLs) on a drag's pasteboard.
@MainActor
enum FileDrop {
    static func urls(in info: NSDraggingInfo) -> [URL]? {
        let pasteboard = info.draggingPasteboard
        guard pasteboard.types?.contains(.fileURL) == true,
              let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty
        else { return nil }
        return urls
    }
}

/// A menu item that runs a closure. The item keeps the action alive (`representedObject`).
@MainActor
final class MenuAction: NSObject {
    private let body: () -> Void

    private init(_ body: @escaping () -> Void) { self.body = body }

    @objc func run(_ sender: Any?) { body() }

    static func item(_ title: String, checked: Bool = false, enabled: Bool = true,
                     _ body: @escaping () -> Void) -> NSMenuItem {
        let action = MenuAction(body)
        let item = NSMenuItem(title: title, action: #selector(run(_:)), keyEquivalent: "")
        item.target = action
        item.representedObject = action
        item.state = checked ? .on : .off
        item.isEnabled = enabled
        return item
    }
}

/// Opening, saving, reloading and re-encoding documents: the bridge between the window's tabs and
/// `FileIO`. Created after the first frame.
///
/// Threading: files at or over `FileIO.asyncThresholdBytes` are read and decoded on a background
/// queue (the tab shows a progress bar and is read-only meanwhile); every save encodes and writes on
/// a background queue from a snapshot of the text. Results are applied on the main queue.
@MainActor
final class DocumentController: NSObject, NSMenuDelegate {
    private let wc: MainWindowController
    /// Sheets wait their turn: one sheet per window at a time.
    private var sheetQueue: [(NSWindow) -> Void] = []
    /// Tabs whose file just went missing, waiting for a second look.
    private var missingChecks: Set<UUID> = []

    init(windowController: MainWindowController) {
        wc = windowController
        super.init()
        wc.statusBar.encodingMenuProvider = { [weak self] in
            guard let self, let tab = self.wc.tabs.active else { return NSMenu() }
            return self.encodingMenu(for: tab)
        }
        wc.statusBar.lineEndingMenuProvider = { [weak self] in
            guard let self, let tab = self.wc.tabs.active else { return NSMenu() }
            return self.lineEndingMenu(for: tab)
        }
        wc.saveHandler = { [weak self] tab, done in
            guard let self else { return done(false) }
            self.save(tab, completion: done)
        }
        wc.onTabShown = { [weak self] tab in self?.checkExternalChanges(tab) }
        wc.bannerProvider = { [weak self] tab in self?.bannerContent(for: tab) }
        wc.enableFileDrops { [weak self] urls in self?.open(urls: urls) }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appDidBecomeActive(_:)),
                           name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(sheetDidEnd(_:)),
                           name: NSWindow.didEndSheetNotification, object: wc.window)
    }

    private var settings: Settings { wc.settings }

    private var fallbackEncoding: String.Encoding {
        EncodingCatalog.encoding(settingsName: settings.fallbackEncoding) ?? .windowsCP1252
    }

    private func isOpen(_ tab: Tab) -> Bool { wc.tabs.tab(id: tab.id) === tab }

    // MARK: Opening

    /// Opens each URL in a tab, or activates the tab that already shows that file (same
    /// `FileIdentity`, so a symlink or another spelling of the path finds it too).
    func open(urls: [URL]) {
        if wc.window?.isVisible != true { wc.showWindow(nil) }
        var folders: [String] = []
        for url in urls {
            let url = url.standardizedFileURL
            let name = url.lastPathComponent
            if let existing = wc.tabs.tab(for: FileIdentity(url)) {
                wc.tabs.activate(existing)
                continue
            }
            switch OpenPlan.classify(url) {
            case .folder:
                folders.append(name)
            case .notFound:
                alert("“\(name)” couldn’t be opened.", info: "The file doesn’t exist.")
            case let .tooLarge(bytes):
                alert("“\(name)” can’t be opened.", info: OpenPlan.tooLargeMessage(name: name, bytes: bytes))
            case let .load(async):
                openFile(url, async: async, allowBinary: false)
            }
        }
        if let first = folders.first {
            wc.statusBar.showMessage(folders.count == 1
                ? "“\(first)” is a folder. Texy opens files only."
                : "\(folders.count) folders weren’t opened. Texy opens files only.")
        }
    }

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        if let folder = wc.tabs.active?.fileURL?.deletingLastPathComponent() { panel.directoryURL = folder }
        presentSheet { [weak self] window in
            panel.beginSheetModal(for: window) { response in
                guard response == .OK else { return }
                self?.open(urls: panel.urls)
            }
        }
    }

    /// The active tab, if it is an untouched empty Untitled tab: an opened file replaces it.
    private func replaceableBlankTab() -> Tab? {
        guard let tab = wc.tabs.active, tab.fileURL == nil, tab.storage.length == 0, !tab.isDirty,
              !tab.undoManager.canUndo, !tab.undoManager.canRedo else { return nil }
        return tab
    }

    private func openFile(_ url: URL, async: Bool, allowBinary: Bool) {
        let blank = replaceableBlankTab()
        guard async else {
            switch Self.read(url, fallback: fallbackEncoding, force: nil, allowBinary: allowBinary) {
            case let .success(loaded):
                let tab = Tab(untitledName: "", storage: NSTextStorage(string: loaded.decoded.text))
                tab.fileURL = url
                tab.allowsBinary = allowBinary
                apply(loaded, to: tab)
                tab.rightToLeftLineLength = loaded.overlongRightToLeftLine   // before its editor exists
                applyLongLineGuard(tab)   // before its editor exists, so it never starts out wrapped
                wc.addTab(tab, activate: true)
                if let blank { wc.close(blank) }
                didLoad(tab)
            case let .failure(error):
                reportOpenFailure(error, url: url)
            }
            return
        }
        // Large file: the tab appears at once (read-only, with a progress bar); the text follows.
        let tab = Tab(untitledName: "", isLoaded: false)
        tab.fileURL = url
        tab.allowsBinary = allowBinary
        tab.isLoading = true
        wc.addTab(tab, activate: true)
        if let blank { wc.close(blank) }
        load(url, force: nil, allowBinary: allowBinary, async: true) { [weak self, weak tab] result in
            guard let self, let tab, self.isOpen(tab) else { return }
            tab.isLoading = false
            switch result {
            case let .success(loaded):
                self.install(loaded, in: tab, selection: NSRange(location: 0, length: 0))
            case let .failure(error):
                self.wc.close(tab)
                self.reportOpenFailure(error, url: url)
            }
        }
    }

    private func reportOpenFailure(_ error: FileIOError, url: URL) {
        let name = url.lastPathComponent
        switch error {
        case .binary:
            alert("This looks like a binary file. Open anyway?",
                  info: "“\(name)” contains data that isn’t text. Saving it from Texy may change it.",
                  buttons: ["Open Anyway", "Cancel"]) { [weak self] choice in
                guard let self, choice == 0 else { return }
                if let existing = self.wc.tabs.tab(for: FileIdentity(url)) { return self.wc.tabs.activate(existing) }
                guard case let .load(async) = OpenPlan.classify(url) else { return self.open(urls: [url]) }
                self.openFile(url, async: async, allowBinary: true)
            }
        case let .tooLarge(bytes):
            alert("“\(name)” can’t be opened.", info: OpenPlan.tooLargeMessage(name: name, bytes: bytes))
        case .notFound, .fileMissing:
            alert("“\(name)” couldn’t be opened.", info: "The file doesn’t exist.")
        case let .readFailed(reason), let .writeFailed(reason):
            alert("“\(name)” couldn’t be opened.", info: reason)
        }
    }

    // MARK: Loading

    /// Also finds a line the editor won't display (`LongLines.overlongRightToLeftLine`), before the
    /// text goes near an editor: off the main thread for large files, and a fast UTF-8 check when
    /// there is no right-to-left text (about 7 ms for 50 MB).
    nonisolated private static func read(_ url: URL, fallback: String.Encoding, force: String.Encoding?,
                                         allowBinary: Bool) -> Result<LoadedFile, FileIOError> {
        do {
            var loaded = try FileIO.load(url, fallback: fallback, forceEncoding: force, allowBinary: allowBinary)
            loaded.overlongRightToLeftLine = LongLines.overlongRightToLeftLine(in: loaded.decoded.text)
            return .success(loaded)
        } catch {
            return .failure(error)
        }
    }

    /// Reads `url`, on a background queue when `async`; `completion` runs on the main queue.
    private func load(_ url: URL, force: String.Encoding?, allowBinary: Bool, async: Bool,
                      completion: @escaping @MainActor (Result<LoadedFile, FileIOError>) -> Void) {
        let fallback = fallbackEncoding
        guard async else {
            return completion(Self.read(url, fallback: fallback, force: force, allowBinary: allowBinary))
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Self.read(url, fallback: fallback, force: force, allowBinary: allowBinary)
            DispatchQueue.main.async { MainActor.assumeIsolated { completion(result) } }
        }
    }

    private func apply(_ loaded: LoadedFile, to tab: Tab) {
        tab.encoding = loaded.decoded.encoding
        tab.hasBOM = loaded.decoded.hasBOM
        tab.lineEnding = loaded.decoded.lineEnding
        tab.diskStamp = loaded.stamp
        tab.banner = nil
        tab.isLoaded = true
    }

    /// Replaces the tab's text with a fresh load; the tab is clean afterwards. `isLarge` is nil for a
    /// first load or a reopen with an encoding (the undo stack resets); for a reload or revert it says
    /// whether the file is large, and `ReloadPlan` decides: identical text changes nothing but the
    /// stamp and format; a large file resets undo; otherwise the replacement is one "Reload" undo
    /// step, which consecutive unedited reloads share. `selection` (e.g. the caret before a reload) is
    /// clamped to the new text; the scroll position is kept.
    ///
    /// A text with a right-to-left line too long to lay out (`loaded.overlongRightToLeftLine`, found
    /// when it was read) is hidden before it goes into the storage: an editor attached to the
    /// storage lays the text out as it is replaced (an opened large file shows an empty editor while
    /// it loads). A text that can be displayed again gets its editor back once it is in place.
    private func install(_ loaded: LoadedFile, in tab: Tab, selection: NSRange, reloadOfLargeFile isLarge: Bool? = nil) {
        if let length = loaded.overlongRightToLeftLine { wc.setRightToLeftLine(length, of: tab) }
        let undo = tab.undoManager
        let plan = isLarge.map { isLarge in
            ReloadPlan.decide(sameText: ReloadPlan.sameText(tab.storage.mutableString, loaded.decoded.text),
                              isLarge: isLarge, topUndoIsReload: undo.canUndo && undo.undoActionName == Self.reloadActionName,
                              canRedo: undo.canRedo)
        } ?? .resetUndo
        if plan == .unchanged {
            apply(loaded, to: tab)
            tab.isDirty = false
            wc.setRightToLeftLine(loaded.overlongRightToLeftLine, of: tab)
            return didLoad(tab)
        }
        let scrollY = tab.view?.scroll.contentView.bounds.origin.y
        let attributes = tab.view?.text.typingAttributes ?? [:]
        let new = NSAttributedString(string: loaded.decoded.text, attributes: attributes)
        switch plan {
        case .undoable:
            if tab.view != nil { wc.tabDidChangeDocument(tab) }   // editable again if it was loading
            tab.view?.text.breakUndoCoalescing()
            undo.beginUndoGrouping()
            replaceTextUndoably(tab, with: new)
            setFormatUndoably(tab) { apply(loaded, to: tab) }
            undo.endUndoGrouping()
            undo.setActionName(Self.reloadActionName)
        case .replaceLastReload:
            // The "Reload" step on top restores the whole text and format from before the first
            // reload, whatever the text is now: replace without registering anything.
            replaceText(tab, with: new)
            apply(loaded, to: tab)
        case .resetUndo, .unchanged:
            tab.storage.setAttributedString(new)
            apply(loaded, to: tab)
            undo.removeAllActions()
        }
        tab.isDirty = false   // the save point: undoing the reload makes the tab dirty again
        let clamped = SelectionClamp.clamp(selection, length: tab.storage.length)
        if let view = tab.view {
            view.text.setSelectedRange(clamped)
            if let scrollY {
                view.scroll.contentView.scroll(to: NSPoint(x: view.scroll.contentView.bounds.origin.x, y: scrollY))
                view.scroll.reflectScrolledClipView(view.scroll.contentView)
            }
        } else {
            tab.savedSelection = clamped
        }
        wc.setRightToLeftLine(loaded.overlongRightToLeftLine, of: tab)   // nil: the editor (back), text in place
        didLoad(tab)
    }

    private static let reloadActionName = "Reload"

    /// Session restore: installs a restored tab's text, read and decoded off the main thread, through
    /// the same path as a large file's background load (first load: undo starts empty, the tab is
    /// clean, the file is watched). The caller then applies the session's dirty state, stamp and banner.
    func installRestored(_ loaded: LoadedFile, in tab: Tab, selection: NSRange, scrollY: CGFloat) {
        guard isOpen(tab) else { return }
        tab.isLoading = false
        install(loaded, in: tab, selection: selection)
        wc.restoreScroll(tab, y: scrollY)
    }

    /// Restored dirty tab: the text is the user's, not the file's. Sets the stamp the text was based
    /// on, so the next save checks for conflicts against it, and the banner for what changed since.
    func markRestoredDirty(_ tab: Tab, stamp: FileStamp?, banner: ChangeBanner.Kind?) {
        tab.diskStamp = stamp
        tab.isDirty = true
        setBanner(banner, on: tab)
    }

    private func replaceText(_ tab: Tab, with new: NSAttributedString) {
        tab.storage.replaceCharacters(in: NSRange(location: 0, length: tab.storage.length), with: new)
        tab.view?.text.didChangeText()
    }

    /// Replaces the whole text and registers the inverse as a whole-text replacement (which stays
    /// valid whatever the text is when it runs, unlike a range-based text-view undo).
    ///
    /// Undo and redo run this too, so it applies the right-to-left guard itself: a text with a line
    /// too long to lay out is hidden (the editor taken down) before it goes into the storage, and a
    /// hidden tab whose text becomes displayable gets its editor back once the text is in place.
    /// (A reload has already hidden the tab when this runs, so then it changes nothing.)
    private func replaceTextUndoably(_ tab: Tab, with new: NSAttributedString) {
        let old = NSAttributedString(attributedString: tab.storage)
        let transition = RightToLeftTransition.decide(current: tab.rightToLeftLineLength,
                                                      newText: new.string as NSString)
        if case let .hide(length) = transition { wc.setRightToLeftLine(length, of: tab) }
        replaceText(tab, with: new)
        switch transition {
        case let .hide(length):
            if tab === wc.tabs.active { wc.statusBar.showMessage(LongLines.rightToLeftMessage(length: length)) }
        case .show:
            applyLongLineGuard(tab)   // before the editor exists, so it never starts out wrapped
            tab.savedSelection = SelectionClamp.clamp(tab.savedSelection, length: tab.storage.length)
            wc.setRightToLeftLine(nil, of: tab)
        case .unchanged:
            break
        }
        tab.undoManager.registerUndo(withTarget: tab) { [weak self] tab in
            MainActor.assumeIsolated { self?.replaceTextUndoably(tab, with: old) }
        }
    }

    /// Runs `change` (which may set the encoding, BOM and line ending) and registers the inverse of
    /// those three, so undo and redo of a reload restore them. The disk stamp isn't part of it:
    /// undoing a reload doesn't change the file.
    private func setFormatUndoably(_ tab: Tab, _ change: () -> Void) {
        let old = (tab.encoding, tab.hasBOM, tab.lineEnding)
        change()
        tab.undoManager.registerUndo(withTarget: tab) { [weak self] tab in
            MainActor.assumeIsolated {
                self?.setFormatUndoably(tab) { (tab.encoding, tab.hasBOM, tab.lineEnding) = old }
            }
        }
        wc.tabDidChangeDocument(tab)
    }

    /// After any load: the long-line guard, the UI refresh and the file watcher.
    private func didLoad(_ tab: Tab) {
        applyLongLineGuard(tab)
        if let length = tab.rightToLeftLineLength, tab === wc.tabs.active {
            wc.statusBar.showMessage(LongLines.rightToLeftMessage(length: length))
        } else if tab.forceNoWrap, tab === wc.tabs.active, !tab.longLineMessageShown {
            tab.longLineMessageShown = true
            wc.statusBar.showMessage("Long lines: word wrap disabled")
        }
        wc.tabDidChangeDocument(tab)
        startWatching(tab)
    }

    /// Lines over `LongLines.limit` (TextKit 1's weak spot): word wrap stays off for this tab.
    private func applyLongLineGuard(_ tab: Tab) {
        guard !tab.forceNoWrap else { return }
        tab.forceNoWrap = LongLines.exceedsLimit(tab.storage.mutableString, index: tab.lines.index)
    }

    /// Reads the tab's file again (reload, revert, reopen with an encoding) and installs it. The
    /// text is only replaced once the new text is decoded; a failure leaves it untouched. A reload or
    /// revert is one undo step; only reopening with an encoding (`resetUndo`) clears the history.
    private func reread(_ tab: Tab, encoding: String.Encoding?, silent: Bool, resetUndo: Bool = false,
                        onSuccess: (@MainActor () -> Void)? = nil) {
        guard let url = tab.fileURL, !tab.isLoading, !tab.isSaving else { return }
        let selection = tab.view?.text.selectedRange() ?? tab.savedSelection
        let async: Bool
        switch OpenPlan.classify(url) {
        case let .load(isAsync):
            async = isAsync
        case .notFound:
            return silent ? checkExternalChanges(tab) : alert("“\(tab.title)” couldn’t be read.", info: "The file doesn’t exist.")
        case let .tooLarge(bytes):
            return alert("“\(tab.title)” can’t be read.", info: OpenPlan.tooLargeMessage(name: tab.title, bytes: bytes))
        case .folder:
            return alert("“\(tab.title)” couldn’t be read.", info: "It is now a folder.")
        }
        if async {
            tab.isLoading = true
            wc.tabDidChangeDocument(tab)
        }
        load(url, force: encoding, allowBinary: tab.allowsBinary, async: async) { [weak self, weak tab] result in
            guard let self, let tab, self.isOpen(tab) else { return }
            tab.isLoading = false
            switch result {
            case let .success(loaded):
                self.install(loaded, in: tab, selection: selection, reloadOfLargeFile: resetUndo ? nil : async)
                onSuccess?()
            case let .failure(error):
                self.wc.tabDidChangeDocument(tab)
                let reason: String
                switch error {
                case .binary: reason = "It now looks like a binary file."
                case let .readFailed(r), let .writeFailed(r): reason = r
                case .tooLarge, .notFound, .fileMissing: reason = "The file can’t be read."
                }
                if silent {
                    // The known stamp stays the old one, so a later save still asks before
                    // overwriting this change; the banner offers Reload (which explains a new
                    // failure) and Keep Mine.
                    self.setBanner(.changed, on: tab)
                    self.wc.statusBar.showMessage("“\(tab.title)” changed on disk but couldn’t be reloaded: \(reason)")
                } else {
                    self.alert("“\(tab.title)” couldn’t be read.", info: reason + " Your text is unchanged.")
                }
            }
        }
    }

    func revert(_ tab: Tab) {
        guard tab.fileURL != nil else { return }
        guard tab.isDirty else { return reread(tab, encoding: tab.forcedEncoding, silent: false) }
        alert("Revert “\(tab.title)” to the saved version?", info: "Your unsaved changes will be replaced. You can undo this.",
              buttons: ["Revert", "Cancel"]) { [weak self, weak tab] choice in
            guard let self, let tab, choice == 0, self.isOpen(tab) else { return }
            self.reread(tab, encoding: tab.forcedEncoding, silent: false)
        }
    }

    /// Re-decodes the file on disk with `encoding` (asking first if the tab is dirty). A failure
    /// keeps the current text and says why.
    func reopen(_ tab: Tab, encoding: String.Encoding) {
        guard tab.fileURL != nil else { return }
        let go: @MainActor () -> Void = { [weak self, weak tab] in
            guard let self, let tab, self.isOpen(tab) else { return }
            self.reread(tab, encoding: encoding, silent: false, resetUndo: true) { [weak tab] in
                tab?.forcedEncoding = encoding
            }
        }
        guard EncodingChange.reopenNeedsConfirmation(isDirty: tab.isDirty) else { return go() }
        alert("Reopen “\(tab.title)” as \(EncodingCatalog.info(for: encoding).name)?",
              info: "Your unsaved changes will be lost.", buttons: ["Reopen", "Cancel"]) { choice in
            if choice == 0 { go() }
        }
    }

    // MARK: Saving

    /// Saves `tab` to its file (Save As for an untitled tab). Returns false if the save couldn't
    /// start. `completion` gets the final outcome, after any error alert and Save As it led to.
    @discardableResult
    func save(_ tab: Tab, completion: (@MainActor (Bool) -> Void)? = nil) -> Bool {
        guard let url = tab.fileURL else { return saveAs(tab, completion: completion) }
        return write(tab, to: url, createIfMissing: false, completion: completion)
    }

    /// Asks for a place and name, then saves there. A new file is always created (`createIfMissing`).
    @discardableResult
    func saveAs(_ tab: Tab, completion: (@MainActor (Bool) -> Void)? = nil) -> Bool {
        guard !tab.isLoading, !tab.isSaving else {
            completion?(false)
            return false
        }
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = tab.fileURL?.lastPathComponent ?? tab.untitledName + ".txt"
        if let folder = tab.fileURL?.deletingLastPathComponent() { panel.directoryURL = folder }
        presentSheet { [weak self, weak tab] window in
            panel.beginSheetModal(for: window) { response in
                guard let self, let tab, self.isOpen(tab), response == .OK, let url = panel.url else {
                    completion?(false)
                    return
                }
                if let other = self.wc.tabs.tab(for: FileIdentity(url)), other !== tab {
                    self.alert("“\(url.lastPathComponent)” is open in another tab.",
                               info: "Close that tab first, or choose another name.") { _ in completion?(false) }
                    return
                }
                self.write(tab, to: url, createIfMissing: true, completion: completion)
            }
        }
        return true
    }

    /// Saves every dirty tab in turn; stops at the first one that fails or is cancelled.
    func saveAll() {
        let dirty = wc.tabs.tabs.filter { $0.isDirty && ($0.fileURL != nil || $0.storage.length > 0) }
        saveInTurn(dirty[...])
    }

    private func saveInTurn(_ queue: ArraySlice<Tab>) {
        guard let tab = queue.first else { return }
        guard isOpen(tab), tab.isDirty else { return saveInTurn(queue.dropFirst()) }
        if tab.fileURL == nil { wc.tabs.activate(tab) }   // its Save As panel names it
        save(tab) { [weak self] saved in
            if saved { self?.saveInTurn(queue.dropFirst()) }
        }
    }

    /// Snapshots the text, then encodes and writes it on a background queue. Edits made while the
    /// write runs keep the tab dirty. If the file changed on disk since it was loaded, saved or
    /// "kept" (`SaveConflict`), asks first, unless `overwrite`.
    @discardableResult
    private func write(_ tab: Tab, to url: URL, createIfMissing: Bool, overwrite: Bool = false,
                       completion: (@MainActor (Bool) -> Void)?) -> Bool {
        guard !tab.isLoading, !tab.isSaving else {
            wc.statusBar.showMessage(tab.isSaving ? "“\(tab.title)” is still being saved." : "“\(tab.title)” is still loading.")
            completion?(false)
            return false
        }
        if !overwrite, SaveConflict.exists(known: tab.diskStamp, current: FileIO.stamp(of: url),
                                           createIfMissing: createIfMissing) {
            askOverwrite(tab, url: url, completion: completion)
            return true
        }
        tab.isSaving = true
        // Close the open typing group first: keystrokes during the write must start a new undo group
        // (a new change count), or they'd coalesce into the saved one and be marked clean unsaved.
        tab.view?.text.breakUndoCoalescing()
        let text = tab.storage.string   // a copy: typing may continue during the write
        let snapshot = tab.dirtyTracker.snapshotForSave()
        let encoding = tab.encoding, hasBOM = tab.hasBOM, lineEnding = tab.lineEnding
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<FileStamp, Error>
            do {
                result = .success(try FileIO.save(SaveText.prepare(text, lineEnding: lineEnding), to: url,
                                                  encoding: encoding, hasBOM: hasBOM, lineEnding: lineEnding,
                                                  createIfMissing: createIfMissing))
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.finishWrite(tab, url: url, result: result, snapshot: snapshot, encoding: encoding,
                                     completion: completion)
                }
            }
        }
        return true
    }

    /// The file changed on disk since Texy last read or wrote it: Overwrite, Reload (one undo step,
    /// so the unsaved text isn't lost) or Cancel. Shows the tab first, so Save All asks per tab.
    private func askOverwrite(_ tab: Tab, url: URL, completion: (@MainActor (Bool) -> Void)?) {
        if tab !== wc.tabs.active { wc.tabs.activate(tab) }
        alert(SaveConflict.message(fileName: url.lastPathComponent),
              info: "Overwrite it with your version, or reload it from disk? Reloading can be undone.",
              buttons: ["Overwrite", "Reload", "Cancel"]) { [weak self, weak tab] choice in
            guard let self, let tab, self.isOpen(tab) else { completion?(false); return }
            switch choice {
            case 0:
                self.write(tab, to: url, createIfMissing: false, overwrite: true, completion: completion)
            case 1:
                self.reread(tab, encoding: tab.forcedEncoding, silent: false)
                completion?(false)
            default:
                completion?(false)
            }
        }
    }

    private func finishWrite(_ tab: Tab, url: URL, result: Result<FileStamp, Error>, snapshot: Int,
                             encoding: String.Encoding, completion: (@MainActor (Bool) -> Void)?) {
        tab.isSaving = false
        switch result {
        case let .success(stamp):
            guard isOpen(tab) else { completion?(true); return }
            tab.fileURL = url
            tab.diskStamp = stamp
            tab.dirtyTracker.markSaved(atChangeCount: snapshot)
            tab.view?.text.breakUndoCoalescing()
            if tab.forcedEncoding != nil { tab.forcedEncoding = encoding }   // the file is now in `encoding`
            tab.banner = nil
            startWatching(tab)
            wc.tabDidChangeDocument(tab)
            completion?(true)
        case let .failure(error):
            guard isOpen(tab) else { completion?(false); return }
            wc.tabDidChangeDocument(tab)
            reportSaveFailure(error, tab: tab, url: url, completion: completion)
        }
    }

    /// The tab stays dirty and its text untouched in every case.
    private func reportSaveFailure(_ error: Error, tab: Tab, url: URL, completion: (@MainActor (Bool) -> Void)?) {
        let failure = SaveFailure.classify(error, fileName: url.lastPathComponent)
        switch failure {
        case let .unrepresentable(message):
            alert(message) { _ in completion?(false) }
        case let .fileMissing(message):
            alert(message, info: "It was deleted or moved since it was opened.",
                  buttons: ["Save", "Save As…", "Cancel"]) { [weak self, weak tab] choice in
                guard let self, let tab, self.isOpen(tab) else { completion?(false); return }
                switch choice {
                case 0:
                    // Re-create only if still gone: a file that reappeared meanwhile goes through
                    // the conflict check like any other save.
                    self.write(tab, to: url, createIfMissing: FileIO.stamp(of: url) == nil, completion: completion)
                case 1: self.saveAs(tab, completion: completion)
                default: completion?(false)
                }
            }
        case let .writeFailed(message):
            alert(message, info: "Your changes are kept. Use Save As… to save them somewhere else.",
                  buttons: ["Save As…", "Cancel"]) { [weak self, weak tab] choice in
                guard let self, let tab, self.isOpen(tab), choice == 0 else { completion?(false); return }
                self.saveAs(tab, completion: completion)
            }
        }
    }

    // MARK: Encodings and line endings

    /// Changes the encoding the next save uses, after checking every character can be represented;
    /// if one can't, says which (character, line, column) and changes nothing.
    func setSaveEncoding(_ tab: Tab, _ encoding: String.Encoding, utf8BOM: Bool = false) {
        let bom = EncodingChange.bom(for: encoding, utf8BOM: utf8BOM, current: tab.encoding, currentBOM: tab.hasBOM)
        guard !tab.isLoading, encoding != tab.encoding || bom != tab.hasBOM else { return }
        let text = tab.storage.string
        DispatchQueue.global(qos: .userInitiated).async {
            let problem = EncodingChange.unrepresentable(in: text, for: encoding)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard self.isOpen(tab) else { return }
                    if let problem { return self.alert(EncodingChange.message(for: problem)) }
                    tab.encoding = encoding
                    tab.hasBOM = bom
                    tab.isDirty = true
                    self.wc.tabDidChangeDocument(tab)
                }
            }
        }
    }

    /// Sets the line ending the next save uses. A mixed document is first converted to LF in memory
    /// (one undo step, which also restores "Mixed").
    func setLineEnding(_ tab: Tab, _ ending: LineEnding) {
        guard ending != .mixed, ending != tab.lineEnding, !tab.isLoading else { return }
        guard tab.lineEnding == .mixed else {
            tab.lineEnding = ending
            tab.isDirty = true
            wc.tabDidChangeDocument(tab)
            return
        }
        guard let text = tab.view?.text else { return }
        let full = NSRange(location: 0, length: tab.storage.length)
        let converted = LineEnding.convert(tab.storage.string, to: .lf)
        guard text.shouldChangeText(in: full, replacementString: converted) else { return NSSound.beep() }
        let undo = tab.undoManager
        text.breakUndoCoalescing()
        undo.beginUndoGrouping()
        tab.storage.replaceCharacters(in: full, with: converted)
        text.didChangeText()
        setLineEndingUndoably(tab, ending)
        undo.endUndoGrouping()
        undo.setActionName("Convert Line Endings")
        text.breakUndoCoalescing()
        text.setSelectedRange(SelectionClamp.clamp(text.selectedRange(), length: tab.storage.length))
    }

    /// Sets the ending and registers the inverse, so undo and redo of a conversion restore it.
    private func setLineEndingUndoably(_ tab: Tab, _ ending: LineEnding) {
        let old = tab.lineEnding
        tab.lineEnding = ending
        tab.undoManager.registerUndo(withTarget: tab) { [weak self] tab in
            MainActor.assumeIsolated { self?.setLineEndingUndoably(tab, old) }
        }
        wc.tabDidChangeDocument(tab)
    }

    func encodingMenu(for tab: Tab) -> NSMenu {
        let menu = NSMenu()
        fillEncodingMenu(menu, for: tab)
        return menu
    }

    func lineEndingMenu(for tab: Tab) -> NSMenu {
        let menu = NSMenu()
        fillLineEndingMenu(menu, for: tab)
        return menu
    }

    /// Reopen with / Save with sections: the common encodings, then "More" grouped by script.
    private func fillEncodingMenu(_ menu: NSMenu, for tab: Tab?) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        guard let tab else { return }
        let canReopen = tab.fileURL != nil && !tab.isLoading && !tab.isSaving
        let canConvert = !tab.isLoading

        menu.addItem(.sectionHeader(title: "Reopen with Encoding"))
        for info in EncodingCatalog.common {
            menu.addItem(MenuAction.item(info.name, enabled: canReopen) { [weak self, weak tab] in
                if let tab { self?.reopen(tab, encoding: info.encoding) }
            })
        }
        menu.addItem(.separator())
        menu.addItem(moreItem(enabled: canReopen, checked: nil) { [weak self, weak tab] encoding in
            if let tab { self?.reopen(tab, encoding: encoding) }
        })

        menu.addItem(.separator())
        menu.addItem(.sectionHeader(title: "Save with Encoding"))
        for info in EncodingCatalog.common {
            let isCurrent = tab.encoding == info.encoding
            // UTF-16/32 keep the document's BOM state; the checked item says which it is.
            var title = info.name
            if isCurrent, info.encoding != .utf8, EncodingChange.bom(for: info.encoding, utf8BOM: false) {
                title += tab.hasBOM ? " with BOM" : " without BOM"
            }
            menu.addItem(MenuAction.item(title, checked: isCurrent && !(info.encoding == .utf8 && tab.hasBOM),
                                         enabled: canConvert) { [weak self, weak tab] in
                if let tab { self?.setSaveEncoding(tab, info.encoding) }
            })
            if info.encoding == .utf8 {
                menu.addItem(MenuAction.item(info.name + " with BOM", checked: isCurrent && tab.hasBOM,
                                             enabled: canConvert) { [weak self, weak tab] in
                    if let tab { self?.setSaveEncoding(tab, .utf8, utf8BOM: true) }
                })
            }
        }
        menu.addItem(.separator())
        menu.addItem(moreItem(enabled: canConvert, checked: tab.encoding) { [weak self, weak tab] encoding in
            if let tab { self?.setSaveEncoding(tab, encoding) }
        })
    }

    /// "More": every encoding Foundation supports, grouped by script.
    private func moreItem(enabled: Bool, checked: String.Encoding?,
                          _ choose: @escaping @MainActor (String.Encoding) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: "More", action: nil, keyEquivalent: "")
        item.isEnabled = enabled
        let submenu = NSMenu(title: "More")
        submenu.autoenablesItems = false
        var script: String?
        for info in EncodingCatalog.all {
            if info.script != script {
                if script != nil { submenu.addItem(.separator()) }
                submenu.addItem(.sectionHeader(title: info.script))
                script = info.script
            }
            submenu.addItem(MenuAction.item(info.name, checked: info.encoding == checked) { choose(info.encoding) })
        }
        item.submenu = submenu
        return item
    }

    private func fillLineEndingMenu(_ menu: NSMenu, for tab: Tab?) {
        menu.removeAllItems()
        menu.autoenablesItems = false
        guard let tab else { return }
        if tab.lineEnding == .mixed {
            menu.addItem(MenuAction.item("Mixed (kept as is)", checked: true, enabled: false) {})
            menu.addItem(.separator())
        }
        let titles: [(LineEnding, String)] = [(.lf, "LF (macOS, Unix)"), (.crlf, "CRLF (Windows)"), (.cr, "CR (classic Mac)")]
        for (ending, title) in titles {
            menu.addItem(MenuAction.item(title, checked: tab.lineEnding == ending, enabled: !tab.isLoading) {
                [weak self, weak tab] in
                if let tab { self?.setLineEnding(tab, ending) }
            })
        }
    }

    /// File → Reopen with Encoding… / Save with Encoding…: a sheet with an encoding pop-up.
    func chooseEncoding(for tab: Tab, reopen: Bool) {
        guard !reopen || tab.fileURL != nil else { return }
        var choices: [(encoding: String.Encoding, bom: Bool)] = []
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26), pullsDown: false)
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ encoding: String.Encoding, bom: Bool = false) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.tag = choices.count
            choices.append((encoding, bom))
            menu.addItem(item)
        }
        for info in EncodingCatalog.common {
            add(info.name, info.encoding)
            if !reopen, info.encoding == .utf8 { add(info.name + " with BOM", .utf8, bom: true) }
        }
        var script: String?
        for info in EncodingCatalog.all {
            if info.script != script {
                menu.addItem(.separator())
                let header = NSMenuItem(title: info.script, action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)
                script = info.script
            }
            add(info.name, info.encoding)
        }
        popup.menu = menu
        popup.selectItem(at: 0)
        if let current = choices.firstIndex(where: { $0.encoding == tab.encoding && $0.bom == (tab.hasBOM && $0.encoding == .utf8) }) {
            popup.selectItem(withTag: current)
        }

        let title = reopen ? "Reopen “\(tab.title)” with encoding:" : "Save “\(tab.title)” with encoding:"
        alert(title, info: reopen ? "The file is read again from disk." : "Used the next time you save.",
              buttons: [reopen ? "Reopen" : "Use Encoding", "Cancel"], style: .informational,
              accessory: popup) { [weak self, weak tab, weak popup] choice in
            guard let self, let tab, let popup, choice == 0, self.isOpen(tab) else { return }
            let tag = popup.selectedTag()
            guard choices.indices.contains(tag) else { return }
            let pick = choices[tag]
            // Let this sheet end before the next one (a confirmation or an error) begins.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if reopen { self.reopen(tab, encoding: pick.encoding) }
                    else { self.setSaveEncoding(tab, pick.encoding, utf8BOM: pick.bom) }
                }
            }
        }
    }

    /// Fills File → Encoding and File → Line Endings when they open.
    func attachMenus(in mainMenu: NSMenu?) {
        func find(_ id: NSUserInterfaceItemIdentifier, in menu: NSMenu?) -> NSMenu? {
            for item in menu?.items ?? [] {
                if let submenu = item.submenu {
                    if submenu.identifier == id { return submenu }
                    if let found = find(id, in: submenu) { return found }
                }
            }
            return nil
        }
        find(MenuBuilder.encodingMenuIdentifier, in: mainMenu)?.delegate = self
        find(MenuBuilder.lineEndingMenuIdentifier, in: mainMenu)?.delegate = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let tab = wc.acceptsCommands ? wc.tabs.active : nil
        if menu.identifier == MenuBuilder.encodingMenuIdentifier { fillEncodingMenu(menu, for: tab) }
        if menu.identifier == MenuBuilder.lineEndingMenuIdentifier { fillLineEndingMenu(menu, for: tab) }
    }

    /// These menus have no shortcuts. Without this, AppKit would rebuild them (hundreds of items)
    /// on every key press while looking for key equivalents.
    func menuHasKeyEquivalent(_ menu: NSMenu, for event: NSEvent, target: AutoreleasingUnsafeMutablePointer<AnyObject?>,
                              action: UnsafeMutablePointer<Selector?>) -> Bool {
        false
    }

    // MARK: External changes

    /// Compares the file's stamp with the one last loaded, saved or kept. Clean tab → reload
    /// silently; dirty tab → banner; file gone → banner (after a second look).
    func checkExternalChanges(_ tab: Tab) {
        guard isOpen(tab), let url = tab.fileURL, tab.isLoaded, !tab.isLoading, !tab.isSaving else { return }
        let current = FileIO.stamp(of: url)
        switch ExternalChange.decide(known: tab.diskStamp, current: current, isDirty: tab.isDirty) {
        case .none:
            if tab.banner == .missing { setBanner(nil, on: tab) }   // back, unchanged (e.g. moved back)
        case .reload:
            // A banner means this change already failed to reload: leave it to the user.
            if tab.banner != .changed { reread(tab, encoding: tab.forcedEncoding, silent: true) }
        case .askChanged:
            if tab.banner != .changed { setBanner(.changed, on: tab) }
        case .missing:
            guard tab.banner != .missing, !missingChecks.contains(tab.id) else { return }
            // Some apps save by deleting and then writing: look again before calling it missing.
            missingChecks.insert(tab.id)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak tab] in
                MainActor.assumeIsolated {
                    guard let self, let tab else { return }
                    self.missingChecks.remove(tab.id)
                    guard self.isOpen(tab), let url = tab.fileURL else { return }
                    guard FileIO.stamp(of: url) == nil else { return self.checkExternalChanges(tab) }
                    // The text now exists only here: closing asks first, and hot exit keeps it.
                    tab.isDirty = true
                    self.setBanner(.missing, on: tab)
                }
            }
        }
    }

    @objc private func appDidBecomeActive(_ note: Notification) {
        for tab in wc.tabs.tabs where tab.fileURL != nil { checkExternalChanges(tab) }
    }

    private func setBanner(_ kind: ChangeBanner.Kind?, on tab: Tab) {
        tab.banner = kind
        wc.tabDidChangeDocument(tab)
    }

    private func bannerContent(for tab: Tab) -> ChangeBanner.Content? {
        switch tab.banner {
        case .changed?:
            return ChangeBanner.Content(message: "\(tab.title) changed on disk.", actions: [
                ("Reload", { [weak self, weak tab] in
                    guard let self, let tab else { return }
                    self.reread(tab, encoding: tab.forcedEncoding, silent: false)
                }),
                ("Keep Mine", { [weak self, weak tab] in
                    guard let self, let tab, let url = tab.fileURL else { return }
                    tab.diskStamp = FileIO.stamp(of: url)   // don't ask again for this change
                    self.setBanner(nil, on: tab)
                }),
            ])
        case .missing?:
            return ChangeBanner.Content(message: "\(tab.title) was deleted or moved.", actions: [
                ("Save As…", { [weak self, weak tab] in
                    guard let self, let tab else { return }
                    self.saveAs(tab)
                }),
                ("Close", { [weak self, weak tab] in
                    guard let self, let tab else { return }
                    self.wc.requestClose(tab)
                }),
            ])
        case nil:
            return nil
        }
    }

    private func startWatching(_ tab: Tab) {
        tab.watcher?.stop()
        tab.watcher = nil
        guard let url = tab.fileURL else { return }
        tab.watcher = FileWatcher(url: url) { [weak self, weak tab] in
            MainActor.assumeIsolated {
                guard let self, let tab else { return }
                self.checkExternalChanges(tab)
            }
        }
    }

    // MARK: Sheets

    func alert(_ message: String, info: String = "", buttons: [String] = ["OK"],
               style: NSAlert.Style = .warning, accessory: NSView? = nil,
               completion: (@MainActor (Int) -> Void)? = nil) {
        presentSheet { window in
            let alert = NSAlert()
            alert.messageText = message
            alert.informativeText = info
            alert.alertStyle = style
            alert.accessoryView = accessory
            for title in buttons { alert.addButton(withTitle: title) }
            alert.beginSheetModal(for: window) { response in
                completion?(response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
            }
        }
    }

    /// Presents a sheet now, or after the sheets already up or waiting.
    private func presentSheet(_ present: @escaping @MainActor (NSWindow) -> Void) {
        guard let window = wc.window else { return }
        if !window.isVisible { wc.showWindow(nil) }
        sheetQueue.append(present)
        presentNextSheet()
    }

    private func presentNextSheet() {
        guard let window = wc.window, window.attachedSheet == nil, !sheetQueue.isEmpty else { return }
        sheetQueue.removeFirst()(window)
    }

    @objc private func sheetDidEnd(_ note: Notification) {
        // The ending sheet may still be attached while this is posted.
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.presentNextSheet() }
        }
    }
}
