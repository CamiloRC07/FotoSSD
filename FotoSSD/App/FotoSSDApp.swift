import SwiftUI

@main
struct FotoSSDApp: App {
    var body: some Scene {
        WindowGroup {
            // M0: a single diagnostics screen. Tabs (Albums, Queue, More) arrive in later milestones.
            AboutView()
        }
    }
}
