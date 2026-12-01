import Foundation

/// Paths inside the chosen root folder (spec §5).
enum DestinationLayout {
    static let internalFolderName = ".fotossd"
    static let tmpFolderName = "tmp"
    static let volumeFileName = "volume.json"
    static let albumsFileName = "albums.csv"

    static func internalFolder(in root: URL) -> URL {
        root.appendingPathComponent(internalFolderName, isDirectory: true)
    }

    static func tmpFolder(in root: URL) -> URL {
        internalFolder(in: root).appendingPathComponent(tmpFolderName, isDirectory: true)
    }

    static func volumeFile(in root: URL) -> URL {
        internalFolder(in: root).appendingPathComponent(volumeFileName, isDirectory: false)
    }

    static func albumsFile(in root: URL) -> URL {
        internalFolder(in: root).appendingPathComponent(albumsFileName, isDirectory: false)
    }
}

/// Contents of `.fotossd/volume.json`: `{"id": "<uuid>", "createdAt": "<iso8601>", "formatVersion": 1}`.
/// The id identifies the destination: choosing a folder that already has one reuses it.
struct VolumeMarker: Codable, Equatable, Sendable {
    static let currentFormatVersion = 1

    let id: String
    let createdAt: String
    let formatVersion: Int

    static func make(now: Date = Date(), id: UUID = UUID(), timeZone: TimeZone = .current) -> VolumeMarker {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = timeZone
        return VolumeMarker(
            id: id.uuidString.lowercased(),
            createdAt: formatter.string(from: now),
            formatVersion: currentFormatVersion
        )
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        data.append(0x0A)  // trailing newline, friendlier in text editors
        return data
    }

    /// Parses and validates a marker.
    /// Throws `.markerUnsupportedVersion` for a newer format and `.markerCorrupted` for anything invalid.
    static func decode(_ data: Data) throws -> VolumeMarker {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DestinationError.markerCorrupted
        }
        guard let version = object["formatVersion"] as? Int, version >= 1 else {
            throw DestinationError.markerCorrupted
        }
        if version > currentFormatVersion {
            throw DestinationError.markerUnsupportedVersion(version)
        }
        guard let marker = try? JSONDecoder().decode(VolumeMarker.self, from: data),
              UUID(uuidString: marker.id) != nil,
              !marker.createdAt.isEmpty else {
            throw DestinationError.markerCorrupted
        }
        return marker
    }
}

/// Reads and creates `.fotossd/volume.json`. Never overwrites an existing marker.
enum VolumeMarkerStore {
    enum Outcome: Equatable, Sendable {
        case created
        case reused
    }

    /// Returns the marker, or nil if `volume.json` does not exist.
    static func read(root: URL) throws -> VolumeMarker? {
        let url = DestinationLayout.volumeFile(in: root)
        let data: Data
        do {
            data = try DurableIO.readAll(at: url, bypassCache: true)
        } catch let error as FileIOError where error.code == ENOENT {
            return nil
        }
        return try VolumeMarker.decode(data)
    }

    /// Reuses the existing marker or creates a new one (spec §10).
    /// Expects `.fotossd/tmp/` to exist: the new file is written there, flushed and renamed into place.
    static func loadOrCreate(root: URL, now: Date = Date()) throws -> (VolumeMarker, Outcome) {
        if let existing = try read(root: root) {
            return (existing, .reused)
        }

        let marker = VolumeMarker.make(now: now)
        let tmpURL = DestinationLayout.tmpFolder(in: root)
            .appendingPathComponent("volume-\(UUID().uuidString).tmp", isDirectory: false)
        let finalURL = DestinationLayout.volumeFile(in: root)

        try DurableIO.createFile(at: tmpURL, contents: try marker.encoded())
        do {
            // Never replace a marker that appeared meanwhile: its id is the destination's identity.
            if FileManager.default.fileExists(atPath: finalURL.path) {
                try? DurableIO.remove(tmpURL)
                guard let existing = try read(root: root) else { throw DestinationError.markerCorrupted }
                return (existing, .reused)
            }
            try DurableIO.rename(tmpURL, to: finalURL)
        } catch {
            try? DurableIO.remove(tmpURL)
            throw error
        }
        DurableIO.syncDirectory(DestinationLayout.internalFolder(in: root))
        return (marker, .created)
    }
}
