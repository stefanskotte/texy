import AppKit

/// What one tab cell shows.
struct TabBarItem: Equatable {
    let id: UUID
    var title: String
    var isDirty: Bool
}

/// The tab strip: a layer-backed view that draws its cells directly (no subviews).
///
/// Cells show the title, a dirty dot, and a close button on hover. Click activates, middle-click
/// closes, dragging reorders, the scroll wheel scrolls when the tabs overflow, and a double-click
/// on empty space opens a new tab. Updates invalidate only the cells that changed.
final class TabBarView: NSView {
    static let height: CGFloat = 28

    var onSelect: ((UUID) -> Void)?
    var onClose: ((UUID) -> Void)?
    var onMove: ((_ from: Int, _ to: Int) -> Void)?
    var onNewTab: (() -> Void)?
    /// Files dropped on the tab bar (registered for `.fileURL` after launch).
    var onOpenFiles: (([URL]) -> Void)?

    var backgroundColor: NSColor = .windowBackgroundColor { didSet { needsDisplay = true } }
    var activeColor: NSColor = .textBackgroundColor { didSet { needsDisplay = true } }
    var textColor: NSColor = .labelColor { didSet { needsDisplay = true } }
    var separatorColor: NSColor = .separatorColor { didSet { needsDisplay = true } }

    private(set) var items: [TabBarItem] = []
    private var activeID: UUID?
    private var scrollOffset: CGFloat = 0
    private var hovered: Int?
    private var hoveringClose = false
    private var pressedClose: Int?
    private var drag: (index: Int, startX: CGFloat, moved: Bool)?

    private static let minCellWidth: CGFloat = 110
    private static let maxCellWidth: CGFloat = 220
    private static let closeSize: CGFloat = 14
    private static let closeInset: CGFloat = 7
    private static let font = NSFont.systemFont(ofSize: 12)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isOpaque: Bool { true }
    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: Model

    /// Shows `items`. If only titles, dirty marks or the active tab changed, only those cells redraw.
    func update(items newItems: [TabBarItem], activeID newActive: UUID?) {
        let sameLayout = newItems.map(\.id) == items.map(\.id)
        let oldItems = items, oldActive = activeID
        items = newItems
        activeID = newActive
        if hovered.map({ $0 >= items.count }) ?? false { hovered = nil }
        let offsetBefore = scrollOffset
        clampScroll()
        revealActive()
        guard sameLayout, scrollOffset == offsetBefore else {
            needsDisplay = true
            return
        }
        for i in items.indices where items[i] != oldItems[i]
            || (items[i].id == oldActive) != (items[i].id == newActive) {
            setNeedsDisplay(cellRect(i))
        }
    }

    // MARK: Geometry

    private var cellWidth: CGFloat {
        guard !items.isEmpty else { return Self.maxCellWidth }
        return min(Self.maxCellWidth, max(Self.minCellWidth, floor(bounds.width / CGFloat(items.count))))
    }

    private var contentWidth: CGFloat { cellWidth * CGFloat(items.count) }

    private func cellRect(_ i: Int) -> NSRect {
        NSRect(x: CGFloat(i) * cellWidth - scrollOffset, y: 0, width: cellWidth, height: bounds.height)
    }

    private func closeRect(_ i: Int) -> NSRect {
        let cell = cellRect(i)
        return NSRect(x: cell.minX + Self.closeInset, y: floor((cell.height - Self.closeSize) / 2),
                      width: Self.closeSize, height: Self.closeSize)
    }

    private func index(at point: NSPoint) -> Int? {
        guard point.x + scrollOffset >= 0 else { return nil }
        let i = Int((point.x + scrollOffset) / cellWidth)
        return items.indices.contains(i) ? i : nil
    }

    private func clampScroll() {
        scrollOffset = min(max(0, scrollOffset), max(0, contentWidth - bounds.width))
    }

    private func revealActive() {
        guard let active = items.firstIndex(where: { $0.id == activeID }) else { return }
        let r = cellRect(active)
        if r.minX < 0 { scrollOffset += r.minX }
        else if r.maxX > bounds.width { scrollOffset += r.maxX - bounds.width }
        clampScroll()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        clampScroll()
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let rect = dirtyRect.intersection(bounds)
        backgroundColor.setFill()
        rect.fill()

        guard !items.isEmpty else { return drawBottomLine(in: rect) }
        let first = max(0, Int((rect.minX + scrollOffset) / cellWidth))
        let last = min(items.count - 1, Int((rect.maxX + scrollOffset) / cellWidth))
        if first <= last {
            for i in first...last { drawCell(i) }
        }
        drawBottomLine(in: rect)
    }

    private func drawBottomLine(in rect: NSRect) {
        separatorColor.setFill()
        NSRect(x: rect.minX, y: bounds.maxY - 1, width: rect.width, height: 1).fill()
        // The active tab opens into the editor below it.
        if let active = items.firstIndex(where: { $0.id == activeID }) {
            activeColor.setFill()
            NSRect(x: cellRect(active).minX, y: bounds.maxY - 1, width: cellWidth - 1, height: 1).intersection(rect).fill()
        }
    }

    private func drawCell(_ i: Int) {
        let item = items[i]
        let cell = cellRect(i)
        let isActive = item.id == activeID
        if isActive {
            activeColor.setFill()
            cell.fill()
        }
        separatorColor.setFill()
        NSRect(x: cell.maxX - 1, y: 4, width: 1, height: cell.height - 8).fill()

        // Close button on hover; otherwise a dot when dirty.
        let close = closeRect(i)
        let color = isActive ? textColor : textColor.withAlphaComponent(0.7)
        if hovered == i {
            if hoveringClose || pressedClose == i {
                textColor.withAlphaComponent(pressedClose == i ? 0.25 : 0.12).setFill()
                NSBezierPath(roundedRect: close, xRadius: 3, yRadius: 3).fill()
            }
            let path = NSBezierPath()
            let inset = close.insetBy(dx: 4, dy: 4)
            path.move(to: NSPoint(x: inset.minX, y: inset.minY))
            path.line(to: NSPoint(x: inset.maxX, y: inset.maxY))
            path.move(to: NSPoint(x: inset.maxX, y: inset.minY))
            path.line(to: NSPoint(x: inset.minX, y: inset.maxY))
            path.lineWidth = 1.25
            color.setStroke()
            path.stroke()
        } else if item.isDirty {
            color.setFill()
            NSBezierPath(ovalIn: close.insetBy(dx: 3.5, dy: 3.5)).fill()
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        paragraph.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.font, .foregroundColor: color, .paragraphStyle: paragraph]
        let lineHeight = ceil(Self.font.ascender - Self.font.descender)
        let textLeft = close.maxX + 4
        let titleRect = NSRect(x: textLeft, y: floor((cell.height - lineHeight) / 2),
                               width: max(0, cell.maxX - textLeft - (close.maxX - cell.minX) - 1), height: lineHeight)
        (item.title as NSString).draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                      attributes: attributes)
    }

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) { setHover(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { setHover(at: nil) }

    private func setHover(at point: NSPoint?) {
        let newHovered = point.flatMap { index(at: $0) }
        let newOnClose = newHovered.map { closeRect($0).contains(point!) } ?? false
        guard newHovered != hovered || newOnClose != hoveringClose else { return }
        if let old = hovered { setNeedsDisplay(cellRect(old)) }
        hovered = newHovered
        hoveringClose = newOnClose
        if let new = newHovered { setNeedsDisplay(cellRect(new)) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let i = index(at: point) else {
            if event.clickCount == 2 { onNewTab?() }
            return
        }
        if closeRect(i).contains(point) {
            pressedClose = i
            setNeedsDisplay(cellRect(i))
            return
        }
        drag = (i, point.x, false)
        onSelect?(items[i].id)
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard var current = drag else { return }
        if !current.moved, abs(point.x - current.startX) < 4 { return }
        current.moved = true
        let target = min(max(0, Int((point.x + scrollOffset) / cellWidth)), items.count - 1)
        if target != current.index {
            onMove?(current.index, target)
            current.index = target
        }
        drag = current
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let i = pressedClose {
            pressedClose = nil
            setNeedsDisplay(cellRect(i))
            if items.indices.contains(i), closeRect(i).contains(point) { onClose?(items[i].id) }
        }
        drag = nil
        setHover(at: point)
    }

    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2, let i = index(at: convert(event.locationInWindow, from: nil)) else {
            return super.otherMouseUp(with: event)
        }
        onClose?(items[i].id)
    }

    override func scrollWheel(with event: NSEvent) {
        guard contentWidth > bounds.width else { return super.scrollWheel(with: event) }
        let delta = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) ? event.scrollingDeltaX : event.scrollingDeltaY
        let before = scrollOffset
        scrollOffset -= event.hasPreciseScrollingDeltas ? delta : delta * 10
        clampScroll()
        if scrollOffset != before {
            hovered = nil
            needsDisplay = true
        }
    }

    // MARK: File drops

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        FileDrop.urls(in: sender) != nil && onOpenFiles != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = FileDrop.urls(in: sender), let onOpenFiles else { return false }
        onOpenFiles(urls)
        return true
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .tabGroup }
    override func accessibilityLabel() -> String? { "Tabs" }
    override func accessibilityValue() -> Any? { items.first { $0.id == activeID }?.title }
}
