import Foundation

// Decision logic for the app's open/save/reload flows, kept here so it can be tested without AppKit.

// MARK: Save failures

/// What the user is told, and offered, when a save fails. In every case the tab stays dirty and its
/// text is untouched.
public enum SaveFailure: Equatable, Sendable {
    /// The text has a character the encoding can't represent: change the encoding or the text.
    case unrepresentable(message: String)
    /// The file was deleted or moved since it was opened: save it again (re-create it) or Save As.
    case fileMissing(message: String)
    /// The write failed (read-only file or folder, deleted folder, disk full…): Save As.
    case writeFailed(message: String)

    public static func classify(_ error: Error, fileName: String) -> SaveFailure {
        if let codec = error as? CodecError {
            return .unrepresentable(message: EncodingChange.message(for: codec))
        }
        switch error as? FileIOError {
        case .fileMissing?, .notFound?:
            return .fileMissing(message: "The file “\(fileName)” no longer exists. Save it again?")
        case let .writeFailed(reason)?:
            return .writeFailed(message: "“\(fileName)” couldn’t be saved: \(reason).")
        default:
            return .writeFailed(message: "“\(fileName)” couldn’t be saved: \(error.localizedDescription)")
        }
    }

    public var message: String {
        switch self {
        case let .unrepresentable(m), let .fileMissing(m), let .writeFailed(m): return m
        }
    }

    /// Offer "Save As…" (a different place or name).
    public var offersSaveAs: Bool {
        if case .unrepresentable = self { return false }
        return true
    }

    /// Offer "Save" again, re-creating the missing file at its old path.
    public var offersSaveAgain: Bool {
        if case .fileMissing = self { return true }
        return false
    }
}

// MARK: External changes

public enum ExternalChangeAction: Equatable, Sendable {
    case none
    /// Clean tab, file changed: reload silently, keeping the selection (clamped).
    case reload
    /// Dirty tab, file changed: ask with a non-modal banner (Reload / Keep Mine).
    case askChanged
    /// The file is gone (deleted or moved).
    case missing
}

public enum ExternalChange {
    /// `known` is the stamp of the last load, save or "Keep Mine"; `current` is the file's stamp now
    /// (nil when it no longer exists).
    public static func decide(known: FileStamp?, current: FileStamp?, isDirty: Bool) -> ExternalChangeAction {
        guard let current else { return .missing }
        if current == known { return .none }
        return isDirty ? .askChanged : .reload
    }
}

// MARK: Encoding switches

public enum EncodingChange {
    /// "Reopen with encoding" discards unsaved changes, so a dirty tab asks first.
    public static func reopenNeedsConfirmation(isDirty: Bool) -> Bool { isDirty }

    /// The first character of `text` that `encoding` can't represent, or nil if all can.
    /// Encodes the whole text: call off the main thread for large documents.
    public static func unrepresentable(in text: String, for encoding: String.Encoding) -> CodecError? {
        do {
            _ = try TextCodec.encode(text, encoding: encoding, hasBOM: false, lineEnding: .lf)
            return nil
        } catch {
            return error
        }
    }

    /// The BOM a converted document is saved with: UTF-16/32 always (so other tools can detect
    /// them), UTF-8 only when "UTF-8 with BOM" was chosen, other encodings never.
    public static func bom(for encoding: String.Encoding, utf8BOM: Bool) -> Bool {
        switch encoding {
        case .utf8: return utf8BOM
        case .utf16, .utf16LittleEndian, .utf16BigEndian, .utf32, .utf32LittleEndian, .utf32BigEndian: return true
        default: return false
        }
    }

    /// Like `bom(for:utf8BOM:)`, but choosing the encoding the document already has keeps its BOM
    /// state, so re-picking "UTF-16 LE" on a BOM-less file doesn't add one. UTF-8 has explicit
    /// with/without-BOM choices, so `utf8BOM` decides there.
    public static func bom(for encoding: String.Encoding, utf8BOM: Bool,
                           current: String.Encoding, currentBOM: Bool) -> Bool {
        if encoding == current, encoding != .utf8 { return currentBOM }
        return bom(for: encoding, utf8BOM: utf8BOM)
    }

    public static func message(for error: CodecError) -> String {
        switch error {
        case let .unrepresentable(character, line, column, encoding):
            let name = EncodingCatalog.info(for: encoding).name
            return "Can't save as \(name): '\(character)' on line \(line), column \(column) can't be represented. "
                + "Choose another encoding or remove the character."
        case let .undecodable(encoding):
            return "The text can't be converted to \(EncodingCatalog.info(for: encoding).name)."
        }
    }
}

// MARK: Reloads

/// How a reload from disk replaces a tab's text.
public enum ReloadPlan: Equatable, Sendable {
    /// The text is identical: only the disk stamp (and format) update; no undo step, not dirty.
    case unchanged
    /// A large file (async-load size): replace and clear the undo history.
    case resetUndo
    /// A new undo step that restores the text before the reload.
    case undoable
    /// The top undo step is an unedited reload: replace the text without a new step, so only the
    /// text before the first of consecutive reloads is kept.
    case replaceLastReload

    /// `topUndoIsReload`: the last undo step is a reload with no edit after it. `canRedo`: undone
    /// steps are pending, which only a new step (clearing them) keeps consistent.
    public static func decide(sameText: Bool, isLarge: Bool, topUndoIsReload: Bool, canRedo: Bool) -> ReloadPlan {
        if sameText { return .unchanged }
        if isLarge { return .resetUndo }
        return topUndoIsReload && !canRedo ? .replaceLastReload : .undoable
    }

    /// Literal comparison (UTF-16 units, no Unicode normalization).
    public static func sameText(_ current: NSString, _ new: String) -> Bool {
        current.isEqual(to: new)
    }
}

// MARK: Save conflicts

public enum SaveConflict {
    /// True when saving to the document's own file would overwrite a change made on disk since the
    /// last load, save or "Keep Mine" (`known`). A missing file is not a conflict (the missing-file
    /// flow handles it), nor is Save As or re-creating (`createIfMissing`): the user chose the target.
    public static func exists(known: FileStamp?, current: FileStamp?, createIfMissing: Bool) -> Bool {
        guard !createIfMissing, let current else { return false }
        return current != known
    }

    public static func message(fileName: String) -> String {
        "“\(fileName)” was changed by another application."
    }
}

// MARK: Save text

public enum SaveText {
    /// The text to hand to `FileIO.save`. A document with one line-ending style holds LF in memory
    /// and the encoder turns each LF into that style; line breaks of another style (pasted text)
    /// are normalized to LF first, so a CRLF document never saves CR CR LF. A mixed document is
    /// returned unchanged: it is saved byte-exact.
    public static func prepare(_ text: String, lineEnding: LineEnding) -> String {
        guard lineEnding != .mixed, text.utf8.contains(0x0D) else { return text }
        return LineEnding.convert(text, to: .lf)
    }
}

// MARK: Opening

public enum OpenPlan: Equatable, Sendable {
    case folder
    case notFound
    case tooLarge(bytes: Int64)
    /// Read the file; `async` for files at or over `FileIO.asyncThresholdBytes`.
    case load(async: Bool)

    /// Classifies `url` (symlinks followed) without reading it.
    public static func classify(_ url: URL) -> OpenPlan {
        let resolved = url.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDirectory) else { return .notFound }
        if isDirectory.boolValue { return .folder }
        guard let stamp = FileIO.stamp(of: resolved) else { return .load(async: false) }   // load reports the error
        if stamp.size > FileIO.maxOpenBytes { return .tooLarge(bytes: stamp.size) }
        return .load(async: stamp.size >= FileIO.asyncThresholdBytes)
    }

    public static func tooLargeMessage(name: String, bytes: Int64) -> String {
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)   // same units as the limit
        let limit = ByteCountFormatter.string(fromByteCount: FileIO.maxOpenBytes, countStyle: .binary)
        return "“\(name)” is too large to open (\(size)). Texy opens files up to \(limit)."
    }
}

// MARK: Long lines

public enum LongLines {
    /// Lines longer than this (UTF-16 units) turn word wrap off for the tab (TextKit 1's weak spot).
    public static let limit = 10_000

    /// Length of the longest line, line terminators excluded. O(lines).
    public static func longest(in text: NSString, index: LineIndex) -> Int {
        let starts = index.lineStarts
        let length = text.length
        var longest = 0
        for i in starts.indices {
            let start = starts[i]
            var end = i + 1 < starts.count ? starts[i + 1] : length
            // Only lines whose span could beat the current maximum need their terminator checked.
            guard end - start > longest else { continue }
            if end > start, text.character(at: end - 1) == 0x0A { end -= 1 }
            if end > start, text.character(at: end - 1) == 0x0D { end -= 1 }
            longest = max(longest, end - start)
        }
        return longest
    }

    public static func exceedsLimit(_ text: NSString, index: LineIndex) -> Bool {
        longest(in: text, index: index) > limit
    }

    /// A line longer than this (UTF-16 units) that holds right-to-left text isn't displayed: TextKit 1
    /// lays such a line out in time that grows faster than its length (pure Hebrew or Arabic, wrap
    /// off, Release: 40,000 characters about 0.9 s, 50,000 about 1.3 s, 100,000 about 6 s, 250,000
    /// about 53 s; docs/perf.md), all on the main thread with no way to stop it.
    public static let rightToLeftLimit = 40_000

    /// Length of the longest line over `limit` that holds right-to-left text (`TextDirection`), or
    /// nil when there is none and the text can be displayed. Terminators excluded, as in `longest`.
    /// Only lines over `limit` are scanned for right-to-left characters.
    public static func overlongRightToLeftLine(in text: NSString, index: LineIndex,
                                               limit: Int = rightToLeftLimit) -> Int? {
        let starts = index.lineStarts
        let length = text.length
        var found: Int?
        for i in starts.indices {
            let start = starts[i]
            var end = i + 1 < starts.count ? starts[i + 1] : length
            guard end - start > max(limit, found ?? 0) else { continue }
            if end > start, text.character(at: end - 1) == 0x0A { end -= 1 }
            if end > start, text.character(at: end - 1) == 0x0D { end -= 1 }
            let lineLength = end - start
            guard lineLength > max(limit, found ?? 0),
                  TextDirection.containsRightToLeft(text, range: NSRange(location: start, length: lineLength))
            else { continue }
            found = lineLength
        }
        return found
    }

    /// The same, for a text without an index yet (off the main thread, before it is installed). A
    /// text no longer than the limit, or with no right-to-left character at all, needs no index.
    public static func overlongRightToLeftLine(in text: NSString, limit: Int = rightToLeftLimit) -> Int? {
        guard text.length > limit,
              TextDirection.containsRightToLeft(text, range: NSRange(location: 0, length: text.length))
        else { return nil }
        return overlongRightToLeftLine(in: text, index: LineIndex(text: text), limit: limit)
    }

    /// The same, for a text just read (off the main thread, before it goes near an editor): a text
    /// too short for such a line, or without right-to-left text (the fast UTF-8 check), costs no
    /// more than that check.
    public static func overlongRightToLeftLine(in text: String, limit: Int = rightToLeftLimit) -> Int? {
        // UTF-16 never has more units than UTF-8 has bytes; `utf8.count` is O(1) for a native string.
        guard text.utf8.count > limit, TextDirection.containsRightToLeft(text) else { return nil }
        return overlongRightToLeftLine(in: text as NSString, limit: limit)
    }

    /// Shown in place of the editor, and in the status bar, for such a text.
    public static func rightToLeftMessage(length: Int) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.numberStyle = .decimal
        let count = formatter.string(from: NSNumber(value: length)) ?? String(length)
        return "This file has a right-to-left line of \(count) characters, which macOS can’t lay out quickly. "
            + "Texy won’t display it."
    }
}

/// What a whole-text replacement (a reload, or the undo or redo of one) does to whether a tab's text
/// is displayed. The current state is the tab's `rightToLeftLineLength`; the new one is computed
/// from the text about to go into the storage, so it is right whatever the undo stack holds.
public enum RightToLeftTransition: Equatable, Sendable {
    /// Before the replace: take the editor down (or keep it down) and show the notice for `length`.
    case hide(length: Int)
    /// After the replace: the text can be displayed again, so give the tab its editor back.
    case show
    /// Nothing to do: displayable before and after, or hidden with the same notice.
    case unchanged

    public static func decide(current: Int?, new: Int?) -> RightToLeftTransition {
        switch (current, new) {
        case let (current, new?): current == new ? .unchanged : .hide(length: new)
        case (_?, nil): .show
        case (nil, nil): .unchanged
        }
    }

    /// `new` is the text about to replace the tab's whole text.
    public static func decide(current: Int?, newText: NSString,
                              limit: Int = LongLines.rightToLeftLimit) -> RightToLeftTransition {
        decide(current: current, new: LongLines.overlongRightToLeftLine(in: newText, limit: limit))
    }
}

// MARK: Selection

public enum SelectionClamp {
    /// `range` limited to a text of `length` UTF-16 units.
    public static func clamp(_ range: NSRange, length: Int) -> NSRange {
        let location = min(max(range.location, 0), length)
        return NSRange(location: location, length: min(max(range.length, 0), length - location))
    }
}
