import SwiftUI

/// Álbumes tab (spec §13). M1: only the destination card; the album list arrives in M2.
struct AlbumsView: View {
    @Environment(DestinationController.self) private var destination

    var body: some View {
        NavigationStack {
            List {
                Section {
                    DestinationCard()
                } header: {
                    Text("Destino")
                }

                Section {
                    Text("La lista de álbumes llega en el hito M2.")
                        .foregroundStyle(Theme.Colors.secondaryText)
                } header: {
                    Text("Álbumes")
                }
            }
            .navigationTitle("Álbumes")
            .refreshable {
                await destination.recheck()
            }
        }
    }
}
