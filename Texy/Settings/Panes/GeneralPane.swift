import AppKit
import TexyCore
import UniformTypeIdentifiers

/// General: reopen session on launch, remember window frame, default encoding and line ending for new
/// files, fallback encoding, and the default app for text, CSV and log files.
@MainActor
final class GeneralPane: SettingsPane {
    private let store: SettingsStore
    private var reopen: NSButton!
    private var rememberFrame: NSButton!
    private let defaultEncoding = NSPopUpButton()
    private let lineEnding = NSPopUpButton()
    private let fallbackEncoding = NSPopUpButton()
    /// Default app: a label and a button per offered type, in `DefaultApps.offered` order.
    private var defaultLabels: [NSTextField] = []
    private var defaultButtons: [NSButton] = []
    private var makeAllDefault: NSButton!
    private let defaultMessage = NSTextField(wrappingLabelWithString: "")
    /// A change is waiting for macOS (which may be asking the user): buttons stay disabled meanwhile.
    private var changingDefaults = false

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

        var defaultRows: [(String, NSView)] = []
        for (index, type) in DefaultApps.offered.enumerated() {
            let label = NSTextField(labelWithString: type.title)
            let button = NSButton.push("Make Texy the default") { [weak self] in
                self?.makeDefault([DefaultApps.offered[index]])
            }
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            let row = NSStackView(views: [label, button])
            row.spacing = 8
            defaultLabels.append(label)
            defaultButtons.append(button)
            defaultRows.append((index == 0 ? "Default app:" : "", row))
        }
        makeAllDefault = .push("Make Texy the default for all") { [weak self] in
            guard let self else { return }
            let rows = self.currentDefaults()
            self.makeDefault(rows.filter(\.canMakeDefault).map(\.type))
        }
        defaultMessage.font = reopenNote.font
        defaultMessage.textColor = .systemRed
        defaultMessage.preferredMaxLayoutWidth = 380
        defaultMessage.isHidden = true

        let form = makeForm([
            ("On launch:", reopen), ("", reopenNote), ("", rememberFrame),
            ("New files:", defaultEncoding), ("", lineEnding),
            ("Fallback encoding:", fallbackEncoding), ("", fallbackNote),
        ] + defaultRows + [("", makeAllDefault), ("", defaultMessage)])
        form.row(at: 3).topPadding = 12
        form.row(at: 5).topPadding = 12
        form.row(at: 7).topPadding = 12
        // The labels share one width, so the buttons line up whatever app each type names. (Only
        // once they are in the form: a constraint between views without a common ancestor throws.)
        for label in defaultLabels {
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
            if label !== defaultLabels[0] {
                label.widthAnchor.constraint(equalTo: defaultLabels[0].widthAnchor).isActive = true
            }
        }
        view = makeRoot(height: 400, content: form, centered: true)
        refresh()
    }

    /// The defaults are read here, when the pane is shown, never at launch or while building the view.
    override func viewWillAppear() {
        super.viewWillAppear()
        refreshDefaults()
    }

    // MARK: Default app

    /// The current default app for each offered type, from Launch Services.
    private func currentDefaults() -> [DefaultApps.Row] {
        DefaultApps.rows(texyBundleID: Bundle.main.bundleIdentifier ?? "") { identifier in
            guard let type = UTType(identifier),
                  let url = NSWorkspace.shared.urlForApplication(toOpen: type) else { return nil }
            let bundle = Bundle(url: url)
            let name = bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? url.deletingPathExtension().lastPathComponent
            return .init(bundleID: bundle?.bundleIdentifier, name: name)
        }
    }

    private func refreshDefaults() {
        let rows = currentDefaults()
        for (row, (label, button)) in zip(rows, zip(defaultLabels, defaultButtons)) {
            label.stringValue = row.label
            button.isEnabled = row.canMakeDefault && !changingDefaults
        }
        makeAllDefault.isEnabled = !DefaultApps.allTexy(rows) && !changingDefaults
    }

    /// Asks Launch Services to make Texy the default for `types`, one after another (macOS may ask
    /// the user to confirm each). The labels are read again afterwards, whatever happened.
    private func makeDefault(_ types: [DefaultApps.FileType]) {
        guard !types.isEmpty, !changingDefaults else { return }
        changingDefaults = true
        defaultMessage.isHidden = true
        refreshDefaults()
        Task { @MainActor [weak self] in
            var failed: [DefaultApps.FileType] = []
            var reason: String?
            for type in types {
                guard let uttype = UTType(type.identifier) else { failed.append(type); continue }
                if let error = await Self.setDefault(uttype) {
                    failed.append(type)
                    reason = reason ?? error.localizedDescription
                }
            }
            guard let self else { return }
            self.changingDefaults = false
            if let message = DefaultApps.failureMessage(for: failed) {
                self.defaultMessage.stringValue = reason.map { "\(message) \($0)" } ?? message
                self.defaultMessage.isHidden = false
            }
            self.refreshDefaults()
        }
    }

    /// One change; nil on success. The completion handler may run on any thread.
    private static func setDefault(_ type: UTType) async -> Error? {
        await withCheckedContinuation { continuation in
            NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpen: type) { error in
                continuation.resume(returning: error)
            }
        }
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
