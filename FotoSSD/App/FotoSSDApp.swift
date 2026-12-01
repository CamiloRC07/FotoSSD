import SwiftUI

@main
struct FotoSSDApp: App {
    @State private var destination: DestinationController
    @State private var photos: PhotoLibraryController
    @State private var copy: CopyController

    init() {
        let info = AppInfo.current()
        Log.ui.info("Launch \(info.displayName) \(info.version) (build \(info.build)), iOS \(info.systemVersion), execution mode: \(ExecutionMode.current.label)")

        let database: AppDatabase
        var databaseUnavailable = false
        do {
            database = try AppDatabase.openShared()
            Log.db.info("Database opened")
        } catch {
            Log.db.error("Could not open the database, using an in-memory one: \(error)")
            databaseUnavailable = true
            do {
                database = try AppDatabase.inMemory()
            } catch {
                // An in-memory SQLite database failing to open means the process is unusable.
                fatalError("In-memory database failed: \(error)")
            }
        }

        let destination = DestinationController(
            repository: DestinationRepository(database: database),
            databaseUnavailable: databaseUnavailable
        )
        let source = PhotoKitSource()
        let engine = CopyEngine(dependencies: JobDependencies(
            source: source,
            repository: JobRepository(database: database),
            appBuild: info.build
        ))
        _destination = State(initialValue: destination)
        _photos = State(initialValue: PhotoLibraryController(source: source))
        _copy = State(initialValue: CopyController(engine: engine, destination: destination))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(destination)
                .environment(photos)
                .environment(copy)
        }
    }
}
