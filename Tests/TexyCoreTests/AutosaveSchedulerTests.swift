import Testing
import Foundation
@testable import TexyCore

final class FakeWriter: BufferWriting, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [(UUID, String)] = []
    private var _started = 0
    var error: Error?
    /// When set, the first write blocks until signalled.
    var gate: DispatchSemaphore?
    private var gateUsed = false

    var calls: [(UUID, String)] { lock.lock(); defer { lock.unlock() }; return _calls }
    var started: Int { lock.lock(); defer { lock.unlock() }; return _started }

    func writeBuffer(id: UUID, text: String) throws {
        lock.lock()
        _started += 1
        let block = gate != nil && !gateUsed
        if block { gateUsed = true }
        let g = gate
        lock.unlock()
        if block { g?.wait() }
        lock.lock(); _calls.append((id, text)); lock.unlock()
        if let error { throw error }
    }
    func deleteBuffer(id: UUID) {}
}

struct Boom: Error {}

@MainActor
private func waitUntil(_ timeout: Duration = .seconds(2), _ cond: () -> Bool) async {
    let deadline = ContinuousClock.now + timeout
    while !cond() && ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@MainActor
struct AutosaveSchedulerTests {
    @Test func debounceCoalesces() async {
        let w = FakeWriter()
        let s = AutosaveScheduler(delay: .milliseconds(50), writer: w) { _, _ in }
        let id = UUID()
        for i in 1...5 {
            s.bufferDidChange(id: id) { "v\(i)" }
            try? await Task.sleep(for: .milliseconds(10))
        }
        await waitUntil { w.calls.count >= 1 }
        try? await Task.sleep(for: .milliseconds(200))
        #expect(w.calls.count == 1)
        #expect(w.calls.first?.1 == "v5")
    }

    @Test func separateIdsWriteIndependently() async {
        let w = FakeWriter()
        let s = AutosaveScheduler(delay: .milliseconds(20), writer: w) { _, _ in }
        let a = UUID(), b = UUID()
        s.bufferDidChange(id: a) { "A" }
        s.bufferDidChange(id: b) { "B" }
        await waitUntil { w.calls.count >= 2 }
        #expect(Set(w.calls.map { $0.0 }) == [a, b])
        #expect(w.calls.count == 2)
    }

    @Test func flushWritesPendingImmediately() {
        let w = FakeWriter()
        let s = AutosaveScheduler(delay: .seconds(10), writer: w) { _, _ in }
        let id = UUID()
        s.bufferDidChange(id: id) { "x" }
        s.flushAllSync()
        #expect(w.calls.count == 1 && w.calls[0].1 == "x")
        s.flushAllSync()
        #expect(w.calls.count == 1)
    }

    @Test func cancelDropsPending() async {
        let w = FakeWriter()
        let s = AutosaveScheduler(delay: .milliseconds(20), writer: w) { _, _ in }
        let id = UUID()
        s.bufferDidChange(id: id) { "x" }
        s.cancel(id: id)
        try? await Task.sleep(for: .milliseconds(100))
        s.flushAllSync()
        #expect(w.calls.isEmpty)
    }

    @Test func failedBufferWriteIsReported() async {
        let w = FakeWriter()
        w.error = Boom()
        var results: [(UUID, Bool)] = []
        let s = AutosaveScheduler(delay: .milliseconds(10), writer: w) { id, r in
            if case .failure = r { results.append((id, false)) } else { results.append((id, true)) }
        }
        let id = UUID()
        s.bufferDidChange(id: id) { "x" }
        await waitUntil { !results.isEmpty }
        #expect(results.count == 1 && results[0].0 == id && results[0].1 == false)
    }

    @Test func failedFlushIsReported() {
        let w = FakeWriter()
        w.error = Boom()
        var failures = 0
        let s = AutosaveScheduler(delay: .seconds(10), writer: w) { _, r in
            if case .failure = r { failures += 1 }
        }
        s.bufferDidChange(id: UUID()) { "x" }
        s.flushAllSync()
        #expect(failures == 1)
    }

    @Test func changeDuringWriteIsNotLost() async {
        let w = FakeWriter()
        let gate = DispatchSemaphore(value: 0)
        w.gate = gate
        let s = AutosaveScheduler(delay: .milliseconds(20), writer: w) { _, _ in }
        let id = UUID()
        s.bufferDidChange(id: id) { "old" }
        await waitUntil { w.started >= 1 }
        #expect(w.started == 1)
        s.bufferDidChange(id: id) { "new" }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(w.started == 1) // still blocked: at most one write in flight per id
        gate.signal()
        await waitUntil { w.calls.count >= 2 }
        #expect(w.calls.map { $0.1 } == ["old", "new"])
    }

    @Test func flushWaitsForInFlightThenWritesNewer() async {
        let w = FakeWriter()
        let gate = DispatchSemaphore(value: 0)
        w.gate = gate
        let s = AutosaveScheduler(delay: .milliseconds(10), writer: w) { _, _ in }
        let id = UUID()
        s.bufferDidChange(id: id) { "old" }
        await waitUntil { w.started >= 1 }
        s.bufferDidChange(id: id) { "new" }
        // Release the blocked write from another thread shortly after flush starts waiting.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { gate.signal() }
        s.flushAllSync()
        #expect(w.calls.map { $0.1 } == ["old", "new"])
    }

    @Test func inFlightFailureIsReportedBeforeFlushReturns() async {
        let w = FakeWriter()
        w.error = Boom()
        let gate = DispatchSemaphore(value: 0)
        w.gate = gate
        var results: [(UUID, Bool)] = []
        let s = AutosaveScheduler(delay: .milliseconds(10), writer: w) { id, r in
            if case .failure = r { results.append((id, false)) } else { results.append((id, true)) }
        }
        let id = UUID()
        s.bufferDidChange(id: id) { "last" }
        await waitUntil { w.started >= 1 }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { gate.signal() }
        s.flushAllSync()
        #expect(results.contains { $0.0 == id && $0.1 == false })
        #expect(!results.contains { $0.1 == true })
        let n = results.count
        try? await Task.sleep(for: .milliseconds(200))
        #expect(results.count == n) // no stale late result
    }

    @Test func asyncFailureKeepsTextForFlushRetry() async {
        let w = FakeWriter()
        w.error = Boom()
        var results: [Bool] = []
        let s = AutosaveScheduler(delay: .milliseconds(10), writer: w) { _, r in
            if case .failure = r { results.append(false) } else { results.append(true) }
        }
        let id = UUID()
        s.bufferDidChange(id: id) { "keep me" }
        await waitUntil { !results.isEmpty }
        #expect(results == [false])
        try? await Task.sleep(for: .milliseconds(100))
        #expect(w.calls.count == 1) // no auto-reschedule
        w.error = nil
        s.flushAllSync()
        #expect(w.calls.count == 2 && w.calls[1].1 == "keep me")
        #expect(results == [false, true])
    }

    @Test func cancelDuringFlightSilencesAndSkipsRewrite() async {
        let w = FakeWriter()
        w.error = Boom()
        let gate = DispatchSemaphore(value: 0)
        w.gate = gate
        var results: [UUID] = []
        let s = AutosaveScheduler(delay: .milliseconds(10), writer: w) { id, _ in results.append(id) }
        let id = UUID()
        s.bufferDidChange(id: id) { "gone" }
        await waitUntil { w.started >= 1 }
        s.cancel(id: id)
        gate.signal()
        await waitUntil { w.calls.count >= 1 }
        s.flushAllSync()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(w.calls.count == 1) // only the original, failed write
        #expect(results.isEmpty)
    }
}
