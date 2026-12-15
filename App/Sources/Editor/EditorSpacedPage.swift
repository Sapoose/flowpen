import UIKit
import PDFKit
import PencilKit
import UIKit.UIGestureRecognizerSubclass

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

// MARK: - Ink helpers

enum InkGeometry {
    /// Moves strokes whose midY ≥ `y` by `dy`; drops strokes whose midY lies in `remove`.
    static func shift(_ drawing: PKDrawing, below y: CGFloat, by dy: CGFloat,
                      removing remove: ClosedRange<CGFloat>? = nil) -> PKDrawing {
        var out: [PKStroke] = []
        out.reserveCapacity(drawing.strokes.count)
        for stroke in drawing.strokes {
            let mid = stroke.renderBounds.midY
            if let remove, remove.contains(mid) { continue }
            if mid >= y {
                var s = stroke
                s.transform = s.transform.concatenating(CGAffineTransform(translationX: 0, y: dy))
                out.append(s)
            } else {
                out.append(stroke)
            }
        }
        return PKDrawing(strokes: out)
    }

    static func strokes(in drawing: PKDrawing, within range: ClosedRange<CGFloat>) -> Int {
        drawing.strokes.filter { range.contains($0.renderBounds.midY) }.count
    }

    /// Distance from p to segment ab.
    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0.0001 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// Indices of strokes touched by the eraser segment ab (tolerance in page points).
    static func hitStrokes(in drawing: PKDrawing, from a: CGPoint, to b: CGPoint,
                           tolerance: CGFloat, excluding: Set<Int>) -> [Int] {
        let segBox = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
            .insetBy(dx: -tolerance, dy: -tolerance)
        var hits: [Int] = []
        for (i, stroke) in drawing.strokes.enumerated() where !excluding.contains(i) {
            guard stroke.renderBounds.insetBy(dx: -tolerance, dy: -tolerance).intersects(segBox) else { continue }
            let t = stroke.transform
            for pt in stroke.path.interpolatedPoints(by: .distance(2)) {
                let loc = pt.location.applying(t)
                let radius = tolerance + max(pt.size.width, pt.size.height) / 2
                if distance(loc, a, b) <= radius {
                    hits.append(i)
                    break
                }
            }
        }
        return hits
    }
}

/// Gentle post-stroke smoothing: 2 passes of a [¼ ½ ¼] moving average on control-point
/// locations only (timing, force, size kept), endpoints fixed, max displacement 0.6 pt.
enum StrokeSmoother {
    static let maxMove: CGFloat = 0.6

    static func smooth(_ stroke: PKStroke) -> PKStroke? {
        let path = stroke.path
        let n = path.count
        guard n >= 6 else { return nil }
        let original: [CGPoint] = path.map { $0.location }
        var pts = original
        for _ in 0..<2 {
            var next = pts
            for i in 1..<(n - 1) {
                next[i] = CGPoint(x: 0.25 * pts[i - 1].x + 0.5 * pts[i].x + 0.25 * pts[i + 1].x,
                                  y: 0.25 * pts[i - 1].y + 0.5 * pts[i].y + 0.25 * pts[i + 1].y)
            }
            pts = next
        }
        var moved = false
        var newPoints: [PKStrokePoint] = []
        newPoints.reserveCapacity(n)
        for i in 0..<n {
            let o = original[i]
            var p = pts[i]
            let dx = p.x - o.x, dy = p.y - o.y
            let d = hypot(dx, dy)
            if d > maxMove { p = CGPoint(x: o.x + dx * maxMove / d, y: o.y + dy * maxMove / d) }
            if d > 0.02 { moved = true }
            let sp = path[i]
            if #available(iOS 17.0, *) {
                newPoints.append(PKStrokePoint(location: p, timeOffset: sp.timeOffset, size: sp.size,
                                               opacity: sp.opacity, force: sp.force, azimuth: sp.azimuth,
                                               altitude: sp.altitude, secondaryScale: sp.secondaryScale))
            } else {
                newPoints.append(PKStrokePoint(location: p, timeOffset: sp.timeOffset, size: sp.size,
                                               opacity: sp.opacity, force: sp.force, azimuth: sp.azimuth,
                                               altitude: sp.altitude))
            }
        }
        guard moved else { return nil }
        var s = stroke
        s.path = PKStrokePath(controlPoints: newPoints, creationDate: path.creationDate)
        return s
    }
}

// MARK: - Stroke eraser gesture

/// Begins on touch-down (no movement threshold) so it wins over the PDF scroll pan;
/// used for the whole-stroke eraser with live preview.
final class ImmediatePanGestureRecognizer: UIGestureRecognizer {
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        if numberOfTouches > 1 {
            state = state == .possible ? .failed : .cancelled
            return
        }
        if state == .possible { state = .began }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        if state == .began || state == .changed { state = .changed }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        if state == .began || state == .changed { state = .ended } else { state = .failed }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        state = .cancelled
    }
}
