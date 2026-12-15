import SwiftUI
import UniformTypeIdentifiers

enum LibraryFilter: Hashable {
    case all, recent, folder(String)
}

/// Library home: sidebar of subjects + grid of notebooks (DESIGN.md section 5).
@MainActor
struct LibraryView: View {
    let zoomNamespace: Namespace.ID
    let onOpen: (Notebook) -> Void

    @ObservedObject private var store = LibraryStore.shared

    @State private var selection: LibraryFilter = .all
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @AppStorage("librarySidebarOpen") private var sidebarOpen = true
    @State private var searchOpen = false
    @FocusState private var searchFocused: Bool
    @State private var query = ""
    @State private var isPortrait = true

    @State private var showImporter = false
    @State private var importError: String?
    @State private var importingCount = 0
    @State private var showNewNotebook = false
    @State private var newNotebookName = ""
    @State private var dropTargeted = false

    @State private var renaming: Notebook?
    @State private var renameText = ""
    @State private var styling: Notebook?
    @State private var deleting: Notebook?
    @State private var showSettings = false

    @State private var showNewFolder = false
    @State private var newFolderName = ""
    @State private var pendingMove: Notebook?

    @State private var exportingTitle: String?
    @State private var exportProgress = 0.0
    @State private var exportError: String?

    @AppStorage("libraryCoverStyle") private var coverStyle = "pages"
    @AppStorage("extraFolders") private var extraFoldersRaw = ""
    @AppStorage("librarySort") private var sortRaw = LibrarySort.recent.rawValue

    @AppStorage(OnboardingView.doneKey) private var onboardingDone = false
    @State private var showOnboarding = false
    @State private var pendingStart: OnboardingView.Start?

    private var filter: LibraryFilter { selection }
    private var sort: LibrarySort { LibrarySort(rawValue: sortRaw) ?? .recent }
    private var sidebarHidden: Bool { columnVisibility == .detailOnly }

    // MARK: Derived data

    private var extraFolders: [String] {
        extraFoldersRaw.split(separator: "\n").map(String.init)
    }

    private var allFolders: [String] {
        Array(Set(store.folders + extraFolders)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var recentNotebooks: [Notebook] {
        Array(LibrarySort.recent.apply(store.notebooks).prefix(12))
    }

    private var scoped: [Notebook] {
        switch filter {
        case .all: return store.notebooks
        case .recent: return recentNotebooks
        case .folder(let name): return store.notebooks.filter { $0.folder == name }
        }
    }

    private var visible: [Notebook] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = q.isEmpty ? scoped : scoped.filter { $0.title.localizedCaseInsensitiveContains(q) }
        // "Recent" is always by last opened; the other scopes follow the chosen sort.
        return filter == .recent ? LibrarySort.recent.apply(base) : sort.apply(base)
    }

    private var currentFolderName: String? {
        if case .folder(let n) = filter { return n }
        return nil
    }

    private func count(in folder: String) -> Int {
        store.notebooks.reduce(0) { $0 + ($1.folder == folder ? 1 : 0) }
    }

    /// The last notebook the user actually opened (not just imported), for the "Continue" card.
    private var continueNotebook: Notebook? {
        guard filter == .all, query.isEmpty, !searchOpen, store.notebooks.count >= 2 else { return nil }
        return LibrarySort.recent.apply(store.notebooks)
            .first { abs($0.openedAt.timeIntervalSince($0.createdAt)) > 1 }
    }

    private var shouldShowOnboarding: Bool {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-onboarding") { return true }
        return !onboardingDone && !TestMode.isUITest
    }

    // MARK: Body

    var body: some View {
        GeometryReader { geo in
            let portrait = geo.size.height >= geo.size.width
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebar
            } detail: {
                detail
            }
            .navigationSplitViewStyle(.balanced)
            .onAppear {
                isPortrait = portrait
                columnVisibility = sidebarOpen ? .all : .detailOnly
            }
            .onChange(of: columnVisibility) { _, new in
                if new == .detailOnly { sidebarOpen = false }
                else if new == .all || new == .doubleColumn { sidebarOpen = true }
            }
            .onChange(of: portrait) { _, new in isPortrait = new }
        }
        .task {
            // Let the first frame settle before presenting the one-time welcome.
            try? await Task.sleep(nanoseconds: 350_000_000)
            if shouldShowOnboarding { showOnboarding = true }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.pdf],
                      allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): importURLs(urls)
            case .failure(let error): importError = error.localizedDescription
            }
        }
        .onOpenURL { url in
            if url.isFileURL { importURLs([url]) }
        }
        .fullScreenCover(isPresented: $showSettings, onDismiss: {
            // "Show welcome again" in Settings clears the flag; present it once Settings is gone.
            if shouldShowOnboarding { showOnboarding = true }
        }) {
            SettingsView()
        }
        .fullScreenCover(isPresented: $showOnboarding, onDismiss: runPendingStart) {
            OnboardingView { start in
                onboardingDone = true
                pendingStart = start
                showOnboarding = false
            }
        }
        .fullScreenCover(item: $styling) { nb in
            ColorIconSheet(notebook: nb) { updated in
                store.update(updated)
            }
        }
        .alert(Text("Rename Notebook", tableName: "Library"),
               isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(text: $renameText) { L("Name") }
            Button(role: .cancel) {} label: { L("Cancel") }
            Button {
                commitRename()
            } label: { L("Save") }
        }
        .alert(Text("New Notebook", tableName: "Library"), isPresented: $showNewNotebook) {
            TextField(text: $newNotebookName) { L("Name") }
            Button(role: .cancel) {} label: { L("Cancel") }
            Button { createBlankNotebook() } label: { L("Create") }
        }
        .alert(Text("New Subject", tableName: "Library"), isPresented: $showNewFolder) {
            TextField(text: $newFolderName) { L("Subject name") }
            Button(role: .cancel) { pendingMove = nil } label: { L("Cancel") }
            Button { commitNewFolder() } label: { L("Create") }
        }
        .alert(Text("Couldn't open this PDF", tableName: "Library"),
               isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button { importError = nil } label: { L("OK") }
        } message: {
            Text(importError ?? "")
        }
        .alert(Text("Export failed", tableName: "Library"),
               isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
            Button { exportError = nil } label: { L("OK") }
        } message: {
            Text(exportError ?? "")
        }
        .alert(Text("Delete notebook?", tableName: "Library"),
               isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button(role: .cancel) { deleting = nil } label: { L("Cancel") }
            Button(role: .destructive) {
                if let nb = deleting {
                    UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                    withAnimation(Theme.Motion.smooth) { store.delete(nb.id) }
                    CoverCache.invalidate(nb.id)
                }
                deleting = nil
            } label: { L("Delete") }
        } message: {
            if let nb = deleting {
                Text(String(localized: "“\(nb.title)” and all your ink and notes in it will be removed.", table: "Library"))
            }
        }
        .overlay { exportOverlay }
        .overlay(alignment: .top) {
            if importingCount > 0 {
                HStack(spacing: 10) {
                    ProgressView()
                    L("Importing…").font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textPrimary)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .floatingChrome(radius: 10)
                .padding(.top, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityIdentifier("importProgress")
            }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                sidebarRow(.all, title: L("All Notebooks"), symbol: "books.vertical",
                           count: store.notebooks.count, id: "folder-all")
                sidebarRow(.recent, title: L("Recent"), symbol: "clock",
                           count: recentNotebooks.count, id: "folder-recent")

                VStack(alignment: .leading, spacing: 0) {
                    Rectangle().fill(Theme.Colors.rule).frame(height: Theme.Line.rule)
                    Eyebrow("Subjects")
                        .padding(.top, 14)
                        .padding(.bottom, 6)
                        .padding(.horizontal, 10)
                }
                .padding(.top, 14)
                .accessibilityAddTraits(.isHeader)

                ForEach(allFolders, id: \.self) { name in
                    folderRow(name)
                }

                Button {
                    pendingMove = nil
                    newFolderName = ""
                    showNewFolder = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .medium))
                            .frame(width: 22)
                        L("New Subject").font(Theme.Font.callout)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .padding(.horizontal, 10)
                    .frame(height: 40)
                }
                .buttonStyle(LibraryRowStyle(selected: false))
                .hoverEffect(.highlight)
                .accessibilityIdentifier("newFolderButton")
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, Theme.Space.xxl)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.Colors.bg)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.Colors.rule).frame(width: 1).ignoresSafeArea()
        }
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 8) {
                Text("FlowPen")
                    .font(Theme.Font.title)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .background(Theme.Colors.bg)
            .accessibilityAddTraits(.isHeader)
        }
        .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 270)
    }

    private func sidebarRow(_ value: LibraryFilter, title: Text, symbol: String,
                            count: Int, id: String) -> some View {
        let selected = selection == value
        return Button {
            withAnimation(Theme.Motion.snappy) { selection = value }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: selected ? .semibold : .regular))
                    .frame(width: 22)
                title
                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                countLabel(count)
            }
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 40)
        }
        .buttonStyle(LibraryRowStyle(selected: selected))
        .hoverEffect(.highlight)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func folderRow(_ name: String) -> some View {
        let selected = selection == .folder(name)
        return Button {
            withAnimation(Theme.Motion.snappy) { selection = .folder(name) }
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(dotColor(for: name))
                    .frame(width: 9, height: 9)
                    .frame(width: 22)
                Text(name)
                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                countLabel(count(in: name))
            }
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 40)
        }
        .buttonStyle(LibraryRowStyle(selected: selected))
        .hoverEffect(.highlight)
        .accessibilityIdentifier("folder-\(name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button(role: .destructive) { deleteFolder(name) } label: {
                LLabel("Delete Subject", "trash")
            }
        }
    }

    private func countLabel(_ n: Int) -> some View {
        Text("\(n)")
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(Theme.Colors.textTertiary)
            .monospacedDigit()
    }

    private func dotColor(for folder: String) -> Color {
        store.notebooks.first(where: { $0.folder == folder })?.color.fill ?? Theme.Colors.textTertiary
    }

    // MARK: Detail

    private var detail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                if searchOpen {
                    searchField.padding(.top, 18)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if sidebarHidden { tabRow.padding(.top, 14) }
                if let nb = continueNotebook {
                    ContinueCard(notebook: nb) { onOpen(nb) }
                        .padding(.top, 24)
                        .transition(.opacity)
                }
                sectionHeader.padding(.top, 28)
                content.padding(.top, 20)
            }
            .padding(.horizontal, Theme.Space.screenMargin)
            .padding(.bottom, Theme.Space.huge)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.Colors.bg.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .dropDestination(for: URL.self) { urls, _ in
            let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
            guard !pdfs.isEmpty else { return false }
            importURLs(pdfs)
            return true
        } isTargeted: { targeted in
            withAnimation(Theme.Motion.fade) { dropTargeted = targeted }
        }
        .overlay {
            if dropTargeted {
                ZStack {
                    Theme.Colors.bg.opacity(0.6)
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Theme.Colors.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    VStack(spacing: 8) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 30, weight: .light))
                        L("Drop PDFs to import")
                            .font(Theme.Font.serifHeadline)
                    }
                    .foregroundStyle(Theme.Colors.textPrimary)
                }
                .padding(Theme.Space.m)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
    }

    private var eyebrowText: String {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEEdMMMM")
        return "FLOWPEN · " + f.string(from: Date()).uppercased(with: Locale.current)
    }

    private func navIcon(_ name: String, id: String, label: LocalizedStringKey,
                         action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityIdentifier(id)
        .accessibilityLabel(Text(label, tableName: "Library"))
    }

    /// Sort order + preview style, shared by the nav-row button and the section-header menu.
    @ViewBuilder
    private var sortMenuItems: some View {
        Picker(selection: $sortRaw) {
            ForEach(LibrarySort.allCases) { s in
                Label { L(s.title) } icon: { Image(systemName: s.symbol) }
                    .tag(s.rawValue)
            }
        } label: {
            L("Sort by")
        }
        .pickerStyle(.inline)
        Picker(selection: $coverStyle) {
            LLabel("Pages", "doc.text").tag("pages")
            LLabel("Covers", "book.closed").tag("covers")
        } label: {
            L("View")
        }
        .pickerStyle(.inline)
    }

    private var navRow: some View {
        HStack(spacing: 2) {
            navIcon("sidebar.left", id: "sidebarToggle", label: "Sidebar") {
                withAnimation(Theme.Motion.smooth) {
                    columnVisibility = sidebarHidden ? .all : .detailOnly
                }
            }
            .padding(.leading, -12)
            Spacer()
            navIcon(searchOpen ? "xmark" : "magnifyingglass",
                    id: "searchButton", label: "Search") { toggleSearch() }
            Menu {
                sortMenuItems
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .hoverEffect(.highlight)
            .accessibilityIdentifier("sortButton")
            .accessibilityLabel(Text("Sort", tableName: "Library"))
            navIcon("gearshape", id: "settingsButton", label: "Settings") { showSettings = true }
                .padding(.trailing, -12)
        }
        .frame(height: 44)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            navRow
            Text(eyebrowText)
                .font(Theme.Font.eyebrow)
                .tracking(0.8)
                .foregroundStyle(Theme.Colors.textTertiary)
                .lineLimit(1)
                .padding(.top, 2)
            HStack(alignment: .lastTextBaseline, spacing: Theme.Space.m) {
                L("Library")
                    .font(Theme.Font.largeTitle)
                    .tracking(-0.6)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Theme.Space.m)
                newMenu
            }
        }
    }

    private var newMenu: some View {
        Menu {
            Button { startNewNotebook() } label: {
                Label {
                    L("New notebook")
                    L("Blank pages for handwriting")
                } icon: { Image(systemName: "square.and.pencil") }
            }
            .accessibilityIdentifier("newNotebookItem")
            Button { showImporter = true } label: {
                Label {
                    L("Import PDF")
                    L("From Files or iCloud Drive")
                } icon: { Image(systemName: "square.and.arrow.down") }
            }
            .accessibilityIdentifier("importPDFItem")
        } label: {
            PrimaryCapsuleLabel(key: "New", systemImage: "plus", showsChevron: true)
        }
        .menuOrder(.fixed)
        .hoverEffect(.lift)
        .accessibilityIdentifier("importButton")
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(Theme.Colors.textTertiary)
            TextField(text: $query) {
                L("Search notebooks")
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .foregroundStyle(Theme.Colors.textPrimary)
            .focused($searchFocused)
            .accessibilityIdentifier("searchField")
            Button { toggleSearch() } label: {
                if query.isEmpty {
                    L("Cancel").font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textSecondary)
                } else {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.Colors.textTertiary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("searchCancel")
            .accessibilityLabel(Text("Clear", tableName: "Library"))
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .background(Theme.Colors.surface,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous))
        .hairline(radius: Theme.Radius.field)
    }

    private var tabRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 22) {
                tab(title: L("All"), color: nil, selected: filter == .all, id: "chip-all") { selection = .all }
                tab(title: L("Recent"), color: nil, selected: filter == .recent, id: "chip-recent") { selection = .recent }
                ForEach(allFolders, id: \.self) { name in
                    tab(title: Text(name), color: dotColor(for: name),
                        selected: filter == .folder(name), id: "chip-\(name)") {
                        selection = .folder(name)
                    }
                }
                Button {
                    pendingMove = nil
                    newFolderName = ""
                    showNewFolder = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chip-new")
                .accessibilityLabel(Text("New Subject", tableName: "Library"))
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 44)
        .background(alignment: .bottom) {
            Rectangle().fill(Theme.Colors.rule).frame(height: Theme.Line.rule)
        }
    }

    private func tab(title: Text, color: Color?, selected: Bool, id: String,
                     action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(Theme.Motion.snappy) { action() }
        } label: {
            HStack(spacing: 7) {
                if let color {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(color).frame(width: 8, height: 8)
                }
                title
                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                    .lineLimit(1)
            }
            .frame(height: 44)
            .overlay(alignment: .bottom) {
                if selected {
                    Rectangle().fill(Theme.Colors.ruleStrong).frame(height: Theme.Line.section)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var sectionTitle: Text {
        switch filter {
        case .all: return L("All notebooks")
        case .recent: return L("Recent")
        case .folder(let n): return Text(n)
        }
    }

    private var sectionHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle().fill(Theme.Colors.ruleStrong).frame(height: Theme.Line.section)
            HStack(alignment: .lastTextBaseline, spacing: 10) {
                sectionTitle
                    .font(Theme.Font.title)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                Text(String(localized: "\(query.isEmpty ? scoped.count : visible.count) notebooks", table: "Library"))
                    .font(Theme.Font.number)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if filter != .recent && !scoped.isEmpty {
                    Menu {
                        sortMenuItems
                    } label: {
                        HStack(spacing: 4) {
                            L("Sort:").foregroundStyle(Theme.Colors.textSecondary)
                            L(sort.title).fontWeight(.semibold).foregroundStyle(Theme.Colors.textPrimary)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(Theme.Colors.textSecondary)
                        }
                        .font(Theme.Font.footnote)
                        .lineLimit(1)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .hoverEffect(.highlight)
                    .accessibilityIdentifier("sortMenuInline")
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if store.notebooks.isEmpty {
            emptyState
        } else if visible.isEmpty {
            if query.isEmpty {
                VStack(spacing: Theme.Space.s) {
                    Image(systemName: "tray")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .padding(.bottom, 4)
                    L("Nothing here yet")
                        .font(Theme.Font.serifHeadline)
                        .foregroundStyle(Theme.Colors.textPrimary)
                    L("Move a notebook here with its long-press menu.")
                        .font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .multilineTextAlignment(.center)
                    Button { showImporter = true } label: {
                        SecondaryButtonLabel(key: "Import PDF", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(TilePressStyle())
                    .padding(.top, Theme.Space.m)
                }
                .padding(.vertical, 56)
                .frame(maxWidth: .infinity)
                .background(dashedFrame)
            } else {
                ContentUnavailableView.search(text: query)
                    .padding(.top, 20)
            }
        } else {
            grid
        }
    }

    private var dashedFrame: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
            .strokeBorder(Theme.Colors.rule, style: StrokeStyle(lineWidth: 1, dash: [6, 5]))
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 230), spacing: Theme.Space.gridGutter)],
                  alignment: .leading, spacing: 28) {
            ForEach(visible) { nb in
                NotebookTile(
                    notebook: nb,
                    folders: allFolders,
                    zoomNamespace: zoomNamespace,
                    onOpen: { onOpen(nb) },
                    onRename: { renameText = nb.title; renaming = nb },
                    onStyle: { styling = nb },
                    onMove: { move(nb, to: $0) },
                    onNewFolder: { pendingMove = nb; newFolderName = ""; showNewFolder = true },
                    onExport: { export(nb) },
                    onDelete: { deleting = nb },
                    showsSubject: currentFolderName == nil
                )
            }
        }
        .animation(Theme.Motion.smooth, value: visible.map(\.id))
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Space.xl) {
            ZStack {
                BookCover(color: .plum, symbol: "function")
                    .frame(width: 76).rotationEffect(.degrees(-8)).offset(x: -50, y: 6)
                BookCover(color: .lagoon, symbol: "atom")
                    .frame(width: 76).rotationEffect(.degrees(8)).offset(x: 50, y: 6)
                BookCover(color: .ink, symbol: "book.closed")
                    .frame(width: 76).offset(y: -6)
            }
            .frame(height: 136)
            .accessibilityHidden(true)

            VStack(spacing: Theme.Space.s) {
                L("No notebooks yet")
                    .font(Theme.Font.display)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .multilineTextAlignment(.center)
                L("Import a PDF and start studying with your Pencil.")
                    .font(Theme.Font.callout)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: Theme.Space.m) {
                Button { showImporter = true } label: {
                    PrimaryCapsuleLabel(key: "Import PDF", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(TilePressStyle())
                .accessibilityIdentifier("emptyImportButton")
                Button { startNewNotebook() } label: {
                    SecondaryButtonLabel(key: "New notebook", systemImage: "square.and.pencil")
                }
                .buttonStyle(TilePressStyle())
                .accessibilityIdentifier("emptyNewButton")
            }
            HStack(spacing: 10) {
                Rectangle().fill(Theme.Colors.rule).frame(width: 28, height: 1)
                Eyebrow("Or drop PDFs anywhere on this page")
                Rectangle().fill(Theme.Colors.rule).frame(width: 28, height: 1)
            }
            .padding(.top, Theme.Space.xs)
        }
        .frame(maxWidth: 420)
        .padding(.vertical, 64)
        .padding(.horizontal, Theme.Space.xxl)
        .frame(maxWidth: .infinity)
        .background(dashedFrame)
    }

    // MARK: Export overlay

    @ViewBuilder
    private var exportOverlay: some View {
        if let title = exportingTitle {
            ZStack {
                Color.black.opacity(0.18).ignoresSafeArea()
                VStack(spacing: Theme.Space.m) {
                    ProgressView(value: exportProgress)
                        .progressViewStyle(.linear)
                        .tint(Theme.Colors.accent)
                        .frame(width: 200)
                    L("Exporting PDF…")
                        .font(Theme.Font.subhead)
                        .foregroundStyle(Theme.Colors.textPrimary)
                    Text(title)
                        .font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .lineLimit(1)
                }
                .padding(Theme.Space.xxl)
                .floatingChrome(radius: Theme.Radius.card)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("exportProgress")
            }
            .transition(.opacity)
        }
    }

    // MARK: Actions

    private func runPendingStart() {
        guard let start = pendingStart else { return }
        pendingStart = nil
        switch start {
        case .newNotebook: startNewNotebook()
        case .importPDF: showImporter = true
        }
    }

    private func importURLs(_ urls: [URL]) {
        let target = currentFolderName
        withAnimation(Theme.Motion.fade) { importingCount += urls.count }
        Task {
            var failures: [String] = []
            var imported = false
            for url in urls {
                do {
                    try await store.importPDFAsync(from: url, folder: target)
                    imported = true
                } catch {
                    let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    failures.append("\(url.lastPathComponent): \(reason)")
                }
                importingCount -= 1
            }
            if imported { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            if !failures.isEmpty {
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                importError = failures.joined(separator: "\n")
            }
        }
    }

    private func toggleSearch() {
        withAnimation(Theme.Motion.smooth) {
            if searchOpen {
                query = ""
                searchOpen = false
                searchFocused = false
            } else {
                searchOpen = true
            }
        }
        if searchOpen { searchFocused = true }
    }

    private func startNewNotebook() {
        let date = Date().formatted(.dateTime.day().month(.abbreviated))
        newNotebookName = String(localized: "Untitled", table: "Library") + " " + date
        showNewNotebook = true
    }

    private func createBlankNotebook() {
        do {
            let nb = try store.createBlankNotebook(title: newNotebookName, folder: currentFolderName)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onOpen(nb)
        } catch {
            importError = error.localizedDescription
        }
    }

    private func commitRename() {
        guard var nb = renaming else { return }
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renaming = nil
        guard !name.isEmpty else { return }
        nb.title = name
        store.update(nb)
    }

    private func move(_ nb: Notebook, to folder: String?) {
        var copy = nb
        copy.folder = folder
        withAnimation(Theme.Motion.smooth) { store.update(copy) }
    }

    private func commitNewFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = pendingMove
        pendingMove = nil
        guard !name.isEmpty else { return }
        if !allFolders.contains(name) {
            extraFoldersRaw = (extraFolders + [name]).joined(separator: "\n")
        }
        if let target { move(target, to: name) }
        selection = .folder(name)
    }

    private func deleteFolder(_ name: String) {
        extraFoldersRaw = extraFolders.filter { $0 != name }.joined(separator: "\n")
        for nb in store.notebooks where nb.folder == name {
            move(nb, to: nil)
        }
        if selection == .folder(name) { selection = .all }
    }

    private func export(_ nb: Notebook) {
        guard exportingTitle == nil else { return }
        exportProgress = 0
        withAnimation(Theme.Motion.fade) { exportingTitle = nb.title }
        Task {
            do {
                let url = try await PDFExporter.export(notebook: nb, store: store) { p in
                    Task { @MainActor in exportProgress = p }
                }
                withAnimation(Theme.Motion.fade) { exportingTitle = nil }
                try? await Task.sleep(nanoseconds: 250_000_000)
                SharePresenter.present(url: url)
            } catch {
                withAnimation(Theme.Motion.fade) { exportingTitle = nil }
                exportError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}
