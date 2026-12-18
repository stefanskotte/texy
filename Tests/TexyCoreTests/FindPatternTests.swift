import Testing
import Foundation
@testable import TexyCore

struct FindPatternTests {
    private func pattern(_ q: String, regex: Bool = true, caseSensitive: Bool = false) -> FindPattern {
        try! FindPattern(query: q, regex: regex, caseSensitive: caseSensitive)!
    }

    private func found(_ q: String, in text: String, regex: Bool = true, caseSensitive: Bool = false) -> [String] {
        let doc = text as NSString
        return pattern(q, regex: regex, caseSensitive: caseSensitive).ranges(in: doc).map { doc.substring(with: $0) }
    }

    private func replaced(_ q: String, _ template: String, in text: String, regex: Bool = true) -> String {
        let doc = NSMutableString(string: text)
        if let all = pattern(q, regex: regex, caseSensitive: true).replaceAll(in: doc, template: template) {
            doc.replaceCharacters(in: all.range, with: all.replacement)
        }
        return doc as String
    }

    @Test func emptyQueryIsNil() throws {
        #expect(try FindPattern(query: "", regex: true, caseSensitive: false) == nil)
    }

    @Test func invalidRegexThrows() {
        #expect(throws: FindPattern.InvalidPattern.self) { try FindPattern(query: "a(", regex: true, caseSensitive: false) }
        // The same text is fine as a literal.
        #expect(found("a(", in: "xa(b", regex: false) == ["a("])
    }

    @Test func regexIsOffMeansLiteral() {
        #expect(found("a.c", in: "abc a.c", regex: false) == ["a.c"])
        #expect(found("a.c", in: "abc a.c", regex: true) == ["abc", "a.c"])
        #expect(replaced("$", "\\1$&", in: "a$b", regex: false) == "a\\1$&b")
    }

    @Test func caseSensitivity() {
        #expect(found("abc", in: "ABC abc", caseSensitive: false) == ["ABC", "abc"])
        #expect(found("abc", in: "ABC abc", caseSensitive: true) == ["abc"])
        #expect(found("(?i)abc", in: "ABC abc", caseSensitive: true) == ["ABC", "abc"])
    }

    @Test func anchorsMatchEveryLineLikeSublime() {
        #expect(found("^\\w+", in: "one two\nthree\r\nfour") == ["one", "three", "four"])
        #expect(found("\\w+$", in: "one two\nthree\r\nfour") == ["two", "three", "four"])
        // `.` stops at line breaks.
        #expect(found("o.*", in: "foo\nboo") == ["oo", "oo"])
    }

    @Test func perlFeatures() {
        #expect(found("\\d+", in: "a1 b22 c333") == ["1", "22", "333"])
        #expect(found("(?<=\\$)\\w+", in: "$var and $x") == ["var", "x"])
        #expect(found("\\w+(?=\\()", in: "f(x) + g (y) + h(z)") == ["f", "h"])
        #expect(found("<.+?>", in: "<a><b>") == ["<a>", "<b>"])
        #expect(found("[[:digit:]]+", in: "ab12cd3") == ["12", "3"])
        #expect(found("\\bcat\\b", in: "cat concat cat.") == ["cat", "cat"])
    }

    @Test func wordStartAndEnd() {
        #expect(found("\\<ca", in: "cat scat") == ["ca"])
        #expect(found("at\\>", in: "cat atom") == ["at"])
        // Inside a class they stay literal.
        #expect(found("[\\<\\>]", in: "a<b>c") == ["<", ">"])
    }

    @Test func lookbehindSeesTextBeforeTheSearchedRange() {
        let doc = "xab" as NSString
        let p = pattern("(?<=a)b")
        #expect(p.ranges(in: doc, range: NSRange(location: 2, length: 1)) == [NSRange(location: 2, length: 1)])
        // And `^` does not match at the start of a range in mid-line.
        #expect(pattern("^b").ranges(in: doc, range: NSRange(location: 2, length: 1)).isEmpty)
    }

    @Test func groupReferences() {
        #expect(replaced("(\\w+)@(\\w+)", "$2 at $1", in: "me@home") == "home at me")
        #expect(replaced("(\\w+)@(\\w+)", "\\2 at \\1", in: "me@home") == "home at me")
        #expect(replaced("(\\w+)@(\\w+)", "${2}0 at ${1}", in: "me@home") == "home0 at me")
        #expect(replaced("(?<user>\\w+)@(?<host>\\w+)", "${host}/$+{user}", in: "me@home") == "home/me")
        #expect(replaced("\\w+", "[$&]", in: "a b") == "[a] [b]")
        #expect(replaced("\\w+", "[$0]", in: "a b") == "[a] [b]")
        // A missing group gives nothing; `$$` and `\$` are a dollar.
        #expect(replaced("(a)", "$2|$$|\\$", in: "a") == "|$|$")
        // $10 with one group: $1 followed by 0.
        #expect(replaced("(a)", "$10", in: "a") == "a0")
        // A long run of digits neither overflows nor reads past three digits.
        let nines = String(repeating: "9", count: 20), zeros = String(repeating: "0", count: 21)
        #expect(replaced("(a)", "$" + nines, in: "a") == String(repeating: "9", count: 19))
        #expect(replaced("(a)", "\\1" + zeros, in: "a") == "a" + zeros)
    }

    @Test func escapesInReplacement() {
        #expect(replaced(",\\s*", "\\n", in: "a, b,c") == "a\nb\nc")
        #expect(replaced(" ", "\\t", in: "a b") == "a\tb")
        #expect(replaced("x", "\\\\", in: "x") == "\\")
    }

    @Test func caseOperators() {
        #expect(replaced("(\\w+) (\\w+)", "\\U$1\\E $2", in: "hello world") == "HELLO world")
        #expect(replaced("(\\w+)", "\\u$1", in: "hello world") == "Hello World")
        #expect(replaced("(\\w+)", "\\L\\u$1", in: "hELLO") == "Hello")
        #expect(replaced("(\\w+)", "\\l$1", in: "ABC") == "aBC")
    }

    @Test func replaceAllIsOneEditFromFirstToLastMatch() {
        let doc = "xx a1 b2 yy" as NSString
        let all = pattern("\\d").replaceAll(in: doc, template: "#")!
        #expect(all.count == 2)
        #expect(all.range == NSRange(location: 4, length: 4))
        #expect(all.replacement == "# b#")
        #expect(pattern("z").replaceAll(in: doc, template: "") == nil)
    }

    @Test func zeroLengthMatches() {
        #expect(replaced("^", "> ", in: "a\nb") == "> a\n> b")
        #expect(replaced("[ \\t]+$", "", in: "a  \nb\t\n") == "a\nb\n")
    }

    @Test func singleReplacementUsesTheMatchItself() {
        let doc = "k=1, v=22" as NSString
        let p = pattern("(\\w)=(\\d+)")
        let second = p.ranges(in: doc)[1]
        #expect(p.replacement(for: second, in: doc, template: "$2=$1") == "22=v")
        // Not a match (stale selection): nil.
        #expect(p.replacement(for: NSRange(location: 1, length: 3), in: doc, template: "x") == nil)
    }

    @Test func navigationWrapsAndSteps() {
        let m = [NSRange(location: 2, length: 2), NSRange(location: 6, length: 2), NSRange(location: 10, length: 2)]
        #expect(FindPattern.next(after: NSRange(location: 0, length: 0), in: m) == 0)
        #expect(FindPattern.next(after: m[0], in: m) == 1)
        #expect(FindPattern.next(after: m[2], in: m) == 0)
        #expect(FindPattern.next(after: NSRange(location: 3, length: 0), in: m) == 1)
        #expect(FindPattern.previous(before: m[1], in: m) == 0)
        #expect(FindPattern.previous(before: m[0], in: m) == 2)
        #expect(FindPattern.previous(before: NSRange(location: 9, length: 0), in: m) == 1)
        #expect(FindPattern.index(of: m[1], in: m) == 1)
        #expect(FindPattern.index(of: NSRange(location: 6, length: 1), in: m) == nil)
        #expect(FindPattern.next(after: NSRange(location: 0, length: 0), in: []) == nil)
    }

    @Test func nextSkipsAZeroLengthMatchAtTheCaret() {
        let m = [NSRange(location: 0, length: 0), NSRange(location: 4, length: 0)]
        #expect(FindPattern.next(after: NSRange(location: 0, length: 0), in: m) == 1)
        #expect(FindPattern.next(after: NSRange(location: 4, length: 0), in: m) == 0)
    }

    @Test func useSelectionEscapesForRegex() {
        #expect(FindPattern.query(finding: "a.b(c)", regex: false) == "a.b(c)")
        let q = FindPattern.query(finding: "a.b(c)", regex: true)
        #expect(found(q, in: "axb(c) a.b(c)") == ["a.b(c)"])
    }

    @Test func stoppableSearchGivesUp() {
        let doc = String(repeating: "a", count: 30) + "b" as NSString
        // Catastrophic backtracking: only the stop request ends it.
        let p = pattern("(a+)+c")
        var asked = 0
        #expect(p.ranges(in: doc, shouldStop: { asked += 1; return asked > 3 }) == nil)
        #expect(pattern("a").ranges(in: "aa", shouldStop: { false }) == [NSRange(location: 0, length: 1), NSRange(location: 1, length: 1)])
    }

    @Test func limitStopsEarly() {
        #expect(pattern("a").ranges(in: "aaaaa", limit: 3).count == 3)
    }

    @Test func multiCursorFromFindMatches() {
        let m = [NSRange(location: 0, length: 2), NSRange(location: 3, length: 0), NSRange(location: 5, length: 2)]
        let all = MultiCursor.selectingMatches(m)!
        #expect(all.carets.map(\.range) == [m[0], m[2]])
        #expect(MultiCursor.selectingMatches([NSRange(location: 1, length: 0)]) == nil)

        // From a plain caret, ⌘D selects the next match; then adds the following ones, wrapping.
        let caret = CaretSet([Caret(1)], primary: 0)!
        let first = MultiCursor.addingNextMatch(caret, from: m)!
        #expect(first.carets.map(\.range) == [m[2]])
        let second = MultiCursor.addingNextMatch(first, from: m)!
        #expect(second.carets.map(\.range) == [m[0], m[2]])
        #expect(MultiCursor.addingNextMatch(second, from: m) == nil)
    }
}
