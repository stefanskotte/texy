import AppKit
import TexyCore

/// General: reopen session on launch, remember window frame, default encoding and line ending for new files, fallback encoding.
@MainActor
final class GeneralPane: SettingsPane {
    private let store: SettingsStore
    private var reopen: NSButton!
    private var rememberFrame: NSButton!
    private let defaultEncoding = NSPopUpButton()
    private let lineEnding = NSPopUpButton()
    private let fallbackEncoding = NSPopUpButton()

    init(store: SettingsStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
        title = "General"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        reopen = .checkbox("Reopen files from the last session") { [weak self] on in
            self?.save { $0.reopenSessionOnLaunch = on }
        }
        rememberFrame = .checkbox("Remember window size and position") { [weak self] on in
            self?.save { $0.rememberWindowFrame = on }
        }
        let reopenNote = NSTextField(wrappingLabelWithString:
            "Unsaved and untitled tabs always come back, whatever this says.")
        reopenNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        reopenNote.textColor = .secondaryLabelColor
        reopenNote.preferredMaxLayoutWidth = 380

        Self.fillEncodings(defaultEncoding)
        Self.fillEncodings(fallbackEncoding)
        for (ending, title) in [(LineEnding.lf, "LF (macOS, Unix)"), (.crlf, "CRLF (Windows)"), (.cr, "CR (classic Mac)")] {
            lineEnding.addItem(withTitle: title)
            lineEnding.lastItem?.representedObject = ending.rawValue
        }
        ClosureTarget.attach(to: defaultEncoding) { [weak self] _ in
            guard let name = self?.defaultEncoding.selectedItem?.representedObject as? String else { return }
            self?.save { $0.defaultEncoding = name }
        }
        ClosureTarget.attach(to: fallbackEncoding) { [weak self] _ in
            guard let name = self?.fallbackEncoding.selectedItem?.representedObject as? String else { return }
            self?.save { $0.fallbackEncoding = name }
        }
        ClosureTarget.attach(to: lineEnding) { [weak self] _ in
            guard let raw = self?.lineEnding.selectedItem?.representedObject as? String,
                  let ending = LineEnding(rawValue: raw) else { return }
            self?.save { $0.defaultLineEnding = ending }
        }
        let fallbackNote = NSTextField(wrappingLabelWithString:
            "Used when a file’s encoding can’t be detected.")
        fallbackNote.font = reopenNote.font
        fallbackNote.textColor = .secondaryLabelColor

        let form = makeForm([
            ("On launch:", reopen), ("", reopenNote), ("", rememberFrame),
            ("New files:", defaultEncoding), ("", lineEnding),
            ("Fallback encoding:", fallbackEncoding), ("", fallbackNote),
        ])
        form.row(at: 3).topPadding = 12
        form.row(at: 5).topPadding = 12
        view = makeRoot(height: 255, content: form, centered: true)
        refresh()
    }

    override func refresh() {
        let s = store.settings
        reopen.state = s.reopenSessionOnLaunch ? .on : .off
        rememberFrame.state = s.rememberWindowFrame ? .on : .off
        Self.select(s.defaultEncoding, in: defaultEncoding)
        Self.select(s.fallbackEncoding, in: fallbackEncoding)
        let ending = s.defaultLineEnding == .mixed ? LineEnding.lf : s.defaultLineEnding
        if let item = lineEnding.itemArray.first(where: { $0.representedObject as? String == ending.rawValue }) {
            lineEnding.select(item)
        }
    }

    private func save(_ change: (inout Settings) -> Void) {
        report(store.update(change))
    }

    /// The common encodings, then every other one grouped by script (as in File → Reopen with Encoding).
    /// Items carry their settings.json name.
    static func fillEncodings(_ popup: NSPopUpButton) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        var seen = Set<String>()
        func add(_ info: EncodingInfo) {
            let name = EncodingCatalog.settingsName(info.encoding)
            guard seen.insert(name).inserted else { return }
            let item = NSMenuItem(title: info.name, action: nil, keyEquivalent: "")
            item.representedObject = name
            menu.addItem(item)
        }
        EncodingCatalog.common.forEach(add)
        var script: String?
        for info in EncodingCatalog.all {
            if info.script != script {
                menu.addItem(.separator())
                menu.addItem(.sectionHeader(title: script == nil ? "More — \(info.script)" : info.script))
                script = info.script
            }
            add(info)
        }
        popup.menu = menu
    }

    /// Selects `name`; a name Texy doesn't know (hand-edited file) is shown as such.
    static func select(_ name: String, in popup: NSPopUpButton) {
        let key = name.lowercased()
        if let item = popup.itemArray.first(where: { $0.representedObject as? String == key }) {
            popup.select(item)
            return
        }
        let known = EncodingCatalog.encoding(settingsName: key).map { EncodingCatalog.settingsName($0) }
        if let known, let item = popup.itemArray.first(where: { $0.representedObject as? String == known }) {
            popup.select(item)
            return
        }
        popup.itemArray.filter { $0.tag == -1 }.forEach { popup.menu?.removeItem($0) }
        let item = NSMenuItem(title: "Unknown (\(name))", action: nil, keyEquivalent: "")
        item.tag = -1
        item.isEnabled = false
        popup.menu?.insertItem(item, at: 0)
        popup.select(item)
    }
}
