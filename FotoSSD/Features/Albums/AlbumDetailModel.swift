import Foundation
import Observation

/// What the album's detail screen reads: its folder on the SSD, "X de Y ya en este SSD" (spec §8,
/// decided with the user: only here in M3) and its jobs. Reads never write to the SSD.
@MainActor
@Observable
final class AlbumDetailModel {
    enum FolderState: Equatable {
        case unknown
        case loading
        case planned(AlbumFolderPlan)
        case failed(CopyError)
    }

    enum PresenceState: Equatable {
        case unknown
        case loading
        case loaded(AlbumPresence)
        case failed(CopyError)
    }

    let album: AlbumSummary
    private(set) var folder: FolderState = .unknown
    private(set) var presence: PresenceState = .unknown
    private(set) var status: AlbumJobStatus?
    private(set) var statusError: CopyError?

    init(album: AlbumSummary) {
        self.album = album
    }

    func reload(destination: DestinationController, copy: CopyController, source: any PhotoSource) async {
        switch await copy.status(albumID: album.id) {
        case .success(let status)?:
            self.status = status
            statusError = nil
        case .failure(let error)?:
            statusError = error
        case nil:
            status = nil
            statusError = nil
        }
        await loadFromSSD(destination: destination, source: source)
    }

    private func loadFromSSD(destination: DestinationController, source: any PhotoSource) async {
        guard let root = destination.activeRoot else {
            folder = .unknown
            presence = .unknown
            return
        }
        if case .planned = folder {} else { folder = .loading }
        if case .loaded = presence {} else { presence = .loading }

        let album = self.album
        destination.beginUse()
        let (folderResult, presenceResult) = await Task.detached(priority: .userInitiated) {
            () -> (Result<AlbumFolderPlan, CopyError>, Result<AlbumPresence, CopyError>) in
            let folder: Result<AlbumFolderPlan, CopyError>
            do {
                folder = .success(try AlbumFolderResolver(root: root.url).plan(albumID: album.id, title: album.title))
            } catch {
                Log.destination.error("Album folder plan failed: \(error)")
                folder = .failure(CopyError.from(error))
            }
            let presence: Result<AlbumPresence, CopyError>
            do {
                presence = .success(try AlbumPresenceReader.read(root: root.url, albumID: album.id, source: source))
            } catch {
                Log.engine.error("Presence of album \(album.id) failed: \(error)")
                presence = .failure(CopyError.from(error))
            }
            return (folder, presence)
        }.value
        destination.endUse()

        switch folderResult {
        case .success(let plan): folder = .planned(plan)
        case .failure(let error): folder = .failed(error)
        }
        switch presenceResult {
        case .success(let value): presence = .loaded(value)
        case .failure(let error): presence = .failed(error)
        }
    }
}
