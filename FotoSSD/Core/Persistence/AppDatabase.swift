import Foundation
import GRDB

/// The app's SQLite database (spec §6): an execution journal and cache, never the source of truth.
final class AppDatabase: Sendable {
    let writer: any DatabaseWriter

    init(_ writer: any DatabaseWriter) throws {
        self.writer = writer
        try Self.migrator.migrate(writer)
    }

    /// Schema migrations. Never edit a registered migration: add a new one.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        // M1: destinations. `is_active` marks the single active destination (decided with the user);
        // the partial unique index enforces "at most one active".
        migrator.registerMigration("v1_destination") { db in
            try db.execute(sql: """
                CREATE TABLE destination (
                    id TEXT PRIMARY KEY NOT NULL,
                    display_name TEXT NOT NULL,
                    bookmark BLOB NOT NULL,
                    is_active BOOLEAN NOT NULL DEFAULT 0,
                    created_at DATETIME NOT NULL,
                    last_seen_at DATETIME NOT NULL
                );
                CREATE UNIQUE INDEX destination_single_active
                    ON destination(is_active) WHERE is_active = 1;
                """)
        }

        // M3: copy jobs and their items (spec §6). `retry_of_job_id` links a "Reintentar fallidos"
        // job to the job it retries; `pause_reason` also accepts `interrupted` (decided with the user).
        migrator.registerMigration("v2_job") { db in
            try db.execute(sql: """
                CREATE TABLE job (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    destination_id TEXT NOT NULL REFERENCES destination(id),
                    album_local_id TEXT NOT NULL,
                    album_title TEXT NOT NULL,
                    album_folder TEXT NOT NULL,
                    state TEXT NOT NULL,
                    pause_reason TEXT,
                    queue_position INTEGER NOT NULL,
                    total_items INTEGER NOT NULL DEFAULT 0,
                    done_items INTEGER NOT NULL DEFAULT 0,
                    skipped_items INTEGER NOT NULL DEFAULT 0,
                    failed_items INTEGER NOT NULL DEFAULT 0,
                    bytes_written INTEGER NOT NULL DEFAULT 0,
                    retry_of_job_id INTEGER REFERENCES job(id),
                    created_at DATETIME NOT NULL,
                    started_at DATETIME,
                    finished_at DATETIME
                );
                CREATE INDEX job_destination_album ON job(destination_id, album_local_id);
                CREATE INDEX job_state ON job(state);

                CREATE TABLE job_item (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    job_id INTEGER NOT NULL REFERENCES job(id) ON DELETE CASCADE,
                    asset_local_id TEXT NOT NULL,
                    creation_date TEXT,
                    is_live_photo BOOLEAN NOT NULL,
                    state TEXT NOT NULL,
                    attempts INTEGER NOT NULL DEFAULT 0,
                    last_error TEXT,
                    photo_file_name TEXT,
                    photo_sha256 TEXT,
                    video_file_name TEXT,
                    video_sha256 TEXT,
                    bytes INTEGER NOT NULL DEFAULT 0,
                    updated_at DATETIME NOT NULL,
                    UNIQUE(job_id, asset_local_id)
                );
                CREATE INDEX job_item_job_state ON job_item(job_id, state);
                CREATE INDEX job_item_state ON job_item(state);
                """)
        }

        return migrator
    }

    /// Location of the on-disk database: Application Support/Database/fotossd.sqlite
    /// (not in Documents, which is visible in the Files app).
    static func defaultURL() throws -> URL {
        let fileManager = FileManager.default
        let support = try fileManager.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let folder = support.appendingPathComponent("Database", isDirectory: true)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("fotossd.sqlite", isDirectory: false)
    }

    /// Opens (creating if needed) the on-disk database. DatabasePool uses WAL mode.
    static func openShared() throws -> AppDatabase {
        let url = try defaultURL()
        let pool = try DatabasePool(path: url.path)
        return try AppDatabase(pool)
    }

    /// An empty in-memory database (tests, or fallback when the file cannot be opened).
    static func inMemory() throws -> AppDatabase {
        try AppDatabase(DatabaseQueue())
    }
}
