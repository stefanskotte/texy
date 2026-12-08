import Foundation

public enum PromptBuilder {
    public static let baseSystemPrompt =
        "You transform plain text. You receive the text and an instruction. Output only the transformed text: "
        + "no explanations, no code fences, no preamble. Preserve everything the instruction doesn't ask you to change."

    public static func system(extra: String) -> String {
        let trimmed = extra.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? baseSystemPrompt : baseSystemPrompt + "\n\n" + trimmed
    }

    public static func userMessage(text: String, instruction: String, context: AgentContext) -> String {
        let name = context.fileName.flatMap { $0.isEmpty ? nil : $0 } ?? "untitled"
        let scope = context.isSelection ? "selection" : "whole document"
        return "Instruction: \(instruction)\n"
            + "File: \(name) · Scope: \(scope) · Lines: \(context.lineCount)\n"
            + "<text>\n\(text)\n</text>"
    }
}
