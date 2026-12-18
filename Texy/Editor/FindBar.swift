import AppKit
import os
import TexyCore

/// Texy's find bar: Find and Find and Replace with a regular-expression and a case toggle, in place of
/// NSTextFinder (which has no regex mode). One per window, created on the first find command (nothing
/// of it exists at launch); its view sits in the active tab's scroll view as that view's find bar.
@MainActor
final class FindBar: NSObject, NSTextFieldDelegate {
    /// Remembered across launches in the user defaults, read on first use only.
    private static let regexKey = "FindRegularExpression"
    private static let caseKey = "FindCaseSensitive"
    /// Above this length a search runs off the main thread, on a copy of the text.
    private static let asyncThreshold = 300_000
    /// Matches counted and kept at most.
    nonisolated static let matchLimit = 1_000_000

    private(set) var query = ""
    private var replaceText = ""
    private var isRegex = UserDefaults.standard.bool(forKey: FindBar.regexKey)
    private var isCaseSensitive = UserDefaults.standard.bool(forKey: FindBar.caseKey)

    private var pattern: FindPattern?
    private var patternInvalid = false
    /// Matches of `pattern` in the attached text, sorted; nil while a search is running or stale.
    private var matches: [NSRange]?
    /// Bumped by every search and every edit; a search whose generation is no longer current is
    /// dropped (and a background one stops early).
    private var generation = 0 {
        didSet { let g = generation; latestGeneration.withLock { $0 = g } }
    }
    private let latestGeneration = OSAllocatedUnfairLock(initialState: 0)
    /// Generation of the background search in flight, if any.
    private var searchingGeneration: Int?
    private var isSearching: Bool { searchingGeneration == generation }
    /// A search on the main thread gives up after this long (a pathological regex).
    private static let mainThreadBudget: TimeInterval = 0.3
    private var tooSlow = false

    private weak var scroll: NSScrollView?
    /// Holds the editor's scroll view; the bar goes along its top edge.
    private weak var container: NSView?
    private weak var text: EditorTextView?
    private weak var storage: NSTextStorage?
    private var view: FindBarView?
    private(set) var isVisible = false
    private var showsReplace = false
    /// Where the incremental search started: typing searches from here, not from the last match.
    private var searchOrigin = NSRange(location: 0, length: 0)
    private var highlighted: NSRange?
    private var researchPending = false
    private var pendingSelect = false
    private var applyingEdit = false

    // MARK: Attaching

    /// The editor the bar works on; nil when the active tab shows no editor. Moves the bar's view.
    func attach(container: NSView?, scroll: NSScrollView?, text: EditorTextView?) {
        guard text !== self.text else {
            if isVisible { installView() }
            return
        }
        detachView()
        self.container = container
        self.scroll = scroll
        self.text = text
        self.storage = text?.textStorage
        generation += 1
        matches = nil
        guard let text else { return removeView() }
        let center = NotificationCenter.default
        // The storage, not the view: reloads replace the text without NSText's change notification.
        center.addObserver(self, selector: #selector(storageDidProcessEditing(_:)),
                           name: NSTextStorage.didProcessEditingNotification, object: text.textStorage)
        if let clip = scroll?.contentView {
            clip.postsBoundsChangedNotifications = true
            center.addObserver(self, selector: #selector(clipDidScroll(_:)), name: NSView.boundsDidChangeNotification, object: clip)
        }
        if isVisible { installView() }
        research(select: false)
    }

    private func detachView() {
        clearHighlights()
        if let storage { NotificationCenter.default.removeObserver(self, name: nil, object: storage) }
        if let clip = scroll?.contentView { NotificationCenter.default.removeObserver(self, name: nil, object: clip) }
        removeView()
    }

    /// The bar along the container's top, the scroll view below it.
    private func installView() {
        guard let container, let scroll else { return }
        let view = self.view ?? makeView()
        view.setReplaceShown(showsReplace)
        let bounds = container.bounds
        let height = view.frame.height
        view.frame = NSRect(x: 0, y: bounds.maxY - height, width: bounds.width, height: height)
        view.autoresizingMask = [.width, .minYMargin]
        if view.superview !== container { container.addSubview(view, positioned: .above, relativeTo: scroll) }
        scroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - height))
    }

    private func removeView() {
        if let view, view.superview != nil {
            view.removeFromSuperview()
            if let container, let scroll, scroll.superview === container { scroll.frame = container.bounds }
        }
    }

    private func makeView() -> FindBarView {
        let v = FindBarView()
        v.findField.delegate = self
        v.replaceField.delegate = self
        v.findField.stringValue = query
        v.replaceField.stringValue = replaceText
        v.regexButton.state = isRegex ? .on : .off
        v.caseButton.state = isCaseSensitive ? .on : .off
        v.regexButton.target = self; v.regexButton.action = #selector(toggleRegex(_:))
        v.caseButton.target = self; v.caseButton.action = #selector(toggleCase(_:))
        v.navigation.target = self; v.navigation.action = #selector(navigate(_:))
        v.doneButton.target = self; v.doneButton.action = #selector(done(_:))
        v.replaceButton.target = self; v.replaceButton.action = #selector(replaceOne(_:))
        v.replaceAllButton.target = self; v.replaceAllButton.action = #selector(replaceAll(_:))
        view = v
        return v
    }

    // MARK: Commands (NSTextFinder.Action raw values, as the Find menu sends them)

    func perform(_ action: NSTextFinder.Action) {
        switch action {
        case .showFindInterface: show(replace: false)
        case .showReplaceInterface: show(replace: true)
        case .nextMatch: query.isEmpty ? show(replace: false) : step(forward: true)
        case .previousMatch: query.isEmpty ? show(replace: false) : step(forward: false)
        case .setSearchString: useSelection()
        case .hideFindInterface, .hideReplaceInterface: close()
        case .replaceAll: replaceAll(nil)
        case .replace: replaceOne(nil)
        case .replaceAndFind: replaceOne(nil)
        case .selectAll: selectAllMatches()
        default: NSSound.beep()
        }
    }

    func validate(_ action: NSTextFinder.Action) -> Bool {
        switch action {
        case .showFindInterface, .showReplaceInterface, .nextMatch, .previousMatch, .selectAll,
             .hideFindInterface, .hideReplaceInterface: return text != nil
        case .setSearchString: return (text?.selectedRange().length ?? 0) > 0
        case .replace, .replaceAll, .replaceAndFind: return text?.isEditable == true
        default: return false
        }
    }

    private func show(replace: Bool) {
        guard let text else { return NSSound.beep() }
        // Like Sublime: a selection on one line becomes the query, unless it is a match of the current one.
        let selection = text.selectedRange()
        if selection.length > 0, selection.length < 1000, let storage = text.textStorage,
           pattern?.replacement(for: selection, in: storage.mutableString, template: "") == nil {
            let selected = storage.mutableString.substring(with: selection)
            if !selected.contains(where: \.isNewline) {
                setQuery(FindPattern.query(finding: selected, regex: isRegex))
            }
        }
        showsReplace = replace
        isVisible = true
        installView()
        searchOrigin = NSRange(location: text.selectedRange().location, length: 0)
        research(select: false)
        guard let view else { return }
        let field = replace && !query.isEmpty ? view.replaceField : view.findField
        text.window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    func close() {
        guard isVisible else { return }
        isVisible = false
        clearHighlights()
        removeView()
        if let text { text.window?.makeFirstResponder(text) }
    }

    private func useSelection() {
        guard let text, let storage = text.textStorage else { return }
        let selection = text.selectedRange()
        guard selection.length > 0 else { return NSSound.beep() }
        setQuery(FindPattern.query(finding: storage.mutableString.substring(with: selection), regex: isRegex))
        searchOrigin = selection
        research(select: false)
    }

    private func setQuery(_ q: String) {
        query = q
        view?.findField.stringValue = q
    }

    // MARK: Searching

    private func compile() {
        patternInvalid = false
        do {
            pattern = try FindPattern(query: query, regex: isRegex, caseSensitive: isCaseSensitive)
        } catch {
            pattern = nil
            patternInvalid = true
        }
    }

    /// Recompiles and searches the attached text. With `select`, selects the first match from the
    /// search origin (incremental search).
    private func research(select: Bool) {
        generation += 1
        searchingGeneration = nil
        tooSlow = false
        compile()
        matches = nil
        guard let text, let storage = text.textStorage, let pattern else {
            matches = []
            clearHighlights()
            updateStatus()
            return
        }
        let doc = storage.mutableString
        if doc.length <= Self.asyncThreshold {
            let deadline = Date(timeIntervalSinceNow: Self.mainThreadBudget)
            guard let found = pattern.ranges(in: doc, limit: Self.matchLimit, shouldStop: { Date() > deadline }) else {
                tooSlow = true
                clearHighlights()
                updateStatus()
                return
            }
            finish(found, select: select)
            return
        }
        // A copy, so the search never reads text that is being edited.
        let snapshot = Snapshot(doc.copy() as! NSString, pattern)
        let token = generation
        let latest = latestGeneration
        searchingGeneration = token
        updateStatus()
        DispatchQueue.global(qos: .userInitiated).async {
            let found = snapshot.pattern.ranges(in: snapshot.text, limit: FindBar.matchLimit,
                                                shouldStop: { latest.withLock { $0 } != token })
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard token == self.generation, let found,
                          snapshot.text.length == self.text?.textStorage?.length else { return }
                    self.searchingGeneration = nil
                    self.finish(found, select: select)
                }
            }
        }
    }

    private struct Snapshot: @unchecked Sendable {
        let text: NSString
        let pattern: FindPattern
        init(_ text: NSString, _ pattern: FindPattern) { self.text = text; self.pattern = pattern }
    }

    private func finish(_ found: [NSRange], select: Bool) {
        matches = found
        // From the origin itself: a match starting there counts; wraps to the first.
        if select, let text, let match = found.first(where: { $0.location >= searchOrigin.location && $0.length > 0 })
            ?? found.first(where: { $0.length > 0 }) {
            reveal(match, in: text)
        }
        refreshHighlights()
        updateStatus()
    }

    /// Any change to the text makes the matches stale at once. With the bar open they are searched
    /// again after a burst of edits; with it closed, only when a find command needs them.
    @objc private func storageDidProcessEditing(_ note: Notification) {
        guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
        generation += 1
        searchingGeneration = nil
        matches = nil
        if isVisible, !applyingEdit { scheduleResearch(select: false) }
    }

    /// Coalesced: one search per burst of edits or of typing in the find field.
    private func scheduleResearch(select: Bool) {
        pendingSelect = pendingSelect || select
        guard !researchPending else { return }
        researchPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.researchPending = false
                let select = self.pendingSelect
                self.pendingSelect = false
                self.research(select: select)
            }
        }
    }

    @objc private func clipDidScroll(_ note: Notification) { refreshHighlights() }

    private func step(forward: Bool) {
        guard let text else { return }
        if matches == nil, !isSearching, !researchPending, !tooSlow { research(select: false) }
        if text.carets != nil { text.collapseCarets() }
        let selection = text.selectedRange()
        // A search still running (large text) or an edit not searched yet: look for the one match directly.
        guard let matches else {
            guard let match = directMatch(from: selection, forward: forward, in: text) else { return NSSound.beep() }
            reveal(match, in: text)
            return
        }
        guard !matches.isEmpty else { return NSSound.beep() }
        guard let i = forward ? FindPattern.next(after: selection, in: matches)
                              : FindPattern.previous(before: selection, in: matches) else { return NSSound.beep() }
        reveal(matches[i], in: text)
        searchOrigin = matches[i]
        updateStatus()
    }

    /// The next or previous match found without the full list, within the main-thread budget.
    private func directMatch(from selection: NSRange, forward: Bool, in text: EditorTextView) -> NSRange? {
        guard let pattern, let doc = text.textStorage?.mutableString, NSMaxRange(selection) <= doc.length else { return nil }
        let deadline = Date(timeIntervalSinceNow: Self.mainThreadBudget)
        let stop = { Date() > deadline }
        if forward {
            let from = NSMaxRange(selection)
            let after = NSRange(location: from, length: doc.length - from)
            if let found = pattern.ranges(in: doc, range: after, limit: 2, shouldStop: stop)?.first(where: { $0 != selection }) {
                return found
            }
            return pattern.ranges(in: doc, range: NSRange(location: 0, length: doc.length), limit: 1, shouldStop: stop)?.first
        }
        // Backward: the last match ending at or before `end`, in windows that double backwards from it.
        func last(before end: Int) -> NSRange? {
            var size = 65_536
            while true {
                let start = max(0, end - size)
                guard let found = pattern.ranges(in: doc, range: NSRange(location: start, length: end - start),
                                                 limit: Self.matchLimit, shouldStop: stop) else { return nil }
                if let match = found.last { return match }
                if start == 0 { return nil }
                size *= 2
            }
        }
        return last(before: selection.location) ?? last(before: doc.length)
    }

    private func reveal(_ range: NSRange, in text: EditorTextView) {
        guard NSMaxRange(range) <= text.textStorage?.length ?? 0 else { return }
        text.setSelectedRange(range)
        text.scrollRangeToVisible(range)
        if range.length > 0 { text.showFindIndicator(for: range) }
    }

    /// The bar's matches in `text` for ⌘D and ⌃⌘G while the bar is open on it (nil when it isn't).
    /// When they are not ready yet they are searched now, within the main-thread budget; empty when
    /// that fails, so the command beeps instead of falling back to another kind of match.
    func currentMatches(for text: EditorTextView) -> [NSRange]? {
        guard isVisible, text === self.text, let pattern else { return nil }
        if let matches { return matches }
        guard let doc = text.textStorage?.mutableString else { return [] }
        let deadline = Date(timeIntervalSinceNow: Self.mainThreadBudget * 3)
        guard let found = pattern.ranges(in: doc, limit: Self.matchLimit, shouldStop: { Date() > deadline }) else { return [] }
        generation += 1
        searchingGeneration = nil
        finish(found, select: false)
        return found
    }

    /// ⌥Return in the find field: a cursor on every match, like Sublime's Find All.
    private func selectAllMatches() {
        guard let text else { return }
        text.window?.makeFirstResponder(text)
        text.selectAllMatches()
    }

    // MARK: Replacing

    @objc private func replaceOne(_ sender: Any?) {
        guard let text, let storage = text.textStorage, let pattern else { return NSSound.beep() }
        guard text.isEditable else { return NSSound.beep() }
        if text.carets != nil { text.collapseCarets() }
        let selection = text.selectedRange()
        if let replacement = pattern.replacement(for: selection, in: storage.mutableString, template: replaceText) {
            guard apply(range: selection, replacement: replacement, name: "Replace") else { return NSSound.beep() }
            text.setSelectedRange(NSRange(location: selection.location + (replacement as NSString).length, length: 0))
            research(select: false)
        }
        step(forward: true)
    }

    @objc private func replaceAll(_ sender: Any?) {
        guard let text, let storage = text.textStorage, let pattern, text.isEditable else { return NSSound.beep() }
        if text.carets != nil { text.collapseCarets() }
        guard let all = pattern.replaceAll(in: storage.mutableString, template: replaceText),
              apply(range: all.range, replacement: all.replacement, name: "Replace All") else { return NSSound.beep() }
        text.setSelectedRange(NSRange(location: all.range.location, length: 0))
        research(select: false)
        view?.status.stringValue = all.count == 1 ? "Replaced 1" : "Replaced \(all.count)"
    }

    /// One edit, one undo step, through the text view (so the line index, dirty state and status
    /// follow). False when the view refused it.
    @discardableResult
    private func apply(range: NSRange, replacement: String, name: String) -> Bool {
        guard let text, let storage = text.textStorage else { return false }
        applyingEdit = true
        defer { applyingEdit = false }
        text.breakUndoCoalescing()
        guard text.shouldChangeText(in: range, replacementString: replacement) else { return false }
        storage.replaceCharacters(in: range, with: replacement)
        text.didChangeText()
        text.undoManager?.setActionName(name)
        text.breakUndoCoalescing()
        return true
    }

    // MARK: Highlights

    private static let highlightColor = NSColor.systemYellow.withAlphaComponent(0.35)

    /// Marks the matches in the visible text (temporary attributes: not in the document, not undoable).
    private func refreshHighlights() {
        clearHighlights()
        guard isVisible, let text, let matches, !matches.isEmpty,
              let layoutManager = text.layoutManager, let container = text.textContainer else { return }
        let glyphs = layoutManager.glyphRange(forBoundingRect: text.visibleRect, in: container)
        let visible = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var lo = 0, hi = matches.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(matches[mid]) <= visible.location { lo = mid + 1 } else { hi = mid }
        }
        var i = lo
        while i < matches.count, matches[i].location < NSMaxRange(visible) {
            if matches[i].length > 0 {
                layoutManager.addTemporaryAttribute(.backgroundColor, value: Self.highlightColor, forCharacterRange: matches[i])
            }
            i += 1
        }
        highlighted = visible
    }

    private func clearHighlights() {
        guard let range = highlighted, let layoutManager = text?.layoutManager, let length = text?.textStorage?.length else {
            highlighted = nil
            return
        }
        let clamped = NSIntersectionRange(range, NSRange(location: 0, length: length))
        layoutManager.removeTemporaryAttribute(.backgroundColor, forCharacterRange: clamped)
        highlighted = nil
    }

    // MARK: Status

    private func updateStatus() {
        guard let view else { return }
        view.setInvalid(patternInvalid)
        if patternInvalid { view.status.stringValue = "Invalid pattern"; return }
        guard pattern != nil else { view.status.stringValue = ""; return }
        if tooSlow { view.status.stringValue = "Too slow to search"; return }
        guard let matches else { view.status.stringValue = "Searching…"; return }
        if matches.isEmpty { view.status.stringValue = "No results"; return }
        let total = matches.count >= Self.matchLimit ? "\(matches.count)+" : "\(matches.count)"
        if let text, let i = FindPattern.index(of: text.selectedRange(), in: matches) {
            view.status.stringValue = "\(i + 1) of \(total)"
        } else {
            view.status.stringValue = matches.count == 1 ? "1 match" : "\(total) matches"
        }
    }

    // MARK: Controls

    @objc private func toggleRegex(_ sender: NSButton) {
        isRegex = sender.state == .on
        UserDefaults.standard.set(isRegex, forKey: Self.regexKey)
        research(select: true)
    }

    @objc private func toggleCase(_ sender: NSButton) {
        isCaseSensitive = sender.state == .on
        UserDefaults.standard.set(isCaseSensitive, forKey: Self.caseKey)
        research(select: true)
    }

    @objc private func navigate(_ sender: NSSegmentedControl) {
        step(forward: sender.selectedSegment == 1)
    }

    @objc private func done(_ sender: Any?) { close() }

    func controlTextDidChange(_ note: Notification) {
        guard let view, let field = note.object as? NSTextField else { return }
        if field === view.findField {
            query = field.stringValue
            // A large text is searched once typing pauses, not per keystroke.
            if (text?.textStorage?.length ?? 0) > Self.asyncThreshold {
                generation += 1
                matches = nil
                scheduleResearch(select: true)
            } else {
                research(select: true)
            }
        } else if field === view.replaceField {
            replaceText = field.stringValue
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard let view else { return false }
        let flags = NSApp.currentEvent?.modifierFlags.intersection(.deviceIndependentFlagsMask) ?? []
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            if control === view.replaceField {
                flags.contains(.option) ? replaceAll(nil) : replaceOne(nil)
            } else if flags.contains(.option) {
                selectAllMatches()
            } else {
                step(forward: !flags.contains(.shift))
            }
            return true
        default:
            return false
        }
    }
}

/// The bar's controls: the find row, and the replace row under it when shown.
@MainActor
final class FindBarView: NSView {
    let findField = NSTextField()
    let replaceField = NSTextField()
    let regexButton = NSButton(title: ".*", target: nil, action: nil)
    let caseButton = NSButton(title: "Aa", target: nil, action: nil)
    let navigation = NSSegmentedControl()
    let status = NSTextField(labelWithString: "")
    let doneButton = NSButton(title: "Done", target: nil, action: nil)
    let replaceButton = NSButton(title: "Replace", target: nil, action: nil)
    let replaceAllButton = NSButton(title: "All", target: nil, action: nil)
    private let replaceRow: NSStackView
    private let rows: NSStackView
    private static let rowHeight: CGFloat = 28

    init() {
        for (field, hint) in [(findField, "Find"), (replaceField, "Replace")] {
            field.placeholderString = hint
            field.bezelStyle = .roundedBezel
            field.controlSize = .small
            field.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
            field.cell?.wraps = false
            field.lineBreakMode = .byClipping
        }
        for (button, tip) in [(regexButton, "Regular Expression (⌥⌘R)"), (caseButton, "Match Case (⌥⌘C)")] {
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .push
            button.controlSize = .small
            button.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
            button.toolTip = tip
            button.setContentHuggingPriority(.required, for: .horizontal)
        }
        navigation.segmentCount = 2
        navigation.trackingMode = .momentary
        navigation.controlSize = .small
        navigation.setImage(NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous"), forSegment: 0)
        navigation.setImage(NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next"), forSegment: 1)
        navigation.setToolTip("Previous", forSegment: 0)
        navigation.setToolTip("Next", forSegment: 1)
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.alignment = .right
        status.lineBreakMode = .byTruncatingHead
        status.widthAnchor.constraint(equalToConstant: 110).isActive = true
        for button in [doneButton, replaceButton, replaceAllButton] {
            button.bezelStyle = .push
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        }
        for button in [doneButton, replaceButton] { button.widthAnchor.constraint(equalToConstant: 64).isActive = true }
        replaceAllButton.widthAnchor.constraint(equalToConstant: 44).isActive = true
        replaceAllButton.toolTip = "Replace All"

        let findRow = NSStackView(views: [findField, regexButton, caseButton, navigation, status, doneButton])
        replaceRow = NSStackView(views: [replaceField, replaceButton, replaceAllButton])
        for row in [findRow, replaceRow] {
            row.orientation = .horizontal
            row.spacing = 6
            row.alignment = .centerY
            row.heightAnchor.constraint(equalToConstant: Self.rowHeight).isActive = true
        }
        // The replace field lines up with the find field.
        rows = NSStackView(views: [findRow, replaceRow])
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.edgeInsets = NSEdgeInsets(top: 2, left: 8, bottom: 2, right: 8)
        rows.translatesAutoresizingMaskIntoConstraints = false
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: Self.rowHeight + 4))
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.leadingAnchor.constraint(equalTo: leadingAnchor),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor),
            rows.topAnchor.constraint(equalTo: topAnchor),
            findRow.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -16),
            replaceField.widthAnchor.constraint(equalTo: findField.widthAnchor),
        ])
        findField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        replaceField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        autoresizingMask = [.width]
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Sublime's toggles while a bar field has focus: ⌥⌘R regular expression, ⌥⌘C match case.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let editor = window?.firstResponder as? NSText,
              editor.delegate === findField || editor.delegate === replaceField,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .option] else {
            return super.performKeyEquivalent(with: event)
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "r": regexButton.performClick(nil)
        case "c": caseButton.performClick(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    func setReplaceShown(_ shown: Bool) {
        replaceRow.isHidden = !shown
        setFrameSize(NSSize(width: frame.width, height: (shown ? 2 : 1) * Self.rowHeight + 4))
    }

    func setInvalid(_ invalid: Bool) {
        findField.textColor = invalid ? .systemRed : .controlTextColor
    }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // The dirty rect can reach past the bounds (views don't clip by default): fill only our own.
        NSColor.windowBackgroundColor.setFill()
        bounds.intersection(dirtyRect).fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).intersection(dirtyRect).fill()
    }
}

/// Field editor of the find bar's fields: Find menu commands go to the bar.
@MainActor
final class FindFieldEditor: NSTextView {
    var onFind: ((NSTextFinder.Action) -> Void)?

    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        isFieldEditor = true
        isRichText = false
        usesFindBar = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isContinuousSpellCheckingEnabled = false
    }

    /// With its own text system: a nil container would leave the editor without one.
    convenience init() {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        layoutManager.addTextContainer(container)
        self.init(frame: .zero, textContainer: container)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func performFindPanelAction(_ sender: Any?) {
        guard let action = EditorTextView.finderAction(sender) else { return NSSound.beep() }
        onFind?(action)
    }

    override func performTextFinderAction(_ sender: Any?) { performFindPanelAction(sender) }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(performFindPanelAction(_:)) || item.action == #selector(performTextFinderAction(_:)) {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(performFindPanelAction(_:)) || item.action == #selector(performTextFinderAction(_:)) {
            return true
        }
        return super.validateMenuItem(item)
    }
}
