import SwiftUI

/// Settings sheet. Presented from the library gear (and possibly from the editor).
@MainActor
struct SettingsView: View {
    @ObservedObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    init() {
        _settings = ObservedObject(wrappedValue: AppSettings.shared)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $settings.autoReturnToPen) {
                        L("Return to pen after eraser")
                    }
                    .accessibilityIdentifier("autoReturnToggle")
                } header: {
                    L("Pencil")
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
                } header: {
                    L("Toolbar")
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
                } header: {
                    L("About")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.Colors.bg)
            .navigationTitle(Text("Settings", tableName: "Library"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { L("Done") }
                        .accessibilityIdentifier("settingsDone")
                }
            }
        }
        .accessibilityIdentifier("settingsSheet")
    }

    private var versionString: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = info?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }
}
