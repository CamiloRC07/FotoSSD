import Foundation
import Observation
import SwiftUI
import UIKit

/// App-wide state of the copy (M3, decided with the user): the running job's progress, the paused
/// jobs of the active destination and the last action's error per album. Starts, resumes, stops
/// and retries through `CopyEngine`, which does all the work off the main actor.
@MainActor
@Observable
final class CopyController {
    private(set) var progress: JobProgress?
    private(set) var runningAlbumID: String?
    private(set) var runningAlbumTitle: String?
    private(set) var isStopping = false
    /// Bytes per second over the last few seconds (spec §7.5: moving average).
    private(set) var speed: Double?
    /// Running and paused jobs of the active destination (Cola tab).
    private(set) var activeJobs: [JobRecord] = []
    /// Bumped whenever jobs change, so screens reload what they show.
    private(set) var revision = 0
    /// Error of the last start/resume/retry per album (not persisted; paused jobs keep their reason).
    private(set) var issues: [String: CopyError] = [:]

    let engine: CopyEngine
    private let destination: DestinationController
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var samples: [(time: Date, bytes: Int64)] = []
    @ObservationIgnored private var isInBackground = false

    init(engine: CopyEngine, destination: DestinationController) {
        self.engine = engine
        self.destination = destination
    }

    var isRunning: Bool { runningAlbumID != nil }

    // MARK: - Commands

    func start(album: AlbumSummary) {
        launch(albumID: album.id, title: album.title) { engine, root, id, onProgress in
            await engine.start(album: album, root: root, destinationID: id, onProgress: onProgress)
        }
    }

    func resume(_ job: JobRecord) {
        guard let jobID = job.id else { return }
        launch(albumID: job.albumLocalID, title: job.albumTitle) { engine, root, id, onProgress in
            await engine.resume(jobID: jobID, root: root, destinationID: id, onProgress: onProgress)
        }
    }

    func retryFailed(_ job: JobRecord) {
        guard let jobID = job.id else { return }
        launch(albumID: job.albumLocalID, title: job.albumTitle) { engine, root, id, onProgress in
            await engine.retryFailed(jobID: jobID, root: root, destinationID: id, onProgress: onProgress)
        }
    }

    /// "Detener": stop at a safe point, job paused with reason `user`.
    func stop() {
        guard isRunning, !isStopping else { return }
        Log.ui.info("Stop tapped")
        isStopping = true
        let engine = self.engine
        Task { await engine.requestStop(.user) }
    }

    func clearIssue(albumID: String) {
        issues[albumID] = nil
    }

    // MARK: - Reading

    /// Launch recovery (spec §6), then the active destination's jobs.
    func refresh() async {
        guard let destinationID = destination.activeDestinationID else {
            activeJobs = []
            return
        }
        let engine = self.engine
        do {
            activeJobs = try await engine.activeJobs(destinationID: destinationID)
        } catch {
            Log.db.error("Could not read the active jobs: \(error)")
        }
    }

    func status(albumID: String) async -> Result<AlbumJobStatus, CopyError>? {
        guard let destinationID = destination.activeDestinationID else { return nil }
        let engine = self.engine
        do {
            return .success(try await engine.albumStatus(destinationID: destinationID, albumID: albumID))
        } catch {
            Log.db.error("Could not read the jobs of album \(albumID): \(error)")
            return .failure(.database)
        }
    }

    // MARK: - App lifecycle

    /// Spec §9.2 (decided with the user for M3): going to the background stops the job at a safe
    /// point (`paused(app_backgrounded)`) inside a background task; no notification until M5.
    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            isInBackground = true
            pauseForBackground()
        case .active:
            isInBackground = false
        default:
            break
        }
    }

    private func pauseForBackground() {
        guard isRunning, let runTask else { return }
        let box = BackgroundTaskBox()
        box.id = UIApplication.shared.beginBackgroundTask(withName: "FotoSSD.pauseCopy") {
            Log.bg.warning("Background time expired before the copy stopped")
            box.end()
        }
        Log.bg.info("App in background during a copy: stopping at a safe point (background task \(box.id.rawValue))")
        isStopping = true
        let engine = self.engine
        Task {
            await engine.requestStop(.appBackgrounded)
            await runTask.value
            Log.bg.info("Copy stopped for the background")
            box.end()
        }
    }

    // MARK: - Running

    private typealias Operation = @Sendable (
        CopyEngine, URL, String, @escaping @Sendable (JobProgress) -> Void
    ) async -> JobOutcome

    private func launch(albumID: String, title: String, operation: @escaping Operation) {
        guard !isRunning else {
            Log.ui.warning("Copy requested for album \(albumID) while another one runs: ignored")
            return
        }
        guard let root = destination.activeRoot else {
            issues[albumID] = .noDestination
            return
        }
        issues[albumID] = nil
        runningAlbumID = albumID
        runningAlbumTitle = title
        progress = nil
        isStopping = false
        samples = []
        speed = nil
        destination.beginUse()
        setScreenAlwaysOn(true)

        let engine = self.engine
        let (stream, continuation) = AsyncStream.makeStream(of: JobProgress.self, bufferingPolicy: .bufferingNewest(1))
        runTask = Task {
            let consumer = Task { @MainActor in
                for await update in stream {
                    self.apply(update)
                }
            }
            let outcome = await operation(engine, root.url, root.id) { _ = continuation.yield($0) }
            continuation.finish()
            await consumer.value
            await self.finish(albumID: albumID, outcome: outcome)
        }
    }

    private func apply(_ update: JobProgress) {
        guard isRunning else { return }
        progress = update
        let now = Date()
        samples.append((time: now, bytes: update.transferredBytes))
        samples.removeAll { now.timeIntervalSince($0.time) > 10 }
        if let first = samples.first, let last = samples.last {
            let seconds = last.time.timeIntervalSince(first.time)
            speed = seconds >= 1 ? Double(last.bytes - first.bytes) / seconds : speed
        }
    }

    private func finish(albumID: String, outcome: JobOutcome) async {
        setScreenAlwaysOn(false)
        destination.endUse()
        runningAlbumID = nil
        runningAlbumTitle = nil
        progress = nil
        speed = nil
        isStopping = false
        runTask = nil

        var recheck = false
        switch outcome {
        case .finished(let job):
            Log.ui.info("Job \(job.id ?? 0) finished: \(job.state.rawValue)")
        case .paused(let job, let reason, let error):
            Log.ui.info("Job \(job.id ?? 0) paused: \(reason.rawValue)")
            if let error {
                issues[albumID] = error
            }
            recheck = reason == .destinationMissing || reason == .diskFull
        case .notStarted(let error):
            issues[albumID] = error
            recheck = error.recovery == .recheckDestination
        case .busy:
            break
        }
        if recheck {
            // Show the disconnected (or full) SSD on the destination card too.
            await destination.recheck()
        }
        revision += 1
        await refresh()
        if isInBackground {
            destination.suspendAccess()
        }
    }

    /// Spec §9.2: keep the screen on while a job runs (M3: always; the setting arrives later).
    private func setScreenAlwaysOn(_ on: Bool) {
        UIApplication.shared.isIdleTimerDisabled = on
        Log.ui.info("Idle timer \(on ? "disabled (screen stays on)" : "restored")")
    }
}

/// Holds a background task id so the expiration handler and the normal path end it exactly once.
@MainActor
private final class BackgroundTaskBox {
    var id: UIBackgroundTaskIdentifier = .invalid

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Spanish texts for a paused job (spec §13: the reason in plain language and its action).
extension PauseReason {
    var title: String {
        switch self {
        case .user: return "Copia detenida."
        case .appBackgrounded: return "La copia se pausó porque saliste de FotoSSD."
        case .systemExpired: return "iOS detuvo la copia en segundo plano."
        case .destinationMissing: return "No se encuentra el SSD. Puede que se haya desconectado."
        case .diskFull: return "El SSD está lleno (quedan menos de 200 MB libres)."
        case .photosPermission: return "FotoSSD ya no tiene permiso para leer tus fotos."
        case .interrupted: return "La copia se interrumpió porque la app se cerró."
        }
    }

    var advice: String {
        switch self {
        case .user:
            return "Toca «Continuar» para seguir donde quedó."
        case .appBackgrounded:
            return "En iOS 18 la copia solo avanza con la app abierta. Toca «Continuar» para seguir."
        case .systemExpired, .interrupted:
            return "Toca «Continuar»: lo que ya está en el SSD no se vuelve a copiar."
        case .destinationMissing:
            return "Conecta el SSD con el cable USB-C, toca «Comprobar el SSD» y luego «Continuar»."
        case .diskFull:
            return "Libera espacio en el SSD desde el PC, vuelve a conectarlo y toca «Continuar»."
        case .photosPermission:
            return "Abre Ajustes → FotoSSD → Fotos, elige «Acceso total» y vuelve para tocar «Continuar»."
        }
    }

    /// The action besides "Continuar", if any.
    var recovery: CopyRecovery {
        switch self {
        case .destinationMissing, .diskFull: return .recheckDestination
        case .photosPermission: return .openSettings
        case .user, .appBackgrounded, .systemExpired, .interrupted: return .none
        }
    }
}
