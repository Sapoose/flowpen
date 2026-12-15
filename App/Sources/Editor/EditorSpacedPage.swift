import UIKit
import PDFKit

// MARK: - Solution space geometry

/// Geometry of a PDF page with inserted blank spaces (`PageRef.Kind.pdfSpaced`).
/// "Base" = the original (optionally cropped) page; "dest" = the taller page shown to the user.
/// Distances are measured from the top, in points. Pure value type: safe off the main thread
/// (used by PDFKit's background rendering and by the exporter).
struct SpacedLayout {
    /// Base box in the original page's PDF user space (crop band or the page's crop box).
    let base: CGRect
    /// Spaces sorted by `y`, clamped into the base page.
    let spaces: [InsertedSpace]

    init(base: CGRect, spaces: [InsertedSpace]) {
        self.base = base
        self.spaces = spaces
            .map { InsertedSpace(id: $0.id, y: min(max($0.y, 0), Double(base.height)), height: max($0.height, 1)) }
            .sorted { $0.y < $1.y }
    }

    var totalSpace: CGFloat { spaces.reduce(0) { $0 + CGFloat($1.height) } }
    var size: CGSize { CGSize(width: base.width, height: base.height + totalSpace) }

    /// Each space with its rect in overlay coordinates (origin top-left of the taller page).
    var spaceRects: [(space: InsertedSpace, rect: CGRect)] {
        var above: CGFloat = 0
        return spaces.map { s in
            let r = CGRect(x: 0, y: CGFloat(s.y) + above, width: base.width, height: CGFloat(s.height))
            above += CGFloat(s.height)
            return (s, r)
        }
    }

    /// Space containing the dest y, if any.
    func space(atDest y: CGFloat) -> InsertedSpace? {
        spaceRects.first { $0.rect.minY <= y && y <= $0.rect.maxY }?.space
    }

    /// Base distance for a dest distance (nil inside a space).
    func baseY(forDest y: CGFloat) -> CGFloat? {
        var above: CGFloat = 0
        for (s, r) in spaceRects {
            if y < r.minY { return y - above }
            if y <= r.maxY { return nil }
            above += CGFloat(s.height)
        }
        return y - above
    }

    /// Draws the page into `ctx`, whose coordinate space is this page's space:
    /// origin bottom-left, size = `size`.
    func draw(cgPage: CGPDFPage, in ctx: CGContext) {
        let H = size.height
        let W = size.width
        ctx.saveGState()
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: W, height: H))

        // Bands of the original page between insertion lines.
        var cuts: [CGFloat] = [0]
        cuts.append(contentsOf: spaces.map { CGFloat($0.y) })
        cuts.append(base.height)
        var above: CGFloat = 0
        for k in 0..<(cuts.count - 1) {
            let a = cuts[k], b = cuts[k + 1]
            if b > a {
                let band = CGRect(x: 0, y: H - (b + above), width: W, height: b - a)
                ctx.saveGState()
                ctx.clip(to: band)
                ctx.translateBy(x: -base.minX, y: H - base.maxY - above)
                ctx.drawPDFPage(cgPage)
                ctx.restoreGState()
            }
            if k < spaces.count { above += CGFloat(spaces[k].height) }
        }

        // Blank paper with a faint dot grid inside the spaces.
        ctx.setFillColor(UIColor(red: 0x1B / 255, green: 0x19 / 255, blue: 0x15 / 255, alpha: 0.10).cgColor)
        let pitch: CGFloat = 24, dot: CGFloat = 1.4
        for (_, r) in spaceRects {
            let rect = CGRect(x: 0, y: H - r.maxY, width: W, height: r.height)
            var y = rect.minY + pitch / 2
            while y < rect.maxY {
                var x = rect.minX + pitch / 2
                while x < rect.maxX {
                    ctx.fillEllipse(in: CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot))
                    x += pitch
                }
                y += pitch
            }
        }
        ctx.restoreGState()
    }
}

/// PDF page with inserted solution space; one continuous, taller page.
/// Builds spaced pages as REAL one-page PDFs (vector copy of the original page in bands plus
/// blank paper), so PDFKit's text layer, search and accessibility work normally. A custom
/// drawn PDFPage subclass crashed inside PDFKit's accessibility (tagged-PDF) code.
enum SpacedPDFPage {
    private final class Box { let layout: SpacedLayout; init(_ l: SpacedLayout) { layout = l } }
    private static let registry = NSMapTable<PDFPage, Box>.weakToStrongObjects()

    /// Layout of a page created by `make`, nil for ordinary pages.
    static func layout(for page: PDFPage) -> SpacedLayout? { registry.object(forKey: page)?.layout }

    static func make(base page: PDFPage, crop: CGRect?, spaces: [InsertedSpace]) -> PDFPage? {
        guard page.rotation % 360 == 0, let cg = page.pageRef else { return nil }
        let layout = SpacedLayout(base: crop ?? page.bounds(for: .cropBox), spaces: spaces)
        let r = CGRect(origin: .zero, size: layout.size)
        let renderer = UIGraphicsPDFRenderer(bounds: r)
        let data = renderer.pdfData { ctx in
            ctx.beginPage()
            let c = ctx.cgContext
            // UIKit PDF contexts are flipped (origin top-left); the layout draws in PDF space.
            c.translateBy(x: 0, y: r.height)
            c.scaleBy(x: 1, y: -1)
            layout.draw(cgPage: cg, in: c)
        }
        guard let doc = PDFDocument(data: data), let made = doc.page(at: 0),
              let out = made.copy() as? PDFPage else { return nil }
        registry.setObject(Box(layout), forKey: out)
        return out
    }
}
