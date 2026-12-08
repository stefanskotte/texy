import Testing
import Foundation
@testable import TexyCore

struct FileIOTests {
    @Test func loadDetectsAndNormalizes() throws {
        let url = try TempDir.file("a.txt", Data("x\r\ny\r\n".utf8))
        let f = try FileIO.load(url, fallback: .windowsCP1252)
        #expect(f.decoded.text == "x\ny\n" && f.decoded.lineEnding == .crlf && f.decoded.encoding == .utf8)
        #expect(f.stamp.size == 6)
        #expect(f.stamp == FileIO.stamp(of: url))
    }

    @Test func saveRoundTripIsByteIdentical() throws {
        let original = Data([0xFF, 0xFE]) + "a\r\nб\r\n".data(using: .utf16LittleEndian)!
        let url = try TempDir.file("u16.txt", original)
        let f = try FileIO.load(url, fallback: .windowsCP1252)
        let stamp = try FileIO.save(f.decoded.text, to: url, encoding: f.decoded.encoding,
                                    hasBOM: f.decoded.hasBOM, lineEnding: f.decoded.lineEnding)
        #expect(try Data(contentsOf: url) == original)
        #expect(stamp == FileIO.stamp(of: url))
    }

    @Test func binaryRefusedUnlessAllowed() throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52])
        let url = try TempDir.file("p.png", png)
        #expect(throws: FileIOError.binary) { try FileIO.load(url, fallback: .windowsCP1252) }
        let f = try FileIO.load(url, fallback: .windowsCP1252, allowBinary: true)
        #expect(f.detection == .fallback)
        // Whatever encoding was picked must round-trip the bytes.
        let back = try TextCodec.encode(f.decoded.text, encoding: f.decoded.encoding,
                                        hasBOM: f.decoded.hasBOM, lineEnding: f.decoded.lineEnding)
        #expect(back == png)
    }

    @Test func allowBinaryFallsBackToLatin1WhenFallbackLossy() throws {
        // 0x81 is undefined in Windows-1252, so the caller's fallback is not lossless.
        let data = Data([0x81, 0x00, 0x8D, 0x00, 0xFF])
        let url = try TempDir.file("b.bin", data)
        let f = try FileIO.load(url, fallback: .windowsCP1252, allowBinary: true)
        #expect(f.decoded.encoding == .isoLatin1 || f.decoded.encoding == .windowsCP1252)
        let back = try TextCodec.encode(f.decoded.text, encoding: f.decoded.encoding,
                                        hasBOM: f.decoded.hasBOM, lineEnding: f.decoded.lineEnding)
        #expect(back == data)
    }

    @Test func tooLargeRefused() throws {
        let url = try TempDir.file("big.bin", Data())
        let h = try FileHandle(forWritingTo: url)
        try h.truncate(atOffset: UInt64(FileIO.maxOpenBytes) + 1)
        try h.close()
        #expect(throws: FileIOError.tooLarge(bytes: FileIO.maxOpenBytes + 1)) {
            try FileIO.load(url, fallback: .windowsCP1252)
        }
    }

    @Test func missingFileIsNotFound() throws {
        let url = try TempDir.make().appending(path: "nope.txt")
        #expect(throws: FileIOError.notFound) { try FileIO.load(url, fallback: .utf8) }
        #expect(FileIO.stamp(of: url) == nil)
    }

    @Test func writeToReadOnlyLocationThrows() throws {
        let dir = try TempDir.make()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        do {
            _ = try FileIO.save("x", to: dir.appending(path: "n.txt"), encoding: .utf8, hasBOM: false,
                                lineEnding: .lf, createIfMissing: true)
            Issue.record("expected failure")
        } catch let e as FileIOError {
            guard case .writeFailed = e else { Issue.record("wrong error \(e)"); return }
        }
    }

    @Test func readOnlyFileIsNotOverwritten() throws {
        let url = try TempDir.file("ro.txt", Data("keep".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        do {
            _ = try FileIO.save("new", to: url, encoding: .utf8, hasBOM: false, lineEnding: .lf)
            Issue.record("expected failure")
        } catch let e as FileIOError {
            guard case .writeFailed = e else { Issue.record("wrong error \(e)"); return }
        }
        #expect(try Data(contentsOf: url) == Data("keep".utf8))
    }

    @Test func existingFileInReadOnlyDirectoryIsNotReplaced() throws {
        let url = try TempDir.file("f.txt", Data("keep".utf8))
        let dir = url.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        do {
            _ = try FileIO.save("new", to: url, encoding: .utf8, hasBOM: false, lineEnding: .lf)
            Issue.record("expected failure")
        } catch let e as FileIOError {
            guard case .writeFailed = e else { Issue.record("wrong error \(e)"); return }
        }
        #expect(try Data(contentsOf: url) == Data("keep".utf8))
    }

    @Test func deletedFileIsMissingUnlessCreateRequested() throws {
        let url = try TempDir.file("gone.txt", Data("a".utf8))
        try FileManager.default.removeItem(at: url)
        #expect(throws: FileIOError.fileMissing) {
            try FileIO.save("x", to: url, encoding: .utf8, hasBOM: false, lineEnding: .lf)
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
        _ = try FileIO.save("x", to: url, encoding: .utf8, hasBOM: false, lineEnding: .lf, createIfMissing: true)
        #expect(try String(contentsOf: url, encoding: .utf8) == "x")
    }

    @Test func danglingSymlinkIsMissingAndLinkStays() throws {
        let dir = try TempDir.make()
        let link = dir.appending(path: "dangling.txt")
        let target = dir.appending(path: "nowhere.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: FileIOError.fileMissing) {
            try FileIO.save("x", to: link, encoding: .utf8, hasBOM: false, lineEnding: .lf)
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
    }

    @Test func stampAndSizeGuardFollowSymlinks() throws {
        let target = try TempDir.file("t.txt", Data(repeating: 0x61, count: 5000))
        let link = target.deletingLastPathComponent().appending(path: "l.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(FileIO.stamp(of: link) == FileIO.stamp(of: target))
        #expect(FileIO.stamp(of: link)?.size == 5000)
        let f = try FileIO.load(link, fallback: .utf8)
        #expect(f.stamp == FileIO.stamp(of: target))

        let big = try TempDir.file("big.bin", Data())
        let h = try FileHandle(forWritingTo: big)
        try h.truncate(atOffset: UInt64(FileIO.maxOpenBytes) + 1)
        try h.close()
        let bigLink = big.deletingLastPathComponent().appending(path: "biglink.bin")
        try FileManager.default.createSymbolicLink(at: bigLink, withDestinationURL: big)
        #expect(throws: FileIOError.tooLarge(bytes: FileIO.maxOpenBytes + 1)) {
            try FileIO.load(bigLink, fallback: .utf8)
        }
    }

    @Test func unrepresentableThrowsBeforeTouchingDisk() throws {
        let url = try TempDir.file("keep.txt", Data("original".utf8))
        #expect(throws: CodecError.self) {
            try FileIO.save("б", to: url, encoding: .ascii, hasBOM: false, lineEnding: .lf)
        }
        #expect(try Data(contentsOf: url) == Data("original".utf8))
    }

    @Test func savePreservesPermissions() throws {
        let url = try TempDir.file("p.txt", Data("a".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        _ = try FileIO.save("changed", to: url, encoding: .utf8, hasBOM: false, lineEnding: .lf)
        let perms = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        #expect(perms == 0o600)
        #expect(try String(contentsOf: url, encoding: .utf8) == "changed")
    }

    @Test func saveThroughSymlinkKeepsLink() throws {
        let target = try TempDir.file("target.txt", Data("a".utf8))
        let link = target.deletingLastPathComponent().appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        _ = try FileIO.save("via link", to: link, encoding: .utf8, hasBOM: false, lineEnding: .lf)
        #expect((try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil)
        #expect(try String(contentsOf: target, encoding: .utf8) == "via link")
    }

    @Test func identityResolvesSymlinksAndCase() throws {
        let url = try TempDir.file("Note.txt", Data("a".utf8))
        let dir = url.deletingLastPathComponent()
        let link = dir.appending(path: "link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: url)
        #expect(FileIdentity(url) == FileIdentity(link))
        #expect(FileIdentity(url) == FileIdentity(dir.appending(path: "sub/../Note.txt")))
        let other = dir.appending(path: "Other.txt")
        try Data("b".utf8).write(to: other)
        #expect(FileIdentity(url) != FileIdentity(other))
        let caseInsensitive = (try? dir.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?
            .volumeSupportsCaseSensitiveNames == false
        if caseInsensitive {
            #expect(FileIdentity(url) == FileIdentity(dir.appending(path: "note.txt")))
        }
    }

    @Test func forcedEncodingReopens() throws {
        let cyr = "Привет".data(using: .windowsCP1251)!
        let url = try TempDir.file("c.txt", cyr)
        let f = try FileIO.load(url, fallback: .windowsCP1252, forceEncoding: .windowsCP1252)
        #expect(f.decoded.encoding == .windowsCP1252)
        #expect(f.decoded.text != "Привет")
        #expect(f.decoded.text == String(data: cyr, encoding: .windowsCP1252))
    }

    @Test func forcedEncodingUndecodableIsReadFailed() throws {
        let url = try TempDir.file("u.txt", Data([0x61, 0x62, 0x63]))  // odd length: invalid UTF-16
        do {
            _ = try FileIO.load(url, fallback: .windowsCP1252, forceEncoding: .utf16LittleEndian)
            Issue.record("expected failure")
        } catch {
            guard case .readFailed = error else { Issue.record("wrong error \(error)"); return }
        }
    }

    @Test func forcedEncodingHonorsMatchingBOM() throws {
        let url = try TempDir.file("b.txt", Data([0xEF, 0xBB, 0xBF]) + Data("hi".utf8))
        let f = try FileIO.load(url, fallback: .windowsCP1252, forceEncoding: .utf8)
        #expect(f.decoded.hasBOM && f.decoded.text == "hi")
    }
}
