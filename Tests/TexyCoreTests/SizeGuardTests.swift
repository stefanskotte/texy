import Testing
@testable import TexyCore

struct SizeGuardTests {
    @Test func estimateIsCeilingOfBytesOverFour() {
        #expect(SizeGuard.estimateTokens("") == 0)
        #expect(SizeGuard.estimateTokens("abcd") == 1)
        #expect(SizeGuard.estimateTokens("abcde") == 2)
    }

    @Test func smallTextPasses() {
        #expect(SizeGuard.check(text: "hello", maxOutputTokens: 128_000) == nil)
    }

    @Test func largeTextRefusedWithKB() {
        let text = String(repeating: "a", count: 600 * 1024)
        let err = SizeGuard.check(text: text, maxOutputTokens: 128_000)
        #expect(err == .tooLarge(estimatedKB: 600, limitKB: 128_000 * 4 / 1024 * 10 / 12))
    }

    @Test func boundaryIsExclusive() {
        // tokens*12/10 + 256 == max exactly -> allowed; one more token -> refused
        let ok = String(repeating: "a", count: 4_000)         // 1000 tokens -> 1200 + 256 = 1456
        #expect(SizeGuard.check(text: ok, maxOutputTokens: 1_456) == nil)
        #expect(SizeGuard.check(text: ok, maxOutputTokens: 1_455) != nil)
    }
}
