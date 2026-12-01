import Foundation

/// Progress of the running job, for the UI.
struct JobProgress: Equatable, Sendable {
    struct Retry: Equatable, Sendable {
        /// Failed attempts so far (1…3).
        let failedAttempts: Int
        let waitSeconds: Double
        let error: String
    }

    let jobID: Int64
    let albumID: String
    let albumTitle: String
    var total: Int
    var done: Int
    var skipped: Int
    var failed: Int
    /// `job.bytes_written`.
    var bytesWritten: Int64
    /// Bytes exported during this run, including the file in progress (for MB/s).
    var transferredBytes: Int64
    var currentFile: String?
    var stage: CopyStage?
    var retry: Retry?

    var processed: Int { done + skipped + failed }

    init(job: JobRecord) {
        jobID = job.id ?? 0
        albumID = job.albumLocalID
        albumTitle = job.albumTitle
        total = job.totalItems
        done = job.doneItems
        skipped = job.skippedItems
        failed = job.failedItems
        bytesWritten = job.bytesWritten
        transferredBytes = 0
    }

    mutating func update(from job: JobRecord) {
        total = job.totalItems
        done = job.doneItems
        skipped = job.skippedItems
        failed = job.failedItems
        bytesWritten = job.bytesWritten
    }
}

/// A request to stop the running job at a safe point (spec §9). Thread-safe.
final class StopSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var reason: PauseReason?

    /// The first request wins.
    func request(_ reason: PauseReason) {
        lock.lock(); defer { lock.unlock() }
        if self.reason == nil { self.reason = reason }
    }

    var requested: PauseReason? {
        lock.lock(); defer { lock.unlock() }
        return reason
    }
}

/// What the engine needs, injectable for tests.
struct JobDependencies: Sendable {
    var source: any PhotoSource
    var repository: JobRepository
    var fileSystem: any CopyFileSystem = DurableCopyFileSystem()
    var destinationService = DestinationService()
    var timeZone: TimeZone = .current
    /// CI build number, written to the manifest's `app_build`.
    var appBuild: String
    var now: @Sendable () -> Date = { Date() }
    var sleep: @Sendable (Double) async throws -> Void = { seconds in
        try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
    var freeSpace: @Sendable (URL) -> Int64? = { VolumeInfo.availableBytes(at: $0) }
    /// Spec §7.3 (decided with the user): first attempt, then 3 retries after 1 s, 3 s and 9 s.
    var retryDelays: [Double] = [1, 3, 9]
    /// Spec §7.1 step 1: the 200 MB margin (decided with the user: no per-file estimate).
    var minimumFreeBytes: Int64 = 200_000_000
    /// Tests only (spec §16.1).
    var faultHook: FaultHook?
}

/// How a job run ended.
enum JobRunResult: Equatable, Sendable {
    case finished(JobRecord)
    /// The job is paused; `error` explains an environment pause (nil for a stop request).
    case paused(JobRecord, PauseReason, CopyError?)
}

/// Runs one job's pending items in order (spec §7.1), one file at a time.
/// Call off the main actor, with security-scoped access to `root` held, after `Reconciler` (§7.4).
struct JobRunner: Sendable {
    let dependencies: JobDependencies

    private var repository: JobRepository { dependencies.repository }

    func run(
        job initial: JobRecord,
        prepared: PreparedAlbum,
        root: URL,
        stop: StopSignal,
        onProgress: @escaping @Sendable (JobProgress) -> Void = { _ in }
    ) async throws -> JobRunResult {
        let log = Log.engine
        guard let jobID = initial.id else { throw JobRepositoryError.missingID }
        var job = try repository.markRunning(jobID: jobID, now: dependencies.now())
        log.info("Job \(jobID) running: album \(job.albumLocalID) \"\(job.albumTitle)\" → \"\(prepared.folder.name)\", \(job.totalItems) items (\(job.processedItems) already processed)")

        let writer = ManifestWriter(
            albumFolder: prepared.folder.url, tmpFolder: prepared.tmpFolder,
            snapshot: prepared.manifest, faultHook: dependencies.faultHook
        )
        var index = prepared.index
        let pipeline = ItemPipeline(
            source: dependencies.source, fileSystem: dependencies.fileSystem,
            timeZone: dependencies.timeZone, faultHook: dependencies.faultHook
        )
        let reporter = ProgressReporter(progress: JobProgress(job: job), onProgress: onProgress)
        reporter.emit()

        while true {
            if let reason = stop.requested ?? (Task.isCancelled ? PauseReason.user : nil) {
                job = try repository.pause(jobID: jobID, reason: reason)
                log.info("Job \(jobID) paused (\(reason.rawValue)) between items at \(job.processedItems)/\(job.totalItems)")
                return .paused(job, reason, nil)
            }
            guard let item = try repository.nextPendingItem(jobID: jobID), let itemID = item.id else { break }
            try repository.markInProgress(itemID: itemID, now: dependencies.now())
            reporter.startItem()

            // Step 0: already in this folder's manifest, with the files present and the right size.
            if let files = alreadyCopied(item, index: index, folder: prepared.folder.url) {
                job = try repository.complete(itemID: itemID, jobID: jobID, state: .skipped, files: files, bytes: 0, now: dependencies.now())
                log.info("Item \(item.assetLocalID): skipped, already in manifest.csv (\(files.photoFileName ?? "?")\(files.videoFileName.map { " + \($0)" } ?? ""))")
                reporter.finishItem(job: job, transferred: 0)
                continue
            }

            // Step 1: destination reachable and enough free space; failing pauses without consuming attempts.
            if case let (reason, error)? = preflight(root: root, tmpFolder: prepared.tmpFolder) {
                try repository.markPending(itemID: itemID, now: dependencies.now())
                job = try repository.pause(jobID: jobID, reason: reason)
                log.warning("Job \(jobID) paused (\(reason.rawValue)) before item \(item.assetLocalID): \(error)")
                return .paused(job, reason, error)
            }

            // Steps 2–8 with retries (spec §7.3).
            let outcome = try await process(
                item, itemID: itemID, albumID: job.albumLocalID, destinationID: job.destinationID, prepared: prepared,
                root: root, pipeline: pipeline, writer: writer, index: &index, stop: stop, reporter: reporter
            )
            switch outcome {
            case .copied(let copy):
                // Between steps 8 and 9 (spec §7.2, third row).
                try dependencies.faultHook?(.afterManifest)
                // Step 9.
                let files = ItemFiles(
                    photoFileName: copy.photo.fileName, photoSHA256: copy.photo.sha256,
                    videoFileName: copy.video?.fileName, videoSHA256: copy.video?.sha256
                )
                job = try repository.complete(itemID: itemID, jobID: jobID, state: .done, files: files, bytes: copy.totalBytes, now: dependencies.now())
                log.info("Item \(item.assetLocalID): done (db updated), job \(job.processedItems)/\(job.totalItems)")
                reporter.finishItem(job: job, transferred: copy.totalBytes)
            case .failed(let error, let attempts):
                job = try repository.markFailed(itemID: itemID, jobID: jobID, attempts: attempts, error: error.problem, now: dependencies.now())
                log.error("Item \(item.assetLocalID): FAILED after \(attempts) attempt(s): \(error). Job continues")
                reporter.finishItem(job: job, transferred: nil)
            case .paused(let reason, let error):
                try repository.markPending(itemID: itemID, now: dependencies.now())
                job = try repository.pause(jobID: jobID, reason: reason)
                log.warning("Job \(jobID) paused (\(reason.rawValue)) during item \(item.assetLocalID): \(error)")
                return .paused(job, reason, error)
            case .stopped(let reason):
                try repository.markPending(itemID: itemID, now: dependencies.now())
                job = try repository.pause(jobID: jobID, reason: reason)
                log.info("Job \(jobID) paused (\(reason.rawValue)): item \(item.assetLocalID) aborted and back to pending")
                return .paused(job, reason, nil)
            }
        }

        job = try repository.finish(jobID: jobID, now: dependencies.now())
        log.info("Job \(jobID) finished: \(job.state.rawValue), copied \(job.doneItems), skipped \(job.skippedItems), failed \(job.failedItems), \(job.bytesWritten) bytes")
        return .finished(job)
    }

    // MARK: - Steps 2–8 with retries

    private enum ItemOutcome {
        case copied(ItemCopyResult)
        case failed(CopyError, attempts: Int)
        case paused(PauseReason, CopyError)
        case stopped(PauseReason)
    }

    private func process(
        _ item: JobItemRecord,
        itemID: Int64,
        albumID: String,
        destinationID: String,
        prepared: PreparedAlbum,
        root: URL,
        pipeline: ItemPipeline,
        writer: ManifestWriter,
        index: inout ManifestIndex,
        stop: StopSignal,
        reporter: ProgressReporter
    ) async throws -> ItemOutcome {
        let log = Log.engine
        var attempts = item.attempts

        while true {
            let error: CopyError
            do {
                guard let asset = try dependencies.source.asset(withLocalIdentifier: item.assetLocalID) else {
                    throw CopyError.assetNotFound
                }
                // Steps 2–7.
                let copy = try await pipeline.copy(
                    asset: asset, albumFolder: prepared.folder.url, tmpFolder: prepared.tmpFolder,
                    onProgress: { reporter.stage($0) }
                )
                // Between steps 6 and 8 (spec §7.2, second row).
                try dependencies.faultHook?(.afterRename)
                // Step 8.
                let rows = manifestRows(for: copy, albumID: albumID)
                let written = try writer.append(rows)
                for row in rows {
                    index.record(row)
                }
                log.info("Item \(item.assetLocalID): manifest.csv +\(written.count) row(s)\(written.count < rows.count ? " (\(rows.count - written.count) already there)" : "")")
                return .copied(copy)
            } catch let fault as InjectedFault {
                throw fault
            } catch let caught {
                error = CopyError.from(caught)
            }
            reporter.abortTransfer()

            if let reason = stop.requested {
                return .stopped(reason)
            }
            if error.classification == .stopped {
                return .stopped(.user)
            }
            // A missing SSD or a revoked permission often shows up as a plain I/O or read error:
            // check the environment before blaming the item (spec §7.3: no attempt consumed).
            if let reason = environmentProblem(root: root, destinationID: destinationID) {
                log.warning("Item \(item.assetLocalID): \(error); environment problem: \(reason.rawValue)")
                return .paused(reason, Self.environmentError(reason, fallback: error))
            }
            switch error.classification {
            case .environment(let reason):
                return .paused(reason, error)
            case .stopped:
                return .stopped(stop.requested ?? .user)
            case .permanent:
                return .failed(error, attempts: attempts + 1)
            case .transient:
                attempts += 1
                guard attempts <= dependencies.retryDelays.count else {
                    return .failed(error, attempts: attempts)
                }
                let delay = dependencies.retryDelays[attempts - 1]
                try repository.recordFailedAttempt(itemID: itemID, attempts: attempts, error: error.problem, now: dependencies.now())
                log.warning("Item \(item.assetLocalID): attempt \(attempts) failed: \(error). Retrying in \(delay) s")
                reporter.retrying(JobProgress.Retry(failedAttempts: attempts, waitSeconds: delay, error: error.problem))
                do {
                    try await dependencies.sleep(delay)
                } catch {
                    return .stopped(stop.requested ?? .user)
                }
                if let reason = stop.requested {
                    return .stopped(reason)
                }
            }
        }
    }

    // MARK: - Step 0

    /// The item's files according to the index, if every required row exists and each file is on
    /// the SSD with the recorded size (spec §7.1 step 0). Required: the photo and, for a Live Photo,
    /// its video; a Live Photo whose asset has no paired video only needs the photo.
    private func alreadyCopied(_ item: JobItemRecord, index: ManifestIndex, folder: URL) -> ItemFiles? {
        guard let photo = index.entry(item.assetLocalID, .photo),
              Self.fileSize(folder.appendingPathComponent(photo.fileName)) == photo.sizeBytes else {
            return nil
        }
        var files = ItemFiles(photoFileName: photo.fileName, photoSHA256: photo.sha256)
        if let video = index.entry(item.assetLocalID, .liveVideo) {
            guard Self.fileSize(folder.appendingPathComponent(video.fileName)) == video.sizeBytes else { return nil }
            files.videoFileName = video.fileName
            files.videoSHA256 = video.sha256
        } else if item.isLivePhoto {
            guard let asset = try? dependencies.source.asset(withLocalIdentifier: item.assetLocalID),
                  let resources = try? dependencies.source.resources(for: asset),
                  !resources.contains(where: { $0.kind == .pairedVideo }) else {
                return nil
            }
        }
        return files
    }

    static func fileSize(_ url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.type] as? FileAttributeType) == .typeRegular,
              let size = attributes[.size] as? NSNumber else {
            return nil
        }
        return size.int64Value
    }

    // MARK: - Step 1 and environment

    private func preflight(root: URL, tmpFolder: URL) -> (PauseReason, CopyError)? {
        guard dependencies.source.authorizationStatus().canRead else {
            return (.photosPermission, .photosNotAuthorized)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: tmpFolder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return (.destinationMissing, .destination(.notReachable))
        }
        if let free = dependencies.freeSpace(root) {
            if free < dependencies.minimumFreeBytes {
                Log.engine.warning("Free space \(free) bytes < margin \(dependencies.minimumFreeBytes)")
                return (.diskFull, .destination(.diskFull))
            }
        } else {
            Log.engine.warning("Free space unknown (iOS gave no value); continuing")
        }
        return nil
    }

    /// Photos permission revoked, or the SSD no longer reachable with the same `volume.json`.
    private func environmentProblem(root: URL, destinationID: String) -> PauseReason? {
        guard dependencies.source.authorizationStatus().canRead else { return .photosPermission }
        do {
            _ = try dependencies.destinationService.inspect(root: root, expectedID: destinationID)
        } catch {
            return .destinationMissing
        }
        return nil
    }

    private static func environmentError(_ reason: PauseReason, fallback: CopyError) -> CopyError {
        switch reason {
        case .photosPermission: return .photosNotAuthorized
        case .destinationMissing: return .destination(.notReachable)
        case .diskFull: return .destination(.diskFull)
        case .user, .appBackgrounded, .systemExpired, .interrupted: return fallback
        }
    }

    // MARK: - Step 8 rows

    private func manifestRows(for copy: ItemCopyResult, albumID: String) -> [ManifestRow] {
        let zone = dependencies.timeZone
        let copiedAt = AlbumFolderResolver.timestamp(dependencies.now(), timeZone: zone)
        let creationDate = copy.asset.creationDate.map { AlbumFolderResolver.timestamp($0, timeZone: zone) } ?? ""
        return copy.files.compactMap { file in
            guard let resource = ManifestResource(kind: file.kind) else { return nil }
            return ManifestRow(
                fileName: file.fileName, sha256: file.sha256, sizeBytes: file.sizeBytes, resource: resource,
                originalFilename: file.originalFilename, assetLocalID: copy.asset.localIdentifier,
                creationDate: creationDate, albumLocalID: albumID, copiedAt: copiedAt,
                appBuild: dependencies.appBuild
            )
        }
    }
}

/// Builds `JobProgress` from the runner (one task) and the pipeline's callbacks (Photos' queue).
private final class ProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private var progress: JobProgress
    private let onProgress: @Sendable (JobProgress) -> Void
    /// Bytes of finished items in this run.
    private var completedBytes: Int64 = 0
    /// Bytes of the current item's resources already exported.
    private var itemBytes: Int64 = 0
    /// Bytes of the resource being exported.
    private var resourceBytes: Int64 = 0

    init(progress: JobProgress, onProgress: @escaping @Sendable (JobProgress) -> Void) {
        self.progress = progress
        self.onProgress = onProgress
    }

    func emit() {
        lock.lock()
        let current = progress
        lock.unlock()
        onProgress(current)
    }

    private func change(_ body: (inout JobProgress) -> Void) {
        lock.lock()
        body(&progress)
        progress.transferredBytes = completedBytes + itemBytes + resourceBytes
        let current = progress
        lock.unlock()
        onProgress(current)
    }

    func startItem() {
        change { progress in
            progress.currentFile = nil
            progress.stage = .preparing
            progress.retry = nil
        }
    }

    func stage(_ stage: CopyStage) {
        change { progress in
            switch stage {
            case .starting(_, let name):
                progress.currentFile = name
            case .exporting(_, let bytes):
                resourceBytes = bytes
            case .verifying:
                itemBytes += resourceBytes
                resourceBytes = 0
            case .preparing, .readingResources, .finalizing:
                break
            }
            progress.stage = stage
        }
    }

    func retrying(_ retry: JobProgress.Retry) {
        change { $0.retry = retry }
    }

    /// The attempt failed: what it transferred still counts for the speed.
    func abortTransfer() {
        lock.lock()
        completedBytes += itemBytes + resourceBytes
        itemBytes = 0
        resourceBytes = 0
        lock.unlock()
    }

    /// `transferred`: the item's real size when it was exported (nil: keep what was counted).
    func finishItem(job: JobRecord, transferred: Int64?) {
        lock.lock()
        completedBytes += transferred ?? (itemBytes + resourceBytes)
        itemBytes = 0
        resourceBytes = 0
        lock.unlock()
        change { progress in
            progress.update(from: job)
            progress.currentFile = nil
            progress.stage = nil
            progress.retry = nil
        }
    }
}
