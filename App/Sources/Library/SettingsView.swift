import SwiftUI

/// Settings sheet. Presented from the library gear (and possibly from the editor).
@MainActor
struct SettingsView: View {
    @ObservedObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appLanguageChoice") private var language = "system"
    @State private var showRestart = false

    init() {
        _settings = ObservedObject(wrappedValue: AppSettings.shared)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                L("Settings").font(Theme.Font.title).foregroundStyle(Theme.Colors.textPrimary)
                Spacer()
                Button { dismiss() } label: {
                    L("Done").font(Theme.Font.subhead).foregroundStyle(Theme.Colors.textPrimary)
                        .padding(.horizontal, 6).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settingsDone")
            }
            .padding(.horizontal, Theme.Space.xl)
            .padding(.top, Theme.Space.l)
            .ruleBelow()

            Form {
                Section {
                    Toggle(isOn: $settings.autoReturnToPen) {
                        L("Return to pen after eraser")
                    }
                    .accessibilityIdentifier("autoReturnToggle")
                    .listRowBackground(Theme.Colors.surface)
                } header: {
                    eyebrow("Pencil")
                } footer: {
                    L("After a double-tap switches to the eraser, go back to the previous tool when the Pencil lifts.")
                }

                Section {
                    Picker(selection: $settings.toolbarDock) {
                        L("Top").tag(AppSettings.ToolbarDock.top)
                        L("Left").tag(AppSettings.ToolbarDock.left)
                        L("Right").tag(AppSettings.ToolbarDock.right)
                    } label: {
                        L("Position")
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("toolbarDockPicker")
                    .listRowBackground(Theme.Colors.surface)
                } header: {
                    eyebrow("Toolbar")
                }

                Section {
                    Picker(selection: $language) {
                        L("System").tag("system")
                        Text("Türkçe").tag("tr")
                        Text("English").tag("en")
                    } label: {
                        L("Language")
                    }
                    .accessibilityIdentifier("languagePicker")
                    .listRowBackground(Theme.Colors.surface)
                } header: {
                    eyebrow("Language")
                } footer: {
                    L("You can also change this in iOS Settings › FlowPen › Language.")
                }
                .onChange(of: language) { _, new in
                    if new == "system" {
                        UserDefaults.standard.removeObject(forKey: "AppleLanguages")
                    } else {
                        UserDefaults.standard.set([new], forKey: "AppleLanguages")
                    }
                    showRestart = true
                }

                AISettingsSection()

                Section {
                    HStack {
                        L("Version")
                        Spacer()
                        Text(versionString)
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                    .listRowBackground(Theme.Colors.surface)
                } header: {
                    eyebrow("About")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.Colors.bg)
        }
        .background(Theme.Colors.bg)
        .presentationDetents([.large])
        .modifier(FormSizing())
        .alert(Text("Restart FlowPen to apply", tableName: "Library"), isPresented: $showRestart) {
            Button { showRestart = false } label: { L("OK") }
        }
        .accessibilityIdentifier("settingsSheet")
    }

    private func eyebrow(_ key: LocalizedStringKey) -> some View {
        L(key)
            .font(Theme.Font.eyebrow)
            .textCase(.uppercase)
            .tracking(0.8)
            .foregroundStyle(Theme.Colors.textTertiary)
    }

    private var versionString: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = info?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }
}
