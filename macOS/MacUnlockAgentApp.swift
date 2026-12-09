import SwiftUI
import UnlockKit

@main struct MacUnlockAgentApp: App {
    var body: some Scene {
        MenuBarExtra("MacUnlock", systemImage: "lock.open") {
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
    }
}
