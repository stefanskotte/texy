import Foundation

/// Why the agent can't start on the current editor state.
public enum AgentTargetRefusal: Error, Equatable, Sendable {
    case loading
    case empty
    case multipleSelections

    public var message: String {
        switch self {
        case .loading: return "Wait until the document has finished loading."
        case .empty: return "Nothing to transform: the document is empty."
        case .multipleSelections: return "The agent works on one selection at a time."
        }
    }
}

/// What one agent run transforms: the selection, or the whole document when nothing is selected.
/// Captured when the run starts; `AgentApplyPlan` checks it again before the result is applied.
public struct AgentTarget: Equatable, Sendable {
    /// UTF-16 range in the document.
    public let range: NSRange
    public let original: String
    public let isSelection: Bool
    /// The document's UTF-16 length when the run started.
    public let documentLength: Int
    public let lineCount: Int

    public func context(fileName: String?) -> AgentContext {
        AgentContext(fileName: fileName, isSelection: isSelection, lineCount: lineCount)
    }

    /// The selection if one range is non-empty, else the whole document. Several non-empty ranges
    /// (a column or ⌘-drag selection) are refused rather than guessed at.
    public static func pick(text: NSString, selections: [NSRange], isLoading: Bool) -> Result<AgentTarget, AgentTargetRefusal> {
        guard !isLoading else { return .failure(.loading) }
        let length = text.length
        let clamped = selections.map { r -> NSRange in
            let location = min(max(r.location, 0), length)
            return NSRange(location: location, length: min(r.length, length - location))
        }
        let nonEmpty = clamped.filter { $0.length > 0 }
        guard nonEmpty.count <= 1 else { return .failure(.multipleSelections) }
        let range = nonEmpty.first ?? NSRange(location: 0, length: length)
        guard range.length > 0 else { return .failure(.empty) }
        return .success(AgentTarget(range: range, original: text.substring(with: range), isSelection: !nonEmpty.isEmpty,
                                    documentLength: length, lineCount: lineCount(text, in: range)))
    }

    /// Lines in `range`: LF, CR and CRLF each end one line; a final line without a break counts too.
    static func lineCount(_ text: NSString, in range: NSRange) -> Int {
        var lines = 0
        var i = range.location
        let end = NSMaxRange(range)
        var lastWasBreak = false
        while i < end {
            let c = text.character(at: i)
            if c == 0x0A || c == 0x0D {
                lines += 1
                lastWasBreak = true
                if c == 0x0D, i + 1 < end, text.character(at: i + 1) == 0x0A { i += 1 }
            } else {
                lastWasBreak = false
            }
            i += 1
        }
        return range.length > 0 && !lastWasBreak ? lines + 1 : lines
    }
}

/// How a finished run's result goes into the document.
public enum AgentApplyPlan: Equatable, Sendable {
    /// One replacement (one undo step), then select `selection`.
    case replace(range: NSRange, replacement: String, selection: NSRange)
    /// The result equals the target: nothing to do, no undo step.
    case unchanged
    /// The document changed since the run started (a reload, a revert): nothing is applied.
    case targetChanged

    /// The model's output uses LF. Single-style documents hold LF in memory (their style is applied
    /// on save), so any stray CR in the output is normalized to LF. A mixed document is kept byte-exact:
    /// only the target changes, and the output takes the target's dominant ending
    /// (`AgentLineEndings.dominant`). The caller then re-detects the document's ending
    /// (`AgentLineEndings.afterApply`).
    public static func make(target: AgentTarget, current: NSString, result: String, lineEnding: LineEnding) -> AgentApplyPlan {
        let range = target.range
        guard current.length == target.documentLength, NSMaxRange(range) <= current.length,
              current.compare(target.original, options: .literal, range: range) == .orderedSame else {
            return .targetChanged
        }
        let replacement: String
        if lineEnding == .mixed {
            replacement = LineEnding.convert(result, to: AgentLineEndings.dominant(in: target.original))
        } else {
            replacement = result.contains("\r") ? LineEnding.convert(result, to: .lf) : result
        }
        if (replacement as NSString).isEqual(to: target.original) { return .unchanged }
        let length = (replacement as NSString).length
        return .replace(range: range, replacement: replacement, selection: NSRange(location: range.location, length: length))
    }
}

/// The document's line ending after an agent result went into a mixed document.
public struct AgentLineEndingFix: Equatable, Sendable {
    public let ending: LineEnding
    /// The whole document with LF breaks, when it became CRLF- or CR-only: single-style documents
    /// hold LF in memory and get their style on save. Nil when no rewrite is needed.
    public let normalized: String?
    /// The applied result's selection in the (possibly normalized) document.
    public let selection: NSRange

    public init(ending: LineEnding, normalized: String?, selection: NSRange) {
        self.ending = ending
        self.normalized = normalized
        self.selection = selection
    }
}

public enum AgentLineEndings {
    /// The most common break style in `text`. Ties, and text without breaks, give LF.
    public static func dominant(in text: String) -> LineEnding {
        var lf = 0, crlf = 0, cr = 0
        var previousCR = false
        for byte in text.utf8 {
            if previousCR {
                previousCR = false
                if byte == 0x0A { crlf += 1; continue }
                cr += 1
            }
            if byte == 0x0D { previousCR = true } else if byte == 0x0A { lf += 1 }
        }
        if previousCR { cr += 1 }
        if crlf > lf, crlf > cr { return .crlf }
        if cr > lf, cr > crlf { return .cr }
        return .lf
    }

    /// Re-detects the ending of a mixed document after a result was applied (O(document), once per
    /// apply). If it is now CRLF- or CR-only, the text is rewritten with LF and `selection` moved to match.
    public static func afterApply(document: String, selection: NSRange) -> AgentLineEndingFix {
        let ending = LineEnding.detect(in: document)
        guard ending == .crlf || ending == .cr else {
            return AgentLineEndingFix(ending: ending, normalized: nil, selection: selection)
        }
        let ns = document as NSString
        let lf = LineEnding.convert(document, to: .lf)
        let location = min(selection.location, ns.length)
        let prefix = LineEnding.convert(ns.substring(to: location), to: .lf) as NSString
        let selected = LineEnding.convert(ns.substring(with: NSRange(location: location,
                                          length: min(selection.length, ns.length - location))), to: .lf) as NSString
        let total = (lf as NSString).length
        let start = min(prefix.length, total)
        return AgentLineEndingFix(ending: ending, normalized: lf,
                                  selection: NSRange(location: start, length: min(selected.length, total - start)))
    }
}

public enum AgentLimits {
    /// The output budget for a run. `AgentRun` (size guard) and `ClaudeProvider` (`max_tokens`) both
    /// use this, so they always agree.
    public static func maxOutputTokens(_ settings: AgentSettings) -> Int {
        settings.maxTokens ?? ModelCatalog.info(settings.model)?.maxOutputTokens ?? ModelCatalog.unknownMaxOutputTokens
    }
}

public enum AgentHistoryPolicy {
    /// Every instruction that ran is kept, whatever the outcome, so a rate-limited, cancelled or
    /// too-large run can be recalled with ↑ and retried. A run that never had a key isn't recorded:
    /// the key sheet runs it again once a key is saved.
    public static func shouldRecord(_ state: AgentRun.State) -> Bool {
        switch state {
        case .succeeded: return true
        case .failed(.missingAPIKey): return false
        case .failed: return true
        case .idle, .streaming: return false
        }
    }

    /// Errors the "Set API Key…" button is offered for.
    public static func offersSetAPIKey(_ error: AgentError) -> Bool {
        switch error {
        case .missingAPIKey: return true
        case let .http(status, _, _): return status == 401
        default: return false
        }
    }
}

public enum AgentText {
    public static func undoActionName(_ instruction: String) -> String {
        "Agent: " + String(instruction.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
    }

    /// Status-bar label while a run is in flight.
    public static func status(previewBytes: Int) -> String {
        previewBytes == 0 ? "Agent: thinking…" : "Agent: streaming… \((previewBytes + 1023) / 1024) KB"
    }

    public static func previewHeader(model: String, isSelection: Bool) -> String {
        "Claude · \(model) — rewriting \(isSelection ? "selection" : "document")… Esc to cancel"
    }

    public static func modelName(_ id: String) -> String { ModelCatalog.info(id)?.displayName ?? id }

    public static let targetChanged =
        "The text changed while Claude was working, so nothing was applied. Copy the result, or press Esc."
    public static let noChanges = "Claude returned the text unchanged."

    public static func lineEndingMessage(_ ending: LineEnding) -> String {
        let name: String
        switch ending {
        case .crlf: name = "CRLF"
        case .cr: name = "CR"
        case .lf, .mixed: name = "LF"
        }
        return "Agent result uses \(name) line endings"
    }
}

/// ↑/↓ through the history in the agent bar. ↑ from the draft saves it; ↓ past the newest entry
/// brings it back.
public struct AgentHistoryCursor {
    private let items: [String]
    private var index: Int?
    private var draft = ""

    public init(items: [String]) { self.items = items }

    public mutating func older(current: String) -> String? {
        guard let index else {
            guard !items.isEmpty else { return nil }
            draft = current
            self.index = 0
            return items[0]
        }
        guard index + 1 < items.count else { return nil }
        self.index = index + 1
        return items[index + 1]
    }

    public mutating func newer() -> String? {
        guard let index else { return nil }
        if index == 0 {
            self.index = nil
            return draft
        }
        self.index = index - 1
        return items[index - 1]
    }
}
