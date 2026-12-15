import Foundation

/// Where each catalog command sits in the menu bar, and which commands are standard AppKit actions.
/// The app builds its menus from this table plus the resolved `Keymap`.
public enum MenuLayout {
    /// Menu-bar order. The Find menu is a submenu of Edit.
    public static let groups: [MenuGroup] = [.app, .file, .edit, .find, .view, .tabs, .agent, .window]

    /// Sections of one menu, separated in the menu by separators.
    public static func sections(for group: MenuGroup) -> [[CommandID]] {
        switch group {
        case .app:
            return [[.appAbout], [.appCheckForUpdates], [.appSettings, .appOpenSettingsFile, .appOpenKeybindingsFile],
                    [.appHide], [.appQuit]]
        case .file:
            return [[.fileNew, .fileOpen], [.fileSave, .fileSaveAs, .fileSaveAll, .fileRevert],
                    [.fileReopenWithEncoding, .fileSaveWithEncoding], [.fileClose]]
        case .edit:
            return [[.editUndo, .editRedo], [.editCut, .editCopy, .editPaste, .editSelectAll],
                    [.lineDuplicate, .lineDelete, .lineMoveUp, .lineMoveDown],
                    [.cursorAddAbove, .cursorAddBelow, .cursorAddNextMatch, .cursorSelectAllMatches, .cursorSplitLines],
                    [.editIndent, .editOutdent]]
        case .find:
            return [[.findFind, .findReplace, .findNext, .findPrevious, .findUseSelection, .findJumpToSelection],
                    [.gotoLine]]
        case .view:
            return [[.viewToggleWrap, .viewToggleLineNumbers], [.viewFontBigger, .viewFontSmaller, .viewFontReset]]
        case .tabs:
            return [[.tabNext, .tabPrevious],
                    [.tabGoto1, .tabGoto2, .tabGoto3, .tabGoto4, .tabGoto5, .tabGoto6, .tabGoto7, .tabGoto8, .tabGoto9]]
        case .agent:
            return [[.agentOpen, .agentRepeatLast, .agentCancel], [.agentSetApiKey]]
        case .window:
            return [[.windowMinimize, .windowZoom], [.windowToggleFullScreen]]
        }
    }

    /// An AppKit action sent through the responder chain (target nil), so validation stays native.
    public struct StandardAction: Equatable, Sendable {
        /// Objective-C selector name, e.g. `undo:`.
        public let selector: String
        /// `NSMenuItem.tag`; for `performFindPanelAction:` the `NSTextFinder.Action` raw value.
        public let tag: Int
        public init(selector: String, tag: Int = 0) {
            self.selector = selector
            self.tag = tag
        }
    }

    public static func standardAction(for id: CommandID) -> StandardAction? {
        switch id {
        case .appHide: return .init(selector: "hide:")
        case .appQuit: return .init(selector: "terminate:")
        case .editUndo: return .init(selector: "undo:")
        case .editRedo: return .init(selector: "redo:")
        case .editCut: return .init(selector: "cut:")
        case .editCopy: return .init(selector: "copy:")
        case .editPaste: return .init(selector: "paste:")
        case .editSelectAll: return .init(selector: "selectAll:")
        case .findFind: return .init(selector: "performFindPanelAction:", tag: 1)          // showFindInterface
        case .findNext: return .init(selector: "performFindPanelAction:", tag: 2)          // nextMatch
        case .findPrevious: return .init(selector: "performFindPanelAction:", tag: 3)      // previousMatch
        case .findUseSelection: return .init(selector: "performFindPanelAction:", tag: 7)  // setSearchString
        case .findReplace: return .init(selector: "performFindPanelAction:", tag: 12)      // showReplaceInterface
        case .findJumpToSelection: return .init(selector: "centerSelectionInVisibleArea:")
        case .windowMinimize: return .init(selector: "performMiniaturize:")
        case .windowZoom: return .init(selector: "performZoom:")
        case .windowToggleFullScreen: return .init(selector: "toggleFullScreen:")
        default: return nil
        }
    }
}

/// View → Zoom In / Zoom Out: one point per step, within limits.
public enum FontSizeStep {
    public static let minimum: Double = 6
    public static let maximum: Double = 72

    public static func bigger(_ size: Double) -> Double { min(maximum, max(minimum, size.rounded(.down) + 1)) }
    public static func smaller(_ size: Double) -> Double { min(maximum, max(minimum, size.rounded(.up) - 1)) }
}
