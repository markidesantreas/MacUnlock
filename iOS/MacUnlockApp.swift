import SwiftUI

@main struct MacUnlockApp: App {
    @State private var model = PhoneModel()
    var body: some Scene {
        WindowGroup { ContentView(model: model) }
    }
}
