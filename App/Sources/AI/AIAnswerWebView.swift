import SwiftUI
import WebKit

/// A finished turn shown by the renderer.
struct AIRenderTurn: Equatable {
    var role: String   // "user" | "assistant"
    var text: String
    /// Data-URL thumbnail of a handwritten reply (user turns).
    var image: String? = nil
    /// "21:04"
    var time: String? = nil
    /// Model tier that wrote an assistant turn.
    var model: String? = nil
    /// Guided ("Try first") answer: steps reveal one by one.
    var guided = false
    /// Stable key for the reveal state (thread + question index).
    var key: String? = nil
}

/// The in-progress (or failed) answer.
struct AIRenderLive: Equatable {
    var markdown: String
    var streaming: Bool
    var dim: Bool
    var question: String?
    var questionImage: String? = nil
    var guided = false
    var key: String? = nil
    var model: String? = nil
    var time: String? = nil
}

/// Messages from the answer page that the answer surface acts on.
enum AIWebEvent {
    case quote(String)
    case note(title: String, markdown: String)
    case drawStep(String)
}

// MARK: - Warm web view pool

/// Receives messages from answer.html and forwards them to whichever coordinator currently owns
/// the web view. Also the navigation delegate: only the bundled page may load.
@MainActor
final class AIWebHost: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    weak var coordinator: AIAnswerWebView.Coordinator?
    private(set) var ready = false

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        if type == "ready" { ready = true }
        coordinator?.handle(type: type, body: body)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(navigationAction.request.url?.isFileURL == true ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        ready = false
        coordinator?.didReset()
        webView.reload()
    }
}

/// Keeps one preloaded answer web view so the first answer opens instantly, and recycles the
/// web view when an answer surface goes away.
@MainActor
enum AIWebPool {
    private static let processPool = WKProcessPool()
    private static var idle: (WKWebView, AIWebHost)?

    /// Call when the editor opens (AIController does this when `provider` is set).
    static func warm() {
        guard idle == nil else { return }
        idle = make()
    }

    static func take() -> (WKWebView, AIWebHost) {
        if let pair = idle {
            idle = nil
            return pair
        }
        return make()
    }

    static func recycle(_ web: WKWebView, host: AIWebHost) {
        host.coordinator = nil
        web.removeFromSuperview()
        guard idle == nil, host.ready else { return }
        web.evaluateJavaScript("setThread([]);__fpRenderNow('', {});setCompact(false);scrollToBottom();",
                               completionHandler: nil)
        idle = (web, host)
    }

    static func drain() { idle = nil }

    private static func make() -> (WKWebView, AIWebHost) {
        let host = AIWebHost()
        let config = WKWebViewConfiguration()
        config.processPool = processPool
        let controller = WKUserContentController()
        controller.add(WeakScriptHandler(host), name: "fp")
        config.userContentController = controller
        config.dataDetectorTypes = []

        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 400), configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.alwaysBounceHorizontal = false
        web.scrollView.showsHorizontalScrollIndicator = false
        web.navigationDelegate = host
        web.allowsLinkPreview = false
        web.accessibilityIdentifier = "aiAnswer"
        if #available(iOS 16.4, *) { web.isInspectable = TestMode.isUITest }

        if let folder = Bundle.main.url(forResource: "Web", withExtension: nil) {
            // Read access to the bundle root (not just Web/) so answer.css can load the bundled
            // Fraunces face at ../Fraunces72ptSoft-SemiBold.ttf. Navigation stays file-only.
            web.loadFileURL(folder.appendingPathComponent("answer.html"),
                            allowingReadAccessTo: Bundle.main.resourceURL ?? folder)
        }
        return (web, host)
    }
}

// MARK: - Representable

/// WKWebView running `Web/answer.html` (marked + KaTeX + canvas plotter, incremental rendering).
/// Self-scrolling. Pass `contentHeight` only when the container sizes to content (floating card).
struct AIAnswerWebView: UIViewRepresentable {
    var history: [AIRenderTurn]
    var live: AIRenderLive
    var compact: Bool
    var contentHeight: Binding<CGFloat>?
    /// Student tapped "Ask about this" on a text selection inside the answer.
    var onQuote: ((String) -> Void)? = nil
    /// Notes / guided-step actions from the page.
    var onEvent: ((AIWebEvent) -> Void)? = nil
    /// Selection crop (data URL) + aspect, for check-line ink snippets.
    var crop: (url: String, aspect: CGFloat)? = nil
    /// One-shot JavaScript command (deduplicated by id).
    var command: AIJSCommand? = nil

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let (web, host) = AIWebPool.take()
        context.coordinator.attach(web: web, host: host)
        context.coordinator.height = contentHeight
        context.coordinator.onQuote = onQuote
        context.coordinator.onEvent = onEvent
        context.coordinator.crop = crop
        context.coordinator.command = command
        context.coordinator.update(history: history, live: live, compact: compact)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.height = contentHeight
        context.coordinator.onQuote = onQuote
        context.coordinator.onEvent = onEvent
        context.coordinator.crop = crop
        context.coordinator.command = command
        context.coordinator.update(history: history, live: live, compact: compact)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        coordinator.detach()
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject {
        weak var web: WKWebView?
        private var host: AIWebHost?
        var height: Binding<CGFloat>?
        var onQuote: ((String) -> Void)?
        var onEvent: ((AIWebEvent) -> Void)?
        var crop: (url: String, aspect: CGFloat)?
        var command: AIJSCommand?
        private var sentCropURL: String?
        private var sentCommandID: Int?
        private var sentHistory: [AIRenderTurn]?
        private var sentLive: AIRenderLive?
        private var sentCompact: Bool?
        private var labelsSent = false
        private var pendingHistory: [AIRenderTurn] = []
        private var pendingLive = AIRenderLive(markdown: "", streaming: false, dim: false, question: nil)
        private var pendingCompact = false

        func attach(web: WKWebView, host: AIWebHost) {
            self.web = web
            self.host = host
            host.coordinator = self
        }

        func detach() {
            guard let web, let host else { return }
            AIWebPool.recycle(web, host: host)
            self.web = nil
            self.host = nil
        }

        func didReset() {
            sentHistory = nil; sentLive = nil; sentCompact = nil; labelsSent = false; sentCropURL = nil
        }

        func update(history: [AIRenderTurn], live: AIRenderLive, compact: Bool) {
            pendingHistory = history
            pendingLive = live
            pendingCompact = compact
            flush()
        }

        private func flush() {
            guard let web, host?.ready == true else { return }
            var js = ""
            if !labelsSent {
                labelsSent = true
                js += "setLabels(\(Self.json(Self.labels)));setTheme(\(Self.json(Self.themePayload())));"
            }
            if sentCompact != pendingCompact {
                // forceHeight: a reused web view must report its height again (card sizing).
                js += "setCompact(\(pendingCompact ? "true" : "false"));forceHeight();"
                sentCompact = pendingCompact
            }
            if let c = crop, c.url != sentCropURL {
                js += "setCrop(\(Self.json(c.url)), \(Double(c.aspect)));"
                sentCropURL = c.url
            }
            if sentHistory != pendingHistory {
                let arr: [[String: Any]] = pendingHistory.map { t in
                    var d: [String: Any] = ["role": t.role, "text": t.text]
                    if let img = t.image { d["image"] = img }
                    if let v = t.time { d["time"] = v }
                    if let v = t.model { d["model"] = v }
                    if t.guided { d["guided"] = true }
                    if let v = t.key { d["key"] = v }
                    return d
                }
                js += "setThread(\(Self.json(arr)));"
                sentHistory = pendingHistory
            }
            if sentLive != pendingLive {
                var opts: [String: Any] = ["streaming": pendingLive.streaming, "dim": pendingLive.dim]
                if let q = pendingLive.question { opts["question"] = q }
                if let img = pendingLive.questionImage { opts["questionImage"] = img }
                if pendingLive.guided { opts["guided"] = true }
                if let v = pendingLive.key { opts["key"] = v }
                if let v = pendingLive.model { opts["model"] = v }
                if let v = pendingLive.time { opts["time"] = v }
                js += "render(\(Self.json(pendingLive.markdown)), \(Self.json(opts)));"
                sentLive = pendingLive
            }
            if let c = command, c.id != sentCommandID {
                sentCommandID = c.id
                js += c.js + ";"
            }
            if !js.isEmpty { web.evaluateJavaScript(js, completionHandler: nil) }
        }

        func handle(type: String, body: [String: Any]) {
            switch type {
            case "ready":
                didReset()
                flush()
            case "height":
                guard let height, let v = (body["value"] as? NSNumber)?.doubleValue else { return }
                let h = CGFloat(v)
                if abs(height.wrappedValue - h) > 8 { height.wrappedValue = h }
            case "quote":
                if let text = body["text"] as? String { onQuote?(text) }
            case "note":
                let md = body["markdown"] as? String ?? ""
                if !md.isEmpty { onEvent?(.note(title: body["title"] as? String ?? "", markdown: md)) }
            case "drawStep":
                onEvent?(.drawStep(body["text"] as? String ?? ""))
            case "link":
                if let s = body["url"] as? String, let url = URL(string: s),
                   ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    UIApplication.shared.open(url)
                }
            default:
                break
            }
        }

        // MARK: Payloads

        static func json(_ value: Any) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
                  let s = String(data: data, encoding: .utf8) else { return "null" }
            return s
        }

        static var labels: [String: String] {
            // Labels inside the answer follow the answer language.
            ["newBelow": AIL.a("New"),
             "askAboutThis": AIL.a("Ask about this"),
             "graphPending": AIL.a("Drawing graph…"),
             "graphInvalid": AIL.a("This graph could not be drawn."),
             "graph": AIL.a("Graph"),
             "youAsked": AIL.a("You"),
             "checking": AIL.a("Checking your lines…"),
             "yourLines": AIL.a("Your lines"),
             "correct": AIL.a("correct"),
             "missing": AIL.a("missing"),
             "wrong": AIL.a("wrong"),
             "checkThis": AIL.a("Check this"),
             "yes": AIL.a("Yes"),
             "noFix": AIL.a("No, fix it"),
             "writeIt": AIL.a("I'll write it"),
             "smallHint": AIL.a("Small hint"),
             "show": AIL.a("Show"),
             "unlocksAfter": AIL.a("Unlocks after step {n}"),
             "answerLabel": AIL.a("Answer"),
             "hiddenAnswer": AIL.a("Hidden — finish first"),
             "noteOnPage": AIL.a("Note on page"),
             "firstAnswer": AIL.a("First answer"),
             "steps": AIL.a("steps"),
             "open": AIL.a("Open"),
             "close": AIL.a("Close"),
             "finalAnswerNote": AIL.a("Final answer"),
             "stepWord": AIL.a("Step"),
             "hint": AIL.a("Hint"),
             "note": AIL.a("Note"),
             "warning": AIL.a("Watch out"),
             // Sets <html lang> so uppercase eyebrows follow Turkish casing (i → İ).
             "lang": AIL.answerLanguage]
        }

        /// Theme.swift tokens resolved for light and dark, as CSS custom properties.
        static func themePayload() -> [String: [String: String]] {
            let tokens: [(String, Color)] = [
                ("--text-primary", Theme.Colors.textPrimary),
                ("--text-secondary", Theme.Colors.textSecondary),
                ("--text-tertiary", Theme.Colors.textTertiary),
                ("--accent", Theme.Colors.aiLine),
                ("--accent-soft", Theme.Colors.aiSoft),
                ("--ai", Theme.Colors.ai),
                ("--surface", Theme.Colors.surface),
                ("--surface-sunken", Theme.Colors.surfaceSunken),
                ("--code-bg", Theme.Colors.surfaceSunken),
                ("--stroke", Theme.Colors.rule),
                ("--rule-soft", Theme.Colors.ruleSoft),
                ("--rule-strong", Theme.Colors.ruleStrong),
                ("--warning", Theme.Colors.warning),
                ("--success", Theme.Colors.success),
                ("--danger", Theme.Colors.danger),
                ("--series-2", Theme.Colors.textSecondary),
                ("--series-3", Theme.Colors.success),
                ("--series-4", Theme.Colors.warning)
            ]
            func resolve(_ style: UIUserInterfaceStyle) -> [String: String] {
                let traits = UITraitCollection(userInterfaceStyle: style)
                var out: [String: String] = [:]
                for (k, c) in tokens { if let v = css(UIColor(c).resolvedColor(with: traits)) { out[k] = v } }
                return out
            }
            return ["light": resolve(.light), "dark": resolve(.dark)]
        }

        static func css(_ color: UIColor) -> String? {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
            func c(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
            return String(format: "rgba(%d, %d, %d, %.3f)", c(r), c(g), c(b), Double(a))
        }
    }
}

/// Breaks the WKUserContentController → handler retain cycle.
@MainActor
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}
