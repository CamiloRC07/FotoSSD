import Foundation

/// Result of the write test run when a folder is chosen (spec §10).
struct WriteProbeResult: Equatable, Sendable {
    /// True if `F_FULLFSYNC` worked on this volume; false if only `fsync` did.
    let fullSyncSupported: Bool
    let bytes: Int
}

/// Creates, flushes, reads back (bypassing the cache) and deletes a small file in `.fotossd/tmp/`.
enum WriteProbe {
    static let size = 4096

    static func run(in tmpFolder: URL) throws -> WriteProbeResult {
        var generator = SystemRandomNumberGenerator()
        let payload = Data((0..<size).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
        let url = tmpFolder.appendingPathComponent("probe-\(UUID().uuidString).tmp", isDirectory: false)

        // createFile removes its own partial file on failure.
        let fullSync = try DurableIO.createFile(at: url, contents: payload)
        let readBack: Data
        do {
            readBack = try DurableIO.readAll(at: url, bypassCache: true)
        } catch {
            try? DurableIO.remove(url)
            throw error
        }
        guard readBack == payload else {
            try? DurableIO.remove(url)
            throw DestinationError.verifyMismatch
        }
        try DurableIO.remove(url)
        return WriteProbeResult(fullSyncSupported: fullSync, bytes: size)
    }
}
