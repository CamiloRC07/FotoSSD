import Foundation
import GRDB
import Testing
@testable import FotoSSD

struct DestinationRepositoryTests {
    private func makeRepository() throws -> DestinationRepository {
        DestinationRepository(database: try AppDatabase.inMemory())
    }

    @Test func migrationCreatesDestinationTable() throws {
        let database = try AppDatabase.inMemory()
        let columns = try database.writer.read { db in
            try db.columns(in: "destination").map(\.name)
        }
        #expect(Set(columns) == ["id", "display_name", "bookmark", "is_active", "created_at", "last_seen_at"])
        let applied = try database.writer.read { db in
            try AppDatabase.migrator.appliedMigrations(db)
        }
        #expect(applied.contains("v1_destination"))
    }

    @Test func emptyDatabaseHasNoActiveDestination() throws {
        #expect(try makeRepository().active() == nil)
    }

    @Test func activateInsertsAndReturnsActive() throws {
        let repository = try makeRepository()
        let bookmark = Data([1, 2, 3])

        try repository.activate(id: "a", displayName: "SSD A", bookmark: bookmark)

        let active = try #require(try repository.active())
        #expect(active.id == "a")
        #expect(active.displayName == "SSD A")
        #expect(active.bookmark == bookmark)
        #expect(active.isActive)
    }

    @Test func activatingAnotherKeepsThePreviousAsInactive() throws {
        let repository = try makeRepository()
        try repository.activate(id: "a", displayName: "SSD A", bookmark: Data([1]))
        try repository.activate(id: "b", displayName: "SSD B", bookmark: Data([2]))

        #expect(try repository.active()?.id == "b")
        let all = try repository.all()
        #expect(all.count == 2)
        #expect(all.filter(\.isActive).map(\.id) == ["b"])
    }

    @Test func reactivatingKeepsCreatedAtAndUpdatesBookmark() throws {
        let repository = try makeRepository()
        let firstDate = Date(timeIntervalSince1970: 1_700_000_000)
        try repository.activate(id: "a", displayName: "SSD A", bookmark: Data([1]), now: firstDate)
        try repository.activate(id: "b", displayName: "SSD B", bookmark: Data([2]))

        let later = Date(timeIntervalSince1970: 1_800_000_000)
        try repository.activate(id: "a", displayName: "SSD A2", bookmark: Data([9]), now: later)

        let active = try #require(try repository.active())
        #expect(active.id == "a")
        #expect(active.displayName == "SSD A2")
        #expect(active.bookmark == Data([9]))
        #expect(abs(active.createdAt.timeIntervalSince(firstDate)) < 0.01)
        #expect(abs(active.lastSeenAt.timeIntervalSince(later)) < 0.01)
        #expect(try repository.all().count == 2)
    }

    @Test func updateBookmarkAndMarkSeen() throws {
        let repository = try makeRepository()
        try repository.activate(id: "a", displayName: "SSD A", bookmark: Data([1]))

        try repository.updateBookmark(id: "a", bookmark: Data([7, 7]))
        let seen = Date(timeIntervalSince1970: 1_900_000_000)
        try repository.markSeen(id: "a", displayName: "Renamed", now: seen)

        let active = try #require(try repository.active())
        #expect(active.bookmark == Data([7, 7]))
        #expect(active.displayName == "Renamed")
        #expect(abs(active.lastSeenAt.timeIntervalSince(seen)) < 0.01)
    }

    @Test func databaseRejectsTwoActiveDestinations() throws {
        let database = try AppDatabase.inMemory()
        let repository = DestinationRepository(database: database)
        try repository.activate(id: "a", displayName: "A", bookmark: Data([1]))

        #expect(throws: (any Error).self) {
            try database.writer.write { db in
                try db.execute(sql: """
                    INSERT INTO destination (id, display_name, bookmark, is_active, created_at, last_seen_at)
                    VALUES ('b', 'B', x'00', 1, '2026-01-01 00:00:00.000', '2026-01-01 00:00:00.000')
                    """)
            }
        }
    }
}

struct FileLogSinkTests {
    @Test func writesFormattedLines() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let sink = FileLogSink(directory: tmp.url.appendingPathComponent("logs"))

        sink.write(level: .warning, category: .destination, message: "line one\nline two")
        sink.write(level: .info, category: .db, message: "second")
        sink.flush()

        let text = try String(contentsOf: sink.fileURL(index: 0), encoding: .utf8)
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        #expect(lines.count == 2)
        #expect(lines[0].contains(" WARN  [destination] line one\\nline two"))
        #expect(lines[1].contains(" INFO  [db] second"))
        // ISO 8601 timestamp with fractional seconds first, e.g. 2026-12-01T10:00:00.123-03:00
        let timestamp = String(lines[0].prefix(while: { $0 != " " }))
        #expect(timestamp.count >= 24)
        #expect(timestamp.contains("T"))
    }

    @Test func rotatesAndKeepsAtMostMaxFiles() throws {
        let tmp = try TemporaryDirectory()
        defer { tmp.remove() }
        let folder = tmp.url.appendingPathComponent("logs")
        let sink = FileLogSink(directory: folder, maxFileSize: 300, maxFiles: 3)

        for index in 0..<40 {
            sink.write(level: .info, category: .engine, message: "message number \(index) with some padding text")
        }
        sink.flush()

        let files = try tmp.contents(of: folder)
        #expect(files == ["fotossd.1.log", "fotossd.2.log", "fotossd.log"])
        for name in files {
            let size = try FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? Int ?? 0
            #expect(size <= 300, "\(name) is \(size) bytes")
        }
        // The newest entry is in the current file.
        let current = try String(contentsOf: sink.fileURL(index: 0), encoding: .utf8)
        #expect(current.contains("message number 39 "))
    }
}

struct JobMigrationTests {
    @Test func migrationCreatesJobTables() throws {
        let database = try AppDatabase.inMemory()
        let (jobColumns, itemColumns, applied) = try database.writer.read { db in
            (try db.columns(in: "job").map(\.name),
             try db.columns(in: "job_item").map(\.name),
             try AppDatabase.migrator.appliedMigrations(db))
        }
        #expect(Set(jobColumns) == [
            "id", "destination_id", "album_local_id", "album_title", "album_folder", "state", "pause_reason",
            "queue_position", "total_items", "done_items", "skipped_items", "failed_items", "bytes_written",
            "retry_of_job_id", "created_at", "started_at", "finished_at",
        ])
        #expect(Set(itemColumns) == [
            "id", "job_id", "asset_local_id", "creation_date", "is_live_photo", "state", "attempts", "last_error",
            "photo_file_name", "photo_sha256", "video_file_name", "video_sha256", "bytes", "updated_at",
        ])
        #expect(applied.contains("v2_job"))
    }

    @Test func jobsAreScopedToTheirDestination() throws {
        let database = try AppDatabase.inMemory()
        try DestinationRepository(database: database).activate(id: "a", displayName: "A", bookmark: Data([1]))
        try DestinationRepository(database: database).activate(id: "b", displayName: "B", bookmark: Data([2]))
        let jobs = JobRepository(database: database)
        let items = [NewJobItem(assetLocalID: "X", creationDate: nil, isLivePhoto: false)]
        let onA = try jobs.createJob(destinationID: "a", albumID: "ALB", albumTitle: "T", albumFolder: "T", items: items)
        try jobs.pause(jobID: try #require(onA.id), reason: .user)
        _ = try jobs.createJob(destinationID: "b", albumID: "ALB", albumTitle: "T", albumFolder: "T", items: items)

        #expect(try jobs.activeJobs(destinationID: "a").map(\.id) == [onA.id])
        #expect(try jobs.latestJob(destinationID: "a", albumID: "ALB")?.id == onA.id)
        #expect(try jobs.activeJobs(destinationID: "b").count == 1)
        #expect(onA.queuePosition == 1)
    }
}
