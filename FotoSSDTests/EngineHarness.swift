import Foundation
import Testing
@testable import FotoSSD

/// A destination folder (with `volume.json`), an in-memory database and a fake photo library with
/// one album, to run `CopyEngine` / `JobRunner` end to end in tests.
final class EngineHarness: @unchecked Sendable {
    let tmp: TemporaryDirectory
    let destinationID: String
    let source: FakePhotoSource
    let album: AlbumSummary
    let assets: [FakePhotoSource.Asset]
    private(set) var database: AppDatabase
    let sleeps = Recorder<Double>()
    /// Free space reported for the SSD.
    var freeSpace: Int64? = 50_000_000_000
    static let utc = TimeZone(secondsFromGMT: 0)!
    static let now = Date(timeIntervalSince1970: 1_796_148_794)  // 2026-12-01 18:13:14 UTC

    var root: URL { tmp.url }
    var albumFolder: URL { root.appendingPathComponent("Vacaciones 2024", isDirectory: true) }
    var tmpFolder: URL { DestinationLayout.tmpFolder(in: root) }

    init(assets: [FakePhotoSource.Asset]) throws {
        tmp = try TemporaryDirectory()
        destinationID = try DestinationService(localityCheck: { _ in .external }).prepare(root: tmp.url).marker.id
        database = try AppDatabase.inMemory()
        self.assets = assets
        album = AlbumSummary(id: "ALBUM/L0/040", title: "Vacaciones 2024", kind: .user, photoCount: assets.count)
        source = FakePhotoSource(assets: assets, albumAssets: [album.id: assets.map(\.info.localIdentifier)])
        try activateDestination()
    }

    deinit {
        tmp.remove()
    }

    /// "SSD manda": the app lost its database (deleted and reinstalled).
    func replaceDatabase() throws {
        database = try AppDatabase.inMemory()
        try activateDestination()
    }

    private func activateDestination() throws {
        try DestinationRepository(database: database).activate(id: destinationID, displayName: "SSD", bookmark: Data([1]))
    }

    var repository: JobRepository { JobRepository(database: database) }

    func dependencies(fileSystem: any CopyFileSystem = DurableCopyFileSystem(), faultHook: FaultHook? = nil) -> JobDependencies {
        let sleeps = self.sleeps
        let free = freeSpace
        return JobDependencies(
            source: source,
            repository: repository,
            fileSystem: fileSystem,
            timeZone: Self.utc,
            appBuild: "42",
            now: { Self.now },
            sleep: { seconds in sleeps.append(seconds) },
            freeSpace: { _ in free },
            faultHook: faultHook
        )
    }

    func engine(fileSystem: any CopyFileSystem = DurableCopyFileSystem(), faultHook: FaultHook? = nil) -> CopyEngine {
        CopyEngine(dependencies: dependencies(fileSystem: fileSystem, faultHook: faultHook))
    }

    func start(_ engine: CopyEngine) async -> JobOutcome {
        await engine.start(album: album, root: root, destinationID: destinationID, onProgress: { _ in })
    }

    func resume(_ engine: CopyEngine, jobID: Int64) async -> JobOutcome {
        await engine.resume(jobID: jobID, root: root, destinationID: destinationID, onProgress: { _ in })
    }

    // MARK: - SSD contents

    func albumFiles() throws -> [String] {
        try tmp.contents(of: albumFolder)
    }

    func mediaFiles() throws -> [String] {
        try albumFiles().filter { $0 != ManifestFile.fileName }
    }

    func tmpFiles() throws -> [String] {
        try tmp.contents(of: tmpFolder)
    }

    func manifest() throws -> ManifestSnapshot {
        try ManifestFile.read(albumFolder: albumFolder)
    }

    /// Every invariant of spec §7.2 / §16.1 after a run: no tmp leftovers, every media file has
    /// exactly one manifest row whose SHA-256 matches the file (so it was verified), no duplicates
    /// or `_2` copies, and every asset of the album is covered.
    func expectConsistent(expectedFiles: Int) throws {
        #expect(try tmpFiles().isEmpty)
        let snapshot = try manifest()
        #expect(!snapshot.hasIncompleteTail)
        let files = try mediaFiles()
        #expect(files.count == expectedFiles)
        #expect(!files.contains { $0.contains("_2.") })
        #expect(snapshot.rows.count == expectedFiles)
        #expect(Set(snapshot.rows.map(\.fileName)) == Set(files))
        for row in snapshot.rows {
            let digest = try DurableIO.digest(of: albumFolder.appendingPathComponent(row.fileName), bypassCache: true)
            #expect(digest.sha256 == row.sha256, "\(row.fileName)")
            #expect(digest.size == row.sizeBytes, "\(row.fileName)")
        }
        let index = ManifestIndex(rows: snapshot.rows, existingFiles: Set(files))
        for asset in assets {
            #expect(index.covers(assetLocalID: asset.info.localIdentifier, isLivePhoto: asset.info.isLivePhoto))
        }
    }
}

enum HarnessError: Error {
    case unexpected(String)
}

/// The job of a `.finished` outcome.
func finishedJob(_ outcome: JobOutcome) throws -> JobRecord {
    guard case .finished(let job) = outcome else {
        Issue.record("Expected a finished job, got \(outcome)")
        throw HarnessError.unexpected("\(outcome)")
    }
    return job
}

/// The job and reason of a `.paused` outcome.
func pausedJob(_ outcome: JobOutcome) throws -> (JobRecord, PauseReason, CopyError?) {
    guard case .paused(let job, let reason, let error) = outcome else {
        Issue.record("Expected a paused job, got \(outcome)")
        throw HarnessError.unexpected("\(outcome)")
    }
    return (job, reason, error)
}

/// Thread-safe list of values (e.g. the retry delays requested).
final class Recorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [Value] = []

    func append(_ value: Value) {
        lock.lock(); stored.append(value); lock.unlock()
    }

    var values: [Value] {
        lock.lock(); defer { lock.unlock() }
        return stored
    }
}

extension TestData {
    /// A Live Photo with its own content (`seed`) and date (`hoursAfter` the base date).
    static func live(_ id: String, seed: UInt8, hoursAfter: Double = 0) -> FakePhotoSource.Asset {
        FakePhotoSource.Asset(
            info: PhotoAssetInfo(localIdentifier: id, creationDate: creationDate.addingTimeInterval(hoursAfter * 3_600), isLivePhoto: true),
            resources: [
                (resource(id, .photo, "IMG_\(seed).HEIC"), bytes(9_000 + Int(seed) * 10, seed: seed)),
                (resource(id, .pairedVideo, "IMG_\(seed).MOV", uti: "com.apple.quicktime-movie"), bytes(6_000 + Int(seed) * 10, seed: seed &+ 100)),
            ]
        )
    }

    /// A still photo with its own content and date.
    static func still(_ id: String, seed: UInt8, hoursAfter: Double = 0) -> FakePhotoSource.Asset {
        FakePhotoSource.Asset(
            info: PhotoAssetInfo(localIdentifier: id, creationDate: creationDate.addingTimeInterval(hoursAfter * 3_600), isLivePhoto: false),
            resources: [(resource(id, .photo, "IMG_\(seed).JPG", uti: "public.jpeg"), bytes(5_000 + Int(seed) * 10, seed: seed))]
        )
    }

    /// Two Live Photos and a still photo: 5 files.
    static func smallAlbum() -> [FakePhotoSource.Asset] {
        [live("L1/L0/001", seed: 11, hoursAfter: 0), still("S2/L0/001", seed: 22, hoursAfter: 1), live("L3/L0/001", seed: 33, hoursAfter: 2)]
    }
}
