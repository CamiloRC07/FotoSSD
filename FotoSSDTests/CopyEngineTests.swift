import Foundation
import GRDB
import Testing
@testable import FotoSSD

/// Spec §7 end to end with a fake photo library and a temporary folder as the SSD.
struct CopyEngineTests {
    @Test func copiesTheWholeAlbumWithManifestAndDatabase() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())

        let job = try finishedJob(await harness.start(harness.engine()))

        #expect(job.state == .completed)
        #expect(job.totalItems == 3)
        #expect(job.doneItems == 3)
        #expect(job.skippedItems == 0)
        #expect(job.failedItems == 0)
        #expect(job.albumFolder == "Vacaciones 2024")
        try harness.expectConsistent(expectedFiles: 5)

        let rows = try harness.manifest().rows
        // Snapshot order (creationDate ascending); photo row before its video row.
        #expect(rows.map(\.assetLocalID) == ["L1/L0/001", "L1/L0/001", "S2/L0/001", "L3/L0/001", "L3/L0/001"])
        #expect(rows.map(\.resource) == [.photo, .liveVideo, .photo, .photo, .liveVideo])
        let first = try #require(rows.first)
        #expect(first.originalFilename == "IMG_11.HEIC")
        #expect(first.creationDate == "2024-03-15T14:22:33Z")
        #expect(first.copiedAt == "2026-12-01T18:13:14Z")
        #expect(first.albumLocalID == harness.album.id)
        #expect(first.appBuild == "42")
        // The video shares the photo's base name.
        #expect(rows[1].fileName == rows[0].fileName.replacingOccurrences(of: ".HEIC", with: ".MOV"))
        // Raw bytes: BOM first.
        let raw = try Data(contentsOf: ManifestFile.url(in: harness.albumFolder))
        #expect(Array(raw.prefix(3)) == [0xEF, 0xBB, 0xBF])

        let items = try harness.repository.items(jobID: try #require(job.id))
        #expect(items.allSatisfy { $0.state == .done && $0.attempts == 0 && $0.photoSHA256 != nil })
        #expect(items.filter(\.isLivePhoto).allSatisfy { $0.videoFileName != nil })
        #expect(job.bytesWritten == items.reduce(0) { $0 + $1.bytes })
    }

    @Test func runningTheAlbumAgainSkipsEverything() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        _ = try finishedJob(await harness.start(harness.engine()))
        let manifestBefore = try Data(contentsOf: ManifestFile.url(in: harness.albumFolder))
        let streamsBefore = harness.assets.map { harness.source.streamCount(of: $0.info.localIdentifier) }

        let second = try finishedJob(await harness.start(harness.engine()))

        #expect(second.state == .completed)
        #expect(second.skippedItems == 3)
        #expect(second.doneItems == 0)
        #expect(second.bytesWritten == 0)
        #expect(harness.assets.map { harness.source.streamCount(of: $0.info.localIdentifier) } == streamsBefore)
        #expect(try Data(contentsOf: ManifestFile.url(in: harness.albumFolder)) == manifestBefore)
        try harness.expectConsistent(expectedFiles: 5)
        let items = try harness.repository.items(jobID: try #require(second.id))
        #expect(items.allSatisfy { $0.state == .skipped && $0.photoFileName != nil })
    }

    @Test func ssdRulesAfterLosingTheDatabase() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        _ = try finishedJob(await harness.start(harness.engine()))
        let filesBefore = try harness.albumFiles()
        let manifestBefore = try Data(contentsOf: ManifestFile.url(in: harness.albumFolder))

        try harness.replaceDatabase()
        let job = try finishedJob(await harness.start(harness.engine()))

        #expect(job.skippedItems == 3)
        #expect(job.doneItems == 0)
        #expect(try harness.albumFiles() == filesBefore)
        #expect(try Data(contentsOf: ManifestFile.url(in: harness.albumFolder)) == manifestBefore)
    }

    @Test func filesWithoutManifestRowAreRecognizedByHash() async throws {
        // Spec §7.2 / §8: like the M2 test copy, or another iPhone (different asset ids).
        let assets = TestData.smallAlbum()
        let harness = try EngineHarness(assets: assets)
        // Register and create the folder like M2 did, then copy one photo without a manifest row.
        let folder = try AlbumFolderResolver(root: harness.root).prepare(albumID: harness.album.id, title: harness.album.title)
        #expect(folder.url == harness.albumFolder)
        let pipeline = ItemPipeline(source: harness.source, timeZone: EngineHarness.utc)
        let early = try await pipeline.copy(asset: assets[0].info, albumFolder: harness.albumFolder, tmpFolder: harness.tmpFolder)

        let job = try finishedJob(await harness.start(harness.engine()))

        #expect(job.doneItems == 3)
        try harness.expectConsistent(expectedFiles: 5)
        let rows = try harness.manifest().rows.filter { $0.assetLocalID == assets[0].info.localIdentifier }
        #expect(rows.map(\.fileName) == early.files.map(\.fileName))
    }

    @Test func transientErrorsAreRetriedAfter1And3Seconds() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        harness.source.failStreams(of: "S2/L0/001", count: 2, with: PhotoSourceError.readFailed(domain: "PHPhotosErrorDomain", code: -1))

        let job = try finishedJob(await harness.start(harness.engine()))

        #expect(job.state == .completed)
        #expect(job.doneItems == 3)
        #expect(harness.sleeps.values == [1, 3])
        let jobID = try #require(job.id)
        let item = try #require(try harness.repository.items(jobID: jobID).first { $0.assetLocalID == "S2/L0/001" })
        #expect(item.state == .done)
        #expect(item.attempts == 2)
        try harness.expectConsistent(expectedFiles: 5)
    }

    @Test func itemFailsAfterThreeRetriesAndTheJobContinues() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        harness.source.failStreams(of: "S2/L0/001", count: 99, with: PhotoSourceError.readFailed(domain: "PHPhotosErrorDomain", code: -1))

        let job = try finishedJob(await harness.start(harness.engine()))

        #expect(job.state == .completedWithFailures)
        #expect(job.doneItems == 2)
        #expect(job.failedItems == 1)
        #expect(harness.sleeps.values == [1, 3, 9])
        #expect(harness.source.streamCount(of: "S2/L0/001") == 4)  // first attempt + 3 retries
        let failed = try harness.repository.items(jobID: try #require(job.id), state: .failed)
        #expect(failed.map(\.assetLocalID) == ["S2/L0/001"])
        #expect(failed.first?.attempts == 4)
        #expect(failed.first?.lastError == CopyError.photoReadFailed(code: -1).problem)
        #expect(try harness.tmpFiles().isEmpty)
        #expect(try harness.mediaFiles().count == 4)
    }

    @Test func hashMismatchCountsAsAFailedAttempt() async throws {
        let harness = try EngineHarness(assets: [TestData.still("S1/L0/001", seed: 5)])

        let job = try finishedJob(await harness.start(harness.engine(fileSystem: CorruptingFileSystem())))

        #expect(job.failedItems == 1)
        #expect(harness.sleeps.values == [1, 3, 9])
        let failed = try harness.repository.items(jobID: try #require(job.id), state: .failed)
        #expect(failed.first?.lastError == CopyError.hashMismatch.problem)
        #expect(try harness.mediaFiles().isEmpty)
        #expect(try harness.tmpFiles().isEmpty)
    }

    @Test func permanentErrorsFailAtOnce() async throws {
        let noOriginal = FakePhotoSource.Asset(
            info: PhotoAssetInfo(localIdentifier: "V/L0/001", creationDate: TestData.creationDate, isLivePhoto: true),
            resources: [(TestData.resource("V/L0/001", .pairedVideo, "IMG_9.MOV"), TestData.bytes(100, seed: 9))]
        )
        let harness = try EngineHarness(assets: [noOriginal, TestData.still("S2/L0/001", seed: 22, hoursAfter: 1)])

        let job = try finishedJob(await harness.start(harness.engine()))

        #expect(job.failedItems == 1)
        #expect(job.doneItems == 1)
        #expect(harness.sleeps.values.isEmpty)
        let failed = try harness.repository.items(jobID: try #require(job.id), state: .failed)
        #expect(failed.first?.attempts == 1)
        #expect(failed.first?.lastError == CopyError.noOriginalResource.problem)
    }

    @Test func photoDeletedAfterTheSnapshotFailsAtOnce() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        let source = harness.source
        source.onStream = { resource in
            if resource.assetLocalIdentifier == "L1/L0/001" { source.delete("S2/L0/001") }
        }

        let job = try finishedJob(await harness.start(harness.engine()))

        #expect(job.totalItems == 3)
        #expect(job.failedItems == 1)
        #expect(harness.sleeps.values.isEmpty)
        let failed = try harness.repository.items(jobID: try #require(job.id), state: .failed)
        #expect(failed.first?.lastError == CopyError.assetNotFound.problem)
    }

    @Test func diskFullPausesWithoutConsumingAttempts() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())

        let (job, reason, error) = try pausedJob(await harness.start(harness.engine(fileSystem: FullDiskFileSystem())))

        #expect(reason == .diskFull)
        #expect(error == .destination(.diskFull))
        #expect(job.state == .paused)
        #expect(job.pauseReason == .diskFull)
        #expect(harness.sleeps.values.isEmpty)
        let items = try harness.repository.items(jobID: try #require(job.id))
        #expect(items.allSatisfy { $0.state == .pending && $0.attempts == 0 })
        #expect(try harness.tmpFiles().isEmpty)
        #expect(try harness.mediaFiles().isEmpty)
    }

    @Test func lowFreeSpacePausesBeforeCopying() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        harness.freeSpace = 150_000_000  // below the 200 MB margin

        let (job, reason, _) = try pausedJob(await harness.start(harness.engine()))

        #expect(reason == .diskFull)
        #expect(job.processedItems == 0)
        #expect(harness.assets.allSatisfy { harness.source.streamCount(of: $0.info.localIdentifier) == 0 })

        harness.freeSpace = 5_000_000_000
        let resumed = try finishedJob(await harness.resume(harness.engine(), jobID: try #require(job.id)))
        #expect(resumed.doneItems == 3)
        try harness.expectConsistent(expectedFiles: 5)
    }

    @Test func disconnectedSSDPausesAndResumesCleanly() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        let unplugged = harness.root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let root = harness.root
        harness.source.onStream = { resource in
            // Pull the cable while the second photo is being exported.
            if resource.assetLocalIdentifier == "S2/L0/001", FileManager.default.fileExists(atPath: root.path) {
                try? FileManager.default.moveItem(at: root, to: unplugged)
            }
        }

        let (job, reason, _) = try pausedJob(await harness.start(harness.engine()))
        #expect(reason == .destinationMissing)
        #expect(harness.sleeps.values.isEmpty)
        let items = try harness.repository.items(jobID: try #require(job.id))
        #expect(items.map(\.state) == [.done, .pending, .pending])
        #expect(items.allSatisfy { $0.attempts == 0 })

        // Plug it back in and tap "Continuar".
        harness.source.onStream = nil
        try FileManager.default.moveItem(at: unplugged, to: root)
        let resumed = try finishedJob(await harness.resume(harness.engine(), jobID: try #require(job.id)))

        #expect(resumed.doneItems == 3)
        try harness.expectConsistent(expectedFiles: 5)
    }

    @Test func revokedPhotosPermissionPauses() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        let source = harness.source
        source.onStream = { resource in
            if resource.assetLocalIdentifier == "L1/L0/001" { source.authorization = .denied }
        }

        let (job, reason, error) = try pausedJob(await harness.start(harness.engine()))

        #expect(reason == .photosPermission)
        #expect(error == .photosNotAuthorized)
        #expect(job.doneItems == 1)
        #expect(harness.sleeps.values.isEmpty)
    }

    @Test func stopRequestAbortsTheFileInProgressAndResumes() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        let stop = StopSignal()
        harness.source.onStream = { resource in
            if resource.assetLocalIdentifier == "S2/L0/001" {
                stop.request(.user)
                withUnsafeCurrentTask { $0?.cancel() }  // what CopyEngine.requestStop does
            }
        }
        let dependencies = harness.dependencies()
        let prepared = try Reconciler(timeZone: EngineHarness.utc).reconcile(
            root: harness.root, destinationID: harness.destinationID, albumID: harness.album.id, albumTitle: harness.album.title
        )
        let assets = try harness.source.photos(inAlbum: harness.album.id)
        let created = try harness.repository.createJob(
            destinationID: harness.destinationID, albumID: harness.album.id, albumTitle: harness.album.title,
            albumFolder: prepared.folder.name,
            items: assets.map { NewJobItem(assetLocalID: $0.localIdentifier, creationDate: nil, isLivePhoto: $0.isLivePhoto) }
        )

        let result = try await Task {
            try await JobRunner(dependencies: dependencies).run(job: created, prepared: prepared, root: harness.root, stop: stop)
        }.value

        guard case .paused(let job, let reason, let error) = result else {
            Issue.record("Expected a stop, got \(result)")
            return
        }
        #expect(reason == .user)
        #expect(error == nil)
        let items = try harness.repository.items(jobID: try #require(job.id))
        #expect(items.map(\.state) == [.done, .pending, .pending])
        #expect(items.allSatisfy { $0.attempts == 0 })
        #expect(try harness.tmpFiles().isEmpty)  // the aborted file's tmp was deleted
        #expect(try harness.mediaFiles().count == 2)

        harness.source.onStream = nil
        let resumed = try finishedJob(await harness.resume(harness.engine(), jobID: try #require(job.id)))
        #expect(resumed.doneItems == 3)
        try harness.expectConsistent(expectedFiles: 5)
    }

    @Test func retryFailedCreatesAJobWithOnlyTheFailedItems() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        harness.source.failStreams(of: "L3/L0/001", count: 4, with: PhotoSourceError.readFailed(domain: "PHPhotosErrorDomain", code: -1))
        let first = try finishedJob(await harness.start(harness.engine()))
        #expect(first.failedItems == 1)

        let engine = harness.engine()
        let retry = try finishedJob(await engine.retryFailed(
            jobID: try #require(first.id), root: harness.root, destinationID: harness.destinationID, onProgress: { _ in }
        ))

        #expect(retry.retryOfJobID == first.id)
        #expect(retry.totalItems == 1)
        #expect(retry.doneItems == 1)
        #expect(retry.state == .completed)
        try harness.expectConsistent(expectedFiles: 5)

        let status = try await engine.albumStatus(destinationID: harness.destinationID, albumID: harness.album.id)
        #expect(status.active == nil)
        #expect(status.lastFinished?.id == retry.id)
        #expect(status.failedItems.isEmpty)
    }

    @Test func oneJobAtATime() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        // The first item fails once, so the job waits in its retry delay: start another one then.
        harness.source.failStreams(of: "L1/L0/001", count: 1, with: PhotoSourceError.readFailed(domain: "PHPhotosErrorDomain", code: -1))
        let box = EngineBox()
        let attempts = Recorder<JobOutcome>()
        var dependencies = harness.dependencies()
        dependencies.sleep = { _ in
            if let engine = box.engine {
                attempts.append(await harness.start(engine))
            }
        }
        let engine = CopyEngine(dependencies: dependencies)
        box.engine = engine

        _ = try finishedJob(await harness.start(engine))

        #expect(attempts.values == [.busy])
    }

    @Test func launchRecoveryResetsInProgressAndPausesRunningJobs() throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        let repository = harness.repository
        let job = try repository.createJob(
            destinationID: harness.destinationID, albumID: harness.album.id, albumTitle: harness.album.title,
            albumFolder: "Vacaciones 2024",
            items: [NewJobItem(assetLocalID: "A", creationDate: nil, isLivePhoto: false),
                    NewJobItem(assetLocalID: "B", creationDate: nil, isLivePhoto: true)]
        )
        let jobID = try #require(job.id)
        let first = try #require(try repository.items(jobID: jobID).first?.id)
        try repository.markInProgress(itemID: first)

        let result = try repository.recoverAfterLaunch()

        #expect(result.items == 1)
        #expect(result.jobs == 1)
        let recovered = try #require(try repository.job(id: jobID))
        #expect(recovered.state == .paused)
        #expect(recovered.pauseReason == .interrupted)
        #expect(try repository.items(jobID: jobID).allSatisfy { $0.state == .pending })
    }

    @Test func presenceCountsWhatTheManifestCovers() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        #expect(try AlbumPresenceReader.read(root: harness.root, albumID: harness.album.id, source: harness.source)
                == AlbumPresence(present: 0, total: 3))

        _ = try finishedJob(await harness.start(harness.engine()))
        #expect(try AlbumPresenceReader.read(root: harness.root, albumID: harness.album.id, source: harness.source)
                == AlbumPresence(present: 3, total: 3))

        // A Live Photo whose video was deleted on the PC no longer counts.
        let video = try #require(try harness.manifest().rows.first { $0.resource == .liveVideo })
        try FileManager.default.removeItem(at: harness.albumFolder.appendingPathComponent(video.fileName))
        #expect(try AlbumPresenceReader.read(root: harness.root, albumID: harness.album.id, source: harness.source)
                == AlbumPresence(present: 2, total: 3))

        // Step 0 does not skip it: the next run copies the video again (photo already there).
        let job = try finishedJob(await harness.start(harness.engine()))
        #expect(job.skippedItems == 2)
        #expect(job.doneItems == 1)
        try harness.expectConsistent(expectedFiles: 5)
    }

    @Test func errorClassification() {
        #expect(CopyError.destination(.notReachable).classification == .environment(.destinationMissing))
        #expect(CopyError.destination(.markerMismatch).classification == .environment(.destinationMissing))
        #expect(CopyError.destination(.diskFull).classification == .environment(.diskFull))
        #expect(CopyError.photosNotAuthorized.classification == .environment(.photosPermission))
        #expect(CopyError.noOriginalResource.classification == .permanent)
        #expect(CopyError.resourceNotLocal.classification == .permanent)
        #expect(CopyError.assetNotFound.classification == .permanent)
        #expect(CopyError.hashMismatch.classification == .transient)
        #expect(CopyError.photoReadFailed(code: 3).classification == .transient)
        #expect(CopyError.destination(.io(code: 5)).classification == .transient)
        #expect(CopyError.cancelled.classification == .stopped)
        #expect(CopyError.from(CancellationError()) == .cancelled)
        #expect(CopyError.from(FileIOError(operation: "write", path: "/x", code: ENOSPC)) == .destination(.diskFull))
        #expect(CopyError.from(FileIOError(operation: "open", path: "/x", code: ENOENT)) == .destination(.notReachable))
    }
}

private final class EngineBox: @unchecked Sendable {
    var engine: CopyEngine?
}
