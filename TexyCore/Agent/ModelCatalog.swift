import Foundation

public struct ModelInfo: Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let maxOutputTokens: Int
    public let supportsServerFallback: Bool

    public init(id: String, displayName: String, maxOutputTokens: Int, supportsServerFallback: Bool) {
        self.id = id
        self.displayName = displayName
        self.maxOutputTokens = maxOutputTokens
        self.supportsServerFallback = supportsServerFallback
    }
}

/// The only place in Texy where model IDs are spelled out.
public enum ModelCatalog {
    public static let defaultID = "claude-haiku-5-5"

    /// Output budget for a model id that is not in `all` (for example from a hand-edited settings file).
    public static let unknownMaxOutputTokens = 32_000

    public static let all: [ModelInfo] = [
        ModelInfo(id: defaultID, displayName: "Claude Haiku 5.5", maxOutputTokens: 128_000, supportsServerFallback: false),
        ModelInfo(id: "claude-sonnet-5-5", displayName: "Claude Sonnet 5.5", maxOutputTokens: 128_000, supportsServerFallback: true),
        ModelInfo(id: "claude-opus-5-5", displayName: "Claude Opus 5.5", maxOutputTokens: 128_000, supportsServerFallback: true),
    ]

    public static func info(_ id: String) -> ModelInfo? {
        all.first { $0.id == id }
    }
}
