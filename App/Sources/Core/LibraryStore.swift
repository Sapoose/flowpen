import Foundation
import PDFKit
import UIKit

/// Owns the notebook list (index.json) and each notebook's folder:
///
///   Application Support/Notebooks/
///     index.json                      [Notebook]
///     <uuid>/document.pdf             original PDF, never modified
///     <uuid>/meta.json                NotebookMeta (page order, inserted pages)
///     <uuid>/ink/<pageID>.drawing     PKDrawing.dataRepresentation() per page
///     <uuid>/ai/threads.json          [AIThread]
///     <uuid>/ai/<file>.jpg            crops sent to the AI
///     <uuid>/cover.jpg                first-page thumbnail for the library tile
///     <uuid>/blank.marker             (blank notebooks only) file content = PaperStyle raw value
///
/// v2 additions (all optional / additive, old files still decode):
///   Notebook.favorite, Notebook.deletedAt        ("Recently Deleted": `notebooks` = active, `trashed` = deleted)
///   NotebookMeta.paperStyle / pageStyles          paper template of blank pages (see `PaperStyle` in Models.swift:
///                                                 the EDITOR draws lined/grid/dotted/cornell/graph behind the ink;
///                                                 effective style = `meta.style(for: pageID)`; new pages inserted after
///                                                 a blank page should copy `pageStyles[prevPage]` into their own entry)
@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    /// Active notebooks (not in the trash), most recently opened first.
    @Published private(set) var notebooks: [Notebook] = []
    /// "Recently Deleted" (30 days), most recently deleted first.
    @Published private(set) var trashed: [Notebook] = []
    /// Everything in index.json.
    private var all: [Notebook] = [] {
        didSet {
            notebooks = all.filter { $0.deletedAt == nil }
            trashed = all.filter { $0.deletedAt != nil }.sorted { ($0.deletedAt ?? .distantPast) > ($1.deletedAt ?? .distantPast) }
        }
    }
    static let trashDays = 30

    let root: URL
    private let fm = FileManager.default

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notebooks", isDirectory: true)
        self.root = base
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        load()
        purgeExpiredTrash()
    }

    // MARK: Paths

    func folder(for id: UUID) -> URL { root.appendingPathComponent(id.uuidString, isDirectory: true) }
    func pdfURL(for id: UUID) -> URL { folder(for: id).appendingPathComponent("document.pdf") }
    func metaURL(for id: UUID) -> URL { folder(for: id).appendingPathComponent("meta.json") }
    func inkFolder(for id: UUID) -> URL { folder(for: id).appendingPathComponent("ink", isDirectory: true) }
    func aiFolder(for id: UUID) -> URL { folder(for: id).appendingPathComponent("ai", isDirectory: true) }
    func coverURL(for id: UUID) -> URL { folder(for: id).appendingPathComponent("cover.jpg") }
    private var indexURL: URL { root.appendingPathComponent("index.json") }

    // MARK: Index

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let list = try? JSONDecoder.flowpen.decode([Notebook].self, from: data) else { return }
        all = list.sorted { $0.openedAt > $1.openedAt }
    }

    private func saveIndex() {
        guard let data = try? JSONEncoder.flowpen.encode(all) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    var folders: [String] {
        Array(Set(all.compactMap { $0.deletedAt == nil ? $0.folder : nil })).sorted()
    }

    // MARK: Import

    enum ImportError: LocalizedError {
        case unreadable, locked
        var errorDescription: String? {
            switch self {
            case .unreadable: return String(localized: "This file could not be opened as a PDF.")
            case .locked: return String(localized: "This PDF is password protected.")
            }
        }
    }

    /// Copies the PDF into the library and creates its notebook. Safe for security-scoped URLs.
    /// Synchronous (used by seeding); prefer `importPDFAsync` from UI.
    @discardableResult
    func importPDF(from url: URL, title: String? = nil, folder: String? = nil) throws -> Notebook {
        let id = UUID()
        let count = try Self.prepareFiles(source: url, id: id, root: root)
        return register(id: id, url: url, title: title, folder: folder, pageCount: count)
    }

    /// Same as `importPDF`, but copying, parsing and the cover thumbnail run off the main thread.
    @discardableResult
    func importPDFAsync(from url: URL, title: String? = nil, folder: String? = nil) async throws -> Notebook {
        let id = UUID()
        let root = self.root
        let count = try await Task.detached(priority: .userInitiated) {
            try LibraryStore.prepareFiles(source: url, id: id, root: root)
        }.value
        return register(id: id, url: url, title: title, folder: folder, pageCount: count)
    }

    /// Creates a notebook of blank pages (default: one A4 portrait page, 595 x 842). Cheap, main-thread safe.
    /// `paper` is stored in meta.paperStyle (and in blank.marker for the library tile); `size` is the page size in points.
    @discardableResult
    func createBlankNotebook(title: String, folder: String? = nil,
                             paper: PaperStyle = .blank,
                             size: CGSize = CGSize(width: 595, height: 842),
                             pageCount: Int = 1,
                             color: Theme.TileColor? = nil,
                             symbol: String? = nil) throws -> Notebook {
        let id = UUID()
        let dir = self.folder(for: id)
        let count = max(1, min(pageCount, 200))
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.createDirectory(at: inkFolder(for: id), withIntermediateDirectories: true)
            try fm.createDirectory(at: aiFolder(for: id), withIntermediateDirectories: true)

            let bounds = CGRect(origin: .zero, size: size)
            let pdf = UIGraphicsPDFRenderer(bounds: bounds).pdfData { ctx in
                ctx.beginPage()
                UIColor.white.setFill()
                UIRectFill(bounds)
            }
            try pdf.write(to: pdfURL(for: id), options: .atomic)

            let pages = (0..<count).map { _ in PageRef(id: UUID(), kind: .blank(width: Double(size.width), height: Double(size.height))) }
            var meta = NotebookMeta(pages: pages, lastPageID: nil)
            meta.paperStyle = paper.rawValue   // always stored, including "blank"
            let data = try JSONEncoder.flowpen.encode(meta)
            try data.write(to: metaURL(for: id).appendingPathExtension("bak"), options: .atomic)
            try data.write(to: metaURL(for: id), options: .atomic)
            // Marker: the library draws an intentional paper tile instead of a page thumbnail.
            try Data(paper.rawValue.utf8).write(to: dir.appendingPathComponent("blank.marker"), options: .atomic)
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var nb = register(id: id, url: pdfURL(for: id), title: name.isEmpty ? "Untitled" : name,
                          folder: folder, pageCount: count)
        if color != nil || symbol != nil {
            if let color { nb.color = color }
            if let symbol { nb.symbol = symbol }
            update(nb)
        }
        return nb
    }

    /// Copies a notebook (PDF, meta, ink, AI history) into a new one. Heavy copy runs off the main thread.
    @discardableResult
    func duplicate(_ id: UUID, title: String) async throws -> Notebook {
        guard let src = all.first(where: { $0.id == id }) else { throw ImportError.unreadable }
        let newID = UUID()
        let from = folder(for: id), to = folder(for: newID)
        try await Task.detached(priority: .userInitiated) {
            try FileManager.default.copyItem(at: from, to: to)
        }.value
        var nb = src
        nb.id = newID
        nb.title = title
        nb.createdAt = Date()
        nb.openedAt = Date()
        nb.favorite = nil
        nb.deletedAt = nil
        all.insert(nb, at: 0)
        saveIndex()
        return nb
    }

    private func register(id: UUID, url: URL, title: String?, folder: String?, pageCount: Int) -> Notebook {
        let colors = Theme.TileColor.allCases
        let name = title ?? url.deletingPathExtension().lastPathComponent
        let nb = Notebook(id: id, title: name,
                          color: colors[abs(name.hashValue) % colors.count],
                          symbol: Theme.tileSymbols[0],
                          folder: folder, createdAt: Date(), openedAt: Date(),
                          pageCount: pageCount)
        all.insert(nb, at: 0)
        saveIndex()
        return nb
    }

    /// Heavy, thread-safe part of an import. Removes the notebook folder again if anything fails.
    nonisolated private static func prepareFiles(source url: URL, id: UUID, root: URL) throws -> Int {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let fm = FileManager.default
        guard let doc = PDFDocument(url: url) else { throw ImportError.unreadable }
        if doc.isLocked { throw ImportError.locked }

        let dir = root.appendingPathComponent(id.uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.createDirectory(at: dir.appendingPathComponent("ink", isDirectory: true), withIntermediateDirectories: true)
            try fm.createDirectory(at: dir.appendingPathComponent("ai", isDirectory: true), withIntermediateDirectories: true)
            try fm.copyItem(at: url, to: dir.appendingPathComponent("document.pdf"))

            let pages = (0..<doc.pageCount).map { PageRef(id: UUID(), kind: .pdf(index: $0, crop: nil)) }
            let data = try JSONEncoder.flowpen.encode(NotebookMeta(pages: pages, lastPageID: nil))
            try data.write(to: dir.appendingPathComponent("meta.json.bak"), options: .atomic)
            try data.write(to: dir.appendingPathComponent("meta.json"), options: .atomic)

            if let page = doc.page(at: 0) {
                let img = page.thumbnail(of: CGSize(width: 360, height: 480), for: .cropBox)
                try? img.jpegData(compressionQuality: 0.8)?.write(to: dir.appendingPathComponent("cover.jpg"), options: .atomic)
            }
            return pages.count
        } catch {
            try? fm.removeItem(at: dir)
            throw error
        }
    }

    func cover(for id: UUID) -> UIImage? { UIImage(contentsOfFile: coverURL(for: id).path) }

    // MARK: Edit

    func update(_ nb: Notebook) {
        guard let i = all.firstIndex(where: { $0.id == nb.id }) else { return }
        all[i] = nb
        saveIndex()
    }

    func markOpened(_ id: UUID) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].openedAt = Date()
        all.sort { $0.openedAt > $1.openedAt }
        saveIndex()
    }

    /// Permanently deletes a notebook and its folder.
    func delete(_ id: UUID) {
        all.removeAll { $0.id == id }
        saveIndex()
        try? fm.removeItem(at: folder(for: id))
    }

    // MARK: Recently Deleted

    /// Moves to "Recently Deleted" (restorable for `trashDays` days).
    func moveToTrash(_ id: UUID) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].deletedAt = Date()
        saveIndex()
    }

    func restore(_ id: UUID) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].deletedAt = nil
        saveIndex()
    }

    func emptyTrash() {
        for nb in trashed { try? fm.removeItem(at: folder(for: nb.id)) }
        all.removeAll { $0.deletedAt != nil }
        saveIndex()
    }

    func purgeExpiredTrash() {
        let limit = Date().addingTimeInterval(-Double(Self.trashDays) * 86_400)
        let expired = all.filter { ($0.deletedAt ?? .distantFuture) < limit }
        guard !expired.isEmpty else { return }
        for nb in expired { try? fm.removeItem(at: folder(for: nb.id)) }
        all.removeAll { nb in expired.contains { $0.id == nb.id } }
        saveIndex()
    }

    func setFavorite(_ value: Bool, for id: UUID) {
        guard let i = all.firstIndex(where: { $0.id == id }) else { return }
        all[i].favorite = value ? true : nil
        saveIndex()
    }

    // MARK: Meta

    func meta(for id: UUID) -> NotebookMeta? {
        let url = metaURL(for: id)
        let bak = url.appendingPathExtension("bak")
        if let data = try? Data(contentsOf: url) {
            if let m = try? JSONDecoder.flowpen.decode(NotebookMeta.self, from: data) { return m }
            // Keep the unreadable file for inspection, then fall back to the backup.
            let corrupt = folder(for: id).appendingPathComponent("meta.corrupt.json")
            try? fm.removeItem(at: corrupt)
            try? fm.copyItem(at: url, to: corrupt)
        }
        guard let data = try? Data(contentsOf: bak),
              let m = try? JSONDecoder.flowpen.decode(NotebookMeta.self, from: data) else { return nil }
        try? data.write(to: url, options: .atomic)
        return m
    }

    func saveMeta(_ meta: NotebookMeta, for id: UUID) throws {
        let data = try JSONEncoder.flowpen.encode(meta)
        try data.write(to: metaURL(for: id).appendingPathExtension("bak"), options: .atomic)
        try data.write(to: metaURL(for: id), options: .atomic)
        if let i = all.firstIndex(where: { $0.id == id }), all[i].pageCount != meta.pages.count {
            all[i].pageCount = meta.pages.count
            saveIndex()
        }
    }
}

extension JSONEncoder {
    static var flowpen: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }
}

extension JSONDecoder {
    static var flowpen: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }
}
