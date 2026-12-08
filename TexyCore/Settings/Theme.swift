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
    /// A file over `maxBytes` is skipped unread.
    public static func load(from dir: URL) -> [Theme] {
        var result = builtIn
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for file in files.filter({ $0.pathExtension.lowercased() == "json" })
            .sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard !isTooLarge(file), let data = try? Data(contentsOf: file), let theme = decode(data) else { continue }
            if let i = result.firstIndex(where: { $0.name == theme.name }) {
                result[i] = theme
            } else {
                result.append(theme)
            }
        }
        return result
    }

    /// Theme files are refused unread over this size, like settings.json (`ConfigFile`).
    public static var maxBytes: Int { ConfigFile<Settings>.defaultMaxBytes }

    public enum SelectedTheme: Equatable, Sendable {
        case found(Theme)
        /// `<name>.json` doesn't exist, isn't a valid theme or holds another one: the full library
        /// (`load`, after the first frame) may still have the theme under another file name.
        case notFound
        /// `<name>.json` is too large and wasn't read: use the default theme and show this message.
        case refused(String)
    }

    /// The file a theme is looked for in before the first frame: its name, with `/` and `:` (which
    /// a file name can't hold) as `-`.
    public static func fileName(for name: String) -> String {
        name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".json"
    }

    /// The selected user theme at launch: reads `themes/<name>.json` only (never the whole folder),
    /// with the 1 MB guard. `read` is the file read (tests record it).
    public static func loadSelected(named name: String, from dir: URL,
                                    read: (URL) throws -> Data = { try Data(contentsOf: $0) }) -> SelectedTheme {
        let file = dir.appending(path: fileName(for: name))
        if isTooLarge(file) {
            let limit = ByteCountFormatter.string(fromByteCount: Int64(maxBytes), countStyle: .file)
            return .refused("themes/\(file.lastPathComponent): \(ConfigFile<Settings>.tooLargeMessage) "
                + "(over \(limit)), so it wasn’t read.")
        }
        guard let data = try? read(file), let theme = decode(data), theme.name == name else { return .notFound }
        return .found(theme)
    }

    /// The size of the file a symlink points to, as `ConfigFile` checks it.
    private static func isTooLarge(_ file: URL) -> Bool {
        let path = file.resolvingSymlinksInPath().path
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int else { return false }
        return size > maxBytes
    }

    private static func decode(_ data: Data) -> Theme? {
        guard let theme = try? JSONDecoder().decode(Theme.self, from: data), theme.hasValidColors,
              !theme.name.isEmpty else { return nil }
        return theme
    }

    /// "system" (or an unknown name) maps to Texy Light/Dark.
    public static func resolve(name: String, systemIsDark: Bool, available: [Theme]) -> Theme {
        if name != "system", let t = available.first(where: { $0.name == name }) { return t }
        let wanted = systemIsDark ? darkName : lightName
        return available.first { $0.name == wanted }
            ?? builtIn.first { $0.name == wanted }!
    }
}
