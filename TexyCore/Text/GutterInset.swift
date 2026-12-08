import CoreGraphics

/// Keeps the editor's text in place when the line-number gutter changes width.
///
/// The gutter (an `NSRulerView`) lies over the left of the scroll view's clip view, which reserves it
/// as a left content inset. When tiling changes that inset (the gutter is shown or hidden, or it
/// widens for more line-number digits) AppKit moves the clip's bounds origin only if it falls outside
/// the new scrollable range. A text narrower than the clip is therefore put back beside the gutter,
/// but a wider one (wrap off, long lines) is not: its first columns end up under the gutter until the
/// next horizontal scroll.
public enum GutterInset {
    /// The clip's horizontal bounds origin after its left inset changed from `oldInset` to `newInset`:
    /// the text column that was at the left edge of the visible area stays there, clamped to the
    /// scrollable range (`-newInset` shows the text's left edge beside the gutter).
    public static func originX(_ x: CGFloat, oldInset: CGFloat, newInset: CGFloat,
                               documentWidth: CGFloat, clipWidth: CGFloat, rightInset: CGFloat = 0) -> CGFloat {
        let column = x + oldInset
        let lowest = -newInset
        let highest = max(lowest, documentWidth - clipWidth + rightInset)
        return min(max(column - newInset, lowest), highest)
    }
}
