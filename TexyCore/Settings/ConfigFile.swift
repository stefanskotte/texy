import Foundation

public struct ConfigError: Error, Equatable {
    public var message: String
    /// 1-based line of the syntax error, when known.
    public var line: Int?
    /// The file was over the size limit and wasn't read.
    public var isTooLarge: Bool

    public init(message: String, line: Int? = nil, isTooLarge: Bool = false) {
        self.message = message
        self.line = line
        self.isTooLarge = isTooLarge
    }
}

/// A JSON config file with defaults. A bad file never replaces the last good value.
public final class ConfigFile<T: Codable & Equatable & Sendable>: @unchecked Sendable {
    /// settings.json and keybindings.json are read before the first frame (or right after it): a file
    /// larger than this is refused unread, so a runaway file can't slow launch.
    public static var defaultMaxBytes: Int { 1024 * 1024 }
    static var tooLargeMessage: String { "The file is too large" }

    public let url: URL
    private let defaults: T
    public let maxBytes: Int
    private let lock = NSLock()
    private var _current: T
    private var _lastError: ConfigError?

    public var current: T { lock.withLock { _current } }
    public var lastError: ConfigError? { lock.withLock { _lastError } }

    public init(url: URL, defaults: T, maxBytes: Int = ConfigFile.defaultMaxBytes) {
        self.url = url
        self.defaults = defaults
        self.maxBytes = maxBytes
        self._current = defaults
    }

    @discardableResult
    public func reload() -> Result<T, ConfigError> {
        // The target's size (a dotfiles-style symlink is followed), read with `attributesOfItem`: URL
        // resource values are cached per URL and would miss a rewrite.
        let target = url.resolvingSymlinksInPath().path
        if let size = (try? FileManager.default.attributesOfItem(atPath: target))?[.size] as? Int, size > maxBytes {
            let limit = ByteCountFormatter.string(fromByteCount: Int64(maxBytes), countStyle: .file)
            return fail(ConfigError(message: "\(Self.tooLargeMessage) (over \(limit)), so it wasn’t read.", line: nil,
                                    isTooLarge: true))
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return lock.withLock {
                _current = defaults
                _lastError = nil
                return .success(defaults)
            }
        } catch {
            return fail(ConfigError(message: error.localizedDescription, line: nil))
        }

        // JSONSerialization reports a character index; JSONDecoder does not.
        do {
            _ = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch let error as NSError {
            let index = error.userInfo["NSJSONSerializationErrorIndex"] as? Int
            let message = (error.userInfo[NSDebugDescriptionErrorKey] as? String) ?? error.localizedDescription
            return fail(ConfigError(message: message, line: index.map { Self.line(at: $0, in: data) }))
        }
        do {
            let value = try JSONDecoder().decode(T.self, from: data)
            return lock.withLock {
                _current = value
                _lastError = nil
                return .success(value)
            }
        } catch {
            return fail(ConfigError(message: Self.describe(error), line: nil))
        }
    }

    /// Writes `value` (atomically). `prepare` may rewrite the encoded bytes first (e.g. to keep keys
    /// the type doesn't know). Returns the bytes written. A symlink is written through to its target
    /// (the link stays a link), and the target's permissions are kept, as `FileIO.save` does.
    @discardableResult
    public func save(_ value: T, prepare: ((Data) throws -> Data)? = nil) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        if let prepare { data = try prepare(data) }
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let target = url.resolvingSymlinksInPath()
        let permissions = (try? fm.attributesOfItem(atPath: target.path))?[.posixPermissions] as? NSNumber
        try data.write(to: target, options: .atomic)
        if let permissions {
            try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path)
        }
        lock.withLock {
            _current = value
            _lastError = nil
        }
        return data
    }

    /// The file's stamp, if the file now holds exactly `written`; nil if something else wrote it
    /// in between (then the next reload reads it instead of taking it for our own write).
    public func stamp(ifHolding written: Data) -> FileStamp? {
        guard let stamp = FileIO.stamp(of: url), (try? Data(contentsOf: url)) == written else { return nil }
        return stamp
    }

    private func fail(_ error: ConfigError) -> Result<T, ConfigError> {
        lock.withLock { _lastError = error }
        return .failure(error)
    }

    /// `index` counts bytes, clamped to the data; the line is 1-based.
    private static func line(at index: Int, in data: Data) -> Int {
        let end = min(max(index, 0), data.count)
        return data.prefix(end).reduce(1) { $0 + ($1 == 0x0A ? 1 : 0) }
    }

    private static func describe(_ error: Error) -> String {
        if let e = error as? DecodingError {
            switch e {
            case .typeMismatch(_, let c), .valueNotFound(_, let c), .keyNotFound(_, let c), .dataCorrupted(let c):
                let path = c.codingPath.map(\.stringValue).joined(separator: ".")
                return path.isEmpty ? c.debugDescription : "\(path): \(c.debugDescription)"
            @unknown default: break
            }
        }
        return error.localizedDescription
    }
}
