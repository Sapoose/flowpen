import SwiftUI

@main
struct FlowPenApp: App {
    var body: some Scene {
        WindowGroup {
            Text("FlowPen")
                .font(Theme.Font.display)
                .accessibilityIdentifier("bootLabel")
        }
    }
}
