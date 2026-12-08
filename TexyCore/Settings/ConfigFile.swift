import Foundation

public struct ConfigError: LocalizedError, Equatable {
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

    /// The message, with the line of a syntax error when known: what a user sees.
    public var errorDescription: String? { line.map { "\(message) (line \($0))" } ?? message }

    /// The config file is a symlink whose target doesn't exist: writing would replace the link.
    static func danglingSymlink(_ url: URL) -> ConfigError {
        ConfigError(message: "\(url.lastPathComponent) is a symbolic link to a file that doesn’t exist, "
                    + "so it wasn’t written. Fix or remove the link.")
    }

    /// The config file is a symlink that leads back to itself.
    static func symlinkLoop(_ url: URL) -> ConfigError {
        ConfigError(message: "\(url.lastPathComponent) is a symbolic link that loops back on itself, "
                    + "so it wasn’t written. Fix or remove the link.")
    }

    /// The file (or a symlink's target) can't be written: an atomic write would bypass that.
    static func readOnly(_ target: URL) -> ConfigError {
        ConfigError(message: "\(target.lastPathComponent) is read-only, so it wasn’t written.")
    }

    static func readOnlyFolder(_ target: URL) -> ConfigError {
        ConfigError(message: "The folder containing \(target.lastPathComponent) is read-only, so it wasn’t written.")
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
    /// (the link stays a link), and the target's permissions are kept, as `FileIO.save` does. A
    /// symlink to a missing file, a symlink loop and a read-only file are refused (`ConfigError`):
    /// an atomic write would replace the link or bypass the protection. A new file gets 0644.
    @discardableResult
    public func save(_ value: T, prepare: ((Data) throws -> Data)? = nil) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let target = try writeTarget()
        if let prepare { data = try prepare(data) }
        // Only a real file's permissions are kept; a new file gets 0644 whatever the umask.
        let permissions = target.exists
            ? (try? fm.attributesOfItem(atPath: target.url.path))?[.posixPermissions] as? NSNumber
            : NSNumber(value: 0o644)
        try data.write(to: target.url, options: .atomic)
        if let permissions {
            try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.url.path)
        }
        lock.withLock {
            _current = value
            _lastError = nil
        }
        return data
    }

    /// Where a save writes: the file, or the end of its symlink chain; whether that file exists.
    /// `resolvingSymlinksInPath` stops at a link it can't follow (target missing, or a loop), so a
    /// link left at the end means the write would replace it.
    private func writeTarget() throws -> (url: URL, exists: Bool) {
        let target = url.resolvingSymlinksInPath()
        var info = stat()
        guard lstat(target.path, &info) == 0 else { return (target, false) }   // nothing there: a new file
        if info.st_mode & S_IFMT == S_IFLNK {
            var followed = stat()
            if stat(target.path, &followed) != 0, errno == ELOOP { throw ConfigError.symlinkLoop(url) }
            throw ConfigError.danglingSymlink(url)
        }
        let fm = FileManager.default
        guard fm.isWritableFile(atPath: target.path) else { throw ConfigError.readOnly(target) }
        guard fm.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
            throw ConfigError.readOnlyFolder(target)
        }
        return (target, true)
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
