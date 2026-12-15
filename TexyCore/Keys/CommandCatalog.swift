import Foundation

public struct CommandID: RawRepresentable, Hashable, Sendable, Codable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    init(_ rawValue: String) { self.rawValue = rawValue }

    public static let appAbout = CommandID("app.about")
    public static let appSettings = CommandID("app.settings")
    public static let appCheckForUpdates = CommandID("app.checkForUpdates")
    public static let appOpenSettingsFile = CommandID("app.openSettingsFile")
    public static let appOpenKeybindingsFile = CommandID("app.openKeybindingsFile")
    public static let appHide = CommandID("app.hide")
    public static let appQuit = CommandID("app.quit")
    public static let fileNew = CommandID("file.new")
    public static let fileOpen = CommandID("file.open")
    public static let fileSave = CommandID("file.save")
    public static let fileSaveAs = CommandID("file.saveAs")
    public static let fileSaveAll = CommandID("file.saveAll")
    public static let fileRevert = CommandID("file.revert")
    public static let fileReopenWithEncoding = CommandID("file.reopenWithEncoding")
    public static let fileSaveWithEncoding = CommandID("file.saveWithEncoding")
    public static let fileClose = CommandID("file.close")
    public static let editUndo = CommandID("edit.undo")
    public static let editRedo = CommandID("edit.redo")
    public static let editCut = CommandID("edit.cut")
    public static let editCopy = CommandID("edit.copy")
    public static let editPaste = CommandID("edit.paste")
    public static let editSelectAll = CommandID("edit.selectAll")
    public static let lineDuplicate = CommandID("line.duplicate")
    public static let lineDelete = CommandID("line.delete")
    public static let lineMoveUp = CommandID("line.moveUp")
    public static let lineMoveDown = CommandID("line.moveDown")
    public static let cursorAddAbove = CommandID("cursor.addAbove")
    public static let cursorAddBelow = CommandID("cursor.addBelow")
    public static let cursorAddNextMatch = CommandID("cursor.addNextMatch")
    public static let cursorSelectAllMatches = CommandID("cursor.selectAllMatches")
    public static let cursorSplitLines = CommandID("cursor.splitIntoLines")
    public static let editIndent = CommandID("edit.indent")
    public static let editOutdent = CommandID("edit.outdent")
    public static let findFind = CommandID("find.find")
    public static let findReplace = CommandID("find.replace")
    public static let findNext = CommandID("find.next")
    public static let findPrevious = CommandID("find.previous")
    public static let findUseSelection = CommandID("find.useSelection")
    public static let findJumpToSelection = CommandID("find.jumpToSelection")
    public static let gotoLine = CommandID("goto.line")
    public static let viewToggleWrap = CommandID("view.toggleWrap")
    public static let viewToggleLineNumbers = CommandID("view.toggleLineNumbers")
    public static let viewFontBigger = CommandID("view.fontBigger")
    public static let viewFontSmaller = CommandID("view.fontSmaller")
    public static let viewFontReset = CommandID("view.fontReset")
    public static let tabNext = CommandID("tab.next")
    public static let tabPrevious = CommandID("tab.previous")
    public static let tabGoto1 = CommandID("tab.goto1")
    public static let tabGoto2 = CommandID("tab.goto2")
    public static let tabGoto3 = CommandID("tab.goto3")
    public static let tabGoto4 = CommandID("tab.goto4")
    public static let tabGoto5 = CommandID("tab.goto5")
    public static let tabGoto6 = CommandID("tab.goto6")
    public static let tabGoto7 = CommandID("tab.goto7")
    public static let tabGoto8 = CommandID("tab.goto8")
    public static let tabGoto9 = CommandID("tab.goto9")
    public static let agentOpen = CommandID("agent.open")
    public static let agentRepeatLast = CommandID("agent.repeatLast")
    public static let agentCancel = CommandID("agent.cancel")
    public static let agentSetApiKey = CommandID("agent.setApiKey")
    public static let windowMinimize = CommandID("window.minimize")
    public static let windowZoom = CommandID("window.zoom")
    public static let windowToggleFullScreen = CommandID("window.toggleFullScreen")
}

public enum MenuGroup: String, Sendable {
    case app, file, edit, find, view, tabs, agent, window
}

public struct CommandSpec: Sendable {
    public let id: CommandID
    public let title: String
    public let menu: MenuGroup
    public let defaultKeys: [KeyCombo]

    public init(id: CommandID, title: String, menu: MenuGroup, defaultKeys: [KeyCombo]) {
        self.id = id
        self.title = title
        self.menu = menu
        self.defaultKeys = defaultKeys
    }
}

public enum CommandCatalog {
    private static func keys(_ texts: String...) -> [KeyCombo] {
        texts.map { text in
            guard let combo = KeyCombo(text) else { preconditionFailure("Invalid default key \(text)") }
            return combo
        }
    }

    public static let all: [CommandSpec] = [
        CommandSpec(id: .appAbout, title: "About Texy", menu: .app, defaultKeys: keys()),
        CommandSpec(id: .appSettings, title: "Settings…", menu: .app, defaultKeys: keys("cmd+,")),
        CommandSpec(id: .appCheckForUpdates, title: "Check for Updates…", menu: .app, defaultKeys: keys()),
        CommandSpec(id: .appOpenSettingsFile, title: "Open settings.json", menu: .app, defaultKeys: keys()),
        CommandSpec(id: .appOpenKeybindingsFile, title: "Open keybindings.json", menu: .app, defaultKeys: keys()),
        CommandSpec(id: .appHide, title: "Hide Texy", menu: .app, defaultKeys: keys("cmd+h")),
        CommandSpec(id: .appQuit, title: "Quit Texy", menu: .app, defaultKeys: keys("cmd+q")),
        CommandSpec(id: .fileNew, title: "New Tab", menu: .file, defaultKeys: keys("cmd+n", "cmd+t")),
        CommandSpec(id: .fileOpen, title: "Open…", menu: .file, defaultKeys: keys("cmd+o")),
        CommandSpec(id: .fileSave, title: "Save", menu: .file, defaultKeys: keys("cmd+s")),
        CommandSpec(id: .fileSaveAs, title: "Save As…", menu: .file, defaultKeys: keys("cmd+shift+s")),
        CommandSpec(id: .fileSaveAll, title: "Save All", menu: .file, defaultKeys: keys("cmd+alt+s")),
        CommandSpec(id: .fileRevert, title: "Revert to Saved", menu: .file, defaultKeys: keys()),
        CommandSpec(id: .fileReopenWithEncoding, title: "Reopen with Encoding…", menu: .file, defaultKeys: keys()),
        CommandSpec(id: .fileSaveWithEncoding, title: "Save with Encoding…", menu: .file, defaultKeys: keys()),
        CommandSpec(id: .fileClose, title: "Close Tab", menu: .file, defaultKeys: keys("cmd+w")),
        CommandSpec(id: .editUndo, title: "Undo", menu: .edit, defaultKeys: keys("cmd+z")),
        CommandSpec(id: .editRedo, title: "Redo", menu: .edit, defaultKeys: keys("cmd+shift+z")),
        CommandSpec(id: .editCut, title: "Cut", menu: .edit, defaultKeys: keys("cmd+x")),
        CommandSpec(id: .editCopy, title: "Copy", menu: .edit, defaultKeys: keys("cmd+c")),
        CommandSpec(id: .editPaste, title: "Paste", menu: .edit, defaultKeys: keys("cmd+v")),
        CommandSpec(id: .editSelectAll, title: "Select All", menu: .edit, defaultKeys: keys("cmd+a")),
        CommandSpec(id: .lineDuplicate, title: "Duplicate Line", menu: .edit, defaultKeys: keys("cmd+shift+d")),
        CommandSpec(id: .lineDelete, title: "Delete Line", menu: .edit, defaultKeys: keys("cmd+shift+k")),
        CommandSpec(id: .lineMoveUp, title: "Move Line Up", menu: .edit, defaultKeys: keys("cmd+ctrl+up")),
        CommandSpec(id: .lineMoveDown, title: "Move Line Down", menu: .edit, defaultKeys: keys("cmd+ctrl+down")),
        CommandSpec(id: .cursorAddAbove, title: "Add Cursor Above", menu: .edit, defaultKeys: keys("cmd+alt+up", "ctrl+shift+up")),
        CommandSpec(id: .cursorAddBelow, title: "Add Cursor Below", menu: .edit, defaultKeys: keys("cmd+alt+down", "ctrl+shift+down")),
        CommandSpec(id: .cursorAddNextMatch, title: "Add Next Match", menu: .edit, defaultKeys: keys("cmd+d")),
        CommandSpec(id: .cursorSelectAllMatches, title: "Select All Matches", menu: .edit, defaultKeys: keys("ctrl+cmd+g")),
        CommandSpec(id: .cursorSplitLines, title: "Split Selection into Lines", menu: .edit,
                    defaultKeys: keys("cmd+shift+l")),
        CommandSpec(id: .editIndent, title: "Indent", menu: .edit, defaultKeys: keys("cmd+]")),
        CommandSpec(id: .editOutdent, title: "Outdent", menu: .edit, defaultKeys: keys("cmd+[")),
        CommandSpec(id: .findFind, title: "Find…", menu: .find, defaultKeys: keys("cmd+f")),
        CommandSpec(id: .findReplace, title: "Find and Replace…", menu: .find, defaultKeys: keys("cmd+alt+f")),
        CommandSpec(id: .findNext, title: "Find Next", menu: .find, defaultKeys: keys("cmd+g")),
        CommandSpec(id: .findPrevious, title: "Find Previous", menu: .find, defaultKeys: keys("cmd+shift+g")),
        CommandSpec(id: .findUseSelection, title: "Use Selection for Find", menu: .find, defaultKeys: keys("cmd+e")),
        CommandSpec(id: .findJumpToSelection, title: "Jump to Selection", menu: .find, defaultKeys: keys("cmd+j")),
        CommandSpec(id: .gotoLine, title: "Go to Line…", menu: .find, defaultKeys: keys("cmd+l")),
        CommandSpec(id: .viewToggleWrap, title: "Word Wrap", menu: .view, defaultKeys: keys("cmd+alt+w")),
        CommandSpec(id: .viewToggleLineNumbers, title: "Line Numbers", menu: .view, defaultKeys: keys()),
        CommandSpec(id: .viewFontBigger, title: "Zoom In", menu: .view, defaultKeys: keys("cmd+plus", "cmd+=")),
        CommandSpec(id: .viewFontSmaller, title: "Zoom Out", menu: .view, defaultKeys: keys("cmd+-")),
        CommandSpec(id: .viewFontReset, title: "Actual Size", menu: .view, defaultKeys: keys("cmd+0")),
        CommandSpec(id: .tabNext, title: "Next Tab", menu: .tabs, defaultKeys: keys("cmd+shift+]", "ctrl+tab")),
        CommandSpec(id: .tabPrevious, title: "Previous Tab", menu: .tabs, defaultKeys: keys("cmd+shift+[", "ctrl+shift+tab")),
        CommandSpec(id: .tabGoto1, title: "Tab 1", menu: .tabs, defaultKeys: keys("cmd+1")),
        CommandSpec(id: .tabGoto2, title: "Tab 2", menu: .tabs, defaultKeys: keys("cmd+2")),
        CommandSpec(id: .tabGoto3, title: "Tab 3", menu: .tabs, defaultKeys: keys("cmd+3")),
        CommandSpec(id: .tabGoto4, title: "Tab 4", menu: .tabs, defaultKeys: keys("cmd+4")),
        CommandSpec(id: .tabGoto5, title: "Tab 5", menu: .tabs, defaultKeys: keys("cmd+5")),
        CommandSpec(id: .tabGoto6, title: "Tab 6", menu: .tabs, defaultKeys: keys("cmd+6")),
        CommandSpec(id: .tabGoto7, title: "Tab 7", menu: .tabs, defaultKeys: keys("cmd+7")),
        CommandSpec(id: .tabGoto8, title: "Tab 8", menu: .tabs, defaultKeys: keys("cmd+8")),
        CommandSpec(id: .tabGoto9, title: "Last Tab", menu: .tabs, defaultKeys: keys("cmd+9")),
        CommandSpec(id: .agentOpen, title: "Ask Agent…", menu: .agent, defaultKeys: keys("cmd+k")),
        CommandSpec(id: .agentRepeatLast, title: "Repeat Last Instruction", menu: .agent, defaultKeys: keys("cmd+alt+k")),
        CommandSpec(id: .agentCancel, title: "Cancel Agent", menu: .agent, defaultKeys: keys("cmd+.")),
        CommandSpec(id: .agentSetApiKey, title: "Set API Key…", menu: .agent, defaultKeys: keys()),
        CommandSpec(id: .windowMinimize, title: "Minimize", menu: .window, defaultKeys: keys("cmd+m")),
        CommandSpec(id: .windowZoom, title: "Zoom", menu: .window, defaultKeys: keys()),
        CommandSpec(id: .windowToggleFullScreen, title: "Enter Full Screen", menu: .window, defaultKeys: keys("ctrl+cmd+f")),
    ]
}
