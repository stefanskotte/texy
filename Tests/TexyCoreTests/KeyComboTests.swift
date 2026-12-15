import Testing
import Foundation
@testable import TexyCore

@Suite struct KeyComboTests {
    @Test func parsesAndFormats() throws {
        let c = try #require(KeyCombo("Shift+CMD+d"))
        #expect(c.description == "cmd+shift+d")
        #expect(c.modifiers == [.cmd, .shift])
        #expect(c.key == "d")
        let all = try #require(KeyCombo("shift+alt+ctrl+cmd+K"))
        #expect(all.description == "cmd+ctrl+alt+shift+k")
        #expect(KeyCombo(all.description) == all)
    }

    @Test func aliases() throws {
        #expect(KeyCombo("command+x") == KeyCombo("cmd+x"))
        #expect(KeyCombo("super+x") == KeyCombo("cmd+x"))
        #expect(KeyCombo("control+x") == KeyCombo("ctrl+x"))
        #expect(KeyCombo("opt+x") == KeyCombo("alt+x"))
        #expect(KeyCombo("option+x") == KeyCombo("alt+x"))
        let plus = try #require(KeyCombo("cmd+plus"))
        #expect(plus.key == "plus")
        #expect(plus.menuKeyEquivalent.key == "+")
        #expect(KeyCombo("cmd+Return") == KeyCombo("cmd+return"))
        #expect(KeyCombo("cmd+F12")?.key == "f12")
        #expect(KeyCombo("cmd+,")?.key == ",")
    }

    @Test func returnIsEnter() {
        #expect(KeyCombo("cmd+return") == KeyCombo("cmd+enter"))
        #expect(KeyCombo("return")?.key == "enter")
        #expect(KeyCombo("cmd+return")?.description == "cmd+enter")
    }

    @Test func rejectsGarbage() {
        #expect(KeyCombo("cmd+") == nil)
        #expect(KeyCombo("hyper+x") == nil)
        #expect(KeyCombo("") == nil)
        #expect(KeyCombo("cmd") == nil)
        #expect(KeyCombo("cmd+f21") == nil)
        #expect(KeyCombo("cmd+ab") == nil)
        #expect(KeyCombo("cmd++") == nil)
    }

    @Test func menuEquivalentForArrow() throws {
        let c = try #require(KeyCombo("cmd+ctrl+up"))
        #expect(c.menuKeyEquivalent.key == "\u{F700}")
        #expect(c.menuKeyEquivalent.modifierMask == UInt(1 << 20 | 1 << 18))
    }

    @Test func menuEquivalentForShiftedLetterAndBracket() throws {
        let s = try #require(KeyCombo("cmd+shift+s"))
        #expect(s.menuKeyEquivalent.key == "s")
        #expect(s.menuKeyEquivalent.modifierMask == UInt(1 << 20 | 1 << 17))
        // Shift + a symbol or digit: AppKit matches the shifted character (like ⌘? for Help), so the
        // equivalent is the US-layout shifted character without the shift bit.
        let b = try #require(KeyCombo("cmd+shift+]"))
        #expect(b.menuKeyEquivalent.key == "}")
        #expect(b.menuKeyEquivalent.modifierMask == UInt(1 << 20))
        #expect(KeyCombo("cmd+shift+[")?.menuKeyEquivalent.key == "{")
        #expect(KeyCombo("cmd+shift+=")?.menuKeyEquivalent.key == "+")
        #expect(KeyCombo("cmd+shift+1")?.menuKeyEquivalent.key == "!")
        #expect(KeyCombo("cmd+shift+/")?.menuKeyEquivalent.key == "?")
        #expect(KeyCombo("ctrl+shift+.")?.menuKeyEquivalent.modifierMask == UInt(1 << 18))
        // Named keys keep the shift bit.
        #expect(KeyCombo("cmd+shift+up")?.menuKeyEquivalent.modifierMask == UInt(1 << 20 | 1 << 17))
        let alt = try #require(KeyCombo("cmd+alt+s"))
        #expect(alt.menuKeyEquivalent.modifierMask == UInt(1 << 20 | 1 << 19))
    }

    @Test func menuEquivalentForNamedKeys() throws {
        #expect(KeyCombo("cmd+down")?.menuKeyEquivalent.key == "\u{F701}")
        #expect(KeyCombo("left")?.menuKeyEquivalent.key == "\u{F702}")
        #expect(KeyCombo("right")?.menuKeyEquivalent.key == "\u{F703}")
        #expect(KeyCombo("f1")?.menuKeyEquivalent.key == "\u{F704}")
        #expect(KeyCombo("f20")?.menuKeyEquivalent.key == "\u{F717}")
        #expect(KeyCombo("home")?.menuKeyEquivalent.key == "\u{F729}")
        #expect(KeyCombo("end")?.menuKeyEquivalent.key == "\u{F72B}")
        #expect(KeyCombo("pageup")?.menuKeyEquivalent.key == "\u{F72C}")
        #expect(KeyCombo("pagedown")?.menuKeyEquivalent.key == "\u{F72D}")
        #expect(KeyCombo("delete")?.menuKeyEquivalent.key == "\u{F728}")
        #expect(KeyCombo("backspace")?.menuKeyEquivalent.key == "\u{8}")
        #expect(KeyCombo("enter")?.menuKeyEquivalent.key == "\r")
        #expect(KeyCombo("escape")?.menuKeyEquivalent.key == "\u{1b}")
        #expect(KeyCombo("tab")?.menuKeyEquivalent.key == "\t")
        #expect(KeyCombo("space")?.menuKeyEquivalent.key == " ")
    }

    @Test func displayStrings() {
        #expect(KeyCombo("cmd+k")?.displayString == "⌘K")
        #expect(KeyCombo("cmd+shift+s")?.displayString == "⇧⌘S")
        #expect(KeyCombo("cmd+ctrl+alt+shift+up")?.displayString == "⌃⌥⇧⌘↑")
        #expect(KeyCombo("cmd+,")?.displayString == "⌘,")
    }

    @Test func catalogIdsUnique() {
        let ids = CommandCatalog.all.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func catalogHasNoDuplicateDefaults() {
        var seen: [KeyCombo: CommandID] = [:]
        for spec in CommandCatalog.all {
            for k in spec.defaultKeys {
                #expect(seen[k] == nil, "\(k) on \(spec.id.rawValue) and \(seen[k]?.rawValue ?? "")")
                seen[k] = spec.id
            }
        }
    }

    @Test func catalogContents() {
        #expect(CommandCatalog.all.count == 63)
        #expect(spec(.windowMinimize)?.defaultKeys == [KeyCombo("cmd+m")!])
        #expect(spec(.windowToggleFullScreen)?.defaultKeys == [KeyCombo("ctrl+cmd+f")!])
        #expect(spec(.windowZoom)?.menu == .window)
        func spec(_ id: CommandID) -> CommandSpec? { CommandCatalog.all.first { $0.id == id } }
        #expect(spec(.fileNew)?.defaultKeys == [KeyCombo("cmd+n")!, KeyCombo("cmd+t")!])
        #expect(spec(.tabGoto9)?.title == "Last Tab")
        #expect(spec(.tabGoto3)?.title == "Tab 3")
        #expect(spec(.agentOpen)?.title == "Ask Agent…")
        #expect(spec(.agentOpen)?.menu == .agent)
        #expect(spec(.viewFontBigger)?.defaultKeys == [KeyCombo("cmd+plus")!, KeyCombo("cmd+=")!])
        #expect(spec(.viewFontBigger)?.title == "Zoom In")
        #expect(spec(.viewFontSmaller)?.title == "Zoom Out")
        #expect(spec(.tabNext)?.defaultKeys == [KeyCombo("cmd+shift+]")!, KeyCombo("ctrl+tab")!])
        #expect(spec(.tabPrevious)?.defaultKeys == [KeyCombo("cmd+shift+[")!, KeyCombo("ctrl+shift+tab")!])
        #expect(KeyCombo("cmd+plus")!.menuKeyEquivalent.key == "+")
        #expect(spec(.lineMoveUp)?.defaultKeys == [KeyCombo("cmd+ctrl+up")!])
        #expect(spec(.appAbout)?.defaultKeys.isEmpty == true)
    }
}
