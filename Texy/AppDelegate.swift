import AppKit
import QuartzCore
import TexyCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var editor: (scroll: NSScrollView, text: EditorTextView)?
    private var ruler: LineNumberRulerView?
    private var statusBar: StatusBarView?
    private var settings = Settings()
    private var lineEnding: LineEnding = .lf
    private var encoding: String.Encoding = .utf8
    private var appearanceObservation: NSKeyValueObservation?
    private var appliedTheme: Theme?
    private var statusUpdatePending = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let frame = NSRect(x: 0, y: 0, width: 900, height: 600)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Texy"
        window.center()
        self.window = window

        let initialText = "Hello, Texy\n"
        lineEnding = LineEnding.detect(in: initialText)
        let content = makeContent(frame: frame, storage: NSTextStorage(string: initialText))
        window.contentView = content
        guard let text = editor?.text else {
            preconditionFailure("makeContent must create the editor")   // never wait forever in --measure-startup
        }
        window.makeFirstResponder(text)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        // The menu bar and the appearance observer are not needed for the first frame.
        StartupMetrics.stopAfterFirstFrame(hasDrawn: { text.hasDrawn }, afterFrame: { [weak self] in
            self?.finishLaunchingAfterFirstFrame()
        })
    }

    private func finishLaunchingAfterFirstFrame() {
        NSApp.mainMenu = Self.makeMainMenu()
        appearanceObservation = ThemeApplier.observeSystemAppearance { [weak self] in
            self?.applyTheme()
        }
        applyTheme()   // in case the appearance changed between launch and now
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    // MARK: Content

    /// Editor (with line-number ruler) above a status bar.
    private func makeContent(frame: NSRect, storage: NSTextStorage) -> NSView {
        let content = NSView(frame: frame)
        let statusHeight = StatusBarView.height

        // Resolve the theme once; the factory applies the editor colors (a whole-storage attribute
        // edit), and only the chrome is themed below, so nothing is applied twice before the first frame.
        let theme = ThemeApplier.resolve(name: settings.theme)
        let editor = EditorFactory.make(storage: storage, settings: settings, theme: theme)
        editor.scroll.frame = NSRect(x: 0, y: statusHeight, width: frame.width, height: frame.height - statusHeight)
        editor.scroll.autoresizingMask = [.width, .height]
        content.addSubview(editor.scroll)

        let ruler = LineNumberRulerView(textView: editor.text)
        editor.scroll.verticalRulerView = ruler
        editor.scroll.hasVerticalRuler = true
        editor.scroll.rulersVisible = settings.showLineNumbers

        let statusBar = StatusBarView(frame: NSRect(x: 0, y: 0, width: frame.width, height: statusHeight))
        statusBar.autoresizingMask = [.width, .maxYMargin]
        statusBar.encodingMenuProvider = { [weak self] in self?.encodingMenu() ?? NSMenu() }
        statusBar.lineEndingMenuProvider = { [weak self] in self?.lineEndingMenu() ?? NSMenu() }
        content.addSubview(statusBar)

        self.editor = editor
        self.ruler = ruler
        self.statusBar = statusBar

        statusBar.setEncoding(EncodingCatalog.info(for: encoding))
        statusBar.setLineEnding(lineEnding)
        appliedTheme = theme
        ThemeApplier.applyChrome(theme, to: editor.text, ruler: ruler, statusBar: statusBar)
        updateStatus()

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(textDidChangeStatus(_:)),
                           name: NSTextView.didChangeSelectionNotification, object: editor.text)
        center.addObserver(self, selector: #selector(textDidChangeStatus(_:)),
                           name: NSText.didChangeNotification, object: editor.text)
        return content
    }

    private func applyTheme() {
        guard let editor, let ruler, let statusBar else { return }
        let theme = ThemeApplier.resolve(name: settings.theme)
        guard theme != appliedTheme else { return }
        appliedTheme = theme
        ThemeApplier.apply(theme, to: editor.text, ruler: ruler, statusBar: statusBar)
    }

    /// Selection and text changes arrive twice per keystroke and on every drag event: coalesce
    /// them into one status update per run-loop turn.
    @objc private func textDidChangeStatus(_ note: Notification) {
        guard !statusUpdatePending else { return }
        statusUpdatePending = true
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.statusUpdatePending = false
                self.updateStatus()
            }
        }
    }

    private func updateStatus() {
        guard let text = editor?.text, let ruler, let statusBar, let storage = text.textStorage else { return }
        let string: NSString = storage.mutableString   // no copy (String bridging would copy)
        let caret = text.selectedRange().location
        let index = ruler.lineIndex
        let line = index.line(forOffset: caret)
        let column = TextMetrics.column(in: string, lineStart: index.offset(forLine: line) ?? 0, offset: caret)
        let selected = text.selectedRanges.reduce(0) { sum, value in
            sum + TextMetrics.composedLength(in: string, range: value.rangeValue)
        }
        statusBar.update(line: line + 1, column: column, selection: selected)
        statusBar.setSize(characters: storage.length)
    }

    // MARK: Status bar menus (conversion is wired in a later task; these show the current state)

    private func encodingMenu() -> NSMenu {
        let menu = NSMenu()
        for info in EncodingCatalog.common {
            let item = NSMenuItem(title: info.name, action: nil, keyEquivalent: "")
            item.state = info.encoding == encoding ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private func lineEndingMenu() -> NSMenu {
        let menu = NSMenu()
        for ending in [LineEnding.lf, .crlf, .cr] {
            let item = NSMenuItem(title: StatusFormat.lineEnding(ending), action: nil, keyEquivalent: "")
            item.state = ending == lineEnding ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    // MARK: Debug

    #if DEBUG
    @objc func debugToggleWrap(_ sender: Any?) {
        guard let editor else { return }
        settings.wordWrap.toggle()
        EditorFactory.applyWrap(settings.wordWrap, to: editor)
    }

    @objc func debugShowMessage(_ sender: Any?) {
        statusBar?.showMessage("Test message: disappears after 6 seconds")
    }
    #endif

    // MARK: Menus

    /// Temporary menus until the keymap-driven menu bar lands: the app menu, a standard Edit menu
    /// (needed for undo, the pasteboard and the find bar), and a Debug menu in Debug builds.
    private static func makeMainMenu() -> NSMenu {
        let main = NSMenu()
        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu(title: "Texy")
        appMenu.addItem(withTitle: "About Texy",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Texy", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu

        let editItem = NSMenuItem()
        main.addItem(editItem)
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        let find = NSMenu(title: "Find")
        func findAction(_ title: String, _ key: String, _ mods: NSEvent.ModifierFlags,
                        _ action: NSTextFinder.Action) {
            let item = NSMenuItem(title: title, action: #selector(NSTextView.performFindPanelAction(_:)),
                                  keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            item.tag = action.rawValue
            find.addItem(item)
        }
        findAction("Find…", "f", [.command], .showFindInterface)
        findAction("Find and Replace…", "f", [.command, .option], .showReplaceInterface)
        findAction("Find Next", "g", [.command], .nextMatch)
        findAction("Find Previous", "g", [.command, .shift], .previousMatch)
        findAction("Use Selection for Find", "e", [.command], .setSearchString)
        find.addItem(withTitle: "Jump to Selection",
                     action: #selector(NSResponder.centerSelectionInVisibleArea(_:)), keyEquivalent: "j")
        findItem.submenu = find
        edit.addItem(findItem)
        editItem.submenu = edit

        #if DEBUG
        let debugItem = NSMenuItem()
        main.addItem(debugItem)
        let debug = NSMenu(title: "Debug")
        let wrap = debug.addItem(withTitle: "Toggle Word Wrap",
                                 action: #selector(AppDelegate.debugToggleWrap(_:)), keyEquivalent: "w")
        wrap.keyEquivalentModifierMask = [.command, .option]
        debug.addItem(withTitle: "Show Test Message", action: #selector(AppDelegate.debugShowMessage(_:)),
                      keyEquivalent: "")
        debugItem.submenu = debug
        #endif
        return main
    }
}
