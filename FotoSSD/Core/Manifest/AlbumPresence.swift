import Foundation

/// Spec §8: "X de Y ya en este SSD" for one album.
struct AlbumPresence: Equatable, Sendable {
    let present: Int
    let total: Int
}

/// Computes `AlbumPresence` read-only (never writes to the SSD): the album's photos intersected
/// with the index of its folder's `manifest.csv`. Call off the main actor, with access to `root` held.
enum AlbumPresenceReader {
    static func read(root: URL, albumID: String, source: any PhotoSource) throws -> AlbumPresence {
        let assets = try source.photos(inAlbum: albumID)
        guard let entry = try AlbumsIndexFile.read(root: root).entry(forAlbum: albumID) else {
            return AlbumPresence(present: 0, total: assets.count)
        }
        let folder = root.appendingPathComponent(entry.folderName, isDirectory: true)
        guard DurableIO.exists(folder) else {
            return AlbumPresence(present: 0, total: assets.count)
        }
        let manifest = try ManifestFile.read(albumFolder: folder)
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        let index = ManifestIndex(rows: manifest.rows, existingFiles: names)
        let present = assets.reduce(0) { count, asset in
            count + (index.covers(assetLocalID: asset.localIdentifier, isLivePhoto: asset.isLivePhoto) ? 1 : 0)
        }
        Log.engine.info("Presence: album \(albumID) folder \"\(entry.folderName)\": \(present) of \(assets.count) on the SSD")
        return AlbumPresence(present: present, total: assets.count)
    }
}
