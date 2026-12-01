import Foundation

/// `resource` column of the manifest (spec §5.3).
enum ManifestResource: String, Hashable, Sendable {
    case photo
    case liveVideo = "live_video"

    init?(kind: PhotoResourceKind) {
        switch kind {
        case .photo: self = .photo
        case .pairedVideo: self = .liveVideo
        case .alternatePhoto, .other: return nil
        }
    }
}

/// One row of `manifest.csv`: one file (a photo and its Live Photo video are two rows).
struct ManifestRow: Equatable, Sendable {
    let fileName: String
    let sha256: String
    let sizeBytes: Int64
    let resource: ManifestResource
    let originalFilename: String
    let assetLocalID: String
    /// ISO 8601 with the device's offset (decided with the user); empty if the photo has no date.
    let creationDate: String
    let albumLocalID: String
    /// ISO 8601 with the device's offset (decided with the user).
    let copiedAt: String
    let appBuild: String

    var fields: [String] {
        [fileName, sha256, String(sizeBytes), resource.rawValue, originalFilename, assetLocalID,
         creationDate, albumLocalID, copiedAt, appBuild]
    }

    /// Same file for the same asset and resource (used to avoid writing a row twice).
    var identity: String {
        [assetLocalID, resource.rawValue, fileName, sha256].joined(separator: "\u{1F}")
    }
}

enum ManifestError: Error, Equatable, Sendable {
    /// The file cannot be trusted (wrong header, invalid row…). FotoSSD never modifies it then.
    case corrupted(folder: String, reason: String)
}

/// What a `manifest.csv` holds right now.
struct ManifestSnapshot: Equatable, Sendable {
    let rows: [ManifestRow]
    let fileExists: Bool
    /// Bytes up to the end of the last complete row.
    let completeByteCount: Int
    let totalByteCount: Int

    var hasIncompleteTail: Bool { completeByteCount < totalByteCount }

    static let missing = ManifestSnapshot(rows: [], fileExists: false, completeByteCount: 0, totalByteCount: 0)
}

/// `manifest.csv` in each album folder (spec §5.3): UTF-8 with BOM, `,`, RFC 4180, `\r\n`, append-only.
enum ManifestFile {
    static let fileName = "manifest.csv"
    static let header = [
        "file_name", "sha256", "size_bytes", "resource", "original_filename", "asset_local_id",
        "creation_date", "album_local_id", "copied_at", "app_build",
    ]

    static func url(in albumFolder: URL) -> URL {
        albumFolder.appendingPathComponent(fileName, isDirectory: false)
    }

    /// Reads and validates the manifest without modifying it. An incomplete last row (the disk
    /// was disconnected while writing) is reported, not removed: see `repairTail`.
    static func read(albumFolder: URL) throws -> ManifestSnapshot {
        let folder = albumFolder.lastPathComponent
        let data: Data
        do {
            data = try DurableIO.readAll(at: url(in: albumFolder), bypassCache: true)
        } catch let error as FileIOError where error.code == ENOENT {
            return .missing
        }

        let parsed = CSV.parse(data)
        guard let first = parsed.records.first else {
            throw ManifestError.corrupted(folder: folder, reason: "no header row (\(data.count) bytes)")
        }
        guard first == header else {
            throw ManifestError.corrupted(folder: folder, reason: "unexpected header: \(first.joined(separator: ","))")
        }
        var rows: [ManifestRow] = []
        rows.reserveCapacity(parsed.records.count - 1)
        for (offset, record) in parsed.records.dropFirst().enumerated() {
            guard let row = Self.row(from: record) else {
                throw ManifestError.corrupted(folder: folder, reason: "row \(offset + 2) is invalid (\(record.count) fields)")
            }
            rows.append(row)
        }
        return ManifestSnapshot(
            rows: rows, fileExists: true,
            completeByteCount: parsed.completeByteCount, totalByteCount: parsed.totalByteCount
        )
    }

    /// Spec §5.3: cuts the file back to its last `\r\n` (logged by the caller).
    static func repairTail(albumFolder: URL, snapshot: ManifestSnapshot) throws {
        guard snapshot.fileExists, snapshot.hasIncompleteTail else { return }
        try DurableIO.truncate(url(in: albumFolder), toLength: Int64(snapshot.completeByteCount))
    }

    static func encode(_ rows: [ManifestRow]) -> Data {
        Data(rows.map { CSV.encodeRecord($0.fields) }.joined().utf8)
    }

    static func encodeNewFile(with rows: [ManifestRow]) -> Data {
        var data = Data(CSV.byteOrderMark)
        data.append(Data(CSV.encodeRecord(header).utf8))
        data.append(encode(rows))
        return data
    }

    static func row(from record: [String]) -> ManifestRow? {
        guard record.count == header.count,
              !record[0].isEmpty,
              record[1].count == 64, record[1].allSatisfy({ $0.isHexDigit }),
              let size = Int64(record[2]), size >= 0,
              let resource = ManifestResource(rawValue: record[3]),
              !record[5].isEmpty else {
            return nil
        }
        return ManifestRow(
            fileName: record[0], sha256: record[1].lowercased(), sizeBytes: size, resource: resource,
            originalFilename: record[4], assetLocalID: record[5], creationDate: record[6],
            albumLocalID: record[7], copiedAt: record[8], appBuild: record[9]
        )
    }
}

/// Spec §7.4: `(asset_local_id, resource) → (file_name, size, sha256)` for one album folder.
/// Rows whose file no longer exists do not count; a later row wins over an earlier one.
struct ManifestIndex: Equatable, Sendable {
    struct Key: Hashable, Sendable {
        let assetLocalID: String
        let resource: ManifestResource
    }

    struct Entry: Equatable, Sendable {
        let fileName: String
        let sizeBytes: Int64
        let sha256: String
    }

    private(set) var entries: [Key: Entry] = [:]
    /// Rows ignored because their file is missing.
    private(set) var missingFileRows = 0

    init() {}

    /// `existingFiles`: names present in the album folder.
    init(rows: [ManifestRow], existingFiles: Set<String>) {
        for row in rows {
            if existingFiles.contains(row.fileName) {
                record(row)
            } else {
                missingFileRows += 1
            }
        }
    }

    func entry(_ assetLocalID: String, _ resource: ManifestResource) -> Entry? {
        entries[Key(assetLocalID: assetLocalID, resource: resource)]
    }

    mutating func record(_ row: ManifestRow) {
        entries[Key(assetLocalID: row.assetLocalID, resource: row.resource)] =
            Entry(fileName: row.fileName, sizeBytes: row.sizeBytes, sha256: row.sha256)
    }

    /// Spec §8 "X de Y": the asset has its photo row (and its video row if it is a Live Photo).
    func covers(assetLocalID: String, isLivePhoto: Bool) -> Bool {
        guard entry(assetLocalID, .photo) != nil else { return false }
        return !isLivePhoto || entry(assetLocalID, .liveVideo) != nil
    }

    var count: Int { entries.count }
}

/// Appends rows to one album's manifest (spec §7.1 step 8), durably and without duplicates.
/// A new file is written in `.fotossd/tmp/`, flushed and renamed into place; an existing one gets the
/// rows appended and flushed (`F_FULLFSYNC`). After a failed append the file is re-read (and its
/// incomplete last row cut) before the next one. Used from one task at a time.
final class ManifestWriter {
    let albumFolder: URL
    let tmpFolder: URL
    private let faultHook: FaultHook?
    private var fileExists: Bool
    /// The file's length as last written; nil after a failure (re-read before appending).
    private var knownLength: Int?
    private var identities: Set<String>

    init(albumFolder: URL, tmpFolder: URL, snapshot: ManifestSnapshot, faultHook: FaultHook? = nil) {
        self.albumFolder = albumFolder
        self.tmpFolder = tmpFolder
        self.faultHook = faultHook
        self.fileExists = snapshot.fileExists
        // A tail left by a disconnection must be cut first: force a re-read.
        self.knownLength = snapshot.hasIncompleteTail ? nil : snapshot.completeByteCount
        self.identities = Set(snapshot.rows.map(\.identity))
    }

    /// Writes the rows not already in the file. Returns the rows actually written.
    @discardableResult
    func append(_ rows: [ManifestRow]) throws -> [ManifestRow] {
        let url = ManifestFile.url(in: albumFolder)
        if fileExists && knownLength == nil {
            try reload()
        }
        let newRows = rows.filter { !identities.contains($0.identity) }
        guard !newRows.isEmpty else { return [] }

        if !fileExists {
            let data = ManifestFile.encodeNewFile(with: newRows)
            try faultHook?(.manifestAppend(url: url, data: data))
            try createFile(data, at: url)
            fileExists = true
            knownLength = data.count
        } else {
            let data = ManifestFile.encode(newRows)
            try faultHook?(.manifestAppend(url: url, data: data))
            do {
                try DurableIO.append(data, to: url)
            } catch {
                knownLength = nil
                throw error
            }
            knownLength = (knownLength ?? 0) + data.count
        }
        identities.formUnion(newRows.map(\.identity))
        return newRows
    }

    private func reload() throws {
        let snapshot = try ManifestFile.read(albumFolder: albumFolder)
        if snapshot.hasIncompleteTail {
            Log.engine.warning("manifest.csv (\(albumFolder.lastPathComponent)): cutting an incomplete last row (\(snapshot.totalByteCount - snapshot.completeByteCount) bytes) before appending")
            try ManifestFile.repairTail(albumFolder: albumFolder, snapshot: snapshot)
        }
        fileExists = snapshot.fileExists
        knownLength = snapshot.completeByteCount
        identities = Set(snapshot.rows.map(\.identity))
    }

    private func createFile(_ data: Data, at url: URL) throws {
        let tmpURL = tmpFolder.appendingPathComponent("manifest-\(UUID().uuidString).tmp", isDirectory: false)
        try DurableIO.createFile(at: tmpURL, contents: data)
        do {
            // Never replace a manifest that appeared meanwhile.
            guard !DurableIO.exists(url) else {
                throw FileIOError(operation: "rename(manifest)", path: url.path, code: EEXIST)
            }
            try DurableIO.rename(tmpURL, to: url)
        } catch {
            try? DurableIO.remove(tmpURL)
            knownLength = nil
            fileExists = DurableIO.exists(url)
            throw error
        }
        DurableIO.syncDirectory(albumFolder)
    }
}
