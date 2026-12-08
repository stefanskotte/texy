import Testing
import Foundation
@testable import TexyCore

struct SessionMappingTests {
    private let stamp = FileStamp(modDate: Date(timeIntervalSince1970: 1_700_000_000), size: 42)

    private func state(file: String? = "/tmp/notes.txt", dirty: Bool = false, hasText: Bool = true) -> TabState {
        TabState(id: UUID(), fileURL: file.map { URL(fileURLWithPath: $0) }, untitledName: "Untitled 2",
                 isDirty: dirty, hasText: hasText, encoding: .windowsCP1251, hasBOM: false, lineEnding: .crlf,
                 selection: NSRange(location: 5, length: 3), scrollY: 120.5, diskStamp: file == nil ? nil : stamp)
    }

    @Test func cleanFileTabIsURLStampSelectionAndScrollOnly() {
        let s = state()
        let r = SessionMapping.record(s)
        #expect(r.id == s.id)
        #expect(r.filePath == "/tmp/notes.txt")
        #expect(r.untitledName == nil)
        #expect(!r.isDirty)
        #expect(!SessionMapping.needsBuffer(s))
        #expect(r.diskStamp == stamp)
        #expect(r.selectionLocation == 5 && r.selectionLength == 3)
        #expect(r.scrollY == 120.5)
        #expect(r.encoding == "windows-1251")
        #expect(r.lineEnding == .crlf)
    }

    @Test func dirtyFileTabNeedsBufferAndKeepsURLAndStamp() {
        let s = state(dirty: true)
        let r = SessionMapping.record(s)
        #expect(SessionMapping.needsBuffer(s))
        #expect(r.isDirty)
        #expect(r.filePath == "/tmp/notes.txt")
        #expect(r.diskStamp == stamp)
    }

    @Test func untitledTabPersistsThroughItsBufferOnly() {
        let s = state(file: nil, dirty: true)
        let r = SessionMapping.record(s)
        #expect(SessionMapping.needsBuffer(s))
        #expect(r.isDirty)
        #expect(r.filePath == nil)
        #expect(r.untitledName == "Untitled 2")
        #expect(r.diskStamp == nil)
    }

    @Test func untitledTabWithTextNeedsBufferEvenIfClean() {
        // Never saved: its text exists nowhere else.
        #expect(SessionMapping.needsBuffer(state(file: nil, dirty: false, hasText: true)))
        #expect(!SessionMapping.needsBuffer(state(file: nil, dirty: false, hasText: false)))
    }

    @Test func recordRoundTripsToRestoreValues() {
        let r = SessionMapping.record(state(dirty: true))
        #expect(SessionMapping.encoding(of: r) == .windowsCP1251)
        #expect(SessionMapping.fileURL(of: r) == URL(fileURLWithPath: "/tmp/notes.txt"))
        #expect(SessionMapping.title(of: r) == "notes.txt")
        #expect(SessionMapping.selection(of: r) == NSRange(location: 5, length: 3))
        let u = SessionMapping.record(state(file: nil, dirty: true))
        #expect(SessionMapping.title(of: u) == "Untitled 2")
        #expect(SessionMapping.fileURL(of: u) == nil)
    }

    @Test func unknownEncodingNameFallsBackToUTF8() {
        var r = SessionMapping.record(state())
        r.encoding = "no-such-charset"
        #expect(SessionMapping.encoding(of: r) == .utf8)
        r.untitledName = nil
        r.filePath = nil
        #expect(SessionMapping.title(of: r) == UntitledName.base)
    }

    @Test func negativeSelectionIsNotTrusted() {
        var r = SessionMapping.record(state())
        r.selectionLocation = -4
        r.selectionLength = -1
        #expect(SessionMapping.selection(of: r) == NSRange(location: 0, length: 0))
    }
}

struct RestorePlanTests {
    private let a = FileStamp(modDate: Date(timeIntervalSince1970: 100), size: 10)
    private let b = FileStamp(modDate: Date(timeIntervalSince1970: 200), size: 11)

    private func record(file: String? = "/tmp/a.txt", dirty: Bool) -> TabRecord {
        TabRecord(id: UUID(), filePath: file, untitledName: file == nil ? "Untitled" : nil, isDirty: dirty,
                  encoding: "utf-8", hasBOM: false, lineEnding: .lf, selectionLocation: 0, selectionLength: 0,
                  scrollY: 0, diskStamp: file == nil ? nil : a)
    }

    @Test func cleanFileUnchangedLoadsWithItsRecordedEncoding() {
        #expect(RestorePlan.decide(record: record(dirty: false), bufferAvailable: false, currentStamp: a)
                == .loadFile(useRecordedEncoding: true, message: nil))
    }

    @Test func cleanFileChangedReloadsFromDiskWithDetection() {
        #expect(RestorePlan.decide(record: record(dirty: false), bufferAvailable: false, currentStamp: b)
                == .loadFile(useRecordedEncoding: false, message: nil))
    }

    @Test func cleanFileGoneIsDroppedWithAMessage() {
        guard case let .drop(message) = RestorePlan.decide(record: record(dirty: false), bufferAvailable: false,
                                                           currentStamp: nil) else {
            Issue.record("expected .drop"); return
        }
        #expect(message.contains("a.txt"))
    }

    @Test func dirtyFileUnchangedRestoresBufferWithoutBanner() {
        #expect(RestorePlan.decide(record: record(dirty: true), bufferAvailable: true, currentStamp: a)
                == .buffer(banner: nil))
    }

    @Test func dirtyFileChangedKeepsBufferWithChangedBanner() {
        #expect(RestorePlan.decide(record: record(dirty: true), bufferAvailable: true, currentStamp: b)
                == .buffer(banner: .changed))
    }

    @Test func dirtyFileGoneKeepsBufferWithDeletedBanner() {
        #expect(RestorePlan.decide(record: record(dirty: true), bufferAvailable: true, currentStamp: nil)
                == .buffer(banner: .missing))
    }

    @Test func dirtyFileWithoutBufferFallsBackToDiskWithAMessage() {
        guard case let .loadFile(useRecorded, message?) = RestorePlan.decide(
            record: record(dirty: true), bufferAvailable: false, currentStamp: b) else {
            Issue.record("expected .loadFile with a message"); return
        }
        #expect(!useRecorded)
        #expect(message.contains("a.txt"))
        // Unchanged on disk: decode as it was.
        guard case .loadFile(true, _?) = RestorePlan.decide(record: record(dirty: true), bufferAvailable: false,
                                                           currentStamp: a) else {
            Issue.record("expected recorded encoding"); return
        }
    }

    @Test func dirtyFileWithoutBufferOrFileIsDroppedWithAMessage() {
        guard case let .drop(message) = RestorePlan.decide(record: record(dirty: true), bufferAvailable: false,
                                                           currentStamp: nil) else {
            Issue.record("expected .drop"); return
        }
        #expect(message.contains("a.txt"))
    }

    @Test func untitledTabs() {
        #expect(RestorePlan.decide(record: record(file: nil, dirty: true), bufferAvailable: true, currentStamp: nil)
                == .buffer(banner: nil))
        #expect(RestorePlan.decide(record: record(file: nil, dirty: false), bufferAvailable: false, currentStamp: nil)
                == .empty)
        // A clean untitled tab with a leftover buffer is still just an empty tab.
        #expect(RestorePlan.decide(record: record(file: nil, dirty: false), bufferAvailable: true, currentStamp: nil)
                == .empty)
        guard case let .drop(message) = RestorePlan.decide(record: record(file: nil, dirty: true),
                                                           bufferAvailable: false, currentStamp: nil) else {
            Issue.record("expected .drop"); return
        }
        #expect(message.contains("Untitled"))
    }

    @Test func bufferIsReadOnlyWhenTheRecordSaysDirty() {
        #expect(RestorePlan.needsBuffer(record(dirty: true)))
        #expect(!RestorePlan.needsBuffer(record(dirty: false)))
        #expect(!RestorePlan.needsBuffer(record(file: nil, dirty: false)))
    }
}

struct SessionLaunchTests {
    @Test func loadOrderStartsWithThePreviouslyActiveTab() {
        let ids = (0..<4).map { _ in UUID() }
        #expect(RestoreOrder.order(ids: ids, activeID: ids[2]) == [ids[2], ids[0], ids[1], ids[3]])
        #expect(RestoreOrder.order(ids: ids, activeID: nil) == ids)
        #expect(RestoreOrder.order(ids: ids, activeID: UUID()) == ids)
        #expect(RestoreOrder.order(ids: [], activeID: nil) == [])
    }

    @Test func pruneOnlyAfterACleanLoad() {
        let snap = SessionSnapshot(tabs: [], activeTabID: nil, windowFrame: nil)
        #expect(SessionPrune.allowed(after: .loaded(snap)))
        #expect(!SessionPrune.allowed(after: .none))   // a crash before the first session save may have left text
        #expect(!SessionPrune.allowed(after: .unreadable))
        #expect(!SessionPrune.allowed(after: .corrupt(renamedTo: nil)))
        #expect(!SessionPrune.allowed(after: .corrupt(renamedTo: URL(fileURLWithPath: "/tmp/x.json"))))
    }

    @Test func orphanBuffersAreSetAsideUnlessTheSessionLoaded() {
        let snap = SessionSnapshot(tabs: [], activeTabID: nil, windowFrame: nil)
        // A later clean launch would prune them: move them out of buffers/ first.
        #expect(SessionPrune.setAsideBuffers(after: .none, bufferFilesExist: true))
        #expect(SessionPrune.setAsideBuffers(after: .unreadable, bufferFilesExist: true))
        #expect(SessionPrune.setAsideBuffers(after: .corrupt(renamedTo: nil), bufferFilesExist: true))
        #expect(!SessionPrune.setAsideBuffers(after: .loaded(snap), bufferFilesExist: true))
        #expect(!SessionPrune.setAsideBuffers(after: .none, bufferFilesExist: false))
    }

    @Test func untouchedActiveLaunchPageGivesWayToTheRestoredTab() {
        #expect(LaunchPage.decide(pageOpen: true, pageTouched: false, pageActive: true) == .switchToRestored)
    }

    @Test func touchedLaunchPageStays() {
        #expect(LaunchPage.decide(pageOpen: true, pageTouched: true, pageActive: true) == .keep)
        #expect(LaunchPage.decide(pageOpen: true, pageTouched: true, pageActive: false) == .keep)
    }

    @Test func untouchedLaunchPageInTheBackgroundIsClosedWithoutSwitching() {
        // The user went to another tab: don't move them, just drop the unused page.
        #expect(LaunchPage.decide(pageOpen: true, pageTouched: false, pageActive: false) == .closePage)
    }

    @Test func closedLaunchPageNeedsNothing() {
        #expect(LaunchPage.decide(pageOpen: false, pageTouched: false, pageActive: false) == .nothing)
        #expect(LaunchPage.decide(pageOpen: false, pageTouched: true, pageActive: false) == .nothing)
    }

    @Test func emptyCleanLaunchPageIsNeverPersisted() {
        #expect(!LaunchPage.isPersisted(isLaunchPage: true, hasText: false, isDirty: false))
        #expect(LaunchPage.isPersisted(isLaunchPage: true, hasText: true, isDirty: true))
        #expect(LaunchPage.isPersisted(isLaunchPage: true, hasText: false, isDirty: true))
        #expect(LaunchPage.isPersisted(isLaunchPage: false, hasText: false, isDirty: false))
    }
}

struct SessionMessageTests {
    @Test func loadFailuresAreExplained() {
        #expect(SessionMessages.loadProblem(.none, setAsideTo: nil) == nil)
        #expect(SessionMessages.loadProblem(.loaded(SessionSnapshot(tabs: [], activeTabID: nil, windowFrame: nil)),
                                            setAsideTo: nil) == nil)
        #expect(SessionMessages.loadProblem(.unreadable, setAsideTo: nil)?.contains("“buffers”") == true)
        let unreadable = SessionMessages.loadProblem(.unreadable, setAsideTo: nil)
        #expect(unreadable?.contains("couldn’t be read") == true)
        let renamed = URL(fileURLWithPath: "/x/session.corrupt-20261208-101010.json")
        let corrupt = SessionMessages.loadProblem(.corrupt(renamedTo: renamed), setAsideTo: nil)
        #expect(corrupt?.contains("session.corrupt-20261208-101010.json") == true)
        #expect(corrupt?.contains("every launch") == false)
        // Couldn't be moved aside: it comes back each launch, so say so.
        let stuck = SessionMessages.loadProblem(.corrupt(renamedTo: nil), setAsideTo: nil)
        #expect(stuck?.contains("every launch") == true)
    }

    @Test func unreadableSetAsideNamesTheCopy() {
        let aside = URL(fileURLWithPath: "/x/session.unreadable-1.json")
        #expect(SessionMessages.loadProblem(.unreadable, setAsideTo: aside)?.contains("session.unreadable-1.json") == true)
    }

    @Test func recoveredBuffersNameTheirFolder() {
        let folder = URL(fileURLWithPath: "/x/buffers.recovered-20261208-101010")
        let corrupt = SessionMessages.loadProblem(.corrupt(renamedTo: nil), setAsideTo: nil, buffersKeptIn: folder)
        #expect(corrupt?.contains("buffers.recovered-20261208-101010") == true)
        #expect(corrupt?.contains("“buffers” folder") == false)
        // No session, but text was left behind (a crash before the first session save).
        #expect(SessionMessages.loadProblem(.none, setAsideTo: nil, buffersKeptIn: folder)?
            .contains("buffers.recovered-20261208-101010") == true)
    }

    @Test func backupFailureNamesTheTab() {
        struct Boom: LocalizedError { var errorDescription: String? { "disk full" } }
        #expect(SessionMessages.backupFailed(title: "notes.txt", error: Boom())
                == "Couldn’t back up “notes.txt”: disk full")
    }

    @Test func severalRestoreMessagesAreSummarized() {
        #expect(SessionMessages.summary([]) == nil)
        #expect(SessionMessages.summary(["one"]) == "one")
        #expect(SessionMessages.summary(["one", "two", "three"]) == "one (+2 more)")
    }
}

struct SessionStoreSetAsideTests {
    @Test func unreadableSessionCanBeSetAside() throws {
        let root = try TempDir.make()
        let url = root.appending(path: "session.json")
        try Data("{}".utf8).write(to: url)
        let store = SessionStore(root: root)
        let aside = store.setAsideSession(prefix: "unreadable")
        #expect(aside?.lastPathComponent.hasPrefix("session.unreadable-") == true)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(store.setAsideSession(prefix: "unreadable") == nil)   // nothing left to move
    }

    @Test func buffersCanBeSetAsideWhole() throws {
        let root = try TempDir.make()
        let store = SessionStore(root: root)
        #expect(!store.hasBufferFiles())
        #expect(store.setAsideBuffers() == nil)
        let id = UUID()
        try store.writeBuffer(id: id, text: "keep me")
        #expect(store.hasBufferFiles())
        let aside = try #require(store.setAsideBuffers())
        #expect(aside.lastPathComponent.hasPrefix("buffers.recovered-"))
        #expect(try String(contentsOf: aside.appending(path: "\(id.uuidString).txt"), encoding: .utf8) == "keep me")
        #expect(!store.hasBufferFiles())
        store.pruneBuffers(keeping: [], sessionModifiedAtLaunch: .distantFuture)   // never reaches the set-aside folder
        #expect(FileManager.default.fileExists(atPath: aside.appending(path: "\(id.uuidString).txt").path))
    }
}

struct RestoreMarkerTests {
    @Test func switchesWhenNothingWasInterrupted() {
        #expect(RestoreMarker.decide(reopen: true, hasRestoredTabs: true, markerPresent: false) == .switchToRestored)
    }

    /// The last launch never finished showing a restored tab: the page stays in front, with a message.
    @Test func interruptedRestoreKeepsTheLaunchPage() {
        #expect(RestoreMarker.decide(reopen: true, hasRestoredTabs: true, markerPresent: true)
            == .stayOnLaunchPage(message: RestoreMarker.interruptedMessage))
        #expect(RestoreMarker.interruptedMessage
            == "Texy didn’t finish restoring last time; your tabs are listed but not opened.")
    }

    /// "Reopen" off or nothing restored: the page stays anyway, and a stale marker needs no message.
    @Test func noSwitchWithoutReopenOrTabs() {
        #expect(RestoreMarker.decide(reopen: false, hasRestoredTabs: true, markerPresent: false) == .stayOnLaunchPage(message: nil))
        #expect(RestoreMarker.decide(reopen: false, hasRestoredTabs: true, markerPresent: true) == .stayOnLaunchPage(message: nil))
        #expect(RestoreMarker.decide(reopen: true, hasRestoredTabs: false, markerPresent: true) == .stayOnLaunchPage(message: nil))
    }

    @Test func clearedAFewSecondsAfterTheSwitch() {
        #expect(RestoreMarker.clearDelay >= 1 && RestoreMarker.clearDelay <= 5)
    }
}
