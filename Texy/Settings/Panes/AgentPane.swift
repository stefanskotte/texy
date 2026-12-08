import AppKit
import TexyCore

/// Agent: provider, API key (Keychain), Test Connection, model, max output tokens, extra system prompt.
///
/// The Keychain is read only when this pane appears (never at launch, never when Settings opens on
/// another pane), and the key is only ever shown masked (`KeyMask`). It is not kept in memory.
@MainActor
final class AgentPane: SettingsPane, NSTextViewDelegate, NSTextFieldDelegate {
    private let store: SettingsStore
    private let secrets: SecretStoring

    private let provider = NSPopUpButton()
    private let keyStatus = NSTextField(labelWithString: "")
    private var setKeyButton: NSButton!
    private var removeKeyButton: NSButton!
    private var testButton: NSButton!
    private let testSpinner = NSProgressIndicator()
    private let testResult = NSTextField(wrappingLabelWithString: "")
    private let model = NSPopUpButton()
    private let maxTokens = NSTextField()
    private let prompt = NSTextView()
    private var testTask: Task<Void, Never>?
    private var promptSave: DispatchWorkItem?
    private var hasKey = false

    init(store: SettingsStore, secrets: SecretStoring) {
        self.store = store
        self.secrets = secrets
        super.init(nibName: nil, bundle: nil)
        title = "Agent"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        provider.addItem(withTitle: "Claude (Anthropic)")
        provider.isEnabled = false   // the only provider in v1

        setKeyButton = .push("Set…") { [weak self] in self?.setKey() }
        removeKeyButton = .push("Remove…") { [weak self] in self?.confirmRemoveKey() }
        let keyRow = NSStackView(views: [keyStatus, setKeyButton, removeKeyButton])
        keyRow.spacing = 8

        testButton = .push("Test Connection") { [weak self] in self?.testConnection() }
        testSpinner.style = .spinning
        testSpinner.controlSize = .small
        testSpinner.isDisplayedWhenStopped = false
        let testRow = NSStackView(views: [testButton, testSpinner])
        testRow.spacing = 8
        testResult.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        testResult.preferredMaxLayoutWidth = 400

        for info in ModelCatalog.all {
            model.addItem(withTitle: info.displayName)
            model.lastItem?.representedObject = info.id
        }
        ClosureTarget.attach(to: model) { [weak self] _ in
            guard let id = self?.model.selectedItem?.representedObject as? String else { return }
            self?.save { $0.agent.model = id }
        }

        let formatter = NumberFormatter()
        formatter.minimum = 1
        formatter.maximum = 1_000_000
        formatter.allowsFloats = false
        formatter.numberStyle = .none
        maxTokens.formatter = formatter
        maxTokens.delegate = self
        maxTokens.widthAnchor.constraint(equalToConstant: 120).isActive = true
        ClosureTarget.attach(to: maxTokens) { [weak self] _ in self?.saveMaxTokens() }
        let tokensNote = NSTextField(labelWithString: "Empty: the model’s maximum")
        tokensNote.textColor = .secondaryLabelColor
        tokensNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let tokensRow = NSStackView(views: [maxTokens, tokensNote])
        tokensRow.spacing = 8

        prompt.isRichText = false
        prompt.font = .systemFont(ofSize: NSFont.systemFontSize)
        prompt.isAutomaticQuoteSubstitutionEnabled = false
        prompt.isAutomaticDashSubstitutionEnabled = false
        prompt.isAutomaticTextReplacementEnabled = false
        prompt.allowsUndo = true
        prompt.delegate = self
        prompt.isVerticallyResizable = true
        prompt.autoresizingMask = [.width]
        prompt.textContainer?.widthTracksTextView = true
        prompt.setAccessibilityLabel("Extra system prompt")
        let promptScroll = NSScrollView()
        promptScroll.documentView = prompt
        promptScroll.hasVerticalScroller = true
        promptScroll.borderType = .bezelBorder
        promptScroll.translatesAutoresizingMaskIntoConstraints = false
        promptScroll.widthAnchor.constraint(equalToConstant: 400).isActive = true
        promptScroll.heightAnchor.constraint(equalToConstant: 80).isActive = true
        let promptNote = NSTextField(wrappingLabelWithString: "Added to Texy’s built-in instructions for every request.")
        promptNote.textColor = .secondaryLabelColor
        promptNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let form = makeForm([
            ("Provider:", provider),
            ("API key:", keyRow),
            ("", testRow),
            ("", testResult),
            ("Model:", model),
            ("Max output tokens:", tokensRow),
            ("Extra instructions:", promptScroll),
            ("", promptNote),
        ])
        form.row(at: 4).topPadding = 12
        view = makeRoot(height: 360, content: form, centered: true)
        refresh()
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refreshKeyStatus()   // the pane's only Keychain read, when it is shown
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        flushEdits()
    }

    override func settingsWindowWillClose() {
        flushEdits()
        if let testTask {
            testTask.cancel()
            self.testTask = nil
            testSpinner.stopAnimation(nil)
            testResult.stringValue = ""
            updateKeyButtons()
        }
    }

    override func refresh() {
        let agent = store.settings.agent
        model.itemArray.filter { $0.tag == -1 }.forEach { model.menu?.removeItem($0) }
        if let item = model.itemArray.first(where: { $0.representedObject as? String == agent.model }) {
            model.select(item)
        } else {
            // A model id from a hand-edited file: show it as it is.
            let item = NSMenuItem(title: agent.model, action: nil, keyEquivalent: "")
            item.tag = -1
            item.representedObject = agent.model
            model.menu?.addItem(item)
            model.select(item)
        }
        let maximum = ModelCatalog.info(agent.model)?.maxOutputTokens ?? ModelCatalog.unknownMaxOutputTokens
        maxTokens.placeholderString = maximum.formatted()
        if maxTokens.currentEditor() == nil {
            maxTokens.stringValue = agent.maxTokens.map(String.init) ?? ""
        }
        // Don't overwrite what's being typed; an external change shows once the field is left.
        if view.window?.firstResponder !== prompt, prompt.string != agent.systemPromptExtra {
            prompt.string = agent.systemPromptExtra
        }
    }

    private func save(_ change: (inout Settings) -> Void) {
        report(store.update(change))
    }

    // MARK: Text fields

    func controlTextDidEndEditing(_ obj: Notification) {
        saveMaxTokens()
    }

    private func saveMaxTokens() {
        let text = maxTokens.stringValue.trimmingCharacters(in: .whitespaces)
        let value = text.isEmpty ? nil : Int(text.filter(\.isNumber)).flatMap { $0 > 0 ? $0 : nil }
        if !text.isEmpty, value == nil { return refresh() }   // not a number: back to the saved value
        save { $0.agent.maxTokens = value }
    }

    func textDidChange(_ notification: Notification) {
        // Saved shortly after typing stops, and when the field is left.
        promptSave?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.savePrompt() }
        }
        promptSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    func textDidEndEditing(_ notification: Notification) {
        savePrompt()
    }

    private func savePrompt() {
        promptSave?.cancel()
        promptSave = nil
        let text = prompt.string
        guard text != store.settings.agent.systemPromptExtra else { return }
        save { $0.agent.systemPromptExtra = text }
    }

    private func flushEdits() {
        if promptSave != nil { savePrompt() }
        if maxTokens.currentEditor() != nil { saveMaxTokens() }
    }

    // MARK: API key

    private func refreshKeyStatus() {
        let key: String?
        do {
            key = try secrets.read()
        } catch {
            hasKey = false
            keyStatus.stringValue = "Couldn’t read the Keychain (\(error.localizedDescription))"
            updateKeyButtons()
            return
        }
        if let key, !key.isEmpty {
            hasKey = true
            keyStatus.stringValue = "Stored in Keychain  \(KeyMask.mask(key))"
        } else {
            hasKey = false
            keyStatus.stringValue = "Not set"
        }
        updateKeyButtons()
    }

    private func updateKeyButtons() {
        setKeyButton.title = hasKey ? "Replace…" : "Set…"
        removeKeyButton.isEnabled = hasKey
        testButton.isEnabled = hasKey && testTask == nil
    }

    private func setKey() {
        guard let window = view.window else { return }
        APIKeySheet.present(on: window, store: secrets, reason: nil) { [weak self] saved in
            guard saved, let self else { return }
            self.testResult.stringValue = ""
            self.refreshKeyStatus()
        }
    }

    private func confirmRemoveKey() {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Remove the API key?"
        alert.informativeText = "It is deleted from your Keychain. The agent asks for a key the next time you use it."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self else { return }
            do {
                try self.secrets.delete()
            } catch {
                self.report("Couldn’t remove the key: \(error.localizedDescription)")
            }
            self.testResult.stringValue = ""
            self.refreshKeyStatus()
        }
    }

    // MARK: Test connection

    /// A one-word request ("Reply with OK" on the text "OK") with the selected model.
    private func testConnection() {
        guard testTask == nil else { return }
        let secrets = self.secrets
        var agent = store.settings.agent
        agent.maxTokens = 8
        agent.systemPromptExtra = ""
        testResult.stringValue = "Testing \(ModelCatalog.info(agent.model)?.displayName ?? agent.model)…"
        testResult.textColor = .secondaryLabelColor
        testSpinner.startAnimation(nil)
        let provider = ClaudeProvider(apiKey: { try secrets.read() }, settings: agent)
        let started = Date()
        testTask = Task { [weak self] in
            var reply = ""
            var failure: AgentError?
            do {
                for try await delta in provider.transform(text: "OK", instruction: "Reply with OK",
                                                          context: AgentContext(fileName: nil, isSelection: false, lineCount: 1)) {
                    reply += delta
                }
                try Task.checkCancellation()
            } catch {
                failure = (error as? AgentError) ?? .network(error.localizedDescription)
            }
            guard let self, !Task.isCancelled else { return }
            self.testTask = nil
            self.testSpinner.stopAnimation(nil)
            self.updateKeyButtons()
            if let failure {
                self.testResult.stringValue = failure.userMessage
                self.testResult.textColor = .systemRed
            } else {
                let seconds = Date().timeIntervalSince(started)
                let shown = reply.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)
                self.testResult.stringValue = "Connected. Claude replied “\(shown)” in \(String(format: "%.1f", seconds)) s."
                self.testResult.textColor = .systemGreen
            }
        }
        updateKeyButtons()
    }
}
