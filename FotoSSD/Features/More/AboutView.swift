import SwiftUI

/// "Acerca de": build and environment facts (spec §13, Más → Acerca de).
struct AboutView: View {
    private let info = AppInfo.current()
    private let mode = ExecutionMode.current

    @State private var sqliteVersion: String?
    @State private var sqliteError: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Nombre", value: info.displayName)
                    LabeledContent("Versión", value: info.version)
                    LabeledContent("Build", value: info.build)
                } header: {
                    Text("App")
                }

                Section {
                    LabeledContent("iOS", value: info.systemVersion)
                    LabeledContent("Modo de ejecución", value: mode.label)
                    LabeledContent("SQLite (GRDB)", value: sqliteText)
                } header: {
                    Text("Dispositivo")
                }
            }
            .navigationTitle(info.displayName)
        }
        .task {
            await loadSQLiteVersion()
        }
    }

    private var sqliteText: String {
        if let sqliteVersion { return sqliteVersion }
        if let sqliteError { return "Error: \(sqliteError)" }
        return "Cargando…"
    }

    private func loadSQLiteVersion() async {
        // Keep database work off the main actor (spec §13.1).
        let result = await Task.detached(priority: .utility) { () -> Result<String?, Error> in
            Result { try DatabaseDiagnostics.sqliteVersion() }
        }.value
        switch result {
        case .success(let version):
            sqliteVersion = version ?? "desconocida"
        case .failure(let error):
            sqliteError = error.localizedDescription
        }
    }
}

#Preview {
    AboutView()
}
