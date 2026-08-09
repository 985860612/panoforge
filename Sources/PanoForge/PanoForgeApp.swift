import SwiftUI

@main
struct PanoForgeApp: App {
    var body: some Scene {
        WindowGroup("PanoForge") {
            ContentView()
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }
    }
}

