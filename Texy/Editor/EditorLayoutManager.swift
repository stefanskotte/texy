import AppKit
import TexyCore

/// TextKit 1 draws a line fragment's glyphs all at once: scrolling sideways along a 5 MB line (word
/// wrap is forced off for long lines) redrew all 5 million glyphs per frame (about 130 ms). For a
/// very long left-to-right fragment only the glyphs under the area being drawn are drawn; anything
/// else is drawn as usual.
final class EditorLayoutManager: NSLayoutManager {
    /// Fragments with more glyphs than this are drawn in part.
    static let partialDrawThreshold = 4096

    /// Whether a long fragment (keyed by its character range) holds right-to-left text. Right-to-left
    /// runs are laid out in visual order, so glyph x positions are not increasing and the index
    /// estimate below doesn't hold; those fragments are drawn whole. Cleared on every edit.
    private var rightToLeft: [NSRange: Bool] = [:]

    override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorageEditActions,
                                 range newCharRange: NSRange, changeInLength delta: Int,
                                 invalidatedRange invalidatedCharRange: NSRange) {
        if editMask.contains(.editedCharacters) { rightToLeft.removeAll() }
        super.processEditing(for: textStorage, edited: editMask, range: newCharRange, changeInLength: delta,
                             invalidatedRange: invalidatedCharRange)
    }

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard glyphsToShow.length > Self.partialDrawThreshold,
              let context = NSGraphicsContext.current?.cgContext else {
            return super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        }
        // The area being drawn, in container coordinates, widened by a margin so a glyph that
        // straddles its edge is drawn whole.
        let clip = context.boundingBoxOfClipPath.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -256, dy: 0)
        var pending: NSRange?   // fragments drawn as usual, together
        func flush() {
            if let range = pending { super.drawGlyphs(forGlyphRange: range, at: origin) }
            pending = nil
        }
        enumerateLineFragments(forGlyphRange: glyphsToShow) { rect, usedRect, _, fragmentRange, _ in
            let range = NSIntersectionRange(fragmentRange, glyphsToShow)
            if range.length > Self.partialDrawThreshold,
               let part = self.visiblePart(of: fragmentRange, rect: rect, usedRect: usedRect, clip: clip) {
                flush()
                let lower = max(range.location, part.lowerBound)
                let upper = min(NSMaxRange(range), part.upperBound)
                if upper > lower { super.drawGlyphs(forGlyphRange: NSRange(location: lower, length: upper - lower), at: origin) }
            } else {
                pending = pending.map { NSUnionRange($0, range) } ?? range
            }
        }
        flush()
    }

    /// The glyphs of a long fragment that cover `clip`, or nil when the fragment must be drawn whole:
    /// it holds right-to-left text, or the estimated range doesn't provably cover the clip.
    private func visiblePart(of fragment: NSRange, rect: NSRect, usedRect: NSRect, clip: NSRect) -> Range<Int>? {
        guard let storage = textStorage else { return nil }
        let chars = characterRange(forGlyphRange: fragment, actualGlyphRange: nil)
        let rtl = rightToLeft[chars] ?? {
            let found = TextDirection.containsRightToLeft(storage.mutableString, range: chars)
            rightToLeft[chars] = found
            return found
        }()
        guard !rtl else { return nil }
        // `glyphIndex(for:in:)` walks the line from its start; instead, guess from the average
        // advance and correct the guess twice with the glyph's actual position.
        let firstGlyph = fragment.location, lastGlyph = NSMaxRange(fragment) - 1
        let average = max(usedRect.width / CGFloat(fragment.length), 0.5)
        func x(of glyph: Int) -> CGFloat { location(forGlyphAt: glyph).x + rect.minX }
        func index(atX target: CGFloat) -> Int {
            var guess = firstGlyph + Int((target - usedRect.minX) / average)
            for _ in 0..<2 {
                guess = min(max(guess, firstGlyph), lastGlyph)
                guess += Int((target - x(of: guess)) / average)
            }
            return min(max(guess, firstGlyph), lastGlyph)
        }
        var first = index(atX: clip.minX)
        var last = index(atX: clip.maxX)
        // Step outward until the range provably covers the clip (a few glyphs at most, when the
        // estimate landed inside it); give up and draw the whole fragment if that doesn't settle.
        for _ in 0..<64 where first > firstGlyph && x(of: first) > clip.minX { first = max(firstGlyph, first - 16) }
        for _ in 0..<64 where last < lastGlyph && x(of: last) < clip.maxX { last = min(lastGlyph, last + 16) }
        guard first == firstGlyph || x(of: first) <= clip.minX, last == lastGlyph || x(of: last) >= clip.maxX else {
            return nil
        }
        return first..<(last + 1)
    }
}
