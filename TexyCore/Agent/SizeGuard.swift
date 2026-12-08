import Foundation

public enum SizeGuard {
    /// Rough token estimate: one token per four UTF-8 bytes, rounded up.
    public static func estimateTokens(_ s: String) -> Int { (s.utf8.count + 3) / 4 }

    /// The reply can be about as long as the input, so refuse when input plus overhead
    /// would not fit in the model's output budget.
    public static func check(text: String, maxOutputTokens: Int) -> AgentError? {
        guard estimateTokens(text) * 12 / 10 + 256 > maxOutputTokens else { return nil }
        return .tooLarge(estimatedKB: text.utf8.count / 1024,
                         limitKB: maxOutputTokens * 4 / 1024 * 10 / 12)
    }
}
