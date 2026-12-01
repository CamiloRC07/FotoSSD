import Foundation
import Testing
@testable import FotoSSD

/// Spec §16.1 (decided with the user: in M3): a crash at each point of the §7.2 table, then a new
/// launch (launch recovery + "Continuar"). Afterwards: no final file without verification, no
/// duplicates, no lost manifest rows, no tmp leftovers.
struct FaultInjectionTests {
    /// Throws `InjectedFault` the `occurrence`-th time a matching point is reached (once).
    final class Trigger: @unchecked Sendable {
        private let lock = NSLock()
        private let matches: @Sendable (FaultPoint) -> Bool
        private let occurrence: Int
        private var seen = 0
        private(set) var fired = false
        /// Runs just before throwing (e.g. to write part of the manifest row).
        private let action: @Sendable (FaultPoint) -> Void

        init(occurrence: Int = 1, matches: @escaping @Sendable (FaultPoint) -> Bool, action: @escaping @Sendable (FaultPoint) -> Void = { _ in }) {
            self.occurrence = occurrence
            self.matches = matches
            self.action = action
        }

        var hook: FaultHook {
            { point in try self.fire(point) }
        }

        private func fire(_ point: FaultPoint) throws {
            guard matches(point) else { return }
            lock.lock()
            seen += 1
            let shouldFire = !fired && seen == occurrence
            if shouldFire { fired = true }
            lock.unlock()
            if shouldFire {
                action(point)
                throw InjectedFault()
            }
        }
    }

    /// Runs the album with the trigger until the simulated crash, then relaunches and resumes.
    private func crashAndResume(_ trigger: Trigger, afterCrash: (EngineHarness, Int64) throws -> Void = { _, _ in }) async throws -> EngineHarness {
        let harness = try EngineHarness(assets: TestData.smallAlbum())

        let outcome = await harness.start(harness.engine(faultHook: trigger.hook))
        #expect(trigger.fired)
        guard case .notStarted = outcome else {
            Issue.record("Expected the simulated crash, got \(outcome)")
            throw HarnessError.unexpected("\(outcome)")
        }
        // The process "died": the job is still marked running in the database.
        let active = try harness.repository.activeJobs(destinationID: harness.destinationID)
        let jobID = try #require(active.first?.id)
        #expect(active.first?.state == .running)
        try afterCrash(harness, jobID)

        // New launch: recovery, then "Continuar" (no fault hook any more).
        let engine = harness.engine()
        let status = try await engine.albumStatus(destinationID: harness.destinationID, albumID: harness.album.id)
        #expect(status.active?.state == .paused)
        #expect(status.active?.pauseReason == .interrupted)
        let job = try finishedJob(await harness.resume(engine, jobID: jobID))
        #expect(job.state == .completed)
        #expect(job.processedItems == 3)
        #expect(job.failedItems == 0)
        try harness.expectConsistent(expectedFiles: 5)
        return harness
    }

    @Test func crashBetweenVerifyAndRenameLeavesOnlyATmpFile() async throws {
        // §7.2 row 1: interrupted between steps 3–5 (tmp written and verified, never renamed).
        let trigger = Trigger(occurrence: 2, matches: { $0 == .beforeRename(.photo) })
        _ = try await crashAndResume(trigger) { (harness: EngineHarness, _: Int64) throws in
            #expect(try harness.tmpFiles().count == 1)
            // The second item's photo never got a final name.
            #expect(try harness.mediaFiles().count == 2)
            #expect(try harness.manifest().rows.count == 2)
        }
    }

    @Test func crashBetweenRenameAndManifestIsCompletedByHash() async throws {
        // §7.2 row 2: final files without manifest rows; step 6 finds the same hash, step 8 adds the rows.
        let trigger = Trigger(occurrence: 2, matches: { $0 == .afterRename })
        let harness = try await crashAndResume(trigger) { (crashed: EngineHarness, _: Int64) throws in
            #expect(try crashed.mediaFiles().count == 3)  // L1 photo+video, S2 photo
            #expect(try crashed.manifest().rows.count == 2)  // only L1
            #expect(try crashed.tmpFiles().isEmpty)
        }
        let rows = try harness.manifest().rows.filter { $0.assetLocalID == "S2/L0/001" }
        #expect(rows.count == 1)
    }

    @Test func crashBetweenManifestAndDatabaseIsSkipped() async throws {
        // §7.2 row 3: manifest complete, database behind; step 0 skips it.
        let trigger = Trigger(occurrence: 2, matches: { $0 == .afterManifest })
        let harness = try await crashAndResume(trigger) { (crashed: EngineHarness, jobID: Int64) throws in
            #expect(try crashed.manifest().rows.count == 3)
            let items = try crashed.repository.items(jobID: jobID)
            #expect(items.map(\.state) == [.done, .inProgress, .pending])
        }
        let job = try #require(try harness.repository.latestJob(destinationID: harness.destinationID, albumID: harness.album.id))
        #expect(job.doneItems == 2)
        #expect(job.skippedItems == 1)
    }

    @Test func crashWhileWritingTheManifestIsCutAndRewritten() async throws {
        // §7.2 row 4: the last manifest line is incomplete; reconciliation cuts it.
        let trigger = Trigger(occurrence: 2, matches: {
            if case .manifestAppend = $0 { return true }
            return false
        }, action: { point in
            guard case .manifestAppend(let url, let data) = point,
                  let handle = try? FileHandle(forWritingTo: url) else { return }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data.prefix(data.count / 2))
            try? handle.close()
        })
        _ = try await crashAndResume(trigger) { (harness: EngineHarness, _: Int64) throws in
            let snapshot = try harness.manifest()
            #expect(snapshot.hasIncompleteTail)
            #expect(snapshot.rows.count == 2)
            #expect(try harness.mediaFiles().count == 3)
        }
    }
}

/// Spec §7.4.
struct ReconcilerTests {
    private func reconciler() -> Reconciler {
        Reconciler(timeZone: EngineHarness.utc, now: { EngineHarness.now })
    }

    @Test func emptiesTmpAndCreatesTheAlbumFolder() throws {
        let harness = try EngineHarness(assets: [])
        try Data("basura".utf8).write(to: harness.tmpFolder.appendingPathComponent("A.tmp"))
        try Data("basura".utf8).write(to: harness.tmpFolder.appendingPathComponent("B.tmp"))

        let prepared = try reconciler().reconcile(root: harness.root, destinationID: harness.destinationID, albumID: harness.album.id, albumTitle: harness.album.title)

        #expect(prepared.report.tmpEntriesRemoved == 2)
        #expect(try harness.tmpFiles().isEmpty)
        #expect(prepared.folder.url == harness.albumFolder)
        #expect(!prepared.manifest.fileExists)
        #expect(prepared.index.count == 0)
        #expect(try AlbumsIndexFile.read(root: harness.root).entry(forAlbum: harness.album.id)?.folderName == "Vacaciones 2024")
    }

    @Test func cutsABrokenLastRowAndIndexesOnlyExistingFiles() async throws {
        let harness = try EngineHarness(assets: TestData.smallAlbum())
        _ = try finishedJob(await harness.start(harness.engine()))
        let url = ManifestFile.url(in: harness.albumFolder)
        let complete = try Data(contentsOf: url)
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("2024-03-15_1422".utf8))
        try handle.close()
        let rows = try harness.manifest().rows
        try FileManager.default.removeItem(at: harness.albumFolder.appendingPathComponent(rows[2].fileName))

        let prepared = try reconciler().reconcile(root: harness.root, destinationID: harness.destinationID, albumID: harness.album.id, albumTitle: harness.album.title)

        #expect(try Data(contentsOf: url) == complete)
        #expect(prepared.report.truncatedBytes == 15)
        #expect(prepared.manifest.rows.count == 5)
        #expect(!prepared.manifest.hasIncompleteTail)
        #expect(prepared.report.rowsWithMissingFile == 1)
        #expect(prepared.index.count == 4)
        #expect(prepared.index.entry(rows[2].assetLocalID, rows[2].resource) == nil)
    }

    @Test func wrongDestinationIsRejectedBeforeWriting() throws {
        let harness = try EngineHarness(assets: [])
        try Data("basura".utf8).write(to: harness.tmpFolder.appendingPathComponent("A.tmp"))

        #expect(throws: CopyError.destination(.markerMismatch)) {
            _ = try reconciler().reconcile(root: harness.root, destinationID: UUID().uuidString.lowercased(), albumID: harness.album.id, albumTitle: harness.album.title)
        }
        #expect(try harness.tmpFiles() == ["A.tmp"])
        #expect(try harness.tmp.contents(of: harness.root) == [".fotossd"])
    }

    @Test func damagedManifestIsReportedAndUntouched() throws {
        let harness = try EngineHarness(assets: [])
        let folder = try AlbumFolderResolver(root: harness.root).prepare(albumID: harness.album.id, title: harness.album.title)
        let damaged = Data("\u{FEFF}esto,no,es,un,manifiesto\r\n".utf8)
        try damaged.write(to: ManifestFile.url(in: folder.url))

        #expect(throws: CopyError.manifestCorrupted(folder: "Vacaciones 2024")) {
            _ = try reconciler().reconcile(root: harness.root, destinationID: harness.destinationID, albumID: harness.album.id, albumTitle: harness.album.title)
        }
        #expect(try Data(contentsOf: ManifestFile.url(in: folder.url)) == damaged)
    }
}
