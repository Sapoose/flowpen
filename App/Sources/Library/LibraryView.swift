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
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var query = ""

    @State private var showImporter = false
    @State private var importError: String?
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

    private var titleText: Text {
        switch filter {
        case .all: return L("Notebooks")
        case .recent: return L("Recent")
        case .folder(let n): return Text(n)
        }
    }

    // MARK: Body

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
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
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .presentationDetents([.medium, .large])
        }
        .sheet(item: $styling) { nb in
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
                        Circle().fill(dotColor(for: name)).frame(width: 10, height: 10)
                        Text(name).foregroundStyle(Theme.Colors.textPrimary)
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
        .navigationTitle(Text("FlowPen"))
    }

    private func sidebarRow(_ value: LibraryFilter, title: Text, symbol: String, id: String) -> some View {
        Label(title: { title }, icon: { Image(systemName: symbol) })
            .tag(value)
            .listRowBackground(rowBackground(selection == value))
            .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private func rowBackground(_ selected: Bool) -> some View {
        if selected {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Theme.Colors.accentSoft)
                .padding(.horizontal, 8)
        } else {
            Color.clear
        }
    }

    private func dotColor(for folder: String) -> Color {
        store.notebooks.first(where: { $0.folder == folder })?.color.bottom ?? Theme.Colors.textTertiary
    }

    // MARK: Detail

    private var detail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                header
                if columnVisibility == .detailOnly { chipRow }
                content
            }
            .padding(.horizontal, Theme.Space.screenMargin)
            .padding(.bottom, Theme.Space.xxxl)
        }
        .background(Theme.Colors.bg.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .toolbar,
                    prompt: Text("Search notebooks", tableName: "Library"))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {} label: { LLabel("Recent", "checkmark") }
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                }
                .accessibilityIdentifier("sortButton")
                .accessibilityLabel(Text("Sort", tableName: "Library"))
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityIdentifier("settingsButton")
                .accessibilityLabel(Text("Settings", tableName: "Library"))
            }
        }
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
                RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                    .strokeBorder(Theme.Colors.accent, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .padding(Theme.Space.m)
                    .allowsHitTesting(false)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                titleText
                    .font(Theme.Font.display)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                if !scoped.isEmpty {
                    Text(String(localized: "\(scoped.count) notebooks", table: "Library"))
                        .font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
            }
            Spacer(minLength: Theme.Space.m)
            Button { showImporter = true } label: {
                PrimaryCapsuleLabel(key: "Import PDF", systemImage: "plus")
            }
            .buttonStyle(TilePressStyle())
            .accessibilityIdentifier("importButton")
        }
        .padding(.top, Theme.Space.s)
    }

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Theme.Space.s) {
                chip(title: L("All"), selected: filter == .all, id: "chip-all") { selection = .all }
                chip(title: L("Recent"), selected: filter == .recent, id: "chip-recent") { selection = .recent }
                ForEach(allFolders, id: \.self) { name in
                    chip(title: Text(name), selected: filter == .folder(name), id: "chip-\(name)") {
                        selection = .folder(name)
                    }
                }
                Button {
                    pendingMove = nil
                    newFolderName = ""
                    showNewFolder = true
                } label: {
                    Image(systemName: "plus")
                        .font(Theme.Font.chip)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(width: Theme.Size.chipHeight, height: Theme.Size.chipHeight)
                        .background(Theme.Colors.surfaceSunken, in: Capsule())
                }
                .accessibilityIdentifier("chip-new")
                .accessibilityLabel(Text("New Subject", tableName: "Library"))
            }
        }
    }

    private func chip(title: Text, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            title
                .font(Theme.Font.chip)
                .foregroundStyle(selected ? Theme.Colors.accent : Theme.Colors.textSecondary)
                .padding(.horizontal, 14)
                .frame(height: Theme.Size.chipHeight)
                .background(selected ? Theme.Colors.accentSoft : Theme.Colors.surfaceSunken, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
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
                        .font(Theme.Font.headline)
                        .foregroundStyle(Theme.Colors.textSecondary)
                    L("Move a notebook here with its long-press menu.")
                        .font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 80)
            } else {
                ContentUnavailableView.search(text: query)
                    .padding(.top, 40)
            }
        } else {
            grid
        }
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 220), spacing: Theme.Space.gridGutter)],
                  alignment: .leading, spacing: 26) {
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
        .padding(.top, Theme.Space.s)
        .animation(Theme.Motion.smooth, value: visible.map(\.id))
    }

    private var emptyState: some View {
        VStack(spacing: Theme.Space.xl) {
            ZStack {
                emptyTile(.plum, symbol: "function", angle: -8, dx: -46)
                emptyTile(.lagoon, symbol: "atom", angle: 8, dx: 46)
                emptyTile(.ink, symbol: "book.closed", angle: 0, dx: 0)
            }
            .frame(height: 130)
            .padding(.top, 40)

            VStack(spacing: Theme.Space.s) {
                L("No notebooks yet")
                    .font(Theme.Font.title)
                    .foregroundStyle(Theme.Colors.textPrimary)
                L("Import a PDF and start studying with your Pencil.")
                    .font(Theme.Font.callout)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .multilineTextAlignment(.center)
            }
            Button { showImporter = true } label: {
                PrimaryCapsuleLabel(key: "Import PDF", systemImage: "plus")
            }
            .buttonStyle(TilePressStyle())
            .accessibilityIdentifier("emptyImportButton")
        }
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity)
    }

    private func emptyTile(_ color: Theme.TileColor, symbol: String, angle: Double, dx: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(color.gradient)
            .frame(width: 72, height: 96)
            .overlay(Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(.white))
            .elevation(.mid)
            .rotationEffect(.degrees(angle))
            .offset(x: dx, y: angle == 0 ? -6 : 4)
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
        var failures: [String] = []
        var imported = false
        for url in urls {
            do {
                try store.importPDF(from: url, folder: currentFolderName)
                imported = true
            } catch {
                let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                failures.append("\(url.lastPathComponent): \(reason)")
            }
        }
        if imported { UINotificationFeedbackGenerator().notificationOccurred(.success) }
        if !failures.isEmpty {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            importError = failures.joined(separator: "\n")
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
