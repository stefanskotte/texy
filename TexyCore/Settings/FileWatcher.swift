import Foundation

/// Watches one file path and survives atomic saves (rename over the file) and delete/re-create.
/// A delete is reported, and so is the file coming back.
/// Changes are coalesced with a 50 ms debounce and delivered on `queue`.
public final class FileWatcher: @unchecked Sendable {
    private let path: String
    private let queue: DispatchQueue
    private let onChange: @Sendable () -> Void
    private let work = DispatchQueue(label: "texy.filewatcher")

    // All below is touched only on `work`.
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?
    private var stopped = false

    private static let debounce: DispatchTimeInterval = .milliseconds(50)
    private static let retryInterval: DispatchTimeInterval = .milliseconds(100)
    private static let maxRetries = 20 // 2 s

    public init(url: URL, queue: DispatchQueue = .main, onChange: @escaping @Sendable () -> Void) {
        self.path = url.path
        self.queue = queue
        self.onChange = onChange
        work.async { [self] in
            if !open() { retryOpen(attempt: 1, notifyOnSuccess: false) }
        }
    }

    deinit { source?.cancel() }

    public func stop() {
        work.sync {
            stopped = true
            pending?.cancel()
            pending = nil
            source?.cancel()
            source = nil
        }
    }

    /// Returns false if the file can't be opened right now.
    private func open() -> Bool {
        let fd = Darwin.open(path, O_EVTONLY)
        guard fd >= 0 else { return false }
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.write, .delete, .rename, .extend, .attrib], queue: work)
        src.setEventHandler { [weak self, weak src] in
            guard let self, let src, self.source === src else { return }
            if !src.data.isDisjoint(with: [.delete, .rename]) {
                src.cancel()
                self.source = nil
                // Notify either way: a deleted file is a change too (watchers check what's there).
                // If it comes back within the retry window, that is reported again.
                if !self.open() { self.retryOpen(attempt: 1, notifyOnSuccess: true) }
                self.scheduleNotify()
            } else {
                self.scheduleNotify()
            }
        }
        src.setCancelHandler { Darwin.close(fd) }
        source = src
        src.resume()
        return true
    }

    private func retryOpen(attempt: Int, notifyOnSuccess: Bool) {
        guard !stopped, attempt <= Self.maxRetries else { return }
        work.asyncAfter(deadline: .now() + Self.retryInterval) { [self] in
            guard !stopped, source == nil else { return }
            if open() {
                scheduleNotify()
            } else {
                retryOpen(attempt: attempt + 1, notifyOnSuccess: notifyOnSuccess)
            }
        }
    }

    private func scheduleNotify() {
        guard !stopped else { return }
        pending?.cancel()
        let item = DispatchWorkItem { [self] in
            guard !stopped else { return }
            queue.async { [onChange] in onChange() }
        }
        pending = item
        work.asyncAfter(deadline: .now() + Self.debounce, execute: item)
    }
}
