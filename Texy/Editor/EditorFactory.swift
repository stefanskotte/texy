import AppKit
import TexyCore

/// Builds an editor: an explicit TextKit 1 stack (storage → layout manager → container) inside a
/// scroll view, configured for plain text with every automatic substitution off.
enum EditorFactory {
    /// Loads the editor, gutter and status-bar fonts and warms CoreText's glyph caches on a
    /// background thread, overlapping AppKit's own launch work; the first editor frame then does
    /// not pay for font loading on the main thread (worth about 6 ms of median launch time).
    /// NSFont and CoreText are safe to use off the main thread.
    nonisolated static func prewarm() {
        Thread.detachNewThread {
            let mono = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            _ = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
            _ = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            let line = CTLineCreateWithAttributedString(
                NSAttributedString(string: "Hello, Texy 0123456789", attributes: [.font: mono]))
            guard let context = CGContext(data: nil, width: 64, height: 16, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            CTLineDraw(line, context)
        }
    }

    @MainActor
    static func make(storage: NSTextStorage, settings: Settings, theme: Theme) -> (scroll: NSScrollView, text: EditorTextView) {
        let layoutManager = EditorLayoutManager()
        layoutManager.allowsNonContiguousLayout = true
        layoutManager.backgroundLayoutEnabled = true
        storage.addLayoutManager(layoutManager)

        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                     height: CGFloat.greatestFiniteMagnitude))
        layoutManager.addTextContainer(container)

        let scroll = EditorScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        scroll.autoresizingMask = [.width, .height]

        let text = EditorTextView(frame: NSRect(origin: .zero, size: scroll.contentSize), textContainer: container)
        text.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.isVerticallyResizable = true
        text.textContainerInset = NSSize(width: 4, height: 4)

        // Plain text only.
        text.isRichText = false
        text.importsGraphics = false
        text.usesFontPanel = false
        text.usesRuler = false
        text.allowsDocumentBackgroundColorChange = false
        text.allowsImageEditing = false

        // Find bar.
        text.usesFindBar = true
        text.isIncrementalSearchingEnabled = true

        text.allowsUndo = true

        // No automatic substitutions, checking or detection.
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isAutomaticLinkDetectionEnabled = false
        text.isAutomaticDataDetectionEnabled = false
        text.isAutomaticTextCompletionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.isGrammarCheckingEnabled = false
        text.smartInsertDeleteEnabled = false
        text.displaysLinkToolTips = false
        text.inlinePredictionType = .no
        if #available(macOS 15.0, *) { text.mathExpressionCompletionType = .no }

        applyTypography(settings: settings, to: text)
        scroll.documentView = text
        ThemeApplier.applyEditorColors(theme, to: text)
        applyWrap(settings.wordWrap, to: (scroll, text))
        return (scroll, text)
    }

    /// Font and tab stops from settings, applied to typing attributes and the existing text.
    @MainActor
    static func applyTypography(settings: Settings, to text: EditorTextView) {
        let font = font(named: settings.fontName, size: settings.fontSize)
        let paragraph = NSMutableParagraphStyle()
        paragraph.tabStops = []
        let spaceWidth = (" " as NSString).size(withAttributes: [.font: font]).width
        paragraph.defaultTabInterval = spaceWidth * CGFloat(max(settings.tabSize, 1))

        text.font = font
        text.defaultParagraphStyle = paragraph
        text.typingAttributes[.font] = font
        text.typingAttributes[.paragraphStyle] = paragraph
        if let storage = text.textStorage, storage.length > 0 {
            storage.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: storage.length))
        }
    }

    /// "SFMono-Regular" (the default) is the system monospaced font, which `NSFont(name:)` may not
    /// find by name; asking for it directly also skips a font lookup at launch.
    @MainActor
    static func font(named name: String, size: Double) -> NSFont {
        let size = CGFloat(size > 0 ? size : 13)
        if name.isEmpty || name == "SFMono-Regular" {
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        }
        return NSFont(name: name, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// Wrap on: the container tracks the view's width. Wrap off: unlimited container width, a
    /// horizontal scroller, and a view width managed by `EditorTextView`.
    @MainActor
    static func applyWrap(_ on: Bool, to editor: (scroll: NSScrollView, text: EditorTextView)) {
        let (scroll, text) = editor
        guard let container = text.textContainer else { return }
        let huge = CGFloat.greatestFiniteMagnitude
        // Never horizontally resizable: see `EditorTextView.managesNoWrapWidth`.
        text.isHorizontallyResizable = false
        if on {
            text.managesNoWrapWidth = false
            scroll.hasHorizontalScroller = false
            text.autoresizingMask = [.width]
            container.widthTracksTextView = true
            container.containerSize = NSSize(width: scroll.contentSize.width, height: huge)
            text.setFrameSize(NSSize(width: scroll.contentSize.width, height: text.frame.height))
        } else {
            scroll.hasHorizontalScroller = true
            text.autoresizingMask = [.width]
            container.widthTracksTextView = false
            container.containerSize = NSSize(width: huge, height: huge)
            text.managesNoWrapWidth = true
        }
        text.needsDisplay = true
        scroll.verticalRulerView?.needsDisplay = true
    }
}
