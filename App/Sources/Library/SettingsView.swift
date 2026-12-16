import SwiftUI

/// Full-screen Settings: categories on the left, detail on the right (one column when narrow).
/// Presented from the library gear and from the editor's More menu (UIKit host,
/// see `EditorController.presentSettings`), so it keeps a plain `init()`.
@MainActor
struct SettingsView: View {
    enum Category: String, CaseIterable, Identifiable {
        case general, pencil, ai, library, storage, about
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .general: return "General"
            case .pencil: return "Pencil & Ink"
            case .ai: return "AI Tutor"
            case .library: return "Library"
            case .storage: return "Storage & Backup"
            case .about: return "About"
            }
        }
        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .pencil: return "pencil.tip"
            case .ai: return "sparkles"
            case .library: return "books.vertical"
            case .storage: return "externaldrive"
            case .about: return "info.circle"
            }
        }
    }

    @ObservedObject private var settings: AppSettings
    @ObservedObject private var store = LibraryStore.shared
    @Environment(\.dismiss) private var dismiss

    @AppStorage("appLanguageChoice") private var language = "system"
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("libraryCoverStyle") private var coverStyle = "pages"
    @AppStorage("defaultPaper") private var defaultPaper = PaperStyle.lined.rawValue
    @AppStorage("defaultPageSize") private var defaultPageSize = PageSizeChoice.a4p.rawValue
    @AppStorage("librarySort") private var librarySort = LibrarySort.recent.rawValue
    @AppStorage("libraryLayout") private var libraryLayout = "grid"
    @AppStorage(OnboardingView.doneKey) private var onboardingDone = false

    @State private var category: Category = .general
    @State private var showDetailCompact = false
    @State private var showTrash = false
    @State private var languageChanged = false
    @State private var toolsReset = false
    @State private var usage: StorageUsage?
    @State private var backupProgress: Double?
    @State private var backupError: String?
    @State private var thumbsCleared = false

    /// UserDefaults keys of the editor's remembered tool options (EditorToolState).
    private static let toolKeys = ["editor.penColor", "editor.penWidth", "editor.hlColor",
                                   "editor.hlWidth", "editor.eraserMode"]

    init() {
        _settings = ObservedObject(wrappedValue: AppSettings.shared)
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            GeometryReader { geo in
                if geo.size.width >= 700 {
                    HStack(spacing: 0) {
                        categoryList(compact: false)
                            .frame(width: 270)
                        Rectangle().fill(Theme.Colors.rule).frame(width: 1)
                        detail
                    }
                } else if showDetailCompact {
                    VStack(spacing: 0) {
                        Button { withAnimation(Theme.Motion.snappy) { showDetailCompact = false; showTrash = false } } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold))
                                L("Settings").font(Theme.Font.subhead)
                                Spacer()
                            }
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .padding(.horizontal, Theme.Space.l)
                            .frame(height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settingsBack")
                        detail
                    }
                } else {
                    categoryList(compact: true)
                }
            }
        }
        .background(Theme.Colors.bg.ignoresSafeArea())
        .task { await loadUsage() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("settingsSheet")
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(alignment: .center) {
            L("Settings")
                .font(Theme.Font.title)
                .foregroundStyle(Theme.Colors.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button { dismiss() } label: {
                L("Done")
                    .font(Theme.Font.subhead)
                    .foregroundStyle(LibraryColors.onPrimary)
                    .padding(.horizontal, 16)
                    .frame(height: 34)
                    .background(LibraryColors.primaryFill,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .keyboardShortcut(.cancelAction)
            .accessibilityIdentifier("settingsDone")
        }
        .padding(.horizontal, Theme.Space.screenMargin)
        .frame(height: Theme.Size.topBarHeight + 8)
        .background(Theme.Colors.bg)
        .ruleBelow()
    }

    // MARK: Categories

    private func categoryList(compact: Bool) -> some View {
        ScrollView {
            VStack(spacing: 4) {
                ForEach(Category.allCases) { c in
                    let selected = !compact && category == c
                    Button {
                        withAnimation(Theme.Motion.snappy) {
                            category = c
                            showTrash = false
                            if compact { showDetailCompact = true }
                        }
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: c.symbol)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(c == .ai ? Theme.Colors.aiLine : Theme.Colors.textPrimary)
                                .frame(width: 30, height: 30)
                                .background(Theme.Colors.surfaceSunken,
                                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(Theme.Colors.ruleSoft, lineWidth: 1))
                            L(c.title)
                                .font(.system(size: 15, weight: selected ? .semibold : .regular))
                                .foregroundStyle(Theme.Colors.textPrimary)
                            Spacer(minLength: 4)
                            if compact {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(Theme.Colors.textTertiary)
                            }
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 48)
                        .background(selected ? Theme.Colors.accentSoft : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityIdentifier("settingsCat-\(c.rawValue)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(12)
        }
        .background(Theme.Colors.bg)
    }

    @ViewBuilder
    private var detail: some View {
        Group {
            switch category {
            case .general:
                form { appearanceSection; languageSection }
            case .pencil:
                form { pencilSection }
            case .ai:
                form { AISettingsSection() }
            case .library:
                form { librarySection }
            case .storage:
                if showTrash { trashPage } else { form { usageSection; backupSection; trashSection; cacheSection } }
            case .about:
                form { aboutSection }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func form<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        Form { content() }
            .formStyle(.grouped)
            .labelStyle(SettingsLabelStyle())
            .scrollContentBackground(.hidden)
            .listSectionSpacing(.compact)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
            .background(Theme.Colors.bg)
    }

    // MARK: Sections

    private var pencilSection: some View {
        Section {
            Toggle(isOn: $settings.autoReturnToPen) {
                Label {
                    rowTitle("Return to pen after eraser",
                             detail: "After a Pencil double-tap, go back when you lift.")
                } icon: { Image(systemName: "arrow.uturn.backward") }
            }
            .accessibilityIdentifier("autoReturnToggle")
            .listRowBackground(Theme.Colors.surface)

            Picker(selection: $settings.toolbarDock) {
                L("Top").tag(AppSettings.ToolbarDock.top)
                L("Left").tag(AppSettings.ToolbarDock.left)
                L("Right").tag(AppSettings.ToolbarDock.right)
            } label: {
                Label {
                    rowTitle("Toolbar position", detail: "Where the editor's tools dock.")
                } icon: { Image(systemName: "menubar.rectangle") }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("toolbarDockPicker")
            .listRowBackground(Theme.Colors.surface)

            Toggle(isOn: $settings.useClassicInk) {
                Label {
                    rowTitle("Classic ink engine",
                             detail: "Use Apple's PencilKit canvas if drawing ever misbehaves.")
                } icon: { Image(systemName: "scribble") }
            }
            .accessibilityIdentifier("classicInkToggle")
            .listRowBackground(Theme.Colors.surface)

            Button {
                let d = UserDefaults.standard
                Self.toolKeys.forEach { d.removeObject(forKey: $0) }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                withAnimation(Theme.Motion.fade) { toolsReset = true }
            } label: {
                HStack {
                    Label {
                        rowTitle("Reset pens & highlighters",
                                 detail: "Colours, widths and eraser mode go back to defaults.")
                    } icon: { Image(systemName: "arrow.counterclockwise") }
                    Spacer(minLength: 8)
                    if toolsReset {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark")
                            L("Restored")
                        }
                        .font(Theme.Font.footnote.weight(.semibold))
                        .foregroundStyle(Theme.Colors.success)
                        .transition(.opacity)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(toolsReset)
            .accessibilityIdentifier("resetToolsButton")
            .listRowBackground(Theme.Colors.surface)
        } header: {
            sectionHeader("Pencil & Ink")
        } footer: {
            L("Tool changes apply to the next notebook you open.")
        }
    }

    private var appearanceSection: some View {
        Section {
            Picker(selection: $appearance) {
                L("System").tag("system")
                L("Light").tag("light")
                L("Dark").tag("dark")
            } label: {
                Label { rowTitle("Theme", detail: nil) } icon: { Image(systemName: "circle.lefthalf.filled") }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("appearancePicker")
            .listRowBackground(Theme.Colors.surface)
        } header: {
            sectionHeader("Appearance")
        } footer: {
            L("PDF pages always stay paper-white, even in dark mode.")
        }
    }

    private var librarySection: some View {
        Section {
            Picker(selection: $coverStyle) {
                L("First page").tag("pages")
                L("Cloth cover").tag("covers")
            } label: {
                Label {
                    rowTitle("Library previews", detail: "Show each notebook's first page or a plain cover.")
                } icon: { Image(systemName: "square.grid.2x2") }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("coverStylePicker")
            .listRowBackground(Theme.Colors.surface)

            Picker(selection: $libraryLayout) {
                L("Grid").tag("grid")
                L("List").tag("list")
            } label: {
                Label { rowTitle("Layout", detail: nil) } icon: { Image(systemName: "list.bullet") }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("layoutPicker")
            .listRowBackground(Theme.Colors.surface)

            Picker(selection: $librarySort) {
                ForEach(LibrarySort.allCases) { s in L(s.title).tag(s.rawValue) }
            } label: {
                Label { rowTitle("Default sort", detail: nil) } icon: { Image(systemName: "arrow.up.arrow.down") }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("defaultSortPicker")
            .listRowBackground(Theme.Colors.surface)

            Picker(selection: $defaultPaper) {
                ForEach(PaperStyle.allCases) { p in L(p.title).tag(p.rawValue) }
            } label: {
                Label {
                    rowTitle("Default paper", detail: "Used when you create a new notebook.")
                } icon: { Image(systemName: "doc.plaintext") }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("defaultPaperPicker")
            .listRowBackground(Theme.Colors.surface)

            Picker(selection: $defaultPageSize) {
                ForEach(PageSizeChoice.allCases) { c in L(c.title).tag(c.rawValue) }
            } label: {
                Label { rowTitle("Default page size", detail: nil) } icon: { Image(systemName: "doc") }
            }
            .pickerStyle(.menu)
            .listRowBackground(Theme.Colors.surface)
        } header: {
            sectionHeader("Library")
        }
    }

    private var languageSection: some View {
        Section {
            Picker(selection: $language) {
                L("System").tag("system")
                Text(verbatim: "Türkçe").tag("tr")
                Text(verbatim: "English").tag("en")
            } label: {
                Label { rowTitle("App language", detail: nil) } icon: { Image(systemName: "globe") }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("languagePicker")
            .listRowBackground(Theme.Colors.surface)

            if languageChanged {
                Label {
                    L("Restart FlowPen to apply")
                        .font(Theme.Font.callout)
                        .foregroundStyle(Theme.Colors.textPrimary)
                } icon: { Image(systemName: "arrow.clockwise") }
                .listRowBackground(Theme.Colors.surface)
                .accessibilityIdentifier("languageRestartNotice")
                .transition(.opacity)
            }
        } header: {
            sectionHeader("Language")
        } footer: {
            L("AI answers follow the answer language in the AI section. You can also change this in iOS Settings › FlowPen › Language.")
        }
        .onChange(of: language) { _, new in
            if new == "system" {
                UserDefaults.standard.removeObject(forKey: "AppleLanguages")
            } else {
                UserDefaults.standard.set([new], forKey: "AppleLanguages")
            }
            withAnimation(Theme.Motion.fade) { languageChanged = true }
        }
    }

    // MARK: Storage & Backup

    private var usageSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 0) {
                    stat(value: "\(store.notebooks.count)", label: "Notebooks")
                    statDivider
                    stat(value: "\(store.notebooks.reduce(0) { $0 + $1.pageCount })", label: "Pages")
                    statDivider
                    stat(value: usage.map { Self.formatBytes($0.total) } ?? "—", label: "On this iPad")
                }
                if let usage, usage.total > 0 {
                    UsageBar(usage: usage)
                    UsageLegend(usage: usage)
                }
            }
            .padding(.vertical, 6)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("storageStats")
            .listRowBackground(Theme.Colors.surface)
        } header: {
            sectionHeader("Storage")
        }
    }

    private var backupSection: some View {
        Section {
            Button {
                startBackup()
            } label: {
                HStack {
                    Label {
                        rowTitle("Export all notebooks…",
                                 detail: "A zip with one PDF per notebook, sorted by subject. Save it to Files.")
                    } icon: { Image(systemName: "square.and.arrow.up.on.square") }
                    Spacer(minLength: 8)
                    if let p = backupProgress {
                        ProgressView(value: p).progressViewStyle(.circular)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.Colors.textTertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(backupProgress != nil || store.notebooks.isEmpty)
            .accessibilityIdentifier("exportAllButton")
            .listRowBackground(Theme.Colors.surface)

            if let backupError {
                Label {
                    Text(backupError).font(Theme.Font.footnote).foregroundStyle(Theme.Colors.danger)
                } icon: { Image(systemName: "exclamationmark.triangle") }
                .listRowBackground(Theme.Colors.surface)
            }
        } header: {
            sectionHeader("Backup")
        } footer: {
            L("Notebooks live on this iPad. Export a backup now and then.")
        }
    }

    private var trashSection: some View {
        Section {
            Button {
                withAnimation(Theme.Motion.snappy) { showTrash = true }
            } label: {
                HStack {
                    Label { rowTitle("Recently Deleted", detail: "Notebooks stay here for 30 days.") }
                        icon: { Image(systemName: "trash") }
                    Spacer()
                    if !store.trashed.isEmpty {
                        Text("\(store.trashed.count)")
                            .font(Theme.Font.number)
                            .foregroundStyle(Theme.Colors.textTertiary)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settingsTrashButton")
            .listRowBackground(Theme.Colors.surface)
        }
    }

    private var cacheSection: some View {
        Section {
            Button {
                clearThumbnails()
            } label: {
                HStack {
                    Label {
                        rowTitle("Clear preview cache", detail: "Page previews are rebuilt when you open the library.")
                    } icon: { Image(systemName: "photo.stack") }
                    Spacer()
                    if thumbsCleared {
                        Image(systemName: "checkmark").foregroundStyle(Theme.Colors.success)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("clearThumbsButton")
            .listRowBackground(Theme.Colors.surface)
        }
    }

    private var trashPage: some View {
        VStack(spacing: 0) {
            Button { withAnimation(Theme.Motion.snappy) { showTrash = false } } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold))
                    L("Storage & Backup").font(Theme.Font.subhead)
                    Spacer()
                }
                .foregroundStyle(Theme.Colors.textPrimary)
                .padding(.horizontal, Theme.Space.xl)
                .frame(height: 44)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("trashBack")
            ScrollView {
                TrashManager()
                    .padding(.horizontal, Theme.Space.xl)
                    .padding(.bottom, Theme.Space.xl)
                    .frame(maxWidth: 700)
                    .frame(maxWidth: .infinity)
            }
        }
        .background(Theme.Colors.bg)
    }

    private func startBackup() {
        backupError = nil
        backupProgress = 0
        Task {
            do {
                let url = try await BackupExporter.exportAll(store: store) { p in
                    Task { @MainActor in backupProgress = p }
                }
                backupProgress = nil
                SharePresenter.present(url: url)
            } catch {
                backupProgress = nil
                backupError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    private func clearThumbnails() {
        let ids = store.notebooks.map(\.id)
        let urls = ids.map { store.coverURL(for: $0) }
        CoverCache.removeAll()
        Task {
            await Task.detached(priority: .utility) {
                for u in urls { try? FileManager.default.removeItem(at: u) }
            }.value
            withAnimation(Theme.Motion.fade) { thumbsCleared = true }
            await loadUsage()
        }
    }

    private var aboutSection: some View {
        Section {
            HStack {
                Label { rowTitle("Version", detail: nil) } icon: { Image(systemName: "info.circle") }
                Spacer()
                Text(versionString)
                    .font(Theme.Font.number)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            .accessibilityElement(children: .combine)
            .listRowBackground(Theme.Colors.surface)

            Button {
                onboardingDone = false
                dismiss()
            } label: {
                HStack {
                    Label {
                        rowTitle("Show the welcome tour", detail: nil)
                    } icon: { Image(systemName: "hand.wave") }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("showOnboardingButton")
            .listRowBackground(Theme.Colors.surface)
        } header: {
            sectionHeader("About")
        }
    }

    // MARK: Pieces

    private func sectionHeader(_ key: LocalizedStringKey) -> some View {
        L(key)
            .font(Theme.Font.eyebrow)
            .textCase(.uppercase)
            .tracking(0.8)
            .foregroundStyle(Theme.Colors.textTertiary)
    }

    private func rowTitle(_ key: LocalizedStringKey, detail: LocalizedStringKey?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            L(key)
                .font(Theme.Font.callout)
                .foregroundStyle(Theme.Colors.textPrimary)
            if let detail {
                L(detail)
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func stat(value: String, label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value)
                .font(Theme.Font.brand(26, relativeTo: .title2))
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            L(label)
                .font(Theme.Font.eyebrow)
                .textCase(.uppercase)
                .tracking(0.8)
                .foregroundStyle(Theme.Colors.textTertiary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var statDivider: some View {
        Rectangle().fill(Theme.Colors.ruleSoft).frame(width: 1, height: 40)
            .padding(.horizontal, Theme.Space.l)
    }

    private var versionString: String {
        let info = Bundle.main.infoDictionary
        let v = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let b = info?["CFBundleVersion"] as? String ?? "1"
        return "\(v) (\(b))"
    }

    // MARK: Usage

    private func loadUsage() async {
        let root = store.root
        let u = await Task.detached(priority: .utility) { Self.measure(root) }.value
        withAnimation(Theme.Motion.fade) { usage = u }
    }

    nonisolated private static func measure(_ url: URL) -> StorageUsage {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        var u = StorageUsage()
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return u }
        let rootCount = url.pathComponents.count
        for case let file as URL in walker {
            guard let v = try? file.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let size = Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0)
            let comps = file.pathComponents.dropFirst(rootCount)
            if comps.contains("ink") { u.ink += size }
            else if comps.contains("ai") { u.ai += size }
            else if file.lastPathComponent == "cover.jpg" { u.thumbs += size }
            else { u.pdf += size }
        }
        return u
    }

    nonisolated private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct StorageUsage: Equatable {
    var pdf: Int64 = 0
    var ink: Int64 = 0
    var ai: Int64 = 0
    var thumbs: Int64 = 0
    var total: Int64 { pdf + ink + ai + thumbs }
}

/// Stacked bar: PDFs (ink), handwriting (stone), AI answers (cobalt — AI only), previews (rule).
private struct UsageBar: View {
    let usage: StorageUsage
    var body: some View {
        GeometryReader { g in
            let total = Double(max(usage.total, 1))
            HStack(spacing: 2) {
                seg(Double(usage.pdf) / total, g.size.width, UsageLegend.pdfColor)
                seg(Double(usage.ink) / total, g.size.width, UsageLegend.inkColor)
                seg(Double(usage.ai) / total, g.size.width, UsageLegend.aiColor)
                seg(Double(usage.thumbs) / total, g.size.width, UsageLegend.thumbColor)
            }
        }
        .frame(height: 8)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
    @ViewBuilder
    private func seg(_ fraction: Double, _ width: CGFloat, _ color: Color) -> some View {
        if fraction > 0.002 { Rectangle().fill(color).frame(width: max(3, width * fraction)) }
    }
}

private struct UsageLegend: View {
    let usage: StorageUsage
    static let pdfColor = Theme.Colors.textPrimary
    static let inkColor = Color(hex: 0x8A8478)
    static let aiColor = Theme.Colors.ai
    static let thumbColor = Theme.Colors.rule

    var body: some View {
        HStack(spacing: 14) {
            item("PDFs", usage.pdf, Self.pdfColor)
            item("Handwriting", usage.ink, Self.inkColor)
            item("AI answers", usage.ai, Self.aiColor)
            item("Previews", usage.thumbs, Self.thumbColor)
        }
        .lineLimit(1)
    }

    private func item(_ title: LocalizedStringKey, _ bytes: Int64, _ color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color).frame(width: 8, height: 8)
            L(title).font(.system(size: 11)).foregroundStyle(Theme.Colors.textSecondary)
            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.Colors.textTertiary)
        }
    }
}

/// Settings rows: a small ink glyph in a quiet paper tile, then the title (and optional detail line).
private struct SettingsLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .center, spacing: 14) {
            configuration.icon
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(width: 30, height: 30)
                .background(Theme.Colors.surfaceSunken,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Theme.Colors.ruleSoft, lineWidth: 1))
            configuration.title
                .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
        }
        .padding(.vertical, 2)
    }
}
