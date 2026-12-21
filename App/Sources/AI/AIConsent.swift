import SwiftUI

/// Permission to send pages and questions to the AI. Nothing goes to the server without it:
/// `AIClient.request` checks `isGranted` for every request; the sheet only asks for it.
enum AIConsent {
    /// Raise this when what is sent, or who gets it, changes: everyone is asked again.
    static let currentVersion = 1
    static let storageKey = "aiConsentVersion"
    static let privacyURL = URL(string: "https://dotrift.com/privacy")!
    static let withdrawn = Notification.Name("aiConsentWithdrawn")

    /// Read from UserDefaults, so it is safe on any thread.
    static var isGranted: Bool { UserDefaults.standard.integer(forKey: storageKey) == currentVersion }

    @MainActor static func grant() { AppSettings.shared.aiConsentVersion = currentVersion }

    @MainActor static func withdraw() {
        AppSettings.shared.aiConsentVersion = 0
        NotificationCenter.default.post(name: withdrawn, object: nil)
    }
}

/// Shown before the first AI request: what is sent, to whom, and Allow / Not now.
struct AIConsentSheet: View {
    var allow: @MainActor () -> Void
    var decline: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text("AI").aiStamp()
                    Text(AIL.t("Send your pages to the AI?"))
                        .font(Theme.Font.title)
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("aiConsentTitle")
                        .padding(.top, 10)
                    Text(AIL.t("To answer, FlowPen sends part of your notebook over the internet each time you circle something or ask."))
                        .font(Theme.Font.callout)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .padding(.top, 6)
                        .padding(.bottom, 18)
                    row(AIL.t("What is sent"),
                        AIL.t("The part you circle, an image of the whole page around it, text from the page, the notebook’s name and page number, and the questions you type, draw or dictate. A random device ID counts your daily questions."))
                    row(AIL.t("Who gets it"),
                        AIL.t("Our server at Cloudflare, which doesn’t store your pages or questions, passes them to Anthropic, the US company that makes Claude. Claude writes the answer."))
                    row(AIL.t("Not for ads"),
                        AIL.t("None of this is used for ads."))
                    row(AIL.t("Check the answers"),
                        AIL.t("AI can be wrong. Check an answer before you rely on it."))
                    AIHairline()
                    Text(AIL.t("You can withdraw permission in Settings › AI Tutor."))
                        .font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .padding(.top, 14)
                    Link(destination: AIConsent.privacyURL) {
                        Text(AIL.t("Read the privacy policy"))
                            .font(Theme.Font.footnote.weight(.semibold))
                            .underline()
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("aiConsentPrivacy")
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 28)
                .padding(.top, 28)
                .padding(.bottom, 8)
            }
            .scrollBounceBehavior(.basedOnSize)
            AIHairline()
            HStack(spacing: 10) {
                button(AIL.t("Not now"), primary: false, id: "aiConsentNotNow", action: decline)
                button(AIL.t("Allow"), primary: true, id: "aiConsentAllow", action: allow)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
        }
        .background(Theme.Colors.surface.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiConsentSheet")
    }

    private func row(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            AIHairline()
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(Theme.Font.subhead)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Text(text)
                    .font(Theme.Font.callout)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            .padding(.vertical, 12)
        }
        .accessibilityElement(children: .combine)
    }

    private func button(_ title: String, primary: Bool, id: String,
                        action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(primary ? Theme.Colors.onAi : Theme.Colors.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .fill(primary ? AIStyle.accent : Theme.Colors.surface))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .strokeBorder(primary ? AIStyle.accent : Theme.Colors.rule, lineWidth: AIStyle.hairline))
                .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        }
        .buttonStyle(AIChipButtonStyle(prominent: primary))
        .accessibilityIdentifier(id)
    }
}

// MARK: - UI-test probe

/// Counts the tasks URLSession really creates (`-ai-request-probe`), so a test can tell that
/// nothing was sent rather than trusting the permission check itself.
final class AIRequestProbe: NSObject, URLSessionTaskDelegate {
    static let shared = AIRequestProbe()
    private let lock = NSLock()
    private var created = 0
    var count: Int { lock.withLock { created } }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        lock.withLock { created += 1 }
    }
}

struct AIRequestProbeView: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            Rectangle().fill(Color.white.opacity(0.001))
                .frame(width: 2, height: 2)
                .accessibilityElement()
                .accessibilityIdentifier("aiRequestCount")
                .accessibilityValue(Text(verbatim: "\(AIRequestProbe.shared.count)"))
        }
        .allowsHitTesting(false)
    }
}
