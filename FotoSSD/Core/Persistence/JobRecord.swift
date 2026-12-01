import Foundation
import GRDB

/// `job.state` (spec §6). M3 creates jobs directly as `running` (the queue arrives in M4).
enum JobState: String, Codable, Sendable {
    case queued
    case running
    case paused
    case completed
    case completedWithFailures = "completed_with_failures"
    case cancelled

    var isFinished: Bool {
        self == .completed || self == .completedWithFailures || self == .cancelled
    }
}

/// `job.pause_reason` (spec §6), plus `interrupted` (decided with the user for M3): the app was
/// closed or killed while the job was running.
enum PauseReason: String, Codable, Sendable {
    case user
    case appBackgrounded = "app_backgrounded"
    case systemExpired = "system_expired"
    case destinationMissing = "destination_missing"
    case diskFull = "disk_full"
    case photosPermission = "photos_permission"
    case interrupted
}

/// `job_item.state` (spec §6).
enum JobItemState: String, Codable, Sendable {
    case pending
    case inProgress = "in_progress"
    case done
    case skipped
    case failed
}

/// A row of `job`: copying one album to its folder on one destination.
struct JobRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord, Identifiable {
    static let databaseTableName = "job"

    var id: Int64?
    var destinationID: String
    var albumLocalID: String
    var albumTitle: String
    var albumFolder: String
    var state: JobState
    var pauseReason: PauseReason?
    var queuePosition: Int
    var totalItems: Int
    var doneItems: Int
    var skippedItems: Int
    var failedItems: Int
    var bytesWritten: Int64
    /// "Reintentar fallidos": the job whose failed items this one retries.
    var retryOfJobID: Int64?
    var createdAt: Date
    var startedAt: Date?
    var finishedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case destinationID = "destination_id"
        case albumLocalID = "album_local_id"
        case albumTitle = "album_title"
        case albumFolder = "album_folder"
        case state
        case pauseReason = "pause_reason"
        case queuePosition = "queue_position"
        case totalItems = "total_items"
        case doneItems = "done_items"
        case skippedItems = "skipped_items"
        case failedItems = "failed_items"
        case bytesWritten = "bytes_written"
        case retryOfJobID = "retry_of_job_id"
        case createdAt = "created_at"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    var processedItems: Int { doneItems + skippedItems + failedItems }
}

/// A row of `job_item`: one asset (photo, or photo + Live Photo video) of a job.
struct JobItemRecord: Codable, Equatable, Sendable, FetchableRecord, MutablePersistableRecord, Identifiable {
    static let databaseTableName = "job_item"

    var id: Int64?
    var jobID: Int64
    var assetLocalID: String
    /// ISO 8601 with the device's offset, as in the manifest (informational).
    var creationDate: String?
    var isLivePhoto: Bool
    var state: JobItemState
    /// Failed attempts so far (spec §7.3).
    var attempts: Int
    /// Spanish, shown to the user.
    var lastError: String?
    var photoFileName: String?
    var photoSHA256: String?
    var videoFileName: String?
    var videoSHA256: String?
    var bytes: Int64
    var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case jobID = "job_id"
        case assetLocalID = "asset_local_id"
        case creationDate = "creation_date"
        case isLivePhoto = "is_live_photo"
        case state
        case attempts
        case lastError = "last_error"
        case photoFileName = "photo_file_name"
        case photoSHA256 = "photo_sha256"
        case videoFileName = "video_file_name"
        case videoSHA256 = "video_sha256"
        case bytes
        case updatedAt = "updated_at"
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// What a new job item starts from: the album snapshot (or a failed item being retried).
struct NewJobItem: Equatable, Sendable {
    let assetLocalID: String
    let creationDate: String?
    let isLivePhoto: Bool
}

/// The files of a finished item (copied, or found already on the SSD by step 0).
struct ItemFiles: Equatable, Sendable {
    var photoFileName: String?
    var photoSHA256: String?
    var videoFileName: String?
    var videoSHA256: String?
}

enum JobRepositoryError: Error, Equatable {
    case missingID
    case jobNotFound(Int64)
}

/// Jobs and their items. Synchronous: call it off the main actor.
struct JobRepository: Sendable {
    let database: AppDatabase

    // MARK: - Launch

    /// Spec §6: at launch every `in_progress` item goes back to `pending`. A job still `running`
    /// was cut short (app closed or killed): it becomes `paused(interrupted)` (decided with the user).
    @discardableResult
    func recoverAfterLaunch(now: Date = Date()) throws -> (items: Int, jobs: Int) {
        try database.writer.write { db in
            try db.execute(
                sql: "UPDATE job_item SET state = 'pending', updated_at = ? WHERE state = 'in_progress'",
                arguments: [now]
            )
            let items = db.changesCount
            try db.execute(sql: "UPDATE job SET state = 'paused', pause_reason = 'interrupted' WHERE state = 'running'")
            return (items, db.changesCount)
        }
    }

    // MARK: - Jobs

    /// Creates a running job with its items in one transaction (spec §6: the snapshot is taken when
    /// the job starts). Items keep the given order (oldest photo first).
    func createJob(
        destinationID: String,
        albumID: String,
        albumTitle: String,
        albumFolder: String,
        items: [NewJobItem],
        retryOf: Int64? = nil,
        now: Date = Date()
    ) throws -> JobRecord {
        try database.writer.write { db in
            let position = try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(queue_position), 0) + 1 FROM job") ?? 1
            var job = JobRecord(
                id: nil, destinationID: destinationID, albumLocalID: albumID, albumTitle: albumTitle,
                albumFolder: albumFolder, state: .running, pauseReason: nil, queuePosition: position,
                totalItems: items.count, doneItems: 0, skippedItems: 0, failedItems: 0, bytesWritten: 0,
                retryOfJobID: retryOf, createdAt: now, startedAt: now, finishedAt: nil
            )
            try job.insert(db)
            guard let jobID = job.id else { throw JobRepositoryError.missingID }
            for item in items {
                var record = JobItemRecord(
                    id: nil, jobID: jobID, assetLocalID: item.assetLocalID, creationDate: item.creationDate,
                    isLivePhoto: item.isLivePhoto, state: .pending, attempts: 0, lastError: nil,
                    photoFileName: nil, photoSHA256: nil, videoFileName: nil, videoSHA256: nil,
                    bytes: 0, updatedAt: now
                )
                try record.insert(db)
            }
            return job
        }
    }

    func job(id: Int64) throws -> JobRecord? {
        try database.writer.read { db in try JobRecord.fetchOne(db, key: id) }
    }

    /// Back to `running` (resume), clearing the pause reason.
    @discardableResult
    func markRunning(jobID: Int64, now: Date = Date()) throws -> JobRecord {
        try updateJob(jobID) { job in
            job.state = .running
            job.pauseReason = nil
            if job.startedAt == nil { job.startedAt = now }
        }
    }

    @discardableResult
    func pause(jobID: Int64, reason: PauseReason) throws -> JobRecord {
        try updateJob(jobID) { job in
            job.state = .paused
            job.pauseReason = reason
        }
    }

    /// `completed`, or `completed_with_failures` if any item failed (spec §7.3).
    @discardableResult
    func finish(jobID: Int64, now: Date = Date()) throws -> JobRecord {
        try updateJob(jobID) { job in
            job.state = job.failedItems > 0 ? .completedWithFailures : .completed
            job.pauseReason = nil
            job.finishedAt = now
        }
    }

    /// Running and paused jobs of a destination, oldest first.
    func activeJobs(destinationID: String) throws -> [JobRecord] {
        try database.writer.read { db in
            try JobRecord
                .filter(Column("destination_id") == destinationID)
                .filter([JobState.running.rawValue, JobState.paused.rawValue].contains(Column("state")))
                .order(Column("id"))
                .fetchAll(db)
        }
    }

    /// The album's most recent job on a destination, optionally only among finished ones.
    func latestJob(destinationID: String, albumID: String, finishedOnly: Bool = false) throws -> JobRecord? {
        try database.writer.read { db in
            var request = JobRecord
                .filter(Column("destination_id") == destinationID)
                .filter(Column("album_local_id") == albumID)
            if finishedOnly {
                request = request.filter(
                    [JobState.completed.rawValue, JobState.completedWithFailures.rawValue].contains(Column("state"))
                )
            }
            return try request.order(Column("id").desc).fetchOne(db)
        }
    }

    // MARK: - Items

    func items(jobID: Int64, state: JobItemState? = nil) throws -> [JobItemRecord] {
        try database.writer.read { db in
            var request = JobItemRecord.filter(Column("job_id") == jobID)
            if let state {
                request = request.filter(Column("state") == state.rawValue)
            }
            return try request.order(Column("id")).fetchAll(db)
        }
    }

    /// The next `pending` item in snapshot order.
    func nextPendingItem(jobID: Int64) throws -> JobItemRecord? {
        try database.writer.read { db in
            try JobItemRecord
                .filter(Column("job_id") == jobID)
                .filter(Column("state") == JobItemState.pending.rawValue)
                .order(Column("id"))
                .fetchOne(db)
        }
    }

    func markInProgress(itemID: Int64, now: Date = Date()) throws {
        try setItemState(itemID, .inProgress, now: now)
    }

    /// Back to `pending` (stop or environment pause): attempts are kept.
    func markPending(itemID: Int64, now: Date = Date()) throws {
        try setItemState(itemID, .pending, now: now)
    }

    func recordFailedAttempt(itemID: Int64, attempts: Int, error: String, now: Date = Date()) throws {
        try database.writer.write { db in
            try db.execute(
                sql: "UPDATE job_item SET attempts = ?, last_error = ?, updated_at = ? WHERE id = ?",
                arguments: [attempts, error, now, itemID]
            )
        }
    }

    /// Spec §7.1 step 9 (and step 0): in one transaction the item becomes `done` or `skipped` with
    /// its files, and the job's counters are updated. Only an `in_progress` item is counted.
    @discardableResult
    func complete(
        itemID: Int64, jobID: Int64, state: JobItemState, files: ItemFiles, bytes: Int64, now: Date = Date()
    ) throws -> JobRecord {
        precondition(state == .done || state == .skipped)
        return try database.writer.write { db in
            try db.execute(
                sql: """
                    UPDATE job_item SET state = ?, photo_file_name = ?, photo_sha256 = ?, video_file_name = ?,
                        video_sha256 = ?, bytes = ?, last_error = NULL, updated_at = ?
                    WHERE id = ? AND state = 'in_progress'
                    """,
                arguments: [state.rawValue, files.photoFileName, files.photoSHA256, files.videoFileName,
                            files.videoSHA256, bytes, now, itemID]
            )
            if db.changesCount == 1 {
                let counter = state == .done ? "done_items" : "skipped_items"
                try db.execute(
                    sql: "UPDATE job SET \(counter) = \(counter) + 1, bytes_written = bytes_written + ? WHERE id = ?",
                    arguments: [state == .done ? bytes : 0, jobID]
                )
            }
            return try Self.fetchJob(db, jobID)
        }
    }

    /// The item failed for good (spec §7.3): `failed` with its Spanish error; the job continues.
    @discardableResult
    func markFailed(itemID: Int64, jobID: Int64, attempts: Int, error: String, now: Date = Date()) throws -> JobRecord {
        try database.writer.write { db in
            try db.execute(
                sql: """
                    UPDATE job_item SET state = 'failed', attempts = ?, last_error = ?, updated_at = ?
                    WHERE id = ? AND state = 'in_progress'
                    """,
                arguments: [attempts, error, now, itemID]
            )
            if db.changesCount == 1 {
                try db.execute(sql: "UPDATE job SET failed_items = failed_items + 1 WHERE id = ?", arguments: [jobID])
            }
            return try Self.fetchJob(db, jobID)
        }
    }

    // MARK: - Helpers

    private func setItemState(_ itemID: Int64, _ state: JobItemState, now: Date) throws {
        try database.writer.write { db in
            try db.execute(
                sql: "UPDATE job_item SET state = ?, updated_at = ? WHERE id = ?",
                arguments: [state.rawValue, now, itemID]
            )
        }
    }

    private func updateJob(_ jobID: Int64, _ change: (inout JobRecord) -> Void) throws -> JobRecord {
        try database.writer.write { db in
            var job = try Self.fetchJob(db, jobID)
            change(&job)
            try job.update(db)
            return job
        }
    }

    private static func fetchJob(_ db: Database, _ jobID: Int64) throws -> JobRecord {
        guard let job = try JobRecord.fetchOne(db, key: jobID) else {
            throw JobRepositoryError.jobNotFound(jobID)
        }
        return job
    }
}
