import SwiftUI

/// Más → Destino (spec §13): volume information and "Cambiar carpeta".
struct DestinationDetailView: View {
    @Environment(DestinationController.self) private var destination

    var body: some View {
        List {
            Section {
                DestinationCard(showsActions: false)
            } header: {
                Text("Estado")
            }

            if case .connected(let snapshot) = destination.status {
                Section {
                    LabeledContent("Nombre", value: snapshot.volume.name)
                    LabeledContent("Carpeta", value: snapshot.volume.folderPath)
                    LabeledContent("Tipo", value: snapshot.volume.format.label)
                    LabeledContent("Libre", value: ByteFormat.string(snapshot.volume.availableBytes))
                    LabeledContent("Total", value: ByteFormat.string(snapshot.volume.totalBytes))
                    LabeledContent("Prueba de escritura", value: probeText(snapshot.probe))
                    LabeledContent("Comprobado", value: snapshot.checkedAt.formatted(date: .omitted, time: .standard))
                    LabeledContent("Identificador") {
                        Text(verbatim: snapshot.id)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    }
                } header: {
                    Text("Volumen")
                } footer: {
                    if snapshot.volume.format.showsWindowsWarning {
                        Text(VolumeFormat.windowsWarning)
                    }
                }
            }

            Section {
                Button {
                    destination.isPickerPresented = true
                } label: {
                    Label(chooseTitle, systemImage: "folder")
                }
                .disabled(destination.isBusy || destination.isInUse)

                Button {
                    Task { await destination.recheck() }
                } label: {
                    Label("Comprobar de nuevo", systemImage: "arrow.clockwise")
                }
                .disabled(destination.isBusy || destination.status == .notConfigured)
            } footer: {
                if destination.isInUse {
                    Text("Hay una copia en curso: detenla antes de cambiar la carpeta.")
                } else {
                    Text("FotoSSD guarda sus datos internos en la carpeta oculta .fotossd, dentro de la carpeta elegida. No la borres.")
                }
            }
        }
        .navigationTitle("Destino")
        .refreshable {
            await destination.recheck()
        }
    }

    private var chooseTitle: String {
        destination.status == .notConfigured ? "Elegir carpeta en SSD" : "Cambiar carpeta"
    }

    private func probeText(_ probe: WriteProbeResult?) -> String {
        guard let probe else { return "Se hace al elegir la carpeta" }
        return probe.fullSyncSupported ? "Correcta (F_FULLFSYNC)" : "Correcta (solo fsync)"
    }
}
