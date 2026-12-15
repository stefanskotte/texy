import AppKit
import TexyCore

/// Editor: font (font panel, fixed-width fonts only), tab size, spaces vs tabs, word wrap, line numbers.
@MainActor
final class EditorPane: SettingsPane, NSFontChanging {
    private let store: SettingsStore
    private let fontLabel = NSTextField(labelWithString: "")
    private let fontNote = NSTextField(labelWithString: "")
    private let tabSizeField = NSTextField()
    private let tabSizeStepper = NSStepper()
    private var insertSpaces: NSButton!
    private var wordWrap: NSButton!
    private var lineNumbers: NSButton!
    /// The font panel is ours while it was opened from here.
    private var ownsFontPanel = false

    init(store: SettingsStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
        title = "Editor"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        let choose = NSButton.push("Select…") { [weak self] in self?.showFontPanel() }
        fontNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        fontNote.textColor = .systemRed
        let fontRow = NSStackView(views: [fontLabel, choose])
        fontRow.spacing = 8

        let formatter = NumberFormatter()
        formatter.minimum = 1
        formatter.maximum = 16
        formatter.allowsFloats = false
        tabSizeField.formatter = formatter
        tabSizeField.alignment = .right
        tabSizeField.widthAnchor.constraint(equalToConstant: 44).isActive = true
        tabSizeStepper.minValue = 1
        tabSizeStepper.maxValue = 16
        tabSizeStepper.increment = 1
        tabSizeStepper.valueWraps = false
        ClosureTarget.attach(to: tabSizeStepper) { [weak self] _ in
            guard let self else { return }
            self.setTabSize(self.tabSizeStepper.integerValue)
        }
        ClosureTarget.attach(to: tabSizeField) { [weak self] _ in
            guard let self else { return }
            self.setTabSize(self.tabSizeField.integerValue)
        }
        let tabRow = NSStackView(views: [tabSizeField, tabSizeStepper, NSTextField(labelWithString: "spaces wide")])
        tabRow.spacing = 6

        insertSpaces = .checkbox("Insert spaces instead of tabs") { [weak self] on in self?.save { $0.insertSpaces = on } }
        wordWrap = .checkbox("Wrap long lines") { [weak self] on in self?.save { $0.wordWrap = on } }
        lineNumbers = .checkbox("Show line numbers") { [weak self] on in self?.save { $0.showLineNumbers = on } }

        let form = makeForm([
            ("Font:", fontRow), ("", fontNote),
            ("Tab size:", tabRow), ("", insertSpaces),
            ("View:", wordWrap), ("", lineNumbers),
        ])
        form.row(at: 2).topPadding = 8
        form.row(at: 4).topPadding = 12
        view = makeRoot(height: 230, content: form, centered: true)
        refresh()
    }

    override func refresh() {
        let s = store.savedSettings   // the Settings window edits what's saved, not View → Zoom In
        let font = EditorFactory.font(named: s.fontName, size: s.fontSize)
        fontLabel.stringValue = "\(Self.displayName(of: font, settingsName: s.fontName)) \(Self.points(font.pointSize))"
        if tabSizeField.currentEditor() == nil { tabSizeField.integerValue = s.tabSize }   // not while typed into
        tabSizeStepper.integerValue = s.tabSize
        insertSpaces.state = s.insertSpaces ? .on : .off
        wordWrap.state = s.wordWrap ? .on : .off
        lineNumbers.state = s.showLineNumbers ? .on : .off
        if ownsFontPanel { NSFontManager.shared.setSelectedFont(font, isMultiple: false) }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        releaseFontPanel()
    }

    override func settingsWindowWillClose() {
        releaseFontPanel()
    }

    private func setTabSize(_ size: Int) {
        let clamped = min(16, max(1, size))
        save { $0.tabSize = clamped }
        refresh()   // shows the clamped value
    }

    private func save(_ change: (inout Settings) -> Void) {
        report(store.update(change))
    }

    // MARK: Font panel

    private func showFontPanel() {
        let s = store.savedSettings
        let manager = NSFontManager.shared
        manager.target = self
        manager.action = #selector(changeFont(_:))
        manager.setSelectedFont(EditorFactory.font(named: s.fontName, size: s.fontSize), isMultiple: false)
        ownsFontPanel = true
        fontNote.stringValue = ""
        manager.orderFrontFontPanel(self)
    }

    private func releaseFontPanel() {
        guard ownsFontPanel else { return }
        ownsFontPanel = false
        let manager = NSFontManager.shared
        if manager.target === self { manager.target = nil }
        if manager.fontPanel(false)?.isVisible == true { manager.fontPanel(false)?.orderOut(nil) }
    }

    /// The font panel offers every font; only fixed-width ones are taken (the editor's columns,
    /// indentation and line commands assume them).
    @objc func changeFont(_ sender: NSFontManager?) {
        guard ownsFontPanel else { return }
        let manager = sender ?? NSFontManager.shared
        let current = EditorFactory.font(named: store.savedSettings.fontName, size: store.savedSettings.fontSize)
        let chosen = manager.convert(current)
        guard Self.isFixedPitch(chosen) else {
            fontNote.stringValue = "“\(chosen.displayName ?? chosen.fontName)” isn’t a fixed-width font. Choose another."
            return
        }
        fontNote.stringValue = ""
        let name = Self.settingsName(of: chosen)
        let size = Double(chosen.pointSize)
        save { $0.fontName = name; $0.fontSize = size }
        refresh()
    }

    func validModesForFontPanel(_ fontPanel: NSFontPanel) -> NSFontPanel.ModeMask {
        [.collection, .face, .size]
    }

    static func isFixedPitch(_ font: NSFont) -> Bool {
        font.isFixedPitch || font.fontDescriptor.symbolicTraits.contains(.monoSpace)
    }

    /// The system monospaced font has a private name (".SFNSMono…"); settings.json calls it
    /// "SFMono-Regular", which `EditorFactory.font` maps back.
    static func settingsName(of font: NSFont) -> String {
        font.fontName.hasPrefix(".") ? "SFMono-Regular" : font.fontName
    }

    static func displayName(of font: NSFont, settingsName: String) -> String {
        settingsName == "SFMono-Regular" || settingsName.isEmpty ? "SF Mono" : (font.displayName ?? font.fontName)
    }

    static func points(_ size: CGFloat) -> String {
        size.rounded() == size ? "\(Int(size)) pt" : String(format: "%.1f pt", size)
    }
}
