import CryptoKit
import Foundation
@testable import FotoSSD

/// In-memory `PhotoSource` for tests.
final class FakePhotoSource: PhotoSource, @unchecked Sendable {
    struct Asset {
        var info: PhotoAssetInfo
        var resources: [(PhotoResource, Data)]
    }

    let authorization: PhotoAuthorization
    let assets: [String: Asset]
    let albumAssets: [String: [String]]
    let albumList: [AlbumSummary]
    let chunkSize: Int
    /// Throw this error after delivering this many chunks of any resource.
    let failAfterChunks: (count: Int, error: Error)?

    init(
        authorization: PhotoAuthorization = .authorized,
        assets: [Asset] = [],
        albums: [AlbumSummary] = [],
        albumAssets: [String: [String]] = [:],
        chunkSize: Int = 1_000,
        failAfterChunks: (count: Int, error: Error)? = nil
    ) {
        self.authorization = authorization
        self.assets = Dictionary(uniqueKeysWithValues: assets.map { ($0.info.localIdentifier, $0) })
        self.albumList = albums
        self.albumAssets = albumAssets
        self.chunkSize = chunkSize
        self.failAfterChunks = failAfterChunks
    }

    func authorizationStatus() -> PhotoAuthorization { authorization }
    func requestAuthorization() async -> PhotoAuthorization { authorization }
    func albums() throws -> [AlbumSummary] { albumList }

    func newestPhoto(inAlbum albumID: String) throws -> PhotoAssetInfo? {
        guard let ids = albumAssets[albumID] else { throw PhotoSourceError.albumNotFound }
        return ids.compactMap { assets[$0]?.info }
            .max { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
    }

    func resources(for asset: PhotoAssetInfo) throws -> [PhotoResource] {
        guard let stored = assets[asset.localIdentifier] else { throw PhotoSourceError.assetNotFound }
        return stored.resources.map { $0.0 }
    }

    func streamData(of resource: PhotoResource, onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        guard let stored = assets[resource.assetLocalIdentifier],
              let data = stored.resources.first(where: { $0.0 == resource })?.1 else {
            throw PhotoSourceError.resourceNotFound
        }
        var offset = 0
        var chunks = 0
        while offset < data.count {
            if let failAfterChunks, chunks == failAfterChunks.count {
                throw failAfterChunks.error
            }
            let end = min(offset + chunkSize, data.count)
            try onChunk(data.subdata(in: offset..<end))
            offset = end
            chunks += 1
        }
    }

    func observeChanges(_ onChange: @escaping @Sendable () -> Void) -> AnyObject? { nil }
}

enum TestData {
    /// 2024-03-15 14:22:33 UTC.
    static let creationDate = Date(timeIntervalSince1970: 1_710_512_553)

    /// Deterministic pseudo-random bytes.
    static func bytes(_ count: Int, seed: UInt8) -> Data {
        var state = UInt32(seed) &+ 1
        return Data((0..<count).map { _ in
            state = state &* 1_664_525 &+ 1_013_904_223
            return UInt8(truncatingIfNeeded: state >> 24)
        })
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).hexString
    }

    /// First 12 hex characters of the SHA-256 (the `<hash12>` of spec §5.2).
    static func hash12(_ data: Data) -> String {
        String(sha256(data).prefix(12))
    }

    static func resource(_ assetID: String, _ kind: PhotoResourceKind, _ filename: String, uti: String = "public.heic") -> PhotoResource {
        PhotoResource(assetLocalIdentifier: assetID, kind: kind, originalFilename: filename, uniformTypeIdentifier: uti)
    }

    /// A Live Photo: `IMG_0001.HEIC` + `IMG_0001.MOV`.
    static func livePhoto(id: String = "ASSET-1/L0/001", date: Date? = creationDate) -> FakePhotoSource.Asset {
        FakePhotoSource.Asset(
            info: PhotoAssetInfo(localIdentifier: id, creationDate: date, isLivePhoto: true),
            resources: [
                (resource(id, .photo, "IMG_0001.HEIC"), bytes(10_500, seed: 1)),
                (resource(id, .pairedVideo, "IMG_0001.MOV", uti: "com.apple.quicktime-movie"), bytes(7_300, seed: 2)),
            ]
        )
    }

    static func stillPhoto(id: String = "ASSET-2/L0/001", filename: String = "IMG_0002.JPG", date: Date? = creationDate) -> FakePhotoSource.Asset {
        FakePhotoSource.Asset(
            info: PhotoAssetInfo(localIdentifier: id, creationDate: date, isLivePhoto: false),
            resources: [(resource(id, .photo, filename, uti: "public.jpeg"), bytes(4_321, seed: 3))]
        )
    }
}

/// Writes a corrupted copy of what it receives (one flipped byte), like a faulty disk or cable.
struct CorruptingFileSystem: CopyFileSystem {
    let base = DurableCopyFileSystem()

    func makeWriter(at url: URL) throws -> any ResourceFileWriter {
        CorruptingWriter(inner: try base.makeWriter(at: url))
    }

    func digest(of url: URL) throws -> FileDigest { try base.digest(of: url) }
    func exists(_ url: URL) -> Bool { base.exists(url) }
    func rename(_ source: URL, to destination: URL) throws { try base.rename(source, to: destination) }
    func remove(_ url: URL) throws { try base.remove(url) }
    func syncDirectory(_ url: URL) { base.syncDirectory(url) }
}

private final class CorruptingWriter: ResourceFileWriter {
    let inner: any ResourceFileWriter
    private var corrupted = false

    init(inner: any ResourceFileWriter) {
        self.inner = inner
    }

    func write(_ data: Data) throws {
        var chunk = data
        if !corrupted, !chunk.isEmpty {
            chunk[chunk.startIndex] ^= 0xFF
            corrupted = true
        }
        try inner.write(chunk)
    }

    func finish() throws -> Bool { try inner.finish() }
    func abort() { inner.abort() }
}

/// Fails every write with ENOSPC, like a full disk.
struct FullDiskFileSystem: CopyFileSystem {
    let base = DurableCopyFileSystem()

    func makeWriter(at url: URL) throws -> any ResourceFileWriter {
        FullDiskWriter(inner: try base.makeWriter(at: url), url: url)
    }

    func digest(of url: URL) throws -> FileDigest { try base.digest(of: url) }
    func exists(_ url: URL) -> Bool { base.exists(url) }
    func rename(_ source: URL, to destination: URL) throws { try base.rename(source, to: destination) }
    func remove(_ url: URL) throws { try base.remove(url) }
    func syncDirectory(_ url: URL) { base.syncDirectory(url) }
}

private final class FullDiskWriter: ResourceFileWriter {
    let inner: any ResourceFileWriter
    let url: URL

    init(inner: any ResourceFileWriter, url: URL) {
        self.inner = inner
        self.url = url
    }

    func write(_ data: Data) throws {
        throw FileIOError(operation: "write", path: url.path, code: ENOSPC)
    }

    func finish() throws -> Bool { try inner.finish() }
    func abort() { inner.abort() }
}
