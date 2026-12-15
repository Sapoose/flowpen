import Foundation
import CoreGraphics

/// One notebook = one imported PDF plus the user's ink, inserted pages and AI history.
struct Notebook: Identifiable, Codable, Hashable {
    var id: UUID
    var title: String
    var color: Theme.TileColor
    var symbol: String
    var folder: String?
    var createdAt: Date
    var openedAt: Date
    var pageCount: Int
}

/// A page in the notebook's reading order. Pages are never edited destructively:
/// the original PDF stays untouched and this list describes how to present it.
struct PageRef: Identifiable, Codable, Hashable {
    enum Kind: Codable, Hashable {
        /// A page of the original PDF. `crop` (PDF page coordinates, origin bottom-left)
        /// limits it to a horizontal band; nil = the full page. Used by "insert solution space",
        /// which splits one PDF page into a top band, a blank page and a bottom band.
        case pdf(index: Int, crop: CodableRect?)
        /// A blank writing page of the given size in points.
        case blank(width: Double, height: Double)
        /// A page of the original PDF (optionally limited to `crop`, as in `.pdf`) with blank
        /// "solution space" inserted: the page stays ONE continuous page that is taller by the
        /// sum of the space heights; content below each insertion line is shifted down.
        case pdfSpaced(index: Int, crop: CodableRect?, spaces: [InsertedSpace])
    }
    var id: UUID
    var kind: Kind
}

/// Blank space inserted into a PDF page (see `PageRef.Kind.pdfSpaced`).
struct InsertedSpace: Codable, Hashable, Identifiable {
    var id: UUID
    /// Insertion line: distance from the top of the original (cropped) page, in points.
    var y: Double
    /// Height of the blank area, in points.
    var height: Double
}

struct CodableRect: Codable, Hashable {
    var x: Double, y: Double, width: Double, height: Double
    init(_ r: CGRect) { x = r.origin.x; y = r.origin.y; width = r.size.width; height = r.size.height }
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
}

/// Per-notebook editable metadata stored in meta.json next to the PDF.
struct NotebookMeta: Codable {
    var pages: [PageRef]
    var lastPageID: UUID?
}

// MARK: - AI history

enum AIRole: String, Codable { case user, assistant }

struct AIMessage: Identifiable, Codable, Hashable {
    var id = UUID()
    var role: AIRole
    /// What the user tapped/typed (user) or the full Markdown answer (assistant).
    var text: String
    /// Quick action key for user turns ("solve", "hint", ... "custom", "followup").
    var mode: String?
    /// Which model answered (assistant turns): "haiku" | "sonnet" | "opus".
    var model: String?
    var createdAt = Date()
}

/// One AI conversation anchored to a region of a page.
struct AIThread: Identifiable, Codable, Hashable {
    var id = UUID()
    var pageID: UUID
    /// Selected region in the page overlay's coordinate space (points, origin top-left,
    /// same space as the page's PKCanvasView). For full-page questions this is the page bounds.
    var region: CodableRect
    var isFullPage: Bool
    var createdAt = Date()
    var messages: [AIMessage] = []
    /// File name (inside the notebook's ai/ folder) of the JPEG crop sent with the first turn.
    var cropFile: String?
    /// File name of the full-page JPEG (with the region outlined) sent with the first turn.
    var pageFile: String?
    /// Freehand AI-lasso outline in page overlay coordinates, flattened as x0, y0, x1, y1, …
    /// Optional so threads.json files written before it existed still decode. nil for full-page questions.
    var outline: [Double]?
    /// AI-suggested follow-up questions for the latest answer (optional; older files decode).
    var followups: [String]?
    /// Images attached to user turns (handwritten replies): message id (uuidString) → JPEG file
    /// name in the notebook's ai/ folder. Optional; older files decode.
    var attachments: [String: String]?

    var title: String {
        messages.first(where: { $0.role == .user })?.text ?? ""
    }
}
