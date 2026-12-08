import Foundation

/// Debounced, per-id buffer autosave. Snapshots are taken on the main actor; writes run on a
/// private serial queue with at most one in flight per id.
@MainActor
public final class AutosaveScheduler {
    private let delay: Duration
    private let writer: any BufferWriting
    private let onWriteResult: @MainActor (UUID, Result<Void, Error>) -> Void
    private let queue = DispatchQueue(label: "texy.autosave.writer")

    /// Latest snapshot closure for ids with changes not yet captured by a write.
    private var pending: [UUID: @MainActor () -> String] = [:]
    private var timers: [UUID: Task<Void, Never>] = [:]
    /// In-flight write (token + text) per id. A flush supersedes tokens; late completions of
    /// superseded writes report nothing, so a stale result can never mask the flush's result.
    private var inFlight: [UUID: (token: Int, text: String)] = [:]
    private var nextToken = 0

    public init(
        delay: Duration = .seconds(1),
        writer: any BufferWriting,
        onWriteResult: @escaping @MainActor (UUID, Result<Void, Error>) -> Void
    ) {
        self.delay = delay
        self.writer = writer
        self.onWriteResult = onWriteResult
    }

    public func bufferDidChange(id: UUID, snapshot: @escaping @MainActor () -> String) {
        pending[id] = snapshot
        // A write is in flight: the change is picked up (and rescheduled) when it completes.
        if inFlight[id] != nil { return }
        schedule(id)
    }

    public func cancel(id: UUID) {
        timers.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)
        // Supersede any in-flight write: its late completion stays silent and flush skips this id.
        inFlight.removeValue(forKey: id)
    }

    private func schedule(_ id: UUID) {
        timers[id]?.cancel()
        timers[id] = Task { @MainActor [weak self, delay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.fire(id)
        }
    }

    private func fire(_ id: UUID) {
        timers[id] = nil
        guard inFlight[id] == nil, let snapshot = pending.removeValue(forKey: id) else { return }
        let text = snapshot()
        nextToken += 1
        let token = nextToken
        inFlight[id] = (token, text)
        let writer = self.writer
        queue.async { [weak self] in
            let result = Result { try writer.writeBuffer(id: id, text: text) }
            Task { @MainActor [weak self] in self?.writeFinished(id: id, token: token, result: result) }
        }
    }

    private func writeFinished(id: UUID, token: Int, result: Result<Void, Error>) {
        guard let current = inFlight[id], current.token == token else { return }
        inFlight[id] = nil
        if pending[id] != nil {
            schedule(id)
        } else if case .failure = result {
            // Keep the text for the quit-time flush; no auto-retry.
            let text = current.text
            pending[id] = { text }
        }
        onWriteResult(id, result)
    }

    /// Quit-time flush: waits for in-flight writes, then writes every pending id synchronously on the
    /// calling thread (which must be the main thread). Never calls `sync` from the write queue.
    public func flushAllSync() {
        for t in timers.values { t.cancel() }
        timers.removeAll()
        // Drain the queue; we are on main, not on the queue, so this cannot self-deadlock.
        queue.sync {}
        // Completions of drained writes are queued on main behind us. Their result is not yet
        // known here, so redo any in-flight write that has no newer pending text (idempotent)
        // and report it now; superseding the tokens silences the late completions.
        var work = pending
        for (id, entry) in inFlight where work[id] == nil {
            let text = entry.text
            work[id] = { text }
        }
        inFlight.removeAll()
        pending.removeAll()
        for (id, snapshot) in work {
            let text = snapshot()
            let result = Result { try writer.writeBuffer(id: id, text: text) }
            if case .failure = result { pending[id] = snapshot }
            onWriteResult(id, result)
        }
    }
}
