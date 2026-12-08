import AppKit

/// TextKit 1 draws a line fragment's glyphs all at once: scrolling sideways along a 5 MB line (word
/// wrap is forced off for long lines) redrew all 5 million glyphs per frame (about 130 ms). For a
/// very long fragment only the glyphs under the area being drawn are drawn; everything else is
/// drawn as usual.
final class EditorLayoutManager: NSLayoutManager {
    /// Fragments with more glyphs than this are drawn in part.
    static let partialDrawThreshold = 4096

    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        guard glyphsToShow.length > Self.partialDrawThreshold,
              let context = NSGraphicsContext.current?.cgContext else {
            return super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        }
        // The area being drawn, in container coordinates, widened by a margin so a glyph that
        // straddles its edge is drawn whole.
        let clip = context.boundingBoxOfClipPath.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: -256, dy: 0)
        var pending: NSRange?   // consecutive short fragments, drawn together
        func flush() {
            if let range = pending { super.drawGlyphs(forGlyphRange: range, at: origin) }
            pending = nil
        }
        enumerateLineFragments(forGlyphRange: glyphsToShow) { rect, usedRect, _, fragmentRange, _ in
            let range = NSIntersectionRange(fragmentRange, glyphsToShow)
            guard range.length > Self.partialDrawThreshold else {
                pending = pending.map { NSUnionRange($0, range) } ?? range
                return
            }
            flush()
            // `glyphIndex(for:in:)` walks the line from its start; instead, guess from the average
            // advance and correct the guess twice with the glyph's actual position.
            let average = max(usedRect.width / CGFloat(fragmentRange.length), 0.5)
            func index(atX x: CGFloat) -> Int {
                var guess = fragmentRange.location + Int((x - usedRect.minX) / average)
                for _ in 0..<2 {
                    guess = min(max(guess, fragmentRange.location), NSMaxRange(fragmentRange) - 1)
                    let at = self.location(forGlyphAt: guess).x + rect.minX
                    guess += Int((x - at) / average)
                }
                return min(max(guess, fragmentRange.location), NSMaxRange(fragmentRange) - 1)
            }
            let first = index(atX: clip.minX)
            let last = index(atX: clip.maxX)
            let lower = max(range.location, first)
            let upper = min(NSMaxRange(range), last + 1)
            if upper > lower { super.drawGlyphs(forGlyphRange: NSRange(location: lower, length: upper - lower), at: origin) }
        }
        flush()
    }
}
