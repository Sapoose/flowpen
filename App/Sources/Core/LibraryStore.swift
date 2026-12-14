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
@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var notebooks: [Notebook] = []

    let root: URL
    private let fm = FileManager.default

    init(root: URL? = nil) {
        let base = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Notebooks", isDirectory: true)
        self.root = base
        try? fm.createDirectory(at: base, withIntermediateDirectories: true)
        load()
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
        notebooks = list.sorted { $0.openedAt > $1.openedAt }
    }

    private func saveIndex() {
        guard let data = try? JSONEncoder.flowpen.encode(notebooks) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    var folders: [String] {
        Array(Set(notebooks.compactMap { $0.folder })).sorted()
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
    @discardableResult
    func importPDF(from url: URL, title: String? = nil, folder: String? = nil) throws -> Notebook {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        guard let doc = PDFDocument(url: url) else { throw ImportError.unreadable }
        if doc.isLocked { throw ImportError.locked }

        let id = UUID()
        let dir = self.folder(for: id)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try fm.createDirectory(at: inkFolder(for: id), withIntermediateDirectories: true)
        try fm.createDirectory(at: aiFolder(for: id), withIntermediateDirectories: true)
        try fm.copyItem(at: url, to: pdfURL(for: id))

        let pages = (0..<doc.pageCount).map { PageRef(id: UUID(), kind: .pdf(index: $0, crop: nil)) }
        try saveMeta(NotebookMeta(pages: pages, lastPageID: nil), for: id)

        let colors = Theme.TileColor.allCases
        let name = title ?? url.deletingPathExtension().lastPathComponent
        let nb = Notebook(id: id, title: name,
                          color: colors[abs(name.hashValue) % colors.count],
                          symbol: Theme.tileSymbols[0],
                          folder: folder, createdAt: Date(), openedAt: Date(),
                          pageCount: pages.count)
        notebooks.insert(nb, at: 0)
        saveIndex()
        writeCover(for: id, from: doc)
        return nb
    }

    private func writeCover(for id: UUID, from doc: PDFDocument) {
        guard let page = doc.page(at: 0) else { return }
        let img = page.thumbnail(of: CGSize(width: 360, height: 480), for: .cropBox)
        try? img.jpegData(compressionQuality: 0.8)?.write(to: coverURL(for: id), options: .atomic)
    }

    func cover(for id: UUID) -> UIImage? { UIImage(contentsOfFile: coverURL(for: id).path) }

    // MARK: Edit

    func update(_ nb: Notebook) {
        guard let i = notebooks.firstIndex(where: { $0.id == nb.id }) else { return }
        notebooks[i] = nb
        saveIndex()
    }

    func markOpened(_ id: UUID) {
        guard let i = notebooks.firstIndex(where: { $0.id == id }) else { return }
        notebooks[i].openedAt = Date()
        notebooks.sort { $0.openedAt > $1.openedAt }
        saveIndex()
    }

    func delete(_ id: UUID) {
        notebooks.removeAll { $0.id == id }
        saveIndex()
        try? fm.removeItem(at: folder(for: id))
    }

    // MARK: Meta

    func meta(for id: UUID) -> NotebookMeta? {
        guard let data = try? Data(contentsOf: metaURL(for: id)) else { return nil }
        return try? JSONDecoder.flowpen.decode(NotebookMeta.self, from: data)
    }

    func saveMeta(_ meta: NotebookMeta, for id: UUID) throws {
        let data = try JSONEncoder.flowpen.encode(meta)
        try data.write(to: metaURL(for: id), options: .atomic)
        if let i = notebooks.firstIndex(where: { $0.id == id }), notebooks[i].pageCount != meta.pages.count {
            notebooks[i].pageCount = meta.pages.count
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
