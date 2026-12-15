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
    /// Library v2 (optional so older index.json files decode): starred in the library.
    var favorite: Bool? = nil
    /// Library v2: set when moved to "Recently Deleted"; permanently removed 30 days later.
    var deletedAt: Date? = nil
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
    /// Paper template of the space (`PaperStyle` raw value); nil = dotted. Optional: old files decode.
    var paper: String? = nil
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
    /// Library v2: paper template of the notebook's blank pages (`PaperStyle` raw value). nil = "blank".
    /// Optional so meta.json files written before it existed still decode.
    var paperStyle: String? = nil
    /// Per-page override of `paperStyle`: page id (uuidString) -> `PaperStyle` raw value. Optional, old files decode.
    /// Pages inserted later by the editor ("Insert blank page after") should copy the style of the page they follow.
    var pageStyles: [String: String]? = nil

    /// Effective paper template of a page. Only `.blank` pages draw it; PDF pages never do.
    func style(for pageID: UUID) -> PaperStyle {
        PaperStyle(rawValue: pageStyles?[pageID.uuidString] ?? paperStyle ?? "") ?? .blank
    }
}

/// Paper templates for blank pages (drawn by the editor behind the ink, in the page's own coordinates,
/// origin top-left, points). Colours: line = Theme "rule" tone on paper (#D6CDBA @ 1pt, graph minor 0.5pt).
///
/// - `blank`:   nothing.
/// - `lined`:   horizontal rules every 28 pt, first rule at y = 84, running x = 36 ... width-36.
/// - `grid`:    square grid every 28 pt from (0,0), full page bleed.
/// - `dotted`:  1.6 pt dots every 28 pt starting at (28,28) (colour #B9B09C).
/// - `cornell`: lined (28 pt) body plus a vertical cue-column rule at x = 28% of width from y = 56 to y = height - 168,
///              a horizontal summary rule at y = height - 168 (1.5 pt, #B9B09C), and a 1 pt header rule at y = 56.
/// - `graph`:   millimetre-style: minor lines every 14 pt (0.5 pt), major every 70 pt (1 pt, #C9BFAA).
enum PaperStyle: String, CaseIterable, Codable, Identifiable {
    case blank, lined, grid, dotted, cornell, graph
    var id: String { rawValue }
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
    /// AI notes the student dropped onto the page from this conversation (not ink). Optional.
    var notes: [AIPageNote]?
    /// Asked while offline; sent automatically when the connection returns. Optional.
    var queued: Bool?

    var title: String {
        messages.first(where: { $0.role == .user })?.text ?? ""
    }
}

/// A note card placed on a page from an AI answer (step or final answer). Rendered by the AI
/// overlay above the page; never part of the PDF or the ink.
struct AIPageNote: Identifiable, Codable, Hashable {
    var id = UUID()
    var pageID: UUID
    /// Top-left corner in the page overlay coordinate space.
    var x: Double
    var y: Double
    /// Source label, e.g. "Step 03 · Second derivative test" or "Final answer".
    var title: String
    /// Markdown/LaTeX source of the step.
    var markdown: String
    var collapsed: Bool = false
    var createdAt = Date()
}
