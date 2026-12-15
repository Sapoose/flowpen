import SwiftUI
import Foundation

@main
@MainActor
struct FlowPenApp: App {
    /// "system" | "light" | "dark" — chosen in Settings › Appearance.
    @AppStorage("appearance") private var appearance = "system"

    init() {
        if TestMode.isUITest {
            UITestSeeding.prepare()
        }
    }

    private var colorScheme: ColorScheme? {
        if ProcessInfo.processInfo.arguments.contains("-dark") { return .dark }
        switch appearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(Theme.Colors.accent)
                .preferredColorScheme(colorScheme)
        }
    }
}
