import Foundation
import Testing
@testable import FotoSSD

struct WriteProbeTests {
    @Test func probeSucceedsAndLeavesNoFiles() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }

        let result = try WriteProbe.run(in: tmp.url)

        #expect(result.bytes == WriteProbe.size)
        #expect(try tmp.contents(of: tmp.url).isEmpty)
    }

    @Test func probeInReadOnlyFolderFailsWithPermissionError() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: tmp.url.path)

        #expect(throws: DestinationError.permissionDenied) {
            do {
                _ = try WriteProbe.run(in: tmp.url)
            } catch {
                throw DestinationError.from(error)
            }
        }
    }

    @Test func probeInMissingFolderIsNotReachable() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let missing = tmp.url.appendingPathComponent("gone", isDirectory: true)

        #expect(throws: DestinationError.notReachable) {
            do {
                _ = try WriteProbe.run(in: missing)
            } catch {
                throw DestinationError.from(error)
            }
        }
    }
}

struct DurableIOTests {
    @Test func createReadRemoveRoundTrip() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let url = tmp.url.appendingPathComponent("a.bin")
        let data = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

        try DurableIO.createFile(at: url, contents: data)
        #expect(try DurableIO.readAll(at: url, bypassCache: true) == data)
        #expect(try DurableIO.readAll(at: url, bypassCache: false) == data)

        try DurableIO.remove(url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func createFailsIfFileExists() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let url = tmp.url.appendingPathComponent("a.bin")
        try DurableIO.createFile(at: url, contents: Data([1, 2, 3]))

        let error = try #require(throws: FileIOError.self) {
            try DurableIO.createFile(at: url, contents: Data([4]))
        }
        #expect(error.code == EEXIST)
        // The original file is untouched (not removed by the failed create).
        #expect(try DurableIO.readAll(at: url, bypassCache: false) == Data([1, 2, 3]))
    }

    @Test func renameMovesFile() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let source = tmp.url.appendingPathComponent("x.tmp")
        let target = tmp.url.appendingPathComponent("x.final")
        try DurableIO.createFile(at: source, contents: Data([9]))

        try DurableIO.rename(source, to: target)
        DurableIO.syncDirectory(tmp.url)

        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(try DurableIO.readAll(at: target, bypassCache: false) == Data([9]))
    }

    @Test func readMissingFileReportsENOENT() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let error = try #require(throws: FileIOError.self) {
            try DurableIO.readAll(at: tmp.url.appendingPathComponent("nope"), bypassCache: true)
        }
        #expect(error.code == ENOENT)
    }
}
