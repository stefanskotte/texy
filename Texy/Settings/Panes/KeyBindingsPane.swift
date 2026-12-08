import AppKit
import TexyCore

/// Key Bindings: every command, grouped by menu, with its shortcut (click to record), its default and
/// a per-row Reset; a search field; Reset All; and the problems keybindings.json has (spec 7.5b).
///
/// Every edit goes through `ShortcutEdit.assign`: a combination another command uses is not taken
/// without asking ("⌘K is used by Ask Agent… — Reassign / Cancel"), and `KeybindingsStore.save`
/// refuses any map where one combination would trigger two commands. The file written is the
/// minimal `Keymap.diff`; the menus are updated as soon as it is written.
@MainActor
final class KeyBindingsPane: SettingsPane, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private enum Row {
        case group(String)
        case command(CommandSpec)
    }

    private let store: KeybindingsStore
    private let keymapDidChange: () -> Void
    private let table = NSTableView()
    private let search = NSSearchField()
    private var rows: [Row] = []

    private let conflictBar = NSStackView()
    private let conflictLabel = NSTextField(labelWithString: "")
    private var reassignButton: NSButton!
    private var cancelButton: NSButton!
    /// The edit waiting for Reassign.
    private var pending: (id: CommandID, combos: [KeyCombo])?
    private let issuesLabel = NSTextField(wrappingLabelWithString: "")

    private static let groupTitles: [MenuGroup: String] = [
        .app: "Texy", .file: "File", .edit: "Edit", .find: "Find", .view: "View", .tabs: "Tabs",
        .agent: "Agent", .window: "Window",
    ]

    init(store: KeybindingsStore, keymapDidChange: @escaping () -> Void) {
        self.store = store
        self.keymapDidChange = keymapDidChange
        super.init(nibName: nil, bundle: nil)
        title = "Key Bindings"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        search.placeholderString = "Search commands or shortcuts"
        search.delegate = self
        search.sendsSearchStringImmediately = true

        for (id, title, width) in [("command", "Command", 220.0), ("shortcut", "Shortcut", 130.0),
                                   ("default", "Default", 110.0), ("reset", "", 60.0)] {
            let column = NSTableColumn(identifier: .init(id))
            column.title = title
            column.width = width
            column.resizingMask = id == "command" ? .autoresizingMask : []
            table.addTableColumn(column)
        }
        table.rowHeight = 24
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.allowsColumnReordering = false
        table.selectionHighlightStyle = .none
        table.dataSource = self
        table.delegate = self
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        conflictLabel.textColor = .systemOrange
        conflictLabel.lineBreakMode = .byTruncatingTail
        conflictLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        reassignButton = .push("Reassign") { [weak self] in self?.reassign() }
        cancelButton = .push("Cancel") { [weak self] in self?.hideConflict() }
        for button in [reassignButton!, cancelButton!] { button.controlSize = .small }
        conflictBar.setViews([conflictLabel, reassignButton, cancelButton], in: .leading)
        conflictBar.spacing = 8
        conflictBar.isHidden = true

        issuesLabel.textColor = .systemRed
        issuesLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        issuesLabel.isSelectable = true
        issuesLabel.maximumNumberOfLines = 5

        let resetAll = NSButton.push("Reset All…") { [weak self] in self?.confirmResetAll() }
        let note = NSTextField(labelWithString: "Click a shortcut, then press keys. Esc cancels, Delete clears.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        let bottom = NSStackView(views: [note, NSView(), resetAll])
        bottom.distribution = .fill

        let content = NSStackView(views: [search, scroll, conflictBar, issuesLabel, bottom])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 8
        for v in [search, scroll, conflictBar, issuesLabel, bottom] {
            v.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        scroll.heightAnchor.constraint(equalToConstant: 300).isActive = true
        view = makeRoot(height: 470, content: content)
        refresh()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        stopRecording()
    }

    override func settingsWindowWillClose() {
        stopRecording()
        hideConflict()
    }

    /// The keymap or its file changed: rows, shortcuts and problems again.
    override func refresh() {
        rebuildRows()
        table.reloadData()
        showIssues()
    }

    private func stopRecording() {
        for row in 0..<table.numberOfRows {
            (table.view(atColumn: 1, row: row, makeIfNecessary: false) as? ShortcutRecorderField)?.stop()
        }
    }

    // MARK: Rows

    private func rebuildRows() {
        let query = search.stringValue.trimmingCharacters(in: .whitespaces)
        let specs = Dictionary(uniqueKeysWithValues: CommandCatalog.all.map { ($0.id, $0) })
        var result: [Row] = []
        for group in MenuLayout.groups {
            let matching = MenuLayout.sections(for: group).joined().compactMap { specs[$0] }.filter { matches($0, query) }
            guard !matching.isEmpty else { continue }
            result.append(.group(Self.groupTitles[group] ?? group.rawValue))
            result += matching.map(Row.command)
        }
        rows = result
    }

    private func matches(_ spec: CommandSpec, _ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        if spec.title.localizedCaseInsensitiveContains(query) { return true }
        let combos = (store.keymap.shortcuts[spec.id] ?? []) + spec.defaultKeys
        let compact = query.replacingOccurrences(of: " ", with: "").lowercased()
        return combos.contains {
            $0.displayString.lowercased().contains(compact) || $0.description.contains(compact)
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        refresh()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .group = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case let .group(title):
            let label = NSTextField(labelWithString: title)
            label.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            return label
        case let .command(spec):
            let current = store.keymap.shortcuts[spec.id] ?? []
            switch tableColumn?.identifier.rawValue {
            case "command":
                let label = NSTextField(labelWithString: spec.title)
                label.lineBreakMode = .byTruncatingTail
                return label
            case "shortcut":
                let field = ShortcutRecorderField()
                field.show(current)
                field.isEnabled = store.lastError == nil
                field.onRecord = { [weak self] combo in
                    self?.edit(spec.id, combos: combo.map { [$0] } ?? [])
                }
                field.onRejected = { [weak self] combo in
                    self?.showMessage("\(combo.displayString) would type text. Use ⌘ or ⌃ with it.")
                }
                return field
            case "default":
                let label = NSTextField(labelWithString: spec.defaultKeys.map(\.displayString).joined(separator: "  "))
                label.textColor = .secondaryLabelColor
                return label
            case "reset":
                guard current != spec.defaultKeys else { return nil }
                let button = NSButton.push("Reset") { [weak self] in self?.edit(spec.id, combos: spec.defaultKeys) }
                button.controlSize = .small
                button.isEnabled = store.lastError == nil
                return button
            default:
                return nil
            }
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    // MARK: Editing

    /// Gives `id` exactly `combos`. A conflict asks first; nothing is written until it is settled.
    /// An edit of keybindings.json that the watcher hasn't delivered yet is read first and nothing is
    /// written: the new map would be built on the old file and overwrite the edit.
    private func edit(_ id: CommandID, combos: [KeyCombo], reassign: Bool = false) {
        hideConflict()
        if store.reloadIfChanged() {
            keymapDidChange()   // menus, then refresh() of this pane
            showMessage("keybindings.json changed on disk and was reloaded. Record the shortcut again.")
            return
        }
        switch ShortcutEdit.assign(combos, to: id, in: store.keymap.shortcuts, reassign: reassign) {
        case let .conflict(conflicts):
            pending = (id, combos)
            var text = conflicts[0].message(catalog: CommandCatalog.all)   // "⌘K is used by Ask Agent…"
            if conflicts.count > 1 { text += " (and \(conflicts.count - 1) more)" }
            text += " —"
            showConflict(text)
        case let .applied(map):
            do {
                try store.save(desired: map)
            } catch {
                showMessage(error.localizedDescription)
                refresh()
                return
            }
            keymapDidChange()   // menus, then refresh() of this pane
        }
    }

    private func reassign() {
        guard let pending else { return hideConflict() }
        edit(pending.id, combos: pending.combos, reassign: true)
    }

    private func confirmResetAll() {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Reset all key bindings?"
        alert.informativeText = "Every command gets its default shortcut back, and keybindings.json is emptied."
        alert.addButton(withTitle: "Reset All")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            self.hideConflict()
            do {
                try self.store.resetAll()
            } catch {
                self.showMessage("Couldn’t write keybindings.json: \(error.localizedDescription)")
                return
            }
            self.keymapDidChange()
        }
    }

    // MARK: Messages

    private func showConflict(_ text: String) {
        conflictLabel.stringValue = text
        reassignButton.isHidden = false
        cancelButton.isHidden = false
        conflictBar.isHidden = false
    }

    /// A message without choices (in the same place as a conflict).
    private func showMessage(_ text: String) {
        pending = nil
        conflictLabel.stringValue = text
        reassignButton.isHidden = true
        cancelButton.isHidden = false
        conflictBar.isHidden = false
    }

    private func hideConflict() {
        pending = nil
        conflictBar.isHidden = true
    }

    /// What's wrong with keybindings.json: a syntax error (editing is off until it's fixed or reset),
    /// or entries that were skipped or overridden.
    private func showIssues() {
        var lines: [String] = []
        if let error = store.lastError {
            lines.append("keybindings.json" + (error.line.map { " line \($0)" } ?? "") + ": \(error.message)")
            lines.append("Fix the file, or use Reset All, to edit shortcuts here.")
        }
        let issues = store.keymap.issues
        lines += issues.prefix(3).map { "keybindings.json: \($0.message)" }
        if issues.count > 3 { lines.append("…and \(issues.count - 3) more") }
        issuesLabel.stringValue = lines.joined(separator: "\n")
        issuesLabel.isHidden = lines.isEmpty
    }
}
