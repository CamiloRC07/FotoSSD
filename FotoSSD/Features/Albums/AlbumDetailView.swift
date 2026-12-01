import SwiftUI
import UIKit

/// Album detail (M2, decided with the user): album info, its folder on the SSD and a button that
/// copies the album's newest photo (and its Live Photo video) with verification.
struct AlbumDetailView: View {
    @Environment(DestinationController.self) private var destination
    @Environment(PhotoLibraryController.self) private var photos
    @Environment(\.openURL) private var openURL
    @State private var controller: AlbumCopyController

    init(album: AlbumSummary) {
        _controller = State(initialValue: AlbumCopyController(album: album))
    }

    private var album: AlbumSummary { controller.album }
    private var isDestinationConnected: Bool { destination.activeRoot != nil }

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
            resultSections
        }
        .navigationTitle(album.title.isEmpty ? AlbumFolderNaming.untitled : album.title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: isDestinationConnected) {
            await controller.loadFolder(destination: destination)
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
            switch controller.folder {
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

    // MARK: - Copy

    @ViewBuilder
    private var copySection: some View {
        Section {
            Button {
                Task { await controller.runTestCopy(destination: destination, source: photos.source) }
            } label: {
                Label("Copiar 1 foto de prueba", systemImage: "arrow.down.doc")
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!isDestinationConnected || controller.isRunning || !photos.authorization.canRead)

            switch controller.copy {
            case .idle:
                EmptyView()
            case .running(let stage):
                HStack(spacing: Theme.Spacing.s) {
                    ProgressView()
                    Text(verbatim: Self.describe(stage))
                        .foregroundStyle(Theme.Colors.secondaryText)
                }
                .accessibilityElement(children: .combine)
            case .finished(let report):
                Label {
                    Text(verbatim: Self.summary(report))
                } icon: {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(Theme.Colors.success)
                }
            case .failed(let error):
                ErrorBlock(error: error, action: perform)
            }
        } header: {
            Text("Prueba de copia")
        } footer: {
            if isDestinationConnected {
                Text("Copia la foto más reciente del álbum (y su video si es Live Photo) a la carpeta del álbum, con verificación SHA-256 releyendo desde el SSD.")
            } else {
                Text("Conecta el SSD o elige la carpeta de destino en la pestaña Álbumes.")
            }
        }
    }

    @ViewBuilder
    private var resultSections: some View {
        if case .finished(let report) = controller.copy {
            ForEach(report.item.files, id: \.fileName) { file in
                Section {
                    FileResultRows(file: file, folderName: report.albumFolder.name)
                } header: {
                    Text(file.kind == .pairedVideo ? "Video de la Live Photo" : "Foto")
                }
            }
            Section {
                LabeledContent("Fecha de la foto") {
                    Text(verbatim: Self.formatDate(report.item.asset.creationDate))
                }
                LabeledContent("Tiempo") {
                    Text(verbatim: String(format: "%.1f s", report.item.duration))
                }
                LabeledContent("Velocidad") {
                    Text(verbatim: Self.speed(bytes: report.item.totalBytes, seconds: report.item.duration))
                }
                ForEach(report.item.warnings, id: \.self) { warning in
                    Label {
                        Text(verbatim: warning)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Theme.Colors.warning)
                    }
                    .font(.footnote)
                }
            } header: {
                Text("Detalle")
            }
        }
    }

    // MARK: - Actions

    private func perform(_ recovery: CopyRecovery) {
        switch recovery {
        case .retry:
            Task { await controller.runTestCopy(destination: destination, source: photos.source) }
        case .recheckDestination:
            Task {
                await destination.recheck()
                await controller.loadFolder(destination: destination)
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

    // MARK: - Text

    static func describe(_ stage: CopyStage) -> String {
        switch stage {
        case .preparing:
            return "Preparando…"
        case .readingResources:
            return "Leyendo la foto en Fotos…"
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

    static func summary(_ report: SinglePhotoCopyReport) -> String {
        let files = report.item.files
        if files.allSatisfy({ $0.outcome == .alreadyExisted }) {
            return "Ya estaba en el SSD con el mismo contenido: no se duplicó nada."
        }
        return files.count == 2 ? "Foto y video copiados y verificados." : "Foto copiada y verificada."
    }

    static func formatDate(_ date: Date?) -> String {
        guard let date else { return "Sin fecha (el archivo usa «sin-fecha»)" }
        return date.formatted(date: .abbreviated, time: .standard)
    }

    static func speed(bytes: Int64, seconds: TimeInterval) -> String {
        guard seconds > 0 else { return "—" }
        let megabytesPerSecond = Double(bytes) / 1_000_000 / seconds
        return String(format: "%.1f MB/s", megabytesPerSecond)
    }
}

/// Rows for one file of the result.
private struct FileResultRows: View {
    let file: FileCopyResult
    let folderName: String

    var body: some View {
        LabeledContent("Archivo") {
            Text(verbatim: "\(folderName)/\(file.fileName)")
                .textSelection(.enabled)
        }
        LabeledContent("Resultado") {
            Text(verbatim: outcomeText)
        }
        LabeledContent("Nombre original") {
            Text(verbatim: file.originalFilename)
        }
        LabeledContent("Tamaño") {
            Text(verbatim: "\(ByteFormat.string(file.sizeBytes)) (\(file.sizeBytes.formatted()) bytes)")
        }
        VStack(alignment: .leading, spacing: 2) {
            Text("SHA-256")
            Text(verbatim: file.sha256)
                .font(.footnote.monospaced())
                .foregroundStyle(Theme.Colors.secondaryText)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
        if !file.fullSync {
            Text("Este disco no admite F_FULLFSYNC: se usó fsync.")
                .font(.footnote)
                .foregroundStyle(Theme.Colors.secondaryText)
        }
    }

    private var outcomeText: String {
        switch file.outcome {
        case .copied:
            if let index = file.collisionIndex {
                return "Copiado y verificado, con sufijo _\(index) (el nombre ya lo usaba otro contenido)"
            }
            return "Copiado y verificado"
        case .alreadyExisted:
            return "Ya existía con el mismo SHA-256: no se duplicó"
        }
    }
}

/// An error with its Spanish message, suggestion and action button (spec §13.1).
private struct ErrorBlock: View {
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
