import SwiftUI

/// Cola tab (spec §13). Placeholder until M4.
struct QueueView: View {
    var body: some View {
        NavigationStack {
            ContentUnavailableView(
                "Todavía no hay cola",
                systemImage: "list.bullet.rectangle",
                description: Text("La cola de copia llega en el hito M4.")
            )
            .navigationTitle("Cola")
        }
    }
}
