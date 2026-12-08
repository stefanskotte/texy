import Testing
import Foundation
@testable import TexyCore

struct AgentTargetTests {
    private func pick(_ s: String, _ ranges: [NSRange], loading: Bool = false) -> Result<AgentTarget, AgentTargetRefusal> {
        AgentTarget.pick(text: s as NSString, selections: ranges, isLoading: loading)
    }

    @Test func emptySelectionTargetsWholeDocument() throws {
        let t = try pick("a  b\nc\n", [NSRange(location: 2, length: 0)]).get()
        #expect(t.range == NSRange(location: 0, length: 7))
        #expect(t.original == "a  b\nc\n")
        #expect(!t.isSelection)
        #expect(t.documentLength == 7)
        #expect(t.lineCount == 2)
    }

    @Test func nonEmptySelectionIsTheTarget() throws {
        let t = try pick("one\ntwo\nthree", [NSRange(location: 4, length: 9)]).get()
        #expect(t.range == NSRange(location: 4, length: 9))
        #expect(t.original == "two\nthree")
        #expect(t.isSelection)
        #expect(t.lineCount == 2)
        #expect(t.context(fileName: "x.csv") == AgentContext(fileName: "x.csv", isSelection: true, lineCount: 2))
    }

    @Test func emptyRangesAmongMultipleAreIgnored() throws {
        let t = try pick("abcdef", [NSRange(location: 0, length: 0), NSRange(location: 2, length: 2)]).get()
        #expect(t.original == "cd")
    }

    @Test func multipleNonEmptySelectionsAreRefused() {
        #expect(pick("abcdef", [NSRange(location: 0, length: 1), NSRange(location: 3, length: 2)])
                == .failure(.multipleSelections))
    }

    @Test func emptyDocumentIsRefused() {
        #expect(pick("", [NSRange(location: 0, length: 0)]) == .failure(.empty))
    }

    @Test func loadingTabIsRefused() {
        #expect(pick("abc", [NSRange(location: 0, length: 0)], loading: true) == .failure(.loading))
    }

    @Test func selectionPastTheEndIsClamped() throws {
        let t = try pick("abc", [NSRange(location: 1, length: 10)]).get()
        #expect(t.range == NSRange(location: 1, length: 2))
        #expect(t.original == "bc")
    }

    @Test func lineCountCountsCRAndCRLFOnce() throws {
        #expect(try pick("a\r\nb\rc", [NSRange(location: 0, length: 0)]).get().lineCount == 3)
        #expect(try pick("a\n\n", [NSRange(location: 0, length: 0)]).get().lineCount == 2)
    }

    @Test func refusalsHaveMessages() {
        for r in [AgentTargetRefusal.loading, .empty, .multipleSelections] { #expect(!r.message.isEmpty) }
    }
}

struct AgentApplyPlanTests {
    private func target(_ doc: String, _ range: NSRange) throws -> AgentTarget {
        try AgentTarget.pick(text: doc as NSString, selections: [range], isLoading: false).get()
    }

    @Test func replacesTargetAndSelectsResult() throws {
        let doc = "x a  b y"
        let t = try target(doc, NSRange(location: 2, length: 4))
        let plan = AgentApplyPlan.make(target: t, current: doc as NSString, result: "a b", lineEnding: .lf)
        #expect(plan == .replace(range: NSRange(location: 2, length: 4), replacement: "a b",
                                 selection: NSRange(location: 2, length: 3)))
    }

    @Test func selectionLengthIsUTF16() throws {
        let doc = "abc"
        let t = try target(doc, NSRange(location: 0, length: 0))
        let plan = AgentApplyPlan.make(target: t, current: doc as NSString, result: "é😀", lineEnding: .lf)
        #expect(plan == .replace(range: NSRange(location: 0, length: 3), replacement: "é😀",
                                 selection: NSRange(location: 0, length: 3)))
    }

    @Test func editedTargetIsDetected() throws {
        let t = try target("hello world", NSRange(location: 0, length: 5))
        #expect(AgentApplyPlan.make(target: t, current: "jello world", result: "HELLO", lineEnding: .lf) == .targetChanged)
    }

    @Test func editOutsideTargetIsDetected() throws {
        // Same target text, but the document around it changed (a reload, or text inserted before it).
        let t = try target("hello world", NSRange(location: 6, length: 5))
        #expect(AgentApplyPlan.make(target: t, current: "hello, world", result: "W", lineEnding: .lf) == .targetChanged)
        #expect(AgentApplyPlan.make(target: t, current: "hello worl", result: "W", lineEnding: .lf) == .targetChanged)
        // Text inserted before the target shifts it, yet the old range still reads the same.
        let shifted = try target("aaaa", NSRange(location: 2, length: 2))
        #expect(AgentApplyPlan.make(target: shifted, current: "aaaaa", result: "b", lineEnding: .lf) == .targetChanged)
    }

    @Test func comparisonIsLiteral() throws {
        // Precomposed vs decomposed é are canonically equal in Swift but are different text.
        let t = try target("caf\u{E9}", NSRange(location: 0, length: 0))
        #expect(AgentApplyPlan.make(target: t, current: "cafe", result: "x", lineEnding: .lf) == .targetChanged)
        let t2 = try target("cafe\u{301}", NSRange(location: 0, length: 0))
        #expect(AgentApplyPlan.make(target: t2, current: "cafe\u{301}", result: "x", lineEnding: .lf)
                == .replace(range: NSRange(location: 0, length: 5), replacement: "x", selection: NSRange(location: 0, length: 1)))
    }

    @Test func identicalResultIsUnchanged() throws {
        let t = try target("a,b\n", NSRange(location: 0, length: 0))
        #expect(AgentApplyPlan.make(target: t, current: "a,b\n", result: "a,b\n", lineEnding: .lf) == .unchanged)
    }

    @Test func strayCRInResultIsNormalizedForSingleStyleDocuments() throws {
        // CRLF and CR documents hold LF in memory; the style is applied on save.
        let t = try target("a\nb", NSRange(location: 0, length: 0))
        for ending in [LineEnding.lf, .crlf, .cr] {
            let plan = AgentApplyPlan.make(target: t, current: "a\nb", result: "x\r\ny\rz", lineEnding: ending)
            #expect(plan == .replace(range: NSRange(location: 0, length: 3), replacement: "x\ny\nz",
                                     selection: NSRange(location: 0, length: 5)))
        }
    }

    @Test func mixedDocumentResultTakesTheTargetsDominantEnding() throws {
        let doc = "a\nb\r\nc\r\nd"
        let t = try target(doc, NSRange(location: 2, length: 6))   // "b\r\nc\r\n": CRLF only
        let plan = AgentApplyPlan.make(target: t, current: doc as NSString, result: "B\nC\n", lineEnding: .mixed)
        #expect(plan == .replace(range: NSRange(location: 2, length: 6), replacement: "B\r\nC\r\n",
                                 selection: NSRange(location: 2, length: 6)))
    }

    @Test func mixedTargetUsesItsMostCommonEnding() throws {
        // Whole document: two CRLF, one LF → CRLF.
        let doc = "a\r\nb\r\nc\nd"
        let t = try target(doc, NSRange(location: 0, length: 0))
        let plan = AgentApplyPlan.make(target: t, current: doc as NSString, result: "x\ny\rz", lineEnding: .mixed)
        #expect(plan == .replace(range: NSRange(location: 0, length: 9), replacement: "x\r\ny\r\nz",
                                 selection: NSRange(location: 0, length: 7)))
    }
}

struct AgentLineEndingTests {
    @Test func dominantCountsEachStyle() {
        #expect(AgentLineEndings.dominant(in: "a\r\nb\r\nc\n") == .crlf)
        #expect(AgentLineEndings.dominant(in: "a\rb\rc\r\n") == .cr)
        #expect(AgentLineEndings.dominant(in: "a\nb\nc\r") == .lf)
        #expect(AgentLineEndings.dominant(in: "a\r\n") == .crlf)
        #expect(AgentLineEndings.dominant(in: "a\rb") == .cr)
    }

    @Test func tiesAndNoBreaksGoToLF() {
        #expect(AgentLineEndings.dominant(in: "a\nb\r\n") == .lf)
        #expect(AgentLineEndings.dominant(in: "a\rb\r\n") == .lf)        // CR vs CRLF tie
        #expect(AgentLineEndings.dominant(in: "a\nb\rc\r\n") == .lf)
        #expect(AgentLineEndings.dominant(in: "abc") == .lf)
    }

    @Test func afterApplyStaysMixedWhenStillMixed() {
        let fix = AgentLineEndings.afterApply(document: "a\nb\r\nc", selection: NSRange(location: 2, length: 3))
        #expect(fix == AgentLineEndingFix(ending: .mixed, normalized: nil, selection: NSRange(location: 2, length: 3)))
    }

    @Test func afterApplyBecomingLFNeedsNoRewrite() {
        let fix = AgentLineEndings.afterApply(document: "a\nb\nc", selection: NSRange(location: 0, length: 5))
        #expect(fix == AgentLineEndingFix(ending: .lf, normalized: nil, selection: NSRange(location: 0, length: 5)))
    }

    @Test func afterApplyBecomingCRLFHoldsLFInMemoryAndMapsSelection() {
        // "a\r\n[B\r\nC]\r\nd": the selection "B\r\nC" moves back by one (the CRLF before it).
        let fix = AgentLineEndings.afterApply(document: "a\r\nB\r\nC\r\nd", selection: NSRange(location: 3, length: 4))
        #expect(fix == AgentLineEndingFix(ending: .crlf, normalized: "a\nB\nC\nd", selection: NSRange(location: 2, length: 3)))
    }

    @Test func afterApplyBecomingCRKeepsOffsets() {
        let fix = AgentLineEndings.afterApply(document: "a\rb\rc", selection: NSRange(location: 2, length: 3))
        #expect(fix == AgentLineEndingFix(ending: .cr, normalized: "a\nb\nc", selection: NSRange(location: 2, length: 3)))
    }

    @Test func messageNamesTheEnding() {
        #expect(AgentText.lineEndingMessage(.crlf) == "Agent result uses CRLF line endings")
        #expect(AgentText.lineEndingMessage(.cr) == "Agent result uses CR line endings")
        #expect(AgentText.lineEndingMessage(.lf) == "Agent result uses LF line endings")
    }
}

struct AgentPolicyTests {
    @Test func maxOutputTokensFollowsSettingsThenModelThenFallback() {
        #expect(AgentLimits.maxOutputTokens(AgentSettings(model: ModelCatalog.defaultID)) == 128_000)
        #expect(AgentLimits.maxOutputTokens(AgentSettings(model: ModelCatalog.defaultID, maxTokens: 4000)) == 4000)
        #expect(AgentLimits.maxOutputTokens(AgentSettings(model: "no-such-model")) == 32_000)
        #expect(AgentLimits.maxOutputTokens(AgentSettings(model: "no-such-model", maxTokens: 9)) == 9)
    }

    @Test func historyRecordsEveryFinishedRunExceptMissingKey() {
        #expect(AgentHistoryPolicy.shouldRecord(.succeeded(result: "x")))
        #expect(AgentHistoryPolicy.shouldRecord(.failed(.network("down"))))
        #expect(AgentHistoryPolicy.shouldRecord(.failed(.http(status: 429, type: "rate_limit_error", message: ""))))
        #expect(AgentHistoryPolicy.shouldRecord(.failed(.tooLarge(estimatedKB: 1, limitKB: 1))))
        #expect(AgentHistoryPolicy.shouldRecord(.failed(.cancelled)))
        #expect(!AgentHistoryPolicy.shouldRecord(.failed(.missingAPIKey)))
        #expect(!AgentHistoryPolicy.shouldRecord(.idle))
        #expect(!AgentHistoryPolicy.shouldRecord(.streaming(preview: "x")))
    }

    @Test func offersSetAPIKeyForAuthFailures() {
        #expect(AgentHistoryPolicy.offersSetAPIKey(.http(status: 401, type: "authentication_error", message: "")))
        #expect(AgentHistoryPolicy.offersSetAPIKey(.missingAPIKey))
        #expect(!AgentHistoryPolicy.offersSetAPIKey(.http(status: 500, type: "api_error", message: "")))
        #expect(!AgentHistoryPolicy.offersSetAPIKey(.cancelled))
    }

    @Test func undoActionNameUsesFirst40Characters() {
        #expect(AgentText.undoActionName("remove excess whitespace") == "Agent: remove excess whitespace")
        let long = String(repeating: "a", count: 39) + "😀" + "tail"
        #expect(AgentText.undoActionName("  " + long + "\n") == "Agent: " + String(repeating: "a", count: 39) + "😀")
    }

    @Test func statusAndHeaderText() {
        #expect(AgentText.status(previewBytes: 0) == "Agent: thinking…")
        #expect(AgentText.status(previewBytes: 1) == "Agent: streaming… 1 KB")
        #expect(AgentText.status(previewBytes: 2048) == "Agent: streaming… 2 KB")
        #expect(AgentText.status(previewBytes: 2049) == "Agent: streaming… 3 KB")
        #expect(AgentText.previewHeader(model: "Claude Haiku 5.5", isSelection: true)
                == "Claude · Claude Haiku 5.5 — rewriting selection… Esc to cancel")
        #expect(AgentText.previewHeader(model: "m", isSelection: false) == "Claude · m — rewriting document… Esc to cancel")
        #expect(AgentText.modelName(ModelCatalog.defaultID) == "Claude Haiku 5.5")
        #expect(AgentText.modelName("custom-model") == "custom-model")
    }
}

struct AgentHistoryCursorTests {
    @Test func upWalksOlderAndDownReturnsToDraft() {
        var c = AgentHistoryCursor(items: ["newest", "older", "oldest"])
        #expect(c.newer() == nil)                    // nothing below the draft
        #expect(c.older(current: "draft") == "newest")
        #expect(c.older(current: "newest") == "older")
        #expect(c.older(current: "older") == "oldest")
        #expect(c.older(current: "oldest") == nil)   // at the end: stays
        #expect(c.newer() == "older")
        #expect(c.newer() == "newest")
        #expect(c.newer() == "draft")
        #expect(c.newer() == nil)
    }

    @Test func emptyHistoryHasNothing() {
        var c = AgentHistoryCursor(items: [])
        #expect(c.older(current: "x") == nil)
        #expect(c.newer() == nil)
    }
}

/// The bar's flow, end to end with a scripted provider: capture the target, run, plan the apply.
@MainActor
struct AgentFlowTests {
    private func start(_ doc: String, _ sel: NSRange, _ steps: [FakeProvider.Step]) throws -> (AgentTarget, AgentRun) {
        let target = try AgentTarget.pick(text: doc as NSString, selections: [sel], isLoading: false).get()
        let settings = AgentSettings()
        let run = AgentRun(provider: FakeProvider(steps), text: target.original, instruction: "remove excess whitespace",
                           context: target.context(fileName: "a.txt"),
                           maxOutputTokens: AgentLimits.maxOutputTokens(settings))
        run.start()
        return (target, run)
    }

    @Test func successfulRunPlansOneReplacement() async throws {
        let doc = "keep\na  b   c\nkeep"
        let (target, run) = try start(doc, NSRange(location: 5, length: 8), [.delta("a "), .delta("b c")])
        await run.finished()
        guard case let .succeeded(result) = run.state else { Issue.record("got \(run.state)"); return }
        #expect(AgentApplyPlan.make(target: target, current: doc as NSString, result: result, lineEnding: .lf)
                == .replace(range: NSRange(location: 5, length: 8), replacement: "a b c", selection: NSRange(location: 5, length: 5)))
        #expect(AgentHistoryPolicy.shouldRecord(run.state))
    }

    @Test func cancelledRunNeverSucceeds() async throws {
        let (_, run) = try start("a  b", NSRange(location: 0, length: 0), [.delta("partial"), .hangUntilCancelled])
        while run.state == .streaming(preview: "") { await Task.yield() }
        run.cancel()
        await run.finished()
        #expect(run.state == .failed(.cancelled))
    }

    @Test func failedRunNeverSucceeds() async throws {
        let (_, run) = try start("a  b", NSRange(location: 0, length: 0),
                                 [.delta("half"), .fail(.truncated)])
        await run.finished()
        #expect(run.state == .failed(.truncated))
    }
}
