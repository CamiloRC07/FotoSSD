import Foundation
import Testing
@testable import FotoSSD

struct VolumeMarkerTests {
    private func prepareRoot(_ tmp: TemporaryDirectory) throws -> URL {
        let root = tmp.url
        try FileManager.default.createDirectory(at: DestinationLayout.tmpFolder(in: root), withIntermediateDirectories: true)
        return root
    }

    @Test func createsMarkerWhenMissing() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let root = try prepareRoot(tmp)

        let (marker, outcome) = try VolumeMarkerStore.loadOrCreate(root: root)

        #expect(outcome == .created)
        #expect(marker.formatVersion == 1)
        #expect(UUID(uuidString: marker.id) != nil)
        #expect(marker.id == marker.id.lowercased())

        // File on disk has exactly the spec's keys and round-trips.
        let data = try Data(contentsOf: DestinationLayout.volumeFile(in: root))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["id", "createdAt", "formatVersion"])
        #expect(try VolumeMarker.decode(data) == marker)

        // No temporary file left behind.
        #expect(try tmp.contents(of: DestinationLayout.tmpFolder(in: root)).isEmpty)
    }

    @Test func reusesExistingMarkerWithoutRewritingIt() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let root = try prepareRoot(tmp)

        let (first, _) = try VolumeMarkerStore.loadOrCreate(root: root)
        let fileURL = DestinationLayout.volumeFile(in: root)
        let bytesBefore = try Data(contentsOf: fileURL)

        let (second, outcome) = try VolumeMarkerStore.loadOrCreate(root: root)

        #expect(outcome == .reused)
        #expect(second == first)
        #expect(try Data(contentsOf: fileURL) == bytesBefore)
    }

    @Test func readReturnsNilWhenMissing() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        #expect(try VolumeMarkerStore.read(root: tmp.url) == nil)
    }

    @Test func corruptedMarkerIsRejectedAndLeftUntouched() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let root = try prepareRoot(tmp)
        let fileURL = DestinationLayout.volumeFile(in: root)
        let garbage = Data("{\"id\": \"not-a-uuid\", \"createdAt\": ".utf8)
        try garbage.write(to: fileURL)

        #expect(throws: DestinationError.markerCorrupted) {
            _ = try VolumeMarkerStore.loadOrCreate(root: root)
        }
        #expect(try Data(contentsOf: fileURL) == garbage)
    }

    @Test func invalidIDIsCorrupted() throws {
        let json = #"{"createdAt":"2026-12-01T10:00:00-03:00","formatVersion":1,"id":"hello"}"#
        #expect(throws: DestinationError.markerCorrupted) {
            _ = try VolumeMarker.decode(Data(json.utf8))
        }
    }

    @Test func newerFormatIsRejectedAndLeftUntouched() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let root = try prepareRoot(tmp)
        let fileURL = DestinationLayout.volumeFile(in: root)
        let future = Data(#"{"createdAt":"2030-01-01T00:00:00Z","formatVersion":2,"id":"3f2b8c9e-6a51-4c1e-9d0a-2b7f4e8c1a6d","extra":true}"#.utf8)
        try future.write(to: fileURL)

        #expect(throws: DestinationError.markerUnsupportedVersion(2)) {
            _ = try VolumeMarkerStore.loadOrCreate(root: root)
        }
        #expect(try Data(contentsOf: fileURL) == future)
    }

    @Test func acceptsUppercaseIDWrittenByHand() throws {
        let json = #"{"createdAt":"2026-12-01T10:00:00-03:00","formatVersion":1,"id":"3F2B8C9E-6A51-4C1E-9D0A-2B7F4E8C1A6D"}"#
        let marker = try VolumeMarker.decode(Data(json.utf8))
        #expect(marker.id == "3F2B8C9E-6A51-4C1E-9D0A-2B7F4E8C1A6D")
    }

    @Test func createdAtIsISO8601WithOffset() throws {
        let date = Date(timeIntervalSince1970: 1_764_590_400)  // 2025-12-01T12:00:00Z
        let marker = VolumeMarker.make(now: date, timeZone: try #require(TimeZone(identifier: "America/Santiago")))
        #expect(marker.createdAt == "2025-12-01T09:00:00-03:00")
    }
}
