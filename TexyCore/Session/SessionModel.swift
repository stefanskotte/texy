import Foundation

public struct TabRecord: Codable, Equatable, Sendable {
    public var id: UUID
    public var filePath: String?
    public var untitledName: String?
    public var isDirty: Bool
    /// IANA name, see `EncodingCatalog.settingsName`.
    public var encoding: String
    public var hasBOM: Bool
    public var lineEnding: LineEnding
    public var selectionLocation: Int
    public var selectionLength: Int
    public var scrollY: Double
    public var diskStamp: FileStamp?

    public init(
        id: UUID, filePath: String?, untitledName: String?, isDirty: Bool,
        encoding: String, hasBOM: Bool, lineEnding: LineEnding,
        selectionLocation: Int, selectionLength: Int, scrollY: Double,
        diskStamp: FileStamp?
    ) {
        self.id = id
        self.filePath = filePath
        self.untitledName = untitledName
        self.isDirty = isDirty
        self.encoding = encoding
        self.hasBOM = hasBOM
        self.lineEnding = lineEnding
        self.selectionLocation = selectionLocation
        self.selectionLength = selectionLength
        self.scrollY = scrollY
        self.diskStamp = diskStamp
    }
}

public struct SessionSnapshot: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var tabs: [TabRecord]
    public var activeTabID: UUID?
    /// `NSStringFromRect` of the window frame.
    public var windowFrame: String?

    public init(version: Int = 1, tabs: [TabRecord], activeTabID: UUID?, windowFrame: String?) {
        self.version = version
        self.tabs = tabs
        self.activeTabID = activeTabID
        self.windowFrame = windowFrame
    }
}
