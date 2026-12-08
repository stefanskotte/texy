import AppKit

/// The non-modal bar above the editor for a file that changed on disk or went missing:
/// "<name> changed on disk." [Reload] [Keep Mine], or "<name> was deleted or moved." [Save As…] [Close].
/// Created on first use (never at launch). Its state lives on the tab (`Tab.banner`), so switching
/// tabs shows each tab's own banner.
final class ChangeBanner: NSView {
    static let height: CGFloat = 30

    enum Kind: Equatable {
        case changed
        case missing
    }

    /// What the banner shows: a message and up to a few buttons, first is the default.
    struct Content {
        var message: String
        var actions: [(title: String, run: () -> Void)]
    }

    private let label = NSTextField(labelWithString: "")
    private var buttons: [NSButton] = []
    private var actions: [() -> Void] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize + 1)
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.22).cgColor
    }

    override var wantsUpdateLayer: Bool { true }

    func show(_ content: Content) {
        label.stringValue = content.message
        for button in buttons { button.removeFromSuperview() }
        buttons = []
        actions = content.actions.map(\.run)
        for (i, action) in content.actions.enumerated() {
            let button = NSButton(title: action.title, target: self, action: #selector(buttonPressed(_:)))
            button.bezelStyle = .push
            button.controlSize = .small
            button.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            button.tag = i
            if i == 0 { button.keyEquivalent = "" }   // no default key: the editor keeps Return
            button.sizeToFit()
            addSubview(button)
            buttons.append(button)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(content.message)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        var right = bounds.maxX - 8
        for button in buttons.reversed() {
            let size = button.fittingSize
            right -= size.width
            button.frame = NSRect(x: right, y: floor((bounds.height - size.height) / 2), width: size.width, height: size.height)
            right -= 6
        }
        let labelHeight = label.fittingSize.height
        label.frame = NSRect(x: 10, y: floor((bounds.height - labelHeight) / 2),
                             width: max(0, right - 16), height: labelHeight)
    }

    @objc private func buttonPressed(_ sender: NSButton) {
        guard actions.indices.contains(sender.tag) else { return }
        actions[sender.tag]()
    }
}
