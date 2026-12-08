import UniformTypeIdentifiers

/// Settings → General → Default app: which file types Texy offers to open by default, the label for
/// each, and whether Texy already is the default. Launch Services stays out: the app passes in its
/// lookup of the current default app, so this is plain logic.
public enum DefaultApps {
    /// A file type Texy can be made the default for.
    public struct FileType: Sendable, Equatable {
        /// The UTType identifier, e.g. `public.plain-text`.
        public let identifier: String
        /// Shown to the user, e.g. "Plain text (.txt)".
        public let title: String
    }

    /// The app that opens a type now.
    public struct Handler: Sendable, Equatable {
        public let bundleID: String?
        public let name: String
        public init(bundleID: String?, name: String) {
            self.bundleID = bundleID
            self.name = name
        }
    }

    /// One line of the section: "Plain text (.txt): TextEdit" and whether the button is enabled.
    public struct Row: Sendable, Equatable {
        public let type: FileType
        public let label: String
        public let isTexy: Bool
        public var canMakeDefault: Bool { !isTexy }
    }

    public static let offered: [FileType] = [
        FileType(identifier: UTType.plainText.identifier, title: "Plain text (.txt)"),
        FileType(identifier: UTType.commaSeparatedText.identifier, title: "CSV (.csv)"),
        FileType(identifier: UTType.log.identifier, title: "Logs (.log)"),
    ]

    /// Texy is the default when the default app's bundle ID is Texy's (Launch Services compares
    /// bundle IDs without case). The name is not trusted: another app may be called Texy.
    public static func row(for type: FileType, handler: Handler?, texyBundleID: String) -> Row {
        let isTexy = handler?.bundleID.map { $0.caseInsensitiveCompare(texyBundleID) == .orderedSame } ?? false
        let name = isTexy ? "Texy" : (handler?.name ?? "None")
        return Row(type: type, label: "\(type.title): \(name)", isTexy: isTexy)
    }

    /// A row per offered type; `lookup` gets a UTType identifier and returns its default app, if any.
    public static func rows(texyBundleID: String, lookup: (String) -> Handler?) -> [Row] {
        offered.map { row(for: $0, handler: lookup($0.identifier), texyBundleID: texyBundleID) }
    }

    public static func allTexy(_ rows: [Row]) -> Bool {
        rows.allSatisfy(\.isTexy)
    }

    /// The pane's message after some changes didn't happen (an error, or the user declined).
    public static func failureMessage(for failed: [FileType]) -> String? {
        guard !failed.isEmpty else { return nil }
        return "Texy was not made the default for \(failed.map(\.title).joined(separator: ", "))."
    }
}
