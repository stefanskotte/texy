import AppKit
import TexyCore

/// Go to Line: a small sheet with one field that accepts `line` or `line:column`. Enter jumps,
/// Escape cancels; input that does not parse beeps and keeps the sheet open.
@MainActor
final class GoToLinePanel: NSObject {
    private let panel: NSPanel
    private let field = NSTextField()
    private var completion: ((GoToLine.Target) -> Void)?
    private static var current: GoToLinePanel?

    private override init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 96), styleMask: [.titled],
                        backing: .buffered, defer: true)
        panel.isRestorable = false
        super.init()
        let content = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        let label = NSTextField(labelWithString: "Go to line (line or line:column):")
        label.frame = NSRect(x: 20, y: 66, width: 260, height: 18)
        field.frame = NSRect(x: 20, y: 40, width: 260, height: 22)
        field.placeholderString = "e.g. 120 or 120:8"
        let go = NSButton(title: "Go", target: self, action: #selector(go(_:)))
        go.keyEquivalent = "\r"
        go.frame = NSRect(x: 196, y: 6, width: 88, height: 30)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        cancel.frame = NSRect(x: 106, y: 6, width: 88, height: 30)
        for view in [label, field, go, cancel] { content.addSubview(view) }
        panel.contentView = content
        panel.initialFirstResponder = field
    }

    /// Shows the sheet on `window`; `completion` gets the parsed target.
    static func run(on window: NSWindow, current line: Int, completion: @escaping (GoToLine.Target) -> Void) {
        guard window.attachedSheet == nil else { return }
        let sheet = GoToLinePanel()
        sheet.completion = completion
        sheet.field.placeholderString = "Current line: \(line)"
        current = sheet
        window.beginSheet(sheet.panel) { _ in current = nil }
    }

    @objc private func go(_ sender: Any?) {
        guard let target = GoToLine.parse(field.stringValue) else {
            NSSound.beep()
            return
        }
        let completion = completion
        end()
        completion?(target)
    }

    @objc private func cancel(_ sender: Any?) { end() }

    private func end() {
        panel.sheetParent?.endSheet(panel)
    }
}
