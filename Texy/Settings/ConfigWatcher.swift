import Foundation
import TexyCore

/// Watches config files and their folder; calls `onChange` (main actor, debounced by `FileWatcher`)
/// when any of them may have changed. A file that appears or is replaced after launch is picked up
/// through the folder: its own watcher is then started again.
@MainActor
final class ConfigWatcher {
    private let files: [URL]
    private let onChange: @MainActor () -> Void
    private var fileWatchers: [URL: FileWatcher] = [:]
    private var directoryWatcher: FileWatcher?
    private var stamps: [URL: FileStamp?] = [:]

    init(directory: URL, files: [URL], onChange: @escaping @MainActor () -> Void) {
        self.files = files
        self.onChange = onChange
        for url in files {
            stamps[url] = FileIO.stamp(of: url)
            watch(url)
        }
        directoryWatcher = FileWatcher(url: directory) { [weak self] in
            MainActor.assumeIsolated { self?.directoryDidChange() }
        }
    }

    private func watch(_ url: URL) {
        fileWatchers[url]?.stop()
        fileWatchers[url] = FileWatcher(url: url) { [weak self] in
            MainActor.assumeIsolated { self?.onChange() }
        }
    }

    /// The folder changes often (session.json and buffers are written there): only a config file
    /// whose stamp changed restarts its watcher and reports.
    private func directoryDidChange() {
        var changed = false
        for url in files {
            let stamp = FileIO.stamp(of: url)
            guard stamp != stamps[url] ?? nil else { continue }
            stamps[url] = stamp
            watch(url)
            changed = true
        }
        if changed { onChange() }
    }
}
