import Testing
@testable import TexyCore

struct OutputPostProcessorTests {
    @Test func fenceStripped() {
        #expect(OutputPostProcessor.clean("```csv\na,b\n```", original: "a b\n") == "a,b\n")
    }

    @Test func fenceWithTrailingNewlineStripped() {
        #expect(OutputPostProcessor.clean("```\nx\ny\n```\n", original: "q\nr") == "x\ny")
    }

    @Test func fenceKeptWhenOriginalIsFenced() {
        let out = "```swift\nlet a = 1\n```"
        #expect(OutputPostProcessor.clean(out, original: "```swift\nlet a=1\n```") == out)
    }

    @Test func nestedFenceLinesMeanNotASingleWrapper() {
        let out = "```md\n```js\nx\n```\n```"
        #expect(OutputPostProcessor.clean(out, original: "z") == out)
    }

    @Test func multipleBlocksWithProseUnchanged() {
        let out = "```a\nfoo\n```\n\nprose\n```b\nbar\n```"
        #expect(OutputPostProcessor.clean(out, original: "z") == out)
    }

    @Test func originalWithLeadingWhitespaceBeforeFenceKeepsFence() {
        let out = "```md\nhi\n```"
        #expect(OutputPostProcessor.clean(out, original: "\n\n```md\nhello\n```") == out)
        #expect(OutputPostProcessor.clean(out, original: "  \n ```md\nhello\n```") == out)
    }

    @Test func nonFenceTextUntouched() {
        #expect(OutputPostProcessor.clean("```not closed\nfoo", original: "z") == "```not closed\nfoo")
    }

    @Test func trailingNewlineAdded() {
        #expect(OutputPostProcessor.clean("abc", original: "xyz\n") == "abc\n")
    }

    @Test func trailingNewlineDropped() {
        #expect(OutputPostProcessor.clean("abc\n", original: "xyz") == "abc")
    }

    @Test func doubleNewlineKeptWhenOriginalHasNone() {
        #expect(OutputPostProcessor.clean("abc\n\n", original: "xyz") == "abc\n\n")
    }

    @Test func matchingNewlinesUntouched() {
        #expect(OutputPostProcessor.clean("abc\n", original: "x\n") == "abc\n")
        #expect(OutputPostProcessor.clean("abc", original: "x") == "abc")
    }
}
