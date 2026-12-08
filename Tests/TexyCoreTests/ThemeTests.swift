import Testing
import Foundation
@testable import TexyCore

@Suite struct ThemeTests {
    @Test func themeHexParsing() throws {
        let c = try #require(Theme.color("#FF000080"))
        #expect(c.r == 1 && c.g == 0 && c.b == 0)
        #expect(abs(c.a - 0.5) < 0.01)
        let opaque = try #require(Theme.color("#00FF00"))
        #expect(opaque.g == 1 && opaque.a == 1)
        #expect(Theme.color("red") == nil)
        #expect(Theme.color("#12345") == nil)
        #expect(Theme.color("#GGGGGG") == nil)
    }

    @Test func builtInNames() {
        #expect(ThemeLibrary.builtIn.map(\.name) == ["Texy Light", "Texy Dark", "Paper", "Midnight"])
    }

    @Test func builtInColorsParse() {
        for t in ThemeLibrary.builtIn {
            for hex in [t.background, t.text, t.selection, t.caret, t.currentLine, t.lineNumber, t.lineNumberBackground] {
                #expect(Theme.color(hex) != nil, "\(t.name) \(hex)")
            }
        }
    }

    @Test func builtInContrastAtLeastAA() throws {
        func lum(_ c: RGBA) -> Double {
            func l(_ v: Double) -> Double { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * l(c.r) + 0.7152 * l(c.g) + 0.0722 * l(c.b)
        }
        func ratio(_ a: String, _ b: String) throws -> Double {
            let x = lum(try #require(Theme.color(a))), y = lum(try #require(Theme.color(b)))
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
        for t in ThemeLibrary.builtIn {
            #expect(try ratio(t.text, t.background) >= 4.5, "\(t.name) text")
            #expect(try ratio(t.lineNumber, t.lineNumberBackground) >= 3.0, "\(t.name) gutter")
        }
    }

    @Test func systemThemeResolves() {
        let all = ThemeLibrary.builtIn
        #expect(ThemeLibrary.resolve(name: "system", systemIsDark: true, available: all).name == "Texy Dark")
        #expect(ThemeLibrary.resolve(name: "system", systemIsDark: false, available: all).name == "Texy Light")
        #expect(ThemeLibrary.resolve(name: "Paper", systemIsDark: true, available: all).name == "Paper")
        #expect(ThemeLibrary.resolve(name: "Nope", systemIsDark: true, available: all).name == "Texy Dark")
    }

    @Test func userThemeOverridesBuiltIn() throws {
        let dir = try TempDir.make()
        var custom = ThemeLibrary.builtIn[0]
        custom.background = "#123456"
        try JSONEncoder().encode(custom).write(to: dir.appending(path: "a.json"))
        var extra = custom
        extra.name = "Mine"
        try JSONEncoder().encode(extra).write(to: dir.appending(path: "b.json"))
        try Data("not json".utf8).write(to: dir.appending(path: "bad.json"))
        var badColor = custom
        badColor.name = "Broken"
        badColor.text = "nope"
        try JSONEncoder().encode(badColor).write(to: dir.appending(path: "c.json"))
        try Data("x".utf8).write(to: dir.appending(path: "readme.txt"))

        let themes = ThemeLibrary.load(from: dir)
        #expect(themes.count == 5)
        #expect(themes.first { $0.name == "Texy Light" }?.background == "#123456")
        #expect(themes.contains { $0.name == "Mine" })
        #expect(!themes.contains { $0.name == "Broken" })
    }

    @Test func missingDirYieldsBuiltIns() {
        let dir = URL(filePath: "/nonexistent-\(UUID().uuidString)")
        #expect(ThemeLibrary.load(from: dir) == ThemeLibrary.builtIn)
    }
}
