import SwiftUI

/// Destination summary (spec §13, top of Álbumes): "SSD: <nombre> · 412 GB libres" or
/// "Sin destino", with the connection state and the action for each problem.
struct DestinationCard: View {
    @Environment(DestinationController.self) private var destination
    /// False in Más → Destino, which has its own action buttons.
    var showsActions = true

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            content
            if destination.databaseUnavailable {
                Text("No se pudo abrir la base de datos de la app: el destino no se recordará al cerrarla. Envía el log (Archivos → En mi iPhone → FotoSSD → logs).")
                    .font(.footnote)
                    .foregroundStyle(Theme.Colors.warning)
            }
        }
        .padding(.vertical, Theme.Spacing.xs)
    }

    @ViewBuilder
    private var content: some View {
        switch destination.status {
        case .loading:
            ProgressRow(text: "Buscando el destino…")

        case .checking(let name):
            ProgressRow(text: name.map { "Comprobando «\($0)»…" } ?? "Comprobando el destino…")

        case .notConfigured:
            Label("Sin destino", systemImage: "externaldrive.badge.questionmark")
                .font(.headline)
            Text("Conecta el SSD y elige la carpeta donde se copiarán las fotos.")
                .font(.subheadline)
                .foregroundStyle(Theme.Colors.secondaryText)
            if showsActions {
                Button {
                    destination.isPickerPresented = true
                } label: {
                    Label("Elegir carpeta en SSD", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)
            }

        case .connected(let snapshot):
            // Plain String (not a LocalizedStringKey): volume names must not be parsed as Markdown.
            let title = "SSD: \(snapshot.volume.name) · \(ByteFormat.string(snapshot.volume.availableBytes)) libres"
            Label(title, systemImage: "externaldrive.fill")
                .font(.headline)
            ConnectionBadge(kind: .connected)
            if snapshot.volume.format.showsWindowsWarning {
                FormatWarning(format: snapshot.volume.format)
            }

        case .unavailable(let name, let issue):
            let title = "SSD: \(name)"
            Label(title, systemImage: "externaldrive.badge.exclamationmark")
                .font(.headline)
            ConnectionBadge(kind: issue == .notReachable ? .disconnected : .unavailable)
            Text(issue.problem)
                .font(.subheadline)
            Text(issue.suggestion)
                .font(.subheadline)
                .foregroundStyle(Theme.Colors.secondaryText)
            if showsActions {
                HStack(spacing: Theme.Spacing.s) {
                    Button(issue.recoveryActionTitle) {
                        perform(issue.recovery)
                    }
                    .buttonStyle(.borderedProminent)
                    if issue.recovery == .recheck {
                        Button("Elegir otra carpeta") {
                            destination.isPickerPresented = true
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        }
    }

    private func perform(_ recovery: DestinationRecovery) {
        switch recovery {
        case .chooseFolder:
            destination.isPickerPresented = true
        case .recheck:
            Task { await destination.recheck() }
        }
    }
}

/// "Conectado" / "Desconectado" / "No disponible" with a colored dot.
struct ConnectionBadge: View {
    enum Kind {
        case connected
        case disconnected
        case unavailable
    }

    let kind: Kind

    var body: some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: "circle.fill")
                .imageScale(.small)
                .foregroundStyle(color)
                .accessibilityHidden(true)
        }
        .font(.subheadline)
    }

    private var title: String {
        switch kind {
        case .connected: return "Conectado"
        case .disconnected: return "Desconectado"
        case .unavailable: return "No disponible"
        }
    }

    private var color: Color {
        switch kind {
        case .connected: return Theme.Colors.success
        case .disconnected: return Theme.Colors.danger
        case .unavailable: return Theme.Colors.warning
        }
    }
}

/// Spec §10 warning for volumes that are not exFAT.
struct FormatWarning: View {
    let format: VolumeFormat

    var body: some View {
        Label {
            Text(verbatim: "Formato \(format.label). \(VolumeFormat.windowsWarning)")
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.Colors.warning)
        }
        .font(.subheadline)
    }
}

private struct ProgressRow: View {
    let text: String

    var body: some View {
        HStack(spacing: Theme.Spacing.s) {
            ProgressView()
            Text(text)
                .foregroundStyle(Theme.Colors.secondaryText)
        }
    }
}
