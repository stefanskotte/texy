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
        #expect(store.loadSession() == snap)
        #expect(snap.version == 1)
    }

    @Test func missingSessionIsNil() throws {
        let store = SessionStore(root: try TempDir.make())
        #expect(store.loadSession() == nil)
    }

    @Test func corruptSessionIsSetAside() throws {
        let root = try TempDir.make()
        try Data("{".utf8).write(to: root.appending(path: "session.json"))
        let store = SessionStore(root: root)
        #expect(store.loadSession() == nil)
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
        store.pruneBuffers(keeping: [keep])
        #expect(store.readBuffer(id: keep) == "k")
        #expect(store.readBuffer(id: drop) == nil)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(names.contains("session.json") && names.contains("notes.txt"))
    }
}
