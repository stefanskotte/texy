// Renders the Texy app icon into Texy/Assets.xcassets/AppIcon.appiconset.
// Usage: swift scripts/make-icon.swift
// A rounded square with a deep charcoal-to-ink gradient, a bold white "T" and a thin caret bar to its right.
import AppKit

let out = URL(fileURLWithPath: "Texy/Assets.xcassets/AppIcon.appiconset")
let sizes: [(Int, Int)] = [(16,1),(16,2),(32,1),(32,2),(128,1),(128,2),(256,1),(256,2),(512,1),(512,2)]

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let inset = s * 0.1
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(colors: [NSColor(srgbRed: 0.20, green: 0.21, blue: 0.24, alpha: 1),    // charcoal
                        NSColor(srgbRed: 0.06, green: 0.08, blue: 0.17, alpha: 1)])!  // ink
        .draw(in: path, angle: -60)
    let font = NSFont.systemFont(ofSize: rect.height * 0.58, weight: .heavy)
    let text = NSAttributedString(string: "T", attributes: [.font: font, .foregroundColor: NSColor.white])
    let size = text.size()
    // The T and the caret, centered together.
    let caretWidth = max(1, (rect.width * 0.035).rounded())
    let gap = rect.width * 0.05
    let total = size.width + gap + caretWidth
    let x = rect.midX - total / 2
    let capHeight = font.capHeight
    let baseline = rect.midY - capHeight / 2
    text.draw(at: NSPoint(x: x, y: baseline + font.descender))
    let caret = NSRect(x: x + size.width + gap, y: baseline - capHeight * 0.12,
                       width: caretWidth, height: capHeight * 1.24)
    NSColor(srgbRed: 0.55, green: 0.75, blue: 1.0, alpha: 1).setFill()
    NSBezierPath(rect: caret).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for (size, scale) in sizes {
    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
    try! draw(size * scale).write(to: out.appendingPathComponent(name))
    images.append(["idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x", "filename": name])
}
let json = try! JSONSerialization.data(withJSONObject: ["images": images, "info": ["version": 1, "author": "xcode"]], options: [.prettyPrinted, .sortedKeys])
try! json.write(to: out.appendingPathComponent("Contents.json"))
