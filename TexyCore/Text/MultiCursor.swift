import Foundation

/// One caret or selection. Offsets are UTF-16 units. `head` is the end that moves.
public struct Caret: Equatable, Sendable {
    public var anchor: Int
    public var head: Int
    /// Column to return to on vertical moves; nil until a vertical move sets it.
    public var goalColumn: Int?
    /// Virtual space: display columns past the line's end where the caret stands (an empty caret at its
    /// line's content end only). Typing or pasting there first inserts this many spaces. 0 almost always.
    public var pad: Int = 0

    public init(_ offset: Int) {
        self.anchor = offset
        self.head = offset
        self.goalColumn = nil
    }

    public init(anchor: Int, head: Int, pad: Int = 0) {
        self.anchor = anchor
        self.head = head
        self.goalColumn = nil
        self.pad = pad
    }

    public var range: NSRange {
        let lo = min(anchor, head)
        return NSRange(location: lo, length: max(anchor, head) - lo)
    }

    public var isEmpty: Bool { anchor == head }
}

/// A sorted, non-overlapping set of carets with one primary.
public struct CaretSet: Equatable, Sendable {
    public static let limit = 10_000

    public private(set) var carets: [Caret]
    /// Index of the primary caret (the last one added) in `carets`.
    public private(set) var primary: Int
    /// The primary's selection came from expanding an empty caret to its word (⌘D, ⌃⌘G): adding
    /// matches then takes whole words only. Kept by `adding`; any set built anew (moves, edits) drops it.
    public var wholeWord: Bool = false

    /// Sorts and merges `carets`. `primary` indexes the input array. Returns nil when the input is empty,
    /// `primary` is out of range, or there are more than `limit` carets.
    public init?(_ carets: [Caret], primary: Int) {
        guard !carets.isEmpty, carets.count <= Self.limit, carets.indices.contains(primary) else { return nil }
        let order = carets.indices.sorted { a, b in
            let ra = carets[a].range, rb = carets[b].range
            if ra.location != rb.location { return ra.location < rb.location }
            if ra.length != rb.length { return ra.length < rb.length }
            return a < b
        }
        var merged: [Caret] = []
        merged.reserveCapacity(carets.count)
        var newPrimary = 0
        for i in order {
            let next = carets[i]
            if let last = merged.last, Self.shouldMerge(last, next) {
                merged[merged.count - 1] = Self.merge(last, next)
            } else {
                merged.append(next)
            }
            if i == primary { newPrimary = merged.count - 1 }
        }
        self.carets = merged
        self.primary = newPrimary
    }

    public var primaryCaret: Caret { carets[primary] }

    /// Adds `caret` as the new primary. Returns nil when the set is at the limit.
    public func adding(_ caret: Caret) -> CaretSet? {
        var grown = CaretSet(carets + [caret], primary: carets.count)
        grown?.wholeWord = wholeWord
        return grown
    }

    /// For an edit made outside the model: `range` was replaced by text that changed the length by
    /// `changeInLength`. Offsets after the edit shift; offsets inside it move to its new end. A caret
    /// keeps its pad only while it is still at its line's content end in `doc` (the text after the
    /// edit); without `doc`, pads drop.
    public func shiftedForEdit(at range: NSRange, changeInLength: Int, in doc: NSString? = nil) -> CaretSet {
        let end = NSMaxRange(range)
        func map(_ o: Int) -> Int {
            if o < range.location { return o }
            return max(end + changeInLength, range.location) + (o > end ? o - end : 0)
        }
        var moved = carets
        for i in moved.indices {
            moved[i].anchor = map(moved[i].anchor)
            moved[i].head = map(moved[i].head)
            if moved[i].pad > 0, !(doc.map { LineCommands.contentEnd(in: $0, from: moved[i].head) == moved[i].head } ?? false) {
                moved[i].pad = 0
            }
        }
        return CaretSet(moved, primary: primary)!
    }

    // MARK: Merging

    /// `a` sorts before `b`. Selections merge when they overlap; an empty caret also merges when it
    /// touches the other's edge. Two selections that only touch stay apart.
    private static func shouldMerge(_ a: Caret, _ b: Caret) -> Bool {
        let ra = a.range, rb = b.range
        if rb.location < NSMaxRange(ra) { return true }
        return rb.location == NSMaxRange(ra) && (a.isEmpty || b.isEmpty)
    }

    private static func merge(_ a: Caret, _ b: Caret) -> Caret {
        let lo = min(a.range.location, b.range.location)
        let hi = max(NSMaxRange(a.range), NSMaxRange(b.range))
        // The later caret decides the direction, unless it is empty and so has none.
        let direction = b.isEmpty ? a : b
        var out = direction.head < direction.anchor ? Caret(anchor: hi, head: lo) : Caret(anchor: lo, head: hi)
        out.goalColumn = b.goalColumn
        // Two empty carets at one place (⌥-click twice past a line's end): the later one's pad.
        out.pad = out.isEmpty ? b.pad : 0
        return out
    }
}

public struct Replacement: Equatable, Sendable {
    public var range: NSRange
    public var string: String

    public init(range: NSRange, string: String) {
        self.range = range
        self.string = string
    }
}

public struct MultiEdit: Equatable, Sendable {
    /// Ascending, non-overlapping, in original-text coordinates.
    public var replacements: [Replacement]
    /// In post-edit coordinates.
    public var carets: CaretSet

    public init(replacements: [Replacement], carets: CaretSet) {
        self.replacements = replacements
        self.carets = carets
    }
}

public enum MultiCursor {
    /// Replaces every selection with `text`, or inserts it at every empty caret.
    public static func insert(_ text: String, at set: CaretSet, in doc: NSString) -> MultiEdit {
        replacing(set, with: Array(repeating: text, count: set.carets.count))
    }

    /// Pastes `clip`. When it has exactly one line per caret, each caret gets its own line; otherwise
    /// every caret gets the whole clip.
    /// The most UTF-16 units one paste may insert, summed over the carets (64 Mi).
    public static let pasteLimit = 64 * 1024 * 1024

    /// Nil (the app beeps) when the text inserted at all carets together would pass `pasteLimit`.
    public static func paste(_ clip: String, at set: CaretSet, in doc: NSString) -> MultiEdit? {
        let lines = splitLines(clip)
        if set.carets.count > 1, lines.count == set.carets.count {
            // Each line is shorter than the clip, so this sum stays below the cap's check below.
            let total = lines.reduce(0) { $0 + ($1 as NSString).length }
            return total > pasteLimit ? nil : replacing(set, with: lines)
        }
        // Divided rather than multiplied, so a huge clip cannot overflow.
        guard (clip as NSString).length <= pasteLimit / set.carets.count else { return nil }
        return insert(clip, at: set, in: doc)
    }

    /// In virtual space (an empty caret with pad) the caret moves one column left instead, with no
    /// text change. Nil when nothing would be deleted and no caret is in virtual space.
    public static func deleteBackward(at set: CaretSet, in doc: NSString) -> MultiEdit? {
        deleting(set, pad: { $0.pad - 1 }) { caret in
            let r = caret.range
            if r.length > 0 || r.location == 0 || caret.pad > 0 { return r }
            let start = unitStart(before: r.location, in: doc)
            return NSRange(location: start, length: r.location - start)
        }
    }

    /// In virtual space the caret leaves it (pad 0), with no text change.
    public static func deleteForward(at set: CaretSet, in doc: NSString) -> MultiEdit? {
        deleting(set, pad: { _ in 0 }) { caret in
            let r = caret.range
            if r.length > 0 || r.location >= doc.length || caret.pad > 0 { return r }
            let end = unitEnd(after: r.location, in: doc)
            return NSRange(location: r.location, length: end - r.location)
        }
    }

    /// ⌥⌫, ⌥⌦, ⌘⌫, ⌃K: a selection deletes itself; an empty caret deletes from its head to where `motion`
    /// would take it. At a line's edge, `.lineStart` and `.lineEnd` take the line break instead (as
    /// NSTextView's ⌘⌫ and ⌃K do), so the lines join. A caret in virtual space only leaves it (pad 0).
    /// Nil when nothing would be deleted and no caret is in virtual space.
    public static func deleteTo(_ motion: CaretMotion, at set: CaretSet, in doc: NSString) -> MultiEdit? {
        deleting(set, pad: { _ in 0 }) { caret in
            if !caret.isEmpty || caret.pad > 0 { return caret.range }
            let head = caret.head
            var target = moving(caret, motion, extend: true, in: doc).head
            if target == head {
                if motion == .lineStart, head > 0 { target = unitStart(before: head, in: doc) }
                if motion == .lineEnd, head < doc.length { target = unitEnd(after: head, in: doc) }
            }
            return NSRange(location: min(head, target), length: abs(target - head))
        }
    }

    /// Pads the line of every caret in virtual space out to its column (spaces at its content end), with
    /// the caret after them; other carets keep their selections, shifted. Nil when no caret is padded.
    /// (Composing at a padded primary: the padding goes in first, then the marked text.)
    public static func applyingPads(_ set: CaretSet, in doc: NSString) -> MultiEdit? {
        guard set.carets.contains(where: { $0.pad > 0 }) else { return nil }
        var replacements: [Replacement] = []
        var carets: [Caret] = []
        carets.reserveCapacity(set.carets.count)
        var delta = 0
        for caret in set.carets {
            if caret.pad > 0 {
                replacements.append(Replacement(range: NSRange(location: caret.head, length: 0),
                                                string: String(repeating: " ", count: caret.pad)))
                delta += caret.pad
                carets.append(Caret(caret.head + delta))
            } else {
                carets.append(Caret(anchor: caret.anchor + delta, head: caret.head + delta))
            }
        }
        return MultiEdit(replacements: replacements, carets: CaretSet(carets, primary: set.primary)!)
    }

    /// The selections joined by `lineBreak`, or nil when none has text.
    public static func copyText(at set: CaretSet, in doc: NSString, lineBreak: String) -> String? {
        let parts = set.carets.filter { !$0.isEmpty }.map { doc.substring(with: $0.range) }
        return parts.isEmpty ? nil : parts.joined(separator: lineBreak)
    }

    // MARK: Helpers

    private static func replacing(_ set: CaretSet, with strings: [String]) -> MultiEdit {
        var replacements: [Replacement] = []
        var carets: [Caret] = []
        replacements.reserveCapacity(strings.count)
        carets.reserveCapacity(strings.count)
        var delta = 0
        for (caret, text) in zip(set.carets, strings) {
            let r = caret.range
            // Virtual space: pad the line out to the caret's column first. Not for an empty insert (Cut),
            // nor for text starting with a line break (Return): that would leave trailing spaces.
            // (By scalar: "\r\n" is one Character, which `hasPrefix("\r")` would not match.)
            let first = text.unicodeScalars.first
            let pads = caret.pad > 0 && first != nil && first != "\n" && first != "\r"
            let string = pads ? String(repeating: " ", count: caret.pad) + text : text
            replacements.append(Replacement(range: r, string: string))
            let length = (string as NSString).length
            carets.append(Caret(r.location + delta + length))
            delta += length - r.length
        }
        return MultiEdit(replacements: replacements, carets: CaretSet(carets, primary: set.primary)!)
    }

    /// Deletes the range `target` gives for each caret. A caret in virtual space (pad > 0) gets the pad
    /// `pad` gives, kept only while the line break after it survives. Nil when nothing would be
    /// deleted and no caret is in virtual space.
    private static func deleting(_ set: CaretSet, pad: (Caret) -> Int, target: (Caret) -> NSRange) -> MultiEdit? {
        let targets = set.carets.map(target)
        let padded = set.carets.contains { $0.pad > 0 }
        var merged: [NSRange] = []
        for r in targets where r.length > 0 {
            if let last = merged.last, r.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSRange(location: last.location,
                                                   length: max(NSMaxRange(last), NSMaxRange(r)) - last.location)
            } else {
                merged.append(r)
            }
        }
        guard !merged.isEmpty || padded else { return nil }
        // Both lists are ascending, so one sweep maps each caret to its post-edit offset.
        var carets: [Caret] = []
        carets.reserveCapacity(targets.count)
        var j = 0
        var removedBefore = 0
        for (caret, r) in zip(set.carets, targets) {
            while j < merged.count, NSMaxRange(merged[j]) <= r.location {
                removedBefore += merged[j].length
                j += 1
            }
            var offset = r.location - removedBefore
            if j < merged.count, merged[j].location < r.location { offset -= r.location - merged[j].location }
            var out = Caret(offset)
            // Still at its line's content end only if no deletion takes the line break after it.
            if caret.pad > 0, !(j < merged.count && merged[j].location <= r.location) { out.pad = max(pad(caret), 0) }
            carets.append(out)
        }
        return MultiEdit(replacements: merged.map { Replacement(range: $0, string: "") },
                         carets: CaretSet(carets, primary: set.primary)!)
    }

    /// Start of the character (CRLF, composed sequence) that ends at `offset` (> 0).
    private static func unitStart(before offset: Int, in doc: NSString) -> Int {
        if offset >= 2, doc.character(at: offset - 1) == 0x0A, doc.character(at: offset - 2) == 0x0D {
            return offset - 2
        }
        return doc.rangeOfComposedCharacterSequence(at: offset - 1).location
    }

    /// End of the character (CRLF, composed sequence) that starts at `offset` (< length).
    private static func unitEnd(after offset: Int, in doc: NSString) -> Int {
        if offset + 1 < doc.length, doc.character(at: offset) == 0x0D, doc.character(at: offset + 1) == 0x0A {
            return offset + 2
        }
        return NSMaxRange(doc.rangeOfComposedCharacterSequence(at: offset))
    }

    /// Lines of `clip` split on LF, CR and CRLF. One trailing line break does not start a new line.
    private static func splitLines(_ clip: String) -> [String] {
        let ns = clip as NSString
        var lines: [String] = []
        var start = 0
        var i = 0
        while i < ns.length {
            let c = ns.character(at: i)
            if c == 0x0A || c == 0x0D {
                lines.append(ns.substring(with: NSRange(location: start, length: i - start)))
                if c == 0x0D, i + 1 < ns.length, ns.character(at: i + 1) == 0x0A { i += 1 }
                start = i + 1
            }
            i += 1
        }
        if start < ns.length || lines.isEmpty { lines.append(ns.substring(from: start)) }
        return lines
    }
}

public enum CaretMotion: Sendable {
    case left, right, up, down, wordLeft, wordRight, lineStart, lineEnd, documentStart, documentEnd
}

extension MultiCursor {
    /// Moves every caret. With `extend` only the head moves. Vertical moves keep a goal column.
    /// Cost is proportional to the carets and the lines they touch.
    public static func move(_ set: CaretSet, _ motion: CaretMotion, extend: Bool, in doc: NSString) -> CaretSet {
        let moved = set.carets.map { moving($0, motion, extend: extend, in: doc) }
        return CaretSet(moved, primary: set.primary)!
    }

    /// In virtual space ← moves one column left; every other motion leaves it first (the caret is at its
    /// line's content end), then moves as usual.
    private static func moving(_ caret: Caret, _ motion: CaretMotion, extend: Bool, in doc: NSString) -> Caret {
        if motion == .left, caret.pad > 0 {
            return Caret(anchor: caret.anchor, head: caret.head, pad: caret.pad - 1)
        }
        var goal: Int?
        var head = caret.head
        switch motion {
        case .left:
            if !extend, !caret.isEmpty { head = caret.range.location }
            else if head > 0 { head = unitStart(before: head, in: doc) }
        case .right:
            if !extend, !caret.isEmpty { head = NSMaxRange(caret.range) }
            else if head < doc.length { head = unitEnd(after: head, in: doc) }
        case .up, .down:
            let column = caret.goalColumn ?? head - LineCommands.lineStart(in: doc, at: head)
            goal = column
            if let target = verticalTarget(from: head, column: column, up: motion == .up, in: doc) {
                head = target
            } else {
                head = motion == .up ? 0 : doc.length
                goal = nil
            }
        case .wordLeft:
            while head > 0 {
                let s = unitStart(before: head, in: doc)
                if isWord(at: s, in: doc) { break }
                head = s
            }
            while head > 0 {
                let s = unitStart(before: head, in: doc)
                if !isWord(at: s, in: doc) { break }
                head = s
            }
        case .wordRight:
            while head < doc.length, !isWord(at: head, in: doc) { head = unitEnd(after: head, in: doc) }
            while head < doc.length, isWord(at: head, in: doc) { head = unitEnd(after: head, in: doc) }
        case .lineStart:
            head = LineCommands.lineStart(in: doc, at: head)
        case .lineEnd:
            head = LineCommands.contentEnd(in: doc, from: head)
        case .documentStart:
            head = 0
        case .documentEnd:
            head = doc.length
        }
        var out = extend ? Caret(anchor: caret.anchor, head: head) : Caret(head)
        out.goalColumn = goal
        return out
    }

    /// Offset at `column` on the line above or below the line holding `head`, or nil on the first or last line.
    private static func verticalTarget(from head: Int, column: Int, up: Bool, in doc: NSString) -> Int? {
        if up {
            let start = LineCommands.lineStart(in: doc, at: head)
            if start == 0 { return nil }
            return clamped(LineCommands.previousLineStart(in: doc, before: start), column, in: doc)
        }
        let next = LineCommands.lineEnd(in: doc, from: head)
        if next >= doc.length, LineCommands.contentEnd(in: doc, from: head) >= doc.length { return nil }
        return clamped(next, column, in: doc)
    }

    /// `lineStart + column`, limited to the line's content and snapped down to a character boundary.
    private static func clamped(_ lineStart: Int, _ column: Int, in doc: NSString) -> Int {
        let end = LineCommands.contentEnd(in: doc, from: lineStart)
        let target = min(lineStart + column, end)
        return target < doc.length ? doc.rangeOfComposedCharacterSequence(at: target).location : target
    }

    /// Whether the character starting at `offset` is a letter, digit or "_".
    private static func isWord(at offset: Int, in doc: NSString) -> Bool {
        let range = doc.rangeOfComposedCharacterSequence(at: offset)
        guard let scalar = doc.substring(with: range).unicodeScalars.first else { return false }
        return scalar == "_" || CharacterSet.alphanumerics.contains(scalar)
    }
}

// MARK: Adding carets

extension MultiCursor {
    /// Cmd-D. An empty primary caret selects its word (and sets `wholeWord`). Otherwise adds the next
    /// occurrence of the primary's text, searching forward from the last caret and wrapping once; with
    /// `wholeWord` only occurrences that are whole words count. Nil when nothing new is found.
    public static func addNextMatch(_ set: CaretSet, in doc: NSString) -> CaretSet? {
        let primary = set.primaryCaret
        if primary.isEmpty { return selectingWord(of: set, in: doc) }
        guard set.carets.count < CaretSet.limit else { return nil }
        let needle = doc.substring(with: primary.range)
        let length = (needle as NSString).length
        let from = NSMaxRange(set.carets[set.carets.count - 1].range)
        // Forward to the end, then wrap: matches may start before `from` but must not pass it by more
        // than they overlap the last caret.
        let phases = [NSRange(location: from, length: doc.length - from),
                      NSRange(location: 0, length: min(doc.length, from + length - 1))]
        for phase in phases {
            var searchStart = phase.location
            while searchStart < NSMaxRange(phase) {
                let found = doc.range(of: needle, options: .literal,
                                      range: NSRange(location: searchStart, length: NSMaxRange(phase) - searchStart))
                if found.location == NSNotFound { break }
                if let blocker = caretOverlapping(found, in: set) {
                    searchStart = max(found.location + 1, NSMaxRange(blocker.range))
                    continue
                }
                if set.wholeWord, !isWholeWord(found, in: doc) {
                    searchStart = found.location + 1
                    continue
                }
                return set.adding(Caret(anchor: found.location, head: NSMaxRange(found)))
            }
        }
        return nil
    }

    /// The set with its empty primary replaced by the word under or next to it. Nil with no word.
    private static func selectingWord(of set: CaretSet, in doc: NSString) -> CaretSet? {
        guard let word = wordRange(at: set.primaryCaret.head, in: doc) else { return nil }
        var carets = set.carets
        carets[set.primary] = Caret(anchor: word.location, head: NSMaxRange(word))
        var out = CaretSet(carets, primary: set.primary)
        out?.wholeWord = true
        return out
    }

    /// Select All Matches. An empty primary first takes its word (nil with no word). Then every literal,
    /// case-sensitive, non-overlapping match of the primary's text in the whole document joins the
    /// existing carets; with `wholeWord` (set by taking the word) only matches that are whole words. When the primary was empty and nothing else matches, the word-selected set is
    /// returned. Nil when a non-empty primary finds nothing new, or when the result would pass the limit.
    public static func selectAllMatches(_ set: CaretSet, in doc: NSString) -> CaretSet? {
        var base = set
        let expanded = set.primaryCaret.isEmpty
        if expanded {
            guard let selected = selectingWord(of: set, in: doc) else { return nil }
            base = selected
        }
        let needle = doc.substring(with: base.primaryCaret.range)
        guard !needle.isEmpty else { return nil }
        var carets = base.carets
        var added = 0
        var searchStart = 0
        while searchStart < doc.length {
            let found = doc.range(of: needle, options: .literal,
                                  range: NSRange(location: searchStart, length: doc.length - searchStart))
            if found.location == NSNotFound { break }
            if let blocker = caretOverlapping(found, in: base) {
                searchStart = max(found.location + 1, NSMaxRange(blocker.range))
                continue
            }
            if base.wholeWord, !isWholeWord(found, in: doc) {
                searchStart = found.location + 1
                continue
            }
            carets.append(Caret(anchor: found.location, head: NSMaxRange(found)))
            added += 1
            if carets.count > CaretSet.limit { return nil }
            searchStart = NSMaxRange(found)
        }
        guard added > 0 else { return expanded ? base : nil }
        var out = CaretSet(carets, primary: base.primary)
        out?.wholeWord = base.wholeWord
        return out
    }

    /// ⌃⌘G with the find bar open: a selection on every non-empty find match. Nil when there is none
    /// or there are more than the limit.
    public static func selectingMatches(_ matches: [NSRange]) -> CaretSet? {
        let carets = matches.filter { $0.length > 0 }.map { Caret(anchor: $0.location, head: NSMaxRange($0)) }
        guard !carets.isEmpty else { return nil }
        return CaretSet(carets, primary: 0)
    }

    /// ⌘D with the find bar open: adds the next non-empty find match after the last caret, wrapping,
    /// skipping matches that overlap a caret. When the only selection isn't a match itself, it is
    /// replaced by the next match instead (a first ⌘D from a caret selects a match). Nil when no match
    /// can be added.
    public static func addingNextMatch(_ set: CaretSet, from matches: [NSRange]) -> CaretSet? {
        let candidates = matches.filter { $0.length > 0 }
        guard !candidates.isEmpty else { return nil }
        let last = set.carets[set.carets.count - 1].range
        if set.carets.count == 1, !candidates.contains(last) {
            let next = candidates.first { $0.location >= last.location } ?? candidates[0]
            return CaretSet([Caret(anchor: next.location, head: NSMaxRange(next))], primary: 0)
        }
        guard set.carets.count < CaretSet.limit else { return nil }
        let from = NSMaxRange(last)
        let start = candidates.firstIndex { $0.location >= from } ?? candidates.count
        for k in 0..<candidates.count {
            let m = candidates[(start + k) % candidates.count]
            if caretOverlapping(m, in: set) != nil { continue }
            return set.adding(Caret(anchor: m.location, head: NSMaxRange(m)))
        }
        return nil
    }

    /// For each selection, an empty caret at the end of every line it touches (at the selection's end on
    /// the last one). Empty carets stay. Nil when the result would pass the limit.
    public static func splitIntoLines(_ set: CaretSet, in doc: NSString) -> CaretSet? {
        var out: [Caret] = []
        var primary = 0
        for (index, caret) in set.carets.enumerated() {
            if caret.isEmpty {
                out.append(Caret(caret.head))
            } else {
                let r = caret.range
                var start = LineCommands.lineStart(in: doc, at: r.location)
                while true {
                    let end = LineCommands.contentEnd(in: doc, from: start)
                    if end >= NSMaxRange(r) { out.append(Caret(NSMaxRange(r))); break }
                    out.append(Caret(max(end, r.location)))
                    start = LineCommands.lineEnd(in: doc, from: start)
                    if start >= NSMaxRange(r) { break }
                    if out.count > CaretSet.limit { return nil }
                }
            }
            if out.count > CaretSet.limit { return nil }
            if index == set.primary { primary = out.count - 1 }
        }
        return CaretSet(out, primary: primary)
    }

    /// Alt-Cmd-Up/Down. Adds an empty caret above the topmost or below the bottommost caret, at the
    /// primary's column. Nil on the first or last line, or at the limit.
    public static func addVertical(_ set: CaretSet, up: Bool, in doc: NSString) -> CaretSet? {
        guard set.carets.count < CaretSet.limit else { return nil }
        let primary = set.primaryCaret
        let column = primary.goalColumn ?? primary.head - LineCommands.lineStart(in: doc, at: primary.head)
        let edge = up ? set.carets[0] : set.carets[set.carets.count - 1]
        var from = up ? edge.range.location : max(NSMaxRange(edge.range) - (edge.isEmpty ? 0 : 1), 0)
        // A caret that merges into an existing one adds nothing, so keep stepping until one is added.
        while let target = verticalTarget(from: from, column: column, up: up, in: doc) {
            var caret = Caret(target)
            caret.goalColumn = column
            guard let grown = set.adding(caret) else { return nil }
            if grown.carets.count > set.carets.count { return grown }
            from = target
        }
        return nil
    }

    /// Alt-drag. One caret per line from the anchor's line to the head's line, covering the display columns
    /// `anchorColumn`...`headColumn`: a tab advances to the next multiple of `tabWidth`, every other
    /// character is one cell. An edge inside a tab snaps outward (the left edge to the tab's start, the
    /// right edge to its end); past a line's end it clamps to the content end. The primary is on the
    /// head's line, and each caret's head follows the drag (`headColumn`). With `tabWidth` 1 the columns
    /// are character counts from the line start. With `virtualSpace`, a line whose display width both
    /// columns pass gets an empty caret at its content end, padded to `headColumn`; a line only the far
    /// column passes is still selected up to its end, with no pad.
    public static func rectangle(in doc: NSString, anchor: Int, head: Int,
                                 anchorColumn: Int, headColumn: Int, tabWidth: Int = 1,
                                 virtualSpace: Bool = false) -> CaretSet? {
        var start = LineCommands.lineStart(in: doc, at: min(anchor, head))
        let lastStart = LineCommands.lineStart(in: doc, at: max(anchor, head))
        let width = max(tabWidth, 1)
        // A zero-width column has no right edge: a cell inside a tab goes to its start.
        let anchorIsRight = anchorColumn > headColumn, headIsRight = headColumn > anchorColumn
        var carets: [Caret] = []
        while true {
            if carets.count >= CaretSet.limit { return nil }
            let a = offset(atCell: anchorColumn, lineStart: start, tabWidth: width, rightEdge: anchorIsRight, in: doc)
            let h = offset(atCell: headColumn, lineStart: start, tabWidth: width, rightEdge: headIsRight, in: doc)
            let pad = virtualSpace && a.past > 0 && h.past > 0 ? h.past : 0
            carets.append(Caret(anchor: a.offset, head: h.offset, pad: pad))
            if start >= lastStart { break }
            start = LineCommands.lineEnd(in: doc, from: start)
        }
        return CaretSet(carets, primary: head < anchor ? 0 : carets.count - 1)
    }

    /// ⌥-click: an empty caret at `offset`, the click's insertion point. When that is its line's content
    /// end and the click's display `column` lies past the line's display width, the caret stands in
    /// virtual space there (pad = the columns past the end).
    public static func clickCaret(at offset: Int, column: Int, tabWidth: Int, in doc: NSString) -> Caret {
        guard LineCommands.contentEnd(in: doc, from: offset) == offset else { return Caret(offset) }
        let past = column - displayColumn(at: offset, in: doc, tabWidth: tabWidth)
        return Caret(anchor: offset, head: offset, pad: max(past, 0))
    }

    /// Display column of `offset` on its line: tabs advance to the next multiple of `tabWidth`, every
    /// other character is one cell.
    public static func displayColumn(at offset: Int, in doc: NSString, tabWidth: Int) -> Int {
        let width = max(tabWidth, 1)
        var i = LineCommands.lineStart(in: doc, at: offset), column = 0
        let target = min(offset, doc.length)
        while i < target {
            if doc.character(at: i) == 0x09 {
                column = (column / width + 1) * width
                i += 1
            } else {
                column += 1
                i += doc.rangeOfComposedCharacterSequence(at: i).length
            }
        }
        return column
    }

    /// The offset at display cell `cell` of the line starting at `lineStart`, walking characters and
    /// expanding tabs. A cell inside a tab gives the tab's end for a right edge, else its start. Past the
    /// line's end: its content end, and in `past` how many cells beyond the line's display width (else 0).
    private static func offset(atCell cell: Int, lineStart: Int, tabWidth: Int, rightEdge: Bool,
                               in doc: NSString) -> (offset: Int, past: Int) {
        let end = LineCommands.contentEnd(in: doc, from: lineStart)
        var i = lineStart, column = 0
        while i < end {
            if column >= cell { return (i, 0) }
            let isTab = doc.character(at: i) == 0x09
            let length = isTab ? 1 : doc.rangeOfComposedCharacterSequence(at: i).length
            let next = isTab ? (column / tabWidth + 1) * tabWidth : column + 1
            // Only a tab is wider than one cell, so only a tab can hold `cell` inside it.
            if next > cell { return (rightEdge ? i + length : i, 0) }
            column = next
            i += length
        }
        return (end, max(cell - column, 0))
    }

    /// Start of the line holding `offset` (lines end at LF, CR or CRLF): rectangle columns count from it.
    public static func lineStart(at offset: Int, in doc: NSString) -> Int {
        LineCommands.lineStart(in: doc, at: offset)
    }

    /// The word containing or touching `offset`, or nil.
    private static func wordRange(at offset: Int, in doc: NSString) -> NSRange? {
        var lo = offset, hi = offset
        if offset < doc.length, isWord(at: offset, in: doc) {
            // inside or at the start of a word
        } else if offset > 0, isWord(at: unitStart(before: offset, in: doc), in: doc) {
            // at the end of a word
        } else {
            return nil
        }
        while lo > 0 {
            let s = unitStart(before: lo, in: doc)
            if !isWord(at: s, in: doc) { break }
            lo = s
        }
        while hi < doc.length, isWord(at: hi, in: doc) { hi = unitEnd(after: hi, in: doc) }
        return NSRange(location: lo, length: hi - lo)
    }

    /// Whether `range` is not preceded or followed by a word character.
    public static func isWholeWord(_ range: NSRange, in doc: NSString) -> Bool {
        if range.location > 0, isWord(at: unitStart(before: range.location, in: doc), in: doc) { return false }
        let end = NSMaxRange(range)
        return end >= doc.length || !isWord(at: end, in: doc)
    }

    /// A caret whose range overlaps `range`. Carets are sorted and disjoint, so this is a binary search.
    private static func caretOverlapping(_ range: NSRange, in set: CaretSet) -> Caret? {
        var lo = 0, hi = set.carets.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(set.carets[mid].range) > range.location { hi = mid } else { lo = mid + 1 }
        }
        guard lo < set.carets.count, set.carets[lo].range.location < NSMaxRange(range) else { return nil }
        return set.carets[lo]
    }
}
