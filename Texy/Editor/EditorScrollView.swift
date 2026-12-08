import AppKit
import TexyCore

/// The editor's scroll view. Keeps the text in place when tiling changes the clip view's left inset
/// (the line-number gutter shown, hidden or resized): see `GutterInset`.
final class EditorScrollView: NSScrollView {
    override func tile() {
        let clip = contentView
        // Taken before tiling: AppKit moves the origin in some of these changes (when it falls outside
        // the new scrollable range) and leaves it in others.
        let oldInset = clip.contentInsets.left
        let oldX = clip.bounds.origin.x
        super.tile()
        let newInset = clip.contentInsets.left
        guard newInset != oldInset, let document = documentView else { return }
        let x = GutterInset.originX(oldX, oldInset: oldInset, newInset: newInset,
                                    documentWidth: document.frame.width, clipWidth: clip.bounds.width,
                                    rightInset: clip.contentInsets.right)
        guard x != clip.bounds.origin.x else { return }
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.origin.y))
        reflectScrolledClipView(clip)
    }
}
