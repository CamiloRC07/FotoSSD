import Foundation

/// Photo library permission, independent of PhotoKit (spec §11).
enum PhotoAuthorization: Equatable, Sendable {
    case notDetermined
    /// Blocked by Screen Time or a management profile; the user may not be able to change it.
    case restricted
    case denied
    /// Only the photos the user selected are visible.
    case limited
    case authorized

    var canRead: Bool {
        self == .limited || self == .authorized
    }

    var logName: String {
        switch self {
        case .notDetermined: return "notDetermined"
        case .restricted: return "restricted"
        case .denied: return "denied"
        case .limited: return "limited"
        case .authorized: return "authorized"
        }
    }
}

enum AlbumKind: Equatable, Hashable, Sendable {
    /// "Recientes": the whole library (smart album `smartAlbumUserLibrary`).
    case allPhotos
    case smart
    case user
}

/// An album as shown in the list.
struct AlbumSummary: Identifiable, Equatable, Hashable, Sendable {
    /// `PHAssetCollection.localIdentifier`.
    let id: String
    let title: String
    let kind: AlbumKind
    /// Number of photos (`mediaType == .image`), hidden photos excluded.
    let photoCount: Int
}

/// Album list rules (decided with the user for M2): no empty albums; "Recientes" first, then
/// the other smart albums, then the user's albums, each group by title.
enum AlbumOrdering {
    static func visible(_ albums: [AlbumSummary]) -> [AlbumSummary] {
        albums
            .filter { $0.photoCount > 0 }
            .sorted { lhs, rhs in
                let left = rank(lhs.kind)
                let right = rank(rhs.kind)
                if left != right { return left < right }
                let order = lhs.title.localizedStandardCompare(rhs.title)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.id < rhs.id
            }
    }

    private static func rank(_ kind: AlbumKind) -> Int {
        switch kind {
        case .allPhotos: return 0
        case .smart: return 1
        case .user: return 2
        }
    }
}

/// A `PHAsset`, reduced to what the copy needs.
struct PhotoAssetInfo: Equatable, Sendable {
    let localIdentifier: String
    let creationDate: Date?
    /// `mediaSubtypes.contains(.photoLive)`.
    let isLivePhoto: Bool
}

enum PhotoResourceKind: Equatable, Hashable, Sendable {
    /// `.photo`: the original photo data.
    case photo
    /// `.pairedVideo`: the original video of a Live Photo.
    case pairedVideo
    /// `.alternatePhoto`: e.g. the RAW of a RAW+JPEG pair (ignored with a warning, decided with the user).
    case alternatePhoto
    /// Any other `PHAssetResourceType` (raw value), e.g. edited versions.
    case other(Int)

    var logName: String {
        switch self {
        case .photo: return "photo"
        case .pairedVideo: return "pairedVideo"
        case .alternatePhoto: return "alternatePhoto"
        case .other(let raw): return "type\(raw)"
        }
    }
}

/// A `PHAssetResource`, reduced to what the copy needs. `PhotoSource` finds it again by
/// asset, kind and original file name when streaming.
struct PhotoResource: Equatable, Sendable {
    let assetLocalIdentifier: String
    let kind: PhotoResourceKind
    let originalFilename: String
    let uniformTypeIdentifier: String
}

/// Errors from the photo library, before they are turned into user-facing `CopyError`s.
enum PhotoSourceError: Error, Equatable, Sendable {
    case notAuthorized
    case albumNotFound
    case assetNotFound
    case resourceNotFound
    /// The original is not on the device (`PHPhotosError.networkAccessRequired` / `.networkError`).
    case notLocal
    case readFailed(domain: String, code: Int)
}

/// Read-only access to the photo library (spec §15.1). `PhotoKitSource` on the device; a fake in tests.
/// Synchronous methods may block: call them off the main actor.
protocol PhotoSource: Sendable {
    func authorizationStatus() -> PhotoAuthorization
    func requestAuthorization() async -> PhotoAuthorization

    /// Every album to show (unsorted, may include empty ones: see `AlbumOrdering.visible`).
    func albums() throws -> [AlbumSummary]
    /// The album's photos (`mediaType == .image`), oldest first by `creationDate` (spec §6, §11).
    func photos(inAlbum albumID: String) throws -> [PhotoAssetInfo]
    /// The asset as it is now, or nil if it is no longer in the library (or no longer visible).
    func asset(withLocalIdentifier localIdentifier: String) throws -> PhotoAssetInfo?
    /// `PHAssetResource.assetResources(for:)` of the asset.
    func resources(for asset: PhotoAssetInfo) throws -> [PhotoResource]
    /// Streams the resource's bytes in order, chunk by chunk, without network access.
    /// `onChunk` is called serially; if it throws, the request is cancelled and that error is rethrown.
    func streamData(of resource: PhotoResource, onChunk: @escaping @Sendable (Data) throws -> Void) async throws

    /// Calls `onChange` (on any queue) when the library changes. Returns a token to keep alive.
    func observeChanges(_ onChange: @escaping @Sendable () -> Void) -> AnyObject?
}
