import Foundation

/// One open tab, as the session sees it.
public struct SessionEntry: Equatable, Sendable {
    public var state: TabState
    /// Its text is installed (a restored tab is a placeholder until then).
    public var isLoaded: Bool
    /// The empty page shown at launch while the session loads.
    public var isLaunchPage: Bool

    public var id: UUID { state.id }

    public init(state: TabState, isLoaded: Bool, isLaunchPage: Bool) {
        self.state = state
        self.isLoaded = isLoaded
        self.isLaunchPage = isLaunchPage
    }
}

/// The quit-time "Save changes?" review. Each "Don't Save" is only noted here; nothing changes
/// until the whole review succeeds and is committed (`SessionLedger.commit`). On Cancel, or a
/// failed save, the review is dropped and every tab stays as it was.
public struct QuitReview: Sendable {
    public private(set) var dontSave: [UUID] = []

    public init() {}

    public mutating func dontSave(_ id: UUID) {
        if !dontSave.contains(id) { dontSave.append(id) }
    }
}

/// The hot-exit state of the open tabs: what goes into `session.json`, which buffers may be
/// deleted, and which tabs' unsaved text is not safe on disk (spec §7.2, §7.3).
public struct SessionLedger: Sendable {
    /// Restored tabs whose text isn't installed yet, with their records: written to the session
    /// as they were, so their buffers stay reachable.
    public var pending: [UUID: TabRecord] = [:]
    /// Tabs whose last buffer write failed.
    public var unbacked: Set<UUID> = []
    /// Ids whose buffer must never be deleted or pruned (expected, but couldn't be read).
    public var keepBuffers: Set<UUID> = []
    /// Tabs the user chose "Don't Save" for in a committed quit review.
    public private(set) var discarded: Set<UUID> = []

    public init() {}

    /// The tab's text should be (re)written to its buffer. Never for a placeholder: its empty
    /// storage would replace the text it is about to load.
    public func needsBackup(_ entry: SessionEntry) -> Bool {
        entry.isLoaded && pending[entry.id] == nil && SessionMapping.needsBuffer(entry.state)
    }

    /// The tabs whose unsaved text only Texy has (in memory or in a buffer), in tab order.
    public func atRisk(_ entries: [SessionEntry]) -> [UUID] {
        entries.filter { entry in
            guard !discarded.contains(entry.id) else { return false }
            if let record = pending[entry.id] { return record.isDirty }
            return entry.isLoaded && SessionMapping.needsBuffer(entry.state)
        }.map(\.id)
    }

    /// The tabs quitting must ask about: those whose buffer couldn't be written, or every tab at
    /// risk when `session.json` couldn't be (no buffer could be found again).
    public func unsafe(_ entries: [SessionEntry], sessionSaved: Bool) -> [UUID] {
        let risk = atRisk(entries)
        return sessionSaved ? risk.filter { unbacked.contains($0) } : risk
    }

    /// The session's tab records, in tab order.
    public func records(_ entries: [SessionEntry]) -> [TabRecord] {
        entries.compactMap { entry in
            if let record = pending[entry.id] { return record }
            var state = entry.state
            guard LaunchPage.isPersisted(isLaunchPage: entry.isLaunchPage, hasText: state.hasText,
                                         isDirty: state.isDirty) else { return nil }
            if discarded.contains(entry.id) {
                guard state.fileURL != nil else { return nil }   // untitled: gone
                state.isDirty = false   // reopened from its file
            }
            return SessionMapping.record(state)
        }
    }

    /// The user edited the tab: an earlier "Don't Save" no longer applies.
    public mutating func edited(_ id: UUID) {
        discarded.remove(id)
    }

    /// Saved, reverted, closed or discarded: its buffer goes, unless it must be kept.
    public mutating func bufferNoLongerNeeded(_ id: UUID, buffers: BufferWriting) {
        unbacked.remove(id)
        if !keepBuffers.contains(id) { buffers.deleteBuffer(id: id) }
    }

    /// The review succeeded: its "Don't Save" choices take effect.
    public mutating func commit(_ review: QuitReview, buffers: BufferWriting) {
        for id in review.dontSave {
            discarded.insert(id)
            bufferNoLongerNeeded(id, buffers: buffers)
        }
    }

    /// The buffers a prune must leave alone.
    public func pruneKeeping(openTabs: [UUID]) -> Set<UUID> {
        Set(openTabs).union(keepBuffers)
    }
}
