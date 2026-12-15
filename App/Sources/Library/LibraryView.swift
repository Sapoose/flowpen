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

    @State private var selection: LibraryFilter? = .all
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

    private var filter: LibraryFilter { selection ?? .all }

    // MARK: Derived data

    private var extraFolders: [String] {
        extraFoldersRaw.split(separator: "\n").map(String.init)
    }

    private var allFolders: [String] {
        Array(Set(store.folders + extraFolders)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private var scoped: [Notebook] {
        switch filter {
        case .all: return store.notebooks
        case .recent: return Array(store.notebooks.prefix(12))
        case .folder(let name): return store.notebooks.filter { $0.folder == name }
        }
    }

    private var visible: [Notebook] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = q.isEmpty ? scoped : scoped.filter { $0.title.localizedCaseInsensitiveContains(q) }
        return base.sorted { $0.openedAt > $1.openedAt }
    }

    private var currentFolderName: String? {
        if case .folder(let n) = filter { return n }
        return nil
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
        .fullScreenCover(isPresented: $showSettings) {
            SettingsView()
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
        List(selection: $selection) {
            Section {
                sidebarRow(.all, title: L("All Notebooks"), symbol: "books.vertical", id: "folder-all")
                sidebarRow(.recent, title: L("Recent"), symbol: "clock", id: "folder-recent")
            }
            Section {
                ForEach(allFolders, id: \.self) { name in
                    HStack(spacing: 10) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(dotColor(for: name)).frame(width: 8, height: 8)
                        Text(name)
                            .fontWeight(selection == .folder(name) ? .semibold : .regular)
                            .foregroundStyle(Theme.Colors.textPrimary)
                        Spacer()
                    }
                    .tag(LibraryFilter.folder(name))
                    .listRowBackground(rowBackground(selection == .folder(name)))
                    .accessibilityIdentifier("folder-\(name)")
                    .contextMenu {
                        Button(role: .destructive) { deleteFolder(name) } label: {
                            LLabel("Delete Subject", "trash")
                        }
                    }
                }
                Button {
                    pendingMove = nil
                    newFolderName = ""
                    showNewFolder = true
                } label: {
                    LLabel("New Subject", "plus")
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                .accessibilityIdentifier("newFolderButton")
            } header: {
                L("Subjects")
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(Theme.Colors.bg)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.Colors.rule).frame(width: 1).ignoresSafeArea()
        }
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            Text("FlowPen")
                .font(Theme.Font.title)
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 6)
                .background(Theme.Colors.bg)
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 260)
    }

    private func sidebarRow(_ value: LibraryFilter, title: Text, symbol: String, id: String) -> some View {
        Label(title: { title.fontWeight(selection == value ? .semibold : .regular) },
              icon: { Image(systemName: symbol) })
            .foregroundStyle(Theme.Colors.textPrimary)
            .tag(value)
            .listRowBackground(rowBackground(selection == value))
            .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private func rowBackground(_ selected: Bool) -> some View {
        if selected {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Theme.Colors.accentSoft)
                .padding(.horizontal, 8)
        } else {
            Color.clear
        }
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
                    searchField.padding(.top, 16)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
                if columnVisibility == .detailOnly { tabRow.padding(.top, 14) }
                sectionHeader.padding(.top, columnVisibility == .detailOnly ? 28 : 24)
                content.padding(.top, 20)
            }
            .padding(.horizontal, Theme.Space.screenMargin)
            .padding(.bottom, Theme.Space.xxxl)
        }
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
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Theme.Colors.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .padding(Theme.Space.m)
                    .allowsHitTesting(false)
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
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityLabel(Text(label, tableName: "Library"))
    }

    private var navRow: some View {
        HStack(spacing: 0) {
            navIcon("sidebar.left", id: "sidebarToggle", label: "Sidebar") {
                withAnimation(Theme.Motion.smooth) {
                    columnVisibility = (columnVisibility == .detailOnly) ? .all : .detailOnly
                }
            }
            .padding(.leading, -12)
            Spacer()
            Menu {
                Section {
                    Button {} label: { LLabel("Recently opened", "checkmark") }
                }
                Picker(selection: $coverStyle) {
                    LLabel("Pages", "doc.text").tag("pages")
                    LLabel("Covers", "book.closed").tag("covers")
                } label: {
                    L("View")
                }
                .pickerStyle(.inline)
            } label: {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityIdentifier("sortButton")
            .accessibilityLabel(Text("Sort", tableName: "Library"))
            navIcon("gearshape", id: "settingsButton", label: "Settings") { showSettings = true }
                .padding(.trailing, -12)
        }
        .frame(height: 44)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            navRow
            Text(eyebrowText)
                .font(Theme.Font.eyebrow)
                .tracking(0.8)
                .foregroundStyle(Theme.Colors.textTertiary)
                .lineLimit(1)
            HStack(alignment: .lastTextBaseline, spacing: Theme.Space.m) {
                L("Library")
                    .font(.system(size: 44, weight: .semibold, design: .serif))
                    .tracking(-1)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: Theme.Space.m)
                navIcon(searchOpen ? "magnifyingglass.circle.fill" : "magnifyingglass",
                        id: "searchButton", label: "Search") { toggleSearch() }
                Menu {
                    Button { startNewNotebook() } label: { LLabel("New notebook", "square.and.pencil") }
                        .accessibilityIdentifier("newNotebookItem")
                    Button { showImporter = true } label: { LLabel("Import PDF", "square.and.arrow.down") }
                        .accessibilityIdentifier("importPDFItem")
                } label: {
                    PrimaryCapsuleLabel(key: "New", systemImage: "plus")
                }
                .accessibilityIdentifier("importButton")
            }
        }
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
                        .frame(height: 44)
                }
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
        Button(action: action) {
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
                Text(String(localized: "\(scoped.count) notebooks", table: "Library"))
                    .font(Theme.Font.number)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    L("Sort:").foregroundStyle(Theme.Colors.textSecondary)
                    L("Recently opened").fontWeight(.semibold).foregroundStyle(Theme.Colors.textPrimary)
                }
                .font(Theme.Font.footnote)
                .lineLimit(1)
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
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(Theme.Colors.textTertiary)
                    L("Nothing here yet")
                        .font(Theme.Font.serifHeadline)
                        .foregroundStyle(Theme.Colors.textPrimary)
                    L("Move a notebook here with its long-press menu.")
                        .font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 60)
            } else {
                ContentUnavailableView.search(text: query)
                    .padding(.top, 20)
            }
        } else {
            grid
        }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 220), spacing: Theme.Space.gridGutter)],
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
                    onDelete: { deleting = nb }
                )
            }
        }
        .animation(Theme.Motion.smooth, value: visible.map(\.id))
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Space.xl) {
            ZStack {
                BookCover(color: .plum, symbol: "function")
                    .frame(width: 72).rotationEffect(.degrees(-8)).offset(x: -46, y: 4)
                BookCover(color: .lagoon, symbol: "atom")
                    .frame(width: 72).rotationEffect(.degrees(8)).offset(x: 46, y: 4)
                BookCover(color: .ink, symbol: "book.closed")
                    .frame(width: 72).offset(y: -6)
            }
            .frame(height: 130)
            .padding(.top, 30)

            VStack(spacing: Theme.Space.s) {
                L("No notebooks yet")
                    .font(Theme.Font.serifHeadline)
                    .foregroundStyle(Theme.Colors.textPrimary)
                L("Import a PDF and start studying with your Pencil.")
                    .font(Theme.Font.callout)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            HStack(spacing: Theme.Space.m) {
                Button { startNewNotebook() } label: {
                    PrimaryCapsuleLabel(key: "New notebook", systemImage: "square.and.pencil")
                }
                .buttonStyle(TilePressStyle())
                .accessibilityIdentifier("emptyNewButton")
                Button { showImporter = true } label: {
                    L("Import PDF")
                        .font(Theme.Font.subhead)
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .padding(.horizontal, 16)
                        .frame(height: 42)
                        .hairline(radius: Theme.Radius.button)
                }
                .buttonStyle(TilePressStyle())
                .accessibilityIdentifier("emptyImportButton")
            }
        }
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity)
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
