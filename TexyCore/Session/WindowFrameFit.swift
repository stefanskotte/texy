import CoreGraphics

/// Puts a saved window frame back on the screens that exist now (monitor unplugged, resolution changed).
public enum WindowFrameFit {
    /// `screens`: the screens' visible frames, main screen first. nil: the frame isn't usable (too small,
    /// or no screens), so the window keeps its default.
    /// "Visible" is judged against the single screen the frame overlaps most, not the sum over screens:
    /// a frame straddling two screens is snapped wholly onto the better one, never left spanning.
    /// A frame at least a third visible on some screen stays there, shrunk and shifted to lie inside it.
    /// Any other frame is centred on `screens[0]`, shrunk to fit.
    public static func fit(_ frame: CGRect, screens: [CGRect],
                           minSize: CGSize = CGSize(width: 200, height: 150)) -> CGRect? {
        guard let main = screens.first, frame.width >= minSize.width, frame.height >= minSize.height,
              frame.origin.x.isFinite, frame.origin.y.isFinite else { return nil }
        let area = frame.width * frame.height
        var best: (screen: CGRect, overlap: CGFloat)?
        for screen in screens {
            let r = frame.intersection(screen)
            let overlap = r.isNull ? 0 : r.width * r.height
            if overlap > (best?.overlap ?? 0) { best = (screen, overlap) }
        }
        if let best, best.overlap * 3 >= area {
            return inside(frame, of: best.screen)
        }
        var centred = inside(CGRect(origin: .zero, size: frame.size), of: main)
        centred.origin = CGPoint(x: main.midX - centred.width / 2, y: main.midY - centred.height / 2)
        return centred
    }

    private static func inside(_ frame: CGRect, of screen: CGRect) -> CGRect {
        let w = min(frame.width, screen.width), h = min(frame.height, screen.height)
        let x = min(max(frame.minX, screen.minX), screen.maxX - w)
        let y = min(max(frame.minY, screen.minY), screen.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
