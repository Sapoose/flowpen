import SwiftUI

/// User preferences shared by the editor and the AI layer (UserDefaults-backed).
@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    enum ModelTier: String, CaseIterable, Identifiable { case auto, haiku, sonnet, opus; var id: String { rawValue } }
    enum AnswerMode: String, CaseIterable, Identifiable { case panel, card; var id: String { rawValue } }
    enum ToolbarDock: String, CaseIterable, Identifiable { case top, left, right; var id: String { rawValue } }
    /// Editor top chrome: one solid bar (default) or the slim floating row.
    enum EditorChromeStyle: String, CaseIterable, Identifiable { case bar, floating; var id: String { rawValue } }

    /// Version of the AI permission text the user allowed (0 = not allowed). See `AIConsent`.
    @AppStorage(AIConsent.storageKey) var aiConsentVersion = 0 { willSet { objectWillChange.send() } }
    @AppStorage("modelTier") var modelTierRaw = ModelTier.auto.rawValue { willSet { objectWillChange.send() } }
    @AppStorage("answerMode") var answerModeRaw = AnswerMode.panel.rawValue { willSet { objectWillChange.send() } }
    @AppStorage("toolbarDock") var toolbarDockRaw = ToolbarDock.top.rawValue { willSet { objectWillChange.send() } }
    /// After a Pencil double-tap switches to the eraser, return to the previous tool when the Pencil lifts.
    @AppStorage("autoReturnToPen") var autoReturnToPen = true { willSet { objectWillChange.send() } }
    @AppStorage("speakAnswers") var speakAnswers = false { willSet { objectWillChange.send() } }
    /// Safety net: draw with the classic PencilKit canvas instead of FlowPen's ink engine.
    /// Ink is still stored in the canonical `.ink` format (converted on load / save).
    @AppStorage("useClassicInk") var useClassicInk = false { willSet { objectWillChange.send() } }
    @AppStorage("editorChromeStyle") var editorChromeStyleRaw = EditorChromeStyle.bar.rawValue { willSet { objectWillChange.send() } }
    var editorChromeStyle: EditorChromeStyle {
        get { EditorChromeStyle(rawValue: editorChromeStyleRaw) ?? .bar }
        set { editorChromeStyleRaw = newValue.rawValue }
    }

    var modelTier: ModelTier {
        get { ModelTier(rawValue: modelTierRaw) ?? .auto }
        set { modelTierRaw = newValue.rawValue }
    }
    var answerMode: AnswerMode {
        get { AnswerMode(rawValue: answerModeRaw) ?? .panel }
        set { answerModeRaw = newValue.rawValue }
    }
    var toolbarDock: ToolbarDock {
        get { ToolbarDock(rawValue: toolbarDockRaw) ?? .top }
        set { toolbarDockRaw = newValue.rawValue }
    }
}

/// Launch-argument switches used by UI tests on CI.
enum TestMode {
    /// `-uitest`: isolated temp library seeded with a sample notebook, finger drawing allowed, no onboarding.
    static var isUITest: Bool { ProcessInfo.processInfo.arguments.contains("-uitest") }
    /// `-ai-tier haiku|sonnet|opus`: force a model tier (keeps CI cheap).
    static var forcedTier: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-ai-tier"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    /// `-ai-consent granted|keep`: start with the AI permission given, or keep the stored answer.
    /// Without it, `-uitest` starts as a new user who was never asked.
    static var aiConsent: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-ai-consent"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
    /// `-ai-request-probe`: count the network requests really created, for the permission tests.
    static var probesRequests: Bool { isUITest && ProcessInfo.processInfo.arguments.contains("-ai-request-probe") }
}
