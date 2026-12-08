import Testing
import Foundation
@testable import TexyCore

/// Records buffer deletes instead of touching disk.
private final class SpyBuffers: BufferWriting, @unchecked Sendable {
    var deleted: [UUID] = []
    func writeBuffer(id: UUID, text: String) throws {}
    func deleteBuffer(id: UUID) { deleted.append(id) }
}

private func entry(file: String? = "/tmp/a.txt", dirty: Bool = true, hasText: Bool = true, loaded: Bool = true,
                   launchPage: Bool = false, id: UUID = UUID()) -> SessionEntry {
    let state = TabState(id: id, fileURL: file.map { URL(fileURLWithPath: $0) }, untitledName: "Untitled",
                         isDirty: dirty, hasText: hasText, encoding: .utf8, hasBOM: false, lineEnding: .lf,
                         selection: NSRange(location: 0, length: 0), scrollY: 0,
                         diskStamp: file == nil ? nil : FileStamp(modDate: Date(timeIntervalSince1970: 1), size: 1))
    return SessionEntry(state: state, isLoaded: loaded, isLaunchPage: launchPage)
}

struct SessionLedgerTests {
    // Review finding #1: "Don't Save" on A, then Cancel on B must leave A exactly as it was.
    @Test func dontSaveThenCancelChangesNothing() {
        let a = entry(file: "/tmp/a.txt"), b = entry(file: nil)
        var ledger = SessionLedger()
        ledger.unbacked = [a.id, b.id]   // both writes failed: both at risk
        let buffers = SpyBuffers()
        #expect(ledger.unsafe([a, b], sessionSaved: true) == [a.id, b.id])

        var review = QuitReview()
        review.record(.dontSave, for: a.id)
        review.record(.cancel, for: b.id)   // Cancel, or a failed save, on B
        #expect(review.isCancelled)
        let finished1 = ledger.finish(review, buffers: buffers)
        #expect(!finished1)   // quitting stops

        #expect(buffers.deleted.isEmpty)   // A's buffer is still on disk
        #expect(ledger.atRisk([a, b]) == [a.id, b.id])
        #expect(ledger.unsafe([a, b], sessionSaved: true) == [a.id, b.id])   // the next ⌘Q asks about A again
        let recordA = ledger.records([a, b]).first { $0.id == a.id }
        #expect(recordA?.isDirty == true)   // still restored from its buffer
    }

    @Test func dontSaveOnEveryTabCommitsAndDeletes() {
        let a = entry(file: "/tmp/a.txt"), b = entry(file: nil), c = entry()
        var ledger = SessionLedger()
        ledger.unbacked = [a.id, b.id, c.id]
        let buffers = SpyBuffers()
        var review = QuitReview()
        review.record(.dontSave, for: a.id)
        review.record(.saved, for: c.id)    // saved: its buffer went when it became clean
        review.record(.dontSave, for: b.id)
        #expect(!review.isCancelled)
        let finished2 = ledger.finish(review, buffers: buffers)
        #expect(finished2)   // quitting goes ahead

        #expect(buffers.deleted == [a.id, b.id])
        #expect(ledger.atRisk([a, b]).isEmpty)
        #expect(ledger.records([a, b]).map(\.id) == [a.id])
    }

    @Test func choicesAfterACancelAreIgnored() {
        let a = entry()
        var ledger = SessionLedger()
        let buffers = SpyBuffers()
        var review = QuitReview()
        review.record(.cancel, for: UUID())
        review.record(.dontSave, for: a.id)
        let finished3 = ledger.finish(review, buffers: buffers)
        #expect(!finished3)
        #expect(buffers.deleted.isEmpty)
        #expect(ledger.atRisk([a]) == [a.id])
    }

    // Fix round 2: the quit review asks about exactly the tabs `atRisk` counts.
    @Test func reviewAsksAboutAnUnbackedCleanUntitledTabWithText() {
        let untitled = entry(file: nil, dirty: false, hasText: true)
        let cleanFile = entry(dirty: false), unloaded = entry(dirty: false, hasText: false, loaded: false)
        var ledger = SessionLedger()
        ledger.unbacked = [untitled.id]
        #expect(ledger.needsReview(untitled))   // not dirty, but its text exists only in Texy
        #expect(!ledger.needsReview(cleanFile))
        #expect(!ledger.needsReview(unloaded))
        let all = [untitled, cleanFile, unloaded]
        #expect(ledger.unsafe(all, sessionSaved: true) == [untitled.id])
        #expect(all.filter(ledger.needsReview).map(\.id) == ledger.atRisk(all))
        // Saved under a file name: clean, nothing left to ask.
        var saved = untitled
        saved.state.fileURL = URL(fileURLWithPath: "/tmp/u.txt")
        #expect(!ledger.needsReview(saved))
    }

    @Test func committedReviewDiscardsAndDeletesBuffers() {
        let a = entry(file: "/tmp/a.txt"), u = entry(file: nil)
        var ledger = SessionLedger()
        ledger.unbacked = [a.id, u.id]
        ledger.keepBuffers = [u.id]   // an unreadable buffer from the restore: never deleted
        let buffers = SpyBuffers()
        var review = QuitReview()
        review.record(.dontSave, for: a.id)
        review.record(.dontSave, for: u.id)
        let finished4 = ledger.finish(review, buffers: buffers)
        #expect(finished4)

        #expect(buffers.deleted == [a.id])
        #expect(ledger.unsafe([a, u], sessionSaved: true).isEmpty)
        #expect(ledger.unsafe([a, u], sessionSaved: false).isEmpty)
        let records = ledger.records([a, u])
        #expect(records.map(\.id) == [a.id])   // the untitled one is gone, the file one reopens from disk
        #expect(records.first?.isDirty == false)
    }

    @Test func anEditAfterDontSaveMakesTheTabCountAgain() {
        let a = entry()
        var ledger = SessionLedger()
        var review = QuitReview()
        review.record(.dontSave, for: a.id)
        let finished5 = ledger.finish(review, buffers: SpyBuffers())
        #expect(finished5)
        #expect(ledger.atRisk([a]).isEmpty)
        ledger.edited(a.id)
        #expect(ledger.atRisk([a]) == [a.id])
        #expect(ledger.records([a]).first?.isDirty == true)
    }

    @Test func atRiskFollowsFailedAutosaves() {
        let failed = entry(), backed = entry(), clean = entry(dirty: false), emptyUntitled = entry(file: nil, dirty: false, hasText: false)
        let untitledText = entry(file: nil, dirty: false, hasText: true)
        var ledger = SessionLedger()
        ledger.unbacked = [failed.id, untitledText.id]
        let all = [failed, backed, clean, emptyUntitled, untitledText]
        #expect(ledger.atRisk(all) == [failed.id, backed.id, untitledText.id])
        // session.json written: only the tabs whose buffer write failed need asking about.
        #expect(ledger.unsafe(all, sessionSaved: true) == [failed.id, untitledText.id])
        // session.json not written: no buffer can be found again, so every tab with unsaved text.
        #expect(ledger.unsafe(all, sessionSaved: false) == [failed.id, backed.id, untitledText.id])
        // A later successful write clears it.
        ledger.unbacked.remove(failed.id)
        #expect(ledger.unsafe(all, sessionSaved: true) == [untitledText.id])
    }

    @Test func unloadedPlaceholderIsWrittenAsItsRecordNeverOverItsBuffer() {
        // Restored but not loaded yet: its storage is empty and it isn't loaded.
        let p = entry(file: nil, dirty: true, hasText: false, loaded: false)
        let record = TabRecord(id: p.id, filePath: nil, untitledName: "Untitled 3", isDirty: true, encoding: "utf-8",
                               hasBOM: false, lineEnding: .crlf, selectionLocation: 7, selectionLength: 2,
                               scrollY: 300, diskStamp: nil)
        var ledger = SessionLedger()
        ledger.pending[p.id] = record
        #expect(ledger.records([p]) == [record])
        #expect(!ledger.needsBackup(p))   // its empty storage is never written over the buffer
        #expect(ledger.atRisk([p]) == [p.id])   // its buffer on disk is its only copy
        // Loaded: backed up as usual.
        ledger.pending[p.id] = nil
        let loaded = entry(file: nil, dirty: true, loaded: true, id: p.id)
        #expect(ledger.needsBackup(loaded))
    }

    @Test func pendingCleanRecordIsNotAtRisk() {
        let p = entry(dirty: false, hasText: false, loaded: false)
        var ledger = SessionLedger()
        ledger.pending[p.id] = TabRecord(id: p.id, filePath: "/tmp/a.txt", untitledName: nil, isDirty: false,
                                         encoding: "utf-8", hasBOM: false, lineEnding: .lf, selectionLocation: 0,
                                         selectionLength: 0, scrollY: 0, diskStamp: nil)
        #expect(ledger.atRisk([p]).isEmpty)
    }

    @Test func emptyLaunchPageIsNotWritten() {
        let page = entry(file: nil, dirty: false, hasText: false, launchPage: true)
        let typed = entry(file: nil, dirty: true, hasText: true, launchPage: true)
        let ledger = SessionLedger()
        #expect(ledger.records([page]).isEmpty)
        #expect(ledger.records([typed]).map(\.id) == [typed.id])
    }

    @Test func bufferOfAKeptIdIsNeverDeleted() {
        let a = entry()
        var ledger = SessionLedger()
        ledger.keepBuffers = [a.id]
        ledger.unbacked = [a.id]
        let buffers = SpyBuffers()
        ledger.bufferNoLongerNeeded(a.id, buffers: buffers)
        #expect(buffers.deleted.isEmpty)
        #expect(!ledger.unbacked.contains(a.id))
        ledger.keepBuffers = []
        ledger.bufferNoLongerNeeded(a.id, buffers: buffers)
        #expect(buffers.deleted == [a.id])
    }

    @Test func pruneKeepsOpenTabsAndKeptBuffers() {
        let open = UUID(), kept = UUID()
        var ledger = SessionLedger()
        ledger.keepBuffers = [kept]
        #expect(ledger.pruneKeeping(openTabs: [open]) == [open, kept])
    }
}

// Review finding #2: with "reopen session" off, unsaved text is still restored.
struct RestoreScopeTests {
    private func record(_ file: String?, dirty: Bool, id: UUID = UUID()) -> TabRecord {
        TabRecord(id: id, filePath: file, untitledName: file == nil ? "Untitled" : nil, isDirty: dirty,
                  encoding: "utf-8", hasBOM: false, lineEnding: .lf, selectionLocation: 0, selectionLength: 0,
                  scrollY: 0, diskStamp: nil)
    }

    @Test func reopenOnRestoresEverythingOnce() {
        let a = record("/tmp/a.txt", dirty: false), b = record(nil, dirty: true)
        let snap = SessionSnapshot(tabs: [a, b, a], activeTabID: a.id, windowFrame: "{{0, 0}, {10, 10}}")
        let scope = RestoreScope.decide(snap, reopen: true, rememberFrame: true)
        #expect(scope.records == [a, b])
        #expect(scope.activeID == a.id)
        #expect(scope.restoresFrame)
        #expect(scope.message == nil)
    }

    @Test func frameFollowsRememberSettingNotReopen() {
        let tab = record("/tmp/a.txt", dirty: true)
        let snap = SessionSnapshot(tabs: [tab], activeTabID: tab.id, windowFrame: "{{0, 0}, {10, 10}}")
        for reopen in [true, false] {
            for remember in [true, false] {
                let scope = RestoreScope.decide(snap, reopen: reopen, rememberFrame: remember)
                #expect(scope.restoresFrame == remember)
                #expect(scope.records == [tab])   // unsaved text is restored either way
            }
        }
    }

    @Test func reopenOffSkipsOnlyCleanFileTabs() {
        let clean = record("/tmp/a.txt", dirty: false), dirtyFile = record("/tmp/b.txt", dirty: true)
        let untitled = record(nil, dirty: true), emptyUntitled = record(nil, dirty: false)
        let snap = SessionSnapshot(tabs: [clean, dirtyFile, untitled, emptyUntitled], activeTabID: clean.id,
                                   windowFrame: nil)
        let scope = RestoreScope.decide(snap, reopen: false, rememberFrame: false)
        #expect(scope.records == [dirtyFile, untitled])
        #expect(scope.activeID == nil)   // the active tab wasn't restored
        #expect(!scope.restoresFrame)
        #expect(scope.message == "Restored 2 unsaved tabs")
    }

    @Test func reopenOffKeepsActiveIfRestoredAndCountsOne() {
        let dirty = record("/tmp/b.txt", dirty: true)
        let scope = RestoreScope.decide(SessionSnapshot(tabs: [dirty], activeTabID: dirty.id, windowFrame: nil),
                                        reopen: false, rememberFrame: true)
        #expect(scope.activeID == dirty.id)
        #expect(scope.message == "Restored 1 unsaved tab")
    }

    @Test func reopenOffWithNothingUnsavedRestoresNothingQuietly() {
        let clean = record("/tmp/a.txt", dirty: false)
        let scope = RestoreScope.decide(SessionSnapshot(tabs: [clean], activeTabID: clean.id, windowFrame: nil),
                                        reopen: false, rememberFrame: true)
        #expect(scope.records.isEmpty)
        #expect(scope.message == nil)
    }
}

// Review finding #4.
struct SessionSaveTimingTests {
    @Test func trailingDebounceOfOneSecond() {
        #expect(SessionSaveTiming.delay(now: 100, firstRequest: 100) == 1)
        #expect(SessionSaveTiming.delay(now: 101.5, firstRequest: 101) == 1)
    }

    @Test func neverMoreThanThreeSecondsAfterTheFirstRequest() {
        // Re-armed every half second (a restore pass installing tabs): it still fires by first + 3 s.
        #expect(SessionSaveTiming.delay(now: 102.5, firstRequest: 100) == 0.5)
        #expect(SessionSaveTiming.delay(now: 103, firstRequest: 100) == 0)
        #expect(SessionSaveTiming.delay(now: 104, firstRequest: 100) == 0)
        #expect(SessionSaveTiming.maxWait <= 3)
    }
}

struct SessionPruneAgeTests {
    private let session = Date(timeIntervalSince1970: 1_000)

    @Test func onlyBuffersNoNewerThanTheLaunchSessionMayBePruned() {
        #expect(SessionPrune.mayPrune(bufferModified: Date(timeIntervalSince1970: 999), sessionModifiedAtLaunch: session))
        // Same timestamp (1 s granularity on HFS+, FAT, SMB): it may be newer, so it stays.
        #expect(!SessionPrune.mayPrune(bufferModified: session, sessionModifiedAtLaunch: session))
        // Written after that session: a tab the session didn't list yet when Texy crashed.
        #expect(!SessionPrune.mayPrune(bufferModified: Date(timeIntervalSince1970: 1_001), sessionModifiedAtLaunch: session))
        #expect(!SessionPrune.mayPrune(bufferModified: nil, sessionModifiedAtLaunch: session))
    }

    @Test func storePruneSparesBuffersNewerThanTheLaunchSession() throws {
        let root = try TempDir.make()
        let store = SessionStore(root: root)
        try store.saveSession(SessionSnapshot(tabs: [], activeTabID: nil, windowFrame: nil))
        let old = UUID(), orphan = UUID()
        try store.writeBuffer(id: old, text: "old")
        try store.writeBuffer(id: orphan, text: "crash survivor")
        let dir = root.appending(path: "buffers")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 500)],
                                              ofItemAtPath: dir.appending(path: "\(old.uuidString).txt").path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000)],
                                              ofItemAtPath: dir.appending(path: "\(orphan.uuidString).txt").path)
        store.pruneBuffers(keeping: [], sessionModifiedAtLaunch: session)
        #expect(store.readBuffer(id: old) == nil)
        #expect(store.readBuffer(id: orphan) == "crash survivor")
    }

    @Test func sessionModificationDateIsReadable() throws {
        let root = try TempDir.make()
        let store = SessionStore(root: root)
        #expect(store.sessionModificationDate() == nil)
        try store.saveSession(SessionSnapshot(tabs: [], activeTabID: nil, windowFrame: nil))
        let date = try #require(store.sessionModificationDate())
        #expect(abs(date.timeIntervalSinceNow) < 60)
    }
}

// Controller ruling: buffers a crash left out of the session are reopened, not pruned.
struct SessionOrphanTests {
    private let session = Date(timeIntervalSince1970: 1_000)

    @Test func orphanIsUnlistedAndNewerThanTheLaunchSession() {
        let listed = UUID(), old = UUID(), newer = UUID(), newest = UUID(), unknown = UUID()
        let buffers: [(id: UUID, modified: Date?)] = [
            (newest, Date(timeIntervalSince1970: 3_000)),
            (listed, Date(timeIntervalSince1970: 5_000)),   // the session restores it
            (old, Date(timeIntervalSince1970: 900)),        // a leftover: the prune's business
            (unknown, nil),
            (newer, Date(timeIntervalSince1970: 2_000)),
        ]
        let orphans = SessionPrune.orphans(buffers: buffers, listed: [listed], sessionModifiedAtLaunch: session)
        #expect(orphans == [newer, newest])   // oldest first: the order they were written
    }

    @Test func aBufferWithTheSessionsTimestampIsRecoveredNeverPruned() {
        let tie = UUID()
        #expect(SessionPrune.orphans(buffers: [(tie, session)], listed: [], sessionModifiedAtLaunch: session) == [tie])
        #expect(!SessionPrune.mayPrune(bufferModified: session, sessionModifiedAtLaunch: session))
    }

    @Test func storePruneKeepsABufferWithTheSessionsTimestamp() throws {
        let root = try TempDir.make()
        let store = SessionStore(root: root)
        let tie = UUID()
        try store.writeBuffer(id: tie, text: "same second")
        try FileManager.default.setAttributes([.modificationDate: session],
                                              ofItemAtPath: root.appending(path: "buffers/\(tie.uuidString).txt").path)
        store.pruneBuffers(keeping: [], sessionModifiedAtLaunch: session)
        #expect(store.readBuffer(id: tie) == "same second")
    }

    @Test func noOrphansWithoutAnyBuffers() {
        #expect(SessionPrune.orphans(buffers: [], listed: [], sessionModifiedAtLaunch: session).isEmpty)
    }

    @Test func recoveredRecordIsADirtyUntitledTabRestoredFromItsBuffer() {
        let id = UUID()
        let r = SessionPrune.recoveredRecord(id: id, name: "Recovered 2")
        #expect(r.id == id)
        #expect(r.filePath == nil)
        #expect(r.untitledName == "Recovered 2")
        #expect(r.isDirty)
        #expect(RestorePlan.needsBuffer(r))
        #expect(RestorePlan.decide(record: r, bufferAvailable: true, currentStamp: nil) == .buffer(banner: nil))
    }

    @Test func recoveredTabsAreNumbered() {
        #expect(UntitledName.next(existing: [], base: "Recovered") == "Recovered")
        #expect(UntitledName.next(existing: ["Recovered", "Untitled 2"], base: "Recovered") == "Recovered 2")
        #expect(UntitledName.next(existing: ["Recovered"]) == "Untitled")
    }

    @Test func recoveredMessage() {
        #expect(SessionMessages.recovered(0) == nil)
        #expect(SessionMessages.recovered(1) == "Recovered 1 unsaved tab from an interrupted session")
        #expect(SessionMessages.recovered(3) == "Recovered 3 unsaved tabs from an interrupted session")
    }

    @Test func storeListsBufferDates() throws {
        let root = try TempDir.make()
        let store = SessionStore(root: root)
        #expect(store.bufferDates().isEmpty)
        let id = UUID()
        try store.writeBuffer(id: id, text: "x")
        try Data("y".utf8).write(to: root.appending(path: "buffers/notes.txt"))   // not a buffer
        let path = root.appending(path: "buffers/\(id.uuidString).txt").path
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 2_000)], ofItemAtPath: path)
        let dates = store.bufferDates()
        #expect(dates.count == 1)
        #expect(dates.first?.id == id)
        #expect(dates.first?.modified == Date(timeIntervalSince1970: 2_000))
    }
}
