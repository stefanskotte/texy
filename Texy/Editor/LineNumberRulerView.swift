import AppKit
import TexyCore

/// Line-number gutter. Draws numbers only for the lines in the visible rect, using the document's
/// `LineIndex` (owned by the tab's `DocumentLines`, which updates it from each edit's range).
final class LineNumberRulerView: NSRulerView {
    private let lines: DocumentLines
    private var lineIndex: LineIndex { lines.index }
    private weak var textView: EditorTextView?

    var numberColor: NSColor = .secondaryLabelColor { didSet { needsDisplay = true } }
    var gutterColor: NSColor = .textBackgroundColor { didSet { needsDisplay = true } }

    private var numberFont: NSFont = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private var digitWidth: CGFloat = 7
    /// Glyphs of "0"…"9" in `numberFont`: numbers are drawn as glyph runs, not strings (string drawing
    /// typesets every label, which was the largest part of a keystroke's main-thread time).
    private var digitGlyphs: [CGGlyph] = []
    private var digits = 0
    private var thicknessUpdatePending = false
    private static let padding: CGFloat = 8

    init(textView: EditorTextView, lines: DocumentLines) {
        self.textView = textView
        self.lines = lines
        super.init(scrollView: textView.enclosingScrollView, orientation: .verticalRuler)
        clientView = textView
        // Since macOS 14 views don't clip by default; the gutter must not paint over the text.
        clipsToBounds = true
        reservedThicknessForMarkers = 0
        reservedThicknessForAccessoryView = 0
        updateFont()

        NotificationCenter.default.addObserver(self, selector: #selector(storageDidProcessEditing(_:)),
                                               name: NSTextStorage.didProcessEditingNotification,
                                               object: textView.textStorage)
        // Re-wrapping (wrap toggle, window resize) moves line fragments and changes the text view's frame.
        NotificationCenter.default.addObserver(self, selector: #selector(viewGeometryDidChange(_:)),
                                               name: NSView.frameDidChangeNotification, object: textView)
        if let clip = textView.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(viewGeometryDidChange(_:)),
                                                   name: NSView.boundsDidChangeNotification, object: clip)
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Re-derives the number font (0.85 × the editor font) after the editor font changed.
    func updateFont() {
        let size = (textView?.font?.pointSize ?? 13) * 0.85
        numberFont = .monospacedDigitSystemFont(ofSize: size, weight: .regular)
        digitWidth = ("0" as NSString).size(withAttributes: [.font: numberFont]).width
        var chars = Array("0123456789".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: chars.count)
        digitGlyphs = CTFontGetGlyphsForCharacters(numberFont, &chars, &glyphs, chars.count) ? glyphs : []
        digits = 0
        updateThickness()
        needsDisplay = true
    }

    override var isOpaque: Bool { true }
    override var isFlipped: Bool { true }

    // MARK: Index maintenance

    /// `NSTextStorage` posts this notification *before* it calls its delegate, so the document's
    /// `LineIndex` (updated by `DocumentLines` in the delegate call) is still the pre-edit one here.
    /// Nothing reads it now: drawing happens later, and the gutter width is checked in a deferred
    /// block, after the edit (and the index update) has finished.
    @objc private func storageDidProcessEditing(_ note: Notification) {
        guard let storage = note.object as? NSTextStorage, storage.editedMask.contains(.editedCharacters) else { return }
        needsDisplay = true
        // Changing the thickness re-tiles the scroll view and resizes the text view, which must not
        // happen while the storage is still processing the edit; `updateThickness` does nothing
        // when the digit count is unchanged.
        guard !thicknessUpdatePending else { return }
        thicknessUpdatePending = true
        DispatchQueue.main.async { [weak self] in
            self?.thicknessUpdatePending = false
            self?.updateThickness()
        }
    }

    /// Scrolling (clip bounds) or re-wrapping (text view frame) moved the visible lines.
    @objc private func viewGeometryDidChange(_ note: Notification) {
        needsDisplay = true
    }

    /// Gutter width in digits: room for the largest line number, and at least two.
    private var neededDigits: Int { max(LineIndex.digitCount(of: lineIndex.lineCount), 2) }

    private func updateThickness() {
        let needed = neededDigits
        guard needed != digits else { return }
        digits = needed
        ruleThickness = ceil(CGFloat(needed) * digitWidth + 2 * Self.padding)
        // The clip view's insets changed with the thickness; let the editor re-fit its width.
        if let textView { textView.setFrameSize(textView.frame.size) }
    }

    // MARK: Drawing

    override func drawHashMarksAndLabels(in rect: NSRect) {
        gutterColor.setFill()
        rect.intersection(bounds).fill()

        guard let textView, let layoutManager = textView.layoutManager, let container = textView.textContainer,
              let storage = textView.textStorage else { return }
        let visible = textView.visibleRect
        let glyphRange = layoutManager.glyphRange(forBoundingRect: visible, in: container)
        let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        let length = storage.length
        let originY = textView.textContainerOrigin.y
        let editorFont = textView.font ?? numberFont
        // Align number baselines with the text's first baseline in each fragment.
        let baselineShift = editorFont.ascender - numberFont.ascender
        let attributes: [NSAttributedString.Key: Any] = [.font: numberFont, .foregroundColor: numberColor]
        let rightEdge = bounds.width - Self.padding
        let starts = lineIndex.lineStarts
        let context = NSGraphicsContext.current?.cgContext
        let ascender = numberFont.ascender
        let savedTextMatrix = context?.textMatrix
        defer { if let context, let savedTextMatrix { context.textMatrix = savedTextMatrix } }
        if let context, digitGlyphs.count == 10 {
            numberColor.setFill()
            context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)   // the view is flipped
        }
        var glyphs = [CGGlyph](repeating: 0, count: 20)
        var positions = [CGPoint](repeating: .zero, count: 20)

        func draw(_ number: Int, fragment: NSRect) {
            let y = convert(NSPoint(x: 0, y: fragment.minY + originY), from: textView).y + baselineShift
            let count = LineIndex.digitCount(of: number)
            let left = rightEdge - CGFloat(count) * digitWidth
            guard let context, digitGlyphs.count == 10, count <= glyphs.count else {
                (String(number) as NSString).draw(at: NSPoint(x: left, y: y), withAttributes: attributes)
                return
            }
            var n = number
            for i in stride(from: count - 1, through: 0, by: -1) {
                glyphs[i] = digitGlyphs[n % 10]
                // Glyph positions are in text space: the text matrix flips y back to the view's.
                positions[i] = CGPoint(x: left + CGFloat(i) * digitWidth, y: -(y + ascender))
                n /= 10
            }
            CTFontDrawGlyphs(numberFont, glyphs, positions, count, context)
        }

        var line = lineIndex.line(forOffset: charRange.location)
        let end = NSMaxRange(charRange)
        while line < starts.count, starts[line] <= end {
            let start = starts[line]
            if start >= length {
                // Empty last line (empty text, or text ending in a line break).
                let extra = layoutManager.extraLineFragmentRect
                if !extra.isEmpty { draw(line + 1, fragment: extra) }
            } else {
                let glyph = layoutManager.glyphIndexForCharacter(at: start)
                let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil,
                                                              withoutAdditionalLayout: true)
                if fragment.maxY + originY >= visible.minY { draw(line + 1, fragment: fragment) }
            }
            line += 1
        }
    }
}
