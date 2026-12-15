import SwiftUI
import UIKit

// Shared contracts between the Editor module (App/Sources/Editor) and the AI module
// (App/Sources/AI). Keep these signatures stable; both sides compile against them.

/// Editor tools. `.aiLasso` hands touches to the AI lasso capture view.
enum EditorTool: String, CaseIterable, Identifiable {
    case pen, highlighter, eraser, lasso, hand, aiLasso
    var id: String { rawValue }
}

/// What the AI layer needs from the open notebook. Implemented by the editor.
/// Regions are always in the page overlay coordinate space: points, origin top-left,
/// size = the page's displayed (crop) box. This is the same space as the page's PKCanvasView.
@MainActor
protocol AIPageProvider: AnyObject {
    /// Notebook id (for the ai/ storage folder).
    var notebookID: UUID { get }
    /// Page currently most visible on screen.
    var currentPageID: UUID? { get }
    /// 1-based page number shown to the user.
    func pageNumber(of pageID: UUID) -> Int?
    /// Size of the page in overlay coordinates.
    func pageSize(of pageID: UUID) -> CGSize?
    /// Renders the page (PDF content + the user's ink) at `scale` (1 = 1pt per pixel).
    func renderPage(_ pageID: UUID, scale: CGFloat) -> UIImage?
    /// Text layer of the page (nil for scanned/handwritten pages or blank pages).
    func pageText(_ pageID: UUID) -> String?
    /// Short description of the document for context, e.g. title and page count.
    var documentInfo: String { get }
    /// Converts a page region to the coordinate space of the editor's root SwiftUI view
    /// (used to place quick-action chips next to the selection). nil if not visible.
    func rectOnScreen(pageID: UUID, region: CGRect) -> CGRect?
    /// Scrolls so the region is visible and briefly highlights it.
    func reveal(pageID: UUID, region: CGRect?)
}

/// Implemented by the AI module's controller; the editor calls it.
@MainActor
protocol AISelectionHandling: AnyObject {
    /// User finished an AI lasso on a page. Shows the quick-action chips.
    func didSelect(pageID: UUID, region: CGRect)
    /// Same, with the freehand lasso outline (closed path, page overlay coordinates) so the
    /// AI layer can show the exact shape the user drew; `region` stays the rectangle sent to the AI.
    func didSelect(pageID: UUID, region: CGRect, outline: CGPath?)
    /// User tapped the AI "whole page" button.
    func didRequestFullPage(pageID: UUID)
    /// Threads anchored on a page, for drawing margin markers.
    func threads(on pageID: UUID) -> [AIThread]
    /// User tapped a margin marker.
    func open(threadID: UUID)
}
