import Testing
import Foundation
@testable import TexyCore

struct DocumentPolicyTests {
    // MARK: Save failures → user actions

    @Test func unrepresentableNamesCharacterLineAndColumn() {
        let error = CodecError.unrepresentable(character: "€", line: 3, column: 7, encoding: .isoLatin1)
        let failure = SaveFailure.classify(error, fileName: "a.txt")
        let name = EncodingCatalog.info(for: .isoLatin1).name
        #expect(failure == .unrepresentable(message:
            "Can't save as \(name): '€' on line 3, column 7 can't be represented. Choose another encoding or remove the character."))
        #expect(!failure.offersSaveAs)
        #expect(!failure.offersSaveAgain)
    }

    @Test func missingFileOffersSaveAgainAndSaveAs() {
        let failure = SaveFailure.classify(FileIOError.fileMissing, fileName: "notes.txt")
        #expect(failure == .fileMissing(message: "The file “notes.txt” no longer exists. Save it again?"))
        #expect(failure.offersSaveAs)
        #expect(failure.offersSaveAgain)
    }

    @Test func readOnlyOffersSaveAs() {
        let failure = SaveFailure.classify(FileIOError.writeFailed("notes.txt is read-only"), fileName: "notes.txt")
        guard case let .writeFailed(message) = failure else { Issue.record("wrong case \(failure)"); return }
        #expect(message.contains("notes.txt is read-only"))
        #expect(failure.offersSaveAs)
        #expect(!failure.offersSaveAgain)
    }

    @Test func unknownErrorIsAWriteFailureWithSaveAs() {
        struct Odd: Error {}
        let failure = SaveFailure.classify(Odd(), fileName: "x")
        guard case .writeFailed = failure else { Issue.record("wrong case \(failure)"); return }
        #expect(failure.offersSaveAs)
    }

    // MARK: External changes

    private let a = FileStamp(modDate: Date(timeIntervalSince1970: 100), size: 10)
    private let b = FileStamp(modDate: Date(timeIntervalSince1970: 200), size: 10)

    @Test func externalChangeDecisionTable() {
        #expect(ExternalChange.decide(known: a, current: a, isDirty: false) == .none)
        #expect(ExternalChange.decide(known: a, current: a, isDirty: true) == .none)
        #expect(ExternalChange.decide(known: a, current: b, isDirty: false) == .reload)
        #expect(ExternalChange.decide(known: a, current: b, isDirty: true) == .askChanged)
        #expect(ExternalChange.decide(known: a, current: nil, isDirty: false) == .missing)
        #expect(ExternalChange.decide(known: a, current: nil, isDirty: true) == .missing)
        // Never stamped (e.g. attributes unreadable at load) but present now: treat as changed.
        #expect(ExternalChange.decide(known: nil, current: b, isDirty: false) == .reload)
    }

    @Test func keepMineStampStopsAsking() {
        // Keep Mine stores the current stamp as known: the same change is not reported again.
        var known = a
        #expect(ExternalChange.decide(known: known, current: b, isDirty: true) == .askChanged)
        known = b
        #expect(ExternalChange.decide(known: known, current: b, isDirty: true) == .none)
    }

    // MARK: Encoding switches

    @Test func reopenAsksOnlyWhenDirty() {
        #expect(EncodingChange.reopenNeedsConfirmation(isDirty: true))
        #expect(!EncodingChange.reopenNeedsConfirmation(isDirty: false))
    }

    @Test func convertReportsFirstUnrepresentableCharacter() {
        let error = EncodingChange.unrepresentable(in: "abc\nd€f", for: .isoLatin1)
        #expect(error == .unrepresentable(character: "€", line: 2, column: 2, encoding: .isoLatin1))
        #expect(EncodingChange.unrepresentable(in: "abc\næøå", for: .isoLatin1) == nil)
        #expect(EncodingChange.unrepresentable(in: "Привет", for: .windowsCP1251) == nil)
        #expect(EncodingChange.unrepresentable(in: "", for: .ascii) == nil)
    }

    @Test func convertBOMRules() {
        // UTF-16/32 get a BOM so other tools can detect them; UTF-8 only when chosen; legacy never.
        #expect(EncodingChange.bom(for: .utf16LittleEndian, utf8BOM: false))
        #expect(EncodingChange.bom(for: .utf16BigEndian, utf8BOM: false))
        #expect(EncodingChange.bom(for: .utf32LittleEndian, utf8BOM: false))
        #expect(!EncodingChange.bom(for: .utf8, utf8BOM: false))
        #expect(EncodingChange.bom(for: .utf8, utf8BOM: true))
        #expect(!EncodingChange.bom(for: .windowsCP1251, utf8BOM: true))
    }

    // MARK: Save text preparation (line endings)

    @Test func consistentEndingNormalizesStrayBreaksBeforeSave() throws {
        // A CRLF document (LF in memory) with a pasted CRLF line must not save as CR CR LF.
        let text = SaveText.prepare("a\nb\r\nc\rd\n", lineEnding: .crlf)
        let data = try TextCodec.encode(text, encoding: .utf8, hasBOM: false, lineEnding: .crlf)
        #expect(data == Data("a\r\nb\r\nc\r\nd\r\n".utf8))
        let lf = SaveText.prepare("a\r\nb\rc\n", lineEnding: .lf)
        #expect(lf == "a\nb\nc\n")
    }

    @Test func mixedEndingIsKeptByteExact() {
        let mixed = "a\r\nb\nc\rd"
        #expect(SaveText.prepare(mixed, lineEnding: .mixed) == mixed)
    }

    @Test func plainTextIsReturnedUnchanged() {
        #expect(SaveText.prepare("no breaks", lineEnding: .crlf) == "no breaks")
        #expect(SaveText.prepare("", lineEnding: .cr) == "")
    }

    // MARK: Opening

    @Test func openPlanClassifiesBySizeAndKind() throws {
        let small = try TempDir.file("s.txt", Data("hi".utf8))
        #expect(OpenPlan.classify(small) == .load(async: false))

        let big = try TempDir.file("b.txt", Data(count: Int(FileIO.asyncThresholdBytes)))
        #expect(OpenPlan.classify(big) == .load(async: true))

        let folder = try TempDir.make()
        #expect(OpenPlan.classify(folder) == .folder)

        #expect(OpenPlan.classify(folder.appending(path: "nope.txt")) == .notFound)
    }

    @Test func openPlanRefusesOverTheLimit() throws {
        let url = try TempDir.make().appending(path: "huge.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: UInt64(FileIO.maxOpenBytes + 1))   // sparse: no real disk use
        try handle.close()
        #expect(OpenPlan.classify(url) == .tooLarge(bytes: FileIO.maxOpenBytes + 1))
        let message = OpenPlan.tooLargeMessage(name: "huge.log", bytes: FileIO.maxOpenBytes + 1)
        #expect(message.contains("huge.log") && message.contains("500 MB"))
    }

    @Test func openPlanFollowsSymlinkToFolder() throws {
        let dir = try TempDir.make()
        let target = dir.appending(path: "sub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let link = dir.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(OpenPlan.classify(link) == .folder)
    }

    // MARK: Long lines and selection

    @Test func longestLineFromIndex() {
        func longest(_ s: String) -> Int {
            let text = s as NSString
            return LongLines.longest(in: text, index: LineIndex(text: text))
        }
        #expect(longest("") == 0)
        #expect(longest("ab\ncdef\ng") == 4)
        #expect(longest("abc\r\nd") == 3)   // terminators excluded
        #expect(longest("abcde\r\nabcdef\n") == 6)
        #expect(longest("abc\r") == 3)
        let long = String(repeating: "x", count: LongLines.limit + 1)
        let over = ("a\n" + long + "\nb") as NSString
        #expect(LongLines.exceedsLimit(over, index: LineIndex(text: over)))
        let at = String(repeating: "x", count: LongLines.limit) as NSString
        #expect(!LongLines.exceedsLimit(at, index: LineIndex(text: at)))
    }

    // MARK: Long right-to-left lines

    private func rtlLine(_ s: String) -> Int? {
        let text = s as NSString
        return LongLines.overlongRightToLeftLine(in: text, index: LineIndex(text: text))
    }

    /// A line of `count` UTF-16 units: Hebrew letters with spaces (every unit is one character).
    private func hebrew(_ count: Int) -> String {
        String(String(repeating: "שלום ", count: count / 5 + 1).prefix(count))
    }

    @Test func rightToLeftLineAtTheLimitBoundary() {
        let n = LongLines.rightToLeftLimit
        #expect(rtlLine(hebrew(n - 1)) == nil)
        #expect(rtlLine(hebrew(n)) == nil)
        #expect(rtlLine(hebrew(n + 1)) == n + 1)
        // Terminators don't count toward the length.
        #expect(rtlLine("a\n" + hebrew(n) + "\r\nb") == nil)
        #expect(rtlLine("a\n" + hebrew(n + 1) + "\r\nb") == n + 1)
    }

    @Test func longLeftToRightLineIsDisplayed() {
        let n = LongLines.rightToLeftLimit
        #expect(rtlLine(String(repeating: "x", count: n * 2)) == nil)
    }

    /// Mixed Latin and Arabic on one long line counts: it holds right-to-left text.
    @Test func mixedLineWithRightToLeftTextCounts() {
        let n = LongLines.rightToLeftLimit
        let line = String(repeating: "x", count: n) + "مرحبا"
        #expect(rtlLine(line) == n + 5)
    }

    /// Right-to-left text only on a short line, next to a long left-to-right line: displayed.
    @Test func rightToLeftOnlyOnAShortLineIsDisplayed() {
        let n = LongLines.rightToLeftLimit
        #expect(rtlLine("שלום\n" + String(repeating: "x", count: n * 2) + "\nمرحبا") == nil)
    }

    /// Of several long right-to-left lines, the longest is reported.
    @Test func longestOverlongRightToLeftLineIsReported() {
        let n = LongLines.rightToLeftLimit
        #expect(rtlLine(hebrew(n + 1) + "\n" + hebrew(n + 7) + "\n" + String(repeating: "x", count: n * 3)) == n + 7)
    }

    /// The String entry point (a freshly read text, before it has an index) gives the same answers.
    @Test func stringEntryPointMatchesIndexedCheck() {
        let n = LongLines.rightToLeftLimit
        let samples = [
            "", "short שלום", hebrew(n), hebrew(n + 1), "a\n" + hebrew(n + 3) + "\r\nb",
            String(repeating: "x", count: n * 2), "שלום\n" + String(repeating: "x", count: n * 2),
            String(repeating: "x", count: n) + "مرحبا",
        ]
        for sample in samples {
            #expect(LongLines.overlongRightToLeftLine(in: sample) == rtlLine(sample))
            #expect(LongLines.overlongRightToLeftLine(in: NSString(string: sample) as String) == rtlLine(sample))
        }
    }

    // MARK: Whole-text replace (reload, and its undo and redo)

    /// Displayable → overlong: hidden before the text goes in.
    @Test func replaceWithOverlongTextHides() {
        #expect(RightToLeftTransition.decide(current: nil, new: 50_000) == .hide(length: 50_000))
        #expect(RightToLeftTransition.decide(current: nil, newText: hebrew(101) as NSString, limit: 100)
            == .hide(length: 101))
    }

    /// Overlong → displayable: the editor comes back once the text is in place.
    @Test func replaceWithDisplayableTextShows() {
        #expect(RightToLeftTransition.decide(current: 50_000, new: nil) == .show)
        #expect(RightToLeftTransition.decide(current: 101, newText: "short שלום" as NSString, limit: 100) == .show)
        #expect(RightToLeftTransition.decide(current: 101, newText: String(repeating: "x", count: 500) as NSString,
                                             limit: 100) == .show)
    }

    /// Overlong → overlong: stays hidden; the notice follows the new length.
    @Test func replaceOverlongWithOverlong() {
        #expect(RightToLeftTransition.decide(current: 50_000, new: 50_000) == .unchanged)
        #expect(RightToLeftTransition.decide(current: 50_000, new: 60_000) == .hide(length: 60_000))
        #expect(RightToLeftTransition.decide(current: 101, newText: hebrew(101) as NSString, limit: 100) == .unchanged)
        #expect(RightToLeftTransition.decide(current: 101, newText: ("a\n" + hebrew(150)) as NSString, limit: 100)
            == .hide(length: 150))
    }

    /// Displayable → displayable: nothing to do.
    @Test func replaceDisplayableWithDisplayable() {
        #expect(RightToLeftTransition.decide(current: nil, new: nil) == .unchanged)
        #expect(RightToLeftTransition.decide(current: nil, newText: hebrew(100) as NSString, limit: 100) == .unchanged)
        #expect(RightToLeftTransition.decide(current: nil, newText: "" as NSString) == .unchanged)
    }

    @Test func rightToLeftMessageNamesTheLength() {
        #expect(LongLines.rightToLeftMessage(length: 2_600_000)
            == "This file has a right-to-left line of 2,600,000 characters, which macOS can’t lay out quickly. "
            + "Texy won’t display it.")
    }

    @Test func selectionClampsToNewLength() {
        #expect(SelectionClamp.clamp(NSRange(location: 2, length: 3), length: 10) == NSRange(location: 2, length: 3))
        #expect(SelectionClamp.clamp(NSRange(location: 8, length: 5), length: 10) == NSRange(location: 8, length: 2))
        #expect(SelectionClamp.clamp(NSRange(location: 20, length: 5), length: 10) == NSRange(location: 10, length: 0))
        #expect(SelectionClamp.clamp(NSRange(location: 3, length: 0), length: 0) == NSRange(location: 0, length: 0))
    }
}

@MainActor
struct DirtyTrackerSavePointTests {
    private final class Box { var value = 0 }

    private static func set(_ box: Box, _ value: Int, _ undo: UndoManager) {
        let old = box.value
        box.value = value
        undo.registerUndo(withTarget: box) { set($0, old, undo) }
    }

    private func edit(_ undo: UndoManager, _ box: Box) {
        undo.beginUndoGrouping()
        Self.set(box, box.value + 1, undo)
        undo.endUndoGrouping()
    }

    /// A save point recorded while an undo group is still open (a reload's explicit group nested in
    /// AppKit's event group, which closes at the end of the run-loop turn) is the state after that
    /// group closes: clean right away and once it closes, dirty after undoing the reload.
    @Test func savePointInsideOpenGroupCountsTheGroup() {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let tracker = DirtyTracker(undoManager: undo)
        let box = Box()
        edit(undo, box)
        undo.beginUndoGrouping()   // the event group
        edit(undo, box)            // the reload, nested
        tracker.markSaved()
        #expect(!tracker.isDirty)
        undo.endUndoGrouping()     // end of the run-loop turn
        #expect(!tracker.isDirty)
        undo.undo()
        #expect(tracker.isDirty)
        undo.redo()
        #expect(!tracker.isDirty)
        edit(undo, box)
        #expect(tracker.isDirty)
    }

    /// A background save snapshots the text at change count N; edits made while it writes keep the
    /// tab dirty, and undoing back to N is clean.
    @Test func savePointAtSnapshotCount() {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let tracker = DirtyTracker(undoManager: undo)
        let box = Box()
        edit(undo, box)
        let snapshot = tracker.snapshotForSave()
        edit(undo, box)   // typed while saving
        tracker.markSaved(atChangeCount: snapshot)
        #expect(tracker.isDirty)
        undo.undo()
        #expect(!tracker.isDirty)
    }

    @Test func savePointClearsExternalMark() {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let tracker = DirtyTracker(undoManager: undo)
        tracker.markDirty()
        tracker.markSaved(atChangeCount: tracker.snapshotForSave())
        #expect(!tracker.isDirty)
    }

    @Test func markDuringSaveStaysDirty() {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let tracker = DirtyTracker(undoManager: undo)
        let snapshot = tracker.snapshotForSave()
        tracker.markDirty()   // e.g. the save encoding changed while writing
        tracker.markSaved(atChangeCount: snapshot)
        #expect(tracker.isDirty)
    }

    /// Undo below the snapshot and a new edit while saving: the same change count now means other
    /// text, so the saved state is unreachable and the tab stays dirty.
    @Test func branchDuringSaveStaysDirty() {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let tracker = DirtyTracker(undoManager: undo)
        let box = Box()
        edit(undo, box)
        edit(undo, box)
        let snapshot = tracker.snapshotForSave()   // count 2
        undo.undo()                                // 1
        edit(undo, box)                            // 2 again, different text
        tracker.markSaved(atChangeCount: snapshot)
        #expect(tracker.isDirty)
        undo.undo()
        #expect(tracker.isDirty)
    }
}

struct EncodingShortNameTests {
    @Test func shortNamesForTheStatusBar() {
        #expect(EncodingCatalog.shortName(for: .utf8) == "UTF-8")
        #expect(EncodingCatalog.shortName(for: .utf16LittleEndian) == "UTF-16 LE")
        #expect(EncodingCatalog.shortName(for: .utf16BigEndian) == "UTF-16 BE")
        #expect(EncodingCatalog.shortName(for: .utf32LittleEndian) == "UTF-32 LE")
        #expect(EncodingCatalog.shortName(for: .windowsCP1251) == "Windows-1251")
        #expect(EncodingCatalog.shortName(for: .windowsCP1252) == "Windows-1252")
        #expect(EncodingCatalog.shortName(for: .isoLatin1) == "ISO-8859-1")
        #expect(EncodingCatalog.shortName(for: .shiftJIS) == "Shift_JIS")
        #expect(EncodingCatalog.shortName(for: .macOSRoman) == "Mac Roman")
        #expect(EncodingCatalog.shortName(for: .ascii) == "ASCII")
        #expect(EncodingCatalog.shortName(for: EncodingCatalog.nsEncoding(.KOI8_R)) == "KOI8-R")
        #expect(EncodingCatalog.shortName(for: EncodingCatalog.nsEncoding(.GB_18030_2000)) == "GB18030")
        #expect(EncodingCatalog.shortName(for: EncodingCatalog.nsEncoding(.big5)) == "Big5")
        // No compact name: the full name.
        let macCyrillic = EncodingCatalog.nsEncoding(.macCyrillic)
        #expect(EncodingCatalog.shortName(for: macCyrillic) == EncodingCatalog.info(for: macCyrillic).name)
    }

    @Test func bomIsShownForUTF8Only() {
        #expect(EncodingCatalog.shortName(for: .utf8, hasBOM: true) == "UTF-8 with BOM")
        #expect(EncodingCatalog.shortName(for: .utf16LittleEndian, hasBOM: true) == "UTF-16 LE")
    }
}

struct FixRound1PolicyTests {
    private let a = FileStamp(modDate: Date(timeIntervalSince1970: 100), size: 10)
    private let b = FileStamp(modDate: Date(timeIntervalSince1970: 200), size: 12)

    /// Saving over a file that changed on disk since it was loaded, saved or "kept" must ask.
    @Test func saveConflictDecision() {
        #expect(!SaveConflict.exists(known: a, current: a, createIfMissing: false))
        #expect(SaveConflict.exists(known: a, current: b, createIfMissing: false))
        // Gone: the missing-file flow handles it, not a conflict.
        #expect(!SaveConflict.exists(known: a, current: nil, createIfMissing: false))
        // Save As / re-create: the user chose the target (the save panel asks about replacing).
        #expect(!SaveConflict.exists(known: a, current: b, createIfMissing: true))
        // Never stamped but a file is there: ask.
        #expect(SaveConflict.exists(known: nil, current: b, createIfMissing: false))
        #expect(SaveConflict.message(fileName: "x.txt") == "“x.txt” was changed by another application.")
    }

    /// Picking the encoding a document already has keeps its BOM state (no silent BOM toggle).
    @Test func sameEncodingKeepsBOM() {
        #expect(!EncodingChange.bom(for: .utf16LittleEndian, utf8BOM: false, current: .utf16LittleEndian, currentBOM: false))
        #expect(EncodingChange.bom(for: .utf16LittleEndian, utf8BOM: false, current: .utf16LittleEndian, currentBOM: true))
        #expect(!EncodingChange.bom(for: .utf32BigEndian, utf8BOM: false, current: .utf32BigEndian, currentBOM: false))
        // A different encoding follows the conversion rules.
        #expect(EncodingChange.bom(for: .utf16BigEndian, utf8BOM: false, current: .utf16LittleEndian, currentBOM: false))
        #expect(!EncodingChange.bom(for: .windowsCP1252, utf8BOM: false, current: .utf8, currentBOM: true))
        // UTF-8 has two explicit menu entries: the choice decides.
        #expect(EncodingChange.bom(for: .utf8, utf8BOM: true, current: .utf8, currentBOM: false))
        #expect(!EncodingChange.bom(for: .utf8, utf8BOM: false, current: .utf8, currentBOM: true))
    }
}

struct ReloadPlanTests {
    /// Identical text (a `touch`, a rewrite with the same content) is no reload at all.
    @Test func identicalTextIsUnchanged() {
        #expect(ReloadPlan.decide(sameText: true, isLarge: false, topUndoIsReload: false, canRedo: false) == .unchanged)
        #expect(ReloadPlan.decide(sameText: true, isLarge: true, topUndoIsReload: true, canRedo: false) == .unchanged)
    }

    /// Large files (async-load size) reset undo, as whole-text undo copies would be too costly.
    @Test func largeFilesResetUndo() {
        #expect(ReloadPlan.decide(sameText: false, isLarge: true, topUndoIsReload: false, canRedo: false) == .resetUndo)
        #expect(ReloadPlan.decide(sameText: false, isLarge: true, topUndoIsReload: true, canRedo: false) == .resetUndo)
    }

    /// A reload right after an unedited reload replaces that step (only the text before the first
    /// reload is kept); after an edit, or with redo steps pending, it is a new step.
    @Test func consecutiveReloadsShareOneStep() {
        #expect(ReloadPlan.decide(sameText: false, isLarge: false, topUndoIsReload: false, canRedo: false) == .undoable)
        #expect(ReloadPlan.decide(sameText: false, isLarge: false, topUndoIsReload: true, canRedo: false) == .replaceLastReload)
        #expect(ReloadPlan.decide(sameText: false, isLarge: false, topUndoIsReload: true, canRedo: true) == .undoable)
    }

    /// Text comparison is literal (UTF-16 units), not canonical: a file rewritten from composed to
    /// decomposed "é" is a change.
    @Test func sameTextIsLiteral() {
        #expect(ReloadPlan.sameText(NSString(string: "abc\n"), "abc\n"))
        #expect(!ReloadPlan.sameText(NSString(string: "caf\u{E9}"), "cafe\u{301}"))
        #expect(!ReloadPlan.sameText(NSString(string: "abc"), "abd"))
    }
}
