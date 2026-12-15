import SwiftUI

// v2 AI flow: selection reading, context-ranked actions, line-by-line check, thinking stages.

/// What the cheap pre-pass read in the selection (worker mode "read", a ```reading block).
struct AIReading: Equatable {
    enum Kind: String { case work, question, text, foreign, other }
    var text: String
    var kind: Kind
    /// Handwritten student lines seen in the selection.
    var lines: Int

    /// Parses `{"reading": "...", "kind": "...", "lines": n}` from a ```reading block (or bare JSON).
    static func parse(_ raw: String) -> AIReading? {
        var body = raw
        if let r = raw.range(of: "```reading") {
            body = String(raw[r.upperBound...])
            if let end = body.range(of: "```") { body = String(body[..<end.lowerBound]) }
        } else if let a = raw.firstIndex(of: "{"), let b = raw.lastIndex(of: "}"), a < b {
            body = String(raw[a...b])
        }
        guard let data = body.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let text = (obj["reading"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        let kind = Kind(rawValue: (obj["kind"] as? String ?? "").lowercased()) ?? .other
        let lines = (obj["lines"] as? NSNumber)?.intValue ?? 0
        return AIReading(text: String(text.prefix(140)), kind: kind, lines: max(0, lines))
    }
}

/// Orders quick actions for the selection: three main actions first (the first is the default).
enum AIActionRanking {
    static func ordered(for reading: AIReading?, isFullPage: Bool) -> (main: [AIQuickAction], rest: [AIQuickAction]) {
        let main: [AIQuickAction]
        switch reading?.kind {
        case .work?: main = [.check, .hint, .solve]
        case .question?: main = [.hint, .solve, .similar]
        case .text?: main = [.simple, .summarize, .translate]
        case .foreign?: main = [.translate, .simple, .summarize]
        case .other?: main = isFullPage ? [.summarize, .simple, .hint] : [.simple, .hint, .solve]
        case nil: main = isFullPage ? [.summarize, .hint, .solve] : [.hint, .solve, .check]
        }
        let rest = AIQuickAction.allCases.filter { $0 != .custom && !main.contains($0) }
        return (main, rest)
    }

    /// Tray headline, e.g. "I can see the question and your work. What should I do?"
    static func headline(for reading: AIReading?) -> String {
        switch reading?.kind {
        case .work?: return AIL.t("I can see the question and your work. What should I do?")
        case .question?: return AIL.t("I can see a question. What should I do?")
        case .text?, .foreign?: return AIL.t("I can see text. What should I do?")
        default: return AIL.t("What should I do with this selection?")
        }
    }
}

/// One line of a line-by-line check (```check block).
struct AICheckLine: Equatable {
    enum Status: String { case ok, missing, wrong }
    var index: Int
    var text: String
    var status: Status
    var reason: String
    /// Bounding box in the crop image, fractions 0…1 (origin top-left).
    var box: CGRect?
}

struct AICheckResult: Equatable {
    var summary: String
    var lines: [AICheckLine]

    /// Parses the first ```check block of an answer. Returns nil when absent or malformed.
    static func parse(_ md: String) -> AICheckResult? {
        guard let r = md.range(of: "```check") else { return nil }
        var body = String(md[r.upperBound...])
        guard let end = body.range(of: "```") else { return nil }
        body = String(body[..<end.lowerBound])
        guard let data = body.trimmingCharacters(in: .whitespacesAndNewlines).data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let arr = obj["lines"] as? [[String: Any]] else { return nil }
        var lines: [AICheckLine] = []
        for (i, l) in arr.prefix(30).enumerated() {
            let status = AICheckLine.Status(rawValue: (l["status"] as? String ?? "").lowercased()) ?? .missing
            var box: CGRect?
            if let b = l["box"] as? [NSNumber], b.count == 4 {
                let v = b.map { min(1, max(0, CGFloat($0.doubleValue))) }
                if v[2] > v[0], v[3] > v[1] { box = CGRect(x: v[0], y: v[1], width: v[2] - v[0], height: v[3] - v[1]) }
            }
            lines.append(AICheckLine(index: i + 1, text: l["text"] as? String ?? "", status: status,
                                     reason: l["reason"] as? String ?? "", box: box))
        }
        guard !lines.isEmpty else { return nil }
        return AICheckResult(summary: obj["summary"] as? String ?? "", lines: lines)
    }
}

/// A status pin next to a student's line on the page (from a line-by-line check).
struct AICheckPin: Identifiable, Equatable {
    var id: Int { index }
    var index: Int
    var status: AICheckLine.Status
    var pageID: UUID
    /// Line box in page overlay coordinates.
    var rect: CGRect
}

/// Real progress shown while waiting for the first token (no generic spinner text).
enum AIStage: Int, Equatable {
    case preparing   // rendering the crop + page images
    case sending     // request on its way
    case reading     // the model is reading (headers arrived, no text yet)
    case writing     // first token arrived

    var label: String {
        switch self {
        case .preparing: return AIL.t("Preparing the selection")
        case .sending: return AIL.t("Sending to the tutor")
        case .reading: return AIL.t("Reading the question")
        case .writing: return AIL.t("Writing the answer")
        }
    }
}

/// A one-shot JavaScript command for the answer web view (e.g. scroll to a checked line).
struct AIJSCommand: Equatable {
    var id: Int
    var js: String
}

/// Request to open the reply canvas, optionally for a specific guided step.
struct AIDrawRequest: Equatable {
    var id: Int
    var context: String?
}

/// Marks on assistant messages (stored in `AIMessage.mode`).
enum AIAnswerFlags {
    static let guided = "guided"
    static let second = "second"

    static func has(_ flag: String, _ mode: String?) -> Bool {
        (mode ?? "").split(separator: ",").contains { $0 == flag }
    }

    static func make(guided: Bool, second: Bool) -> String? {
        var parts: [String] = []
        if guided { parts.append(Self.guided) }
        if second { parts.append(Self.second) }
        return parts.isEmpty ? nil : parts.joined(separator: ",")
    }
}

/// Readable plain text for note cards: Markdown stripped, simple LaTeX turned into Unicode.
enum AIMathText {
    static func readable(_ md: String) -> String {
        var s = AIAnswerText.plain(md)
        let rules: [(String, String)] = [
            ("\\\\frac\\{([^{}]*)\\}\\{([^{}]*)\\}", "($1)/($2)"),
            ("\\\\sqrt\\{([^{}]*)\\}", "√($1)"),
            ("\\\\(cdot|times)", "·"), ("\\\\le(q)?", "≤"), ("\\\\ge(q)?", "≥"), ("\\\\neq", "≠"),
            ("\\\\Rightarrow|\\\\implies", "⇒"), ("\\\\to|\\\\rightarrow", "→"), ("\\\\pm", "±"),
            ("\\\\infty", "∞"), ("\\\\pi", "π"), ("\\\\alpha", "α"), ("\\\\beta", "β"), ("\\\\theta", "θ"),
            ("\\\\Delta", "Δ"), ("\\\\lambda", "λ"), ("\\\\in", "∈"),
            ("\\^\\{?2\\}?", "²"), ("\\^\\{?3\\}?", "³"), ("\\^\\{?n\\}?", "ⁿ"),
            ("_\\{?0\\}?", "₀"), ("_\\{?1\\}?", "₁"), ("_\\{?2\\}?", "₂"),
            ("\\\\(left|right|,|;|quad|qquad|text|mathrm)", ""), ("[{}]", "")
        ]
        for (p, r) in rules { s = s.replacingOccurrences(of: p, with: r, options: .regularExpression) }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
