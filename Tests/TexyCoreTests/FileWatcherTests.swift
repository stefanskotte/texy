import Testing
import Foundation
@testable import TexyCore

@Suite struct FileWatcherTests {
    @Test func watcherFiresAfterAtomicReplace() async throws {
        let dir = try TempDir.make()
        let url = dir.appending(path: "keybindings.json")
        try Data("0".utf8).write(to: url)
        let queue = DispatchQueue(label: "watcher-test")

        try await confirmation(expectedCount: 2...) { confirm in
            let watcher = FileWatcher(url: url, queue: queue) { confirm() }
            try await Task.sleep(for: .milliseconds(150))
            try Data("1".utf8).write(to: url, options: .atomic)
            try await Task.sleep(for: .milliseconds(300))
            try Data("2".utf8).write(to: url, options: .atomic)
            try await Task.sleep(for: .milliseconds(1000))
            watcher.stop()
        }
    }

    @Test func watcherSeesFileCreatedLater() async throws {
        let dir = try TempDir.make()
        let url = dir.appending(path: "later.json")
        let queue = DispatchQueue(label: "watcher-test-2")
        try await confirmation(expectedCount: 1...) { confirm in
            let watcher = FileWatcher(url: url, queue: queue) { confirm() }
            try await Task.sleep(for: .milliseconds(300))
            try Data("1".utf8).write(to: url, options: .atomic)
            try await Task.sleep(for: .milliseconds(1000))
            watcher.stop()
        }
    }

    /// A deleted file (not re-created) is reported too, so an open document can say it is gone.
    @Test func watcherReportsDeletion() async throws {
        let dir = try TempDir.make()
        let url = dir.appending(path: "gone.txt")
        try Data("0".utf8).write(to: url)
        let queue = DispatchQueue(label: "watcher-test-4")
        try await confirmation(expectedCount: 1...) { confirm in
            let watcher = FileWatcher(url: url, queue: queue) { confirm() }
            try await Task.sleep(for: .milliseconds(150))
            try FileManager.default.removeItem(at: url)
            try await Task.sleep(for: .milliseconds(400))
            watcher.stop()
        }
    }

    @Test func stopSilencesCallbacks() async throws {
        let dir = try TempDir.make()
        let url = dir.appending(path: "f.json")
        try Data("0".utf8).write(to: url)
        let queue = DispatchQueue(label: "watcher-test-3")
        try await confirmation(expectedCount: 0) { confirm in
            let watcher = FileWatcher(url: url, queue: queue) { confirm() }
            try await Task.sleep(for: .milliseconds(100))
            watcher.stop()
            try Data("1".utf8).write(to: url, options: .atomic)
            try await Task.sleep(for: .milliseconds(400))
        }
    }
}
