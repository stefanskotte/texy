import AppKit

/// Read-only panel laid over the editor while an agent run streams. The model's output goes here,
/// never into the document: the document changes only when the run succeeds (spec 7.6).
/// If the result can't be applied (the text changed meanwhile), the panel keeps the result so it
/// can be copied.
@MainActor
final class AgentPreviewView: NSView {
    private static let headerHeight: CGFloat = 30

    private let header = NSTextField(labelWithString: "")
    private let copyButton = NSButton(title: "Copy Result", target: nil, action: nil)
    private let scroll = NSScrollView()
    private let textView = PreviewTextView(usingTextLayoutManager: false)   // TextKit 1, like the editor
    private var attributes: [NSAttributedString.Key: Any] = [:]
    /// UTF-8 length of the preview text already shown; streaming appends only what is new.
    private var shownUTF8 = 0
    private var result: String?

    /// Esc in the panel (it covers the editor, so it can take focus with a click).
    var onCancel: (() -> Void)?

    var backgroundColor: NSColor { didSet { needsDisplay = true } }

    init(frame: NSRect, font: NSFont, textColor: NSColor, backgroundColor: NSColor) {
        self.backgroundColor = backgroundColor
        super.init(frame: frame)
        clipsToBounds = true
        attributes = [.font: font, .foregroundColor: textColor]

        header.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        header.textColor = .secondaryLabelColor
        header.lineBreakMode = .byTruncatingTail
        header.cell?.truncatesLastVisibleLine = true

        copyButton.bezelStyle = .push
        copyButton.controlSize = .small
        copyButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        copyButton.target = self
        copyButton.action = #selector(copyResult(_:))
        copyButton.isHidden = true

        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.autoresizingMask = [.width, .height]
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.font = font
        textView.textColor = textColor
        textView.textContainerInset = NSSize(width: 8, height: 6)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel("Agent preview")
        textView.onCancel = { [weak self] in self?.onCancel?() }
        scroll.documentView = textView

        for view in [header, copyButton, scroll] { addSubview(view) }
        layoutParts()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    func setHeader(_ text: String) {
        header.stringValue = text
        header.toolTip = text
    }

    /// The text streamed so far. Each call appends only the part not shown yet (the preview only
    /// grows), then scrolls to the end.
    func showStreaming(_ preview: String) {
        let utf8 = preview.utf8
        guard utf8.count > shownUTF8, let storage = textView.textStorage else { return }
        let start = utf8.index(utf8.startIndex, offsetBy: shownUTF8)
        let tail = String(preview[start...])
        shownUTF8 = utf8.count
        storage.append(NSAttributedString(string: tail, attributes: attributes))
        textView.scrollRangeToVisible(NSRange(location: storage.length, length: 0))
    }

    /// A finished result that was not applied: shown in full, with a Copy button.
    func showResult(_ text: String, message: String) {
        result = text
        setHeader(message)
        textView.textStorage?.setAttributedString(NSAttributedString(string: text, attributes: attributes))
        shownUTF8 = text.utf8.count
        copyButton.isHidden = false
        textView.scrollRangeToVisible(NSRange(location: 0, length: 0))
        layoutParts()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { layoutParts() }

    private func layoutParts() {
        let h = Self.headerHeight, inset: CGFloat = 10
        var right = bounds.maxX - inset
        if !copyButton.isHidden {
            copyButton.sizeToFit()
            right -= copyButton.frame.width
            copyButton.frame.origin = NSPoint(x: right, y: (h - copyButton.frame.height) / 2)
            right -= 8
        }
        header.sizeToFit()
        header.frame = NSRect(x: inset, y: (h - header.frame.height) / 2, width: max(0, right - inset),
                              height: header.frame.height)
        scroll.frame = NSRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h))
    }

    override func draw(_ dirtyRect: NSRect) {
        backgroundColor.setFill()
        dirtyRect.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.minX, y: Self.headerHeight - 1, width: bounds.width, height: 1).fill()
    }

    @objc private func copyResult(_ sender: Any?) {
        guard let result else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(result, forType: .string)
    }
}

/// The preview's text view: Esc cancels the run (or closes a kept result) instead of completing.
private final class PreviewTextView: NSTextView {
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}
