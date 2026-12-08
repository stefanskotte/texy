import AppKit

/// The one-line agent bar under the editor: the instruction field, a message slot (refusals and
/// errors), an optional action button ("Set API Key…") and the model name. Enter submits, Esc
/// cancels or hides, ↑/↓ step through the history. Created on first ⌘K, never at launch.
@MainActor
final class AgentBarView: NSView, NSTextFieldDelegate {
    static let height: CGFloat = 34
    static let placeholder = "Tell the agent what to do with the selection, or the whole document…"

    let field = NSTextField()
    private let message = NSTextField(labelWithString: "")
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    private let modelLabel = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()

    var onSubmit: ((String) -> Void)?
    var onEscape: (() -> Void)?
    /// Returns the entry to show for ↑ (`older` true) or ↓, or nil at the end of the history.
    var onHistory: ((_ older: Bool, _ current: String) -> String?)?
    var onAction: (() -> Void)?

    var backgroundColor: NSColor = .windowBackgroundColor { didSet { needsDisplay = true } }
    var separatorColor: NSColor = .separatorColor { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
        field.placeholderString = Self.placeholder
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.lineBreakMode = .byClipping
        field.bezelStyle = .roundedBezel
        field.focusRingType = .none
        field.delegate = self
        field.setAccessibilityLabel("Agent instruction")

        for label in [message, modelLabel] {
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.cell?.truncatesLastVisibleLine = true
        }
        modelLabel.alignment = .right

        actionButton.bezelStyle = .push
        actionButton.controlSize = .small
        actionButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        actionButton.target = self
        actionButton.action = #selector(actionPressed(_:))
        actionButton.isHidden = true

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        for view in [field, spinner, message, actionButton, modelLabel] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    // MARK: API

    func setModel(name: String, id: String) {
        modelLabel.stringValue = name
        modelLabel.toolTip = id
        needsLayout = true
    }

    /// Shows `text` in the message slot (nil clears it), with an optional action button.
    func showMessage(_ text: String?, action: String? = nil) {
        message.stringValue = text ?? ""
        message.toolTip = text
        if let action {
            actionButton.title = action
            actionButton.isHidden = false
        } else {
            actionButton.isHidden = true
        }
        needsLayout = true
    }

    func setRunning(_ running: Bool) {
        running ? spinner.startAnimation(nil) : spinner.stopAnimation(nil)
    }

    func focus() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    // MARK: Layout and drawing

    override func layout() {
        super.layout()
        let inset: CGFloat = 8, gap: CGFloat = 8
        let h = bounds.height
        modelLabel.sizeToFit()
        let modelWidth = min(modelLabel.frame.width, 160)
        var right = bounds.maxX - inset - modelWidth
        modelLabel.frame = NSRect(x: right, y: (h - modelLabel.frame.height) / 2, width: modelWidth,
                                  height: modelLabel.frame.height)
        if !actionButton.isHidden {
            actionButton.sizeToFit()
            right -= gap + actionButton.frame.width
            actionButton.frame.origin = NSPoint(x: right, y: (h - actionButton.frame.height) / 2)
        }
        let spinnerSize: CGFloat = 16
        let fieldWidth = max(120, (bounds.width - 2 * inset) * (message.stringValue.isEmpty ? 0.8 : 0.55))
        let fieldHeight: CGFloat = 22
        field.frame = NSRect(x: inset, y: (h - fieldHeight) / 2, width: min(fieldWidth, right - inset - gap), height: fieldHeight)
        spinner.frame = NSRect(x: field.frame.maxX + gap, y: (h - spinnerSize) / 2, width: spinnerSize, height: spinnerSize)
        let messageX = spinner.frame.maxX + gap
        message.sizeToFit()
        message.frame = NSRect(x: messageX, y: (h - message.frame.height) / 2, width: max(0, right - gap - messageX),
                               height: message.frame.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        backgroundColor.setFill()
        dirtyRect.fill()
        separatorColor.setFill()
        NSRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: 1).fill()
    }

    // MARK: Field

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            onSubmit?(field.stringValue)
        case #selector(NSResponder.cancelOperation(_:)):
            onEscape?()
        case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
            let older = selector == #selector(NSResponder.moveUp(_:))
            guard let entry = onHistory?(older, field.stringValue) else {
                NSSound.beep()
                return true
            }
            textView.string = entry   // the field editor: the field reads it back while editing
            textView.setSelectedRange(NSRange(location: (entry as NSString).length, length: 0))
        default:
            return false
        }
        return true
    }

    @objc private func actionPressed(_ sender: Any?) { onAction?() }
}
