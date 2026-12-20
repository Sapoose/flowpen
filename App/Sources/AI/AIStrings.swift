import SwiftUI

/// Localized strings for the AI module live in `AI.xcstrings`.
enum AIL {
    static func t(_ key: String.LocalizationValue) -> String {
        String(localized: key, table: "AI")
    }

    /// Plain (non-interpolated) AI strings in the AI *answer* language, so quick actions and
    /// follow-ups read in Turkish when the user picks Turkish answers even on an English iPad.
    static func a(_ key: String) -> String {
        let code = answerLanguage
        for name in [code, code == "en" ? "Base" : code] {
            if let path = Bundle.main.path(forResource: name, ofType: "lproj"),
               let b = Bundle(path: path) {
                let v = b.localizedString(forKey: key, value: nil, table: "AI")
                if v != key || code == "en" { return v }
            }
        }
        return code == "en" ? key : String(localized: String.LocalizationValue(key), table: "AI")
    }

    /// Interpolated AI strings in the answer language. `format` is the catalog key
    /// (e.g. "%lld left"); arguments are formatted with the answer-language locale.
    static func af(_ format: String, _ args: CVarArg...) -> String {
        String(format: a(format), locale: Locale(identifier: answerLanguage), arguments: args)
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
        case .solve: return AIL.a("Step-by-step")
        case .hint: return AIL.a("Hint")
        case .check: return AIL.a("Check my work")
        case .simple: return AIL.a("Explain simply")
        case .method: return AIL.a("Another method")
        case .similar: return AIL.a("Similar question")
        case .translate: return AIL.a("Translate / meaning")
        case .summarize: return AIL.a("Summarize")
        case .custom: return AIL.a("Ask…")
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
    // Fixed pedagogical intents shown after the model's own "NEXT" suggestions.
    case why, similar, simpler, more
    var id: String { rawValue }

    var label: String {
        switch self {
        case .why: return AIL.a("Why?")
        case .similar: return AIL.a("Similar question")
        case .simpler: return AIL.a("Simpler")
        case .more: return AIL.a("Explain more")
        }
    }

    /// What is sent to the model as the follow-up question.
    var prompt: String {
        switch self {
        case .why: return "Why does that work? Explain the reasoning behind it."
        case .similar: return "Give me one similar practice question; put the answer under a heading so I can try first."
        case .simpler: return "Explain that more simply, please."
        case .more: return "Explain that in more detail."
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

/// Plain-text form of an answer for the clipboard: Markdown syntax removed, structure kept
/// (numbered steps, bullets as "•", display math on its own line), LaTeX source left readable.
enum AIAnswerText {
    /// Removes the trailing ```followups block the model appends and returns its questions
    /// (2-3 strings). Tolerates a missing closing fence or a malformed array.
    static func extractFollowups(_ md: String) -> (text: String, followups: [String]) {
        guard let start = md.range(of: "```followups") else { return (md, []) }
        let after = md[start.upperBound...]
        let bodyEnd = after.range(of: "```")
        let body = bodyEnd.map { String(after[..<$0.lowerBound]) } ?? String(after)
        var rest = String(md[..<start.lowerBound])
        if let e = bodyEnd { rest += after[e.upperBound...] }
        var items: [String] = []
        if let data = body.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [Any] {
            items = arr.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        return (rest.trimmingCharacters(in: .whitespacesAndNewlines), Array(items.prefix(3)))
    }

    static func plain(_ md: String) -> String {
        var s = md.replacingOccurrences(of: "\r\n", with: "\n")
        let rules: [(String, String)] = [
            ("```graph[\\s\\S]*?```\\n?", ""),                 // graph JSON is not text
            ("```check[\\s\\S]*?```\\n?", ""),                 // line-check JSON is not text
            ("(?m)^[ \\t]*```[^\\n]*\\n", ""),                   // code fences (keep code)
            ("(?m)^[ \\t]*```[ \\t]*$", ""),
            ("\\$\\$\\s*([\\s\\S]+?)\\s*\\$\\$", "\n    $1\n"),   // display math: own indented line
            ("\\\\\\[\\s*([\\s\\S]+?)\\s*\\\\\\]", "\n    $1\n"),
            ("\\\\\\((.+?)\\\\\\)", "$1"),
            ("(?<![\\\\$])\\$([^$\\n]+?)\\$", "$1"),           // inline math
            ("(?m)^#{1,6}\\s*", ""),                            // headings
            ("\\*\\*(.+?)\\*\\*", "$1"), ("__(.+?)__", "$1"),
            ("(?<![\\w*])\\*(?!\\s)(.+?)(?<!\\s)\\*(?![\\w*])", "$1"),
            ("`([^`]+)`", "$1"),
            ("(?m)^([ \\t]*)[-*+]\\s+", "$1• "),                  // bullets
            ("(?m)^>\\s?(\\[![A-Za-z]+\\]\\s*)?", ""),           // quotes / alerts
            ("\\[([^\\]]+)\\]\\((https?://[^)]+)\\)", "$1 ($2)"),
            ("(?m)^\\|?[ \\t:|-]+\\|[ \\t:|-]*$\\n?", ""),       // table separator rows
            ("\\n{3,}", "\n\n")
        ]
        for (pattern, repl) in rules {
            s = s.replacingOccurrences(of: pattern, with: repl, options: .regularExpression)
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
