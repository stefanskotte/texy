import AppKit
import TexyCore

/// Thin bar under the editor: `Ln X, Col Y`, selection count and a transient message slot on the
/// left; agent status, document size, encoding and line ending on the right. Encoding and line
/// ending act as buttons whose menus come from the caller.
///
/// Everything is drawn directly (no label or button subviews): creating seven controls cost about
/// 3.5 ms of launch time. The two buttons are exposed to accessibility as button elements.
final class StatusBarView: NSView {
    static let height: CGFloat = 24

    /// Menus shown when the encoding / line-ending buttons are clicked.
    var encodingMenuProvider: () -> NSMenu = { NSMenu() }
    var lineEndingMenuProvider: () -> NSMenu = { NSMenu() }

    var backgroundColor: NSColor = .windowBackgroundColor { didSet { needsDisplay = true } }
    var separatorColor: NSColor = .separatorColor { didSet { needsDisplay = true } }
    var textColor: NSColor = .secondaryLabelColor { didSet { needsDisplay = true } }

    private enum Segment: Int { case encoding, lineEnding }

    private var position = StatusFormat.lineColumn(line: 1, column: 1)
    private var selection: String?
    private var message: String?
    private var agentStatus: String?
    private var size: String?
    private var encoding = ""
    private var lineEnding = ""
    private var messageTimer: Timer?
    /// Hit rects of the two buttons, computed while drawing.
    private var buttonRects: [Segment: NSRect] = [:]
    private var pressed: Segment?

    private static let messageDuration: TimeInterval = 6
    private static let spacing: CGFloat = 14
    private static let inset: CGFloat = 10
    private static let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

    override init(frame: NSRect) {
        super.init(frame: frame)
        // Views don't clip by default since macOS 14: never paint outside our bounds.
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: API

    func update(line: Int, column: Int, selection count: Int) {
        set(\.position, StatusFormat.lineColumn(line: line, column: column))
        set(\.selection, StatusFormat.selection(count))
    }

    func setEncoding(_ info: EncodingInfo) { set(\.encoding, info.name) }

    /// A display name, e.g. `EncodingCatalog.shortName(for:hasBOM:)`.
    func setEncoding(name: String) { set(\.encoding, name) }

    func setLineEnding(_ ending: LineEnding) { set(\.lineEnding, StatusFormat.lineEnding(ending)) }

    func setSize(characters: Int) { set(\.size, StatusFormat.size(characters: characters)) }

    func setAgentStatus(_ text: String?) { set(\.agentStatus, (text ?? "").isEmpty ? nil : text) }

    /// Shows `text` (e.g. a config parse error) for 6 seconds.
    func showMessage(_ text: String) {
        set(\.message, text)
        toolTip = text
        messageTimer?.invalidate()
        messageTimer = Timer.scheduledTimer(withTimeInterval: Self.messageDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.set(\.message, nil)
                self?.toolTip = nil
            }
        }
    }

    private func set<T: Equatable>(_ key: ReferenceWritableKeyPath<StatusBarView, T>, _ value: T) {
        guard self[keyPath: key] != value else { return }
        self[keyPath: key] = value
        needsDisplay = true
    }

    // MARK: Drawing

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let rect = dirtyRect.intersection(bounds)
        backgroundColor.setFill()
        rect.fill()
        separatorColor.setFill()
        NSRect(x: rect.minX, y: bounds.maxY - 1, width: rect.width, height: 1).fill()

        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: textColor]
        let lineHeight = ceil(Self.font.ascender - Self.font.descender)
        let y = floor((bounds.height - 1 - lineHeight) / 2)
        func width(_ s: String) -> CGFloat { ceil((s as NSString).size(withAttributes: attributes).width) }

        // Right side, from the right edge inwards.
        var right = bounds.maxX - Self.inset
        var rects: [Segment: NSRect] = [:]
        let rightItems: [(String?, Segment?)] = [(lineEnding, .lineEnding), (encoding, .encoding), (size, nil), (agentStatus, nil)]
        for case let (text?, segment) in rightItems where !text.isEmpty {
            let w = width(text)
            right -= w
            let frame = NSRect(x: right, y: y, width: w, height: lineHeight)
            if let segment {
                let hit = frame.insetBy(dx: -4, dy: -2)
                rects[segment] = hit
                if segment == pressed {
                    textColor.withAlphaComponent(0.15).setFill()
                    NSBezierPath(roundedRect: hit, xRadius: 3, yRadius: 3).fill()
                }
            }
            (text as NSString).draw(at: frame.origin, withAttributes: attributes)
            right -= Self.spacing
        }
        buttonRects = rects

        // Left side.
        var left = bounds.minX + Self.inset
        for text in [position, selection].compactMap({ $0 }) {
            (text as NSString).draw(at: NSPoint(x: left, y: y), withAttributes: attributes)
            left += width(text) + Self.spacing
        }
        if let message, right > left {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            var truncating = attributes
            truncating[.paragraphStyle] = paragraph
            (message as NSString).draw(in: NSRect(x: left, y: y, width: right - left, height: lineHeight),
                                       withAttributes: truncating)
        }
    }

    // MARK: Buttons

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let segment = buttonRects.first(where: { $0.value.contains(point) })?.key else {
            super.mouseDown(with: event)
            return
        }
        press(segment)
    }

    private func press(_ segment: Segment) {
        guard let rect = buttonRects[segment] else { return }
        let menu = segment == .encoding ? encodingMenuProvider() : lineEndingMenuProvider()
        guard !menu.items.isEmpty else { return }
        pressed = segment
        display()
        menu.popUp(positioning: nil, at: NSPoint(x: rect.minX, y: rect.maxY + 2), in: self)
        pressed = nil
        needsDisplay = true
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }
    override func accessibilityLabel() -> String? { "Status bar" }

    override func accessibilityChildren() -> [Any]? {
        [(Segment.encoding, encoding), (.lineEnding, lineEnding)].compactMap { segment, title in
            buttonRects[segment].map { StatusButtonElement(segment: segment.rawValue, label: title, frame: $0, parent: self) }
        }
    }

    fileprivate func pressSegment(_ raw: Int) {
        if let segment = Segment(rawValue: raw) { press(segment) }
    }
}

/// Accessibility stand-in for a drawn status-bar button.
private final class StatusButtonElement: NSAccessibilityElement {
    private let segment: Int
    private weak var bar: StatusBarView?

    init(segment: Int, label: String, frame: NSRect, parent: StatusBarView) {
        self.segment = segment
        bar = parent
        super.init()
        setAccessibilityRole(.button)
        setAccessibilityLabel(label)
        setAccessibilityParent(parent)
        setAccessibilityFrameInParentSpace(frame)
    }

    override func accessibilityPerformPress() -> Bool {
        let bar = bar, segment = segment
        MainActor.assumeIsolated { bar?.pressSegment(segment) }
        return true
    }
}
