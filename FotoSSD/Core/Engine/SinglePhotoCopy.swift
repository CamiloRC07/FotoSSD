import Foundation

/// Result of the M2 test copy.
struct SinglePhotoCopyReport: Equatable, Sendable {
    let albumFolder: AlbumFolder
    let item: ItemCopyResult
}

/// M2 test copy (decided with the user): the newest photo of an album (and its Live Photo video)
/// into the album's folder (spec §5.1, registered in `albums.csv`). No manifest or database yet (M3).
/// Call off the main actor, with security-scoped access to `root` held by the caller.
struct SinglePhotoCopy: Sendable {
    let source: any PhotoSource
    var fileSystem: any CopyFileSystem = DurableCopyFileSystem()
    var destinationService = DestinationService()
    var timeZone: TimeZone = .current

    func run(
        album: AlbumSummary,
        root: URL,
        destinationID: String,
        onProgress: @escaping @Sendable (CopyStage) -> Void = { _ in }
    ) async throws -> SinglePhotoCopyReport {
        let log = Log.engine
        log.info("Test copy: album \(album.id) \"\(album.title)\" → \(root.path)")
        onProgress(.preparing)

        guard source.authorizationStatus().canRead else {
            log.error("Test copy: no photo library permission")
            throw CopyError.photosNotAuthorized
        }

        // The folder must still be the saved destination (same volume.json id).
        do {
            let volume = try destinationService.inspect(root: root, expectedID: destinationID)
            log.info("Test copy: destination OK, \(volume.availableBytes.map { "\($0)" } ?? "?") bytes free")
        } catch {
            throw CopyError.destination(DestinationError.from(error))
        }

        let tmpFolder = DestinationLayout.tmpFolder(in: root)
        do {
            try FileManager.default.createDirectory(at: tmpFolder, withIntermediateDirectories: true)
        } catch {
            log.error("Test copy: cannot create .fotossd/tmp: \(error)")
            throw CopyError.from(error)
        }

        let asset: PhotoAssetInfo
        do {
            guard let newest = try source.newestPhoto(inAlbum: album.id) else {
                log.warning("Test copy: album has no photos")
                throw CopyError.albumHasNoPhotos
            }
            asset = newest
        } catch {
            if !(error is CopyError) {
                log.error("Test copy: cannot fetch the newest photo: \(error)")
            }
            throw CopyError.from(error)
        }

        let folder: AlbumFolder
        do {
            folder = try AlbumFolderResolver(root: root).prepare(albumID: album.id, title: album.title, timeZone: timeZone)
        } catch {
            log.error("Test copy: album folder failed: \(error)")
            throw CopyError.from(error)
        }

        let pipeline = ItemPipeline(source: source, fileSystem: fileSystem, timeZone: timeZone)
        let item = try await pipeline.copy(asset: asset, albumFolder: folder.url, tmpFolder: tmpFolder, onProgress: onProgress)
        for file in item.files {
            log.info("Test copy: \(folder.name)/\(file.fileName) \(file.outcome == .copied ? "copied" : "already existed") (\(file.sizeBytes) bytes)")
        }
        return SinglePhotoCopyReport(albumFolder: folder, item: item)
    }
}
