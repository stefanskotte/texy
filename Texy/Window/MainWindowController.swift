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

    // File drops anywhere in the window that no subview takes (status bar, banner, empty space).
    var onOpenFiles: (([URL]) -> Void)?

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        FileDrop.urls(in: sender) != nil && onOpenFiles != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = FileDrop.urls(in: sender), let onOpenFiles else { return false }
        onOpenFiles(urls)
        return true
    }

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
    /// The app's one settings copy (`SettingsStore`); every read goes through `settings`.
    let settingsStore: SettingsStore
    var settings: Settings { settingsStore.settings }
    private var theme: Theme
    private var shownTab: Tab?
    private var statusUpdatePending = false
    private var banner: ChangeBanner?
    private var loadingIndicator: NSProgressIndicator?
    /// In the editor's place for a tab whose text isn't displayed (`Tab.rightToLeftLineLength`).
    private var hiddenTextNotice: NSView?

    /// Set by `DocumentController`: saving from the close prompt (calls back with success), the tab
    /// that became visible, the banner a tab shows, and opening dropped files.
    var saveHandler: ((Tab, @escaping @MainActor (Bool) -> Void) -> Void)?
    var onTabShown: ((Tab) -> Void)?
    var bannerProvider: ((Tab) -> ChangeBanner.Content?)?
    private var openFilesHandler: (([URL]) -> Void)?

    /// Set by `SessionCoordinator`: a tab is about to be shown (a restored tab not loaded yet loads
    /// now), its text was edited, its dirty state changed, it was closed, and anything the session
    /// records changed (tabs, order, active tab, a document's file or format).
    var onTabWillShow: ((Tab) -> Void)?
    var onTabTextChange: ((Tab) -> Void)?
    var onTabDirtyChange: ((Tab) -> Void)?
    var onTabClosed: ((Tab) -> Void)?
    var onSessionStateChange: (() -> Void)?

    var statusBar: StatusBarView { content.statusBar }
    /// Holds the active tab's scroll view; the agent preview is laid over it.
    var editorContainer: NSView { content.editorContainer }
    /// Created on first use of an agent command (never at launch). Told about tab switches, tab
    /// closes and the window closing, so a run never outlives its tab.
    weak var agent: AgentController?
    var activeTextView: EditorTextView? { tabs.active?.view?.text }
    /// Created on the first find command (never at launch).
    private(set) var findBar: FindBar?
    private var findFieldEditor: FindFieldEditor?

    init(settingsStore: SettingsStore, theme: Theme) {
        self.settingsStore = settingsStore
        self.theme = theme
        let frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "Texy"
        window.isReleasedWhenClosed = false
        window.isRestorable = false   // Texy restores its own window (SessionCoordinator)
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

        applyChromeColors()
        settingsStore.observe { [weak self] old, new in
            MainActor.assumeIsolated { self?.settingsDidChange(from: old, to: new) }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Tabs

    @discardableResult
    func newTab(activate: Bool = true) -> Tab {
        let tab = makeUntitledTab(name: tabs.nextUntitledName())
        addTab(tab, activate: activate)
        return tab
    }

    /// A new empty tab with the default encoding and line ending, not added yet.
    func makeUntitledTab(name: String) -> Tab {
        let tab = Tab(untitledName: name)
        tab.lineEnding = settings.defaultLineEnding == .mixed ? .lf : settings.defaultLineEnding
        if settings.defaultEncoding != "utf-8" {   // the default: no lookup at launch
            tab.encoding = EncodingCatalog.encoding(settingsName: settings.defaultEncoding) ?? .utf8
        }
        return tab
    }

    /// Adds a tab created elsewhere (an opened file) with the same wiring as `newTab`.
    func addTab(_ tab: Tab, activate: Bool) {
        wire(tab)
        tabs.add(tab, activate: activate)
    }

    /// Adds several tabs at once, in order, with one tab-bar update (session restore at launch).
    func addTabs(_ newTabs: [Tab], activating: Tab?) {
        for tab in newTabs { wire(tab) }
        tabs.add(newTabs, activating: activating)
    }

    private func wire(_ tab: Tab) {
        tab.dirtyTracker.onChange = { [weak self, weak tab] _ in
            guard let self, let tab else { return }
            self.tabDirtyDidChange(tab)
        }
        tab.lines.onEdit = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.onTabTextChange?(tab)
        }
    }

    /// Closes `tab`, asking first when it has unsaved changes. The last tab is replaced by a new
    /// empty one, so the window always has an editor.
    func requestClose(_ tab: Tab) {
        guard tabs.tab(id: tab.id) != nil, window?.attachedSheet == nil else { return }
        // A restored tab that hasn't loaded yet has no text in memory, but its buffer may hold some.
        guard tab.isDirty, tab.fileURL != nil || tab.storage.length > 0 || !tab.isLoaded else {
            return close(tab)
        }
        promptToSave(tab) { [weak self] decision in
            guard let self else { return }
            switch decision {
            case .saved:
                // Edits made while a background save ran: ask again rather than lose them.
                if tab.isDirty { self.requestClose(tab) } else { self.close(tab) }
            case .discarded:
                self.close(tab)
            case .cancelled:
                break
            }
        }
    }

    enum SaveDecision { case saved, discarded, cancelled }

    /// "Do you want to save the changes…?" for `tab` (shown first): Save (saves, with Save As for an
    /// untitled tab), Don't Save, or Cancel. A save that fails or is cancelled is `.cancelled`.
    func promptToSave(_ tab: Tab, completion: @escaping @MainActor (SaveDecision) -> Void) {
        guard let window, window.attachedSheet == nil else { return completion(.cancelled) }
        if !window.isVisible { showWindow(nil) }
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
            // After the sheet is gone: saving may show a save panel or an error sheet, and the
            // caller may prompt for the next tab (with this sheet still attached, that prompt
            // would be refused as `.cancelled`).
            DispatchQueue.main.async { [weak self] in
                switch response {
                case .alertFirstButtonReturn:
                    guard let self, let save = self.saveHandler else { return completion(.cancelled) }
                    save(tab) { saved in completion(saved ? .saved : .cancelled) }
                case .alertThirdButtonReturn:
                    completion(.discarded)
                default:
                    completion(.cancelled)
                }
            }
        }
    }

    /// Closes `tab` without asking (the caller asked, or the tab has nothing to lose).
    func close(_ tab: Tab) {
        guard tabs.tab(id: tab.id) != nil else { return }   // already closed (e.g. a second prompt)
        agent?.tabWillClose(tab)
        let wasLast = tabs.tabs.count == 1
        if shownTab === tab { shownTab = nil }
        if let text = tab.view?.text {
            NotificationCenter.default.removeObserver(self, name: nil, object: text)
        }
        tabs.close(tab)
        tab.tearDown()
        onTabClosed?(tab)
        if wasLast { newTab() }
    }

    private func tabsDidChange() {
        if tabs.active !== shownTab { show(tabs.active) }
        refreshTabBar()
        onSessionStateChange?()
    }

    private func tabDirtyDidChange(_ tab: Tab) {
        refreshTabBar()
        if tab === tabs.active { window?.isDocumentEdited = tab.isDirty }
        onTabDirtyChange?(tab)
        onSessionStateChange?()
    }

    private func refreshTabBar() {
        content.tabBar.update(items: tabs.tabs.map { TabBarItem(id: $0.id, title: $0.title, isDirty: $0.isDirty) },
                              activeID: tabs.active?.id)
    }

    /// Swaps the editor container's scroll view to `tab`'s, creating its views on first activation.
    private func show(_ tab: Tab?) {
        agent?.activeTabWillChange(to: tab)
        if let old = shownTab {
            old.captureViewState()
            old.view?.scroll.removeFromSuperview()
        }
        shownTab = tab
        guard let tab, let window else {
            findBar?.attach(container: nil, scroll: nil, text: nil)
            return removeHiddenTextNotice()
        }
        onTabWillShow?(tab)
        showContent(of: tab, in: window)
        findBar?.attach(container: content.editorContainer, scroll: tab.view?.scroll, text: tab.view?.text)
        window.isDocumentEdited = tab.isDirty
        tabDidChangeDocument(tab)
        onTabShown?(tab)
    }

    /// The tab's editor (created on first activation), or the notice for a text that isn't displayed.
    private func showContent(of tab: Tab, in window: NSWindow) {
        removeHiddenTextNotice()
        if let length = tab.rightToLeftLineLength {
            let notice = Self.makeNotice(LongLines.rightToLeftMessage(length: length), theme: theme)
            notice.frame = content.editorContainer.bounds
            content.editorContainer.addSubview(notice)
            hiddenTextNotice = notice
            window.makeFirstResponder(nil)
            return
        }
        let editor = tab.view ?? makeEditor(for: tab)
        editor.scroll.frame = content.editorContainer.bounds
        content.editorContainer.addSubview(editor.scroll)
        window.makeFirstResponder(editor.text)
    }

    private func removeHiddenTextNotice() {
        hiddenTextNotice?.removeFromSuperview()
        hiddenTextNotice = nil
    }

    /// In the theme's editor colors (the window's appearance may not match the theme).
    private static func makeNotice(_ message: String, theme: Theme) -> NSView {
        let label = NSTextField(wrappingLabelWithString: message)
        label.alignment = .center
        label.textColor = ThemeApplier.color(theme.text).withAlphaComponent(0.7)
        label.translatesAutoresizingMaskIntoConstraints = false
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = ThemeApplier.color(theme.background).cgColor
        view.autoresizingMask = [.width, .height]
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 20),
        ])
        return view
    }

    /// Takes down `tab`'s editor (selection and scroll are kept): its text is about to be replaced by
    /// one that may not be displayable. `setRightToLeftLine` then shows the editor or the notice.
    func dropEditor(of tab: Tab) {
        guard let text = tab.view?.text else { return }
        if tab === shownTab { findBar?.attach(container: nil, scroll: nil, text: nil) }
        tab.captureViewState()
        NotificationCenter.default.removeObserver(self, name: nil, object: text)
        tab.dropView()
    }

    /// Whether `tab`'s text is displayed: `length` is its overlong right-to-left line, or nil. With a
    /// length, any editor is taken down first, so the text never reaches a layout manager (call it
    /// before such a text goes into the storage); the text itself stays. Without one, a shown tab
    /// gets its editor (back), so call it only once the text is in place.
    func setRightToLeftLine(_ length: Int?, of tab: Tab) {
        let changed = tab.rightToLeftLineLength != length
        if length != nil { dropEditor(of: tab) }
        tab.rightToLeftLineLength = length
        guard tab === shownTab, let window, changed || (length == nil && tab.view == nil) else { return }
        showContent(of: tab, in: window)
    }

    /// After a tab's file, encoding, line ending, loading state or banner changed: refreshes the
    /// title, status bar, line-command settings, editability, progress bar and banner.
    func tabDidChangeDocument(_ tab: Tab) {
        refreshTabBar()
        onSessionStateChange?()
        if let view = tab.view {
            configureLineCommands(view.text, for: tab)
            applyEditability(tab)
            if tab.forceNoWrap, view.text.textContainer?.widthTracksTextView == true {
                EditorFactory.applyWrap(false, to: view)
            }
        }
        guard tab === tabs.active, let window else { return }
        window.title = tab.title
        if window.representedURL != tab.fileURL { window.representedURL = tab.fileURL }
        statusBar.setEncoding(name: EncodingCatalog.shortName(for: tab.encoding, hasBOM: tab.hasBOM))
        statusBar.setLineEnding(tab.lineEnding)
        updateStatus()
        updateLoadingIndicator(tab)
        updateBanner(tab)
    }

    /// Read-only with undo off while the tab loads or an agent run targets it.
    func applyEditability(_ tab: Tab) {
        guard let text = tab.view?.text else { return }
        let locked = tab.isLoading || tab.isAgentLocked
        if text.isEditable == locked { text.isEditable = !locked }
        text.blocksUndo = locked
    }

    /// Puts `bar` in the slot between the editor and the status bar, or empties the slot (nil).
    func setAgentBar(_ bar: NSView?, height: CGFloat) {
        let slot = content.agentSlot
        if let bar {
            if bar.superview !== slot {
                bar.frame = slot.bounds
                bar.autoresizingMask = [.width, .height]
                slot.addSubview(bar)
            }
            content.agentHeight = height
        } else {
            content.agentHeight = 0
        }
        content.layoutSubtreeIfNeeded()
    }

    private func updateBanner(_ tab: Tab) {
        let height: CGFloat
        if tab.banner != nil, let bannerContent = bannerProvider?(tab) {
            let view = banner ?? {
                let view = ChangeBanner(frame: content.bannerSlot.bounds)
                view.autoresizingMask = [.width, .height]
                content.bannerSlot.addSubview(view)
                banner = view
                return view
            }()
            view.show(bannerContent)
            height = ChangeBanner.height
        } else {
            height = 0
        }
        if content.bannerHeight != height { content.bannerHeight = height }
    }

    /// A thin indeterminate bar along the top of the editor while the active tab loads.
    private func updateLoadingIndicator(_ tab: Tab) {
        guard tab.isLoading else {
            loadingIndicator?.stopAnimation(nil)
            loadingIndicator?.removeFromSuperview()
            return
        }
        let container = content.editorContainer
        let indicator = loadingIndicator ?? {
            let bar = NSProgressIndicator()
            bar.style = .bar
            bar.isIndeterminate = true
            bar.controlSize = .small
            bar.usesThreadedAnimation = true
            loadingIndicator = bar
            return bar
        }()
        indicator.frame = NSRect(x: 0, y: container.bounds.height - 6, width: container.bounds.width, height: 6)
        indicator.autoresizingMask = [.width, .minYMargin]
        container.addSubview(indicator, positioned: .above, relativeTo: nil)
        indicator.startAnimation(nil)
    }

    private func makeEditor(for tab: Tab) -> (scroll: NSScrollView, text: EditorTextView) {
        let editor = EditorFactory.make(storage: tab.storage, settings: settings, theme: theme)
        editor.scroll.autoresizingMask = [.width, .height]
        editor.text.documentUndoManager = tab.undoManager
        editor.text.onOpenFiles = openFilesHandler
        editor.text.onUserInput = { [weak tab] in tab?.isTouched = true }
        editor.text.onFind = { [weak self] action in self?.find(action) }
        editor.text.validateFindAction = { [weak self, weak text = editor.text] action in
            guard let self else { return false }
            if let findBar = self.findBar { return findBar.validate(action) }
            if action == .setSearchString { return (text?.selectedRange().length ?? 0) > 0 }
            return true
        }
        editor.text.findMatches = { [weak self, weak text = editor.text] in
            guard let text else { return nil }
            return self?.findBar?.currentMatches(for: text)
        }
        if tab.forceNoWrap { EditorFactory.applyWrap(false, to: editor) }

        let ruler = LineNumberRulerView(textView: editor.text, lines: tab.lines)
        editor.scroll.verticalRulerView = ruler
        editor.scroll.hasVerticalRuler = true
        editor.scroll.rulersVisible = settings.showLineNumbers
        ThemeApplier.applyChrome(theme, to: editor.text, ruler: ruler, statusBar: statusBar)

        if NSMaxRange(tab.savedSelection) <= tab.storage.length {
            editor.text.setSelectedRange(tab.savedSelection)
        }
        if tab.savedScrollY > 0 {
            // x stays where showing the gutter put it (the text's left edge beside the gutter): 0
            // would be under the gutter.
            let clip = editor.scroll.contentView
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: tab.savedScrollY))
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

    /// Refreshed on every tab switch and document change (line ending, reload).
    private func configureLineCommands(_ text: EditorTextView, for tab: Tab) {
        text.indentUnit = settings.insertSpaces ? String(repeating: " ", count: max(settings.tabSize, 1)) : "\t"
        text.tabSize = settings.tabSize
        // A document with one line-ending style holds LF in memory (the style is applied on save), so
        // a CRLF or CR break inserted here would save as CR CR LF or as a stray CR. A mixed document is
        // byte-exact; LF is as good a choice as any there.
        text.lineBreak = "\n"
    }

    /// Scrolls `tab`'s editor to `y` (clamped to the text), or remembers it for when the editor is
    /// created.
    func restoreScroll(_ tab: Tab, y: CGFloat) {
        guard let view = tab.view else {
            tab.savedScrollY = max(0, y)
            return
        }
        let clip = view.scroll.contentView
        let origin = clip.constrainBoundsRect(NSRect(origin: NSPoint(x: clip.bounds.origin.x, y: max(0, y)),
                                                     size: clip.bounds.size)).origin
        clip.scroll(to: origin)
        view.scroll.reflectScrolledClipView(clip)
    }

    // MARK: Window frame

    /// The window frame for the session.
    var frameDescription: String? { window.map { NSStringFromRect($0.frame) } }

    /// Puts the window where the session left it, moved and shrunk onto the screens that exist now.
    func restoreFrame(_ description: String) {
        guard let window,
              let frame = WindowFrameFit.fit(NSRectFromString(description), screens: NSScreen.screens.map(\.visibleFrame))
        else { return }
        window.setFrame(frame, display: false)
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
        guard let tab = tabs.active else { return }
        guard let text = tab.view?.text else { return statusBar.setSize(characters: tab.storage.length) }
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

    // MARK: Theme and view settings

    func apply(theme newTheme: Theme) {
        guard newTheme != theme else { return }
        theme = newTheme
        if hiddenTextNotice != nil, let tab = shownTab, let window { showContent(of: tab, in: window) }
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

    /// View → Word Wrap and Line Numbers change the saved settings (the Settings window shows the
    /// same switches); the change arrives back through `settingsDidChange`.
    func toggleWordWrap() {
        report(settingsStore.update { $0.wordWrap.toggle() })
    }

    func toggleLineNumbers() {
        report(settingsStore.update { $0.showLineNumbers.toggle() })
    }

    private func report(_ problem: String?) {
        if let problem { statusBar.showMessage(problem) }
    }

    /// View → Zoom In / Zoom Out: for this session only (not written to settings.json), across all tabs.
    func fontBigger() { settingsStore.setSessionFontSize(FontSizeStep.bigger(settings.fontSize)) }
    func fontSmaller() { settingsStore.setSessionFontSize(FontSizeStep.smaller(settings.fontSize)) }
    /// View → Actual Size: back to the saved size.
    func fontReset() { settingsStore.setSessionFontSize(nil) }

    /// Applies a settings change (Settings window, View menu, settings.json edited by hand) to every
    /// loaded editor. Tabs not loaded yet pick the settings up when their editor is created. The
    /// theme is the app delegate's (it also follows the system appearance).
    private func settingsDidChange(from old: Settings, to new: Settings) {
        let typography = old.fontName != new.fontName || old.fontSize != new.fontSize || old.tabSize != new.tabSize
        let wrap = typography || old.wordWrap != new.wordWrap   // a new font re-measures the no-wrap width
        let lineCommands = old.tabSize != new.tabSize || old.insertSpaces != new.insertSpaces
        for (tab, view) in loadedEditors {
            if typography {
                EditorFactory.applyTypography(settings: new, to: view.text)
                tab.ruler?.updateFont()
            }
            if wrap { EditorFactory.applyWrap(new.wordWrap && !tab.forceNoWrap, to: view) }
            if old.showLineNumbers != new.showLineNumbers { view.scroll.rulersVisible = new.showLineNumbers }
            if lineCommands { configureLineCommands(view.text, for: tab) }
        }
    }

    // MARK: File drops

    /// Registers the tab bar, the editors and the window content for file drops (after launch).
    func enableFileDrops(_ handler: @escaping ([URL]) -> Void) {
        openFilesHandler = handler
        content.onOpenFiles = handler
        content.registerForDraggedTypes([.fileURL])
        content.tabBar.onOpenFiles = handler
        content.tabBar.registerForDraggedTypes([.fileURL])
        for (_, view) in loadedEditors { view.text.onOpenFiles = handler }
    }

    // MARK: Find

    /// A Find menu command: creates the find bar on first use, on the active editor.
    func find(_ action: NSTextFinder.Action) {
        guard let view = tabs.active?.view else { return NSSound.beep() }
        let bar = findBar ?? {
            let bar = FindBar()
            findBar = bar
            return bar
        }()
        bar.attach(container: content.editorContainer, scroll: view.scroll, text: view.text)
        bar.perform(action)
    }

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

    /// None while the active tab is loading (Undo and Redo wait for its text) or locked by an agent run.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        guard let tab = tabs.active, !tab.isLoading, !tab.isAgentLocked else { return nil }
        return tab.undoManager
    }

    /// The find bar's fields get an editor that sends Find menu commands (⌘G, ⌘E…) to the bar instead
    /// of opening AppKit's find panel.
    func windowWillReturnFieldEditor(_ sender: NSWindow, to client: Any?) -> Any? {
        guard let findBar, let field = client as? NSTextField, field.superview?.superview?.superview is FindBarView else {
            return nil
        }
        let editor = findFieldEditor ?? FindFieldEditor()
        editor.onFind = { [weak findBar] action in findBar?.perform(action) }
        findFieldEditor = editor
        return editor
    }

    func windowWillClose(_ notification: Notification) {
        agent?.windowWillClose()
    }
}
