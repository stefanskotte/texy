import Foundation

/// A compiled find-bar search: literal text or a regular expression, case-sensitive or not.
///
/// Regular expressions follow Sublime Text's dialect (Perl style) as closely as ICU allows: `^` and
/// `$` match at every line, `.` does not match a line break, `\<` and `\>` are word boundaries, and
/// replacements take `$1`, `\1`, `${1}`, `${name}`, `$+{name}`, `$&`, `$0`, `\n`, `\t` and the case
/// operators `\U \L \E \u \l`. In literal mode the query and the replacement are taken as typed.
public struct FindPattern: @unchecked Sendable {
    public let query: String
    public let isRegex: Bool
    public let isCaseSensitive: Bool
    let expression: NSRegularExpression

    /// The bounds of a searched range are transparent (lookbehind and `\b` see the text around it)
    /// and not anchors (`^` matches only at real line starts).
    static let boundsOptions: NSRegularExpression.MatchingOptions = [.withTransparentBounds, .withoutAnchoringBounds]

    /// Nil for an empty query. Throws `FindPattern.InvalidPattern` for a regex that does not compile.
    public init?(query: String, regex: Bool, caseSensitive: Bool) throws {
        guard !query.isEmpty else { return nil }
        self.query = query
        self.isRegex = regex
        self.isCaseSensitive = caseSensitive
        var options: NSRegularExpression.Options = [.anchorsMatchLines]
        if !caseSensitive { options.insert(.caseInsensitive) }
        let source = regex ? Self.translate(query) : NSRegularExpression.escapedPattern(for: query)
        do {
            expression = try NSRegularExpression(pattern: source, options: options)
        } catch {
            throw InvalidPattern()
        }
    }

    public struct InvalidPattern: Error, Equatable {}

    // MARK: Matching

    /// Every match in `range` (default: the whole text), in order, at most `limit`. Zero-length matches
    /// (`^`, `\b`, `x*`) are included.
    public func ranges(in doc: NSString, range: NSRange? = nil, limit: Int = .max) -> [NSRange] {
        var out: [NSRange] = []
        let range = range ?? NSRange(location: 0, length: doc.length)
        expression.enumerateMatches(in: doc as String, options: Self.boundsOptions, range: range) { result, _, stop in
            guard let result else { return }
            out.append(result.range)
            if out.count >= limit { stop.pointee = true }
        }
        return out
    }

    /// `ranges(in:range:limit:)` that gives up when `shouldStop` returns true (it is asked regularly,
    /// also while one slow match is being tried). Nil when it gave up.
    public func ranges(in doc: NSString, range: NSRange? = nil, limit: Int = .max,
                       shouldStop: () -> Bool) -> [NSRange]? {
        var out: [NSRange] = []
        var stopped = false
        let range = range ?? NSRange(location: 0, length: doc.length)
        expression.enumerateMatches(in: doc as String, options: Self.boundsOptions.union(.reportProgress), range: range) { result, _, stop in
            if let result {
                out.append(result.range)
                if out.count >= limit { stop.pointee = true }
            } else if shouldStop() {
                stopped = true
                stop.pointee = true
            }
        }
        return stopped ? nil : out
    }

    /// The match that starts at `match.location` and covers exactly `match`, with its groups.
    func result(exactly match: NSRange, in doc: NSString) -> NSTextCheckingResult? {
        guard NSMaxRange(match) <= doc.length else { return nil }
        let rest = NSRange(location: match.location, length: doc.length - match.location)
        guard let result = expression.firstMatch(in: doc as String, options: Self.boundsOptions.union(.anchored), range: rest),
              result.range == match else { return nil }
        return result
    }

    /// What `match` (a range this pattern matches in `doc`) is replaced with. Nil when it isn't a match.
    public func replacement(for match: NSRange, in doc: NSString, template: String) -> String? {
        guard isRegex else { return result(exactly: match, in: doc) == nil ? nil : template }
        guard let result = result(exactly: match, in: doc) else { return nil }
        return Self.expand(template, result: result, in: doc, expression: expression)
    }

    /// Replace All: one replacement covering the first to the last match, so it is one edit and one undo
    /// step. Nil when nothing matches.
    public func replaceAll(in doc: NSString, template: String) -> (range: NSRange, replacement: String, count: Int)? {
        var pieces: [String] = []
        var first = NSNotFound, cursor = 0, count = 0
        let whole = doc as String
        expression.enumerateMatches(in: whole, options: Self.boundsOptions,
                                    range: NSRange(location: 0, length: doc.length)) { result, _, _ in
            guard let result else { return }
            if first == NSNotFound { first = result.range.location; cursor = first }
            pieces.append(doc.substring(with: NSRange(location: cursor, length: result.range.location - cursor)))
            pieces.append(isRegex ? Self.expand(template, result: result, in: doc, expression: expression) : template)
            cursor = NSMaxRange(result.range)
            count += 1
        }
        guard count > 0 else { return nil }
        return (NSRange(location: first, length: cursor - first), pieces.joined(), count)
    }

    // MARK: Navigation

    /// Index in `matches` (sorted) of the next match after `selection`, wrapping to the first. A match
    /// equal to the selection is skipped, so repeated Find Next steps through every match.
    public static func next(after selection: NSRange, in matches: [NSRange]) -> Int? {
        guard !matches.isEmpty else { return nil }
        let from = NSMaxRange(selection)
        var lo = 0, hi = matches.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if matches[mid].location < from { lo = mid + 1 } else { hi = mid }
        }
        var i = lo
        while i < matches.count, matches[i] == selection { i += 1 }
        // A zero-length match at an empty caret: the caret is already there.
        if i < matches.count, selection.length == 0, matches[i].length == 0, matches[i].location == selection.location {
            i += 1
        }
        return i < matches.count ? i : 0
    }

    /// Index of the last match starting before `selection`, wrapping to the last.
    public static func previous(before selection: NSRange, in matches: [NSRange]) -> Int? {
        guard !matches.isEmpty else { return nil }
        var lo = 0, hi = matches.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if matches[mid].location < selection.location { lo = mid + 1 } else { hi = mid }
        }
        return lo > 0 ? lo - 1 : matches.count - 1
    }

    /// Index of the match equal to `selection`, if any.
    public static func index(of selection: NSRange, in matches: [NSRange]) -> Int? {
        var lo = 0, hi = matches.count
        while lo < hi {
            let mid = (lo + hi) / 2
            let m = matches[mid]
            if m.location < selection.location || (m.location == selection.location && m.length < selection.length) {
                lo = mid + 1
            } else { hi = mid }
        }
        return lo < matches.count && matches[lo] == selection ? lo : nil
    }

    /// `text` as a query that finds it literally in the given mode (⌘E with regex on).
    public static func query(finding text: String, regex: Bool) -> String {
        regex ? NSRegularExpression.escapedPattern(for: text) : text
    }

    // MARK: Sublime dialect

    /// `\<` → start of word, `\>` → end of word (outside character classes); everything else as is.
    static func translate(_ pattern: String) -> String {
        guard pattern.contains("\\<") || pattern.contains("\\>") else { return pattern }
        var out = ""
        var inClass = false
        var classStart = false
        var chars = pattern.makeIterator()
        while let c = chars.next() {
            if c == "\\" {
                guard let n = chars.next() else { out.append(c); break }
                if !inClass, n == "<" { out += "\\b(?=\\w)" }
                else if !inClass, n == ">" { out += "\\b(?<=\\w)" }
                else { out.append(c); out.append(n) }
                classStart = false
                continue
            }
            if inClass {
                if c == "]", !classStart { inClass = false }
                classStart = classStart && c == "^"
            } else if c == "[" {
                inClass = true
                classStart = true
            }
            out.append(c)
        }
        return out
    }

    private enum CaseMode { case none, upper, lower }

    /// Expands a Sublime/Boost replacement template for one match. A group that doesn't exist or didn't
    /// take part in the match gives nothing.
    static func expand(_ template: String, result: NSTextCheckingResult, in doc: NSString,
                       expression: NSRegularExpression) -> String {
        let t = Array(template.unicodeScalars)
        var out = ""
        var mode = CaseMode.none
        var once = CaseMode.none

        func emit(_ s: String) {
            for ch in s {
                var piece = String(ch)
                if once != .none {
                    piece = once == .upper ? piece.uppercased() : piece.lowercased()
                    once = .none
                } else if mode != .none {
                    piece = mode == .upper ? piece.uppercased() : piece.lowercased()
                }
                out += piece
            }
        }
        func group(_ n: Int) -> String {
            guard n <= result.numberOfRanges - 1 else { return "" }
            let r = result.range(at: n)
            return r.location == NSNotFound ? "" : doc.substring(with: r)
        }
        func named(_ name: String) -> String {
            if let n = Int(name) { return group(n) }
            let r = result.range(withName: name)
            return r.location == NSNotFound ? "" : doc.substring(with: r)
        }
        /// Digits from `i`: the longest prefix naming an existing group (at least one digit).
        func number(at i: Int) -> (value: Int, end: Int)? {
            var j = i
            // At most three digits: a group number never needs more (and a long run can't overflow).
            while j < t.count, j - i < 3, ("0"..."9").contains(t[j]) { j += 1 }
            guard j > i else { return nil }
            func value(_ end: Int) -> Int { t[i..<end].reduce(0) { $0 * 10 + Int($1.value - 48) } }
            while j > i + 1, value(j) > result.numberOfRanges - 1 { j -= 1 }
            return (value(j), j)
        }
        func braced(at i: Int) -> (name: String, end: Int)? {
            guard i < t.count, t[i] == "{", let close = t[(i + 1)...].firstIndex(of: "}") else { return nil }
            return (String(String.UnicodeScalarView(t[(i + 1)..<close])), close + 1)
        }

        var i = 0
        while i < t.count {
            let c = t[i]
            if c == "$", i + 1 < t.count {
                let n = t[i + 1]
                if n == "$" { emit("$"); i += 2; continue }
                if n == "&" { emit(group(0)); i += 2; continue }
                if let (v, end) = number(at: i + 1) { emit(group(v)); i = end; continue }
                if let (name, end) = braced(at: i + 1) { emit(named(name)); i = end; continue }
                if n == "+", let (name, end) = braced(at: i + 2) { emit(named(name)); i = end; continue }
                emit("$"); i += 1; continue
            }
            if c == "\\", i + 1 < t.count {
                let n = t[i + 1]
                if let (v, end) = number(at: i + 1) { emit(group(v)); i = end; continue }
                switch n {
                case "n": emit("\n")
                case "t": emit("\t")
                case "r": emit("\r")
                case "U": mode = .upper; once = .none
                case "L": mode = .lower; once = .none
                case "E": mode = .none; once = .none
                case "u": once = .upper
                case "l": once = .lower
                default: emit(String(n))
                }
                i += 2
                continue
            }
            emit(String(c))
            i += 1
        }
        return out
    }
}
