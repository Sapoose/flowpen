import SwiftUI

@main
struct FlowPenApp: App {
    var body: some Scene {
        WindowGroup {
            Text("FlowPen")
                .font(.largeTitle)
                .accessibilityIdentifier("bootLabel")
        }
    }
}
