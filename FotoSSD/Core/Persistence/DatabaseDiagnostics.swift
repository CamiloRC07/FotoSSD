import Foundation
import GRDB

/// Small GRDB/SQLite checks used by the About screen.
enum DatabaseDiagnostics {
    /// Returns the SQLite library version linked through GRDB, e.g. "3.46.1".
    /// Uses a throwaway in-memory database; call it off the main actor.
    static func sqliteVersion() throws -> String? {
        let dbQueue = try DatabaseQueue()
        return try dbQueue.read { db in
            try String.fetchOne(db, sql: "SELECT sqlite_version()")
        }
    }
}
