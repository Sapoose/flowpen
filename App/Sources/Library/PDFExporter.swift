import Foundation
import PDFKit
import UIKit

/// Flattens a notebook (original PDF + inserted pages + ink) into a single PDF in the temp folder.
enum PDFExporter {
    enum ExportError: LocalizedError {
        case noPages, sourceMissing
        var errorDescription: String? {
            switch self {
            case .noPages: return String(localized: "This notebook has no pages.", table: "Library")
            case .sourceMissing: return String(localized: "The original PDF is missing.", table: "Library")
            }
        }
    }

    /// Renders off the main thread. `progress` is called with 0...1 from a background queue.
    @MainActor
    static func export(notebook: Notebook,
                       store: LibraryStore,
                       progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let meta = store.meta(for: notebook.id), !meta.pages.isEmpty else { throw ExportError.noPages }
        let pdfURL = store.pdfURL(for: notebook.id)
        let inkFolder = store.inkFolder(for: notebook.id)
        let title = notebook.title
        let pages = meta.pages
        // Paper template of each blank page (drawn as vector lines in the export).
        let extras = NotebookExtras.load(for: notebook.id)
        var styles: [UUID: PaperStyle] = [:]
        for ref in pages { if case .blank = ref.kind { styles[ref.id] = PaperStyle.of(pageID: ref.id, meta: meta, extras: extras) } }
        let paper = styles

        return try await Task.detached(priority: .userInitiated) {
            try render(title: title, pages: pages, paper: paper, pdfURL: pdfURL, inkFolder: inkFolder, progress: progress)
        }.value
    }

    private static func fileName(for title: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters)
        let cleaned = title.components(separatedBy: bad).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cleaned.isEmpty ? "Notebook" : cleaned) + ".pdf"
    }

    private static func render(title: String,
                               pages: [PageRef],
                               paper: [UUID: PaperStyle] = [:],
                               pdfURL: URL,
                               inkFolder: URL,
                               progress: @Sendable (Double) -> Void) throws -> URL {
        let doc = PDFDocument(url: pdfURL)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FlowPenExport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let outURL = dir.appendingPathComponent(fileName(for: title))

        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [kCGPDFContextTitle as String: title,
                               kCGPDFContextCreator as String: "FlowPen"]
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792), format: format)

        try renderer.writePDF(to: outURL) { ctx in
            for (i, ref) in pages.enumerated() {
                autoreleasepool {
                    drawPage(ref, doc: doc, inkFolder: inkFolder, ctx: ctx, paper: paper[ref.id] ?? .blank)
                }
                progress(Double(i + 1) / Double(pages.count))
            }
        }
        return outURL
    }

    private static func drawPage(_ ref: PageRef,
                                 doc: PDFDocument?,
                                 inkFolder: URL,
                                 ctx: UIGraphicsPDFRendererContext,
                                 paper: PaperStyle = .blank) {
        switch ref.kind {
        case .blank(let w, let h):
            let size = CGSize(width: w, height: h)
            ctx.beginPage(withBounds: CGRect(origin: .zero, size: size), pageInfo: [:])
            UIColor.white.setFill()
            UIRectFill(CGRect(origin: .zero, size: size))
            paper.draw(in: ctx.cgContext, size: size)          // template behind the ink (top-left space)
            drawInk(ref.id, size: size, inkFolder: inkFolder)

        case .pdfSpaced(let index, let crop, let spaces):
            // One continuous page with blank solution space (Editor's SpacedLayout draws it).
            guard let page = doc?.page(at: index), page.rotation % 360 == 0, let cgPage = page.pageRef else {
                drawPage(PageRef(id: ref.id, kind: .pdf(index: index, crop: crop)),
                         doc: doc, inkFolder: inkFolder, ctx: ctx)
                return
            }
            let layout = SpacedLayout(base: crop?.cgRect ?? page.bounds(for: .cropBox), spaces: spaces)
            let size = layout.size
            ctx.beginPage(withBounds: CGRect(origin: .zero, size: size), pageInfo: [:])
            let cg = ctx.cgContext
            cg.saveGState()
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            layout.draw(cgPage: cgPage, in: cg)
            cg.restoreGState()
            drawInk(ref.id, size: size, inkFolder: inkFolder)

        case .pdf(let index, let crop):
            guard let page = doc?.page(at: index) else {
                let size = CGSize(width: 612, height: 792)
                ctx.beginPage(withBounds: CGRect(origin: .zero, size: size), pageInfo: [:])
                UIColor.white.setFill()
                UIRectFill(CGRect(origin: .zero, size: size))
                return
            }
            let box = page.bounds(for: .cropBox)
            let rotated = page.rotation % 180 != 0
            var size = rotated ? CGSize(width: box.height, height: box.width) : box.size
            var cropRel: CGRect?
            if let crop, !rotated {
                let c = crop.cgRect.offsetBy(dx: -box.minX, dy: -box.minY).intersection(CGRect(origin: .zero, size: box.size))
                if !c.isNull, c.width > 1, c.height > 1 {
                    cropRel = c
                    size = c.size
                }
            }
            let bounds = CGRect(origin: .zero, size: size)
            ctx.beginPage(withBounds: bounds, pageInfo: [:])
            UIColor.white.setFill()
            UIRectFill(bounds)

            let cg = ctx.cgContext
            cg.saveGState()
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: 1, y: -1)
            if let c = cropRel {
                cg.clip(to: bounds)
                cg.translateBy(x: -c.minX, y: -c.minY)
            }
            page.draw(with: .cropBox, to: cg)
            cg.restoreGState()

            drawInk(ref.id, size: size, inkFolder: inkFolder)
        }
    }

    /// Ink as vector fills straight into the PDF context (sharp at any zoom in the exported PDF).
    /// Reads `.ink` (or converts a legacy PencilKit `.drawing` in memory) via the editor's store.
    private static func drawInk(_ pageID: UUID, size: CGSize, inkFolder: URL) {
        guard let drawing = InkStore.readOnly(folder: inkFolder, id: pageID), !drawing.isEmpty,
              let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        ctx.clip(to: CGRect(origin: .zero, size: size))
        InkRenderer.draw(drawing, in: ctx)
        ctx.restoreGState()
    }
}
