import Foundation

/// The interruption points of spec §7.2, where tests simulate the process dying (spec §16.1).
/// Production code never sets a hook.
enum FaultPoint: Equatable, Sendable {
    /// Between steps 5 and 6: the tmp file is written and verified, not renamed yet.
    case beforeRename(PhotoResourceKind)
    /// Between steps 6 and 8: final files in place, manifest not written.
    case afterRename
    /// During step 8: about to append `data` to the manifest at `url` (the hook may write part of it).
    case manifestAppend(url: URL, data: Data)
    /// Between steps 8 and 9: manifest written, database not updated.
    case afterManifest
}

/// Called at each `FaultPoint`; throwing `InjectedFault` simulates a crash.
typealias FaultHook = @Sendable (FaultPoint) throws -> Void

/// Thrown by a test's `FaultHook`. The engine never handles it: it leaves everything as a killed
/// process would (no tmp cleanup, no database update) and propagates out of the job.
struct InjectedFault: Error, Equatable {}
