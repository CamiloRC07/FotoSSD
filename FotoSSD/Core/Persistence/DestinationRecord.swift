import Foundation
import GRDB

/// A row of the `destination` table (spec §6).
struct DestinationRecord: Codable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "destination"

    /// Same as the `id` in `.fotossd/volume.json`.
    var id: String
    /// Volume name shown in the UI while the SSD is disconnected.
    var displayName: String
    /// Security-scoped bookmark of the chosen root folder.
    var bookmark: Data
    var isActive: Bool
    var createdAt: Date
    var lastSeenAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case displayName = "display_name"
        case bookmark
        case isActive = "is_active"
        case createdAt = "created_at"
        case lastSeenAt = "last_seen_at"
    }
}

/// Reads and writes destinations. Synchronous: call it off the main actor.
struct DestinationRepository: Sendable {
    let database: AppDatabase

    /// The active destination, if any.
    func active() throws -> DestinationRecord? {
        try database.writer.read { db in
            try DestinationRecord
                .filter(Column("is_active") == true)
                .fetchOne(db)
        }
    }

    func all() throws -> [DestinationRecord] {
        try database.writer.read { db in
            try DestinationRecord.order(Column("created_at")).fetchAll(db)
        }
    }

    /// Makes `id` the only active destination, inserting it or updating its name and bookmark.
    /// Other destinations are kept, marked inactive. `created_at` is preserved for known ids.
    @discardableResult
    func activate(id: String, displayName: String, bookmark: Data, now: Date = Date()) throws -> DestinationRecord {
        try database.writer.write { db in
            try db.execute(
                sql: "UPDATE destination SET is_active = 0 WHERE is_active = 1 AND id <> ?",
                arguments: [id]
            )
            var record = try DestinationRecord.fetchOne(db, key: id)
                ?? DestinationRecord(
                    id: id, displayName: displayName, bookmark: bookmark,
                    isActive: true, createdAt: now, lastSeenAt: now
                )
            record.displayName = displayName
            record.bookmark = bookmark
            record.isActive = true
            record.lastSeenAt = now
            try record.save(db)
            return record
        }
    }

    /// Replaces the bookmark (used when the resolved bookmark was stale).
    func updateBookmark(id: String, bookmark: Data) throws {
        try database.writer.write { db in
            try db.execute(
                sql: "UPDATE destination SET bookmark = ? WHERE id = ?",
                arguments: [bookmark, id]
            )
        }
    }

    /// Records that the destination was reachable now, refreshing its display name.
    func markSeen(id: String, displayName: String, now: Date = Date()) throws {
        try database.writer.write { db in
            try db.execute(
                sql: "UPDATE destination SET display_name = ?, last_seen_at = ? WHERE id = ?",
                arguments: [displayName, now, id]
            )
        }
    }
}
