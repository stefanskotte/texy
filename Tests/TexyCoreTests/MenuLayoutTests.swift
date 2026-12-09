import Testing
@testable import TexyCore

struct MenuLayoutTests {
    @Test func everyCatalogCommandAppearsExactlyOnce() {
        var seen: [CommandID: Int] = [:]
        for group in MenuLayout.groups {
            for section in MenuLayout.sections(for: group) {
                for id in section { seen[id, default: 0] += 1 }
            }
        }
        for spec in CommandCatalog.all {
            #expect(seen[spec.id] == 1, "\(spec.id.rawValue) appears \(seen[spec.id] ?? 0) times")
        }
        #expect(seen.count == CommandCatalog.all.count)
    }

    @Test func commandsSitInTheirCatalogGroup() {
        let byID = Dictionary(uniqueKeysWithValues: CommandCatalog.all.map { ($0.id, $0.menu) })
        for group in MenuLayout.groups {
            for section in MenuLayout.sections(for: group) {
                for id in section { #expect(byID[id] == group, "\(id.rawValue) listed under \(group)") }
            }
        }
    }

    @Test func editMenuHasMultiCursorSectionAfterLineCommands() {
        let sections = MenuLayout.sections(for: .edit)
        let lines = sections.firstIndex(of: [.lineDuplicate, .lineDelete, .lineMoveUp, .lineMoveDown])
        let cursors = sections.firstIndex(of: [.cursorAddAbove, .cursorAddBelow, .cursorAddNextMatch, .cursorSelectAllMatches, .cursorSplitLines])
        #expect(lines != nil)
        #expect(cursors != nil)
        if let lines, let cursors { #expect(cursors == lines + 1) }
        let titles = Dictionary(uniqueKeysWithValues: CommandCatalog.all.map { ($0.id, $0.title) })
        #expect(titles[.cursorAddAbove] == "Add Cursor Above")
        #expect(titles[.cursorAddBelow] == "Add Cursor Below")
        #expect(titles[.cursorAddNextMatch] == "Add Next Match")
        #expect(titles[.cursorSelectAllMatches] == "Select All Matches")
        #expect(titles[.cursorSplitLines] == "Split Selection into Lines")
        #expect(CommandID.cursorSplitLines.rawValue == "cursor.splitIntoLines")
        #expect(CommandID.cursorAddNextMatch.rawValue == "cursor.addNextMatch")
    }

    @Test func noEmptySections() {
        for group in MenuLayout.groups {
            #expect(MenuLayout.sections(for: group).allSatisfy { !$0.isEmpty })
        }
    }

    @Test func standardActionsUseAppKitSelectors() {
        #expect(MenuLayout.standardAction(for: .editUndo) == .init(selector: "undo:"))
        #expect(MenuLayout.standardAction(for: .editRedo) == .init(selector: "redo:"))
        #expect(MenuLayout.standardAction(for: .editCopy) == .init(selector: "copy:"))
        #expect(MenuLayout.standardAction(for: .editSelectAll) == .init(selector: "selectAll:"))
        #expect(MenuLayout.standardAction(for: .appQuit) == .init(selector: "terminate:"))
        #expect(MenuLayout.standardAction(for: .appHide) == .init(selector: "hide:"))
        #expect(MenuLayout.standardAction(for: .windowMinimize) == .init(selector: "performMiniaturize:"))
        #expect(MenuLayout.standardAction(for: .windowZoom) == .init(selector: "performZoom:"))
        #expect(MenuLayout.standardAction(for: .windowToggleFullScreen) == .init(selector: "toggleFullScreen:"))
        #expect(MenuLayout.standardAction(for: .findJumpToSelection) == .init(selector: "centerSelectionInVisibleArea:"))
        // NSTextFinder.Action raw values.
        #expect(MenuLayout.standardAction(for: .findFind) == .init(selector: "performFindPanelAction:", tag: 1))
        #expect(MenuLayout.standardAction(for: .findNext) == .init(selector: "performFindPanelAction:", tag: 2))
        #expect(MenuLayout.standardAction(for: .findPrevious) == .init(selector: "performFindPanelAction:", tag: 3))
        #expect(MenuLayout.standardAction(for: .findUseSelection) == .init(selector: "performFindPanelAction:", tag: 7))
        #expect(MenuLayout.standardAction(for: .findReplace) == .init(selector: "performFindPanelAction:", tag: 12))
        #expect(MenuLayout.standardAction(for: .lineDuplicate) == nil)
        #expect(MenuLayout.standardAction(for: .fileClose) == nil)
    }

    @Test func fontSizeSteps() {
        #expect(FontSizeStep.bigger(13) == 14)
        #expect(FontSizeStep.smaller(13) == 12)
        #expect(FontSizeStep.bigger(FontSizeStep.maximum) == FontSizeStep.maximum)
        #expect(FontSizeStep.smaller(FontSizeStep.minimum) == FontSizeStep.minimum)
        #expect(FontSizeStep.smaller(6.5) == FontSizeStep.minimum)
    }
}
