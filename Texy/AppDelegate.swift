import AppKit
import QuartzCore
import TexyCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: MainWindowController?
    /// The one settings copy (read before the first frame: font, theme and "reopen" shape it).
    private var settingsStore: SettingsStore?
    /// Created on first ⌘, and kept (spec 7.5b: never in the launch path).
    private var settingsWindow: SettingsWindowController?
    /// Themes from `themes/`, read only when a non-built-in theme is asked for or the Themes pane opens.
    private var userThemes: [Theme]?
    private var appearanceObservation: NSKeyValueObservation?
    private let router = CommandRouter()
    private var documentController: DocumentController?
    private var session: SessionCoordinator?
    /// Created on the first agent command (spec 7.2: nothing of the agent at launch).
    private var agent: AgentController?
    /// Files to open that arrived before the first frame (Finder, Dock, `open -a Texy file`).
    private var pendingOpenURLs: [URL] = []

    // Keybindings: loaded after the first frame. Both config files are watched from then on.
    private var keybindings: KeybindingsStore?
    private var configWatcher: ConfigWatcher?
    private var reportedKeymapProblem: String?
    private var reportedSettingsProblem: String?
    /// The selected user theme as read from its own file (`ThemeLibrary.loadSelected`), and why it
    /// couldn't be (shown once, after the first frame).
    private var selectedUserTheme: Theme?
    private var themeProblem: String?
    private var reportedThemeProblem: String?

    // Opts in to secure coding of restorable state (AppKit warns on macOS 14+ without it). It doesn't
    // switch restoration off: main.swift's defaults and `isRestorable = false` on every window do.
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        StartupMetrics.mark("didFinishLaunching")
        // settings.json is small; reading it here (not after the frame) means the first frame already
        // has the user's font and theme, and "reopen session" is honored.
        let store = SettingsStore(url: Self.supportDirectory.appending(path: "settings.json"))
        settingsStore = store
        let controller = MainWindowController(settingsStore: store,
                                              theme: resolveTheme(store.settings.theme, beforeFirstFrame: true))
        windowController = controller
        // Reads session.json only: the restored tabs show their titles, and an empty page is in front.
        let session = SessionCoordinator(store: SessionStore(root: Self.supportDirectory), windowController: controller)
        self.session = session
        session.restore(reopen: store.settings.reopenSessionOnLaunch,
                        rememberFrame: store.settings.rememberWindowFrame)
        guard let text = controller.activeTextView, let window = controller.window else {
            preconditionFailure("the first tab must have an editor")   // never wait forever in --measure-startup
        }
        StartupMetrics.mark("windowBuilt")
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
        let keybindings = KeybindingsStore(url: Self.supportDirectory.appending(path: "keybindings.json"),
                                           catalog: CommandCatalog.all)
        self.keybindings = keybindings
        keybindings.reloadIfChanged()
        NSApp.mainMenu = MenuBuilder.build(catalog: CommandCatalog.all, keymap: keybindings.keymap, target: router)
        documentController?.attachMenus(in: NSApp.mainMenu)
        #if DEBUG
        NSApp.mainMenu?.addItem(makeDebugMenuItem())
        #endif
        reportKeymapProblems()
        settingsStore?.observe { [weak self] old, new in
            MainActor.assumeIsolated { self?.settingsDidChange(from: old, to: new) }
        }
        reportSettingsProblems()
        reportThemeProblem()
        watchConfigFiles()
        appearanceObservation = ThemeApplier.observeSystemAppearance { [weak self] in
            self?.applyTheme()
        }
        applyTheme()   // in case the appearance changed between launch and now (or the theme is in another file)
        if !pendingOpenURLs.isEmpty {
            documentController?.open(urls: pendingOpenURLs)
            pendingOpenURLs = []
        }
        // Sparkle: after the first frame and the session restore, and only after a further delay
        // (spec 9). Check for Updates… before then starts it at once.
        Updater.shared.startDeferred()
        #if TEXY_PERF
        if let windowController, let documentController {
            PerfHarness.start(windowController: windowController, documents: documentController)
        }
        #endif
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
        guard let name = settingsStore?.settings.theme else { return }
        windowController?.apply(theme: resolveTheme(name))
    }

    /// "system", a built-in theme, or a user theme. A user theme is read from `themes/<name>.json`
    /// alone (with the 1 MB guard), and cached. The whole `themes/` folder is read only when the
    /// Themes pane lists it (which refreshes the cache) or, after the first frame, when the theme
    /// isn't in its own file. Before the first frame such a theme is the default one for a moment.
    private func resolveTheme(_ name: String, beforeFirstFrame: Bool = false) -> Theme {
        let builtIn = name == "system" || ThemeLibrary.builtIn.contains { $0.name == name }
        if builtIn || userThemes != nil {
            return ThemeApplier.resolve(name: name, available: userThemes ?? ThemeLibrary.builtIn)
        }
        if selectedUserTheme?.name != name {
            selectedUserTheme = nil
            switch ThemeLibrary.loadSelected(named: name, from: Self.themesDirectory) {
            case let .found(theme):
                selectedUserTheme = theme
            case .notFound:
                if !beforeFirstFrame { return ThemeApplier.resolve(name: name, available: loadThemes(cached: true)) }
            case let .refused(message):
                themeProblem = message
                if !beforeFirstFrame { reportThemeProblem() }
            }
        }
        return ThemeApplier.resolve(name: name, available: ThemeLibrary.builtIn + (selectedUserTheme.map { [$0] } ?? []))
    }

    private func reportThemeProblem() {
        guard let themeProblem, themeProblem != reportedThemeProblem else { return }
        reportedThemeProblem = themeProblem
        windowController?.statusBar.showMessage(themeProblem)
    }

    private func loadThemes(cached: Bool) -> [Theme] {
        if cached, let userThemes { return userThemes }
        let themes = ThemeLibrary.load(from: Self.themesDirectory)
        userThemes = themes
        return themes
    }

    private static var themesDirectory: URL { supportDirectory.appending(path: "themes", directoryHint: .isDirectory) }

    // MARK: Settings

    /// Every settings change (Settings window, View menu, settings.json edited by hand) arrives here
    /// once. The window controller applies the editor settings itself (it observes the same store).
    private func settingsDidChange(from old: Settings, to new: Settings) {
        if old.theme != new.theme { applyTheme() }
        settingsWindow?.settingsDidChange()
    }

    /// Texy → Settings… (⌘,), and Settings → Agent from the agent bar.
    private func showSettings(_ pane: SettingsWindowController.Pane? = nil) {
        guard let store = settingsStore, let keybindings else { return }
        let window = settingsWindow ?? SettingsWindowController(dependencies: .init(
            settings: store,
            keybindings: keybindings,
            secrets: Self.secretStore,
            themesDirectory: Self.themesDirectory,
            loadThemes: { [weak self] in self?.loadThemes(cached: false) ?? ThemeLibrary.builtIn },
            keymapDidChange: { [weak self] in self?.keymapDidChange() },
            updater: Updater.shared,
            updaterDidChange: Updater.didChangeNotification))
        settingsWindow = window
        window.show(pane)
    }

    /// Texy → Open settings.json / keybindings.json: the raw file in a tab (created when missing).
    private func openConfigFile(_ url: URL, initial: String) {
        guard let wc = windowController, wc.window?.attachedSheet == nil else { return }
        if !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(initial.utf8).write(to: url, options: .atomic)
        }
        wc.showWindow(nil)
        documentController?.open(urls: [url])
    }

    /// The Keychain item of the API key. Debug builds can point it elsewhere with
    /// `TEXY_KEYCHAIN_SERVICE`, so manual checks never touch the real key.
    private static var secretStore: SecretStoring {
        #if DEBUG
        if let service = ProcessInfo.processInfo.environment["TEXY_KEYCHAIN_SERVICE"], !service.isEmpty {
            return KeychainSecretStore(service: service)
        }
        #endif
        return KeychainSecretStore()
    }

    // MARK: Commands

    /// The agent bar's controller, created on first use.
    private func agentController() -> AgentController? {
        if let agent { return agent }
        guard let wc = windowController else { return nil }
        let created = AgentController(windowController: wc, store: Self.secretStore,
                                      historyURL: Self.supportDirectory.appending(path: "agent-history.json"))
        created.openAgentSettings = { [weak self] in self?.showSettings(.agent) }
        wc.agent = created
        agent = created
        return created
    }

    /// Handlers for the menu commands.
    private func installHandlers() {
        var h: [CommandID: () -> Void] = [:]
        var enabled: [CommandID: () -> Bool] = [:]

        h[.appSettings] = { [weak self] in self?.showSettings() }
        h[.appOpenSettingsFile] = { [weak self] in
            guard let url = self?.settingsStore?.url else { return }
            self?.openConfigFile(url, initial: "{\n}\n")
        }
        h[.appOpenKeybindingsFile] = { [weak self] in
            guard let url = self?.keybindings?.url else { return }
            self?.openConfigFile(url, initial: "[\n]\n")
        }
        for id in [CommandID.appOpenSettingsFile, .appOpenKeybindingsFile] {
            enabled[id] = { [weak self] in self?.windowController?.window?.attachedSheet == nil }
        }

        h[.appCheckForUpdates] = { Updater.shared.checkForUpdates() }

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

        // Line commands act on the active editor, on one caret (the primary): they collapse first.
        // The cursor commands add carets, so they don't.
        func editor(_ id: CommandID, collapsing: Bool = true, _ body: @escaping (EditorTextView) -> Void) {
            h[id] = { [weak self] in
                guard let wc = self?.windowController, wc.editorAvailable, let text = wc.activeTextView else { return }
                if collapsing { text.collapseCarets() }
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
        editor(.cursorAddAbove, collapsing: false) { $0.addCursor(above: true) }
        editor(.cursorAddBelow, collapsing: false) { $0.addCursor(above: false) }
        editor(.cursorAddNextMatch, collapsing: false) { $0.addNextMatch() }
        editor(.cursorSelectAllMatches, collapsing: false) { $0.selectAllMatches() }
        editor(.cursorSplitLines, collapsing: false) { $0.splitIntoLines() }
        h[.gotoLine] = { [weak self] in
            guard let wc = self?.windowController, wc.editorAvailable else { return }
            wc.activeTextView?.collapseCarets()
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
            self.windowController?.activeTextView?.collapseCarets()
            self.agentController()?.open()
        }
        enabled[.agentOpen] = { [weak self] in self?.windowController?.editorAvailable ?? false }
        h[.agentRepeatLast] = { [weak self] in
            guard let self, self.windowController?.editorAvailable == true else { return }
            self.windowController?.activeTextView?.collapseCarets()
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
    static var supportDirectory: URL {
        if let dir = ProcessInfo.processInfo.environment["TEXY_SUPPORT_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        return SessionStore.defaultRoot
    }

    /// Live reload of settings.json and keybindings.json (spec 7.5): the files and the support folder
    /// (so a file created or replaced after launch is picked up). Each store re-reads only when its
    /// file's stamp changed, so Texy's own writes (session.json every second while typing, the
    /// Settings window's saves) cost one `stat` and apply nothing twice.
    private func watchConfigFiles() {
        guard let settingsURL = settingsStore?.url, let keysURL = keybindings?.url else { return }
        try? FileManager.default.createDirectory(at: Self.supportDirectory, withIntermediateDirectories: true)
        configWatcher = ConfigWatcher(directory: Self.supportDirectory, files: [settingsURL, keysURL]) { [weak self] in
            self?.configFilesDidChange()
        }
        configFilesDidChange()   // an edit made between the launch read and now
    }

    private func configFilesDidChange() {
        if let store = settingsStore {
            let errorBefore = store.lastError
            store.reloadIfChanged()   // observers hear about a change
            if store.lastError != errorBefore { reportSettingsProblems(force: true) }
        }
        if let keybindings, keybindings.reloadIfChanged() { keymapDidChange(fromFile: true) }
    }

    /// After keybindings.json was read or the Settings window wrote it: menus, status bar, Keys pane.
    private func keymapDidChange(fromFile: Bool = false) {
        guard let keybindings else { return }
        if let menu = NSApp.mainMenu { MenuBuilder.applyShortcuts(keybindings.keymap, to: menu) }
        if fromFile { reportKeymapProblems(force: true) } else { reportedKeymapProblem = nil }
        settingsWindow?.keymapDidChange()
    }

    /// Parse error or resolve issues, in the status bar (the Keys pane lists them all).
    private func reportKeymapProblems(force: Bool = false) {
        var problem: String?
        if let error = keybindings?.lastError {
            problem = "keybindings.json" + (error.line.map { " line \($0)" } ?? "") + ": \(error.message)"
        } else if let issues = keybindings?.keymap.issues, let first = issues.first {
            let more = issues.count > 1 ? " (+\(issues.count - 1) more)" : ""
            problem = "keybindings.json: \(first.message)\(more)"
        }
        defer { reportedKeymapProblem = problem }
        guard let problem, force || problem != reportedKeymapProblem else { return }
        windowController?.statusBar.showMessage(problem)
    }

    /// A settings.json syntax error, in the status bar; the last good settings stay in effect.
    private func reportSettingsProblems(force: Bool = false) {
        let problem = settingsStore?.lastError.map {
            "settings.json" + ($0.line.map { " line \($0)" } ?? "") + ": \($0.message)"
        }
        defer { reportedSettingsProblem = problem }
        settingsWindow?.settingsDidChange()
        guard let problem, force || problem != reportedSettingsProblem else { return }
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
