import Foundation

/// A keyboard shortcut: modifier set plus one key.
///
/// Text form is `+`-separated and case-insensitive, e.g. `cmd+shift+d`. Printable keys are one character
/// (stored lowercase; the plus key is written `plus`); other keys use names like `up`, `enter`, `f5`.
public struct KeyCombo: Hashable, Sendable, CustomStringConvertible {
    public struct Modifiers: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let cmd = Modifiers(rawValue: 1 << 0)
        public static let ctrl = Modifiers(rawValue: 1 << 1)
        public static let alt = Modifiers(rawValue: 1 << 2)
        public static let shift = Modifiers(rawValue: 1 << 3)
    }

    public var modifiers: Modifiers
    public var key: String

    public init(modifiers: Modifiers, key: String) {
        self.modifiers = modifiers
        self.key = key
    }

    static let namedKeys: Set<String> = {
        var s: Set<String> = ["left", "right", "up", "down", "enter", "return", "escape", "tab", "space",
                              "backspace", "delete", "home", "end", "pageup", "pagedown", "plus"]
        for n in 1...20 { s.insert("f\(n)") }
        return s
    }()

    public init?(_ text: String) {
        let parts = text.split(separator: "+", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard let keyPart = parts.last, !keyPart.isEmpty else { return nil }
        var mods: Modifiers = []
        for part in parts.dropLast() {
            switch part {
            case "cmd", "command", "super": mods.insert(.cmd)
            case "ctrl", "control": mods.insert(.ctrl)
            case "alt", "opt", "option": mods.insert(.alt)
            case "shift": mods.insert(.shift)
            default: return nil
            }
        }
        if keyPart.count == 1 {
            guard let scalar = keyPart.unicodeScalars.first,
                  !CharacterSet.whitespacesAndNewlines.contains(scalar),
                  !CharacterSet.controlCharacters.contains(scalar),
                  keyPart != "+" else { return nil }
        } else if !Self.namedKeys.contains(keyPart) {
            return nil
        }
        self.init(modifiers: mods, key: keyPart == "return" ? "enter" : keyPart)
    }

    public var description: String {
        var parts: [String] = []
        if modifiers.contains(.cmd) { parts.append("cmd") }
        if modifiers.contains(.ctrl) { parts.append("ctrl") }
        if modifiers.contains(.alt) { parts.append("alt") }
        if modifiers.contains(.shift) { parts.append("shift") }
        parts.append(key)
        return parts.joined(separator: "+")
    }

    /// Key string and raw `NSEvent.ModifierFlags` mask for `NSMenuItem.keyEquivalent` / `keyEquivalentModifierMask`.
    /// Letters stay lowercase with the shift bit set, which is what AppKit expects.
    ///
    /// Shift plus a symbol or digit (`cmd+shift+]`) becomes the shifted character without the shift bit
    /// (`}` + ⌘), the way AppKit expects it (compare ⌘? for Help): the key event carries the shifted
    /// character, so an item with `]` + shift would never match, and would match plain ⌘] instead.
    /// The shifted characters are those of the US layout.
    public var menuKeyEquivalent: (key: String, modifierMask: UInt) {
        var mask: UInt = 0
        let shifted = modifiers.contains(.shift) ? Self.usShifted[key] : nil
        if modifiers.contains(.shift), shifted == nil { mask |= 1 << 17 }
        if modifiers.contains(.ctrl) { mask |= 1 << 18 }
        if modifiers.contains(.alt) { mask |= 1 << 19 }
        if modifiers.contains(.cmd) { mask |= 1 << 20 }
        return (shifted ?? Self.menuCharacter(for: key), mask)
    }

    /// US-layout shift map for symbol and digit keys.
    static let usShifted: [String: String] = [
        "`": "~", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(",
        "0": ")", "-": "_", "=": "+", "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"", ",": "<",
        ".": ">", "/": "?",
    ]

    static func menuCharacter(for key: String) -> String {
        func fn(_ code: UInt32) -> String { String(Character(Unicode.Scalar(code)!)) }
        switch key {
        case "up": return fn(0xF700)
        case "down": return fn(0xF701)
        case "left": return fn(0xF702)
        case "right": return fn(0xF703)
        case "home": return fn(0xF729)
        case "end": return fn(0xF72B)
        case "pageup": return fn(0xF72C)
        case "pagedown": return fn(0xF72D)
        case "delete": return fn(0xF728)
        case "backspace": return "\u{8}"
        case "enter", "return": return "\r"
        case "escape": return "\u{1b}"
        case "tab": return "\t"
        case "space": return " "
        case "plus": return "+"
        default:
            if key.count > 1, key.hasPrefix("f"), let n = UInt32(key.dropFirst()), (1...20).contains(n) {
                return fn(0xF704 + n - 1)
            }
            return key
        }
    }

    /// Glyph form for UI, e.g. `⌘⇧S`.
    public var displayString: String {
        var s = ""
        if modifiers.contains(.ctrl) { s += "⌃" }
        if modifiers.contains(.alt) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.cmd) { s += "⌘" }
        switch key {
        case "up": s += "↑"
        case "down": s += "↓"
        case "left": s += "←"
        case "right": s += "→"
        case "enter", "return": s += "↩"
        case "escape": s += "⎋"
        case "tab": s += "⇥"
        case "space": s += "Space"
        case "backspace": s += "⌫"
        case "delete": s += "⌦"
        case "home": s += "↖"
        case "end": s += "↘"
        case "pageup": s += "⇞"
        case "pagedown": s += "⇟"
        case "plus": s += "+"
        default: s += key.uppercased()
        }
        return s
    }
}
