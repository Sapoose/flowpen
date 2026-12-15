import SwiftUI

/// Localized strings for the AI module live in `AI.xcstrings`.
enum AIL {
    static func t(_ key: String.LocalizationValue) -> String {
        String(localized: key, table: "AI")
    }

    /// "tr" or "en": the user's "Answer language" choice, or (auto) the app's current UI language,
    /// which follows the per-app language setting. Used for the API `lang`, TTS and dictation.
    static var answerLanguage: String {
        let choice = AIAnswerLanguage(rawValue: UserDefaults.standard.string(forKey: AIAnswerLanguage.storageKey) ?? "") ?? .auto
        switch choice {
        case .tr: return "tr"
        case .en: return "en"
        case .auto:
            let ui = Bundle.main.preferredLocalizations.first?.lowercased() ?? "en"
            return ui.hasPrefix("tr") ? "tr" : "en"
        }
    }
}

/// Stored answer-language preference (UserDefaults "aiAnswerLanguage").
enum AIAnswerLanguage: String, CaseIterable, Identifiable {
    case auto, tr, en
    static let storageKey = "aiAnswerLanguage"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return AIL.t("Same as app")
        case .tr: return "Türkçe"
        case .en: return "English"
        }
    }
}

/// Quick actions shown as chips next to an AI selection. Raw values are the worker's `mode` keys.
enum AIQuickAction: String, CaseIterable, Identifiable {
    case solve, hint, check, simple, method, similar, translate, summarize, custom
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .solve: return "list.number"
        case .hint: return "lightbulb"
        case .check: return "checkmark.seal"
        case .simple: return "face.smiling"
        case .method: return "arrow.triangle.branch"
        case .similar: return "square.on.square"
        case .translate: return "character.bubble"
        case .summarize: return "text.alignleft"
        case .custom: return "ellipsis.bubble"
        }
    }

    var label: String {
        switch self {
        case .solve: return AIL.t("Step-by-step")
        case .hint: return AIL.t("Hint")
        case .check: return AIL.t("Check my work")
        case .simple: return AIL.t("Explain simply")
        case .method: return AIL.t("Another method")
        case .similar: return AIL.t("Similar question")
        case .translate: return AIL.t("Translate / meaning")
        case .summarize: return AIL.t("Summarize")
        case .custom: return AIL.t("Ask…")
        }
    }

    /// English label always sent to the model (the model answers in `lang` anyway).
    var promptLabel: String {
        switch self {
        case .solve: return "Step-by-step solution"
        case .hint: return "Hint"
        case .check: return "Check my work"
        case .simple: return "Explain simply"
        case .method: return "Another method"
        case .similar: return "Similar question"
        case .translate: return "Translate / meaning"
        case .summarize: return "Summarize"
        case .custom: return "Question"
        }
    }

    static func from(_ mode: String?) -> AIQuickAction? { mode.flatMap { AIQuickAction(rawValue: $0) } }
}

/// Canned follow-ups under an answer.
enum AIFollowup: String, CaseIterable, Identifiable {
    case more, simpler, next, method
    var id: String { rawValue }

    var label: String {
        switch self {
        case .more: return AIL.t("Explain more")
        case .simpler: return AIL.t("Simpler")
        case .next: return AIL.t("Next step")
        case .method: return AIL.t("Another method")
        }
    }

    /// What is sent to the model as the follow-up question.
    var prompt: String {
        switch self {
        case .more: return "Explain that in more detail."
        case .simpler: return "Explain that more simply, please."
        case .next: return "What is the next step?"
        case .method: return "Show me another method for this."
        }
    }
}

/// Short display names for model tiers.
enum AIModelName {
    static func display(_ tier: String?) -> String? {
        switch tier {
        case "haiku": return "Haiku"
        case "sonnet": return "Sonnet"
        case "opus": return "Opus"
        default: return nil
        }
    }
}
