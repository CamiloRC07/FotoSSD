import Foundation

/// One row of `.fotossd/albums.csv` (spec §5): which folder belongs to which album.
struct AlbumEntry: Equatable, Sendable {
    let albumLocalID: String
    let folderName: String
    let albumTitle: String
    /// ISO 8601 with offset.
    let createdAt: String
}

enum AlbumsIndexError: Error, Equatable, Sendable {
    /// The file cannot be trusted (wrong header, wrong field count…). FotoSSD never modifies it.
    case corrupted(String)
}

/// What `albums.csv` holds right now.
struct AlbumsIndexSnapshot: Equatable, Sendable {
    let entries: [AlbumEntry]
    let fileExists: Bool
    /// Bytes up to the last complete row; anything after it is a row cut by a disconnection.
    let completeByteCount: Int
    let hasIncompleteTail: Bool

    static let empty = AlbumsIndexSnapshot(entries: [], fileExists: false, completeByteCount: 0, hasIncompleteTail: false)

    func entry(forAlbum albumID: String) -> AlbumEntry? {
        entries.first { $0.albumLocalID == albumID }
    }
}

/// Reads and appends `.fotossd/albums.csv`: UTF-8 with BOM, RFC 4180, `\r\n`, append-only
/// (same conventions as `manifest.csv`, decided with the user).
enum AlbumsIndexFile {
    static let header = ["album_local_id", "folder_name", "album_title", "created_at"]

    static func read(root: URL) throws -> AlbumsIndexSnapshot {
        let url = DestinationLayout.albumsFile(in: root)
        let data: Data
        do {
            data = try DurableIO.readAll(at: url, bypassCache: true)
        } catch let error as FileIOError where error.code == ENOENT {
            return .empty
        }

        let parsed = CSV.parse(data)
        guard let first = parsed.records.first else {
            throw AlbumsIndexError.corrupted("no header row (\(data.count) bytes)")
        }
        guard first == header else {
            throw AlbumsIndexError.corrupted("unexpected header: \(first.joined(separator: ","))")
        }
        var entries: [AlbumEntry] = []
        for (offset, record) in parsed.records.dropFirst().enumerated() {
            guard record.count == header.count, !record[0].isEmpty, !record[1].isEmpty else {
                throw AlbumsIndexError.corrupted("row \(offset + 2) has \(record.count) fields or empty ids")
            }
            entries.append(AlbumEntry(albumLocalID: record[0], folderName: record[1], albumTitle: record[2], createdAt: record[3]))
        }
        if parsed.hasIncompleteTail {
            Log.destination.warning("albums.csv: incomplete last row ignored (\(parsed.totalByteCount - parsed.completeByteCount) bytes)")
        }
        return AlbumsIndexSnapshot(
            entries: entries,
            fileExists: true,
            completeByteCount: parsed.completeByteCount,
            hasIncompleteTail: parsed.hasIncompleteTail
        )
    }

    static func encodeRow(_ entry: AlbumEntry) -> Data {
        Data(CSV.encodeRecord([entry.albumLocalID, entry.folderName, entry.albumTitle, entry.createdAt]).utf8)
    }

    static func encodeNewFile(with entry: AlbumEntry) -> Data {
        var data = Data(CSV.byteOrderMark)
        data.append(Data(CSV.encodeRecord(header).utf8))
        data.append(encodeRow(entry))
        return data
    }

    /// Adds a row durably. A new file is written in `.fotossd/tmp/`, flushed and renamed into place;
    /// an existing one first loses its incomplete last row (if any), then gets the row appended.
    static func append(_ entry: AlbumEntry, root: URL, snapshot: AlbumsIndexSnapshot) throws {
        let url = DestinationLayout.albumsFile(in: root)
        if !snapshot.fileExists {
            let tmpURL = DestinationLayout.tmpFolder(in: root)
                .appendingPathComponent("albums-\(UUID().uuidString).tmp", isDirectory: false)
            try DurableIO.createFile(at: tmpURL, contents: encodeNewFile(with: entry))
            do {
                try DurableIO.rename(tmpURL, to: url)
            } catch {
                try? DurableIO.remove(tmpURL)
                throw error
            }
            DurableIO.syncDirectory(DestinationLayout.internalFolder(in: root))
            return
        }
        if snapshot.hasIncompleteTail {
            Log.destination.warning("albums.csv: truncating the incomplete last row at byte \(snapshot.completeByteCount)")
            try DurableIO.truncate(url, toLength: Int64(snapshot.completeByteCount))
        }
        try DurableIO.append(encodeRow(entry), to: url)
    }
}

/// The folder an album would use (read-only).
struct AlbumFolderPlan: Equatable, Sendable {
    let folderName: String
    /// True if `albums.csv` already assigns this folder to the album.
    let isRegistered: Bool
}

/// The album's folder, registered and present on the SSD.
struct AlbumFolder: Equatable, Sendable {
    let name: String
    let url: URL
    let wasRegisteredNow: Bool
    let wasCreatedNow: Bool
}

/// Album → folder (spec §5.1): the folder registered in `albums.csv` (kept even if the album is renamed),
/// otherwise the sanitized title, with ` (2)`, ` (3)`… if the name is taken by another album or by any
/// file or folder FotoSSD did not register (decided with the user: never mix with foreign folders).
struct AlbumFolderResolver: Sendable {
    let root: URL

    func plan(albumID: String, title: String) throws -> AlbumFolderPlan {
        try plan(albumID: albumID, title: title, snapshot: AlbumsIndexFile.read(root: root))
    }

    /// Registers the album in `albums.csv` if needed (before creating the folder, so a crash in
    /// between leaves a registered name, never an unregistered folder) and creates the folder.
    func prepare(albumID: String, title: String, now: Date = Date(), timeZone: TimeZone = .current) throws -> AlbumFolder {
        let log = Log.destination
        let snapshot = try AlbumsIndexFile.read(root: root)
        let plan = try plan(albumID: albumID, title: title, snapshot: snapshot)

        if plan.isRegistered {
            if let entry = snapshot.entry(forAlbum: albumID), entry.albumTitle != title {
                log.info("Album renamed in Photos (\"\(entry.albumTitle)\" → \"\(title)\"); keeping folder \"\(plan.folderName)\"")
            }
        } else {
            let entry = AlbumEntry(
                albumLocalID: albumID,
                folderName: plan.folderName,
                albumTitle: title,
                createdAt: Self.timestamp(now, timeZone: timeZone)
            )
            try AlbumsIndexFile.append(entry, root: root, snapshot: snapshot)
            log.info("albums.csv: registered album \(albumID) → \"\(plan.folderName)\"")
        }

        let url = root.appendingPathComponent(plan.folderName, isDirectory: true)
        var isDirectory: ObjCBool = false
        var created = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                log.error("A file (not a folder) is named like the album folder: \(plan.folderName)")
                throw FileIOError(operation: "mkdir", path: url.path, code: ENOTDIR)
            }
        } else {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            DurableIO.syncDirectory(root)
            created = true
            log.info("Album folder created: \"\(plan.folderName)\"")
        }
        return AlbumFolder(name: plan.folderName, url: url, wasRegisteredNow: !plan.isRegistered, wasCreatedNow: created)
    }

    private func plan(albumID: String, title: String, snapshot: AlbumsIndexSnapshot) throws -> AlbumFolderPlan {
        if let entry = snapshot.entry(forAlbum: albumID) {
            return AlbumFolderPlan(folderName: entry.folderName, isRegistered: true)
        }
        var taken = Set(snapshot.entries.map(\.folderName))
        taken.formUnion(try FileManager.default.contentsOfDirectory(atPath: root.path))
        taken.insert(DestinationLayout.internalFolderName)

        let base = AlbumFolderNaming.sanitize(title)
        let name = AlbumFolderNaming.uniqueName(base, taken: taken)
        if name != base {
            Log.destination.info("Folder name \"\(base)\" is taken (another album or a folder FotoSSD did not create); using \"\(name)\"")
        }
        return AlbumFolderPlan(folderName: name, isRegistered: false)
    }

    static func timestamp(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }
}
