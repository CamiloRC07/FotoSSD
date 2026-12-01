import Foundation

/// How a request to the engine ended.
enum JobOutcome: Equatable, Sendable {
    case finished(JobRecord)
    /// Paused at a safe point; `error` explains an environment pause (nil for a stop request).
    case paused(JobRecord, PauseReason, CopyError?)
    /// Nothing ran (no job created, or the paused job is unchanged).
    case notStarted(CopyError)
    /// Another job is running (one job at a time, spec §9).
    case busy
}

/// An album's jobs on one destination, for its detail screen.
struct AlbumJobStatus: Equatable, Sendable {
    /// A running or paused job.
    var active: JobRecord?
    var lastFinished: JobRecord?
    /// Failed items of `lastFinished`.
    var failedItems: [JobItemRecord] = []
}

/// Runs copy jobs one at a time, off the main actor (spec §9). M3 has no queue: a job starts when
/// the user taps "Copiar álbum" (decided with the user); paused jobs wait for "Continuar".
actor CopyEngine {
    private let dependencies: JobDependencies
    private let reconciler: Reconciler
    private var current: (stop: StopSignal, task: Task<JobOutcome, Never>)?
    private var recovered = false

    init(dependencies: JobDependencies, reconciler: Reconciler? = nil) {
        self.dependencies = dependencies
        self.reconciler = reconciler ?? Reconciler(
            destinationService: dependencies.destinationService,
            timeZone: dependencies.timeZone,
            now: dependencies.now
        )
    }

    private var repository: JobRepository { dependencies.repository }

    var isBusy: Bool { current != nil }

    /// Spec §6: `in_progress` → `pending` (and `running` → `paused(interrupted)`) once per launch,
    /// before anything else touches the jobs.
    func recoverIfNeeded() {
        guard !recovered else { return }
        recovered = true
        do {
            let result = try repository.recoverAfterLaunch(now: dependencies.now())
            Log.db.info("Launch recovery: \(result.items) item(s) in_progress → pending, \(result.jobs) job(s) running → paused(interrupted)")
        } catch {
            Log.db.error("Launch recovery failed: \(error)")
        }
    }

    // MARK: - Reading

    func activeJobs(destinationID: String) throws -> [JobRecord] {
        recoverIfNeeded()
        return try repository.activeJobs(destinationID: destinationID)
    }

    func albumStatus(destinationID: String, albumID: String) throws -> AlbumJobStatus {
        recoverIfNeeded()
        var status = AlbumJobStatus()
        if let latest = try repository.latestJob(destinationID: destinationID, albumID: albumID),
           latest.state == .running || latest.state == .paused {
            status.active = latest
        }
        if let finished = try repository.latestJob(destinationID: destinationID, albumID: albumID, finishedOnly: true),
           let id = finished.id {
            status.lastFinished = finished
            status.failedItems = try repository.items(jobID: id, state: .failed)
        }
        return status
    }

    // MARK: - Commands

    /// Spec §6: the album snapshot is taken now (photos sorted by `creationDate` ascending).
    func start(
        album: AlbumSummary, root: URL, destinationID: String,
        onProgress: @escaping @Sendable (JobProgress) -> Void
    ) async -> JobOutcome {
        let dependencies = self.dependencies
        let reconciler = self.reconciler
        return await execute { stop in
            Log.engine.info("Start requested: album \(album.id) \"\(album.title)\"")
            guard dependencies.source.authorizationStatus().canRead else { throw CopyError.photosNotAuthorized }
            let prepared = try reconciler.reconcile(root: root, destinationID: destinationID, albumID: album.id, albumTitle: album.title)
            let assets = try dependencies.source.photos(inAlbum: album.id)
            guard !assets.isEmpty else { throw CopyError.albumHasNoPhotos }
            let items = assets.map { asset in
                NewJobItem(
                    assetLocalID: asset.localIdentifier,
                    creationDate: asset.creationDate.map { AlbumFolderResolver.timestamp($0, timeZone: dependencies.timeZone) },
                    isLivePhoto: asset.isLivePhoto
                )
            }
            let job = try dependencies.repository.createJob(
                destinationID: destinationID, albumID: album.id, albumTitle: album.title,
                albumFolder: prepared.folder.name, items: items, now: dependencies.now()
            )
            Log.engine.info("Job \(job.id ?? 0) created: snapshot of \(items.count) photos (\(items.filter(\.isLivePhoto).count) Live Photos)")
            return try await Self.runResult(JobRunner(dependencies: dependencies).run(
                job: job, prepared: prepared, root: root, stop: stop, onProgress: onProgress
            ))
        }
    }

    /// "Continuar": the same job and snapshot, from its pending items.
    func resume(
        jobID: Int64, root: URL, destinationID: String,
        onProgress: @escaping @Sendable (JobProgress) -> Void
    ) async -> JobOutcome {
        let dependencies = self.dependencies
        let reconciler = self.reconciler
        return await execute { stop in
            guard let job = try dependencies.repository.job(id: jobID),
                  job.state == .paused || job.state == .running,
                  job.destinationID == destinationID else {
                Log.engine.warning("Resume requested for job \(jobID), which is not paused on this destination")
                throw CopyError.database
            }
            Log.engine.info("Resume requested: job \(jobID) (\(job.pauseReason?.rawValue ?? job.state.rawValue)), \(job.processedItems)/\(job.totalItems)")
            let prepared: PreparedAlbum
            do {
                guard dependencies.source.authorizationStatus().canRead else { throw CopyError.photosNotAuthorized }
                prepared = try reconciler.reconcile(root: root, destinationID: destinationID, albumID: job.albumLocalID, albumTitle: job.albumTitle)
            } catch {
                let copyError = CopyError.from(error)
                if case .environment(let reason) = copyError.classification {
                    let paused = try dependencies.repository.pause(jobID: jobID, reason: reason)
                    return .paused(paused, reason, copyError)
                }
                throw copyError
            }
            if prepared.folder.name != job.albumFolder {
                Log.engine.warning("Job \(jobID): albums.csv now maps the album to \"\(prepared.folder.name)\" (job started with \"\(job.albumFolder)\")")
            }
            return try await Self.runResult(JobRunner(dependencies: dependencies).run(
                job: job, prepared: prepared, root: root, stop: stop, onProgress: onProgress
            ))
        }
    }

    /// Spec §7.3 "Reintentar fallidos": a new job with only the failed items of a finished job.
    func retryFailed(
        jobID: Int64, root: URL, destinationID: String,
        onProgress: @escaping @Sendable (JobProgress) -> Void
    ) async -> JobOutcome {
        let dependencies = self.dependencies
        let reconciler = self.reconciler
        return await execute { stop in
            guard let old = try dependencies.repository.job(id: jobID), old.state.isFinished,
                  old.destinationID == destinationID else {
                Log.engine.warning("Retry requested for job \(jobID), which is not finished on this destination")
                throw CopyError.database
            }
            let failed = try dependencies.repository.items(jobID: jobID, state: .failed)
            guard !failed.isEmpty else {
                Log.engine.warning("Retry requested for job \(jobID), which has no failed items")
                throw CopyError.database
            }
            Log.engine.info("Retry failed requested: job \(jobID), \(failed.count) item(s)")
            guard dependencies.source.authorizationStatus().canRead else { throw CopyError.photosNotAuthorized }
            let prepared = try reconciler.reconcile(root: root, destinationID: destinationID, albumID: old.albumLocalID, albumTitle: old.albumTitle)
            let items = failed.map {
                NewJobItem(assetLocalID: $0.assetLocalID, creationDate: $0.creationDate, isLivePhoto: $0.isLivePhoto)
            }
            let job = try dependencies.repository.createJob(
                destinationID: destinationID, albumID: old.albumLocalID, albumTitle: old.albumTitle,
                albumFolder: prepared.folder.name, items: items, retryOf: jobID, now: dependencies.now()
            )
            Log.engine.info("Job \(job.id ?? 0) created to retry job \(jobID): \(items.count) item(s)")
            return try await Self.runResult(JobRunner(dependencies: dependencies).run(
                job: job, prepared: prepared, root: root, stop: stop, onProgress: onProgress
            ))
        }
    }

    /// Asks the running job to stop at a safe point: the file in progress is aborted (its tmp
    /// deleted) and its item goes back to `pending` (spec §9).
    func requestStop(_ reason: PauseReason) {
        guard let current else { return }
        Log.engine.info("Stop requested (\(reason.rawValue))")
        current.stop.request(reason)
        current.task.cancel()
    }

    // MARK: - Helpers

    private func execute(_ body: @escaping @Sendable (StopSignal) async throws -> JobOutcome) async -> JobOutcome {
        recoverIfNeeded()
        guard current == nil else {
            Log.engine.warning("Request ignored: a job is already running")
            return .busy
        }
        let stop = StopSignal()
        let task = Task.detached(priority: .userInitiated) { () -> JobOutcome in
            do {
                return try await body(stop)
            } catch {
                let copyError = CopyError.from(error)
                Log.engine.error("Job request failed: \(copyError) (\(error))")
                return .notStarted(copyError)
            }
        }
        current = (stop, task)
        let outcome = await task.value
        current = nil
        return outcome
    }

    private static func runResult(_ result: JobRunResult) -> JobOutcome {
        switch result {
        case .finished(let job): return .finished(job)
        case .paused(let job, let reason, let error): return .paused(job, reason, error)
        }
    }
}
