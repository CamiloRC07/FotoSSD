import SwiftUI

/// Three tabs (spec §13): Álbumes, Cola, Más. Hosts the folder picker and the destination alert.
struct RootView: View {
    @Environment(DestinationController.self) private var destination
    @Environment(PhotoLibraryController.self) private var photos
    @Environment(CopyController.self) private var copy
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var destination = destination

        TabView {
            Tab("Álbumes", systemImage: "photo.on.rectangle.angled") {
                AlbumsView()
            }
            Tab("Cola", systemImage: "list.bullet") {
                QueueView()
            }
            Tab("Más", systemImage: "ellipsis.circle") {
                MoreView()
            }
        }
        .sheet(isPresented: $destination.isPickerPresented) {
            FolderPicker(
                onPick: { url in
                    destination.isPickerPresented = false
                    Task { await destination.choose(url) }
                },
                onCancel: {
                    destination.isPickerPresented = false
                }
            )
            .ignoresSafeArea()
        }
        .alert(
            "No se pudo usar la carpeta",
            isPresented: Binding(
                get: { destination.presentedIssue != nil },
                set: { if !$0 { destination.presentedIssue = nil } }
            ),
            presenting: destination.presentedIssue
        ) { issue in
            Button(issue.recoveryActionTitle) {
                switch issue.recovery {
                case .chooseFolder:
                    destination.isPickerPresented = true
                case .recheck:
                    Task { await destination.recheck() }
                }
            }
            Button("Cerrar", role: .cancel) {}
        } message: { issue in
            Text(verbatim: "\(issue.problem)\n\n\(issue.suggestion)")
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            // First, so a running copy is stopped at a safe point before access is released.
            copy.scenePhaseChanged(phase)
            switch phase {
            case .active:
                Task { await destination.recheck() }
                // The permission may have changed in Settings.
                Task { await photos.refreshAuthorization() }
            case .background:
                destination.suspendAccess()
            default:
                break
            }
        }
        // Launch recovery (spec §6) and the jobs of the destination, whenever it changes.
        .task(id: destination.activeDestinationID) {
            await copy.refresh()
        }
    }
}
