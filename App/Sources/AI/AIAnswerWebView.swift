import SwiftUI
import WebKit

/// A finished turn shown by the renderer.
struct AIRenderTurn: Equatable {
    var role: String   // "user" | "assistant"
    var text: String
}

/// The in-progress (or failed) answer.
struct AIRenderLive: Equatable {
    var markdown: String
    var streaming: Bool
    var dim: Bool
    var question: String?
}

/// WKWebView running `Web/answer.html` (marked + KaTeX + canvas plotter). Self-scrolling;
/// reports its content height so the floating card can size to fit.
struct AIAnswerWebView: UIViewRepresentable {
    var history: [AIRenderTurn]
    var live: AIRenderLive
    var compact: Bool
    @Binding var contentHeight: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(height: $contentHeight) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let controller = WKUserContentController()
        controller.add(WeakScriptHandler(context.coordinator), name: "fp")
        config.userContentController = controller
        config.dataDetectorTypes = []
        config.suppressesIncrementalRendering = false

        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = .clear
        web.scrollView.backgroundColor = .clear
        web.scrollView.contentInsetAdjustmentBehavior = .never
        web.scrollView.alwaysBounceHorizontal = false
        web.scrollView.showsHorizontalScrollIndicator = false
        web.navigationDelegate = context.coordinator
        web.allowsLinkPreview = false
        web.accessibilityIdentifier = "aiAnswer"
        if #available(iOS 16.4, *) { web.isInspectable = TestMode.isUITest }
        context.coordinator.web = web

        if let folder = Bundle.main.url(forResource: "Web", withExtension: nil) {
            let page = folder.appendingPathComponent("answer.html")
            web.loadFileURL(page, allowingReadAccessTo: folder)
        }
        context.coordinator.update(history: history, live: live, compact: compact)
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        context.coordinator.height = $contentHeight
        context.coordinator.update(history: history, live: live, compact: compact)
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "fp")
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var web: WKWebView?
        var height: Binding<CGFloat>
        private var ready = false
        private var sentHistory: [AIRenderTurn]?
        private var sentLive: AIRenderLive?
        private var sentCompact: Bool?
        private var pendingHistory: [AIRenderTurn] = []
        private var pendingLive = AIRenderLive(markdown: "", streaming: false, dim: false, question: nil)
        private var pendingCompact = false

        init(height: Binding<CGFloat>) { self.height = height }

        func update(history: [AIRenderTurn], live: AIRenderLive, compact: Bool) {
            pendingHistory = history
            pendingLive = live
            pendingCompact = compact
            flush()
        }

        private func flush() {
            guard ready, let web else { return }
            var js = ""
            if sentCompact != pendingCompact {
                js += "setCompact(\(pendingCompact ? "true" : "false"));"
                sentCompact = pendingCompact
            }
            if sentHistory != pendingHistory {
                let arr = pendingHistory.map { ["role": $0.role, "text": $0.text] }
                js += "setThread(\(Self.json(arr)));"
                sentHistory = pendingHistory
            }
            if sentLive != pendingLive {
                var opts: [String: Any] = ["streaming": pendingLive.streaming, "dim": pendingLive.dim]
                if let q = pendingLive.question { opts["question"] = q }
                js += "render(\(Self.json(pendingLive.markdown)), \(Self.json(opts)));"
                sentLive = pendingLive
            }
            if !js.isEmpty { web.evaluateJavaScript(js, completionHandler: nil) }
        }

        static func json(_ value: Any) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
                  let s = String(data: data, encoding: .utf8) else { return "null" }
            return s
        }

        private func sendLabels() {
            let labels = ["newBelow": AIL.t("New"),
                          "graphPending": AIL.t("Drawing graph…"),
                          "graphInvalid": AIL.t("This graph could not be drawn.")]
            web?.evaluateJavaScript("setLabels(\(Self.json(labels)));", completionHandler: nil)
            web?.evaluateJavaScript("setTheme(\(Self.json(Self.themePayload())));", completionHandler: nil)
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

        // MARK: WKScriptMessageHandler

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
            switch type {
            case "ready":
                ready = true
                sentHistory = nil; sentLive = nil; sentCompact = nil
                sendLabels()
                flush()
            case "height":
                if let v = (body["value"] as? NSNumber)?.doubleValue {
                    let h = CGFloat(v)
                    if abs(height.wrappedValue - h) > 0.5 { height.wrappedValue = h }
                }
            case "link":
                if let s = body["url"] as? String, let url = URL(string: s),
                   ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
                    UIApplication.shared.open(url)
                }
            default:
                break
            }
        }

        // MARK: WKNavigationDelegate

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            // Only the bundled page may load; links are routed through the "link" message.
            decisionHandler(navigationAction.request.url?.isFileURL == true ? .allow : .cancel)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            ready = false
            webView.reload()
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
