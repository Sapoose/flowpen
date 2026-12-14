import SwiftUI

@main
@MainActor
struct FlowPenApp: App {
    init() {
        if TestMode.isUITest {
            UITestSeeding.prepare()
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(Theme.Colors.accent)
        }
    }
}
