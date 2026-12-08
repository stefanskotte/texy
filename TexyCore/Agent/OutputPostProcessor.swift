import Foundation

public enum OutputPostProcessor {
    public static func clean(_ output: String, original: String) -> String {
        var result = output
        if !original.hasPrefix("```"), let inner = unfenced(output) { result = inner }

        let originalEndsNL = original.hasSuffix("\n")
        if originalEndsNL {
            if !result.hasSuffix("\n") { result += "\n" }
        } else if result.hasSuffix("\n"), !result.hasSuffix("\n\n") {
            result.removeLast()
        }
        return result
    }

    /// Returns the content between one wrapping fence pair, or nil when the output is not fenced.
    private static func unfenced(_ output: String) -> String? {
        var lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        guard lines.count >= 2, lines.last == "```" else { return nil }
        let first = lines[0]
        guard first.hasPrefix("```"),
              first.dropFirst(3).allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" })
        else { return nil }
        return lines[1..<(lines.count - 1)].joined(separator: "\n")
    }
}
