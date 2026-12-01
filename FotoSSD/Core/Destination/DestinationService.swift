import Foundation

/// Everything learned about a folder when it is chosen.
struct PreparedDestination: Equatable, Sendable {
    let marker: VolumeMarker
    let markerOutcome: VolumeMarkerStore.Outcome
    let probe: WriteProbeResult
    let volume: VolumeInfo
    let locality: VolumeLocality
}

/// Destination checks that touch the file system. Synchronous: call it off the main actor,
/// with security-scoped access to `root` already granted.
struct DestinationService: Sendable {
    /// Injectable for tests (the simulator's temporary folder is on the app's own volume).
    var localityCheck: @Sendable (URL) -> VolumeLocality = { VolumeLocality.detect(folder: $0) }

    /// Spec §10, on choosing a folder: must be an external disk, write test in `.fotossd/tmp/`,
    /// then create or reuse `.fotossd/volume.json`, then read the volume info.
    func prepare(root: URL) throws -> PreparedDestination {
        let log = Log.destination
        log.info("Preparing folder: \(root.path)")

        try requireDirectory(root)

        let locality = localityCheck(root)
        switch locality {
        case .external:
            log.info("Folder is on an external volume")
        case .internalStorage:
            log.warning("Rejected: folder is on the app's own (internal) volume")
            throw DestinationError.notExternal
        case .undetermined(let reason):
            log.warning("Could not tell if the folder is external (\(reason)); accepting it")
        }

        let tmpFolder = DestinationLayout.tmpFolder(in: root)
        do {
            try FileManager.default.createDirectory(at: tmpFolder, withIntermediateDirectories: true)
        } catch {
            log.error("Could not create \(DestinationLayout.internalFolderName)/\(DestinationLayout.tmpFolderName): \(error)")
            throw DestinationError.from(error)
        }

        let probe: WriteProbeResult
        do {
            probe = try WriteProbe.run(in: tmpFolder)
            log.info("Write test OK (\(probe.bytes) bytes, F_FULLFSYNC \(probe.fullSyncSupported ? "supported" : "NOT supported, used fsync"))")
        } catch {
            log.error("Write test failed: \(error)")
            throw DestinationError.from(error)
        }

        let loaded: (VolumeMarker, VolumeMarkerStore.Outcome)
        do {
            loaded = try VolumeMarkerStore.loadOrCreate(root: root)
        } catch {
            log.error("volume.json failed: \(error)")
            throw DestinationError.from(error)
        }
        let (marker, outcome) = loaded
        log.info("volume.json \(outcome == .created ? "created" : "reused"): id=\(marker.id) createdAt=\(marker.createdAt)")

        let volume = try readVolumeInfo(root)
        return PreparedDestination(
            marker: marker, markerOutcome: outcome, probe: probe, volume: volume, locality: locality
        )
    }

    /// Read-only check of a saved destination (launch, return to foreground, "Comprobar de nuevo").
    /// The folder must exist and its `volume.json` must carry `expectedID`; nothing is written.
    func inspect(root: URL, expectedID: String) throws -> VolumeInfo {
        let log = Log.destination
        try requireDirectory(root)

        let marker: VolumeMarker?
        do {
            marker = try VolumeMarkerStore.read(root: root)
        } catch {
            log.error("volume.json unreadable at \(root.path): \(error)")
            throw DestinationError.from(error)
        }
        guard let marker else {
            log.warning("volume.json missing at \(root.path) (expected id \(expectedID))")
            throw DestinationError.markerMismatch
        }
        guard marker.id == expectedID else {
            log.warning("volume.json id \(marker.id) differs from saved id \(expectedID)")
            throw DestinationError.markerMismatch
        }
        return try readVolumeInfo(root)
    }

    // MARK: - Helpers

    private func requireDirectory(_ root: URL) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            Log.destination.warning("Folder not reachable: \(root.path)")
            throw DestinationError.notReachable
        }
    }

    private func readVolumeInfo(_ root: URL) throws -> VolumeInfo {
        do {
            let volume = try VolumeInfo.read(at: root)
            Log.destination.info("Volume: \(volume.diagnostics) folder=\(volume.folderPath) format=\(volume.format.label)")
            return volume
        } catch {
            Log.destination.error("Could not read volume info: \(error)")
            throw DestinationError.from(error)
        }
    }
}
