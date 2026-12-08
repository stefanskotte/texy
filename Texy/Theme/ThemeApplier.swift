import AppKit
import TexyCore

/// Applies a `Theme`'s colors to an editor, its gutter and the status bar, and resolves the
/// `"system"` theme from the app's light/dark appearance.
enum ThemeApplier {
    @MainActor
    static func apply(_ theme: Theme, to text: EditorTextView, ruler: LineNumberRulerView, statusBar: StatusBarView) {
        applyEditorColors(theme, to: text)
        applyChrome(theme, to: text, ruler: ruler, statusBar: statusBar)
    }

    /// Everything but the editor's own colors: appearance, gutter and status bar. At launch the
    /// editor colors are already applied by `EditorFactory`, so only this part runs then.
    @MainActor
    static func applyChrome(_ theme: Theme, to text: EditorTextView, ruler: LineNumberRulerView, statusBar: StatusBarView) {
        let gutterText = color(theme.lineNumber)
        let gutterBackground = color(theme.lineNumberBackground)
        // Scrollers, find bar and menus follow the theme's darkness, whatever the system setting.
        let appearance = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)

        text.enclosingScrollView?.appearance = appearance

        ruler.numberColor = gutterText
        ruler.gutterColor = gutterBackground

        statusBar.appearance = appearance
        statusBar.backgroundColor = gutterBackground
        statusBar.textColor = gutterText
    }

    /// Background, text, caret, selection and current-line colors of the editor itself.
    @MainActor
    static func applyEditorColors(_ theme: Theme, to text: EditorTextView) {
        let background = color(theme.background)
        let foreground = color(theme.text)
        text.enclosingScrollView?.backgroundColor = background
        text.backgroundColor = background
        text.drawsBackground = true
        text.insertionPointColor = color(theme.caret)
        text.selectedTextAttributes = [.backgroundColor: color(theme.selection)]
        text.currentLineColor = color(theme.currentLine)
        text.typingAttributes[.foregroundColor] = foreground
        // Plain text has one color: set it on the whole storage (a single attribute run).
        text.textColor = foreground
    }

    /// The theme for `name`: "system" (or an unknown name) follows the app's effective appearance.
    @MainActor
    static func resolve(name: String, available: [Theme] = ThemeLibrary.builtIn) -> Theme {
        ThemeLibrary.resolve(name: name, systemIsDark: systemIsDark, available: available)
    }

    @MainActor
    static var systemIsDark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// Calls `onChange` on the main actor whenever the app's effective appearance changes
    /// (System Settings → Appearance). Keep the returned observation alive.
    @MainActor
    static func observeSystemAppearance(_ onChange: @escaping @MainActor @Sendable () -> Void) -> NSKeyValueObservation {
        NSApp.observe(\.effectiveAppearance, options: [.new]) { _, _ in
            Task { @MainActor in onChange() }
        }
    }

    static func color(_ hex: String) -> NSColor {
        guard let c = Theme.color(hex) else { return .textColor }
        return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a)
    }
}
