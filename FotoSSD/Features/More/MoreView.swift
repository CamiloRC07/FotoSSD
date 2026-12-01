import SwiftUI

/// Más tab (spec §13). M1: Destino and Acerca de. Ajustes and Registro arrive in later milestones.
struct MoreView: View {
    @Environment(DestinationController.self) private var destination

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        DestinationDetailView()
                    } label: {
                        LabeledContent {
                            Text(verbatim: summary)
                        } label: {
                            Label("Destino", systemImage: "externaldrive")
                        }
                    }
                }

                Section {
                    NavigationLink {
                        AboutView()
                    } label: {
                        Label("Acerca de", systemImage: "info.circle")
                    }
                }
            }
            .navigationTitle("Más")
        }
    }

    private var summary: String {
        switch destination.status {
        case .loading, .checking: return "Comprobando…"
        case .notConfigured: return "Sin destino"
        case .connected(let snapshot): return snapshot.volume.name
        case .unavailable(let name, let issue): return issue == .notReachable ? "\(name) (desconectado)" : name
        }
    }
}
