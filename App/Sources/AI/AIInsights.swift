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

/// Quick actions for the selection. The order is fixed per selection type (part / full page) so
/// the tray never reorders under the finger; the reading pre-pass only picks which one to emphasize.
enum AIActionRanking {
    static func ordered(isFullPage: Bool) -> (main: [AIQuickAction], rest: [AIQuickAction]) {
        let main: [AIQuickAction] = isFullPage ? [.summarize, .hint, .solve] : [.hint, .solve, .check]
        let rest = AIQuickAction.allCases.filter { $0 != .custom && !main.contains($0) }
        return (main, rest)
    }

    /// Best action for what the pre-pass read (nil until it arrives → the first main action leads).
    static func recommended(for reading: AIReading?, isFullPage: Bool) -> AIQuickAction? {
        switch reading?.kind {
        case .work?: return .check
        case .question?: return .hint
        case .text?: return isFullPage ? .summarize : .simple
        case .foreign?: return .translate
        case .other?: return isFullPage ? .summarize : nil
        case nil: return nil
        }
    }

    /// Tray headline, e.g. "I can see the question and your work. What should I do?"
    static func headline(for reading: AIReading?) -> String {
        switch reading?.kind {
        case .work?: return AIL.a("I can see the question and your work. What should I do?")
        case .question?: return AIL.a("I can see a question. What should I do?")
        case .text?, .foreign?: return AIL.a("I can see text. What should I do?")
        default: return AIL.a("What should I do with this selection?")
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
        case .preparing: return AIL.a("Preparing the selection")
        case .sending: return AIL.a("Sending to the tutor")
        case .reading: return AIL.a("Reading the question")
        case .writing: return AIL.a("Writing the answer")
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

/// Readable plain text for note cards and the "I read" line: Markdown stripped, LaTeX turned
/// into Unicode (∫, dx/(x²√(9−x²)), ≤, θ…). Commands are matched as whole words (`\int` is never
/// read as `\in` + "t"), arguments are brace-balanced (nested \frac/\sqrt work at any depth), and
/// unknown commands and stray braces are dropped instead of leaking into the text.
enum AIMathText {
    static func readable(_ md: String) -> String {
        latex(AIAnswerText.plain(md))
    }

    /// LaTeX source (mixed with prose) → readable Unicode text.
    static func latex(_ s: String) -> String {
        guard s.contains(where: { "\\^_{}".contains($0) }) else { return s }
        var reader = AILaTeXReader(Array(s))
        var out = reader.sequence(inGroup: false)
        // Tidy spacing left behind by dropped commands (\left, \, …); keep line breaks.
        while out.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        out = out.replacingOccurrences(of: "( ", with: "(").replacingOccurrences(of: " )", with: ")")
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    #if DEBUG
    /// Self-check for `latex(_:)` (no unit-test target): returns the failing cases, empty when OK.
    static func selfCheckFailures() -> [String] {
        let cases: [(String, String)] = [
            ("\\int \\frac{dx}{x^2\\sqrt{9-x^2}}", "∫ dx/(x²√(9-x²))"),
            ("\\left( \\frac{1}{2} \\right)", "(1/2)"),
            ("\\left. f \\right|_{0}^{1}", "f |₀¹"),
            ("a \\le b \\leq c \\ge d", "a ≤ b ≤ c ≥ d"),
            ("\\in \\int \\to \\top", "∈ ∫ → ⊤"),
            ("\\theta \\cdot \\pi \\times 2", "θ · π × 2"),
            ("x^{2x} + e^{-1}", "x²ˣ + e⁻¹"),
            ("\\frac{\\frac{1}{x}}{\\sqrt{x+1}}", "(1/x)/√(x+1)"),
            ("\\sqrt[3]{8} + \\sqrt{2}", "∛8 + √2"),
            ("\\frac12", "1/2"),
            ("90^\\circ", "90°"),
            ("\\sum_{i=1}^{n} i", "∑ᵢ₌₁ⁿ i"),
            ("\\lim_{x \\to 0} \\frac{\\sin x}{x}", "lim x → 0 (sin x)/x"),
            ("\\mathbb{R} \\text{ and } \\unknowncmd{y}", "ℝ and y"),
            ("stray } brace {", "stray brace"),
            ("Soru 3(g): türev al", "Soru 3(g): türev al")
        ]
        return cases.compactMap { input, expected in
            let got = latex(input)
            return got == expected ? nil : "\(input) → \(got) (expected \(expected))"
        }
    }
    #endif
}

/// Brace-balanced reader behind `AIMathText.latex`.
private struct AILaTeXReader {
    let c: [Character]
    var i = 0
    var depth = 0

    init(_ chars: [Character]) { c = chars }

    /// Reads until the end, or (inGroup) until the matching "}" (consumed).
    mutating func sequence(inGroup: Bool) -> String {
        var out = ""
        while i < c.count {
            let ch = c[i]
            switch ch {
            case "}":
                i += 1
                if inGroup { return out }          // closes our group; a stray "}" is dropped
            case "{":
                i += 1
                out += group()
            case "\\":
                out += command()
            case "^", "_":
                i += 1
                out += script(ch == "^", after: out)
            default:
                out.append(ch)
                i += 1
            }
        }
        return out
    }

    /// Contents of a "{…}" group whose "{" was just consumed.
    private mutating func group() -> String {
        guard depth < 48 else { return "" }        // pathological nesting: drop the brace
        depth += 1
        defer { depth -= 1 }
        return sequence(inGroup: true)
    }

    private mutating func skipSpaces() {
        while i < c.count, c[i] == " " { i += 1 }
    }

    /// One argument: a braced group, a single command, or a single character.
    private mutating func argument() -> String {
        skipSpaces()
        guard i < c.count else { return "" }
        switch c[i] {
        case "{": i += 1; return group()
        case "\\": return command()
        case "}": return ""                        // missing argument: leave the "}" to the caller
        default:
            let ch = c[i]
            i += 1
            return String(ch)
        }
    }

    private mutating func command() -> String {
        i += 1                                     // the backslash
        guard i < c.count else { return "" }
        var name = ""
        while i < c.count, c[i].isASCII, c[i].isLetter { name.append(c[i]); i += 1 }
        if name.isEmpty {
            let ch = c[i]
            i += 1
            switch ch {
            case ",", ";", ":", ">", " ", "\\": return " "
            case "!": return ""
            case "|": return "‖"
            default: return String(ch)            // \{ \} \% \$ \& \# \_ …
            }
        }
        if let symbol = Self.symbols[name] { return symbol }
        switch name {
        case "frac", "dfrac", "tfrac", "cfrac":
            let a = argument(), b = argument()
            return Self.wrap(a) + "/" + Self.wrap(b)
        case "binom", "dbinom", "tbinom":
            let a = argument(), b = argument()
            return "C(\(a), \(b))"
        case "sqrt":
            skipSpaces()
            var index = ""
            if i < c.count, c[i] == "[" {
                i += 1
                while i < c.count, c[i] != "]" {
                    if c[i] == "\\" { index += command() } else { index.append(c[i]); i += 1 }
                }
                if i < c.count { i += 1 }
            }
            let a = argument()
            let root: String
            switch index.trimmingCharacters(in: .whitespaces) {
            case "": root = "√"
            case "3": root = "∛"
            case "4": root = "∜"
            case let n: root = (Self.mapped(n, Self.superscripts) ?? "(\(n))") + "√"
            }
            return root + (Self.isSimple(a) ? a : "(\(a))")
        case "left", "right", "middle", "big", "Big", "bigg", "Bigg",
             "bigl", "bigr", "Bigl", "Bigr", "biggl", "biggr", "Biggl", "Biggr":
            skipSpaces()
            if i < c.count, c[i] == "." { i += 1 }  // \left. / \right. are invisible
            return ""
        case "mathbb":
            let a = argument()
            return String(a.map { Self.blackboard[$0] ?? $0 })
        case "begin", "end":
            _ = argument()
            return " "
        default:
            // \text{…}, \mathrm{…}, \vec{…}, \overline{…}… keep the content; other unknown
            // commands are dropped (never leak "\foo" into the text).
            return Self.keepArgument.contains(name) ? argument() : ""
        }
    }

    /// "^…" / "_…": Unicode super/subscripts when every character has one.
    private mutating func script(_ sup: Bool, after out: String) -> String {
        let a = argument()
        guard !a.isEmpty else { return sup ? "^" : "_" }
        if sup && (a == "∘" || a == "°") { return "°" }
        if sup && a.allSatisfy({ $0 == "′" }) { return a }
        if let m = Self.mapped(a, sup ? Self.superscripts : Self.subscripts) { return m }
        if !sup, Self.limitOperators.contains(where: { out.hasSuffix($0) }) { return " \(a) " }
        if a.count == 1 { return (sup ? "^" : "_") + a }
        return (sup ? "^(" : "_(") + a + ")"
    }

    private static func mapped(_ s: String, _ table: [Character: Character]) -> String? {
        var r = ""
        for ch in s {
            guard let m = table[ch] else { return nil }
            r.append(m)
        }
        return r.isEmpty ? nil : r
    }

    private static func isSimple(_ s: String) -> Bool {
        s.count <= 1 || s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." }
    }

    private static func wrap(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        return isSimple(t) || isEnclosed(t) || ("√∛∜".contains(t.first ?? " ") && isEnclosed(String(t.dropFirst())))
            ? t : "(\(t))"
    }

    /// "(…)" where the first "(" closes at the very end.
    private static func isEnclosed(_ s: String) -> Bool {
        guard s.first == "(", s.last == ")" else { return false }
        var depth = 0
        for (k, ch) in s.enumerated() {
            if ch == "(" { depth += 1 } else if ch == ")" { depth -= 1 }
            if depth == 0 && k < s.count - 1 { return false }
        }
        return depth == 0
    }

    private static let limitOperators = ["lim", "max", "min", "sup", "inf"]

    private static let keepArgument: Set<String> = [
        "text", "textrm", "textbf", "textit", "textsf", "texttt", "emph", "mbox", "operatorname",
        "mathrm", "mathbf", "mathit", "mathsf", "mathtt", "mathcal", "mathfrak", "boldsymbol", "bm",
        "vec", "hat", "widehat", "bar", "overline", "underline", "tilde", "widetilde", "dot", "ddot",
        "overrightarrow", "overleftarrow", "boxed", "color", "displaylimits"
    ]

    private static let symbols: [String: String] = {
        var m: [String: String] = [
            // Greek
            "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε",
            "zeta": "ζ", "eta": "η", "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ",
            "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π", "varpi": "ϖ", "rho": "ρ",
            "sigma": "σ", "varsigma": "ς", "tau": "τ", "upsilon": "υ", "phi": "φ", "varphi": "φ",
            "chi": "χ", "psi": "ψ", "omega": "ω",
            "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π",
            "Sigma": "Σ", "Upsilon": "Υ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
            // Big operators
            "int": "∫", "iint": "∬", "iiint": "∭", "oint": "∮", "sum": "∑", "prod": "∏",
            "bigcup": "⋃", "bigcap": "⋂",
            // Relations and arithmetic
            "cdot": "·", "cdotp": "·", "times": "×", "div": "÷", "pm": "±", "mp": "∓", "ast": "∗",
            "star": "⋆", "circ": "∘", "bullet": "•", "le": "≤", "leq": "≤", "leqslant": "≤",
            "ge": "≥", "geq": "≥", "geqslant": "≥", "ne": "≠", "neq": "≠", "approx": "≈",
            "equiv": "≡", "sim": "∼", "simeq": "≃", "cong": "≅", "propto": "∝", "ll": "≪", "gg": "≫",
            // Arrows and logic
            "to": "→", "rightarrow": "→", "longrightarrow": "→", "leftarrow": "←", "gets": "←",
            "longleftarrow": "←", "leftrightarrow": "↔", "Rightarrow": "⇒", "Longrightarrow": "⇒",
            "implies": "⇒", "Leftarrow": "⇐", "Longleftarrow": "⇐", "impliedby": "⇐",
            "Leftrightarrow": "⇔", "Longleftrightarrow": "⇔", "iff": "⇔", "mapsto": "↦",
            "uparrow": "↑", "downarrow": "↓", "forall": "∀", "exists": "∃", "nexists": "∄",
            "neg": "¬", "lnot": "¬", "land": "∧", "wedge": "∧", "lor": "∨", "vee": "∨",
            "therefore": "∴", "because": "∵",
            // Sets
            "in": "∈", "notin": "∉", "ni": "∋", "subset": "⊂", "subseteq": "⊆", "supset": "⊃",
            "supseteq": "⊇", "cup": "∪", "cap": "∩", "setminus": "∖", "emptyset": "∅", "varnothing": "∅",
            // Misc
            "infty": "∞", "partial": "∂", "nabla": "∇", "degree": "°", "prime": "′", "angle": "∠",
            "perp": "⊥", "top": "⊤", "bot": "⊥", "parallel": "∥", "triangle": "△", "ell": "ℓ",
            "hbar": "ℏ", "Re": "ℜ", "Im": "ℑ", "aleph": "ℵ",
            "ldots": "…", "dots": "…", "dotsc": "…", "dotsb": "…", "cdots": "⋯", "vdots": "⋮",
            "ddots": "⋱", "langle": "⟨", "rangle": "⟩", "lfloor": "⌊", "rfloor": "⌋",
            "lceil": "⌈", "rceil": "⌉", "vert": "|", "lvert": "|", "rvert": "|", "mid": "|",
            "Vert": "‖", "lVert": "‖", "rVert": "‖", "lbrace": "{", "rbrace": "}", "colon": ":",
            "backslash": "\\", "quad": " ", "qquad": " ", "enspace": " ", "thinspace": " ",
            "displaystyle": "", "textstyle": "", "scriptstyle": "", "limits": "", "nolimits": "",
            "nonumber": "", "notag": "", "mod": " mod ", "bmod": " mod "
        ]
        for f in ["sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh",
                  "cosh", "tanh", "coth", "ln", "log", "lg", "exp", "lim", "max", "min", "sup", "inf",
                  "det", "deg", "gcd", "arg", "dim", "ker"] { m[f] = f }
        return m
    }()

    private static let superscripts: [Character: Character] = [
        "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴", "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸",
        "9": "⁹", "+": "⁺", "-": "⁻", "−": "⁻", "=": "⁼", "(": "⁽", ")": "⁾", "n": "ⁿ", "i": "ⁱ",
        "x": "ˣ", "y": "ʸ", "a": "ᵃ", "b": "ᵇ", "c": "ᶜ", "d": "ᵈ", "e": "ᵉ", "k": "ᵏ", "m": "ᵐ",
        "t": "ᵗ", "T": "ᵀ"
    ]

    private static let subscripts: [Character: Character] = [
        "0": "₀", "1": "₁", "2": "₂", "3": "₃", "4": "₄", "5": "₅", "6": "₆", "7": "₇", "8": "₈",
        "9": "₉", "+": "₊", "-": "₋", "−": "₋", "=": "₌", "(": "₍", ")": "₎", "a": "ₐ", "e": "ₑ",
        "o": "ₒ", "x": "ₓ", "h": "ₕ", "k": "ₖ", "l": "ₗ", "m": "ₘ", "n": "ₙ", "p": "ₚ", "s": "ₛ",
        "t": "ₜ", "i": "ᵢ", "j": "ⱼ", "r": "ᵣ", "u": "ᵤ", "v": "ᵥ"
    ]

    private static let blackboard: [Character: Character] = [
        "R": "ℝ", "N": "ℕ", "Z": "ℤ", "Q": "ℚ", "C": "ℂ", "P": "ℙ"
    ]
}
