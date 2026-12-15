import SwiftUI

/// AI section of the Settings form (embedded by Library's SettingsView).
struct AISettingsSection: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var quota: AIQuota?
    @State private var quotaFailed = false
    @AppStorage(AIAnswerLanguage.storageKey) private var answerLanguage = AIAnswerLanguage.auto.rawValue
    @AppStorage("aiTryFirst") private var tryFirst = false

    init() {}

    var body: some View {
        Section {
            Picker(selection: Binding(get: { settings.modelTier }, set: { settings.modelTier = $0 })) {
                ForEach(AppSettings.ModelTier.allCases) { tier in
                    VStack(alignment: .leading) {
                        Text(name(tier))
                        Text(hint(tier))
                    }
                    .tag(tier)
                }
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AIL.t("Model"))
                        Text(hint(settings.modelTier))
                            .font(Theme.Font.footnote)
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                } icon: {
                    Image(systemName: "wand.and.stars")
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("aiModelPicker")

            Picker(AIL.t("Default answer view"),
                   selection: Binding(get: { settings.answerMode }, set: { settings.answerMode = $0 })) {
                Text(AIL.t("Panel")).tag(AppSettings.AnswerMode.panel)
                Text(AIL.t("Card")).tag(AppSettings.AnswerMode.card)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("aiAnswerModePicker")

            Picker(selection: $answerLanguage) {
                ForEach(AIAnswerLanguage.allCases) { l in
                    Text(l.label).tag(l.rawValue)
                }
            } label: {
                Label(AIL.t("Answer language"), systemImage: "character.bubble")
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("aiAnswerLanguagePicker")

            Toggle(isOn: $tryFirst) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AIL.t("Don't show the answer right away"))
                        Text(AIL.t("Steps open one at a time; the final answer stays hidden until you ask."))
                            .font(Theme.Font.footnote)
                            .foregroundStyle(Theme.Colors.textSecondary)
                    }
                } icon: {
                    Image(systemName: "eye.slash")
                }
            }
            .accessibilityIdentifier("aiTryFirstSetting")

            Toggle(isOn: $settings.speakAnswers) {
                Label(AIL.t("Speak answers"), systemImage: "speaker.wave.2")
            }
            .accessibilityIdentifier("aiSpeakToggle")

            quotaRow
        } header: {
            Text(AIL.t("AI"))
        } footer: {
            Text(AIL.t("Panel docks to the side in landscape and to the bottom in portrait."))
        }
        .task { await loadQuota() }
    }

    private var quotaRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(AIL.t("Today's usage"))
                Spacer()
                if let q = quota {
                    Text(AIL.t("\(q.usedTotal) / \(q.limitTotal) today, Opus \(q.usedOpus) / \(q.limitOpus)"))
                        .font(Theme.Font.number)
                        .foregroundStyle(Theme.Colors.textSecondary)
                } else if quotaFailed {
                    Text(AIL.t("Unavailable"))
                        .foregroundStyle(Theme.Colors.textTertiary)
                } else {
                    Text("—").foregroundStyle(Theme.Colors.textTertiary)
                }
            }
            if let q = quota {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.Colors.surfaceSunken)
                        Capsule().fill(barColor(q))
                            .frame(width: max(6, g.size.width * q.fraction))
                    }
                }
                .frame(height: 6)
            }
            Text(AIL.t("Resets at midnight"))
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textTertiary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("aiQuotaRow")
    }

    private func barColor(_ q: AIQuota) -> Color {
        if q.fraction >= 1 { return Theme.Colors.danger }
        if q.fraction >= 0.8 { return Theme.Colors.warning }
        return Theme.Colors.accent
    }

    private func loadQuota() async {
        do {
            quota = try await AIClient.shared.fetchQuota()
            quotaFailed = false
        } catch {
            quotaFailed = true
        }
    }

    private func name(_ t: AppSettings.ModelTier) -> String {
        switch t {
        case .auto: return AIL.t("Auto (recommended)")
        case .haiku: return "Haiku"
        case .sonnet: return "Sonnet"
        case .opus: return "Opus"
        }
    }

    private func hint(_ t: AppSettings.ModelTier) -> String {
        switch t {
        case .auto: return AIL.t("Picks the right model for each action")
        case .haiku: return AIL.t("Fast")
        case .sonnet: return AIL.t("Balanced")
        case .opus: return AIL.t("Most capable, limited per day")
        }
    }
}
