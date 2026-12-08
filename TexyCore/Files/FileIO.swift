import Foundation

public struct FileStamp: Codable, Sendable, Equatable {
    public var modDate: Date
    public var size: Int64

    public init(modDate: Date, size: Int64) {
        self.modDate = modDate
        self.size = size
    }
}

public struct LoadedFile: Sendable {
    public var decoded: DecodedFile
    public var stamp: FileStamp
    public var detection: DetectionMethod
    /// Set by the app's readers (off the main thread for large files): the length of a line the
    /// editor won't display (`LongLines.overlongRightToLeftLine`), or nil. `FileIO.load` leaves it nil.
    public var overlongRightToLeftLine: Int?

    public init(decoded: DecodedFile, stamp: FileStamp, detection: DetectionMethod) {
        self.decoded = decoded
        self.stamp = stamp
        self.detection = detection
    }
}

public enum FileIOError: Error, Equatable {
    case notFound
    case fileMissing
    case tooLarge(bytes: Int64)
    case binary
    case readFailed(String)
    case writeFailed(String)
}

public enum FileIO {
    public static let maxOpenBytes: Int64 = 500 * 1024 * 1024
    public static let asyncThresholdBytes: Int64 = 2 * 1024 * 1024

    public static func load(
        _ url: URL,
        fallback: String.Encoding,
        forceEncoding: String.Encoding? = nil,
        allowBinary: Bool = false
    ) throws(FileIOError) -> LoadedFile {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { throw .notFound }
        // Stamp first: if the file changes while we read, the stamp is older and
        // the next check reports a change rather than hiding it.
        guard let stamp = stamp(of: url) else { throw .readFailed("Cannot read file attributes.") }
        if stamp.size > maxOpenBytes { throw .tooLarge(bytes: stamp.size) }

        let data: Data
        do { data = try Data(contentsOf: url) } catch {
            throw .readFailed(error.localizedDescription)
        }

        if let forced = forceEncoding {
            do {
                let decoded = try TextCodec.decode(data, encoding: forced, hasBOM: false)
                return LoadedFile(decoded: decoded, stamp: stamp, detection: decoded.hasBOM ? .bom : .fallback)
            } catch {
                throw .readFailed("The file cannot be decoded as \(EncodingCatalog.info(for: forced).name).")
            }
        }

        switch EncodingDetector.detect(data, fallback: fallback) {
        case let .text(encoding, hasBOM, method):
            do {
                let decoded = try TextCodec.decode(data, encoding: encoding, hasBOM: hasBOM)
                return LoadedFile(decoded: decoded, stamp: stamp, detection: method)
            } catch {
                throw .readFailed("The file cannot be decoded.")
            }
        case .binary:
            guard allowBinary else { throw .binary }
            // Lossless by construction: try the caller's fallback, then ISO-8859-1 (every byte maps).
            for enc in [fallback, .isoLatin1] {
                if let decoded = try? TextCodec.decode(data, encoding: enc, hasBOM: false) {
                    return LoadedFile(decoded: decoded, stamp: stamp, detection: .fallback)
                }
            }
            throw .readFailed("The file cannot be decoded.")
        }
    }

    /// Encodes first (so `CodecError` surfaces before touching disk), then writes atomically,
    /// preserving POSIX permissions. A symlink is written through to its target.
    public static func save(
        _ text: String, to url: URL, encoding: String.Encoding, hasBOM: Bool, lineEnding: LineEnding,
        createIfMissing: Bool = false
    ) throws -> FileStamp {
        let data = try TextCodec.encode(text, encoding: encoding, hasBOM: hasBOM, lineEnding: lineEnding)
        let target = url.resolvingSymlinksInPath()
        let fm = FileManager.default
        let exists = fm.fileExists(atPath: target.path)
        if !exists && !createIfMissing { throw FileIOError.fileMissing }
        if exists {
            // .atomic renames over the original, which would bypass a read-only file's protection.
            guard fm.isWritableFile(atPath: target.path) else {
                throw FileIOError.writeFailed("\(target.lastPathComponent) is read-only")
            }
            // Replacing needs write access to the directory too; fail before touching anything.
            guard fm.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
                throw FileIOError.writeFailed("The folder containing \(target.lastPathComponent) is read-only")
            }
        }
        let permissions = (try? fm.attributesOfItem(atPath: target.path))?[.posixPermissions] as? NSNumber
        do {
            try data.write(to: target, options: .atomic)
            if let permissions {
                try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: target.path)
            }
        } catch {
            throw FileIOError.writeFailed(error.localizedDescription)
        }
        guard let stamp = stamp(of: target) else {
            throw FileIOError.writeFailed("The file could not be read back after saving.")
        }
        return stamp
    }

    public static func stamp(of url: URL) -> FileStamp? {
        // Resolve symlinks so the stamp (and size guard) describe the target, not the link.
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.resolvingSymlinksInPath().path),
              let date = attrs[.modificationDate] as? Date,
              let size = (attrs[.size] as? NSNumber)?.int64Value
        else { return nil }
        return FileStamp(modDate: date, size: size)
    }
}

/// Equal for the same underlying file reached via symlinks, `..`, or case variants.
// @unchecked: `key` is an immutable value (NSObject identifier or String), never mutated after init.
public struct FileIdentity: Hashable, @unchecked Sendable {
    private let key: AnyHashable

    public init(_ url: URL) {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        if let id = (try? resolved.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier,
           let hashable = id as? AnyHashable {
            key = hashable
        } else {
            key = AnyHashable(resolved.path)
        }
    }
}
