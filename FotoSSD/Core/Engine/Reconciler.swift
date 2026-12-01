import Foundation

/// The album's folder, ready for a job: reconciled with the SSD (spec §7.4).
struct PreparedAlbum: Sendable {
    let folder: AlbumFolder
    let tmpFolder: URL
    /// After cutting an incomplete last row, if there was one.
    let manifest: ManifestSnapshot
    let index: ManifestIndex
    let report: ReconcileReport
}

struct ReconcileReport: Equatable, Sendable {
    var tmpEntriesRemoved = 0
    var manifestRows = 0
    var truncatedBytes = 0
    var rowsWithMissingFile = 0
    var indexedFiles = 0
    var filesInFolder = 0
}

/// Spec §7.4, before every job (start, resume, retry): check `volume.json`, empty `.fotossd/tmp/`,
/// load `albums.csv`, then read the album's `manifest.csv` (cutting a broken last row) and build the
/// in-memory index. Call off the main actor, with security-scoped access to `root` held.
struct Reconciler: Sendable {
    var destinationService = DestinationService()
    var timeZone: TimeZone = .current
    var now: @Sendable () -> Date = { Date() }

    func reconcile(root: URL, destinationID: String, albumID: String, albumTitle: String) throws -> PreparedAlbum {
        let log = Log.engine
        log.info("Reconcile: album \(albumID) \"\(albumTitle)\" on destination \(destinationID)")
        var report = ReconcileReport()

        // 1. volume.json must carry the saved destination's id.
        do {
            let volume = try destinationService.inspect(root: root, expectedID: destinationID)
            log.info("Reconcile: volume.json OK, \(volume.availableBytes.map { "\($0)" } ?? "?") bytes free")
        } catch {
            throw CopyError.destination(DestinationError.from(error))
        }

        // 2. Empty .fotossd/tmp/ (anything there is a leftover of an interrupted write).
        let tmpFolder = DestinationLayout.tmpFolder(in: root)
        do {
            try FileManager.default.createDirectory(at: tmpFolder, withIntermediateDirectories: true)
            report.tmpEntriesRemoved = try Self.emptyFolder(tmpFolder)
        } catch {
            log.error("Reconcile: cannot prepare .fotossd/tmp: \(error)")
            throw CopyError.from(error)
        }
        if report.tmpEntriesRemoved > 0 {
            log.warning("Reconcile: removed \(report.tmpEntriesRemoved) leftover item(s) from .fotossd/tmp")
        }

        // 3. albums.csv, and the album's folder (registered there; created if missing).
        let folder: AlbumFolder
        do {
            folder = try AlbumFolderResolver(root: root).prepare(albumID: albumID, title: albumTitle, now: now(), timeZone: timeZone)
        } catch {
            log.error("Reconcile: album folder failed: \(error)")
            throw CopyError.from(error)
        }

        // 4. manifest.csv → index.
        var manifest: ManifestSnapshot
        do {
            manifest = try ManifestFile.read(albumFolder: folder.url)
            if manifest.hasIncompleteTail {
                report.truncatedBytes = manifest.totalByteCount - manifest.completeByteCount
                log.warning("Reconcile: manifest.csv of \"\(folder.name)\" ends with an incomplete row (\(report.truncatedBytes) bytes): cutting it at byte \(manifest.completeByteCount)")
                try ManifestFile.repairTail(albumFolder: folder.url, snapshot: manifest)
                manifest = ManifestSnapshot(
                    rows: manifest.rows, fileExists: true,
                    completeByteCount: manifest.completeByteCount, totalByteCount: manifest.completeByteCount
                )
            }
        } catch {
            log.error("Reconcile: manifest.csv of \"\(folder.name)\" failed: \(error)")
            throw CopyError.from(error)
        }
        let names: Set<String>
        do {
            names = Set(try FileManager.default.contentsOfDirectory(atPath: folder.url.path))
        } catch {
            log.error("Reconcile: cannot list \"\(folder.name)\": \(error)")
            throw CopyError.from(error)
        }
        let index = ManifestIndex(rows: manifest.rows, existingFiles: names)
        report.manifestRows = manifest.rows.count
        report.rowsWithMissingFile = index.missingFileRows
        report.indexedFiles = index.count
        report.filesInFolder = names.count

        // 5. Summary.
        log.info("Reconcile done: folder \"\(folder.name)\" (\(report.filesInFolder) entries), manifest \(manifest.fileExists ? "\(report.manifestRows) rows" : "not created yet"), \(report.indexedFiles) indexed, \(report.rowsWithMissingFile) rows without file, tmp cleaned \(report.tmpEntriesRemoved), truncated \(report.truncatedBytes) bytes")
        return PreparedAlbum(folder: folder, tmpFolder: tmpFolder, manifest: manifest, index: index, report: report)
    }

    /// Deletes everything inside `folder`. Returns how many entries were removed.
    static func emptyFolder(_ folder: URL) throws -> Int {
        let entries = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        var removed = 0
        for entry in entries {
            do {
                try FileManager.default.removeItem(at: entry)
                removed += 1
            } catch {
                Log.engine.warning("Could not delete tmp/\(entry.lastPathComponent): \(error)")
            }
        }
        return removed
    }
}
