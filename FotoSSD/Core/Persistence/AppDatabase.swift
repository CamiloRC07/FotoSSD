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
