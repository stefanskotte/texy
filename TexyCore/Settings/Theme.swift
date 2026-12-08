import Foundation

public struct RGBA: Equatable, Sendable {
    public var r, g, b, a: Double
    public init(r: Double, g: Double, b: Double, a: Double) {
        self.r = r; self.g = g; self.b = b; self.a = a
    }
}

public struct Theme: Codable, Equatable, Sendable {
    public var name: String
    public var isDark: Bool
    /// All colors are "#RRGGBB" or "#RRGGBBAA".
    public var background: String
    public var text: String
    public var selection: String
    public var caret: String
    public var currentLine: String
    public var lineNumber: String
    public var lineNumberBackground: String

    public init(name: String, isDark: Bool, background: String, text: String, selection: String,
                caret: String, currentLine: String, lineNumber: String, lineNumberBackground: String) {
        self.name = name; self.isDark = isDark; self.background = background; self.text = text
        self.selection = selection; self.caret = caret; self.currentLine = currentLine
        self.lineNumber = lineNumber; self.lineNumberBackground = lineNumberBackground
    }

    public static func color(_ hex: String) -> RGBA? {
        guard hex.hasPrefix("#") else { return nil }
        let digits = hex.dropFirst()
        guard digits.count == 6 || digits.count == 8, digits.allSatisfy(\.isHexDigit),
              let value = UInt64(digits, radix: 16) else { return nil }
        let hasAlpha = digits.count == 8
        let rgb = hasAlpha ? value >> 8 : value
        let alpha = hasAlpha ? Double(value & 0xFF) / 255 : 1
        return RGBA(r: Double((rgb >> 16) & 0xFF) / 255,
                    g: Double((rgb >> 8) & 0xFF) / 255,
                    b: Double(rgb & 0xFF) / 255,
                    a: alpha)
    }

    var hasValidColors: Bool {
        [background, text, selection, caret, currentLine, lineNumber, lineNumberBackground]
            .allSatisfy { Theme.color($0) != nil }
    }
}

public enum ThemeLibrary {
    public static let lightName = "Texy Light"
    public static let darkName = "Texy Dark"

    public static let builtIn: [Theme] = [
        Theme(name: "Texy Light", isDark: false, background: "#FFFFFF", text: "#1D1D1F",
              selection: "#B3D7FF", caret: "#007AFF", currentLine: "#F2F2F7",
              lineNumber: "#6E6E73", lineNumberBackground: "#F7F7F9"),
        Theme(name: "Texy Dark", isDark: true, background: "#1E1E1E", text: "#E6E6E6",
              selection: "#264F78", caret: "#FFFFFF", currentLine: "#2A2A2A",
              lineNumber: "#8E8E93", lineNumberBackground: "#252525"),
        Theme(name: "Paper", isDark: false, background: "#F5EFE0", text: "#3B3226",
              selection: "#E0D2A8", caret: "#8A4B08", currentLine: "#ECE4CF",
              lineNumber: "#756A58", lineNumberBackground: "#EFE8D6"),
        Theme(name: "Midnight", isDark: true, background: "#0B1020", text: "#D6DEEB",
              selection: "#1D3B66", caret: "#7FDBCA", currentLine: "#121A30",
              lineNumber: "#7F8BA6", lineNumberBackground: "#0E1528"),
    ]

    /// Built-ins plus valid `*.json` themes in `dir`; a user theme replaces a built-in of the same name.
    public static func load(from dir: URL) -> [Theme] {
        var result = builtIn
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for file in files.filter({ $0.pathExtension.lowercased() == "json" })
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let data = try? Data(contentsOf: file),
                  let theme = try? JSONDecoder().decode(Theme.self, from: data),
                  theme.hasValidColors, !theme.name.isEmpty else { continue }
            if let i = result.firstIndex(where: { $0.name == theme.name }) {
                result[i] = theme
            } else {
                result.append(theme)
            }
        }
        return result
    }

    /// "system" (or an unknown name) maps to Texy Light/Dark.
    public static func resolve(name: String, systemIsDark: Bool, available: [Theme]) -> Theme {
        if name != "system", let t = available.first(where: { $0.name == name }) { return t }
        let wanted = systemIsDark ? darkName : lightName
        return available.first { $0.name == wanted }
            ?? builtIn.first { $0.name == wanted }!
    }
}
