import SwiftUI
import UniformTypeIdentifiers

extension LibraryView {

    // MARK: Banners

    func showBanner(_ b: LibraryBanner) {
        bannerTask?.cancel()
        bannerExpanded = false
        banner = b
        guard !b.persistent else { return }
        let id = b.id
        let delay: UInt64 = b.isError ? 9_000_000_000 : 5_000_000_000
        bannerTask = Task {
            try? await Task.sleep(nanoseconds: delay)
            if !Task.isCancelled, banner?.id == id, !bannerExpanded { banner = nil }
        }
    }

    func showError(_ text: String, detail: String? = nil) {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        showBanner(LibraryBanner(icon: "exclamationmark.triangle", text: text, detail: detail, isError: true))
    }

    func dismissBanner() {
        bannerTask?.cancel()
        banner = nil
    }

    func handleBannerAction(_ action: BannerAction) {
        switch action {
        case .undoTrash(let ids):
            withAnimation(Theme.Motion.smooth) { ids.forEach { store.restore($0) } }
            dismissBanner()
        case .undoImport(let ids):
            withAnimation(Theme.Motion.smooth) { ids.forEach { store.delete($0); CoverCache.invalidate($0) } }
            dismissBanner()
        case .open(let id):
            if let nb = store.notebooks.first(where: { $0.id == id }) { onOpen(nb) }
            dismissBanner()
        case .toggleDetail:
            withAnimation(Theme.Motion.snappy) { bannerExpanded.toggle() }
            if bannerExpanded { bannerTask?.cancel() }
        }
    }

    func after(_ milliseconds: UInt64, _ block: @escaping @MainActor () -> Void) {
        Task {
            try? await Task.sleep(nanoseconds: milliseconds * 1_000_000)
            block()
        }
    }

    func runPendingStart() {
        guard let start = pendingStart else { return }
        pendingStart = nil
        switch start {
        case .newNotebook: showNewPopover = true
        case .importPDF: showImporter = true
        }
    }

    // MARK: Import

    /// Imports PDFs one by one (each shows as a placeholder card); success and failure end in banners.
    func importURLs(_ urls: [URL], folder: String?, title: String? = nil) {
        guard !urls.isEmpty else { return }
        let placeholders = urls.map { PendingImport(name: title ?? $0.deletingPathExtension().lastPathComponent) }
        withAnimation(Theme.Motion.fade) { pendingImports += placeholders }
        Task {
            var added: [Notebook] = []
            var failures: [String] = []
            for (url, p) in zip(urls, placeholders) {
                do {
                    let nb = try await store.importPDFAsync(from: url, title: title, folder: folder)
                    added.append(nb)
                } catch {
                    let reason = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    failures.append("\(url.lastPathComponent): \(reason)")
                }
                TempFiles.cleanup(url)
                withAnimation(Theme.Motion.fade) { pendingImports.removeAll { $0.id == p.id } }
            }
            if !added.isEmpty { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            if !failures.isEmpty {
                let first = failures[0]
                let text: String
                if failures.count == 1 {
                    text = String(localized: "Couldn't open this PDF", table: "Library")
                } else {
                    text = String(localized: "\(failures.count) PDFs couldn't be opened", table: "Library")
                }
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                showBanner(LibraryBanner(icon: "exclamationmark.triangle", text: text,
                                         detail: failures.count == 1 ? first : failures.joined(separator: "\n"),
                                         isError: true))
            } else if !added.isEmpty {
                let text = added.count == 1
                    ? String(localized: "Added “\(added[0].title)”", table: "Library")
                    : String(localized: "Added \(added.count) notebooks", table: "Library")
                var actions: [(String, BannerAction)] = []
                if added.count == 1 {
                    actions.append((String(localized: "Open", table: "Library"), .open(added[0].id)))
                }
                actions.append((String(localized: "Undo", table: "Library"), .undoImport(added.map(\.id))))
                showBanner(LibraryBanner(icon: "checkmark.circle", text: text, actions: actions))
            }
        }
    }

    func importImages(_ images: [UIImage], namePrefix: String) {
        guard !images.isEmpty else { return }
        let date = Date().formatted(.dateTime.day().month(.abbreviated).hour().minute())
        let name = "\(namePrefix) \(date)"
        let folder = currentFolderName
        Task {
            let url = await Task.detached(priority: .userInitiated) {
                ImagePDF.make(images: images, name: name)
            }.value
            if let url {
                importURLs([url], folder: folder, title: name)
            } else {
                showError(String(localized: "Couldn't create a PDF from these images", table: "Library"))
            }
        }
    }

    func pasteImport() {
        let name = String(localized: "Pasted", table: "Library") + " " + Date().formatted(.dateTime.day().month(.abbreviated))
        if let url = PasteImport.makeFile(name: name) {
            importURLs([url], folder: currentFolderName, title: name)
        } else {
            showError(String(localized: "Nothing to paste — copy a PDF or an image first", table: "Library"))
        }
    }

    /// "Open in FlowPen" / Files: copy to a private temp file first (the source may vanish), then ask where to save.
    func handleIncoming(_ url: URL) {
        guard url.isFileURL else { return }
        Task {
            let copied: URL? = await Task.detached(priority: .userInitiated) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let dir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("FlowPenIncoming-\(UUID().uuidString)", isDirectory: true)
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    let dest = dir.appendingPathComponent(url.lastPathComponent)
                    try FileManager.default.copyItem(at: url, to: dest)
                    return dest
                } catch { return nil }
            }.value
            guard let copied else {
                showError(String(localized: "Couldn't open this PDF", table: "Library"))
                return
            }
            var files = incoming?.files ?? []
            files.append(copied)
            incoming = IncomingPDFs(files: files)
        }
    }

    // MARK: New notebook

    func suggestedNotebookName() -> String {
        if let last = store.notebooks.first?.title,
           let range = last.range(of: #"\d+\s*$"#, options: .regularExpression),
           let n = Int(last[range].trimmingCharacters(in: .whitespaces)),
           range.lowerBound != last.startIndex {
            return String(last[..<range.lowerBound]) + String(n + 1)
        }
        let date = Date().formatted(.dateTime.day().month(.abbreviated))
        return String(localized: "Untitled", table: "Library") + " " + date
    }

    func createNotebook(_ spec: NewNotebookSpec) {
        do {
            let nb = try store.createBlankNotebook(title: spec.name, folder: spec.subject,
                                                   paper: spec.paper, size: spec.size, pageCount: spec.pages,
                                                   color: spec.color, symbol: spec.symbol)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            showNewPopover = false
            after(280) { onOpen(nb) }
        } catch {
            showError(error.localizedDescription)
        }
    }

    func handlePopoverImport(_ source: ImportSource) {
        showNewPopover = false
        after(300) {
            switch source {
            case .files: showImporter = true
            case .scan: showScanner = true
            case .photos: showPhotos = true
            case .paste: pasteImport()
            }
        }
    }

    // MARK: Search

    func toggleSearch() {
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

    // MARK: Cards

    func env(for nb: Notebook) -> TileEnv {
        var e = TileEnv(folders: allFolders, zoomNamespace: zoomNamespace)
        e.selecting = selecting
        e.isSelected = selectedIDs.contains(nb.id)
        e.isRenaming = renamingID == nb.id
        e.showsSubject = currentFolderName == nil && !isCompact
        e.subjectColor = nb.folder.flatMap { folderColor($0)?.fill }
        e.dragPayload = (selecting && e.isSelected) ? NotebookDrag.payload(Array(selectedIDs)) : nil
        return e
    }

    func actions(for nb: Notebook) -> TileActions {
        let showInSubject: (() -> Void)? = {
            guard let f = nb.folder, filter == .all || filter == .recent || filter == .favorites else { return nil }
            return { withAnimation(Theme.Motion.snappy) { selection = .folder(f) } }
        }()
        return TileActions(
            open: { onOpen(nb) },
            toggleSelect: { toggleSelect(nb.id) },
            startRename: { after(260) { renameText = nb.title; renamingID = nb.id } },
            commitRename: { commitRename(nb.id) },
            cancelRename: { renamingID = nil },
            style: { after(320) { stylingID = nb.id } },
            move: { move([nb.id], to: $0) },
            newFolder: { pendingMove = [nb.id]; startNewFolder() },
            export: { export([nb]) },
            duplicate: { duplicate([nb]) },
            favorite: { store.setFavorite(nb.favorite != true, for: nb.id) },
            trash: { trash([nb]) },
            showInSubject: showInSubject)
    }

    func stylePopoverBinding(_ nb: Notebook) -> Binding<Bool> {
        Binding(get: { stylingID == nb.id },
                set: { if !$0 && stylingID == nb.id { stylingID = nil } })
    }

    func commitRename(_ id: UUID) {
        guard renamingID == id, var nb = store.notebooks.first(where: { $0.id == id }) else { return }
        renamingID = nil
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != nb.title else { return }
        nb.title = name
        store.update(nb)
    }

    // MARK: Bulk operations

    func move(_ ids: [UUID], to folder: String?) {
        withAnimation(Theme.Motion.smooth) {
            for id in ids {
                if var nb = store.notebooks.first(where: { $0.id == id }) {
                    nb.folder = folder
                    store.update(nb)
                }
            }
        }
        let name = folder ?? String(localized: "Unfiled", table: "Library")
        showBanner(LibraryBanner(icon: "folder",
                                 text: String(localized: "Moved \(ids.count) to \(name)", table: "Library")))
    }

    func trash(_ list: [Notebook]) {
        guard !list.isEmpty else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let ids = list.map(\.id)
        withAnimation(Theme.Motion.smooth) {
            ids.forEach { store.moveToTrash($0) }
            selectedIDs.subtract(ids)
        }
        let text = list.count == 1
            ? String(localized: "“\(list[0].title)” moved to Recently Deleted", table: "Library")
            : String(localized: "\(list.count) notebooks moved to Recently Deleted", table: "Library")
        showBanner(LibraryBanner(icon: "trash", text: text,
                                 actions: [(String(localized: "Undo", table: "Library"), .undoTrash(ids))]))
        if selecting && selectedIDs.isEmpty { exitSelect() }
    }

    func duplicate(_ list: [Notebook]) {
        Task {
            var made = 0
            for nb in list {
                let title = nb.title + " " + String(localized: "copy", table: "Library")
                if (try? await store.duplicate(nb.id, title: title)) != nil { made += 1 }
            }
            if made > 0 {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                showBanner(LibraryBanner(icon: "plus.square.on.square",
                                         text: String(localized: "Duplicated \(made) notebooks", table: "Library")))
            } else {
                showError(String(localized: "Couldn't duplicate the notebook", table: "Library"))
            }
        }
    }

    func export(_ list: [Notebook]) {
        guard exportingTitle == nil, !list.isEmpty else { return }
        exportProgress = 0
        withAnimation(Theme.Motion.fade) {
            exportingTitle = list.count == 1 ? list[0].title : "\(list.count)"
        }
        Task {
            var urls: [URL] = []
            do {
                for (i, nb) in list.enumerated() {
                    let base = Double(i) / Double(list.count)
                    let span = 1.0 / Double(list.count)
                    let url = try await PDFExporter.export(notebook: nb, store: store) { p in
                        Task { @MainActor in exportProgress = base + p * span }
                    }
                    urls.append(url)
                }
                withAnimation(Theme.Motion.fade) { exportingTitle = nil }
                try? await Task.sleep(nanoseconds: 250_000_000)
                SharePresenter.present(urls: urls)
            } catch {
                withAnimation(Theme.Motion.fade) { exportingTitle = nil }
                showError(String(localized: "Export failed", table: "Library"),
                          detail: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
        }
    }

    // MARK: Select mode

    func enterSelect() {
        withAnimation(Theme.Motion.snappy) {
            selecting = true
            selectedIDs = []
            renamingID = nil
        }
    }

    func exitSelect() {
        withAnimation(Theme.Motion.snappy) {
            selecting = false
            selectedIDs = []
        }
    }

    func toggleSelect(_ id: UUID) {
        UISelectionFeedbackGenerator().selectionChanged()
        if selectedIDs.contains(id) { selectedIDs.remove(id) } else { selectedIDs.insert(id) }
    }

    func selectAllVisible() {
        let all = Set(visible.map(\.id))
        selectedIDs = selectedIDs == all ? [] : all
    }

    // MARK: Subjects

    func startNewFolder() {
        newFolderName = ""
        newFolderColor = Theme.TileColor.allCases[(allFolders.count) % Theme.TileColor.allCases.count]
        withAnimation(Theme.Motion.snappy) { creatingFolder = true }
    }

    func cancelNewFolder() {
        pendingMove = []
        withAnimation(Theme.Motion.snappy) { creatingFolder = false }
    }

    func commitNewFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { cancelNewFolder(); return }
        if !allFolders.contains(name) {
            extraFoldersRaw = (extraFolders + [name]).joined(separator: "\n")
        }
        var colors = FolderColors.decode(folderColorsRaw)
        colors[name] = newFolderColor.rawValue
        folderColorsRaw = FolderColors.encode(colors)
        let moving = pendingMove
        pendingMove = []
        if !moving.isEmpty { move(moving, to: name) }
        withAnimation(Theme.Motion.snappy) {
            creatingFolder = false
            selection = .folder(name)
        }
    }

    func deleteFolder(_ name: String) {
        extraFoldersRaw = extraFolders.filter { $0 != name }.joined(separator: "\n")
        var colors = FolderColors.decode(folderColorsRaw)
        colors[name] = nil
        folderColorsRaw = FolderColors.encode(colors)
        for nb in store.notebooks where nb.folder == name {
            var copy = nb
            copy.folder = nil
            store.update(copy)
        }
        if selection == .folder(name) { selection = .all }
    }

    // MARK: Drops onto subjects

    func dropHover(_ key: String, _ targeted: Bool) {
        if targeted { dropTargetKey = key }
        else if dropTargetKey == key { dropTargetKey = nil }
    }
}

/// Collects results of several asynchronous item-provider loads.
private final class DropCollector: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var urls: [URL] = []
    private(set) var strings: [String] = []
    func add(url: URL) { lock.lock(); urls.append(url); lock.unlock() }
    func add(string: String) { lock.lock(); strings.append(string); lock.unlock() }
}

extension LibraryView {
    /// Handles a drop on a subject: dragged notebooks move there, dropped PDFs import into it.
    func handleDrop(_ providers: [NSItemProvider], folder: String?) {
        let collector = DropCollector()
        let group = DispatchGroup()
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.pdf.identifier) {
                group.enter()
                // The provider's file is deleted when this handler returns, so copy it right here.
                _ = p.loadFileRepresentation(forTypeIdentifier: UTType.pdf.identifier) { url, _ in
                    if let url {
                        let dir = FileManager.default.temporaryDirectory
                            .appendingPathComponent("FlowPenDrop-\(UUID().uuidString)", isDirectory: true)
                        let dest = dir.appendingPathComponent(p.suggestedName.map { $0 + ".pdf" } ?? url.lastPathComponent)
                        if (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil,
                           (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                            collector.add(url: dest)
                        }
                    }
                    group.leave()
                }
            } else if p.canLoadObject(ofClass: String.self) {
                group.enter()
                _ = p.loadObject(ofClass: String.self) { string, _ in
                    if let string { collector.add(string: string) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            let ids = NotebookDrag.ids(from: collector.strings)
            let pdfs = collector.urls.filter { $0.pathExtension.lowercased() == "pdf" }
            MainActor.assumeIsolated {
                if !ids.isEmpty {
                    move(ids, to: folder)
                    exitSelect()
                }
                if !pdfs.isEmpty { importURLs(pdfs, folder: folder) }
            }
        }
    }
}

extension View {
    /// Makes a sidebar row / tab accept PDFs (import into the subject) and dragged notebooks (move).
    func subjectDrop(key: String, folder: String?, view: LibraryView) -> some View {
        self.onDrop(of: [UTType.pdf, UTType.plainText],
                    isTargeted: Binding(get: { view.dropTargetKey == key },
                                        set: { view.dropHover(key, $0) })) { providers in
            view.handleDrop(providers, folder: folder)
            return true
        }
    }
}
