import AppKit
import QuartzCore
import TexyCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: MainWindowController?
    private var settings = Settings()
    private var appearanceObservation: NSKeyValueObservation?
    private let router = CommandRouter()
    private var documentController: DocumentController?
    private var session: SessionCoordinator?
    /// Created on the first agent command (spec 7.2: nothing of the agent at launch).
    private var agent: AgentController?
    /// Files to open that arrived before the first frame (Finder, Dock, `open -a Texy file`).
    private var pendingOpenURLs: [URL] = []

    // Keybindings: loaded and watched after the first frame.
    private var keybindingsFile: ConfigFile<[KeyBindingEntry]>?
    private var keymap = Keymap.resolve(catalog: CommandCatalog.all, user: [])
    private var keybindingsStamp: FileStamp?
    private var keybindingsWatcher: FileWatcher?
    private var supportWatcher: FileWatcher?
    private var reportedKeymapProblem: String?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let theme = ThemeApplier.resolve(name: settings.theme)
        let controller = MainWindowController(settings: settings, theme: theme)
        windowController = controller
        // Reads session.json only: the restored tabs show their titles, and an empty page is in front.
        let session = SessionCoordinator(store: SessionStore(root: Self.supportDirectory), windowController: controller)
        self.session = session
        session.restore(reopen: settings.reopenSessionOnLaunch)
        guard let text = controller.activeTextView, let window = controller.window else {
            preconditionFailure("the first tab must have an editor")   // never wait forever in --measure-startup
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // Menus, keybindings and the appearance observer are not needed for the first frame.
        StartupMetrics.stopAfterFirstFrame(hasDrawn: { text.hasDrawn }, afterFrame: { [weak self] in
            self?.finishLaunchingAfterFirstFrame()
        })
    }

    private func finishLaunchingAfterFirstFrame() {
        if let controller = windowController { documentController = DocumentController(windowController: controller) }
        if let documentController { session?.start(documents: documentController) }
        installHandlers()
        loadKeybindings()
        NSApp.mainMenu = MenuBuilder.build(catalog: CommandCatalog.all, keymap: keymap, target: router)
        documentController?.attachMenus(in: NSApp.mainMenu)
        #if DEBUG
        NSApp.mainMenu?.addItem(makeDebugMenuItem())
        #endif
        reportKeymapProblems()
        watchKeybindings()
        appearanceObservation = ThemeApplier.observeSystemAppearance { [weak self] in
            self?.applyTheme()
        }
        applyTheme()   // in case the appearance changed between launch and now
        if !pendingOpenURLs.isEmpty {
            documentController?.open(urls: pendingOpenURLs)
            pendingOpenURLs = []
        }
    }

    /// Finder (double-click, Open With), a drop on the Dock icon, and `open -a Texy file`.
    func application(_ application: NSApplication, open urls: [URL]) {
        if let documentController {
            documentController.open(urls: urls)
        } else {
            pendingOpenURLs += urls   // before the first frame: opened right after it
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        agent?.shutdown()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Hot exit: every tab's text and the session are written, and Texy quits without asking. Only a
    /// tab whose text couldn't be written (support folder unwritable, disk full) gets the classic
    /// "Save changes?" prompt.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let session else { return .terminateNow }
        let atRisk = session.persistNow()
        guard !atRisk.isEmpty else { return .terminateNow }
        guard let wc = windowController, wc.window?.attachedSheet == nil else {
            NSSound.beep()
            windowController?.statusBar.showMessage(
                "Unsaved text couldn’t be backed up. Close the open dialog, then quit again to review it.")
            return .terminateCancel
        }
        session.reviewBeforeQuit(atRisk[...]) { [weak self] ok in
            if ok { self?.session?.persistNow() }
            NSApp.reply(toApplicationShouldTerminate: ok)
        }
        return .terminateLater
    }

    /// Dock click with the window closed: show it again (its tabs are kept).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { windowController?.showWindow(nil) }
        return true
    }

    private func applyTheme() {
        windowController?.apply(theme: ThemeApplier.resolve(name: settings.theme))
    }

    // MARK: Commands

    /// The agent bar's controller, created on first use.
    private func agentController() -> AgentController? {
        if let agent { return agent }
        guard let wc = windowController else { return nil }
        let created = AgentController(windowController: wc, store: KeychainSecretStore(),
                                      historyURL: Self.supportDirectory.appending(path: "agent-history.json"))
        wc.agent = created
        agent = created
        return created
    }

    /// Handlers for the implemented commands. Commands of later tasks (settings: Task 15, updates)
    /// have no handler yet, so their items are disabled.
    private func installHandlers() {
        var h: [CommandID: () -> Void] = [:]
        var enabled: [CommandID: () -> Bool] = [:]

        h[.appAbout] = {
            NSApp.orderFrontStandardAboutPanel(options: [
                .credits: NSAttributedString(string: "Texy — because it is.",
                                             attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]),
            ])
        }

        h[.fileNew] = { [weak self] in
            guard let self, let wc = self.windowController, wc.window?.attachedSheet == nil else { return }
            wc.showWindow(nil)   // also brings back a window closed with its close button
            wc.newTab()
        }
        enabled[.fileNew] = { [weak self] in self?.windowController?.window?.attachedSheet == nil }
        // Opening and saving (DocumentController).
        h[.fileOpen] = { [weak self] in
            guard let self, let wc = self.windowController, wc.window?.attachedSheet == nil else { return }
            self.documentController?.showOpenPanel()
        }
        enabled[.fileOpen] = { [weak self] in self?.windowController?.window?.attachedSheet == nil }
        func document(_ id: CommandID, when: @escaping (Tab) -> Bool = { _ in true },
                      _ body: @escaping (DocumentController, Tab) -> Void) {
            h[id] = { [weak self] in
                guard let self, let wc = self.windowController, wc.acceptsCommands, let tab = wc.tabs.active,
                      let dc = self.documentController, when(tab) else { return }
                body(dc, tab)
            }
            enabled[id] = { [weak self] in
                guard let wc = self?.windowController, wc.acceptsCommands, let tab = wc.tabs.active else { return false }
                return when(tab)
            }
        }
        let idle: (Tab) -> Bool = { !$0.isLoading && !$0.isSaving }
        document(.fileSave, when: idle) { $0.save($1) }
        document(.fileSaveAs, when: idle) { $0.saveAs($1) }
        document(.fileRevert, when: { $0.fileURL != nil && idle($0) }) { $0.revert($1) }
        document(.fileReopenWithEncoding, when: { $0.fileURL != nil && idle($0) }) { $0.chooseEncoding(for: $1, reopen: true) }
        document(.fileSaveWithEncoding, when: { !$0.isLoading }) { $0.chooseEncoding(for: $1, reopen: false) }
        h[.fileSaveAll] = { [weak self] in
            guard let wc = self?.windowController, wc.acceptsCommands else { return }
            self?.documentController?.saveAll()
        }
        enabled[.fileSaveAll] = { [weak self] in
            guard let wc = self?.windowController, wc.acceptsCommands else { return false }
            return wc.tabs.tabs.contains { $0.isDirty }
        }

        h[.fileClose] = { [weak self] in
            guard let wc = self?.windowController, wc.acceptsCommands, let tab = wc.tabs.active else { return }
            wc.requestClose(tab)
        }
        enabled[.fileClose] = { [weak self] in self?.windowController?.acceptsCommands ?? false }

        // Line commands act on the active editor.
        func editor(_ id: CommandID, _ body: @escaping (EditorTextView) -> Void) {
            h[id] = { [weak self] in
                guard let wc = self?.windowController, wc.editorAvailable, let text = wc.activeTextView else { return }
                body(text)
            }
            enabled[id] = { [weak self] in self?.windowController?.editorAvailable ?? false }
        }
        editor(.lineDuplicate) { $0.duplicateLine() }
        editor(.lineDelete) { $0.deleteLine() }
        editor(.lineMoveUp) { $0.moveLine(up: true) }
        editor(.lineMoveDown) { $0.moveLine(up: false) }
        editor(.editIndent) { $0.indent() }
        editor(.editOutdent) { $0.outdent() }
        h[.gotoLine] = { [weak self] in
            guard let wc = self?.windowController, wc.editorAvailable else { return }
            wc.goToLine()
        }
        enabled[.gotoLine] = { [weak self] in self?.windowController?.editorAvailable ?? false }

        h[.viewToggleWrap] = { [weak self] in self?.windowController?.toggleWordWrap() }
        h[.viewToggleLineNumbers] = { [weak self] in self?.windowController?.toggleLineNumbers() }
        h[.viewFontBigger] = { [weak self] in self?.windowController?.fontBigger() }
        h[.viewFontSmaller] = { [weak self] in self?.windowController?.fontSmaller() }
        h[.viewFontReset] = { [weak self] in self?.windowController?.fontReset() }
        router.states[.viewToggleWrap] = { [weak self] in self?.windowController?.wordWrap ?? false }
        router.states[.viewToggleLineNumbers] = { [weak self] in self?.windowController?.showsLineNumbers ?? false }

        func tabs(_ id: CommandID, _ body: @escaping (TabManager) -> Void) {
            h[id] = { [weak self] in
                guard let wc = self?.windowController, wc.acceptsCommands else { return }
                body(wc.tabs)
            }
        }
        tabs(.tabNext) { $0.next() }
        tabs(.tabPrevious) { $0.previous() }
        let gotos: [CommandID] = [.tabGoto1, .tabGoto2, .tabGoto3, .tabGoto4, .tabGoto5, .tabGoto6, .tabGoto7,
                                  .tabGoto8, .tabGoto9]
        for (index, id) in gotos.enumerated() {
            tabs(id) { $0.goto(index: index) }
        }
        for id in [CommandID.tabNext, .tabPrevious] + gotos {
            enabled[id] = { [weak self] in
                guard let wc = self?.windowController else { return false }
                return wc.tabs.tabs.count > 1 && wc.acceptsCommands
            }
        }

        // Agent (spec 7.6).
        h[.agentOpen] = { [weak self] in
            guard let self, self.windowController?.editorAvailable == true else { return }
            self.agentController()?.open()
        }
        enabled[.agentOpen] = { [weak self] in self?.windowController?.editorAvailable ?? false }
        h[.agentRepeatLast] = { [weak self] in
            guard let self, self.windowController?.editorAvailable == true else { return }
            self.agentController()?.repeatLast()
        }
        enabled[.agentRepeatLast] = { [weak self] in
            guard let self, self.windowController?.editorAvailable == true else { return false }
            return !(self.agent?.isRunning ?? false)
        }
        h[.agentCancel] = { [weak self] in self?.agent?.cancel() }
        enabled[.agentCancel] = { [weak self] in self?.agent?.canCancel ?? false }
        h[.agentSetApiKey] = { [weak self] in
            guard let self, self.windowController?.acceptsCommands == true else { return }
            self.agentController()?.setAPIKey()
        }
        enabled[.agentSetApiKey] = { [weak self] in self?.windowController?.acceptsCommands ?? false }

        router.handlers = h
        router.validators = enabled
    }

    // MARK: Keybindings

    /// `~/Library/Application Support/Texy`, or `TEXY_SUPPORT_DIR` when set (startup measurements and
    /// manual checks use a scratch folder instead of the real session).
    private static var supportDirectory: URL {
        if let dir = ProcessInfo.processInfo.environment["TEXY_SUPPORT_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return SessionStore.defaultRoot
    }

    /// Reads keybindings.json (if it changed) and re-resolves the keymap. A bad file keeps the last
    /// good keymap; its error is shown in the status bar.
    @discardableResult
    private func loadKeybindings() -> Bool {
        let file = keybindingsFile ?? ConfigFile(url: Self.supportDirectory.appending(path: "keybindings.json"),
                                                 defaults: [])
        keybindingsFile = file
        let stamp = FileIO.stamp(of: file.url)
        guard stamp != keybindingsStamp || keybindingsStamp == nil else { return false }
        keybindingsStamp = stamp
        file.reload()
        let resolved = Keymap.resolve(catalog: CommandCatalog.all, user: file.current)
        let changed = resolved.shortcuts != keymap.shortcuts
        keymap = resolved
        return changed
    }

    /// Live reload: the file itself, and the support folder (so a file created or replaced after
    /// launch is picked up). Changes are debounced by `FileWatcher` and handled on the main actor.
    private func watchKeybindings() {
        guard let url = keybindingsFile?.url else { return }
        try? FileManager.default.createDirectory(at: Self.supportDirectory, withIntermediateDirectories: true)
        keybindingsWatcher = FileWatcher(url: url) { [weak self] in
            MainActor.assumeIsolated { self?.keybindingsDidChange(restartWatcher: false) }
        }
        supportWatcher = FileWatcher(url: Self.supportDirectory) { [weak self] in
            MainActor.assumeIsolated { self?.keybindingsDidChange(restartWatcher: true) }
        }
    }

    private func keybindingsDidChange(restartWatcher: Bool) {
        let before = keybindingsStamp
        let changed = loadKeybindings()
        if restartWatcher, keybindingsStamp != before, let url = keybindingsFile?.url {
            // The file was created or replaced: watch the new one.
            keybindingsWatcher?.stop()
            keybindingsWatcher = FileWatcher(url: url) { [weak self] in
                MainActor.assumeIsolated { self?.keybindingsDidChange(restartWatcher: false) }
            }
        }
        if changed, let menu = NSApp.mainMenu { MenuBuilder.applyShortcuts(keymap, to: menu) }
        if keybindingsStamp != before { reportKeymapProblems(force: true) }
    }

    /// Parse error or resolve issues, in the status bar.
    private func reportKeymapProblems(force: Bool = false) {
        var problem: String?
        if let error = keybindingsFile?.lastError {
            problem = "keybindings.json" + (error.line.map { " line \($0)" } ?? "") + ": \(error.message)"
        } else if let first = keymap.issues.first {
            let more = keymap.issues.count > 1 ? " (+\(keymap.issues.count - 1) more)" : ""
            problem = "keybindings.json: \(first.message)\(more)"
        }
        defer { reportedKeymapProblem = problem }
        guard let problem, force || problem != reportedKeymapProblem else { return }
        windowController?.statusBar.showMessage(problem)
    }

    // MARK: Debug

    #if DEBUG
    private func makeDebugMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Debug", action: nil, keyEquivalent: "")
        let debug = NSMenu(title: "Debug")
        let message = debug.addItem(withTitle: "Show Test Message", action: #selector(debugShowMessage(_:)), keyEquivalent: "")
        message.target = self
        item.submenu = debug
        return item
    }

    @objc private func debugShowMessage(_ sender: Any?) {
        windowController?.statusBar.showMessage("Test message: disappears after 6 seconds")
    }
    #endif
}
