import Foundation
import Observation

/// What the UI knows about a reachable destination.
struct DestinationSnapshot: Equatable, Sendable {
    let id: String
    let volume: VolumeInfo
    /// Write test result; only present when the folder was chosen during this session.
    let probe: WriteProbeResult?
    let checkedAt: Date
}

enum DestinationStatus: Equatable {
    case loading
    case notConfigured
    case checking(displayName: String?)
    case connected(DestinationSnapshot)
    case unavailable(displayName: String, issue: DestinationError)
}

/// Owns the active destination: choosing a folder, bookmark resolution and security-scoped access
/// (spec §10). File and database work runs off the main actor; operations run one at a time.
@MainActor
@Observable
final class DestinationController {
    private(set) var status: DestinationStatus = .loading
    /// Error from choosing a folder (or reading the database), shown as an alert.
    var presentedIssue: DestinationError?
    var isPickerPresented = false
    /// True when the database file could not be opened at launch (an in-memory one is used).
    let databaseUnavailable: Bool

    private let repository: DestinationRepository
    private let service: DestinationService
    /// URL currently holding security-scoped access.
    @ObservationIgnored private var accessedURL: URL?
    @ObservationIgnored private var lastOperation: Task<Void, Never>?
    @ObservationIgnored private var recheckQueued = false
    /// Operations (a copy) currently using the destination: access is kept and rechecks wait.
    private var useCount = 0
    /// Id of the saved active destination, known even while its SSD is disconnected
    /// (jobs belong to a destination).
    private(set) var activeDestinationID: String?

    /// True while a copy uses the destination: changing the folder is not allowed then.
    var isInUse: Bool { useCount > 0 }

    /// The connected destination's folder (holding security-scoped access) and its id.
    var activeRoot: (url: URL, id: String)? {
        guard case .connected(let snapshot) = status, let accessedURL else { return nil }
        return (accessedURL, snapshot.id)
    }

    /// Marks the destination as in use (a copy is running) until `endUse()`.
    func beginUse() {
        useCount += 1
    }

    func endUse() {
        useCount = max(0, useCount - 1)
    }

    init(repository: DestinationRepository, service: DestinationService = DestinationService(), databaseUnavailable: Bool = false) {
        self.repository = repository
        self.service = service
        self.databaseUnavailable = databaseUnavailable
    }

    var isBusy: Bool {
        switch status {
        case .loading, .checking: return true
        case .notConfigured, .connected, .unavailable: return false
        }
    }

    /// Re-resolves the saved bookmark and checks the folder (launch, foreground, "Comprobar de nuevo").
    /// Coalesced: at most one recheck waits in line.
    func recheck() async {
        guard !recheckQueued else { return }
        recheckQueued = true
        await serialized {
            self.recheckQueued = false
            await self.performRecheck()
        }
    }

    /// Handles a folder returned by the document picker.
    func choose(_ url: URL) async {
        guard useCount == 0 else {
            Log.destination.warning("Folder picked during a copy: ignored (stop the copy first)")
            return
        }
        await serialized {
            await self.performChoose(url)
        }
    }

    /// Spec §10: stop security-scoped access when going to the background without an active job.
    func suspendAccess() {
        guard useCount == 0 else {
            Log.destination.info("App in background during a copy: security-scoped access kept")
            return
        }
        if accessedURL != nil {
            Log.destination.info("App in background: security-scoped access released")
        }
        releaseAccess()
    }

    // MARK: - Operations

    private func serialized(_ operation: @escaping @MainActor () async -> Void) async {
        let previous = lastOperation
        let task = Task { @MainActor in
            await previous?.value
            await operation()
        }
        lastOperation = task
        await task.value
    }

    private func performChoose(_ url: URL) async {
        Log.destination.info("Folder picked: \(url.path)")
        let previousStatus = status
        status = .checking(displayName: url.lastPathComponent)

        guard url.startAccessingSecurityScopedResource() else {
            Log.destination.error("startAccessingSecurityScopedResource returned false for the picked folder")
            status = previousStatus
            presentedIssue = .accessDenied
            return
        }

        let repository = self.repository
        let service = self.service
        let outcome = await Task.detached(priority: .userInitiated) {
            DestinationController.prepareAndSave(url: url, repository: repository, service: service)
        }.value

        switch outcome {
        case .success(let (prepared, record)):
            releaseAccess()
            accessedURL = url
            activeDestinationID = record.id
            status = .connected(DestinationSnapshot(
                id: record.id, volume: prepared.volume, probe: prepared.probe, checkedAt: Date()
            ))
            Log.destination.info("Active destination: id=\(record.id) name=\(record.displayName)")
        case .failure(let issue):
            url.stopAccessingSecurityScopedResource()
            status = previousStatus
            presentedIssue = issue
            Log.destination.error("Folder rejected: \(issue)")
        }
    }

    private func performRecheck() async {
        // Re-resolving releases the folder's access, which a running copy needs; the copy itself
        // reports a missing SSD.
        guard useCount == 0 else {
            Log.destination.info("Recheck skipped: a copy is using the destination")
            return
        }
        let repository = self.repository
        let service = self.service

        let fetched = await Task.detached(priority: .userInitiated) { () -> Result<DestinationRecord?, DestinationError> in
            do {
                return .success(try repository.active())
            } catch {
                Log.db.error("Could not read the active destination: \(error)")
                return .failure(.database)
            }
        }.value

        let record: DestinationRecord
        switch fetched {
        case .failure(let issue):
            releaseAccess()
            activeDestinationID = nil
            status = .notConfigured
            presentedIssue = issue
            return
        case .success(nil):
            releaseAccess()
            activeDestinationID = nil
            status = .notConfigured
            return
        case .success(let found?):
            record = found
            activeDestinationID = found.id
        }

        // Keep showing the volume while re-checking it; otherwise show progress.
        let previousProbe: WriteProbeResult?
        if case .connected(let snapshot) = status, snapshot.id == record.id {
            previousProbe = snapshot.probe
        } else {
            previousProbe = nil
            status = .checking(displayName: record.displayName)
        }

        releaseAccess()
        let outcome = await Task.detached(priority: .userInitiated) {
            DestinationController.resolveAndInspect(record: record, repository: repository, service: service)
        }.value

        switch outcome {
        case .success(let (url, volume)):
            accessedURL = url
            status = .connected(DestinationSnapshot(
                id: record.id, volume: volume, probe: previousProbe, checkedAt: Date()
            ))
        case .failure(let issue):
            status = .unavailable(displayName: record.displayName, issue: issue)
            Log.destination.warning("Destination \(record.id) unavailable: \(issue)")
        }
    }

    private func releaseAccess() {
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil
    }

    // MARK: - Background work (off the main actor)

    /// Prepares the picked folder (access already started) and saves it as the active destination.
    nonisolated private static func prepareAndSave(
        url: URL, repository: DestinationRepository, service: DestinationService
    ) -> Result<(PreparedDestination, DestinationRecord), DestinationError> {
        do {
            let prepared = try service.prepare(root: url)

            let bookmark: Data
            do {
                bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            } catch {
                Log.destination.error("bookmarkData failed: \(error)")
                return .failure(.bookmarkCreateFailed)
            }

            do {
                let record = try repository.activate(
                    id: prepared.marker.id, displayName: prepared.volume.name, bookmark: bookmark
                )
                Log.db.info("Destination saved: id=\(record.id) bookmark=\(bookmark.count) bytes")
                return .success((prepared, record))
            } catch {
                Log.db.error("Could not save the destination: \(error)")
                return .failure(.database)
            }
        } catch {
            return .failure(DestinationError.from(error))
        }
    }

    /// Resolves the saved bookmark (regenerating it if stale), starts access and inspects the folder.
    /// On success the returned URL holds security-scoped access; on failure access is released.
    nonisolated private static func resolveAndInspect(
        record: DestinationRecord, repository: DestinationRepository, service: DestinationService
    ) -> Result<(URL, VolumeInfo), DestinationError> {
        let log = Log.destination
        var isStale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: record.bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
        } catch {
            log.warning("Bookmark could not be resolved (SSD disconnected?): \(error)")
            return .failure(.notReachable)
        }

        guard url.startAccessingSecurityScopedResource() else {
            log.warning("startAccessingSecurityScopedResource returned false for the saved folder")
            return .failure(.notReachable)
        }

        do {
            let volume = try service.inspect(root: url, expectedID: record.id)
            if isStale {
                do {
                    let fresh = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
                    try repository.updateBookmark(id: record.id, bookmark: fresh)
                    log.info("Stale bookmark regenerated (\(fresh.count) bytes)")
                } catch {
                    log.warning("Stale bookmark could not be regenerated: \(error)")
                }
            }
            do {
                try repository.markSeen(id: record.id, displayName: volume.name)
            } catch {
                Log.db.warning("Could not update last_seen_at: \(error)")
            }
            log.info("Destination \(record.id) reachable at \(url.path)")
            return .success((url, volume))
        } catch {
            url.stopAccessingSecurityScopedResource()
            return .failure(DestinationError.from(error))
        }
    }
}
