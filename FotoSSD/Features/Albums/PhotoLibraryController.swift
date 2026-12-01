import Foundation
import Observation

/// Photo library permission and the album list (spec §11). PhotoKit work runs off the main actor.
@MainActor
@Observable
final class PhotoLibraryController {
    enum ListState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private(set) var authorization: PhotoAuthorization
    private(set) var albums: [AlbumSummary] = []
    private(set) var listState: ListState = .idle
    private(set) var isRequestingAccess = false

    let source: any PhotoSource
    @ObservationIgnored private var changeToken: AnyObject?
    @ObservationIgnored private var generation = 0

    init(source: any PhotoSource) {
        self.source = source
        self.authorization = source.authorizationStatus()
        Log.photos.info("Photo library authorization at launch: \(authorization.logName)")
    }

    /// Re-reads the permission (launch, return to foreground: it may have changed in Settings).
    func refreshAuthorization() async {
        let status = source.authorizationStatus()
        if status != authorization {
            Log.photos.info("Photo library authorization changed: \(authorization.logName) → \(status.logName)")
            authorization = status
        }
        await loadIfAllowed()
    }

    /// Shows the iOS permission dialog (only possible while `.notDetermined`).
    func requestAccess() async {
        guard !isRequestingAccess else { return }
        isRequestingAccess = true
        Log.photos.info("Requesting photo library access (.readWrite)")
        let status = await source.requestAuthorization()
        isRequestingAccess = false
        Log.photos.info("Photo library access result: \(status.logName)")
        authorization = status
        await loadIfAllowed()
    }

    /// Fetches the albums again. Concurrent calls are fine: only the latest result is kept.
    func reload() async {
        guard authorization.canRead else { return }
        generation += 1
        let current = generation
        if albums.isEmpty {
            listState = .loading
        }
        let source = self.source
        let result = await Task.detached(priority: .userInitiated) { () -> Result<[AlbumSummary], Error> in
            Result { AlbumOrdering.visible(try source.albums()) }
        }.value
        guard current == generation else { return }
        switch result {
        case .success(let albums):
            self.albums = albums
            listState = .loaded
        case .failure(let error):
            Log.photos.error("Album list failed: \(error)")
            if (error as? PhotoSourceError) == .notAuthorized {
                authorization = source.authorizationStatus()
            }
            listState = .failed("No se pudo leer la lista de álbumes.")
        }
    }

    private func loadIfAllowed() async {
        guard authorization.canRead else {
            albums = []
            listState = .idle
            changeToken = nil
            return
        }
        startObservingIfNeeded()
        await reload()
    }

    /// Spec §11: library changes only refresh the album list.
    private func startObservingIfNeeded() {
        guard changeToken == nil else { return }
        // Weak: the observer (kept alive by this controller) holds this closure.
        changeToken = source.observeChanges { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                Log.photos.debug("Photo library changed: reloading albums")
                await self.reload()
            }
        }
    }
}
