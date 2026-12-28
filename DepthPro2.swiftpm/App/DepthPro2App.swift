import SwiftUI

@main
struct DepthPro2App: App {
    @State private var state = AppState()
    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(state)
        }
    }
}
