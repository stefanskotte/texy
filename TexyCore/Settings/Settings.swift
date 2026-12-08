import Foundation

public struct AgentSettings: Codable, Equatable, Sendable {
    public var model: String
    /// `nil` means the model's maximum.
    public var maxTokens: Int?
    public var systemPromptExtra: String

    public init(model: String = ModelCatalog.defaultID, maxTokens: Int? = nil, systemPromptExtra: String = "") {
        self.model = model
        self.maxTokens = maxTokens
        self.systemPromptExtra = systemPromptExtra
    }

    fileprivate enum CodingKeys: String, CodingKey, CaseIterable { case model, maxTokens, systemPromptExtra }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AgentSettings()
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens)
        systemPromptExtra = try c.decodeIfPresent(String.self, forKey: .systemPromptExtra) ?? d.systemPromptExtra
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(model, forKey: .model)
        try c.encodeIfPresent(maxTokens, forKey: .maxTokens)
        try c.encode(systemPromptExtra, forKey: .systemPromptExtra)
    }
}

public struct Settings: Codable, Equatable, Sendable {
    public var fontName: String
    public var fontSize: Double
    public var tabSize: Int
    public var insertSpaces: Bool
    public var wordWrap: Bool
    public var showLineNumbers: Bool
    public var reopenSessionOnLaunch: Bool
    public var rememberWindowFrame: Bool
    /// IANA name, see `EncodingCatalog`.
    public var defaultEncoding: String
    public var fallbackEncoding: String
    public var defaultLineEnding: LineEnding
    /// `"system"` or a theme name.
    public var theme: String
    public var agent: AgentSettings

    public init(
        fontName: String = "SFMono-Regular",
        fontSize: Double = 13,
        tabSize: Int = 4,
        insertSpaces: Bool = false,
        wordWrap: Bool = false,
        showLineNumbers: Bool = true,
        reopenSessionOnLaunch: Bool = true,
        rememberWindowFrame: Bool = true,
        defaultEncoding: String = "utf-8",
        fallbackEncoding: String = "windows-1252",
        defaultLineEnding: LineEnding = .lf,
        theme: String = "system",
        agent: AgentSettings = AgentSettings()
    ) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.tabSize = tabSize
        self.insertSpaces = insertSpaces
        self.wordWrap = wordWrap
        self.showLineNumbers = showLineNumbers
        self.reopenSessionOnLaunch = reopenSessionOnLaunch
        self.rememberWindowFrame = rememberWindowFrame
        self.defaultEncoding = defaultEncoding
        self.fallbackEncoding = fallbackEncoding
        self.defaultLineEnding = defaultLineEnding
        self.theme = theme
        self.agent = agent
    }

    fileprivate enum CodingKeys: String, CodingKey, CaseIterable {
        case fontName, fontSize, tabSize, insertSpaces, wordWrap, showLineNumbers
        case reopenSessionOnLaunch, rememberWindowFrame, defaultEncoding, fallbackEncoding, defaultLineEnding
        case theme, agent
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        fontName = try c.decodeIfPresent(String.self, forKey: .fontName) ?? d.fontName
        fontSize = try c.decodeIfPresent(Double.self, forKey: .fontSize) ?? d.fontSize
        tabSize = try c.decodeIfPresent(Int.self, forKey: .tabSize) ?? d.tabSize
        insertSpaces = try c.decodeIfPresent(Bool.self, forKey: .insertSpaces) ?? d.insertSpaces
        wordWrap = try c.decodeIfPresent(Bool.self, forKey: .wordWrap) ?? d.wordWrap
        showLineNumbers = try c.decodeIfPresent(Bool.self, forKey: .showLineNumbers) ?? d.showLineNumbers
        reopenSessionOnLaunch = try c.decodeIfPresent(Bool.self, forKey: .reopenSessionOnLaunch) ?? d.reopenSessionOnLaunch
        rememberWindowFrame = try c.decodeIfPresent(Bool.self, forKey: .rememberWindowFrame) ?? d.rememberWindowFrame
        defaultEncoding = try c.decodeIfPresent(String.self, forKey: .defaultEncoding) ?? d.defaultEncoding
        fallbackEncoding = try c.decodeIfPresent(String.self, forKey: .fallbackEncoding) ?? d.fallbackEncoding
        defaultLineEnding = try c.decodeIfPresent(LineEnding.self, forKey: .defaultLineEnding) ?? d.defaultLineEnding
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? d.theme
        agent = try c.decodeIfPresent(AgentSettings.self, forKey: .agent) ?? d.agent
    }
}

extension Settings {
    /// `encoded` (this type's JSON) laid over the file's current JSON object, so keys Texy doesn't
    /// know (a newer version's, or the user's own) survive a write. Known keys come from `encoded`
    /// only: one it leaves out (e.g. `agent.maxTokens` = model maximum) is removed. `agent` is merged
    /// the same way, one level down.
    ///
    /// Throws when `existing` holds bytes that aren't a JSON object: the user's file is never replaced
    /// by Texy's keys alone. A missing or empty file has nothing to keep.
    public static func merge(encoded: Data, into existing: Data?) throws -> Data {
        guard var known = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else { return encoded }
        var result: [String: Any] = [:]
        if let existing, !existing.isEmpty {
            guard let object = try JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                throw ConfigError(message: "settings.json doesn’t hold a JSON object")
            }
            result = object
        }
        let oldAgent = result["agent"] as? [String: Any]
        for key in CodingKeys.allCases { result[key.rawValue] = nil }
        if var agent = oldAgent, let newAgent = known["agent"] as? [String: Any] {
            for key in AgentSettings.CodingKeys.allCases { agent[key.rawValue] = nil }
            agent.merge(newAgent) { _, new in new }
            known["agent"] = agent
        }
        result.merge(known) { _, new in new }
        return try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
