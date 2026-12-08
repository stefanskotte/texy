import AppKit
import TexyCore

/// Themes: System plus the built-in and user themes (`themes/*.json`), with a live preview. Picking
/// one applies it to every tab at once (through settings.json and the app's settings observer).
@MainActor
final class ThemesPane: SettingsPane, NSTableViewDataSource, NSTableViewDelegate {
    private let store: SettingsStore
    private let themesDirectory: URL
    private let loadThemes: () -> [Theme]
    private var themes: [Theme] = []
    private let table = NSTableView()
    private let preview = NSTextView()
    /// Row 0 is "System".
    private static let systemRow = 0
    private var refreshing = false

    init(store: SettingsStore, themesDirectory: URL, loadThemes: @escaping () -> [Theme]) {
        self.store = store
        self.themesDirectory = themesDirectory
        self.loadThemes = loadThemes
        super.init(nibName: nil, bundle: nil)
        title = "Themes"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        let column = NSTableColumn(identifier: .init("theme"))
        column.title = "Theme"
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 22
        table.style = .inset
        table.dataSource = self
        table.delegate = self
        let listScroll = NSScrollView()
        listScroll.documentView = table
        listScroll.hasVerticalScroller = true
        listScroll.borderType = .bezelBorder

        preview.isEditable = false
        preview.isSelectable = false
        preview.textContainerInset = NSSize(width: 0, height: 8)
        preview.isVerticallyResizable = true
        preview.autoresizingMask = [.width]
        let previewScroll = NSScrollView()
        previewScroll.documentView = preview
        previewScroll.borderType = .bezelBorder
        previewScroll.hasVerticalScroller = false

        let reveal = NSButton.push("Reveal Themes Folder") { [weak self] in self?.revealFolder() }
        let note = NSTextField(wrappingLabelWithString:
            "Add your own themes as JSON files in the themes folder. They appear here the next time this pane opens.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor

        let content = NSView()
        for v in [listScroll, previewScroll, reveal, note] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            listScroll.topAnchor.constraint(equalTo: content.topAnchor),
            listScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            listScroll.widthAnchor.constraint(equalToConstant: 180),
            listScroll.heightAnchor.constraint(equalToConstant: 220),
            previewScroll.topAnchor.constraint(equalTo: content.topAnchor),
            previewScroll.leadingAnchor.constraint(equalTo: listScroll.trailingAnchor, constant: 12),
            previewScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            previewScroll.heightAnchor.constraint(equalTo: listScroll.heightAnchor),
            reveal.topAnchor.constraint(equalTo: listScroll.bottomAnchor, constant: 12),
            reveal.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: -6),
            note.firstBaselineAnchor.constraint(equalTo: reveal.firstBaselineAnchor),
            note.leadingAnchor.constraint(equalTo: reveal.trailingAnchor, constant: 8),
            note.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: reveal.bottomAnchor),
        ])
        view = makeRoot(height: 300, content: content)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        themes = loadThemes()   // picks up files added since the pane was last shown
        table.reloadData()
        refresh()
    }

    override func refresh() {
        refreshing = true
        defer { refreshing = false }
        let name = store.settings.theme
        let row = name == "system" ? Self.systemRow : (themes.firstIndex { $0.name == name }.map { $0 + 1 } ?? Self.systemRow)
        if table.selectedRow != row { table.selectRowIndexes([row], byExtendingSelection: false) }
        table.scrollRowToVisible(row)
        showPreview(row)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { themes.count + 1 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTextField(labelWithString: row == Self.systemRow ? "System (Light/Dark)" : themes[row - 1].name)
        cell.lineBreakMode = .byTruncatingTail
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0 else { return }
        showPreview(row)
        guard !refreshing else { return }
        let name = row == Self.systemRow ? "system" : themes[row - 1].name
        report(store.update { $0.theme = name })
    }

    // MARK: Preview

    private func theme(forRow row: Int) -> Theme {
        if row == Self.systemRow || !themes.indices.contains(row - 1) {
            return ThemeLibrary.resolve(name: "system", systemIsDark: ThemeApplier.systemIsDark, available: themes)
        }
        return themes[row - 1]
    }

    /// Sample text in the theme's colors: gutter, text, the current line, a selection and the caret.
    private func showPreview(_ row: Int) {
        let theme = theme(forRow: row)
        let s = store.settings
        let font = EditorFactory.font(named: s.fontName, size: min(s.fontSize, 14))
        let color = ThemeApplier.color
        let lines = [
            "# Texy — because it is.",
            "",
            "name,city,amount",
            "Åse,København,1200",
            "Zoë,Kraków,87.50",
            "",
            "Plain text, nothing else.",
        ]
        let text = NSMutableAttributedString()
        for (i, line) in lines.enumerated() {
            let gutter = NSAttributedString(string: String(format: " %2d  ", i + 1), attributes: [
                .font: font, .foregroundColor: color(theme.lineNumber), .backgroundColor: color(theme.lineNumberBackground),
            ])
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color(theme.text)]
            if i == 3 { attributes[.backgroundColor] = color(theme.currentLine) }
            let body = NSMutableAttributedString(string: " " + line + (i == 3 ? String(repeating: " ", count: 40) : "") + "\n",
                                                 attributes: attributes)
            if i == 4 {   // a selection on "Kraków"
                body.addAttribute(.backgroundColor, value: color(theme.selection), range: NSRange(location: 6, length: 6))
            }
            text.append(gutter)
            text.append(body)
        }
        preview.textStorage?.setAttributedString(text)
        preview.backgroundColor = color(theme.background)
        preview.enclosingScrollView?.backgroundColor = color(theme.background)
        preview.insertionPointColor = color(theme.caret)
        preview.appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
    }

    // MARK: Folder

    private func revealFolder() {
        do {
            try FileManager.default.createDirectory(at: themesDirectory, withIntermediateDirectories: true)
        } catch {
            return report("Couldn’t create the themes folder: \(error.localizedDescription)")
        }
        NSWorkspace.shared.open(themesDirectory)
    }
}
