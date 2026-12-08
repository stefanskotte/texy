import AppKit
import TexyCore

/// The agent bar (spec 7.6). Created on the first agent command, never at launch; the Keychain is
/// read only when an instruction is submitted (not at launch, not when the bar opens).
///
/// One run at a time. While it streams, its tab is locked (read-only, undo off), the output goes
/// into `AgentPreviewView` over the editor, and the document is untouched. Only a `.succeeded` run
/// is applied, as one undo group, after `AgentApplyPlan` confirms the target is unchanged.
///
/// The run is tied to its tab: switching to another tab, closing the tab or the window, and quitting
/// all cancel it (`AgentRun` never cancels itself). Cancelling leaves the document as it was.
@MainActor
final class AgentController {
    private unowned let wc: MainWindowController
    private let store: SecretStoring
    private let historyURL: URL
    private lazy var history = AgentHistory(url: historyURL)
    private var cursor: AgentHistoryCursor?

    private var bar: AgentBarView?
    private var preview: AgentPreviewView?
    /// The tab a preview belongs to: the running tab, or the tab of a kept (unapplied) result.
    private weak var previewTab: Tab?

    private struct Active {
        let run: AgentRun
        let tab: Tab
        let target: AgentTarget
        let instruction: String
    }
    private var active: Active?
    private var streamUpdatePending = false
    /// Action of the bar's button for the current message.
    private var barAction: (() -> Void)?
    /// Opens Settings → Agent (set by the app delegate).
    var openAgentSettings: (() -> Void)?

    init(windowController: MainWindowController, store: SecretStoring, historyURL: URL) {
        wc = windowController
        self.store = store
        self.historyURL = historyURL
    }

    var isRunning: Bool { active != nil }
    /// ⌘. / Esc have something to do: a run, or a kept result to close.
    var canCancel: Bool { active != nil || preview != nil }

    // MARK: Commands

    /// ⌘K: shows the bar and focuses it.
    func open() {
        guard wc.editorAvailable, let window = wc.window else { return NSSound.beep() }
        let bar = self.bar ?? makeBar()
        let agent = wc.settings.agent
        bar.setModel(name: AgentText.modelName(agent.model), id: agent.model)
        bar.appearance = wc.statusBar.appearance
        bar.backgroundColor = wc.statusBar.backgroundColor
        if bar.superview == nil || bar.isHiddenOrHasHiddenAncestor {
            wc.setAgentBar(bar, height: AgentBarView.height)
        }
        cursor = nil
        window.makeFirstResponder(bar.field)
        bar.field.currentEditor()?.selectAll(nil)
    }

    /// ⌘⌥K: the most recent instruction, against the current selection.
    func repeatLast() {
        guard !isRunning else { return NSSound.beep() }
        guard let last = history.items.first else {
            open()
            bar?.showMessage("No previous instruction.")
            return
        }
        open()
        if let editor = bar?.field.currentEditor() { editor.string = last } else { bar?.field.stringValue = last }
        submit(last)
    }

    /// Agent → Set API Key…
    func setAPIKey() {
        guard let window = wc.window else { return }
        APIKeySheet.present(on: window, store: store, reason: nil) { [weak self] saved in
            if saved { self?.bar?.showMessage("API key saved.") }
        }
    }

    /// ⌘. or Esc: cancels the run, or closes a kept result.
    func cancel() {
        if let active {
            active.run.cancel()   // reports .failed(.cancelled) synchronously: see runDidChange
        } else if preview != nil {
            removePreview()
            bar?.showMessage(nil)
        }
    }

    // MARK: Lifecycle (from MainWindowController / AppDelegate)

    /// Runs are tied to their tab: showing another tab cancels it.
    func activeTabWillChange(to tab: Tab?) {
        if let active, active.tab !== tab { cancel(reason: "Cancelled: switched tabs.") }
        if preview != nil, previewTab !== tab { removePreview() }
    }

    func tabWillClose(_ tab: Tab) {
        if let active, active.tab === tab { cancel(reason: "Cancelled: the tab was closed.") }
        if previewTab === tab { removePreview() }
    }

    func windowWillClose() {
        if active != nil { cancel(reason: "Cancelled: the window was closed.") }
        removePreview()
        hideBar(focusEditor: false)
    }

    /// App quit: nothing is applied after this.
    func shutdown() {
        active?.run.cancel()
    }

    private func cancel(reason: String) {
        guard let active else { return }
        active.run.cancel()
        show(reason)
        wc.statusBar.showMessage(reason)
    }

    // MARK: Submit

    func submit(_ raw: String) {
        let instruction = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty, !isRunning, let bar else { return NSSound.beep() }
        guard wc.acceptsCommands, let tab = wc.tabs.active, let text = tab.view?.text else { return NSSound.beep() }
        cursor = nil
        removePreview()

        let target: AgentTarget
        switch AgentTarget.pick(text: tab.storage.mutableString, selections: text.selectedRanges.map(\.rangeValue),
                                isLoading: tab.isLoading || !tab.isLoaded) {
        case let .success(t): target = t
        case let .failure(refusal): return show(refusal.message)
        }

        // The first Keychain access of the session happens here, never earlier.
        let key: String?
        do {
            key = try store.read()
        } catch {
            return show("Couldn’t read the API key from the Keychain: \(error.localizedDescription)",
                        action: setKeyAction)
        }
        guard let key, !key.isEmpty else {
            // The sheet asks for the key right here; Settings → Agent manages it later.
            show("No API key.", action: setKeyAction)
            guard let window = wc.window else { return }
            APIKeySheet.present(on: window, store: store, reason: "Texy needs an Anthropic API key to use the agent.") {
                [weak self] saved in
                guard saved, let self else { return }
                self.show(nil)
                self.submit(instruction)
            }
            return
        }

        let settings = wc.settings.agent
        // Same budget for the size guard and the provider's max_tokens (`AgentLimits`).
        let provider = ClaudeProvider(apiKey: { key }, settings: settings)
        let run = AgentRun(provider: provider, text: target.original, instruction: instruction,
                           context: target.context(fileName: tab.fileURL?.lastPathComponent),
                           maxOutputTokens: AgentLimits.maxOutputTokens(settings))
        active = Active(run: run, tab: tab, target: target, instruction: instruction)

        tab.isAgentLocked = true
        wc.applyEditability(tab)
        showPreview(for: tab, text: text,
                    header: AgentText.previewHeader(model: AgentText.modelName(settings.model), isSelection: target.isSelection))
        show(nil)
        bar.setRunning(true)
        wc.statusBar.setAgentStatus(AgentText.status(previewBytes: 0))

        run.onChange = { [weak self, weak run] state in
            guard let self, let run else { return }
            self.runDidChange(run, state)
        }
        run.start()   // may fail synchronously (too large): handled in runDidChange
    }

    private func runDidChange(_ run: AgentRun, _ state: AgentRun.State) {
        guard let current = active, current.run === run else { return }
        switch state {
        case .idle:
            return
        case .streaming:
            scheduleStreamUpdate()
            return
        case .succeeded, .failed:
            break
        }
        // Terminal: unlock first (shouldChangeText refuses a non-editable view; undo must be back on).
        active = nil
        current.tab.isAgentLocked = false
        wc.applyEditability(current.tab)
        bar?.setRunning(false)
        wc.statusBar.setAgentStatus(nil)
        if AgentHistoryPolicy.shouldRecord(state) { history.add(current.instruction) }

        switch state {
        case let .succeeded(result):
            apply(result, for: current)
        case let .failed(error):
            removePreview()
            if bar?.isHiddenOrHasHiddenAncestor == false {
                show(error.userMessage, action: AgentHistoryPolicy.offersSetAPIKey(error) ? setKeyAction
                        : Self.pointsToSettings(error) ? settingsAction : nil)
            }
            if error != .cancelled || current.tab === wc.tabs.active { wc.statusBar.showMessage(error.userMessage) }
        case .idle, .streaming:
            break
        }
    }

    /// The only place the document changes: one replacement, one undo group, after the target was
    /// checked again. A changed target keeps the result in the preview for copying.
    private func apply(_ result: String, for run: Active) {
        let tab = run.tab
        guard wc.tabs.tab(id: tab.id) != nil, let text = tab.view?.text else { return removePreview() }
        switch AgentApplyPlan.make(target: run.target, current: tab.storage.mutableString, result: result,
                                   lineEnding: tab.lineEnding) {
        case .targetChanged:
            preview?.showResult(result, message: AgentText.targetChanged)
            show(AgentText.targetChanged)
            wc.statusBar.showMessage(AgentText.targetChanged)
        case .unchanged:
            removePreview()
            show(AgentText.noChanges)
        case let .replace(range, replacement, selection):
            removePreview()
            // Same sequence as Convert Line Endings (Task 12): one top-level undo group, not merged
            // with typing before or after it.
            text.breakUndoCoalescing()
            guard text.shouldChangeText(in: range, replacementString: replacement) else {
                // Not expected (the view was just unlocked); keep the result rather than lose it.
                showKeptResult(result, tab: tab, text: text)
                return
            }
            let undo = tab.undoManager
            undo.beginUndoGrouping()
            tab.storage.replaceCharacters(in: range, with: replacement)
            text.didChangeText()
            var newSelection = selection
            var endingMessage: String?
            if tab.lineEnding == .mixed {
                // The output took the target's dominant ending; the document may no longer be mixed.
                endingMessage = AgentText.lineEndingMessage(AgentLineEndings.dominant(in: run.target.original))
                let fix = AgentLineEndings.afterApply(document: tab.storage.string, selection: selection)
                var rewritten = fix.normalized == nil
                if let normalized = fix.normalized {
                    let full = NSRange(location: 0, length: tab.storage.length)
                    if text.shouldChangeText(in: full, replacementString: normalized) {
                        tab.storage.replaceCharacters(in: full, with: normalized)
                        text.didChangeText()
                        rewritten = true
                    }
                }
                if rewritten, fix.ending != .mixed {
                    setLineEndingUndoably(tab, fix.ending)
                    newSelection = fix.selection
                }
            }
            undo.endUndoGrouping()
            undo.setActionName(AgentText.undoActionName(run.instruction))
            text.breakUndoCoalescing()
            text.setSelectedRange(newSelection)
            text.scrollRangeToVisible(newSelection)
            hideBar(focusEditor: true)
            if let endingMessage { wc.statusBar.showMessage(endingMessage) }
        }
    }

    /// Sets the tab's line ending and registers the inverse, so undo and redo of an agent result in a
    /// mixed document restore it (as Convert Line Endings does in `DocumentController`).
    private func setLineEndingUndoably(_ tab: Tab, _ ending: LineEnding) {
        let old = tab.lineEnding
        tab.lineEnding = ending
        tab.undoManager.registerUndo(withTarget: tab) { [weak self] tab in
            MainActor.assumeIsolated { self?.setLineEndingUndoably(tab, old) }
        }
        wc.tabDidChangeDocument(tab)
    }

    private func showKeptResult(_ result: String, tab: Tab, text: EditorTextView) {
        if preview == nil { showPreview(for: tab, text: text, header: "") }
        preview?.showResult(result, message: AgentText.targetChanged)
        show(AgentText.targetChanged)
    }

    // MARK: Streaming preview

    /// Deltas arrive many times per frame: one preview and status update per run-loop turn.
    private func scheduleStreamUpdate() {
        guard !streamUpdatePending else { return }
        streamUpdatePending = true
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.streamUpdatePending = false
                guard let active = self.active, case let .streaming(text) = active.run.state else { return }
                self.preview?.showStreaming(text)
                self.wc.statusBar.setAgentStatus(AgentText.status(previewBytes: text.utf8.count))
            }
        }
    }

    private func showPreview(for tab: Tab, text: EditorTextView, header: String) {
        removePreview()
        let container = wc.editorContainer
        let view = AgentPreviewView(frame: container.bounds, font: text.font ?? .monospacedSystemFont(ofSize: 13, weight: .regular),
                                    textColor: text.textColor ?? .textColor, backgroundColor: text.backgroundColor)
        view.autoresizingMask = [.width, .height]
        view.setHeader(header)
        view.onCancel = { [weak self] in self?.escape() }
        container.addSubview(view, positioned: .above, relativeTo: nil)
        preview = view
        previewTab = tab
    }

    private func removePreview() {
        preview?.removeFromSuperview()
        preview = nil
        previewTab = nil
    }

    // MARK: Bar

    private func makeBar() -> AgentBarView {
        let bar = AgentBarView(frame: NSRect(x: 0, y: 0, width: wc.editorContainer.bounds.width, height: AgentBarView.height))
        bar.onSubmit = { [weak self] text in self?.submit(text) }
        bar.onEscape = { [weak self] in self?.escape() }
        bar.onHistory = { [weak self] older, current in
            guard let self else { return nil }
            var cursor = self.cursor ?? AgentHistoryCursor(items: self.history.items)
            defer { self.cursor = cursor }
            return older ? cursor.older(current: current) : cursor.newer()
        }
        bar.onAction = { [weak self] in self?.barAction?() }
        self.bar = bar
        return bar
    }

    /// Esc: cancel a run, else close a kept result, else hide the bar.
    private func escape() {
        if canCancel { cancel() } else { hideBar(focusEditor: true) }
    }

    private func hideBar(focusEditor: Bool) {
        guard let bar, bar.superview != nil, !bar.isHiddenOrHasHiddenAncestor else { return }
        show(nil)
        wc.setAgentBar(nil, height: 0)
        if focusEditor, let text = wc.activeTextView { wc.window?.makeFirstResponder(text) }
    }

    private struct BarAction {
        let title: String
        let perform: () -> Void
    }

    /// "Model not found. Pick another model in Settings > Agent." gets a button that goes there.
    private static func pointsToSettings(_ error: AgentError) -> Bool {
        if case .http(status: 404, _, _) = error { return true }
        return false
    }

    private var settingsAction: BarAction {
        BarAction(title: "Agent Settings…") { [weak self] in self?.openAgentSettings?() }
    }

    private var setKeyAction: BarAction {
        BarAction(title: "Set API Key…") { [weak self] in self?.setAPIKey() }
    }

    private func show(_ message: String?, action: BarAction? = nil) {
        barAction = action?.perform
        bar?.showMessage(message, action: action?.title)
    }
}
