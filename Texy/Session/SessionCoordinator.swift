import AppKit
import TexyCore

/// Hot exit and session restore (spec §7.2, §7.3). The decisions live in TexyCore (`SessionMapping`,
/// `RestorePlan`, `RestoreOrder`, `SessionPrune`, `LaunchPage`); this applies them to the window's tabs.
///
/// Launch, in two steps:
/// 1. `restore(reopen:)`, before the first frame: reads `session.json` only (with "reopen" off, only its
///    unsaved tabs are restored, `RestoreScope`), adds the restored tabs
///    without their text (titles in the tab strip, read-only and "loading" until filled), and an empty,
///    active launch page.
/// 2. `start(documents:)`, after the first frame: one background pass (`.utility`) reads and decodes the
///    tabs, the previously active one first; only the text install happens on the main thread. Showing a
///    tab that hasn't loaded loads it at once. When the previously active tab is ready and the launch
///    page is untouched, that tab is shown and the page closed.
///
/// While running: dirty text is backed up to `buffers/<id>.txt` 1 s after the last edit
/// (`AutosaveScheduler`), and `session.json` is rewritten 1 s after anything it records changes (at
/// most 3 s after the first unsaved change). Both writes are atomic and off the main thread. At quit,
/// `persistNow()` writes everything synchronously. The bookkeeping is `SessionLedger` (TexyCore).
@MainActor
final class SessionCoordinator {
    private let store: SessionStore
    private let wc: MainWindowController
    private var documents: DocumentController?
    private var scheduler: AutosaveScheduler?

    private var reopen = true
    private var load: SessionLoadResult = .none
    private var pruneAllowed = false
    /// When the `session.json` read at launch was written: buffers newer than that are never pruned.
    private var sessionDateAtLaunch: Date?
    /// The previous session's active tab, kept as active while the launch page is in front.
    private var restoredActiveID: UUID?

    /// Pending records, failed backups, kept buffers and committed "Don't Save" choices.
    private var ledger = SessionLedger()
    private var loadOrder: [UUID] = []
    private var inFlight: Set<UUID> = []
    private var passRunning = false
    /// The tab the launch page gives way to once it has loaded.
    private var switchTarget: UUID?
    /// The restore marker (`RestoreMarker`) may be on disk: found at launch, or written by this run.
    private var restoreMarkerMayExist = false
    private weak var launchPage: Tab?
    private var restoreMessages: [String] = []
    /// A restored text is being installed: its edits and dirty changes are not the user's.
    private var installing = false
    /// The tab being closed is one restore dropped: its buffer (if any) stays.
    private var dropping = false

    private var sessionSave: DispatchWorkItem?
    /// When the oldest change not yet in `session.json` came (uptime seconds).
    private var sessionSaveFirstRequest: TimeInterval?
    private var sessionSaveFailed = false
    private let sessionQueue = DispatchQueue(label: "texy.session.writer", qos: .utility)
    private let loadQueue = DispatchQueue(label: "texy.session.restore", qos: .utility)

    init(store: SessionStore, windowController: MainWindowController) {
        self.store = store
        wc = windowController
    }

    // MARK: Launch

    /// Before the first frame: no buffer or file is read here.
    func restore(reopen: Bool, rememberFrame: Bool) {
        self.reopen = reopen
        var restored: [Tab] = []
        sessionDateAtLaunch = store.sessionModificationDate()
        load = store.loadSession()
        if case let .loaded(snapshot) = load {
            // With "reopen" off, unsaved text still comes back (`RestoreScope`).
            let scope = RestoreScope.decide(snapshot, reopen: reopen, rememberFrame: rememberFrame)
            restored = scope.records.map(placeholder(for:))
            restoredActiveID = scope.activeID
            if scope.restoresFrame, let frame = snapshot.windowFrame { wc.restoreFrame(frame) }
            if let message = scope.message { restoreMessages.append(message) }
        }
        let names = restored.filter { $0.fileURL == nil }.map(\.untitledName)
        let page = wc.makeUntitledTab(name: UntitledName.next(existing: names))
        launchPage = page
        wc.addTabs(restored + [page], activating: page)
        loadOrder = RestoreOrder.order(ids: restored.map(\.id), activeID: restoredActiveID)
        // With "reopen" off the user asked for a fresh start, and after a launch that never finished
        // showing its restored tab the tabs aren't opened: the page stays in front.
        restoreMarkerMayExist = store.restoreMarkerExists()   // one stat
        switch RestoreMarker.decide(reopen: reopen, hasRestoredTabs: !loadOrder.isEmpty,
                                    markerPresent: restoreMarkerMayExist) {
        case .switchToRestored:
            switchTarget = loadOrder.first
        case let .stayOnLaunchPage(message):
            switchTarget = nil
            if let message { restoreMessages.insert(message, at: 0) }
        }
    }

    /// A tab with the record's title, file and format but no text yet.
    private func placeholder(for record: TabRecord) -> Tab {
        let tab = Tab(id: record.id, untitledName: record.untitledName ?? UntitledName.base, isLoaded: false)
        tab.fileURL = SessionMapping.fileURL(of: record)
        tab.encoding = SessionMapping.encoding(of: record)
        tab.hasBOM = record.hasBOM
        tab.lineEnding = record.lineEnding
        tab.diskStamp = record.diskStamp
        tab.savedSelection = SessionMapping.selection(of: record)
        tab.savedScrollY = max(0, record.scrollY)
        tab.isLoading = true   // read-only, with a progress bar, until its text is installed
        if record.isDirty { tab.isDirty = true }   // the dirty dot shows at once
        ledger.pending[record.id] = record
        return tab
    }

    /// After the first frame.
    func start(documents: DocumentController) {
        self.documents = documents
        var setAside: URL?
        if case .unreadable = load { setAside = store.setAsideSession(prefix: "unreadable") }
        pruneAllowed = SessionPrune.allowed(after: load)
        // Text the session can't point to any more: out of `buffers/`, before anything is written
        // there, so no later prune can reach it.
        var recovered: URL?
        if SessionPrune.setAsideBuffers(after: load, bufferFilesExist: store.hasBufferFiles()) {
            recovered = store.setAsideBuffers()
        }

        scheduler = AutosaveScheduler(writer: store) { [weak self] id, result in
            self?.writeFinished(id: id, result: result)
        }
        wc.onTabWillShow = { [weak self] tab in self?.loadNow(tab) }
        wc.onTabTextChange = { [weak self] tab in self?.textDidChange(tab) }
        wc.onTabDirtyChange = { [weak self] tab in self?.dirtyDidChange(tab) }
        wc.onTabClosed = { [weak self] tab in self?.tabClosed(tab) }
        wc.onSessionStateChange = { [weak self] in self?.scheduleSessionSave() }

        // Typed into before now (the first milliseconds): back it up.
        for tab in wc.tabs.tabs where needsBackup(tab) { backUp(tab) }
        if let problem = SessionMessages.loadProblem(load, setAsideTo: setAside, buffersKeptIn: recovered),
           reopen || recovered != nil {
            documents.alert("Your previous session couldn’t be restored.", info: problem)
        }
        if let active = wc.tabs.active { loadNow(active) }   // shown before the hooks existed
        runPass()
        recoverOrphans()
        scheduleSessionSave()
    }

    /// Buffers a crash left out of the session (`SessionPrune.orphans`) come back as dirty
    /// "Recovered" tabs. Found on the restore queue, after the tabs ahead of them in the pass.
    private func recoverOrphans() {
        guard case let .loaded(snapshot) = load, let sessionDate = sessionDateAtLaunch else { return }
        let listed = Set(snapshot.tabs.map(\.id))
        let store = self.store
        loadQueue.async {
            let orphans = SessionPrune.orphans(buffers: store.bufferDates(), listed: listed,
                                               sessionModifiedAtLaunch: sessionDate)
            guard !orphans.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.addRecovered(orphans) }
            }
        }
    }

    private func addRecovered(_ ids: [UUID]) {
        var names = wc.tabs.tabs.filter { $0.fileURL == nil }.map(\.untitledName)
        var recovered: [Tab] = []
        for id in ids where wc.tabs.tab(id: id) == nil {
            let name = UntitledName.next(existing: names, base: SessionPrune.recoveredName)
            names.append(name)
            recovered.append(placeholder(for: SessionPrune.recoveredRecord(id: id, name: name)))
        }
        guard !recovered.isEmpty else { return }
        wc.addTabs(recovered, activating: nil)
        loadOrder += recovered.map(\.id)
        if let message = SessionMessages.recovered(recovered.count) { restoreMessages.append(message) }
        runPass()
        scheduleSessionSave()
    }

    // MARK: Background restore

    /// Loads pending tabs one at a time, in `loadOrder`.
    private func runPass() {
        guard !passRunning else { return }
        guard let id = loadOrder.first(where: { ledger.pending[$0] != nil && !inFlight.contains($0) }) else {
            if inFlight.isEmpty, let summary = SessionMessages.summary(restoreMessages) {
                restoreMessages = []
                wc.statusBar.showMessage(summary)
            }
            return
        }
        passRunning = true
        startLoad(id, on: loadQueue) { [weak self] in
            self?.passRunning = false
            self?.runPass()
        }
    }

    /// A restored tab that hasn't loaded is being shown: load it now, ahead of the background pass.
    private func loadNow(_ tab: Tab) {
        guard documents != nil, ledger.pending[tab.id] != nil, !inFlight.contains(tab.id) else { return }
        startLoad(tab.id, on: .global(qos: .userInitiated)) { [weak self] in self?.runPass() }
    }

    private func startLoad(_ id: UUID, on queue: DispatchQueue, then: @escaping @MainActor () -> Void) {
        guard let record = ledger.pending[id] else { return then() }
        inFlight.insert(id)
        let store = self.store
        let fallback = EncodingCatalog.encoding(settingsName: wc.settings.fallbackEncoding) ?? .windowsCP1252
        queue.async {
            let prepared = Self.prepare(record, store: store, fallback: fallback)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.finishLoad(id, prepared)
                    then()
                }
            }
        }
    }

    private enum Prepared: Sendable {
        case empty
        /// `dirty`: from the buffer (stamp and banner from the record); otherwise from the file.
        case text(LoadedFile, dirty: Bool, banner: RestoreBanner?, allowsBinary: Bool, message: String?)
        case drop(String, bufferUnreadable: Bool)
    }

    /// Off the main thread: reads the buffer and/or the file and decodes it, per `RestorePlan`.
    nonisolated private static func prepare(_ record: TabRecord, store: SessionStore,
                                            fallback: String.Encoding) -> Prepared {
        let url = SessionMapping.fileURL(of: record)
        let current = url.flatMap { FileIO.stamp(of: $0) }
        let buffer = RestorePlan.needsBuffer(record) ? store.readBuffer(id: record.id) : nil
        let bufferUnreadable = RestorePlan.needsBuffer(record) && buffer == nil
        switch RestorePlan.decide(record: record, bufferAvailable: buffer != nil, currentStamp: current) {
        case .empty:
            return .empty
        case let .drop(message):
            return .drop(message, bufferUnreadable: bufferUnreadable)
        case let .buffer(banner):
            // Checked for a line the editor won't display while still UTF-8 (the fast check), then
            // bridged to an NSString here, so the main thread's install copies UTF-16 instead of
            // transcoding UTF-8.
            let overlong = LongLines.overlongRightToLeftLine(in: buffer ?? "")
            let decoded = DecodedFile(text: NSString(string: buffer ?? "") as String,
                                      encoding: SessionMapping.encoding(of: record),
                                      hasBOM: record.hasBOM, lineEnding: record.lineEnding)
            let stamp = record.diskStamp ?? FileStamp(modDate: .distantPast, size: 0)   // replaced by the caller
            var file = LoadedFile(decoded: decoded, stamp: stamp, detection: .fallback)
            file.overlongRightToLeftLine = overlong
            return .text(file, dirty: true, banner: banner, allowsBinary: false, message: nil)
        case let .loadFile(useRecorded, message):
            guard let url else { return .drop(message ?? "", bufferUnreadable: bufferUnreadable) }
            let title = SessionMapping.title(of: record)
            var allowsBinary = false
            var result: Result<LoadedFile, FileIOError>
            if useRecorded {
                // Unchanged: decode as it was shown; if that fails, detect. It was open in Texy, so a
                // binary-looking file was accepted then.
                result = load(url, fallback: fallback, force: SessionMapping.encoding(of: record), allowBinary: false)
                if case .failure = result { result = load(url, fallback: fallback, force: nil, allowBinary: false) }
                if case .failure(.binary) = result {
                    allowsBinary = true
                    result = load(url, fallback: fallback, force: nil, allowBinary: true)
                }
            } else {
                result = load(url, fallback: fallback, force: nil, allowBinary: false)
            }
            switch result {
            case var .success(loaded):
                loaded.overlongRightToLeftLine = LongLines.overlongRightToLeftLine(in: loaded.decoded.text)
                loaded.decoded.text = NSString(string: loaded.decoded.text) as String
                return .text(loaded, dirty: false, banner: nil, allowsBinary: allowsBinary, message: message)
            case let .failure(error):
                return .drop("“\(title)” couldn’t be reopened: \(reason(error))", bufferUnreadable: bufferUnreadable)
            }
        }
    }

    nonisolated private static func load(_ url: URL, fallback: String.Encoding, force: String.Encoding?,
                                         allowBinary: Bool) -> Result<LoadedFile, FileIOError> {
        do {
            return .success(try FileIO.load(url, fallback: fallback, forceEncoding: force, allowBinary: allowBinary))
        } catch {
            return .failure(error)
        }
    }

    nonisolated private static func reason(_ error: FileIOError) -> String {
        switch error {
        case .binary: return "it now looks like a binary file."
        case let .tooLarge(bytes): return "it is too large (\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)))."
        case .notFound, .fileMissing: return "it no longer exists."
        case let .readFailed(r), let .writeFailed(r): return r
        }
    }

    /// On the main thread: installs the text, or drops the tab.
    private func finishLoad(_ id: UUID, _ prepared: Prepared) {
        inFlight.remove(id)
        guard let tab = wc.tabs.tab(id: id), let record = ledger.pending.removeValue(forKey: id),
              let documents else { return }   // closed meanwhile
        switch prepared {
        case .empty:
            tab.isLoading = false
            tab.isLoaded = true
            wc.tabDidChangeDocument(tab)
        case let .drop(message, bufferUnreadable):
            if bufferUnreadable { ledger.keepBuffers.insert(id) }
            if !message.isEmpty { restoreMessages.append(message) }
            dropping = true
            wc.close(tab)
            dropping = false
            if switchTarget == id { advanceSwitchTarget() }
            return
        case let .text(loaded, dirty, banner, allowsBinary, message):
            if let message { restoreMessages.append(message) }
            if RestorePlan.needsBuffer(record) && !dirty { ledger.keepBuffers.insert(id) }   // buffer was unreadable
            installing = true
            tab.allowsBinary = allowsBinary
            documents.installRestored(loaded, in: tab, selection: SessionMapping.selection(of: record),
                                      scrollY: CGFloat(record.scrollY))
            if dirty {
                let kind: ChangeBanner.Kind? = switch banner {
                case .changed?: .changed
                case .missing?: .missing
                case nil: nil
                }
                documents.markRestoredDirty(tab, stamp: record.diskStamp, banner: kind)
                // Unsaved text that isn't displayed (found by the install): its buffer stays, whatever
                // happens to the tab.
                if tab.rightToLeftLineLength != nil { ledger.keepBuffers.insert(id) }
            }
            installing = false
        }
        if switchTarget == id { switchFromLaunchPage(to: tab) }
    }

    /// The tab the launch page gave way to was dropped: the next restored tab takes its place.
    private func advanceSwitchTarget() {
        switchTarget = loadOrder.first { id in wc.tabs.tab(id: id) != nil }
        guard let id = switchTarget, ledger.pending[id] == nil, let tab = wc.tabs.tab(id: id) else { return }
        switchFromLaunchPage(to: tab)   // already loaded (it was shown)
    }

    private func switchFromLaunchPage(to tab: Tab) {
        switchTarget = nil
        let page = launchPage
        let open = page.map { wc.tabs.tab(id: $0.id) === $0 } ?? false
        // Keystrokes or clicks still waiting in the event queue (the main thread was busy installing
        // text) were meant for the page: switching now would send them to the restored tab.
        let used = page.map { $0.isTouched || $0.storage.length > 0 || $0.isDirty || $0.undoManager.canUndo } ?? true
        let touched = used || Self.userInputPending()
        switch LaunchPage.decide(pageOpen: open, pageTouched: touched, pageActive: wc.tabs.active === page) {
        case .switchToRestored:
            // If showing the tab hangs and Texy is force-quit, the next launch finds the marker and
            // leaves the page in front. Removed once the main thread is back, a few seconds later.
            try? store.markRestoreInProgress()
            restoreMarkerMayExist = true
            wc.tabs.activate(tab)
            if let page { wc.close(page) }
            DispatchQueue.main.asyncAfter(deadline: .now() + RestoreMarker.clearDelay) { [weak self] in
                MainActor.assumeIsolated { self?.clearRestoreMarker() }
            }
        case .closePage:
            if let page { wc.close(page) }
        case .keep, .nothing:
            break
        }
    }

    private func clearRestoreMarker() {
        guard restoreMarkerMayExist else { return }
        restoreMarkerMayExist = false
        store.clearRestoreMarker()
    }

    private static func userInputPending() -> Bool {
        NSApp.nextEvent(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown],
                        until: .distantPast, inMode: .default, dequeue: false) != nil
    }

    // MARK: Autosave

    private func entry(_ tab: Tab, viewState: Bool = true) -> SessionEntry {
        SessionEntry(state: state(of: tab, viewState: viewState), isLoaded: tab.isLoaded,
                     isLaunchPage: tab === launchPage)
    }

    /// Per keystroke: no view state needed.
    private func needsBackup(_ tab: Tab) -> Bool { ledger.needsBackup(entry(tab, viewState: false)) }

    private func backUp(_ tab: Tab) {
        let storage = tab.storage
        scheduler?.bufferDidChange(id: tab.id) { storage.string }
    }

    /// Every edit of a tab's text (from its storage delegate).
    func textDidChange(_ tab: Tab) {
        guard !installing else { return }
        tab.isTouched = true
        ledger.edited(tab.id)   // a "Don't Save" from an earlier quit review no longer applies
        // A first keystroke in a clean tab is picked up by `dirtyDidChange` when its undo group closes.
        if needsBackup(tab) { backUp(tab) }
    }

    private func dirtyDidChange(_ tab: Tab) {
        guard !installing, tab.isLoaded else { return }
        ledger.edited(tab.id)
        if needsBackup(tab) { backUp(tab) } else { tabBecameClean(tab) }
    }

    /// Saved, reverted or undone to the saved text: the buffer is no longer needed.
    func tabBecameClean(_ tab: Tab) {
        scheduler?.cancel(id: tab.id)
        ledger.bufferNoLongerNeeded(tab.id, buffers: store)
    }

    func tabClosed(_ tab: Tab) {
        ledger.pending.removeValue(forKey: tab.id)
        if launchPage === tab { launchPage = nil }
        if dropping { return }
        tabBecameClean(tab)
        if switchTarget == tab.id { advanceSwitchTarget() }
    }

    private func writeFinished(id: UUID, result: Result<Void, Error>) {
        guard let tab = wc.tabs.tab(id: id) else { return }
        switch result {
        case .success:
            ledger.unbacked.remove(id)
            scheduleSessionSave()   // also records the caret after typing
        case let .failure(error):
            // The text isn't safe on disk: the tab stays dirty, and quitting asks about it.
            if ledger.unbacked.insert(id).inserted {
                wc.statusBar.showMessage(SessionMessages.backupFailed(title: tab.title, error: error))
            }
        }
    }

    // MARK: session.json

    /// `SessionSaveTiming`: 1 s after the last change, at most 3 s after the first unsaved one.
    private func scheduleSessionSave() {
        guard scheduler != nil else { return }
        sessionSave?.cancel()
        let now = ProcessInfo.processInfo.systemUptime
        let first = sessionSaveFirstRequest ?? now
        sessionSaveFirstRequest = first
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.saveSessionInBackground() }
        }
        sessionSave = work
        DispatchQueue.main.asyncAfter(deadline: .now() + SessionSaveTiming.delay(now: now, firstRequest: first),
                                      execute: work)
    }

    private func cancelSessionSave() {
        sessionSave?.cancel()
        sessionSave = nil
        sessionSaveFirstRequest = nil
    }

    private func saveSessionInBackground() {
        sessionSave = nil
        sessionSaveFirstRequest = nil
        let snapshot = makeSnapshot(wc.tabs.tabs.map { entry($0) })
        let store = self.store
        sessionQueue.async {
            let result = Result { try store.saveSession(snapshot) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.sessionSaveFinished(result) }
            }
        }
    }

    private func sessionSaveFinished(_ result: Result<Void, Error>) {
        switch result {
        case .success:
            sessionSaveFailed = false
        case let .failure(error):
            if !sessionSaveFailed {
                wc.statusBar.showMessage("Couldn’t save the session: \(error.localizedDescription)")
            }
            sessionSaveFailed = true
        }
    }

    private func state(of tab: Tab, viewState: Bool = true) -> TabState {
        let view = viewState ? tab.view : nil
        let selection = view?.text.selectedRange() ?? tab.savedSelection
        let scrollY = view.map { Double($0.scroll.contentView.bounds.origin.y) } ?? Double(tab.savedScrollY)
        return TabState(id: tab.id, fileURL: tab.fileURL, untitledName: tab.untitledName, isDirty: tab.isDirty,
                        hasText: tab.storage.length > 0, encoding: tab.encoding, hasBOM: tab.hasBOM,
                        lineEnding: tab.lineEnding, selection: selection, scrollY: scrollY, diskStamp: tab.diskStamp)
    }

    private func makeSnapshot(_ entries: [SessionEntry]) -> SessionSnapshot {
        let records = ledger.records(entries)
        let ids = Set(records.map(\.id))
        var activeID = wc.tabs.active?.id
        if activeID.map({ !ids.contains($0) }) ?? true {
            activeID = restoredActiveID.flatMap { ids.contains($0) ? $0 : nil }
        }
        return SessionSnapshot(tabs: records, activeTabID: activeID, windowFrame: wc.frameDescription)
    }

    // MARK: Quit

    /// Writes every pending buffer and `session.json` synchronously. Returns the dirty tabs whose
    /// text could not be written (or all of them, if `session.json` couldn't be): quitting must ask
    /// about those.
    @discardableResult
    func persistNow() -> [Tab] {
        guard let scheduler else { return [] }
        scheduler.flushAllSync()   // reports every write's result through `writeFinished`
        cancelSessionSave()
        let entries = wc.tabs.tabs.map { entry($0) }
        let snapshot = makeSnapshot(entries)
        sessionQueue.sync {}   // an older background write must not land after this one
        let saved: Bool
        do {
            try store.saveSession(snapshot)
            saved = true
        } catch {
            sessionSaveFailed = true
            saved = false
        }
        if saved, pruneAllowed, let sessionDateAtLaunch {
            store.pruneBuffers(keeping: ledger.pruneKeeping(openTabs: entries.map(\.id)),
                               sessionModifiedAtLaunch: sessionDateAtLaunch)
        }
        clearRestoreMarker()   // quitting normally: nothing hung
        let unsafe = Set(ledger.unsafe(entries, sessionSaved: saved))
        return wc.tabs.tabs.filter { unsafe.contains($0.id) }
    }

    /// The classic "Save changes?" prompt for each tab in turn (hot exit couldn't keep their text).
    /// `completion(true)` when every tab was saved or discarded; false on Cancel or a failed save.
    /// "Don't Save" choices take effect only when the whole review succeeds: on Cancel every tab,
    /// and its buffer, stays exactly as it was.
    func reviewBeforeQuit(_ tabs: ArraySlice<Tab>, completion: @escaping @MainActor (Bool) -> Void) {
        review(tabs, QuitReview()) { [weak self] review in
            guard let self else { return completion(false) }
            if !review.isCancelled { for id in review.dontSave { self.scheduler?.cancel(id: id) } }
            completion(self.ledger.finish(review, buffers: self.store))
        }
    }

    /// Asks about each tab `SessionLedger.needsReview` still counts (the rule `atRisk` uses), until
    /// the last one or a Cancel.
    private func review(_ tabs: ArraySlice<Tab>, _ decisions: QuitReview,
                        completion: @escaping @MainActor (QuitReview) -> Void) {
        guard let tab = tabs.first, !decisions.isCancelled else { return completion(decisions) }
        guard wc.tabs.tab(id: tab.id) === tab, ledger.needsReview(entry(tab, viewState: false)) else {
            return review(tabs.dropFirst(), decisions, completion: completion)
        }
        wc.promptToSave(tab) { [weak self] decision in
            var decisions = decisions
            guard let self else {
                decisions.record(.cancel, for: tab.id)
                return completion(decisions)
            }
            switch decision {
            case .saved:
                // Edited meanwhile: ask again.
                if self.ledger.needsReview(self.entry(tab, viewState: false)) {
                    return self.review(tabs, decisions, completion: completion)
                }
                decisions.record(.saved, for: tab.id)
            case .discarded:
                decisions.record(.dontSave, for: tab.id)
            case .cancelled:
                decisions.record(.cancel, for: tab.id)
            }
            self.review(tabs.dropFirst(), decisions, completion: completion)
        }
    }
}
