import CryptoKit
import Foundation

/// File operations the pipeline needs on the destination volume. Injectable for tests
/// (e.g. a file system that corrupts what it writes).
protocol CopyFileSystem: Sendable {
    func makeWriter(at url: URL) throws -> any ResourceFileWriter
    /// SHA-256 and size, read from the device (cache bypassed).
    func digest(of url: URL) throws -> FileDigest
    func exists(_ url: URL) -> Bool
    func rename(_ source: URL, to destination: URL) throws
    func remove(_ url: URL) throws
    func syncDirectory(_ url: URL)
}

/// The real one: POSIX calls through `DurableIO` (`F_FULLFSYNC`, `F_NOCACHE`, `rename`).
struct DurableCopyFileSystem: CopyFileSystem {
    func makeWriter(at url: URL) throws -> any ResourceFileWriter { try DurableFileWriter(creating: url) }
    func digest(of url: URL) throws -> FileDigest { try DurableIO.digest(of: url, bypassCache: true) }
    func exists(_ url: URL) -> Bool { DurableIO.exists(url) }
    func rename(_ source: URL, to destination: URL) throws { try DurableIO.rename(source, to: destination) }
    func remove(_ url: URL) throws { try DurableIO.remove(url) }
    func syncDirectory(_ url: URL) { DurableIO.syncDirectory(url) }
}

/// One file written to the album folder (or found already there).
struct FileCopyResult: Equatable, Sendable {
    enum Outcome: Equatable, Sendable {
        /// Exported, verified and renamed into place.
        case copied
        /// A file with this name and the same SHA-256 was already there: the tmp was deleted.
        case alreadyExisted
    }

    let kind: PhotoResourceKind
    let originalFilename: String
    /// `<fecha>_<hash12>[_n]`: the photo's is reused by its Live Photo video.
    let baseName: String
    let fileName: String
    let sha256: String
    let sizeBytes: Int64
    let outcome: Outcome
    /// 2, 3… when the plain name was taken by different content (spec §5.2).
    let collisionIndex: Int?
    /// False if only `fsync` worked (`F_FULLFSYNC` unsupported on this volume).
    let fullSync: Bool
}

/// Result of copying one asset (photo + Live Photo video).
struct ItemCopyResult: Equatable, Sendable {
    let asset: PhotoAssetInfo
    let photo: FileCopyResult
    let video: FileCopyResult?
    /// Human-readable warnings (also logged), e.g. an ignored RAW.
    let warnings: [String]
    let duration: TimeInterval

    var files: [FileCopyResult] { [photo] + (video.map { [$0] } ?? []) }
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.sizeBytes } }
}

/// What the pipeline is doing, for the UI.
enum CopyStage: Equatable, Sendable {
    case preparing
    case readingResources
    /// About to export this resource (its original file name, for the UI).
    case starting(PhotoResourceKind, originalFilename: String)
    case exporting(PhotoResourceKind, bytes: Int64)
    case verifying(PhotoResourceKind)
    case finalizing(PhotoResourceKind)
}

/// Spec §7.1 steps 2–7 for one asset: export each resource to `.fotossd/tmp/<uuid>.tmp` while hashing it,
/// flush (`F_FULLFSYNC`), re-read bypassing the cache and compare, then `rename` to the final name.
/// A file with a final name is always verified; on any failure the tmp file is removed.
struct ItemPipeline: Sendable {
    let source: any PhotoSource
    var fileSystem: any CopyFileSystem = DurableCopyFileSystem()
    var timeZone: TimeZone = .current
    /// Upper bound for `_2`, `_3`… (a collision is practically impossible; this only stops a runaway loop).
    var maxCollisionIndex = 99
    /// Tests only (spec §16.1): simulates a crash between steps 5 and 6.
    var faultHook: FaultHook?

    func copy(
        asset: PhotoAssetInfo,
        albumFolder: URL,
        tmpFolder: URL,
        onProgress: @escaping @Sendable (CopyStage) -> Void = { _ in }
    ) async throws -> ItemCopyResult {
        let log = Log.engine
        let started = Date()
        log.info("Item \(asset.localIdentifier): start (live=\(asset.isLivePhoto), folder \"\(albumFolder.lastPathComponent)\")")

        // Step 2: resources.
        onProgress(.readingResources)
        let resources: [PhotoResource]
        do {
            resources = try source.resources(for: asset)
        } catch {
            log.error("Item \(asset.localIdentifier): resources failed: \(error)")
            throw CopyError.from(error)
        }
        log.info("Item \(asset.localIdentifier): resources \(resources.map { "\($0.kind.logName)=\($0.originalFilename)" }.joined(separator: ", "))")

        guard let photo = resources.first(where: { $0.kind == .photo }) else {
            log.error("Item \(asset.localIdentifier): no .photo resource (no original)")
            throw CopyError.noOriginalResource
        }
        var warnings: [String] = []
        if let alternate = resources.first(where: { $0.kind == .alternatePhoto }) {
            log.warning("Item \(asset.localIdentifier): has .alternatePhoto \(alternate.originalFilename) (RAW+JPEG): only .photo is copied")
            warnings.append("Tiene un archivo alternativo (\(alternate.originalFilename), p. ej. RAW): no se copia.")
        }
        let video = resources.first(where: { $0.kind == .pairedVideo })
        if asset.isLivePhoto, video == nil {
            log.warning("Item \(asset.localIdentifier): marked as Live Photo but has no .pairedVideo; copying the photo only")
            warnings.append("Es Live Photo pero no tiene video emparejado: solo se copia la foto.")
        } else if !asset.isLivePhoto, video != nil {
            log.warning("Item \(asset.localIdentifier): has .pairedVideo but is not marked as Live Photo; copying it too")
        }

        let dateStamp = FileNaming.dateStamp(asset.creationDate, timeZone: timeZone)

        // Steps 3–6 for the photo.
        let photoResult = try await copyResource(
            photo, baseFor: { FileNaming.baseName(dateStamp: dateStamp, sha256: $0) },
            albumFolder: albumFolder, tmpFolder: tmpFolder, onProgress: onProgress
        )

        // Step 7: the Live Photo video uses the photo's base name.
        var videoResult: FileCopyResult?
        if let video {
            videoResult = try await copyResource(
                video, baseFor: { _ in photoResult.baseName },
                albumFolder: albumFolder, tmpFolder: tmpFolder, onProgress: onProgress
            )
        }

        let result = ItemCopyResult(
            asset: asset, photo: photoResult, video: videoResult,
            warnings: warnings, duration: Date().timeIntervalSince(started)
        )
        log.info("Item \(asset.localIdentifier): done in \(String(format: "%.2f", result.duration)) s, \(result.totalBytes) bytes")
        return result
    }

    // MARK: - One resource

    private func copyResource(
        _ resource: PhotoResource,
        baseFor: (String) -> String,
        albumFolder: URL,
        tmpFolder: URL,
        onProgress: @escaping @Sendable (CopyStage) -> Void
    ) async throws -> FileCopyResult {
        let exported = try await export(resource, tmpFolder: tmpFolder, onProgress: onProgress)
        // A crash here leaves a verified tmp file behind (spec §7.2, first row).
        try faultHook?(.beforeRename(resource.kind))
        let (ext, usedFallback) = FileNaming.fileExtension(
            originalFilename: resource.originalFilename, uniformTypeIdentifier: resource.uniformTypeIdentifier
        )
        if usedFallback {
            Log.engine.warning("\(resource.kind.logName) \(resource.originalFilename): no usable extension; using \"\(ext)\" from \(resource.uniformTypeIdentifier)")
        }
        onProgress(.finalizing(resource.kind))
        return try commit(
            exported, resource: resource, baseName: baseFor(exported.digest.sha256),
            fileExtension: ext, albumFolder: albumFolder
        )
    }

    private struct ExportedFile {
        let tmpURL: URL
        let digest: FileDigest
        let fullSync: Bool
    }

    /// Steps 3–5: stream to a new tmp file while hashing, flush, re-read and compare.
    private func export(
        _ resource: PhotoResource,
        tmpFolder: URL,
        onProgress: @escaping @Sendable (CopyStage) -> Void
    ) async throws -> ExportedFile {
        let log = Log.engine
        let name = "\(resource.kind.logName) \(resource.originalFilename)"
        let tmpURL = tmpFolder.appendingPathComponent("\(UUID().uuidString).tmp", isDirectory: false)

        // Step 3.
        let writer: any ResourceFileWriter
        do {
            writer = try fileSystem.makeWriter(at: tmpURL)
        } catch {
            log.error("\(name): cannot create \(tmpURL.lastPathComponent): \(error)")
            throw CopyError.from(error)
        }
        log.info("\(name): exporting to tmp/\(tmpURL.lastPathComponent)")
        onProgress(.starting(resource.kind, originalFilename: resource.originalFilename))
        onProgress(.exporting(resource.kind, bytes: 0))

        let sink = ExportSink(writer: writer) { bytes in
            onProgress(.exporting(resource.kind, bytes: bytes))
        }
        do {
            try await source.streamData(of: resource) { chunk in
                try sink.consume(chunk)
            }
        } catch {
            writer.abort()
            if let writeError = sink.writeError {
                log.error("\(name): write to SSD failed after \(sink.byteCount) bytes: \(writeError)")
                throw CopyError.from(writeError)
            }
            if error is CancellationError {
                log.info("\(name): export cancelled after \(sink.byteCount) bytes; tmp deleted")
                throw CopyError.cancelled
            }
            log.error("\(name): Photos export failed after \(sink.byteCount) bytes: \(error)")
            throw CopyError.from(error)
        }
        if let writeError = sink.writeError {
            writer.abort()
            log.error("\(name): write to SSD failed: \(writeError)")
            throw CopyError.from(writeError)
        }
        let expected = sink.finish()

        // Step 4.
        let fullSync: Bool
        do {
            fullSync = try writer.finish()
        } catch {
            writer.abort()
            log.error("\(name): flush/close failed: \(error)")
            throw CopyError.from(error)
        }
        log.info("\(name): exported \(expected.size) bytes, sha256 \(expected.sha256), \(fullSync ? "F_FULLFSYNC" : "fsync (F_FULLFSYNC unsupported)")")

        // Step 5.
        onProgress(.verifying(resource.kind))
        let actual: FileDigest
        do {
            actual = try fileSystem.digest(of: tmpURL)
        } catch {
            removeTmp(tmpURL)
            log.error("\(name): verification read failed: \(error)")
            throw CopyError.from(error)
        }
        guard actual == expected else {
            removeTmp(tmpURL)
            log.error("\(name): hash_mismatch: exported \(expected.sha256) (\(expected.size) bytes), read back \(actual.sha256) (\(actual.size) bytes)")
            throw CopyError.hashMismatch
        }
        log.info("\(name): verified (re-read without cache)")
        return ExportedFile(tmpURL: tmpURL, digest: expected, fullSync: fullSync)
    }

    /// Step 6: rename to the final name. If a file with that name exists: same hash → delete the tmp
    /// (idempotent); different hash → try `_2`, `_3`…
    private func commit(
        _ exported: ExportedFile,
        resource: PhotoResource,
        baseName: String,
        fileExtension: String,
        albumFolder: URL
    ) throws -> FileCopyResult {
        let log = Log.engine
        var collisionIndex: Int?

        while true {
            let fileName = FileNaming.fileName(base: baseName, collisionIndex: collisionIndex, fileExtension: fileExtension)
            let finalURL = albumFolder.appendingPathComponent(fileName, isDirectory: false)
            let resultBase = FileNaming.fileName(base: baseName, collisionIndex: collisionIndex, fileExtension: "")

            func result(_ outcome: FileCopyResult.Outcome) -> FileCopyResult {
                FileCopyResult(
                    kind: resource.kind, originalFilename: resource.originalFilename,
                    baseName: resultBase, fileName: fileName,
                    sha256: exported.digest.sha256, sizeBytes: exported.digest.size,
                    outcome: outcome, collisionIndex: collisionIndex, fullSync: exported.fullSync
                )
            }

            if !fileSystem.exists(finalURL) {
                do {
                    try fileSystem.rename(exported.tmpURL, to: finalURL)
                } catch {
                    removeTmp(exported.tmpURL)
                    log.error("\(fileName): rename failed: \(error)")
                    throw CopyError.from(error)
                }
                fileSystem.syncDirectory(albumFolder)
                if collisionIndex != nil {
                    log.warning("\(fileName): name collision with different content; saved with suffix")
                }
                log.info("\(fileName): renamed into place")
                return result(.copied)
            }

            let existing: FileDigest
            do {
                existing = try fileSystem.digest(of: finalURL)
            } catch {
                removeTmp(exported.tmpURL)
                log.error("\(fileName): exists but cannot be read: \(error)")
                throw CopyError.from(error)
            }
            if existing == exported.digest {
                removeTmp(exported.tmpURL)
                log.info("\(fileName): already exists with the same SHA-256; tmp deleted")
                return result(.alreadyExisted)
            }

            log.warning("\(fileName): exists with different content (sha256 \(existing.sha256)); trying the next suffix")
            let next = (collisionIndex ?? 1) + 1
            guard next <= maxCollisionIndex else {
                removeTmp(exported.tmpURL)
                throw CopyError.tooManyNameCollisions
            }
            collisionIndex = next
        }
    }

    private func removeTmp(_ url: URL) {
        do {
            try fileSystem.remove(url)
        } catch {
            // Reconciliation empties tmp/ later (spec §7.4).
            Log.engine.warning("Could not delete \(url.lastPathComponent): \(error)")
        }
    }
}

/// Receives the chunks from Photos (on its serial queue): writes each one and feeds SHA-256.
private final class ExportSink: @unchecked Sendable {
    private let lock = NSLock()
    private let writer: any ResourceFileWriter
    private let onBytes: @Sendable (Int64) -> Void
    private var hasher = SHA256()
    private var bytes: Int64 = 0
    private var lastReported: Int64 = 0
    private var failure: Error?

    /// Progress is reported at most every 256 KB.
    private static let reportInterval: Int64 = 256 * 1024

    init(writer: any ResourceFileWriter, onBytes: @escaping @Sendable (Int64) -> Void) {
        self.writer = writer
        self.onBytes = onBytes
    }

    var writeError: Error? {
        lock.lock(); defer { lock.unlock() }
        return failure
    }

    var byteCount: Int64 {
        lock.lock(); defer { lock.unlock() }
        return bytes
    }

    func consume(_ chunk: Data) throws {
        lock.lock()
        if let failure {
            lock.unlock()
            throw failure
        }
        do {
            try writer.write(chunk)
        } catch {
            failure = error
            lock.unlock()
            throw error
        }
        hasher.update(data: chunk)
        bytes += Int64(chunk.count)
        let report = bytes - lastReported >= Self.reportInterval
        if report { lastReported = bytes }
        let current = bytes
        lock.unlock()
        if report { onBytes(current) }
    }

    /// The digest of everything received.
    func finish() -> FileDigest {
        lock.lock(); defer { lock.unlock() }
        return FileDigest(sha256: hasher.finalize().hexString, size: bytes)
    }
}
