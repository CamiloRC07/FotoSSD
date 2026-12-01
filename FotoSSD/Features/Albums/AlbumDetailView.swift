import SwiftUI
import UIKit

/// Album detail (M3, decided with the user): album info, its folder on the SSD with "X de Y ya en
/// este SSD", "Copiar álbum" with progress and "Detener", a paused job with its reason and
/// "Continuar", and the last finished copy with its failed photos and "Reintentar fallidos".
struct AlbumDetailView: View {
    @Environment(DestinationController.self) private var destination
    @Environment(PhotoLibraryController.self) private var photos
    @Environment(CopyController.self) private var copy
    @Environment(\.openURL) private var openURL
    @State private var model: AlbumDetailModel

    init(album: AlbumSummary) {
        _model = State(initialValue: AlbumDetailModel(album: album))
    }

    private var album: AlbumSummary { model.album }
    private var isRunningHere: Bool { copy.runningAlbumID == album.id }
    private var canStart: Bool {
        destination.activeRoot != nil && photos.authorization.canRead && !copy.isRunning
    }

    private struct ReloadKey: Hashable {
        let connectedID: String?
        let destinationID: String?
        let revision: Int
        let canRead: Bool
    }

    private var reloadKey: ReloadKey {
        ReloadKey(
            connectedID: destination.activeRoot?.id,
            destinationID: destination.activeDestinationID,
            revision: copy.revision,
            canRead: photos.authorization.canRead
        )
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Título") {
                    Text(verbatim: album.title.isEmpty ? AlbumFolderNaming.untitled : album.title)
                }
                LabeledContent("Fotos") {
                    Text(verbatim: PhotoCountText.string(album.photoCount))
                }
                LabeledContent("Tipo", value: kindLabel)
            } header: {
                Text("Álbum")
            }

            folderSection
            copySection
            lastJobSections
        }
        .navigationTitle(album.title.isEmpty ? AlbumFolderNaming.untitled : album.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: reloadKey) {
            await model.reload(destination: destination, copy: copy, source: photos.source)
        }
    }

    private var kindLabel: String {
        switch album.kind {
        case .allPhotos: return "Toda la fototeca"
        case .smart: return "Álbum inteligente"
        case .user: return "Álbum tuyo"
        }
    }

    // MARK: - Folder

    @ViewBuilder
    private var folderSection: some View {
        Section {
            switch model.folder {
            case .unknown:
                Text("Conecta el SSD para ver la carpeta de este álbum.")
                    .foregroundStyle(Theme.Colors.secondaryText)
            case .loading:
                ProgressView()
            case .planned(let plan):
                LabeledContent("Carpeta") {
                    Text(verbatim: plan.folderName)
                        .textSelection(.enabled)
                }
                presenceRow
                Text(plan.isRegistered
                     ? "Registrada en .fotossd/albums.csv. Se mantiene aunque renombres el álbum en Fotos."
                     : "Se creará y registrará en .fotossd/albums.csv al copiar.")
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.secondaryText)
            case .failed(let error):
                ErrorBlock(error: error, action: perform)
            }
        } header: {
            Text("Carpeta en el SSD")
        }
    }

    @ViewBuilder
    private var presenceRow: some View {
        switch model.presence {
        case .unknown:
            EmptyView()
        case .loading:
            LabeledContent("En este SSD") {
                ProgressView()
            }
        case .loaded(let presence):
            LabeledContent("En este SSD") {
                Text(verbatim: "\(presence.present.formatted()) de \(presence.total.formatted())")
            }
            .accessibilityLabel(Text(verbatim: "\(presence.present) de \(presence.total) fotos ya en este SSD"))
        case .failed(let error):
            Label {
                Text(verbatim: error.problem)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.Colors.warning)
            }
            .font(.footnote)
        }
    }

    // MARK: - Copy

    @ViewBuilder
    private var copySection: some View {
        Section {
            if isRunningHere {
                RunningJobView(progress: copy.progress, speed: copy.speed, isStopping: copy.isStopping)
                Button {
                    copy.stop()
                } label: {
                    Label(copy.isStopping ? "Deteniendo…" : "Detener", systemImage: "stop.circle")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .disabled(copy.isStopping)
            } else if let job = model.status?.active {
                pausedJob(job)
            } else {
                Button {
                    copy.start(album: album)
                } label: {
                    Label("Copiar álbum", systemImage: "externaldrive.badge.plus")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canStart)

                if let issue = copy.issues[album.id] {
                    ErrorBlock(error: issue, action: perform)
                }
            }

            if copy.isRunning, !isRunningHere, let title = copy.runningAlbumTitle {
                Text(verbatim: "Ya hay una copia en curso: «\(title)». Espera a que termine o detenla.")
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.secondaryText)
            }
            if let error = model.statusError {
                ErrorBlock(error: error, action: perform)
            }
        } header: {
            Text("Copia")
        } footer: {
            if isRunningHere {
                Text("Mantén FotoSSD abierta: en iOS 18 la copia solo avanza con la app abierta. La pantalla se mantiene encendida mientras copia.")
            } else if destination.activeRoot == nil {
                Text("Conecta el SSD o elige la carpeta de destino en la pestaña Álbumes.")
            } else {
                Text("Copia todas las fotos del álbum (y el video de las Live Photos) a su carpeta, verificando cada archivo con SHA-256. Lo que ya está en el SSD se salta.")
            }
        }
    }

    @ViewBuilder
    private func pausedJob(_ job: JobRecord) -> some View {
        let reason = job.pauseReason ?? .interrupted
        PausedJobView(job: job, reason: reason)

        // The specific error, when it says more than the pause reason (e.g. a damaged manifest).
        if let issue = copy.issues[album.id], issue.classification != .environment(reason) {
            ErrorBlock(error: issue, action: perform)
        }
        if reason.recovery != .none, let title = Self.title(for: reason.recovery) {
            Button(title) {
                perform(reason.recovery)
            }
            .buttonStyle(.bordered)
            .frame(minHeight: 44)
        }
        Button {
            copy.resume(job)
        } label: {
            Label("Continuar", systemImage: "play.fill")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .disabled(!canStart || destination.activeRoot?.id != job.destinationID)
    }

    // MARK: - Last finished job

    @ViewBuilder
    private var lastJobSections: some View {
        if !isRunningHere, let status = model.status, let job = status.lastFinished {
            Section {
                Label {
                    Text(verbatim: job.failedItems > 0
                         ? "Terminada con \(job.failedItems.formatted()) fallida\(job.failedItems == 1 ? "" : "s")"
                         : "Terminada sin fallos")
                } icon: {
                    Image(systemName: job.failedItems > 0 ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                        .foregroundStyle(job.failedItems > 0 ? Theme.Colors.warning : Theme.Colors.success)
                }
                LabeledContent("Copiadas") { Text(verbatim: job.doneItems.formatted()) }
                LabeledContent("Ya estaban en el SSD") { Text(verbatim: job.skippedItems.formatted()) }
                LabeledContent("Fallidas") { Text(verbatim: job.failedItems.formatted()) }
                LabeledContent("Escrito") { Text(verbatim: ByteFormat.string(job.bytesWritten)) }
                if let finished = job.finishedAt {
                    LabeledContent("Terminó") {
                        Text(verbatim: finished.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                if job.retryOfJobID != nil {
                    Text("Fue un reintento de las fallidas de una copia anterior.")
                        .font(.footnote)
                        .foregroundStyle(Theme.Colors.secondaryText)
                }
                if job.failedItems > 0, status.active == nil {
                    Button {
                        copy.retryFailed(job)
                    } label: {
                        Label("Reintentar fallidos (\(job.failedItems.formatted()))", systemImage: "arrow.clockwise")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canStart)
                }
            } header: {
                Text("Última copia")
            }

            if !status.failedItems.isEmpty {
                Section {
                    ForEach(status.failedItems.prefix(Self.failedListLimit)) { item in
                        FailedItemRow(item: item)
                    }
                    if status.failedItems.count > Self.failedListLimit {
                        Text(verbatim: "… y \((status.failedItems.count - Self.failedListLimit).formatted()) más (detalle en el log).")
                            .font(.footnote)
                            .foregroundStyle(Theme.Colors.secondaryText)
                    }
                } header: {
                    Text("Fotos fallidas")
                }
            }
        }
    }

    private static let failedListLimit = 100

    // MARK: - Actions

    private func perform(_ recovery: CopyRecovery) {
        switch recovery {
        case .retry:
            if let job = model.status?.active {
                copy.resume(job)
            } else {
                copy.start(album: album)
            }
        case .recheckDestination:
            Task {
                await destination.recheck()
                await model.reload(destination: destination, copy: copy, source: photos.source)
            }
        case .chooseFolder:
            destination.isPickerPresented = true
        case .openSettings:
            if let url = URL(string: UIApplication.openSettingsURLString) {
                openURL(url)
            }
        case .none:
            break
        }
    }

    private static func title(for recovery: CopyRecovery) -> String? {
        switch recovery {
        case .recheckDestination: return "Comprobar el SSD"
        case .openSettings: return "Abrir Ajustes"
        case .chooseFolder: return "Elegir carpeta"
        case .retry, .none: return nil
        }
    }
}

/// Progress of the job running for this album.
struct RunningJobView: View {
    let progress: JobProgress?
    let speed: Double?
    let isStopping: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            if let progress {
                ProgressView(value: Double(progress.processed), total: Double(max(progress.total, 1)))
                Text(verbatim: "\(progress.processed.formatted()) de \(progress.total.formatted()) fotos")
                    .font(.headline)
                Text(verbatim: "Copiadas \(progress.done.formatted()) · Ya estaban \(progress.skipped.formatted()) · Fallidas \(progress.failed.formatted())")
                    .font(.subheadline)
                if let file = progress.currentFile {
                    Text(verbatim: "Archivo: \(file)")
                        .font(.footnote.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if let stage = progress.stage {
                    Text(verbatim: CopyStageText.describe(stage))
                        .font(.footnote)
                        .foregroundStyle(Theme.Colors.secondaryText)
                }
                Text(verbatim: "Escrito: \(ByteFormat.string(progress.bytesWritten)) · \(Self.speedText(speed))")
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.secondaryText)
                if let retry = progress.retry {
                    Label {
                        Text(verbatim: "Reintento \(retry.failedAttempts) de 3 en \(Int(retry.waitSeconds)) s: \(retry.error)")
                    } icon: {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(Theme.Colors.warning)
                    }
                    .font(.footnote)
                }
            } else {
                HStack(spacing: Theme.Spacing.s) {
                    ProgressView()
                    Text("Preparando: revisando el SSD y el álbum…")
                        .foregroundStyle(Theme.Colors.secondaryText)
                }
            }
            if isStopping {
                Text("Deteniendo en un punto seguro…")
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.secondaryText)
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
        .accessibilityElement(children: .combine)
    }

    static func speedText(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond, bytesPerSecond > 0 else { return "— MB/s" }
        let megabytes = bytesPerSecond / 1_000_000
        return "\(megabytes.formatted(.number.precision(.fractionLength(1)))) MB/s"
    }
}

/// A paused job: reason in plain language, what to do, and how far it got.
struct PausedJobView: View {
    let job: JobRecord
    let reason: PauseReason

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Label {
                Text(verbatim: reason.title)
            } icon: {
                Image(systemName: "pause.circle.fill")
                    .foregroundStyle(Theme.Colors.warning)
            }
            .font(.subheadline.weight(.semibold))
            Text(verbatim: reason.advice)
                .font(.footnote)
                .foregroundStyle(Theme.Colors.secondaryText)
            ProgressView(value: Double(job.processedItems), total: Double(max(job.totalItems, 1)))
            Text(verbatim: "\(job.processedItems.formatted()) de \(job.totalItems.formatted()) · copiadas \(job.doneItems.formatted()) · ya estaban \(job.skippedItems.formatted()) · fallidas \(job.failedItems.formatted())")
                .font(.footnote)
        }
        .padding(.vertical, Theme.Spacing.xs)
        .accessibilityElement(children: .combine)
    }
}

/// One failed photo with its error.
private struct FailedItemRow: View {
    let item: JobItemRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: title)
                .font(.subheadline)
            Text(verbatim: item.lastError ?? "Error desconocido")
                .font(.footnote)
                .foregroundStyle(Theme.Colors.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        var text = "Foto"
        if let raw = item.creationDate, let date = Self.parser.date(from: raw) {
            text += " del \(date.formatted(date: .abbreviated, time: .shortened))"
        } else {
            text += " sin fecha"
        }
        if item.isLivePhoto { text += " (Live Photo)" }
        return text
    }

    private static let parser: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}

/// Spanish description of a pipeline stage.
enum CopyStageText {
    static func describe(_ stage: CopyStage) -> String {
        switch stage {
        case .preparing:
            return "Preparando…"
        case .readingResources:
            return "Leyendo la foto en Fotos…"
        case .starting(let kind, _):
            return "Empezando \(noun(kind))…"
        case .exporting(let kind, let bytes):
            return "Copiando \(noun(kind))… \(ByteFormat.string(bytes))"
        case .verifying(let kind):
            return "Verificando \(noun(kind)) (releyendo del SSD)…"
        case .finalizing(let kind):
            return "Guardando \(noun(kind)) con su nombre final…"
        }
    }

    private static func noun(_ kind: PhotoResourceKind) -> String {
        kind == .pairedVideo ? "el video" : "la foto"
    }
}

/// An error with its Spanish message, suggestion and action button (spec §13.1).
struct ErrorBlock: View {
    let error: CopyError
    let action: (CopyRecovery) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            Label {
                Text(verbatim: error.problem)
            } icon: {
                Image(systemName: "xmark.octagon.fill")
                    .foregroundStyle(Theme.Colors.danger)
            }
            .font(.subheadline.weight(.semibold))
            Text(verbatim: error.suggestion)
                .font(.footnote)
                .foregroundStyle(Theme.Colors.secondaryText)
            if let title = error.recoveryActionTitle {
                Button(title) {
                    action(error.recovery)
                }
                .buttonStyle(.bordered)
                .frame(minHeight: 44)
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
    }
}
