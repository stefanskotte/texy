import Foundation

/// Per-test scratch directories under the system temp folder.
enum TempDir {
    static func make() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "TexyTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func file(_ name: String, _ data: Data) throws -> URL {
        let url = try make().appending(path: name)
        try data.write(to: url)
        return url
    }
}
