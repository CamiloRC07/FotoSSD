import Foundation
import Observation

/// State of one album's detail screen: its folder on the SSD and the M2 test copy.
@MainActor
@Observable
final class AlbumCopyController {
    enum FolderState: Equatable {
        case unknown
        case loading
        case planned(AlbumFolderPlan)
        case failed(CopyError)
    }

    enum CopyState: Equatable {
        case idle
        case running(CopyStage)
        case finished(SinglePhotoCopyReport)
        case failed(CopyError)
    }

    let album: AlbumSummary
    private(set) var folder: FolderState = .unknown
    private(set) var copy: CopyState = .idle

    init(album: AlbumSummary) {
        self.album = album
    }

    var isRunning: Bool {
        if case .running = copy { return true }
        return false
    }

    /// Reads (without writing) which folder the album uses or would use.
    func loadFolder(destination: DestinationController) async {
        guard let root = destination.activeRoot else {
            folder = .unknown
            return
        }
        switch folder {
        case .planned: break  // keep showing it while re-reading
        case .unknown, .loading, .failed: folder = .loading
        }
        let album = self.album
        destination.beginUse()
        let result = await Task.detached(priority: .userInitiated) { () -> Result<AlbumFolderPlan, CopyError> in
            do {
                return .success(try AlbumFolderResolver(root: root.url).plan(albumID: album.id, title: album.title))
            } catch {
                Log.destination.error("Album folder plan failed: \(error)")
                return .failure(CopyError.from(error))
            }
        }.value
        destination.endUse()
        switch result {
        case .success(let plan): folder = .planned(plan)
        case .failure(let error): folder = .failed(error)
        }
    }

    /// Copies the album's newest photo (and its Live Photo video) to its folder.
    func runTestCopy(destination: DestinationController, source: any PhotoSource) async {
        guard !isRunning else { return }
        Log.ui.info("Test copy requested for album \(album.id)")
        guard let root = destination.activeRoot else {
            copy = .failed(.noDestination)
            return
        }
        copy = .running(.preparing)
        destination.beginUse()
        let album = self.album
        let runner = SinglePhotoCopy(source: source)
        let result = await Task.detached(priority: .userInitiated) { () -> Result<SinglePhotoCopyReport, CopyError> in
            do {
                let report = try await runner.run(album: album, root: root.url, destinationID: root.id) { stage in
                    Task { @MainActor in self.update(stage) }
                }
                return .success(report)
            } catch {
                let copyError = CopyError.from(error)
                Log.engine.error("Test copy failed: \(copyError)")
                return .failure(copyError)
            }
        }.value
        destination.endUse()

        switch result {
        case .success(let report):
            copy = .finished(report)
        case .failure(let error):
            copy = .failed(error)
            if case .destination(let destinationError) = error, destinationError.recovery == .recheck {
                // Show the disconnected state on the destination card too.
                await destination.recheck()
            }
        }
        await loadFolder(destination: destination)
    }

    private func update(_ stage: CopyStage) {
        guard isRunning else { return }
        copy = .running(stage)
    }
}
