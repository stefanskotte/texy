import AppKit
import TexyCore

/// Lays out the window content top to bottom: tab bar, change-banner slot, editor container,
/// agent-bar slot, status bar. Manual frames: no Auto Layout pass at launch.
private final class MainContentView: NSView {
    let tabBar: TabBarView
    let bannerSlot = NSView()
    let editorContainer = NSView()
    let agentSlot = NSView()
    let statusBar: StatusBarView

    /// Heights of the optional slots (0 = hidden); later tasks fill them.
    var bannerHeight: CGFloat = 0 { didSet { needsLayout = true } }
    var agentHeight: CGFloat = 0 { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        tabBar = TabBarView(frame: NSRect(x: 0, y: 0, width: frame.width, height: TabBarView.height))
        statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: frame.width, height: StatusBarView.height))
        super.init(frame: frame)
        for view in [tabBar, bannerSlot, editorContainer, agentSlot, statusBar] { addSubview(view) }
        layoutSlots()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    override func resizeSubviews(withOldSize oldSize: NSSize) { layoutSlots() }
    override func layout() {
        super.layout()
        layoutSlots()
    }

    private func layoutSlots() {
        let w = bounds.width
        var y: CGFloat = 0
        func place(_ view: NSView, _ height: CGFloat) {
            let frame = NSRect(x: 0, y: y, width: w, height: height)
            if view.frame != frame { view.frame = frame }
            view.isHidden = height == 0
            y += height
        }
        let editorHeight = max(0, bounds.height - TabBarView.height - bannerHeight - agentHeight - StatusBarView.height)
        place(tabBar, TabBarView.height)
        place(bannerSlot, bannerHeight)
        place(editorContainer, editorHeight)
        place(agentSlot, agentHeight)
        place(statusBar, StatusBarView.height)
    }
}

/// The main window: tabs, one editor per open tab (created on first activation), status bar.
/// Switching tabs swaps the scroll view in the editor container; text is never copied.
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate {
    let tabs = TabManager()
    private let content: MainContentView
    private(set) var settings: Settings
    /// Font size from settings; View → Actual Size returns to it.
    private let baseFontSize: Double
    private var theme: Theme
    private var shownTab: Tab?
    private var statusUpdatePending = false

    var statusBar: StatusBarView { content.statusBar }
    var activeTextView: EditorTextView? { tabs.active?.view?.text }

    init(settings: Settings, theme: Theme) {
        self.settings = settings
        self.theme = theme
        baseFontSize = settings.fontSize
        let frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Texy"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed   // Texy has its own tabs
        window.center()
        content = MainContentView(frame: frame)
        window.contentView = content
        super.init(window: window)
        window.delegate = self

        content.tabBar.onSelect = { [weak self] id in
            guard let self, let tab = self.tabs.tab(id: id) else { return }
            self.tabs.activate(tab)
        }
        content.tabBar.onClose = { [weak self] id in
            guard let self, let tab = self.tabs.tab(id: id) else { return }
            self.requestClose(tab)
        }
        content.tabBar.onMove = { [weak self] from, to in self?.tabs.move(from: from, to: to) }
        content.tabBar.onNewTab = { [weak self] in self?.newTab() }
        tabs.onChange = { [weak self] in self?.tabsDidChange() }

        statusBar.encodingMenuProvider = { [weak self] in self?.encodingMenu() ?? NSMenu() }
        statusBar.lineEndingMenuProvider = { [weak self] in self?.lineEndingMenu() ?? NSMenu() }
        applyChromeColors()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Tabs

    @discardableResult
    func newTab(activate: Bool = true) -> Tab {
        let tab = Tab(untitledName: tabs.nextUntitledName())
        tab.lineEnding = settings.defaultLineEnding
        tab.dirtyTracker.onChange = { [weak self, weak tab] _ in
            guard let self, let tab else { return }
            self.tabDirtyDidChange(tab)
        }
        tabs.add(tab, activate: activate)
        return tab
    }

    /// Closes `tab`, asking first when it has unsaved changes. The last tab is replaced by a new
    /// empty one, so the window always has an editor.
    func requestClose(_ tab: Tab) {
        guard tabs.tab(id: tab.id) != nil, window?.attachedSheet == nil else { return }
        guard tab.isDirty, tab.fileURL != nil || tab.storage.length > 0, let window else {
            return close(tab)
        }
        if tabs.active !== tab { tabs.activate(tab) }
        let alert = NSAlert()
        alert.messageText = "Do you want to save the changes made to “\(tab.title)”?"
        alert.informativeText = "Your changes will be lost if you don’t save them."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let dontSave = alert.addButton(withTitle: "Don’t Save")
        dontSave.keyEquivalent = "d"
        dontSave.keyEquivalentModifierMask = [.command]
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                // Saving arrives with DocumentController (Task 12); until then the tab stays open.
                self.statusBar.showMessage("Saving is not available yet: “\(tab.title)” stays open")
            case .alertThirdButtonReturn:
                self.close(tab)
            default:
                break
            }
        }
    }

    private func close(_ tab: Tab) {
        guard tabs.tab(id: tab.id) != nil else { return }   // already closed (e.g. a second prompt)
        let wasLast = tabs.tabs.count == 1
        if shownTab === tab { shownTab = nil }
        if let text = tab.view?.text {
            NotificationCenter.default.removeObserver(self, name: nil, object: text)
        }
        tabs.close(tab)
        tab.tearDown()
        if wasLast { newTab() }
    }

    private func tabsDidChange() {
        if tabs.active !== shownTab { show(tabs.active) }
        refreshTabBar()
    }

    private func tabDirtyDidChange(_ tab: Tab) {
        refreshTabBar()
        if tab === tabs.active { window?.isDocumentEdited = tab.isDirty }
    }

    private func refreshTabBar() {
        content.tabBar.update(items: tabs.tabs.map { TabBarItem(id: $0.id, title: $0.title, isDirty: $0.isDirty) },
                              activeID: tabs.active?.id)
    }

    /// Swaps the editor container's scroll view to `tab`'s, creating its views on first activation.
    private func show(_ tab: Tab?) {
        if let old = shownTab {
            old.captureViewState()
            old.view?.scroll.removeFromSuperview()
        }
        shownTab = tab
        guard let tab, let window else { return }
        let editor = tab.view ?? makeEditor(for: tab)
        editor.scroll.frame = content.editorContainer.bounds
        content.editorContainer.addSubview(editor.scroll)
        window.makeFirstResponder(editor.text)
        window.title = tab.title
        window.isDocumentEdited = tab.isDirty
        statusBar.setEncoding(EncodingCatalog.info(for: tab.encoding))
        statusBar.setLineEnding(tab.lineEnding)
        updateStatus()
    }

    private func makeEditor(for tab: Tab) -> (scroll: NSScrollView, text: EditorTextView) {
        let editor = EditorFactory.make(storage: tab.storage, settings: settings, theme: theme)
        editor.scroll.autoresizingMask = [.width, .height]
        editor.text.documentUndoManager = tab.undoManager
        configureLineCommands(editor.text, for: tab)

        let ruler = LineNumberRulerView(textView: editor.text, lines: tab.lines)
        editor.scroll.verticalRulerView = ruler
        editor.scroll.hasVerticalRuler = true
        editor.scroll.rulersVisible = settings.showLineNumbers
        ThemeApplier.applyChrome(theme, to: editor.text, ruler: ruler, statusBar: statusBar)

        if NSMaxRange(tab.savedSelection) <= tab.storage.length {
            editor.text.setSelectedRange(tab.savedSelection)
        }
        if tab.savedScrollY > 0 {
            editor.scroll.contentView.scroll(to: NSPoint(x: 0, y: tab.savedScrollY))
        }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(textDidChangeStatus(_:)),
                           name: NSTextView.didChangeSelectionNotification, object: editor.text)
        center.addObserver(self, selector: #selector(textDidChangeStatus(_:)),
                           name: NSText.didChangeNotification, object: editor.text)
        tab.view = editor
        tab.ruler = ruler
        return editor
    }

    private func configureLineCommands(_ text: EditorTextView, for tab: Tab) {
        text.indentUnit = settings.insertSpaces ? String(repeating: " ", count: max(settings.tabSize, 1)) : "\t"
        text.tabSize = settings.tabSize
        text.lineBreak = tab.lineEnding == .crlf ? "\r\n" : tab.lineEnding == .cr ? "\r" : "\n"
    }

    // MARK: Status bar

    /// Selection and text changes arrive twice per keystroke and on every drag event: coalesce
    /// them into one status update per run-loop turn.
    @objc private func textDidChangeStatus(_ note: Notification) {
        guard note.object as AnyObject? === activeTextView, !statusUpdatePending else { return }
        statusUpdatePending = true
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.statusUpdatePending = false
                self.updateStatus()
            }
        }
    }

    func updateStatus() {
        guard let tab = tabs.active, let text = tab.view?.text else { return }
        let string: NSString = tab.storage.mutableString   // no copy (String bridging would copy)
        let caret = text.selectedRange().location
        let index = tab.lines.index
        let line = index.line(forOffset: caret)
        let column = TextMetrics.column(in: string, lineStart: index.offset(forLine: line) ?? 0, offset: caret)
        let selected = text.selectedRanges.reduce(0) { sum, value in
            sum + TextMetrics.composedLength(in: string, range: value.rangeValue)
        }
        statusBar.update(line: line + 1, column: column, selection: selected)
        statusBar.setSize(characters: tab.storage.length)
    }

    // Status bar menus (conversion is wired in Task 12; these show the current state).

    private func encodingMenu() -> NSMenu {
        let menu = NSMenu()
        let current = tabs.active?.encoding ?? .utf8
        for info in EncodingCatalog.common {
            let item = NSMenuItem(title: info.name, action: nil, keyEquivalent: "")
            item.state = info.encoding == current ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private func lineEndingMenu() -> NSMenu {
        let menu = NSMenu()
        let current = tabs.active?.lineEnding ?? .lf
        for ending in [LineEnding.lf, .crlf, .cr] {
            let item = NSMenuItem(title: StatusFormat.lineEnding(ending), action: nil, keyEquivalent: "")
            item.state = ending == current ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    // MARK: Theme and view settings

    func apply(theme newTheme: Theme) {
        guard newTheme != theme else { return }
        theme = newTheme
        for tab in tabs.tabs {
            guard let view = tab.view, let ruler = tab.ruler else { continue }
            ThemeApplier.apply(theme, to: view.text, ruler: ruler, statusBar: statusBar)
        }
        applyChromeColors()
    }

    private func applyChromeColors() {
        let bar = content.tabBar
        bar.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
        bar.backgroundColor = ThemeApplier.color(theme.lineNumberBackground)
        bar.activeColor = ThemeApplier.color(theme.background)
        bar.textColor = ThemeApplier.color(theme.text)
        bar.separatorColor = ThemeApplier.color(theme.lineNumber).withAlphaComponent(0.3)
        statusBar.appearance = bar.appearance
        statusBar.backgroundColor = bar.backgroundColor
        statusBar.textColor = ThemeApplier.color(theme.lineNumber)
    }

    private var loadedEditors: [(tab: Tab, view: (scroll: NSScrollView, text: EditorTextView))] {
        tabs.tabs.compactMap { tab in tab.view.map { (tab, $0) } }
    }

    var wordWrap: Bool { settings.wordWrap }
    var showsLineNumbers: Bool { settings.showLineNumbers }

    func toggleWordWrap() {
        settings.wordWrap.toggle()
        for (_, view) in loadedEditors { EditorFactory.applyWrap(settings.wordWrap, to: view) }
    }

    func toggleLineNumbers() {
        settings.showLineNumbers.toggle()
        for (_, view) in loadedEditors { view.scroll.rulersVisible = settings.showLineNumbers }
    }

    /// For this session only (not written to settings.json), across all tabs.
    func setFontSize(_ size: Double) {
        guard size != settings.fontSize else { return }
        settings.fontSize = size
        for (tab, view) in loadedEditors {
            EditorFactory.applyTypography(settings: settings, to: view.text)
            EditorFactory.applyWrap(settings.wordWrap, to: view)   // re-measures the no-wrap width
            tab.ruler?.updateFont()
        }
    }

    func fontBigger() { setFontSize(FontSizeStep.bigger(settings.fontSize)) }
    func fontSmaller() { setFontSize(FontSizeStep.smaller(settings.fontSize)) }
    func fontReset() { setFontSize(baseFontSize) }

    // MARK: Go to Line

    func goToLine() {
        guard let window, let tab = tabs.active, let text = tab.view?.text else { return }
        let current = tab.lines.index.line(forOffset: text.selectedRange().location) + 1
        GoToLinePanel.run(on: window, current: current) { [weak tab] target in
            guard let tab, let text = tab.view?.text else { return }
            let offset = GoToLine.offset(for: target, in: tab.storage.mutableString, index: tab.lines.index)
            let caret = NSRange(location: offset, length: 0)
            text.setSelectedRange(caret)
            text.scrollRangeToVisible(caret)
            text.window?.makeFirstResponder(text)
        }
    }

    /// True when the window is on screen and no sheet is up: tab and editor commands may run.
    /// (The window is kept after its close button, so a closed window must not take commands.)
    var acceptsCommands: Bool { window?.isVisible == true && window?.attachedSheet == nil }

    /// True when the active editor can take a command.
    var editorAvailable: Bool { activeTextView != nil && acceptsCommands }

    // MARK: NSWindowDelegate

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { tabs.active?.undoManager }
}
