import Testing
import Foundation
@testable import TexyCore

struct SessionStoreTests {
    private func tab(_ id: UUID = UUID(), path: String? = "/tmp/a.txt") -> TabRecord {
        TabRecord(id: id, filePath: path, untitledName: path == nil ? "Untitled 1" : nil,
                  isDirty: true, encoding: "UTF-8", hasBOM: false, lineEnding: .lf,
                  selectionLocation: 3, selectionLength: 2, scrollY: 12.5,
                  diskStamp: FileStamp(modDate: Date(timeIntervalSince1970: 1_700_000_000), size: 42))
    }

    @Test func snapshotRoundTrip() throws {
        let store = SessionStore(root: try TempDir.make().appending(path: "sub"))
        let a = tab(), b = tab(path: nil)
        let snap = SessionSnapshot(tabs: [a, b], activeTabID: b.id, windowFrame: "{{0, 0}, {800, 600}}")
        try store.saveSession(snap)
        #expect(store.loadSession() == .loaded(snap))
        #expect(snap.version == 1)
    }

    @Test func missingSessionIsNil() throws {
        let store = SessionStore(root: try TempDir.make())
        #expect(store.loadSession() == .none)
    }

    @Test func unreadableSessionIsNotMissing() throws {
        let root = try TempDir.make()
        let url = root.appending(path: "session.json")
        try Data("{}".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        let r = SessionStore(root: root).loadSession()
        #expect(r == .unreadable)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func corruptSessionIsSetAside() throws {
        let root = try TempDir.make()
        try Data("{".utf8).write(to: root.appending(path: "session.json"))
        let store = SessionStore(root: root)
        guard case .corrupt(let renamed) = store.loadSession() else {
            Issue.record("expected .corrupt"); return
        }
        #expect(renamed?.lastPathComponent.hasPrefix("session.corrupt-") == true)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(names.contains { $0.hasPrefix("session.corrupt-") && $0.hasSuffix(".json") })
        #expect(!names.contains("session.json"))
    }

    @Test func buffersRoundTripUnicode() throws {
        let store = SessionStore(root: try TempDir.make().appending(path: "nested"))
        let id = UUID()
        let text = "héllo 日本語 😀\r\nline2\n"
        try store.writeBuffer(id: id, text: text)
        #expect(store.readBuffer(id: id) == text)
        try store.writeBuffer(id: id, text: "second")
        #expect(store.readBuffer(id: id) == "second")
        store.deleteBuffer(id: id)
        #expect(store.readBuffer(id: id) == nil)
    }

    @Test func layoutMatchesSpec() throws {
        let root = try TempDir.make()
        let store = SessionStore(root: root)
        let id = UUID()
        try store.writeBuffer(id: id, text: "t")
        try store.saveSession(SessionSnapshot(tabs: [], activeTabID: nil, windowFrame: nil))
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "buffers/\(id.uuidString).txt").path))
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "session.json").path))
        #expect(SessionStore.defaultRoot.path.hasSuffix("Application Support/Texy"))
    }

    @Test func missingBufferIsNil() throws {
        let store = SessionStore(root: try TempDir.make())
        #expect(store.readBuffer(id: UUID()) == nil)
    }

    @Test func pruneRemovesOrphans() throws {
        let root = try TempDir.make()
        let store = SessionStore(root: root)
        let keep = UUID(), drop = UUID()
        try store.writeBuffer(id: keep, text: "k")
        try store.writeBuffer(id: drop, text: "d")
        try store.saveSession(SessionSnapshot(tabs: [], activeTabID: nil, windowFrame: nil))
        try Data("x".utf8).write(to: root.appending(path: "notes.txt"))
        let strayInBuffers = root.appending(path: "buffers/notes.txt")
        try Data("y".utf8).write(to: strayInBuffers)
        // A uuid-named .txt outside buffers/ must be left alone.
        let outside = root.appending(path: "\(UUID().uuidString).txt")
        try Data("z".utf8).write(to: outside)
        store.pruneBuffers(keeping: [keep], sessionModifiedAtLaunch: .distantFuture)
        #expect(store.readBuffer(id: keep) == "k")
        #expect(store.readBuffer(id: drop) == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(names.contains("session.json") && names.contains("notes.txt"))
        #expect(FileManager.default.fileExists(atPath: strayInBuffers.path))
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }
}

struct SessionStoreRestoreMarkerTests {
    @Test func markerRoundTrip() throws {
        let root = try TempDir.make().appending(path: "Texy", directoryHint: .isDirectory)   // not created yet
        let store = SessionStore(root: root)
        #expect(!store.restoreMarkerExists())
        try store.markRestoreInProgress()
        #expect(store.restoreMarkerExists())
        #expect(FileManager.default.fileExists(atPath: root.appending(path: SessionStore.restoreMarkerName).path))
        store.clearRestoreMarker()
        #expect(!store.restoreMarkerExists())
        store.clearRestoreMarker()   // nothing to remove: no error
    }

    /// The marker is separate from the session: writing or clearing it leaves session.json and buffers alone.
    @Test func markerLeavesSessionAndBuffersAlone() throws {
        let root = try TempDir.make()
        let store = SessionStore(root: root)
        let id = UUID()
        try store.writeBuffer(id: id, text: "keep")
        try store.saveSession(SessionSnapshot(tabs: [], activeTabID: nil, windowFrame: nil))
        try store.markRestoreInProgress()
        store.clearRestoreMarker()
        #expect(store.readBuffer(id: id) == "keep")
        #expect(store.loadSession() == .loaded(SessionSnapshot(tabs: [], activeTabID: nil, windowFrame: nil)))
    }
}
