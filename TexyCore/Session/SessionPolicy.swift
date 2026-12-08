import Foundation

// Decision logic for session restore and hot exit (spec §7.2, §7.3), kept here so it can be tested
// without AppKit. The app's `SessionCoordinator` applies it.

// MARK: Session ⇄ tab mapping

/// What the session needs to know about one open tab.
public struct TabState: Equatable, Sendable {
    public var id: UUID
    public var fileURL: URL?
    public var untitledName: String
    public var isDirty: Bool
    /// The text is not empty.
    public var hasText: Bool
    public var encoding: String.Encoding
    public var hasBOM: Bool
    public var lineEnding: LineEnding
    public var selection: NSRange
    public var scrollY: Double
    public var diskStamp: FileStamp?

    public init(id: UUID, fileURL: URL?, untitledName: String, isDirty: Bool, hasText: Bool,
                encoding: String.Encoding, hasBOM: Bool, lineEnding: LineEnding, selection: NSRange,
                scrollY: Double, diskStamp: FileStamp?) {
        self.id = id
        self.fileURL = fileURL
        self.untitledName = untitledName
        self.isDirty = isDirty
        self.hasText = hasText
        self.encoding = encoding
        self.hasBOM = hasBOM
        self.lineEnding = lineEnding
        self.selection = selection
        self.scrollY = scrollY
        self.diskStamp = diskStamp
    }
}

public enum SessionMapping {
    /// The tab's text exists only in Texy, so hot exit keeps it in `buffers/<id>.txt`: a dirty tab, or
    /// a never-saved tab with text. A clean file tab is restored from its file.
    public static func needsBuffer(_ state: TabState) -> Bool {
        state.isDirty || (state.fileURL == nil && state.hasText)
    }

    /// The session record. `isDirty` in the record means "restore from the buffer".
    public static func record(_ state: TabState) -> TabRecord {
        TabRecord(id: state.id, filePath: state.fileURL?.path,
                  untitledName: state.fileURL == nil ? state.untitledName : nil,
                  isDirty: needsBuffer(state), encoding: EncodingCatalog.settingsName(state.encoding),
                  hasBOM: state.hasBOM, lineEnding: state.lineEnding,
                  selectionLocation: state.selection.location, selectionLength: state.selection.length,
                  scrollY: state.scrollY, diskStamp: state.fileURL == nil ? nil : state.diskStamp)
    }

    public static func encoding(of record: TabRecord) -> String.Encoding {
        EncodingCatalog.encoding(settingsName: record.encoding) ?? .utf8
    }

    public static func fileURL(of record: TabRecord) -> URL? {
        record.filePath.map { URL(fileURLWithPath: $0) }
    }

    public static func title(of record: TabRecord) -> String {
        fileURL(of: record)?.lastPathComponent ?? record.untitledName ?? UntitledName.base
    }

    /// The saved selection, not yet clamped to the text (which isn't read yet).
    public static func selection(of record: TabRecord) -> NSRange {
        NSRange(location: max(record.selectionLocation, 0), length: max(record.selectionLength, 0))
    }
}

// MARK: Restore rules

public enum RestoreBanner: Equatable, Sendable {
    /// "File changed on disk": Reload / Keep Mine.
    case changed
    /// "File was deleted or moved".
    case missing
}

public enum RestoreAction: Equatable, Sendable {
    /// A clean untitled tab: restored empty.
    case empty
    /// Read the file. `useRecordedEncoding`: the file is unchanged, so decode it as it was shown
    /// (it may have been reopened with a chosen encoding); otherwise detect. `message` is shown when
    /// unsaved changes were expected but their buffer is gone.
    case loadFile(useRecordedEncoding: Bool, message: String?)
    /// The unsaved text from `buffers/<id>.txt`; the tab stays dirty, with this banner.
    case buffer(banner: RestoreBanner?)
    /// Nothing to restore: the tab is closed and `message` says why.
    case drop(message: String)
}

public enum RestorePlan {
    /// Whether the restore reads the tab's buffer file.
    public static func needsBuffer(_ record: TabRecord) -> Bool { record.isDirty }

    /// `bufferAvailable`: the buffer file was read. `currentStamp`: the file's stamp now (nil when
    /// gone, or for an untitled tab).
    public static func decide(record: TabRecord, bufferAvailable: Bool, currentStamp: FileStamp?) -> RestoreAction {
        let title = SessionMapping.title(of: record)
        guard record.filePath != nil else {
            guard record.isDirty else { return .empty }
            return bufferAvailable
                ? .buffer(banner: nil)
                : .drop(message: "The unsaved text of “\(title)” couldn’t be restored.")
        }
        let unchanged = currentStamp != nil && currentStamp == record.diskStamp
        if record.isDirty {
            if bufferAvailable {
                guard let currentStamp else { return .buffer(banner: .missing) }
                return .buffer(banner: currentStamp == record.diskStamp ? nil : .changed)
            }
            guard currentStamp != nil else {
                return .drop(message: "“\(title)” couldn’t be restored: its unsaved changes and its file are gone.")
            }
            return .loadFile(useRecordedEncoding: unchanged,
                             message: "Unsaved changes to “\(title)” couldn’t be restored; it was reopened from disk.")
        }
        guard currentStamp != nil else {
            return .drop(message: "“\(title)” was deleted or moved, so its tab was closed.")
        }
        return .loadFile(useRecordedEncoding: unchanged, message: nil)
    }
}

// MARK: Launch

public enum RestoreOrder {
    /// The previously active tab first (the user sees it first), then the rest in tab order.
    public static func order(ids: [UUID], activeID: UUID?) -> [UUID] {
        guard let activeID, let index = ids.firstIndex(of: activeID) else { return ids }
        var rest = ids
        rest.remove(at: index)
        return [activeID] + rest
    }
}

public enum SessionPrune {
    /// Buffers no tab refers to may be deleted only after the session loaded cleanly. After an
    /// unreadable or corrupt session the buffers are all that is left of its text; with no session
    /// at all, a crash before the first session save may have left text behind.
    public static func allowed(after load: SessionLoadResult) -> Bool {
        if case .loaded = load { return true }
        return false
    }

    /// Buffers left by a session that didn't load are moved out of `buffers/` (whole), or the next
    /// clean launch would prune them.
    public static func setAsideBuffers(after load: SessionLoadResult, bufferFilesExist: Bool) -> Bool {
        bufferFilesExist && !allowed(after: load)
    }

    /// A buffer written after the session loaded at launch may belong to a tab a later session
    /// write never listed (Texy crashed first): only strictly older buffers are pruned (timestamps may
    /// have 1 s granularity, so a tie may be newer). Unknown dates are never pruned.
    public static func mayPrune(bufferModified: Date?, sessionModifiedAtLaunch: Date) -> Bool {
        guard let bufferModified else { return false }
        return bufferModified < sessionModifiedAtLaunch   // a tie may be newer (1 s granularity): kept
    }

    /// Buffers a crash left out of the session: written after the session loaded at launch and not
    /// listed in it. They are reopened as "Recovered" tabs. Oldest first.
    public static func orphans(buffers: [(id: UUID, modified: Date?)], listed: Set<UUID>,
                               sessionModifiedAtLaunch: Date) -> [UUID] {
        buffers.compactMap { buffer -> (UUID, Date)? in
            guard !listed.contains(buffer.id), let modified = buffer.modified,
                  modified >= sessionModifiedAtLaunch else { return nil }   // a tie is recovered
            return (buffer.id, modified)
        }
        .sorted { $0.1 == $1.1 ? $0.0.uuidString < $1.0.uuidString : $0.1 < $1.1 }
        .map(\.0)
    }

    /// The record an orphan buffer is restored with: a dirty untitled tab.
    public static func recoveredRecord(id: UUID, name: String) -> TabRecord {
        TabRecord(id: id, filePath: nil, untitledName: name, isDirty: true, encoding: "utf-8", hasBOM: false,
                  lineEnding: .lf, selectionLocation: 0, selectionLength: 0, scrollY: 0, diskStamp: nil)
    }

    public static let recoveredName = "Recovered"
}

/// Which of the saved session's tabs are restored at launch.
public struct RestoreScope: Equatable, Sendable {
    public var records: [TabRecord]
    public var activeID: UUID?
    public var restoresFrame: Bool
    /// For the status bar.
    public var message: String?

    /// With "reopen session" off, unsaved text is still never dropped: dirty file tabs and untitled
    /// tabs with text (both restored from their buffers) come back; clean file tabs don't. The window
    /// frame follows `rememberFrame` alone.
    public static func decide(_ snapshot: SessionSnapshot, reopen: Bool, rememberFrame: Bool) -> RestoreScope {
        var seen: Set<UUID> = []
        var records = snapshot.tabs.filter { seen.insert($0.id).inserted }
        var message: String?
        if !reopen {
            records = records.filter(\.isDirty)
            if !records.isEmpty {
                message = "Restored \(records.count) unsaved tab\(records.count == 1 ? "" : "s")"
            }
        }
        let active = snapshot.activeTabID.flatMap { id in records.contains { $0.id == id } ? id : nil }
        return RestoreScope(records: records, activeID: active, restoresFrame: rememberFrame, message: message)
    }
}

/// `session.json` is rewritten `debounce` seconds after the last change, but never later than
/// `maxWait` after the first unsaved one (a restore pass keeps re-arming it).
public enum SessionSaveTiming {
    public static let debounce: TimeInterval = 1
    public static let maxWait: TimeInterval = 3

    /// Seconds from `now` until the write. `firstRequest`: when the oldest unsaved change came.
    public static func delay(now: TimeInterval, firstRequest: TimeInterval) -> TimeInterval {
        max(0, min(debounce, firstRequest + maxWait - now))
    }
}

public enum LaunchPageAction: Equatable, Sendable {
    /// Show the restored tab and close the launch page.
    case switchToRestored
    /// The user moved to another tab without using the page: close it, don't switch.
    case closePage
    /// The user used the page: it stays, and stays active.
    case keep
    /// The page is already gone.
    case nothing
}

/// The empty page Texy shows at launch while the session's tabs load (spec §7.2).
public enum LaunchPage {
    /// When the previously active tab has loaded. `pageTouched`: a keystroke, click, paste or drop
    /// went into the page.
    public static func decide(pageOpen: Bool, pageTouched: Bool, pageActive: Bool) -> LaunchPageAction {
        guard pageOpen else { return .nothing }
        if pageTouched { return .keep }
        return pageActive ? .switchToRestored : .closePage
    }

    /// An empty, unedited launch page is never written to the session.
    public static func isPersisted(isLaunchPage: Bool, hasText: Bool, isDirty: Bool) -> Bool {
        !isLaunchPage || hasText || isDirty
    }
}

// MARK: Messages

public enum SessionMessages {
    /// Why the tabs weren't restored, or nil when nothing went wrong. `setAsideTo`: where an
    /// unreadable session.json was moved; `buffersKeptIn`: where the old buffers were moved.
    public static func loadProblem(_ load: SessionLoadResult, setAsideTo: URL?, buffersKeptIn: URL? = nil) -> String? {
        let folder = buffersKeptIn?.lastPathComponent ?? "buffers"
        let kept = "Unsaved text is still in the “\(folder)” folder in Texy’s Application Support folder."
        switch load {
        case .loaded:
            return nil
        case .none:
            guard buffersKeptIn != nil else { return nil }
            return "Unsaved text from an earlier session that couldn’t be restored was kept in the “\(folder)” "
                + "folder in Texy’s Application Support folder."
        case .unreadable:
            let aside = setAsideTo.map { " It was moved aside as “\($0.lastPathComponent)”." } ?? ""
            return "The saved session couldn’t be read, so your tabs weren’t restored.\(aside) \(kept)"
        case let .corrupt(renamed?):
            return "The saved session was damaged, so your tabs weren’t restored. It was kept as “\(renamed.lastPathComponent)”. \(kept)"
        case .corrupt(renamedTo: nil):
            return "The saved session (session.json) is damaged and couldn’t be moved aside, so your tabs weren’t restored. "
                + "This message will appear at every launch until the file is removed or replaced. \(kept)"
        }
    }

    public static func recovered(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return "Recovered \(count) unsaved tab\(count == 1 ? "" : "s") from an interrupted session"
    }

    public static func backupFailed(title: String, error: Error) -> String {
        "Couldn’t back up “\(title)”: \(error.localizedDescription)"
    }

    /// One status-bar line for the restore pass's messages.
    public static func summary(_ messages: [String]) -> String? {
        guard let first = messages.first else { return nil }
        return messages.count == 1 ? first : "\(first) (+\(messages.count - 1) more)"
    }
}

public enum RestoreSwitch: Equatable, Sendable {
    /// Show the previously active tab once it has loaded (`LaunchPage.decide` then has the last word).
    case switchToRestored
    /// The launch page stays in front; `message` (if any) goes to the status bar.
    case stayOnLaunchPage(message: String?)
}

/// Breaks a restore loop: a restored tab that hangs Texy when shown (and is force-quit) would be
/// shown again at every launch, since `session.json` still names it active. A marker file
/// (`SessionStore.restoreMarkerName`) is written just before the launch page gives way to the
/// restored tab and removed `clearDelay` seconds after that tab was shown (the main thread got
/// back to the run loop, so it didn't hang). Found at the next launch, it means the last switch
/// never finished: the launch page stays in front.
public enum RestoreMarker {
    public static let interruptedMessage = "Texy didn’t finish restoring last time; your tabs are listed but not opened."
    public static let clearDelay: TimeInterval = 3

    /// At launch, before the first frame. `markerPresent` is one `stat` of the support folder.
    public static func decide(reopen: Bool, hasRestoredTabs: Bool, markerPresent: Bool) -> RestoreSwitch {
        // With "reopen" off the user asked for a fresh start: the page stays in front anyway.
        guard reopen, hasRestoredTabs else { return .stayOnLaunchPage(message: nil) }
        return markerPresent ? .stayOnLaunchPage(message: interruptedMessage) : .switchToRestored
    }
}
