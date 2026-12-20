import UIKit
import PencilKit
import UIKit.UIGestureRecognizerSubclass

// FlowPen ink engine (UI side of InkCore): vector renderer, tiled page layer, live Pencil input
// with smoothing, eraser / lasso tools, and the PencilKit bridge used for migration and the
// "Classic pen" safety net. Coordinates are page overlay points (origin top-left).

// MARK: - Small conversions

extension InkRect {
    var cgRect: CGRect {
        isNull ? .null : CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

extension InkColor {
    init(_ color: UIColor) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if !color.getRed(&r, green: &g, blue: &b, alpha: &a) {
            var w: CGFloat = 0
            color.getWhite(&w, alpha: &a)
            r = w; g = w; b = w
        }
        self.init(red: Double(r), green: Double(g), blue: Double(b), alpha: Double(a))
    }

    var uiColor: UIColor { UIColor(red: red, green: green, blue: blue, alpha: alpha) }
}

// MARK: - Renderer

/// Thread-safe cache of stroke outline paths (strokes are values; the key changes when a stroke
/// is moved or edited).
final class InkPathCache: @unchecked Sendable {
    struct Key: Hashable {
        let id: UUID
        let count: Int
        let minX: Double
        let minY: Double
        let width: Double
    }

    private let lock = NSLock()
    private var paths: [Key: CGPath] = [:]
    private let limit: Int

    init(limit: Int = 6000) { self.limit = limit }

    func path(for stroke: InkStroke) -> CGPath {
        let key = Key(id: stroke.id, count: stroke.points.count,
                      minX: stroke.pointBounds.minX, minY: stroke.pointBounds.minY, width: stroke.width)
        lock.lock()
        if let p = paths[key] { lock.unlock(); return p }
        lock.unlock()
        let p = InkRenderer.outlinePath(stroke.outline())
        lock.lock()
        if paths.count >= limit { paths.removeAll(keepingCapacity: true) }
        paths[key] = p
        lock.unlock()
        return p
    }

    private var means: [UUID: Double] = [:]

    /// Mean pressure of a stroke (pencil opacity), cached by stroke id.
    func meanPressure(for stroke: InkStroke) -> Double {
        lock.lock()
        if let m = means[stroke.id] { lock.unlock(); return m }
        lock.unlock()
        let m = Self.mean(stroke)
        lock.lock()
        if means.count >= limit { means.removeAll(keepingCapacity: true) }
        means[stroke.id] = m
        lock.unlock()
        return m
    }

    static func mean(_ s: InkStroke) -> Double {
        guard !s.points.isEmpty else { return 0.5 }
        return s.points.reduce(0) { $0 + $1.pressure } / Double(s.points.count)
    }

    func removeAll() {
        lock.lock(); paths.removeAll(); means.removeAll(); lock.unlock()
    }
}

/// Cached pencil grain: a small tinted noise tile per colour, used as a CGPattern fill colour.
enum PencilGrain {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [UInt32: CGColor] = [:]

    static func pattern(r: Double, g: Double, b: Double) -> CGColor? {
        let key = (UInt32(r * 255) << 16) | (UInt32(g * 255) << 8) | UInt32(b * 255)
        lock.lock()
        if let c = cache[key] { lock.unlock(); return c }
        lock.unlock()
        let size = 32
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: CGSize(width: size, height: size), format: format).image { ctx in
            var seed: UInt32 = 0x9E3779B9
            for y in stride(from: 0, to: size * 2, by: 1) {
                for x in stride(from: 0, to: size * 2, by: 1) {
                    seed = seed &* 1664525 &+ 1013904223
                    let n = Double(seed >> 24) / 255                     // 0…1, deterministic
                    let alpha = 0.55 + 0.45 * n
                    ctx.cgContext.setFillColor(red: r, green: g, blue: b, alpha: alpha)
                    ctx.cgContext.fill(CGRect(x: Double(x) / 2, y: Double(y) / 2, width: 0.5, height: 0.5))
                }
            }
        }
        let color = UIColor(patternImage: image).cgColor
        lock.lock()
        if cache.count > 64 { cache.removeAll() }
        cache[key] = color
        lock.unlock()
        return color
    }
}

/// The one ink renderer: tiles, live/pending layers, thumbnails, AI page renders and PDF export.
enum InkRenderer {
    /// Filled outline polygon, smoothed with quadratic segments through edge midpoints
    /// (perfect-freehand's recommended SVG path construction).
    static func outlinePath(_ pts: [InkVec]) -> CGPath {
        let path = CGMutablePath()
        let n = pts.count
        guard n > 2 else {
            if let p = pts.first {
                path.addEllipse(in: CGRect(x: p.x - 0.5, y: p.y - 0.5, width: 1, height: 1))
            }
            return path
        }
        func cg(_ v: InkVec) -> CGPoint { CGPoint(x: v.x, y: v.y) }
        func mid(_ a: InkVec, _ b: InkVec) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        path.move(to: mid(pts[n - 1], pts[0]))
        for i in 0..<n {
            let a = pts[i]
            let b = pts[(i + 1) % n]
            path.addQuadCurve(to: mid(a, b), control: cg(a))
        }
        path.closeSubpath()
        return path
    }

    static func path(for stroke: InkStroke, cache: InkPathCache?) -> CGPath {
        cache?.path(for: stroke) ?? outlinePath(stroke.outline())
    }

    /// Draws `drawing` into `ctx`, whose user space is page overlay points (origin top-left).
    /// - Parameters:
    ///   - clip: only strokes whose bounds intersect it are drawn (spatial culling).
    ///   - faded: strokes about to be erased (whole-stroke eraser preview): `erasePreview` tint.
    ///   - hidden: strokes not drawn (being dragged by the lasso).
    /// Colour a stroke is shown in. Pencil is slightly translucent. `darkPage` (Dark PDF page tone,
    /// display only): very dark ink becomes off-white #ECE7DD, very light pen ink is darkened, so
    /// ink stays readable on the inverted page. Stored colours never change.
    static func displayColor(_ c: InkColor, tool: InkTool, darkPage: Bool,
                             meanPressure: Double = 0.5) -> (r: Double, g: Double, b: Double, a: Double) {
        var r = c.red, g = c.green, b = c.blue
        var a = c.alpha
        if tool == .pencil {
            // Graphite: a slightly greyer tone of the colour; pressure drives the darkness.
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            r = r + (lum - r) * 0.3; g = g + (lum - g) * 0.3; b = b + (lum - b) * 0.3
            a *= 0.45 + 0.45 * Swift.min(1, Swift.max(0, meanPressure) * 1.4)
        }
        if darkPage {
            let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
            if lum < 0.25 {
                r = 0xEC / 255.0; g = 0xE7 / 255.0; b = 0xDD / 255.0
            } else if lum > 0.85 && tool != .highlighter {
                r *= 0.6; g *= 0.6; b *= 0.6
            }
            if tool == .highlighter { a = min(1, a * 1.2) }
        }
        return (r, g, b, a)
    }

    /// Whole-stroke eraser preview colour: the stroke colour pulled 45 % toward an alert red, at
    /// 25 % of its alpha (distinct from translucent pencil graphite; a plain fill, cheap to draw).
    static func erasePreview(_ c: (r: Double, g: Double, b: Double, a: Double)) -> (r: Double, g: Double, b: Double, a: Double) {
        let k = 0.45
        return (c.r + (0.86 - c.r) * k, c.g + (0.24 - c.g) * k, c.b + (0.20 - c.b) * k, c.a * 0.25)
    }

    static func erasePreviewColor(for stroke: InkStroke, darkPage: Bool) -> UIColor {
        let d = displayColor(stroke.color, tool: stroke.tool, darkPage: darkPage,
                             meanPressure: stroke.tool == .pencil ? InkPathCache.mean(stroke) : 0.5)
        let e = erasePreview(d)
        return UIColor(red: e.r, green: e.g, blue: e.b, alpha: e.a)
    }

    static func uiColor(for stroke: InkStroke, darkPage: Bool) -> UIColor {
        let d = displayColor(stroke.color, tool: stroke.tool, darkPage: darkPage,
                             meanPressure: stroke.tool == .pencil ? InkPathCache.mean(stroke) : 0.5)
        return UIColor(red: d.r, green: d.g, blue: d.b, alpha: d.a)
    }

    static func uiColor(_ c: InkColor, tool: InkTool, darkPage: Bool) -> UIColor {
        let d = displayColor(c, tool: tool, darkPage: darkPage)
        return UIColor(red: d.r, green: d.g, blue: d.b, alpha: d.a)
    }

    static func draw(_ drawing: InkDrawing, in ctx: CGContext, clip: CGRect? = nil,
                     cache: InkPathCache? = nil, faded: Set<UUID> = [], hidden: Set<UUID> = [],
                     darkPage: Bool = false) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        var currentBlend: CGBlendMode = .normal
        for stroke in drawing.strokes {
            if !hidden.isEmpty, hidden.contains(stroke.id) { continue }
            if let clip, !stroke.bounds.cgRect.intersects(clip) { continue }
            let blend: CGBlendMode = stroke.tool == .highlighter ? .multiply : .normal
            if blend != currentBlend { ctx.setBlendMode(blend); currentBlend = blend }
            let mean = stroke.tool == .pencil ? (cache?.meanPressure(for: stroke) ?? InkPathCache.mean(stroke)) : 0.5
            let c = displayColor(stroke.color, tool: stroke.tool, darkPage: darkPage, meanPressure: mean)
            let isFaded = !faded.isEmpty && faded.contains(stroke.id)
            ctx.addPath(path(for: stroke, cache: cache))
            if isFaded {
                // To-be-erased preview: a faint red-tinted ghost, clearly not pencil graphite.
                let e = erasePreview(c)
                ctx.setFillColor(red: e.r, green: e.g, blue: e.b, alpha: e.a)
                ctx.fillPath(using: .winding)
            } else if stroke.tool == .pencil, let grain = PencilGrain.pattern(r: c.r, g: c.g, b: c.b) {
                // Paper grain: a cached tinted noise tile used as the fill pattern.
                ctx.saveGState()
                ctx.setAlpha(CGFloat(c.a))
                ctx.setFillColor(grain)
                ctx.fillPath(using: .winding)
                ctx.restoreGState()
            } else {
                ctx.setFillColor(red: c.r, green: c.g, blue: c.b, alpha: c.a)
                ctx.fillPath(using: .winding)
            }
        }
    }

    /// Transparent image of the ink in `rect` (page points) at `scale` pixels per point.
    static func image(_ drawing: InkDrawing, rect: CGRect, scale: CGFloat, cache: InkPathCache? = nil) -> UIImage? {
        guard rect.width > 0, rect.height > 0, !drawing.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: rect.size, format: format).image { ctx in
            ctx.cgContext.translateBy(x: -rect.minX, y: -rect.minY)
            draw(drawing, in: ctx.cgContext, clip: rect, cache: cache)
        }
    }
}

// MARK: - Tiled committed ink

/// CATiledLayer that renders committed strokes as vector fills per tile. Tiles are drawn on
/// background threads from an immutable snapshot (lock-protected) and re-rendered at a higher
/// level of detail after zooming settles (old tiles stay visible meanwhile).
/// Coverage tracking: callers can wait until the tiles covering a rect have been drawn with the
/// current generation (used to remove the pen-up / lasso overlay layers without flicker).
final class InkTiledLayer: CATiledLayer {
    struct State {
        var drawing = InkDrawing()
        var faded: Set<UUID> = []
        var hidden: Set<UUID> = []
        var generation = 0
        var darkPage = false
    }

    private struct TileKey: Hashable {
        let x: Int, y: Int, w: Int, h: Int
        init(_ r: CGRect) {
            x = Int((r.minX * 16).rounded()); y = Int((r.minY * 16).rounded())
            w = Int((r.width * 16).rounded()); h = Int((r.height * 16).rounded())
        }
    }

    private struct Awaited {
        let id: Int
        let generation: Int
        let rect: CGRect
        var tiles: Set<TileKey> = []
        var covered: CGFloat = 0
    }

    override class func fadeDuration() -> CFTimeInterval { 0 }

    private let lock = NSLock()
    private var _state = State()
    private var _cache: InkPathCache?
    private var awaited: [Awaited] = []
    private var _onCovered: ((Int) -> Void)?

    var state: State {
        get { lock.lock(); defer { lock.unlock() }; return _state }
        set { lock.lock(); _state = newValue; lock.unlock() }
    }

    /// Outline cache owned by the page view (survives tile suspension).
    var cache: InkPathCache? {
        get { lock.lock(); defer { lock.unlock() }; return _cache }
        set { lock.lock(); _cache = newValue; lock.unlock() }
    }

    /// Called on the main thread with an id passed to `awaitCoverage`.
    var onCovered: ((Int) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onCovered }
        set { lock.lock(); _onCovered = newValue; lock.unlock() }
    }

    override init() {
        super.init()
        levelsOfDetail = 4
        levelsOfDetailBias = 3          // up to 8× magnified detail
        tileSize = CGSize(width: 512, height: 512)
        isOpaque = false
        backgroundColor = UIColor.clear.cgColor
        needsDisplayOnBoundsChange = true
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(in ctx: CGContext) {
        lock.lock()
        let s = _state
        let cache = _cache
        lock.unlock()
        let clip = ctx.boundingBoxOfClipPath
        if !s.drawing.isEmpty {
            InkRenderer.draw(s.drawing, in: ctx, clip: clip, cache: cache, faded: s.faded, hidden: s.hidden,
                             darkPage: s.darkPage)
        }
        noteDrawn(clip, generation: s.generation)
    }

    /// Records that `clip` was drawn with `generation`; reports fully covered awaited rects.
    private func noteDrawn(_ clip: CGRect, generation: Int) {
        lock.lock()
        guard !awaited.isEmpty else { lock.unlock(); return }
        var done: [Int] = []
        let key = TileKey(clip)
        for i in awaited.indices.reversed() where awaited[i].generation <= generation {
            let inter = awaited[i].rect.intersection(clip)
            guard !inter.isNull, inter.width > 0, inter.height > 0 else { continue }
            if awaited[i].tiles.insert(key).inserted { awaited[i].covered += inter.width * inter.height }
            let r = awaited[i].rect
            if awaited[i].covered >= r.width * r.height * 0.999 {
                done.append(awaited[i].id)
                awaited.remove(at: i)
            }
        }
        let callback = _onCovered
        lock.unlock()
        guard !done.isEmpty, let callback else { return }
        DispatchQueue.main.async { for id in done { callback(id) } }
    }

    /// Reports `id` via `onCovered` once every tile intersecting `rect` has been drawn with the
    /// current (or a newer) state generation.
    func awaitCoverage(id: Int, rect: CGRect) {
        let r = rect.intersection(bounds)
        guard !r.isNull, r.width > 0, r.height > 0 else {
            let callback = onCovered
            DispatchQueue.main.async { callback?(id) }
            return
        }
        lock.lock()
        awaited.append(Awaited(id: id, generation: _state.generation, rect: r))
        lock.unlock()
    }

    /// Invalidates the area of the given page rect (slightly outset for anti-aliasing).
    func invalidate(_ rect: CGRect?) {
        if let rect, !rect.isNull {
            setNeedsDisplay(rect.insetBy(dx: -2, dy: -2))
        } else {
            setNeedsDisplay()
        }
    }
}

// MARK: - Input

/// Begins on touch-down (no movement threshold) so it wins over the PDF scroll pan, and forwards
/// raw touches + events (for coalesced / predicted touches) to the page ink view.
final class InkInputGestureRecognizer: UIGestureRecognizer {
    enum Phase { case began, moved, ended, cancelled }
    var onTouches: ((Phase, UITouch, UIEvent?) -> Void)?
    private(set) weak var activeTouch: UITouch?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        guard activeTouch == nil, let t = touches.first else {
            for t in touches where t !== activeTouch { ignore(t, for: event) }
            return
        }
        activeTouch = t
        state = .began
        onTouches?(.began, t, event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let t = activeTouch, touches.contains(t) else { return }
        state = .changed
        onTouches?(.moved, t, event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        guard let t = activeTouch, touches.contains(t) else { return }
        onTouches?(.ended, t, event)
        activeTouch = nil
        state = .ended
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        guard let t = activeTouch, touches.contains(t) else { return }
        onTouches?(.cancelled, t, event)
        activeTouch = nil
        state = .cancelled
    }

    override func reset() {
        super.reset()
        if let t = activeTouch {
            activeTouch = nil
            onTouches?(.cancelled, t, nil)
        }
    }
}

// MARK: - Page ink view (native engine)

/// Per-page ink surface: committed strokes in a tiled vector layer, live stroke in shape layers,
/// and the pen / highlighter / eraser / lasso tools.
final class InkPageView: UIView {
    enum Mode: Equatable {
        case none
        case ink(tool: InkTool, color: InkColor, width: Double)
        case erasePartial
        case eraseStroke
        /// Whole-stroke eraser that only removes highlighter strokes.
        case eraseHighlighter
        /// nil = everything, false = ink only, true = highlighter only.
        case lasso(Bool?)
    }

    let pageID: UUID
    private(set) var drawing = InkDrawing()
    /// Outline paths (kept when the tiles are suspended; cleared on memory warnings).
    let pathCache = InkPathCache()

    var mode: Mode = .none {
        didSet {
            guard mode != oldValue else { return }
            // A tool change mid-gesture finishes the running gesture with the tool it began with.
            if gestureMode != nil { finishGesture(commit: true) }
            if case .lasso = oldValue { clearSelection() }
            if oldValue == .eraseStroke || oldValue == .eraseHighlighter { commitHeldErase() }
            hideHover()
            updateInputEnabled()
            if mode == .none { setScrollingEnabled(true); clearLive() }
        }
    }
    /// Input stays off until the page's stored ink has loaded (no drawing over a not-yet-loaded page).
    var isInputReady = false {
        didSet { updateInputEnabled() }
    }
    /// Effective PDF display scale (screen points per page point): live layer resolution and
    /// eraser / hit tolerances.
    var displayScale: CGFloat = 1
    /// Finger input draws (UI tests only).
    var allowsFinger = false {
        didSet {
            var types = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            if allowsFinger { types.append(NSNumber(value: UITouch.TouchType.direct.rawValue)) }
            input.allowedTouchTypes = types
        }
    }
    /// UI-test hook: keep the stroke-eraser preview after lift until the next touch.
    var holdsErasePreview = false
    /// PDF scroll view: its pan/pinch are disabled while the Pencil draws (palm rejection).
    weak var scrollView: UIScrollView?

    /// (old, new) after every committed edit — the controller saves and registers undo.
    var onCommit: ((InkDrawing, InkDrawing) -> Void)?
    /// After any stroke / erase gesture ends (auto-return to pen).
    var onGestureEnd: (() -> Void)?
    /// After any drawing change (UI-test stroke counter).
    var onDrawingChanged: (() -> Void)?
    /// Selection bounds (page coordinates) after a lasso selection changes; nil = no selection
    /// or currently moving. Drives the lasso action strip.
    var onSelectionChanged: ((CGRect?) -> Void)?
    /// A lasso drag ended with the finger outside this page: (moved strokes in this page's
    /// coordinates, finger location in this view). Return true if another page took them.
    var onMoveOffPage: (([InkStroke], CGPoint) -> Bool)?
    /// Text-line bounds (minY, maxY) near a page rect, for highlighter snapping (nil = none).
    var lineSnap: ((CGRect) -> (CGFloat, CGFloat)?)?
    var snapsHighlighterToText = true
    /// Dark PDF page tone: display-only ink colour adaptation.
    var darkPage = false {
        didSet {
            guard darkPage != oldValue else { return }
            syncTiles(invalidate: nil)
            refreshAllLevels()
        }
    }

    private var tiles: InkTiledLayer?
    private var generation = 0
    /// Live stroke = frozen body (fill) + round tip line (stroke) + guarded prediction (stroke),
    /// drawn opaque inside one group whose opacity carries the ink alpha (no double-alpha overlap).
    private let liveGroup = CALayer()
    private let live = CAShapeLayer()
    private let liveTail = CAShapeLayer()
    private let predicted = CAShapeLayer()
    private let lassoLayer = CAShapeLayer()
    private let selectionLayer = CAShapeLayer()
    private var dragLayer: CALayer?
    private var pendingLayers: [Int: CALayer] = [:]
    /// Page rect each pending overlay waits for (re-registered when the tiled layer is replaced).
    private var pendingRects: [Int: CGRect] = [:]
    private var nextPendingID = 0
    private var refreshTask: Task<Void, Never>?
    private let input = InkInputGestureRecognizer()

    /// Mode captured when the current gesture began (dispatch stays on it until the gesture ends).
    private var gestureMode: Mode?
    /// A drawing / erasing / lasso gesture is in progress.
    var isInGesture: Bool { gestureMode != nil }
    /// Time of the last Pencil (or test finger) drawing event on any page.
    static var lastPencilActivity: CFTimeInterval = 0

    // Live stroke state
    /// Live stroke pipeline (InkCore): screen-space 1€ filter → pen dynamics → length-aware
    /// outline. The committed stroke comes out of the same pipeline.
    private var pipeline: InkStrokePipeline?
    private var t0: TimeInterval = 0
    private var liveColor = InkColor.black
    private var liveTool = InkTool.pen
    private var liveWidth = 2.5
    private var lastPressure: Double?

    // Eraser / lasso state
    private var gestureOriginal: InkDrawing?
    private var lastPoint: InkVec?
    private var faded: Set<UUID> = []
    private var heldErase = false
    private var lassoPoints: [InkVec] = []
    private var selection: Set<UUID> = []
    private var selectionRect: CGRect = .null
    /// Closed outline of the selection (the lasso shape the user drew, or the marquee rectangle).
    private var selectionOutline: [InkVec] = []
    private let trailEdge = CAShapeLayer()
    private let trailFill = CAShapeLayer()
    private var trailPoints: [CGPoint] = []
    private var dragStart: InkVec?
    private var eraseOnlyHighlighter = false
    private var lassoFilter: Bool?
    // Alignment guides while moving a selection
    private let guideLayer = CAShapeLayer()
    private var guideXs: [CGFloat] = []
    private var guideYs: [CGFloat] = []
    private var lastSnapKey = ""
    // Pencil hover preview
    private let hoverLayer = CAShapeLayer()
    private var dragCurrent: InkVec?

    init(pageID: UUID) {
        self.pageID = pageID
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        accessibilityIdentifier = "inkView"
        live.fillRule = .nonZero
        live.strokeColor = nil
        for l in [liveTail, predicted] {
            l.fillColor = nil
            l.lineCap = .round
            l.lineJoin = .round
        }
        for l in [live, liveTail, predicted] {
            l.actions = ["path": NSNull(), "contents": NSNull(), "position": NSNull(), "bounds": NSNull(),
                         "lineWidth": NSNull(), "strokeColor": NSNull(), "fillColor": NSNull()]
            liveGroup.addSublayer(l)
        }
        liveGroup.actions = ["opacity": NSNull(), "position": NSNull(), "bounds": NSNull()]
        lassoLayer.fillColor = UIColor.clear.cgColor
        lassoLayer.strokeColor = UIColor(white: 0.25, alpha: 0.8).cgColor
        lassoLayer.lineDashPattern = [5, 4]
        lassoLayer.actions = ["path": NSNull()]
        selectionLayer.fillColor = UIColor.clear.cgColor
        selectionLayer.strokeColor = UIColor(Theme.Colors.accent).withAlphaComponent(0.75).cgColor
        selectionLayer.lineDashPattern = [6, 4]
        selectionLayer.lineJoin = .round
        selectionLayer.actions = ["path": NSNull(), "transform": NSNull()]
        // Eraser trail: soft paper-coloured brush with a faint grey edge, under the Pencil tip.
        for (l, color) in [(trailEdge, UIColor(white: 0.45, alpha: 0.22)), (trailFill, UIColor(white: 1, alpha: 0.7))] {
            l.fillColor = nil
            l.strokeColor = color.cgColor
            l.lineCap = .round
            l.lineJoin = .round
            l.actions = ["path": NSNull(), "lineWidth": NSNull(), "opacity": NSNull()]
        }
        resumeTiles()
        layer.addSublayer(liveGroup)
        layer.addSublayer(lassoLayer)
        layer.addSublayer(selectionLayer)
        layer.addSublayer(trailEdge)
        layer.addSublayer(trailFill)
        guideLayer.strokeColor = UIColor(Theme.Colors.accent).withAlphaComponent(0.7).cgColor
        guideLayer.fillColor = nil
        guideLayer.actions = ["path": NSNull(), "lineWidth": NSNull()]
        layer.addSublayer(guideLayer)
        hoverLayer.actions = ["path": NSNull(), "fillColor": NSNull(), "strokeColor": NSNull(), "opacity": NSNull()]
        hoverLayer.isHidden = true
        layer.addSublayer(hoverLayer)
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        addGestureRecognizer(hover)
        input.cancelsTouchesInView = true
        input.delaysTouchesBegan = false
        input.isEnabled = false
        input.onTouches = { [weak self] phase, touch, event in self?.handle(phase, touch, event) }
        allowsFinger = false
        addGestureRecognizer(input)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let tiles, tiles.frame != bounds { tiles.frame = bounds }
        for l in [liveGroup, live, liveTail, predicted, lassoLayer, selectionLayer, trailEdge, trailFill, guideLayer, hoverLayer]
            where l.frame != bounds { l.frame = bounds }
        CATransaction.commit()
    }

    private func updateInputEnabled() {
        let on = mode != .none && isInputReady
        if input.isEnabled != on { input.isEnabled = on }
        isUserInteractionEnabled = on
    }

    // MARK: Drawing state

    /// Replaces the drawing (load, undo/redo, page edits). Any running gesture is abandoned and
    /// the selection cleared, so no gesture can commit against a stale snapshot.
    func setDrawing(_ d: InkDrawing, invalidate rect: CGRect? = nil) {
        if gestureMode != nil { abandonGesture() }
        let changed = d != drawing
        drawing = d
        clearSelection()
        faded = []
        heldErase = false
        syncTiles(invalidate: rect)
        if changed { refreshAllLevels() }          // undo/redo, load/merge, page edits
    }

    private func syncTiles(invalidate rect: CGRect?) {
        onDrawingChanged?()
        generation += 1
        guard let tiles else { return }
        tiles.state = InkTiledLayer.State(drawing: drawing, faded: faded, hidden: selectionHidden, generation: generation, darkPage: darkPage)
        tiles.invalidate(rect)
    }

    private var selectionHidden: Set<UUID> { dragLayer != nil ? selection : [] }

    /// Drops the tile layer (offscreen / memory warning). `resumeTiles()` recreates it.
    func suspendTiles() {
        refreshTask?.cancel()
        refreshTask = nil
        commitHeldErase()
        tiles?.removeFromSuperlayer()
        tiles = nil
        for (_, l) in pendingLayers { l.removeFromSuperlayer() }
        pendingLayers.removeAll()
        pendingRects.removeAll()
    }

    func resumeTiles() {
        guard tiles == nil else { return }
        let t = makeTiledLayer()
        layer.insertSublayer(t, at: 0)
        tiles = t
        syncTiles(invalidate: nil)
    }

    private func makeTiledLayer() -> InkTiledLayer {
        let t = InkTiledLayer()
        t.contentsScale = UIScreen.main.scale
        t.frame = bounds
        t.cache = pathCache
        t.onCovered = { [weak self] id in self?.removePending(id) }
        return t
    }

    /// CATiledLayer keeps tiles for every level of detail; `setNeedsDisplay(in:)` only gets the
    /// level on screen redrawn, and while zooming the other levels' (stale) tiles are shown as
    /// placeholders — erased or moved ink would flash. After such edits the tiled layer is
    /// replaced by a fresh one (no cached levels); the old one stays on top until the fresh one
    /// has drawn the visible area (its current-level tiles are already up to date), 1 s fallback.
    private func refreshAllLevels() {
        refreshTask?.cancel()
        refreshTask = nil
        guard let old = tiles else { return }
        let fresh = makeTiledLayer()
        fresh.state = InkTiledLayer.State(drawing: drawing, faded: faded, hidden: selectionHidden, generation: generation, darkPage: darkPage)
        guard superview != nil else {
            // Detached (e.g. drawing replaced before the overlay is attached): nothing is on
            // screen, so swap at once — the old layer's cached zoom levels must never show again.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.insertSublayer(fresh, below: old)
            old.removeFromSuperlayer()
            CATransaction.commit()
            tiles = fresh
            for (pid, r) in pendingRects { fresh.awaitCoverage(id: pid, rect: r) }
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.insertSublayer(fresh, below: old)
        CATransaction.commit()
        tiles = fresh
        fresh.setNeedsDisplay()
        // Overlays still waiting on the old layer now wait for the fresh one.
        for (pid, r) in pendingRects { fresh.awaitCoverage(id: pid, rect: r) }
        nextPendingID += 1
        let id = nextPendingID
        pendingLayers[id] = old                      // removed like a pending overlay
        var visible = CGRect.null
        if let window { visible = convert(window.bounds, from: window).intersection(bounds) }
        if visible.isNull || visible.width <= 0 || visible.height <= 0 {
            removePending(id)
        } else {
            fresh.awaitCoverage(id: id, rect: visible)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.removePending(id) }
        }
    }

    /// Additions can't show erased ink, but other levels would miss the new stroke while zooming:
    /// refresh all levels once writing pauses (coalesced, so fast writing doesn't swap per stroke).
    private func scheduleLevelRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            self?.refreshAllLevels()
        }
    }

    /// Keeps `l` (the just-committed ink) above the tiles until the tiles covering `rect` have
    /// been drawn with the new state (1 s fallback), so pen-up never flickers or double-darkens.
    private func showPending(_ l: CALayer, covering rect: CGRect) {
        nextPendingID += 1
        let id = nextPendingID
        pendingLayers[id] = l
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let tiles { layer.insertSublayer(l, above: tiles) } else { layer.insertSublayer(l, at: 0) }
        CATransaction.commit()
        let r = rect.insetBy(dx: -1, dy: -1)
        pendingRects[id] = r
        if let tiles {
            tiles.awaitCoverage(id: id, rect: r)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.removePending(id) }
    }

    private func removePending(_ id: Int) {
        pendingRects[id] = nil
        guard let l = pendingLayers.removeValue(forKey: id) else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        l.removeFromSuperlayer()
        CATransaction.commit()
    }

    // MARK: Touch handling

    /// Apple Pencil force → pressure with a gentle curve (normal writing ≈ 0.4–0.7). Estimated
    /// force values (still expecting an update) reuse the last real pressure. Pencils without
    /// pressure (force 0, e.g. USB-C) and fingers get a constant 0.5.
    private func pressure(_ t: UITouch) -> Double {
        guard t.type == .pencil else { return 0.5 }
        if t.estimatedPropertiesExpectingUpdates.contains(.force) { return lastPressure ?? 0.5 }
        let f = Double(t.force)
        guard f > 0 else { return lastPressure ?? 0.5 }
        let p = min(1, pow(f / 2.0, 0.7))
        lastPressure = p
        return p
    }

    private func pagePoint(_ t: UITouch) -> InkPoint {
        let p = t.preciseLocation(in: self)
        return InkPoint(x: Double(p.x), y: Double(p.y), pressure: pressure(t), time: t.timestamp - t0)
    }

    private func samples(_ touch: UITouch, _ event: UIEvent?) -> [UITouch] {
        event?.coalescedTouches(for: touch) ?? [touch]
    }

    private func handle(_ phase: InkInputGestureRecognizer.Phase, _ touch: UITouch, _ event: UIEvent?) {
        Self.lastPencilActivity = CACurrentMediaTime()
        if phase == .began {
            guard mode != .none, isInputReady else { setScrollingEnabled(true); return }
            gestureMode = mode
            t0 = touch.timestamp
            lastPressure = nil
            setScrollingEnabled(false)
        }
        guard let gm = gestureMode else { return }      // gesture already finished (tool change / reset)
        switch gm {
        case .none: break
        case .ink(let tool, let color, let width): handleInk(phase, touch, event, tool: tool, color: color, width: width)
        case .erasePartial: handlePartialErase(phase, touch, event)
        case .eraseStroke: handleStrokeErase(phase, touch, event, onlyHighlighter: false)
        case .eraseHighlighter: handleStrokeErase(phase, touch, event, onlyHighlighter: true)
        case .lasso(let filter): handleLasso(phase, touch, event, filter: filter)
        }
        if phase == .ended || phase == .cancelled {
            gestureMode = nil
            setScrollingEnabled(true)
            if !trailPoints.isEmpty { endTrail() }
        }
    }

    /// Ends the running gesture with its own tool: commit what was done so far (or discard).
    private func finishGesture(commit: Bool) {
        guard let gm = gestureMode else { return }
        gestureMode = nil
        switch gm {
        case .none: break
        case .ink: if commit { commitLiveStroke() } else { clearLive() }
        case .erasePartial: endTrail(); if commit { finishEdit() } else { abandonPartial() }
        case .eraseStroke, .eraseHighlighter: endTrail(); if commit { removeFaded(); onGestureEnd?() } else { unfade() }
        case .lasso: cancelLasso()
        }
        setScrollingEnabled(true)
    }

    private func abandonGesture() { finishGesture(commit: false) }

    private func setScrollingEnabled(_ on: Bool) {
        guard let sv = scrollView else { return }
        sv.panGestureRecognizer.isEnabled = on
        sv.pinchGestureRecognizer?.isEnabled = on
    }

    private func prepareLiveLayers(color: InkColor, tool: InkTool) {
        let scale = UIScreen.main.scale * max(displayScale, 1)
        let ui = InkRenderer.uiColor(color, tool: tool, darkPage: darkPage)
        var alpha: CGFloat = 1
        ui.getRed(nil, green: nil, blue: nil, alpha: &alpha)
        let opaque = ui.withAlphaComponent(1).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        liveGroup.opacity = Float(alpha)
        live.fillColor = opaque
        liveTail.strokeColor = opaque
        predicted.strokeColor = opaque
        for l in [live, liveTail, predicted] {
            l.contentsScale = min(scale, 12)
            l.path = nil
        }
        CATransaction.commit()
    }

    // MARK: Pen / highlighter

    private func handleInk(_ phase: InkInputGestureRecognizer.Phase, _ touch: UITouch, _ event: UIEvent?,
                           tool: InkTool, color: InkColor, width: Double) {
        switch phase {
        case .began:
            liveTool = tool; liveColor = color; liveWidth = width
            let p = InkStrokePipeline(tool: tool, color: color, width: width, scale: Double(max(displayScale, 0.1)))
            pipeline = p
            prepareLiveLayers(color: color, tool: tool)
            p.add(pagePoint(touch))
            updateLive(touch: touch, event: event)
        case .moved:
            for t in samples(touch, event) { pipeline?.add(pagePoint(t)) }
            updateLive(touch: touch, event: event)
        case .ended:
            if let event { for t in samples(touch, event) { pipeline?.add(pagePoint(t)) } }
            commitLiveStroke()
        case .cancelled:
            commitLiveStroke()                       // keep what was drawn so far
        }
    }

    private func updateLive(touch: UITouch, event: UIEvent?) {
        guard let pipeline else { return }
        // Frozen body (never changes once drawn) + round tip on the latest filtered point.
        let frame = pipeline.liveFrame()
        let body = frame.body.count > 2 ? InkRenderer.outlinePath(frame.body) : nil
        let tail = CGMutablePath()
        if let first = frame.tail.first {
            tail.move(to: CGPoint(x: first.x, y: first.y))
            if frame.tail.count == 1 { tail.addLine(to: CGPoint(x: first.x, y: first.y)) }
            for v in frame.tail.dropFirst() { tail.addLine(to: CGPoint(x: v.x, y: v.y)) }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        live.path = body
        let cap: CAShapeLayerLineCap = frame.roundTip ? .round : .butt
        if liveTail.lineCap != cap { liveTail.lineCap = cap; predicted.lineCap = cap }
        liveTail.lineWidth = CGFloat(frame.tipRadius * 2)
        liveTail.path = tail
        predicted.lineWidth = CGFloat(frame.tipRadius * 2)
        predicted.path = predictionPath(from: pipeline, frame: frame, touch: touch, event: event)
        CATransaction.commit()
    }

    /// Short same-width continuation from the latest point: at most 2 predicted samples within
    /// ~8 ms, dropped on tight curves (predicted direction > 30° off the recent tangent). Separate
    /// layer: it never alters the drawn tail.
    private func predictionPath(from pipeline: InkStrokePipeline, frame: InkLiveFrame, touch: UITouch,
                                event: UIEvent?) -> CGPath? {
        guard let predictedTouches = event?.predictedTouches(for: touch), !predictedTouches.isEmpty,
              let tip = frame.tail.last, frame.tail.count >= 2 else { return nil }
        // At most 2 predicted samples within ~8 ms; positions only (predicted force never
        // touches `lastPressure`), filtered through COPIES of the pipeline state.
        let raws = predictedTouches.prefix(2).filter { $0.timestamp - touch.timestamp <= 0.008 }.map { t -> InkPoint in
            let p = t.preciseLocation(in: self)
            return InkPoint(x: Double(p.x), y: Double(p.y), pressure: lastPressure ?? 0.5, time: t.timestamp - t0)
        }
        guard !raws.isEmpty else { return nil }
        let tangent = tip - frame.tail[frame.tail.count - 2]
        guard tangent.length > 0.05 else { return nil }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: tip.x, y: tip.y))
        var added = 0
        for v in pipeline.predicted(raws) {
            let d = v - tip
            guard d.length > 0.2 else { continue }
            guard d.dot(tangent) / (d.length * tangent.length) > cos(Double.pi / 6) else { return nil }  // tight curve
            path.addLine(to: CGPoint(x: v.x, y: v.y))
            added += 1
        }
        return added > 0 ? path : nil
    }

    private func clearLive() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        live.path = nil
        liveTail.path = nil
        predicted.path = nil
        CATransaction.commit()
        pipeline = nil
    }

    private func commitLiveStroke() {
        guard let pipeline, !pipeline.isEmpty else { clearLive(); return }
        // Committed from exactly the live pipeline (storage simplification happens at save time),
        // so the shape does not shift at pen-up; finish() snaps onto the pen-up point.
        var stroke = pipeline.finish()
        if liveTool == .highlighter, snapsHighlighterToText { stroke = straightened(stroke) }
        let old = drawing
        drawing.strokes.append(stroke)
        let pending = CAShapeLayer()
        pending.frame = bounds
        pending.contentsScale = live.contentsScale
        pending.fillColor = InkRenderer.uiColor(for: stroke, darkPage: darkPage).cgColor
        pending.path = pathCache.path(for: stroke)
        pending.actions = ["path": NSNull(), "opacity": NSNull()]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        live.path = nil
        liveTail.path = nil
        predicted.path = nil
        CATransaction.commit()
        self.pipeline = nil
        let rect = stroke.bounds.cgRect
        syncTiles(invalidate: rect)
        showPending(pending, covering: rect)
        scheduleLevelRefresh()
        onCommit?(old, drawing)
        onGestureEnd?()
    }

    // MARK: Erasers

    private var eraserRadius: Double { Double(7 / max(displayScale, 0.1)) }

    private func eraserPath(_ touch: UITouch, _ event: UIEvent?) -> [InkVec] {
        var path: [InkVec] = []
        if let lastPoint { path.append(lastPoint) }
        for t in samples(touch, event) {
            let p = t.preciseLocation(in: self)
            path.append(InkVec(Double(p.x), Double(p.y)))
            trailPoints.append(p)
        }
        lastPoint = path.last
        updateTrail()
        return path
    }

    /// Short trail (last ~14 samples) showing the eraser's reach; always visible while erasing,
    /// even if nothing is hit.
    private func updateTrail() {
        if trailPoints.count > 14 { trailPoints.removeFirst(trailPoints.count - 14) }
        guard let first = trailPoints.first else { return }
        let path = CGMutablePath()
        path.move(to: first)
        for p in trailPoints.dropFirst() { path.addLine(to: p) }
        if trailPoints.count == 1 { path.addLine(to: first) }
        let w = CGFloat(eraserRadius * 2)
        let scale = max(displayScale, 0.1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        trailFill.removeAnimation(forKey: "fade")
        trailEdge.removeAnimation(forKey: "fade")
        trailFill.opacity = 1
        trailEdge.opacity = 1
        trailFill.lineWidth = w
        trailEdge.lineWidth = w + 2 / scale
        trailFill.path = path
        trailEdge.path = path
        CATransaction.commit()
    }

    private func endTrail() {
        trailPoints = []
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.duration = 0.15
        for l in [trailFill, trailEdge] {
            l.add(fade, forKey: "fade")
            l.opacity = 0
        }
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.trailPoints.isEmpty else { return }
            self.trailFill.path = nil
            self.trailEdge.path = nil
        }
        CATransaction.commit()
    }

    /// Partial (pixel) eraser: strokes are cut immediately as the Pencil moves.
    private func handlePartialErase(_ phase: InkInputGestureRecognizer.Phase, _ touch: UITouch, _ event: UIEvent?) {
        switch phase {
        case .began:
            gestureOriginal = drawing
            lastPoint = nil
            eraseAlong(eraserPath(touch, event))
        case .moved:
            eraseAlong(eraserPath(touch, event))
        case .ended:
            if event != nil { eraseAlong(eraserPath(touch, event)) }
            finishEdit()
        case .cancelled:
            finishEdit()                              // keep the erasing done so far
        }
    }

    private func eraseAlong(_ path: [InkVec]) {
        guard !path.isEmpty else { return }
        let hit = drawing.strokesHit(byEraserPath: path, radius: eraserRadius)
        guard !hit.isEmpty else { return }
        var dirty = CGRect.null
        for i in hit { dirty = dirty.union(drawing.strokes[i].bounds.cgRect) }
        drawing = drawing.erasePartial(alongPath: path, radius: eraserRadius)
        syncTiles(invalidate: dirty)
    }

    private func abandonPartial() {
        if let o = gestureOriginal {
            drawing = o
            syncTiles(invalidate: nil)
            refreshAllLevels()
        }
        gestureOriginal = nil
        lastPoint = nil
    }

    /// Whole-stroke eraser: touched strokes turn 30 % instantly and are removed on lift.
    private func handleStrokeErase(_ phase: InkInputGestureRecognizer.Phase, _ touch: UITouch, _ event: UIEvent?,
                                   onlyHighlighter: Bool) {
        eraseOnlyHighlighter = onlyHighlighter
        switch phase {
        case .began:
            commitHeldErase()
            lastPoint = nil
            faded = []
            fadeAlong(eraserPath(touch, event))
        case .moved:
            fadeAlong(eraserPath(touch, event))
        case .ended:
            if event != nil { fadeAlong(eraserPath(touch, event)) }
            if holdsErasePreview, !faded.isEmpty {
                heldErase = true
            } else {
                removeFaded()
            }
            onGestureEnd?()
        case .cancelled:
            unfade()
        }
    }

    private var fadedBounds: CGRect {
        var r = CGRect.null
        for s in drawing.strokes where faded.contains(s.id) { r = r.union(s.bounds.cgRect) }
        return r
    }

    private func fadeAlong(_ path: [InkVec]) {
        guard !path.isEmpty else { return }
        var dirty = CGRect.null
        for i in drawing.strokesHit(byEraserPath: path, radius: eraserRadius) {
            let s = drawing.strokes[i]
            if eraseOnlyHighlighter && s.tool != .highlighter { continue }
            if faded.insert(s.id).inserted { dirty = dirty.union(s.bounds.cgRect) }
        }
        if !dirty.isNull { syncTiles(invalidate: dirty) }
    }

    private func unfade() {
        let dirty = fadedBounds
        faded = []
        heldErase = false
        if !dirty.isNull { syncTiles(invalidate: dirty); refreshAllLevels() }
    }

    private func removeFaded() {
        heldErase = false
        guard !faded.isEmpty else { return }
        let old = drawing
        let dirty = fadedBounds
        let gone = faded
        fadeOut(drawing.strokes.filter { gone.contains($0.id) })
        drawing = InkDrawing(strokes: drawing.strokes.filter { !gone.contains($0.id) })
        faded = []
        syncTiles(invalidate: dirty)
        refreshAllLevels()
        onCommit?(old, drawing)
    }

    /// Calm erase: removed strokes fade from their erase preview to 0 while shrinking ~1 pt (150 ms).
    private func fadeOut(_ strokes: [InkStroke]) {
        guard !strokes.isEmpty, strokes.count <= 400 else { return }
        let container = CALayer()
        container.frame = bounds
        let scale = min(UIScreen.main.scale * max(displayScale, 1), 12)
        var r = CGRect.null
        for s in strokes {
            let l = CAShapeLayer()
            l.frame = bounds
            l.contentsScale = scale
            l.path = pathCache.path(for: s)
            l.fillColor = InkRenderer.erasePreviewColor(for: s, darkPage: darkPage).cgColor
            container.addSublayer(l)
            r = r.union(s.bounds.cgRect)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let tiles { layer.insertSublayer(container, above: tiles) } else { layer.addSublayer(container) }
        CATransaction.commit()
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1; fade.toValue = 0
        let shrink = CABasicAnimation(keyPath: "transform")
        let k = r.width > 2 ? max(0.9, (r.width - 2) / r.width) : 1
        var t = CATransform3DMakeTranslation(r.midX, r.midY, 0)
        t = CATransform3DScale(t, k, k, 1)
        t = CATransform3DTranslate(t, -r.midX, -r.midY, 0)
        shrink.fromValue = CATransform3DIdentity
        shrink.toValue = t
        let group = CAAnimationGroup()
        group.animations = [fade, shrink]
        group.duration = UIAccessibility.isReduceMotionEnabled ? 0.01 : 0.15
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        CATransaction.begin()
        CATransaction.setCompletionBlock { container.removeFromSuperlayer() }
        container.add(group, forKey: "fadeOut")
        CATransaction.commit()
    }

    /// Commits a preview kept by the UI-test hook.
    func commitHeldErase() {
        if heldErase { removeFaded() }
    }

    private func finishEdit() {
        if let o = gestureOriginal, o != drawing {
            refreshAllLevels()
            onCommit?(o, drawing)
        }
        gestureOriginal = nil
        lastPoint = nil
        onGestureEnd?()
    }

    // MARK: Lasso

    private func handleLasso(_ phase: InkInputGestureRecognizer.Phase, _ touch: UITouch, _ event: UIEvent?,
                             filter: Bool?) {
        lassoFilter = filter
        let loc = touch.preciseLocation(in: self)
        let p = InkVec(Double(loc.x), Double(loc.y))
        switch phase {
        case .began:
            if !selection.isEmpty, selectionContains(loc) {
                beginDrag(at: p)
            } else {
                clearSelection()
                lassoPoints = [p]
            }
        case .moved:
            if dragStart != nil {
                updateDrag(to: p)
            } else {
                for t in samples(touch, event) {
                    let q = t.preciseLocation(in: self)
                    lassoPoints.append(InkVec(Double(q.x), Double(q.y)))
                }
                updateLassoLayer()
            }
        case .ended:
            if dragStart != nil { endDrag(at: p) } else { finishLasso() }
        case .cancelled:
            cancelLasso()
        }
    }

    /// Ends a lasso gesture without selecting; a running drag is committed where it is.
    private func cancelLasso() {
        if dragStart != nil { endDrag(at: dragCurrent ?? dragStart ?? .zero) }
        lassoPoints = []
        lassoLayer.path = nil
    }

    private func updateLassoLayer() {
        let path = CGMutablePath()
        if let f = lassoPoints.first {
            path.move(to: CGPoint(x: f.x, y: f.y))
            for v in lassoPoints.dropFirst() { path.addLine(to: CGPoint(x: v.x, y: v.y)) }
        }
        lassoLayer.lineWidth = 1.5 / max(displayScale, 0.1)
        lassoLayer.lineDashPattern = [NSNumber(value: Double(5 / max(displayScale, 0.1))),
                                      NSNumber(value: Double(4 / max(displayScale, 0.1)))]
        lassoLayer.path = path
    }

    private func finishLasso() {
        var polygon = lassoPoints
        // A nearly straight drag encloses no area: treat it as the diagonal of a rectangle
        // (marquee select).
        if polygon.count >= 2 {
            let box = InkRect(bounding: polygon)
            var area = 0.0
            for i in polygon.indices {
                let a = polygon[i], b = polygon[(i + 1) % polygon.count]
                area += a.x * b.y - b.x * a.y
            }
            if abs(area) / 2 < 0.15 * box.width * box.height, box.width > 10, box.height > 10 {
                polygon = [InkVec(box.minX, box.minY), InkVec(box.maxX, box.minY),
                           InkVec(box.maxX, box.maxY), InkVec(box.minX, box.maxY)]
            }
        }
        var picked = drawing.strokes(inLasso: polygon)
        if let onlyHL = lassoFilter { picked = picked.filter { (drawing.strokes[$0].tool == .highlighter) == onlyHL } }
        lassoPoints = []
        lassoLayer.path = nil
        guard !picked.isEmpty else { notifySelection(); return }
        selection = Set(picked.map { drawing.strokes[$0].id })
        selectionOutline = polygon
        updateSelectionRect()
        notifySelection()
    }

    private func notifySelection() {
        onSelectionChanged?(selection.isEmpty || selectionRect.isNull ? nil : selectionRect)
    }

    /// Inside the drawn outline, or near the selected strokes.
    private func selectionContains(_ p: CGPoint) -> Bool {
        if selectionRect.insetBy(dx: -12, dy: -12).contains(p),
           selectionOutline.count < 3 || InkMath.polygonContains(selectionOutline, InkVec(Double(p.x), Double(p.y))) {
            return true
        }
        return selectionRect.insetBy(dx: -4, dy: -4).contains(p)
    }

    private func updateSelectionRect() {
        var r = CGRect.null
        for s in drawing.strokes where selection.contains(s.id) { r = r.union(s.bounds.cgRect) }
        selectionRect = r
        guard !r.isNull else { selectionLayer.path = nil; selectionLayer.removeAnimation(forKey: "ants"); return }
        let scale = max(displayScale, 0.1)
        let path: CGPath
        if selectionOutline.count >= 3 {
            // The lasso shape the user drew (closed), smoothed a little.
            let m = CGMutablePath()
            m.move(to: CGPoint(x: selectionOutline[0].x, y: selectionOutline[0].y))
            for v in selectionOutline.dropFirst() { m.addLine(to: CGPoint(x: v.x, y: v.y)) }
            m.closeSubpath()
            path = m
        } else {
            path = UIBezierPath(roundedRect: r.insetBy(dx: -6 / scale, dy: -6 / scale), cornerRadius: 6 / scale).cgPath
        }
        let dash = 6 / scale, gap = 4 / scale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        selectionLayer.lineWidth = 1.5 / scale
        selectionLayer.lineDashPattern = [NSNumber(value: Double(dash)), NSNumber(value: Double(gap))]
        selectionLayer.path = path
        CATransaction.commit()
        // Marching ants.
        let ants = CABasicAnimation(keyPath: "lineDashPhase")
        ants.fromValue = 0
        ants.toValue = -(dash + gap)
        ants.duration = 0.5
        ants.repeatCount = .infinity
        selectionLayer.add(ants, forKey: "ants")
    }

    func clearSelection() {
        let had = !selection.isEmpty
        selection = []
        selectionRect = .null
        selectionOutline = []
        selectionLayer.removeAnimation(forKey: "ants")
        selectionLayer.path = nil
        lassoLayer.path = nil
        lassoPoints = []
        guideLayer.path = nil
        if had { onSelectionChanged?(nil) }
    }

    private func beginDrag(at p: InkVec) {
        dragStart = p
        dragCurrent = p
        let container = CALayer()
        container.frame = bounds
        container.actions = ["transform": NSNull(), "position": NSNull()]
        let scale = UIScreen.main.scale * max(displayScale, 1)
        for s in drawing.strokes where selection.contains(s.id) {
            let l = CAShapeLayer()
            l.frame = bounds
            l.contentsScale = min(scale, 12)
            l.path = pathCache.path(for: s)
            l.fillColor = InkRenderer.uiColor(for: s, darkPage: darkPage).cgColor
            container.addSublayer(l)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let tiles { layer.insertSublayer(container, above: tiles) } else { layer.insertSublayer(container, at: 0) }
        dragLayer = container
        prepareGuides()
        onSelectionChanged?(nil)                       // hide the action strip while moving
        CATransaction.commit()
        syncTiles(invalidate: selectionRect)          // hide originals in the tiles
    }

    private func updateDrag(to p: InkVec) {
        guard let start = dragStart, let drag = dragLayer else { return }
        dragCurrent = p
        let d = snapped(p - start)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drag.setAffineTransform(CGAffineTransform(translationX: d.x, y: d.y))
        selectionLayer.setAffineTransform(CGAffineTransform(translationX: d.x, y: d.y))
        CATransaction.commit()
    }

    private func endDrag(at p: InkVec) {
        guard let start = dragStart else { return }
        let delta = snapped(p - start)
        dragStart = nil
        dragCurrent = nil
        guideLayer.path = nil
        lastSnapKey = ""
        let oldRect = selectionRect
        let old = drawing
        // Dragged beyond the page edge: hand the strokes to the page under the finger.
        let finger = CGPoint(x: p.x, y: p.y)
        if !bounds.contains(finger), let move = onMoveOffPage {
            let moving = drawing.strokes.filter { selection.contains($0.id) }.map { $0.translated(by: delta) }
            if !moving.isEmpty, move(moving, finger) {
                let gone = selection
                let drag = dragLayer
                dragLayer = nil
                drag?.removeFromSuperlayer()
                drawing = InkDrawing(strokes: drawing.strokes.filter { !gone.contains($0.id) })
                clearSelection()
                selectionLayer.setAffineTransform(.identity)
                syncTiles(invalidate: oldRect)
                refreshAllLevels()
                return              // the controller registers one undo step for both pages
            }
        }
        if delta.length > 0.01 {
            drawing = drawing.translating(strokeIDs: selection, by: delta)
            selectionOutline = selectionOutline.map { $0 + delta }
        }
        let drag = dragLayer
        dragLayer = nil                             // tiles draw the moved strokes again
        selectionLayer.setAffineTransform(.identity)
        updateSelectionRect()
        notifySelection()
        let dirty = oldRect.union(selectionRect)
        syncTiles(invalidate: dirty)
        refreshAllLevels()
        if let drag {
            // The drag layer stays until the tiles show the moved strokes (no flicker); it is
            // already detached from `dragLayer`, so the tiles draw the strokes at their new place.
            drag.removeFromSuperlayer()
            let moved = CALayer()
            moved.frame = bounds
            for sub in drag.sublayers ?? [] { moved.addSublayer(sub) }
            moved.setAffineTransform(drag.affineTransform())
            showPending(moved, covering: dirty)
        }
        if old != drawing { onCommit?(old, drawing) }
    }

    // MARK: Highlighter snap

    /// A mostly horizontal highlighter stroke is straightened on lift: onto the text line under it
    /// (vertical centre, height ≈ line height) when the page has a text layer, else onto its own
    /// median y.
    private func straightened(_ stroke: InkStroke) -> InkStroke {
        let b = stroke.pointBounds
        guard stroke.points.count >= 2, b.width > 24, b.height < max(14, b.width * 0.18) else { return stroke }
        var y = stroke.points.map(\.y).sorted()[stroke.points.count / 2]
        var width = stroke.width
        if let line = lineSnap?(b.cgRect.insetBy(dx: 0, dy: -6)) {
            y = Double((line.0 + line.1) / 2)
            width = Double(max(8, min(40, line.1 - line.0 + 2)))
        }
        let x0 = b.minX, x1 = b.maxX
        let t0 = stroke.points.first?.time ?? 0, t1 = stroke.points.last?.time ?? 0
        let pts = [InkPoint(x: x0, y: y, pressure: 0.5, time: t0), InkPoint(x: x1, y: y, pressure: 0.5, time: t1)]
        return InkStroke(id: stroke.id, tool: stroke.tool, color: stroke.color, width: width, points: pts)
    }

    // MARK: Selection actions (lasso strip)

    var hasSelection: Bool { !selection.isEmpty }
    var selectedStrokes: [InkStroke] { drawing.strokes.filter { selection.contains($0.id) } }
    var selectionBounds: CGRect { selectionRect }

    /// Closed lasso outline (page coordinates) of the current selection.
    var selectionOutlinePath: CGPath? {
        guard selectionOutline.count >= 3 else { return selectionRect.isNull ? nil : CGPath(rect: selectionRect, transform: nil) }
        let m = CGMutablePath()
        m.move(to: CGPoint(x: selectionOutline[0].x, y: selectionOutline[0].y))
        for v in selectionOutline.dropFirst() { m.addLine(to: CGPoint(x: v.x, y: v.y)) }
        m.closeSubpath()
        return m
    }

    /// Replaces the drawing as an edit (registers undo via onCommit) and keeps a selection.
    private func commitEdit(_ new: InkDrawing, select ids: Set<UUID>, outlineOffset: InkVec = .zero, removes: Bool) {
        let old = drawing
        let oldRect = selectionRect
        if removes {
            fadeOut(drawing.strokes.filter { !Set(new.strokes.map(\.id)).contains($0.id) })
        }
        drawing = new
        selection = ids.filter { id in new.strokes.contains { $0.id == id } }
        if selection.isEmpty { selectionOutline = [] } else { selectionOutline = selectionOutline.map { $0 + outlineOffset } }
        updateSelectionRect()
        syncTiles(invalidate: oldRect.union(selectionRect))
        refreshAllLevels()
        notifySelection()
        if old != drawing { onCommit?(old, drawing) }
    }

    func deleteSelection() {
        guard !selection.isEmpty else { return }
        let gone = selection
        commitEdit(InkDrawing(strokes: drawing.strokes.filter { !gone.contains($0.id) }), select: [], removes: true)
        clearSelection()
    }

    func copySelection() {
        guard !selection.isEmpty else { return }
        InkClipboard.shared.strokes = selectedStrokes
        UIPasteboard.general.string = nil
    }

    func cutSelection() {
        copySelection()
        deleteSelection()
    }

    /// Copies the selection 16 pt down-right and selects the copy.
    func duplicateSelection() {
        guard !selection.isEmpty else { return }
        let offset = InkVec(16, 16)
        let copies = selectedStrokes.map { s -> InkStroke in var c = s.translated(by: offset); c.id = UUID(); return c }
        commitEdit(InkDrawing(strokes: drawing.strokes + copies), select: Set(copies.map(\.id)),
                   outlineOffset: offset, removes: false)
    }

    /// Recolours the selected strokes (highlighters keep their translucency).
    func recolorSelection(_ color: UIColor) {
        guard !selection.isEmpty else { return }
        var new = drawing
        for i in new.strokes.indices where selection.contains(new.strokes[i].id) {
            let alpha = new.strokes[i].tool == .highlighter ? Theme.Ink.highlighterAlpha : 1
            new.strokes[i].color = InkColor(color.withAlphaComponent(alpha))
        }
        commitEdit(new, select: selection, removes: false)
    }

    /// Pastes the clipboard strokes, centred on `point` (page coordinates), and selects them.
    func paste(at point: CGPoint) {
        let clip = InkClipboard.shared.strokes
        guard !clip.isEmpty else { return }
        let b = InkDrawing(strokes: clip).bounds
        let target = CGPoint(x: min(max(point.x, b.width / 2), bounds.width - b.width / 2),
                             y: min(max(point.y, b.height / 2), bounds.height - b.height / 2))
        let offset = InkVec(Double(target.x) - b.midX, Double(target.y) - b.midY)
        let pasted = clip.map { s -> InkStroke in var c = s.translated(by: offset); c.id = UUID(); return c }
        selectionOutline = []
        commitEdit(InkDrawing(strokes: drawing.strokes + pasted), select: Set(pasted.map(\.id)), removes: false)
    }

    /// Adds strokes moved here from another page (cross-page lasso move); returns old/new drawing.
    func receiveStrokes(_ strokes: [InkStroke]) -> (InkDrawing, InkDrawing) {
        let old = drawing
        drawing.strokes.append(contentsOf: strokes)
        var r = CGRect.null
        for s in strokes { r = r.union(s.bounds.cgRect) }
        syncTiles(invalidate: r)
        refreshAllLevels()
        return (old, drawing)
    }

    // MARK: Alignment guides

    /// Candidate lines: page edges + centre, and other strokes' bounds (capped for speed).
    private func prepareGuides() {
        var xs: [CGFloat] = [bounds.minX + 36, bounds.midX, bounds.maxX - 36]
        var ys: [CGFloat] = [bounds.minY + 36, bounds.midY, bounds.maxY - 36]
        for s in drawing.strokes.prefix(400) where !selection.contains(s.id) {
            let b = s.bounds.cgRect
            xs.append(b.minX); xs.append(b.maxX)
            ys.append(b.minY); ys.append(b.maxY)
        }
        guideXs = xs
        guideYs = ys
    }

    /// Snaps the moved selection's edges / centre to the nearest guide within ~6 pt on screen and
    /// draws the guide lines (light haptic when a new snap engages).
    private func snapped(_ d: InkVec) -> InkVec {
        guard !selectionRect.isNull else { return d }
        let tol = 6 / max(displayScale, 0.1)
        let r = selectionRect.offsetBy(dx: d.x, dy: d.y)
        func best(_ values: [CGFloat], _ lines: [CGFloat]) -> (CGFloat, CGFloat)? {
            var bestDelta: CGFloat = .infinity, bestLine: CGFloat = 0
            for v in values { for l in lines where abs(l - v) < abs(bestDelta) { bestDelta = l - v; bestLine = l } }
            return abs(bestDelta) <= tol ? (bestDelta, bestLine) : nil
        }
        var out = d
        let path = CGMutablePath()
        var key = ""
        if let (dx, x) = best([r.minX, r.midX, r.maxX], guideXs) {
            out.x += Double(dx)
            path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: bounds.height))
            key += "x\(Int(x))"
        }
        if let (dy, y) = best([r.minY, r.midY, r.maxY], guideYs) {
            out.y += Double(dy)
            path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: bounds.width, y: y))
            key += "y\(Int(y))"
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        guideLayer.lineWidth = 1 / max(displayScale, 0.1)
        guideLayer.path = key.isEmpty ? nil : path
        CATransaction.commit()
        if !key.isEmpty, key != lastSnapKey { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6) }
        lastSnapKey = key
        return out
    }

    // MARK: Pencil hover

    /// Apple Pencil hover (iPadOS 16.1+): eraser ring or pen tip preview at the hover location.
    @objc private func handleHover(_ g: UIHoverGestureRecognizer) {
        guard isInputReady else { hideHover(); return }
        switch g.state {
        case .began, .changed:
            let p = g.location(in: self)
            let scale = max(displayScale, 0.1)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            switch mode {
            case .erasePartial, .eraseStroke, .eraseHighlighter:
                let r = CGFloat(eraserRadius)
                hoverLayer.path = UIBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).cgPath
                hoverLayer.fillColor = UIColor(white: 1, alpha: 0.35).cgColor
                hoverLayer.strokeColor = UIColor(white: 0.35, alpha: 0.6).cgColor
                hoverLayer.lineWidth = 1 / scale
            case .ink(let tool, let color, let width):
                // The width ordinary writing really draws (fountain: nominal; others ≈ 1.04×).
                let r = CGFloat(max(InkStrokeOptions.typicalDiameter(tool, width: width) / 2, 0.4))
                hoverLayer.path = UIBezierPath(ovalIn: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)).cgPath
                hoverLayer.fillColor = InkRenderer.uiColor(color, tool: tool, darkPage: darkPage).withAlphaComponent(0.5).cgColor
                hoverLayer.strokeColor = nil
            default:
                hoverLayer.path = nil
            }
            hoverLayer.isHidden = hoverLayer.path == nil
            CATransaction.commit()
        default:
            hideHover()
        }
    }

    private func hideHover() {
        hoverLayer.isHidden = true
        hoverLayer.path = nil
    }
}

// MARK: - Ink clipboard

/// In-app clipboard for lasso Copy / Cut / Paste (strokes keep full fidelity).
@MainActor
final class InkClipboard {
    static let shared = InkClipboard()
    var strokes: [InkStroke] = []
    var hasStrokes: Bool { !strokes.isEmpty }
}

// MARK: - PencilKit bridge (migration + classic mode)

enum PencilKitBridge {
    static let maxForce = 4.166_666_666_666_667

    /// PKDrawing → InkDrawing (on-curve samples every 1 pt, transform applied).
    static func inkDrawing(from pk: PKDrawing) -> InkDrawing {
        var strokes: [InkStroke] = []
        strokes.reserveCapacity(pk.strokes.count)
        for s in pk.strokes {
            let t = s.transform
            var pts: [InkStroke.LegacyPoint] = []
            for p in s.path.interpolatedPoints(by: .distance(1)) {
                let l = p.location.applying(t)
                pts.append((x: Double(l.x), y: Double(l.y), force: Double(p.force),
                            timeOffset: p.timeOffset, size: Double(max(p.size.width, p.size.height))))
            }
            let tool: InkTool = s.ink.inkType == .marker ? .highlighter : .pen
            if let stroke = InkStroke.fromLegacy(points: pts, tool: tool, color: InkColor(s.ink.color), width: 0) {
                strokes.append(stroke)
            }
        }
        return InkDrawing(strokes: strokes)
    }

    /// InkDrawing → PKDrawing for the classic PencilKit canvas.
    static func pkDrawing(from ink: InkDrawing) -> PKDrawing {
        var out: [PKStroke] = []
        out.reserveCapacity(ink.strokes.count)
        for s in ink.strokes where !s.points.isEmpty {
            let thinning = s.tool == .highlighter ? 0 : InkStrokeOptions.forTool(s.tool, width: s.width).thinning
            let points: [PKStrokePoint] = s.points.map { p in
                let d = max(0.3, s.width * (1 - thinning + 2 * thinning * p.pressure))
                return PKStrokePoint(location: CGPoint(x: p.x, y: p.y), timeOffset: p.time,
                                     size: CGSize(width: d, height: d), opacity: 1,
                                     force: CGFloat(p.pressure * maxForce), azimuth: 0, altitude: .pi / 2)
            }
            let path = PKStrokePath(controlPoints: points, creationDate: Date())
            let ink = PKInk(s.tool == .highlighter ? .marker : .pen, color: s.color.uiColor)
            out.append(PKStroke(ink: ink, path: path, transform: .identity, mask: nil))
        }
        return PKDrawing(strokes: out)
    }
}
