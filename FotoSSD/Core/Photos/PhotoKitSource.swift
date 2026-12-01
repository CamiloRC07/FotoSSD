import Foundation
import Photos

/// `PhotoSource` backed by PhotoKit (spec §11). Read-only: never writes to the photo library.
///
/// APIs checked against Apple's documentation (M2):
/// - `PHPhotoLibrary.requestAuthorization(for:)` / `authorizationStatus(for:)`: iOS 14+; `.limited`: iOS 14+.
/// - `PHAssetResourceManager.requestData(for:options:dataReceivedHandler:completionHandler:)`: "Photos calls
///   your handler and completionHandler blocks on an arbitrary serial queue"; the data is "the concatenation
///   of the data parameters from all calls to your handler block". Cancel with `cancelDataRequest(_:)`.
/// - `PHAssetResourceRequestOptions.isNetworkAccessAllowed = false`: a resource that is not on the device
///   fails with `PHPhotosError.networkAccessRequired` (iOS 14+).
/// - `PHAssetResource.originalFilename`: deprecated in iOS 27 in favor of `filename`, which only exists
///   from iOS 27. With iOS 18 as the minimum, `originalFilename` is the right call.
/// - `PHFetchOptions.includeHiddenAssets` defaults to false: hidden photos are excluded from every fetch.
/// - `PHAsset.fetchAssets(in:options:)` (iOS 8+, checked for M3): returns "all assets in the specified
///   collection" unless a `PHFetchOptions` predicate filters them; sorted here by `creationDate` ascending.
final class PhotoKitSource: PhotoSource {
    /// Albums never listed (decided with the user): "Hidden", and iCloud shared albums / photo stream,
    /// whose originals are not on the device.
    static let excludedSubtypes: [PHAssetCollectionSubtype] = [
        .smartAlbumAllHidden, .albumCloudShared, .albumMyPhotoStream,
    ]

    init() {}

    // MARK: - Authorization

    func authorizationStatus() -> PhotoAuthorization {
        Self.mapStatus(PHPhotoLibrary.authorizationStatus(for: .readWrite))
    }

    func requestAuthorization() async -> PhotoAuthorization {
        // `.readWrite` is required to read: `.addOnly` cannot (spec §11). The app never writes.
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return Self.mapStatus(status)
    }

    static func mapStatus(_ status: PHAuthorizationStatus) -> PhotoAuthorization {
        switch status {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return .authorized
        case .limited: return .limited
        @unknown default: return .denied
        }
    }

    // MARK: - Albums

    func albums() throws -> [AlbumSummary] {
        guard authorizationStatus().canRead else { throw PhotoSourceError.notAuthorized }
        let photosOnly = Self.photosOnlyOptions()
        var result: [AlbumSummary] = []
        var skipped = 0

        for type in [PHAssetCollectionType.smartAlbum, .album] {
            let collections = PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil)
            collections.enumerateObjects { collection, _, _ in
                let subtype = collection.assetCollectionSubtype
                if Self.excludedSubtypes.contains(subtype) {
                    skipped += 1
                    return
                }
                let count = PHAsset.fetchAssets(in: collection, options: photosOnly).count
                let kind: AlbumKind
                if subtype == .smartAlbumUserLibrary {
                    kind = .allPhotos
                } else {
                    kind = type == .smartAlbum ? .smart : .user
                }
                let title = collection.localizedTitle ?? ""
                result.append(AlbumSummary(id: collection.localIdentifier, title: title, kind: kind, photoCount: count))
            }
        }
        Log.photos.info("Albums fetched: \(result.count) (\(result.filter { $0.photoCount > 0 }.count) with photos), \(skipped) excluded (hidden/shared)")
        return result
    }

    func photos(inAlbum albumID: String) throws -> [PhotoAssetInfo] {
        guard authorizationStatus().canRead else { throw PhotoSourceError.notAuthorized }
        guard let collection = PHAssetCollection.fetchAssetCollections(
            withLocalIdentifiers: [albumID], options: nil
        ).firstObject else {
            throw PhotoSourceError.albumNotFound
        }
        let options = Self.photosOnlyOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        let fetched = PHAsset.fetchAssets(in: collection, options: options)
        var result: [PhotoAssetInfo] = []
        result.reserveCapacity(fetched.count)
        fetched.enumerateObjects { asset, _, _ in
            result.append(Self.info(asset))
        }
        return result
    }

    func asset(withLocalIdentifier localIdentifier: String) throws -> PhotoAssetInfo? {
        guard authorizationStatus().canRead else { throw PhotoSourceError.notAuthorized }
        return PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject.map(Self.info)
    }

    // MARK: - Resources

    func resources(for asset: PhotoAssetInfo) throws -> [PhotoResource] {
        let phAsset = try Self.fetchAsset(asset.localIdentifier)
        return PHAssetResource.assetResources(for: phAsset).map { resource in
            PhotoResource(
                assetLocalIdentifier: asset.localIdentifier,
                kind: Self.kind(of: resource.type),
                originalFilename: resource.originalFilename,
                uniformTypeIdentifier: resource.uniformTypeIdentifier
            )
        }
    }

    func streamData(of resource: PhotoResource, onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        let phAsset = try Self.fetchAsset(resource.assetLocalIdentifier)
        guard let phResource = PHAssetResource.assetResources(for: phAsset).first(where: {
            Self.kind(of: $0.type) == resource.kind && $0.originalFilename == resource.originalFilename
        }) else {
            throw PhotoSourceError.resourceNotFound
        }

        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false  // spec §2: never download from iCloud
        let manager = PHAssetResourceManager.default()
        let request = DataRequestState()

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let requestID = manager.requestData(
                    for: phResource,
                    options: options,
                    dataReceivedHandler: { chunk in
                        guard !request.hasFailed else { return }
                        do {
                            try onChunk(chunk)
                        } catch {
                            if let id = request.fail(with: error) {
                                manager.cancelDataRequest(id)
                            }
                        }
                    },
                    completionHandler: { error in
                        if let consumerError = request.consumerError {
                            continuation.resume(throwing: consumerError)
                        } else if let error {
                            continuation.resume(throwing: Self.mapError(error))
                        } else {
                            continuation.resume()
                        }
                    }
                )
                if request.setRequestID(requestID) {
                    manager.cancelDataRequest(requestID)
                }
            }
        } onCancel: {
            if let id = request.fail(with: CancellationError()) {
                PHAssetResourceManager.default().cancelDataRequest(id)
            }
        }
    }

    // MARK: - Changes

    func observeChanges(_ onChange: @escaping @Sendable () -> Void) -> AnyObject? {
        let observer = LibraryObserver(onChange: onChange)
        PHPhotoLibrary.shared().register(observer)
        return observer
    }

    // MARK: - Helpers

    private static func photosOnlyOptions() -> PHFetchOptions {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "mediaType == %d", PHAssetMediaType.image.rawValue)
        return options
    }

    private static func fetchAsset(_ localIdentifier: String) throws -> PHAsset {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil).firstObject else {
            throw PhotoSourceError.assetNotFound
        }
        return asset
    }

    private static func info(_ asset: PHAsset) -> PhotoAssetInfo {
        PhotoAssetInfo(
            localIdentifier: asset.localIdentifier,
            creationDate: asset.creationDate,
            isLivePhoto: asset.mediaSubtypes.contains(.photoLive)
        )
    }

    static func kind(of type: PHAssetResourceType) -> PhotoResourceKind {
        switch type {
        case .photo: return .photo
        case .pairedVideo: return .pairedVideo
        case .alternatePhoto: return .alternatePhoto
        default: return .other(type.rawValue)
        }
    }

    static func mapError(_ error: Error) -> PhotoSourceError {
        let nsError = error as NSError
        if nsError.domain == PHPhotosErrorDomain,
           nsError.code == PHPhotosError.Code.networkAccessRequired.rawValue
            || nsError.code == PHPhotosError.Code.networkError.rawValue {
            return .notLocal
        }
        return .readFailed(domain: nsError.domain, code: nsError.code)
    }
}

/// Shared between the request's handlers (Photos' serial queue) and task cancellation.
private final class DataRequestState: @unchecked Sendable {
    private let lock = NSLock()
    private var requestID: PHAssetResourceDataRequestID?
    private var failure: Error?
    private var cancelPending = false

    var hasFailed: Bool {
        lock.lock(); defer { lock.unlock() }
        return failure != nil
    }

    /// The error that stopped the request from our side (write failure, cancellation).
    var consumerError: Error? {
        lock.lock(); defer { lock.unlock() }
        return failure
    }

    /// Records the first failure. Returns the request id to cancel, if already known.
    func fail(with error: Error) -> PHAssetResourceDataRequestID? {
        lock.lock(); defer { lock.unlock() }
        guard failure == nil else { return nil }
        failure = error
        if let requestID { return requestID }
        cancelPending = true
        return nil
    }

    /// Stores the id. Returns true if a failure happened before it was known (cancel it now).
    func setRequestID(_ id: PHAssetResourceDataRequestID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        requestID = id
        return cancelPending
    }
}

/// Forwards `PHPhotoLibraryChangeObserver` callbacks (spec §11: only to refresh the album list).
private final class LibraryObserver: NSObject, PHPhotoLibraryChangeObserver, @unchecked Sendable {
    private let onChange: @Sendable () -> Void

    init(onChange: @escaping @Sendable () -> Void) {
        self.onChange = onChange
    }

    func photoLibraryDidChange(_ changeInstance: PHChange) {
        onChange()
    }

    deinit {
        PHPhotoLibrary.shared().unregisterChangeObserver(self)
    }
}
