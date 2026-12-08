import AppKit
import TexyCore

/// Texy → Settings… (spec 7.5b). Created on the first ⌘, and kept for reuse; never in the launch
/// path. Panes write their file at once on every change (no OK button), and refresh when the files
/// change on disk (the app delegate forwards the watchers' changes).
///
/// Panes load their view when first shown (`NSTabViewController`), so opening Settings on one pane
/// does no work for the others; in particular the Keychain is read only when the Agent pane appears.
@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    enum Pane: Int, CaseIterable {
        case general, editor, themes, keys, agent, updates
    }

    struct Dependencies {
        let settings: SettingsStore
        let keybindings: KeybindingsStore
        let secrets: SecretStoring
        let themesDirectory: URL
        /// Reads `themes/` again (and refreshes the app's cache).
        let loadThemes: () -> [Theme]
        /// The Keys pane wrote keybindings.json: apply the keymap to the menus.
        let keymapDidChange: () -> Void
        /// Sparkle; nil shows the Updates pane as a disabled placeholder.
        let updater: Updating?
        /// Posted when the updater's state changes (started, a check finished).
        var updaterDidChange: Notification.Name? = nil
    }

    private let tabs = NSTabViewController()
    private let panes: [SettingsPane]

    init(dependencies d: Dependencies) {
        panes = [
            GeneralPane(store: d.settings),
            EditorPane(store: d.settings),
            ThemesPane(store: d.settings, themesDirectory: d.themesDirectory, loadThemes: d.loadThemes),
            KeyBindingsPane(store: d.keybindings, keymapDidChange: d.keymapDidChange),
            AgentPane(store: d.settings, secrets: d.secrets),
            UpdatesPane(updater: d.updater, changeNotification: d.updaterDidChange),
        ]
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = []   // switch at once; the window resizes to the pane
        let symbols = ["gearshape", "textformat", "paintpalette", "keyboard", "sparkles", "arrow.triangle.2.circlepath"]
        for (pane, symbol) in zip(panes, symbols) {
            let item = NSTabViewItem(viewController: pane)
            item.label = pane.title ?? ""
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: pane.title)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.toolbarStyle = .preference
        super.init(window: window)
        window.delegate = self
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Brings the window forward, on `pane` if given (else where it was).
    func show(_ pane: Pane?) {
        if let pane { tabs.selectedTabViewItemIndex = pane.rawValue }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// settings.json changed (any source): loaded panes show the new values.
    func settingsDidChange() {
        for pane in panes where pane.isViewLoaded { pane.refresh() }
    }

    /// keybindings.json changed (any source).
    func keymapDidChange() {
        for case let pane as KeyBindingsPane in panes where pane.isViewLoaded { pane.refresh() }
    }

    func windowWillClose(_ notification: Notification) {
        for pane in panes where pane.isViewLoaded { pane.settingsWindowWillClose() }
    }
}

/// One Settings pane. `refresh()` puts the current values into the controls.
@MainActor
class SettingsPane: NSViewController {
    static let width: CGFloat = 600

    func refresh() {}
    func settingsWindowWillClose() {}

    /// The pane's root view: fixed width, `height` points tall. `content` fills the width inside the
    /// margins, or (a form, `centered`) keeps its own width and is centered.
    func makeRoot(height: CGFloat, content: NSView, centered: Bool = false) -> NSView {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: height))
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)
        let horizontal = centered ? [
            content.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            content.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 24),
        ] : [
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 24),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
        ]
        NSLayoutConstraint.activate(horizontal + [
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            content.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -20),
            root.widthAnchor.constraint(equalToConstant: Self.width),
            root.heightAnchor.constraint(equalToConstant: height),
        ])
        preferredContentSize = root.frame.size
        return root
    }

    /// A two-column form: right-aligned labels, controls on the left edge of the second column.
    func makeForm(_ rows: [(String, NSView)]) -> NSGridView {
        let grid = NSGridView(views: rows.map { label, control in
            [label.isEmpty ? NSGridCell.emptyContentView : NSTextField(labelWithString: label), control]
        })
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        return grid
    }

    /// Shows a settings write that didn't make it to disk (broken file, unwritable folder).
    func report(_ problem: String?) {
        guard let problem, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Settings not saved"
        alert.informativeText = problem
        alert.beginSheetModal(for: window)
    }
}

extension NSButton {
    /// A checkbox whose action is a closure.
    static func checkbox(_ title: String, _ action: @escaping @MainActor (Bool) -> Void) -> NSButton {
        let box = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        ClosureTarget.attach(to: box) { sender in action((sender as? NSButton)?.state == .on) }
        return box
    }

    /// A push button whose action is a closure.
    static func push(_ title: String, _ action: @escaping @MainActor () -> Void) -> NSButton {
        let button = NSButton(title: title, target: nil, action: nil)
        button.bezelStyle = .push
        ClosureTarget.attach(to: button) { _ in action() }
        return button
    }
}

/// Target/action as a closure, kept alive by the control.
@MainActor
final class ClosureTarget: NSObject {
    private let action: @MainActor (Any?) -> Void
    private static var key: UInt8 = 0

    private init(_ action: @escaping @MainActor (Any?) -> Void) { self.action = action }

    static func attach(to control: NSControl, _ action: @escaping @MainActor (Any?) -> Void) {
        let target = ClosureTarget(action)
        objc_setAssociatedObject(control, &key, target, .OBJC_ASSOCIATION_RETAIN)
        control.target = target
        control.action = #selector(fire(_:))
    }

    @objc private func fire(_ sender: Any?) { action(sender) }
}
