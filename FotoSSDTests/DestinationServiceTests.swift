import Foundation
import Testing
@testable import FotoSSD

struct DestinationServiceTests {
    /// The simulator's temporary folder is on the app's own volume, so force "external".
    private let service = DestinationService(localityCheck: { _ in .external })

    @Test func prepareCreatesLayoutMarkerAndRunsProbe() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }

        let prepared = try service.prepare(root: tmp.url)

        #expect(prepared.markerOutcome == .created)
        #expect(prepared.probe.bytes == WriteProbe.size)
        #expect(prepared.locality == .external)
        #expect(FileManager.default.fileExists(atPath: DestinationLayout.volumeFile(in: tmp.url).path))
        #expect(try tmp.contents(of: DestinationLayout.tmpFolder(in: tmp.url)).isEmpty)
        #expect(try tmp.contents(of: tmp.url) == [".fotossd"])
        #expect(!prepared.volume.name.isEmpty)
    }

    @Test func preparingTheSameFolderAgainReusesTheID() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }

        let first = try service.prepare(root: tmp.url)
        let second = try service.prepare(root: tmp.url)

        #expect(second.markerOutcome == .reused)
        #expect(second.marker.id == first.marker.id)
    }

    @Test func internalFolderIsRejectedBeforeWriting() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let internalOnly = DestinationService(localityCheck: { _ in .internalStorage })

        #expect(throws: DestinationError.notExternal) {
            _ = try internalOnly.prepare(root: tmp.url)
        }
        #expect(try tmp.contents(of: tmp.url).isEmpty)
    }

    @Test func undeterminedLocalityIsAccepted() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let unknown = DestinationService(localityCheck: { _ in .undetermined("test") })

        let prepared = try unknown.prepare(root: tmp.url)
        #expect(prepared.markerOutcome == .created)
    }

    @Test func missingFolderIsNotReachable() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }

        #expect(throws: DestinationError.notReachable) {
            _ = try service.prepare(root: tmp.url.appendingPathComponent("unplugged", isDirectory: true))
        }
    }

    @Test func readOnlyFolderIsRejected() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: tmp.url.path)

        #expect(throws: DestinationError.permissionDenied) {
            _ = try service.prepare(root: tmp.url)
        }
    }

    @Test func corruptedMarkerBlocksPrepare() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        try FileManager.default.createDirectory(at: DestinationLayout.internalFolder(in: tmp.url), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: DestinationLayout.volumeFile(in: tmp.url))

        #expect(throws: DestinationError.markerCorrupted) {
            _ = try service.prepare(root: tmp.url)
        }
    }

    @Test func inspectAcceptsMatchingID() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let prepared = try service.prepare(root: tmp.url)

        let volume = try service.inspect(root: tmp.url, expectedID: prepared.marker.id)
        #expect(volume.name == prepared.volume.name)
    }

    @Test func inspectRejectsDifferentOrMissingMarkerWithoutWriting() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }

        // Missing volume.json: nothing is created.
        #expect(throws: DestinationError.markerMismatch) {
            _ = try service.inspect(root: tmp.url, expectedID: UUID().uuidString.lowercased())
        }
        #expect(try tmp.contents(of: tmp.url).isEmpty)

        // Different id.
        _ = try service.prepare(root: tmp.url)
        #expect(throws: DestinationError.markerMismatch) {
            _ = try service.inspect(root: tmp.url, expectedID: UUID().uuidString.lowercased())
        }
    }

    @Test func inspectMissingFolderIsNotReachable() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }

        #expect(throws: DestinationError.notReachable) {
            _ = try service.inspect(root: tmp.url.appendingPathComponent("unplugged"), expectedID: "x")
        }
    }
}
