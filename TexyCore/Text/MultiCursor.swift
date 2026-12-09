import Foundation

/// One caret or selection. Offsets are UTF-16 units. `head` is the end that moves.
public struct Caret: Equatable, Sendable {
    public var anchor: Int
    public var head: Int
    /// Column to return to on vertical moves; nil until a vertical move sets it.
    public var goalColumn: Int?

    public init(_ offset: Int) {
        self.anchor = offset
        self.head = offset
        self.goalColumn = nil
    }

    public init(anchor: Int, head: Int) {
        self.anchor = anchor
        self.head = head
        self.goalColumn = nil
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
        CaretSet(carets + [caret], primary: carets.count)
    }

    /// For an edit made outside the model: `range` was replaced by text that changed the length by
    /// `changeInLength`. Offsets after the edit shift; offsets inside it move to its new end.
    public func shiftedForEdit(at range: NSRange, changeInLength: Int) -> CaretSet {
        let end = NSMaxRange(range)
        func map(_ o: Int) -> Int {
            if o < range.location { return o }
            return max(end + changeInLength, range.location) + (o > end ? o - end : 0)
        }
        var moved = carets
        for i in moved.indices {
            moved[i].anchor = map(moved[i].anchor)
            moved[i].head = map(moved[i].head)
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
    public static func paste(_ clip: String, at set: CaretSet, in doc: NSString) -> MultiEdit {
        let lines = splitLines(clip)
        if set.carets.count > 1, lines.count == set.carets.count {
            return replacing(set, with: lines)
        }
        return insert(clip, at: set, in: doc)
    }

    public static func deleteBackward(at set: CaretSet, in doc: NSString) -> MultiEdit? {
        deleting(set) { caret in
            let r = caret.range
            if r.length > 0 || r.location == 0 { return r }
            let start = unitStart(before: r.location, in: doc)
            return NSRange(location: start, length: r.location - start)
        }
    }

    public static func deleteForward(at set: CaretSet, in doc: NSString) -> MultiEdit? {
        deleting(set) { caret in
            let r = caret.range
            if r.length > 0 || r.location >= doc.length { return r }
            let end = unitEnd(after: r.location, in: doc)
            return NSRange(location: r.location, length: end - r.location)
        }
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
        for (caret, string) in zip(set.carets, strings) {
            let r = caret.range
            replacements.append(Replacement(range: r, string: string))
            let length = (string as NSString).length
            carets.append(Caret(r.location + delta + length))
            delta += length - r.length
        }
        return MultiEdit(replacements: replacements, carets: CaretSet(carets, primary: set.primary)!)
    }

    /// Deletes the range `target` gives for each caret. Nil when nothing would be deleted.
    private static func deleting(_ set: CaretSet, target: (Caret) -> NSRange) -> MultiEdit? {
        let targets = set.carets.map(target)
        var merged: [NSRange] = []
        for r in targets where r.length > 0 {
            if let last = merged.last, r.location <= NSMaxRange(last) {
                merged[merged.count - 1] = NSRange(location: last.location,
                                                   length: max(NSMaxRange(last), NSMaxRange(r)) - last.location)
            } else {
                merged.append(r)
            }
        }
        guard !merged.isEmpty else { return nil }
        // Both lists are ascending, so one sweep maps each caret to its post-edit offset.
        var carets: [Caret] = []
        carets.reserveCapacity(targets.count)
        var j = 0
        var removedBefore = 0
        for r in targets {
            while j < merged.count, NSMaxRange(merged[j]) <= r.location {
                removedBefore += merged[j].length
                j += 1
            }
            var offset = r.location - removedBefore
            if j < merged.count, merged[j].location < r.location { offset -= r.location - merged[j].location }
            carets.append(Caret(offset))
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

    private static func moving(_ caret: Caret, _ motion: CaretMotion, extend: Bool, in doc: NSString) -> Caret {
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
            let start = LineCommands.lineStart(in: doc, at: head)
            let column = caret.goalColumn ?? head - start
            goal = column
            if motion == .up {
                if start == 0 { head = 0; goal = nil } else {
                    let prev = LineCommands.previousLineStart(in: doc, before: start)
                    head = clamped(prev, column, in: doc)
                }
            } else {
                let next = LineCommands.lineEnd(in: doc, from: head)
                if next >= doc.length, LineCommands.contentEnd(in: doc, from: head) >= doc.length {
                    head = doc.length
                    goal = nil
                } else {
                    head = clamped(next, column, in: doc)
                }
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
