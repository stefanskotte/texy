import AppKit
import TexyCore

/// Asks for the Anthropic API key and stores it in the Keychain (service
/// `dk.enhance-it.texy.anthropic`). The key is never written to settings, logs or the status bar.
@MainActor
final class APIKeySheet: NSObject {
    private static let consoleURL = URL(string: "https://console.anthropic.com/")!

    private let store: SecretStoring
    private let panel: NSPanel
    private let field = NSSecureTextField()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private var completion: ((Bool) -> Void)?
    /// Keeps the sheet alive while it is shown.
    private static var current: APIKeySheet?

    /// Shows the sheet on `window`; `completion(true)` after a key was saved.
    static func present(on window: NSWindow, store: SecretStoring, reason: String?,
                        completion: @escaping (Bool) -> Void) {
        guard window.attachedSheet == nil, current == nil else {
            NSSound.beep()
            return completion(false)
        }
        let sheet = APIKeySheet(store: store, reason: reason)
        sheet.completion = completion
        current = sheet
        window.beginSheet(sheet.panel) { _ in
            current = nil
        }
        sheet.panel.makeFirstResponder(sheet.field)
    }

    private init(store: SecretStoring, reason: String?) {
        self.store = store
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 440, height: 214), styleMask: [.titled],
                        backing: .buffered, defer: true)
        panel.isRestorable = false
        super.init()
        let content = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        panel.contentView = content

        let title = NSTextField(labelWithString: "Anthropic API Key")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let info = NSTextField(wrappingLabelWithString: (reason.map { $0 + " " } ?? "")
            + "The key is stored in your Keychain. Texy sends text to Claude only when you press Enter in the agent bar.")
        info.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        field.placeholderString = "sk-ant-…"
        field.setAccessibilityLabel("API key")
        let link = NSButton(title: "Get a key at console.anthropic.com", target: self, action: #selector(openConsole(_:)))
        link.isBordered = false
        link.contentTintColor = .linkColor
        link.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        errorLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        errorLabel.textColor = .systemRed
        let save = NSButton(title: "Save", target: self, action: #selector(save(_:)))
        save.keyEquivalent = "\r"
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"

        let w = content.bounds.width, pad: CGFloat = 20
        title.frame = NSRect(x: pad, y: 180, width: w - 2 * pad, height: 18)
        info.frame = NSRect(x: pad, y: 122, width: w - 2 * pad, height: 52)
        field.frame = NSRect(x: pad, y: 92, width: w - 2 * pad, height: 22)
        link.frame = NSRect(x: pad - 2, y: 64, width: 240, height: 18)
        link.alignment = .left
        errorLabel.frame = NSRect(x: pad, y: 40, width: w - 2 * pad, height: 16)
        save.frame = NSRect(x: w - pad - 90, y: 10, width: 90, height: 28)
        cancel.frame = NSRect(x: w - pad - 186, y: 10, width: 90, height: 28)
        for view in [title, info, field, link, errorLabel, save, cancel] { content.addSubview(view) }
        // Enter in the secure field saves (the field editor takes Return before the default button).
        field.target = self
        field.action = #selector(save(_:))
        panel.defaultButtonCell = save.cell as? NSButtonCell
    }

    @objc private func save(_ sender: Any?) {
        let key = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return NSSound.beep() }
        do {
            try store.write(key)
        } catch {
            errorLabel.stringValue = "Couldn’t save the key: \(error.localizedDescription)"
            return
        }
        finish(true)
    }

    @objc private func cancel(_ sender: Any?) { finish(false) }

    @objc private func openConsole(_ sender: Any?) { NSWorkspace.shared.open(Self.consoleURL) }

    private func finish(_ saved: Bool) {
        field.stringValue = ""
        let completion = self.completion
        self.completion = nil
        panel.sheetParent?.endSheet(panel)
        completion?(saved)
    }
}
