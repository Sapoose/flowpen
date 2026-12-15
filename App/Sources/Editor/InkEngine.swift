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

    func removeAll() {
        lock.lock(); paths.removeAll(); lock.unlock()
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
    ///   - faded: strokes drawn at 30 % (whole-stroke eraser preview).
    ///   - hidden: strokes not drawn (being dragged by the lasso).
    static func draw(_ drawing: InkDrawing, in ctx: CGContext, clip: CGRect? = nil,
                     cache: InkPathCache? = nil, faded: Set<UUID> = [], hidden: Set<UUID> = []) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        var currentBlend: CGBlendMode = .normal
        for stroke in drawing.strokes {
            if !hidden.isEmpty, hidden.contains(stroke.id) { continue }
            if let clip, !stroke.bounds.cgRect.intersects(clip) { continue }
            let blend: CGBlendMode = stroke.tool == .highlighter ? .multiply : .normal
            if blend != currentBlend { ctx.setBlendMode(blend); currentBlend = blend }
            let c = stroke.color
            let alpha = c.alpha * (faded.contains(stroke.id) ? 0.3 : 1)
            ctx.setFillColor(red: c.red, green: c.green, blue: c.blue, alpha: alpha)
            ctx.addPath(path(for: stroke, cache: cache))
            ctx.fillPath(using: .winding)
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
final class InkTiledLayer: CATiledLayer {
    struct State {
        var drawing = InkDrawing()
        var faded: Set<UUID> = []
        var hidden: Set<UUID> = []
    }

    override class func fadeDuration() -> CFTimeInterval { 0 }

    private let lock = NSLock()
    private var _state = State()
    let cache = InkPathCache()

    var state: State {
        get { lock.lock(); defer { lock.unlock() }; return _state }
        set { lock.lock(); _state = newValue; lock.unlock() }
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
        let s = state
        guard !s.drawing.isEmpty else { return }
        let clip = ctx.boundingBoxOfClipPath
        InkRenderer.draw(s.drawing, in: ctx, clip: clip, cache: cache, faded: s.faded, hidden: s.hidden)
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
        case lasso
    }

    let pageID: UUID
    private(set) var drawing = InkDrawing()
    var mode: Mode = .none {
        didSet {
            guard mode != oldValue else { return }
            if case .lasso = oldValue { clearSelection() }
            if oldValue == .eraseStroke { commitHeldErase() }
            input.isEnabled = mode != .none
            isUserInteractionEnabled = mode != .none
            if mode == .none { setScrollingEnabled(true); clearLive() }
        }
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

    private var tiles: InkTiledLayer?
    private let live = CAShapeLayer()
    private let predicted = CAShapeLayer()
    private let lassoLayer = CAShapeLayer()
    private let selectionLayer = CAShapeLayer()
    private var dragLayer: CALayer?
    private let input = InkInputGestureRecognizer()

    // Live stroke state
    private var filter = InkSmoothingFilter(parameters: .pen)
    private let builder = InkLiveStrokeBuilder(options: .pen())
    private var t0: TimeInterval = 0
    private var liveColor = InkColor.black
    private var liveTool = InkTool.pen
    private var liveWidth = 2.5

    // Eraser / lasso state
    private var gestureOriginal: InkDrawing?
    private var lastPoint: InkVec?
    private var faded: Set<UUID> = []
    private var heldErase = false
    private var lassoPoints: [InkVec] = []
    private var selection: Set<UUID> = []
    private var selectionRect: CGRect = .null
    private var dragStart: InkVec?
    private var dragDelta = InkVec.zero

    init(pageID: UUID) {
        self.pageID = pageID
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        accessibilityIdentifier = "inkView"
        for l in [live, predicted] {
            l.fillRule = .nonZero
            l.strokeColor = nil
            l.actions = ["path": NSNull(), "contents": NSNull(), "position": NSNull(), "bounds": NSNull()]
        }
        lassoLayer.fillColor = UIColor.clear.cgColor
        lassoLayer.strokeColor = UIColor(white: 0.25, alpha: 0.8).cgColor
        lassoLayer.lineDashPattern = [5, 4]
        lassoLayer.actions = ["path": NSNull()]
        selectionLayer.fillColor = UIColor(Theme.Colors.accent).withAlphaComponent(0.05).cgColor
        selectionLayer.strokeColor = UIColor(Theme.Colors.accent).withAlphaComponent(0.6).cgColor
        selectionLayer.lineDashPattern = [6, 4]
        selectionLayer.actions = ["path": NSNull()]
        resumeTiles()
        layer.addSublayer(live)
        layer.addSublayer(predicted)
        layer.addSublayer(lassoLayer)
        layer.addSublayer(selectionLayer)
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
        for l in [live, predicted, lassoLayer, selectionLayer] where l.frame != bounds { l.frame = bounds }
        CATransaction.commit()
    }

    // MARK: Drawing state

    /// Replaces the drawing (load, undo/redo, page edits). Clears any selection.
    func setDrawing(_ d: InkDrawing, invalidate rect: CGRect? = nil) {
        drawing = d
        clearSelection()
        faded = []
        syncTiles(invalidate: rect)
    }

    private func syncTiles(invalidate rect: CGRect?) {
        onDrawingChanged?()
        guard let tiles else { return }
        tiles.state = InkTiledLayer.State(drawing: drawing, faded: faded, hidden: selectionHidden)
        tiles.invalidate(rect)
    }

    private var selectionHidden: Set<UUID> { dragLayer != nil ? selection : [] }

    /// Drops the tile cache (offscreen / memory warning). `resumeTiles()` recreates it.
    func suspendTiles() {
        commitHeldErase()
        tiles?.removeFromSuperlayer()
        tiles = nil
    }

    func resumeTiles() {
        guard tiles == nil else { return }
        let t = InkTiledLayer()
        t.contentsScale = UIScreen.main.scale
        t.frame = bounds
        layer.insertSublayer(t, at: 0)
        tiles = t
        syncTiles(invalidate: nil)
    }

    // MARK: Touch handling

    private func pagePoint(_ t: UITouch) -> InkPoint {
        let p = t.preciseLocation(in: self)
        var pressure = 0.5
        if t.type == .pencil, t.maximumPossibleForce > 0 {
            pressure = max(0.05, min(1, Double(t.force / t.maximumPossibleForce)))
        }
        return InkPoint(x: Double(p.x), y: Double(p.y), pressure: pressure, time: t.timestamp - t0)
    }

    private func samples(_ touch: UITouch, _ event: UIEvent?) -> [UITouch] {
        event?.coalescedTouches(for: touch) ?? [touch]
    }

    private func handle(_ phase: InkInputGestureRecognizer.Phase, _ touch: UITouch, _ event: UIEvent?) {
        if mode == .none { setScrollingEnabled(true); return }
        switch phase {
        case .began:
            t0 = touch.timestamp
            setScrollingEnabled(false)
        case .ended, .cancelled:
            setScrollingEnabled(true)
        case .moved:
            break
        }
        switch mode {
        case .none: return
        case .ink(let tool, let color, let width): handleInk(phase, touch, event, tool: tool, color: color, width: width)
        case .erasePartial: handlePartialErase(phase, touch, event)
        case .eraseStroke: handleStrokeErase(phase, touch, event)
        case .lasso: handleLasso(phase, touch, event)
        }
    }

    private func setScrollingEnabled(_ on: Bool) {
        guard let sv = scrollView else { return }
        sv.panGestureRecognizer.isEnabled = on
        sv.pinchGestureRecognizer?.isEnabled = on
    }

    private func prepareLiveLayers(color: InkColor) {
        let scale = UIScreen.main.scale * max(displayScale, 1)
        let cg = color.uiColor.cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [live, predicted] {
            l.contentsScale = min(scale, 12)
            l.fillColor = cg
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
            filter = InkSmoothingFilter(parameters: tool == .pen ? .pen : .highlighter)
            builder.reset(options: tool == .pen ? .pen(width: width) : .highlighter(width: width))
            prepareLiveLayers(color: color)
            builder.add(filter.filter(pagePoint(touch)))
            updateLive(touch: touch, event: event)
        case .moved:
            for t in samples(touch, event) { builder.add(filter.filter(pagePoint(t))) }
            updateLive(touch: touch, event: event)
        case .ended:
            for t in samples(touch, event) { builder.add(filter.filter(pagePoint(t))) }
            builder.add(contentsOf: filter.finish())
            commitLiveStroke()
        case .cancelled:
            clearLive()
        }
    }

    private func updateLive(touch: UITouch, event: UIEvent?) {
        let path = InkRenderer.outlinePath(builder.outline())
        var predictedPath: CGPath?
        if let last = builder.inputs.last, let predictedTouches = event?.predictedTouches(for: touch), !predictedTouches.isEmpty {
            var pts = [last]
            for t in predictedTouches.prefix(4) { pts.append(pagePoint(t)) }
            var o = builder.options
            o.last = true
            predictedPath = InkRenderer.outlinePath(PerfectFreehand.stroke(pts, options: o))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        live.path = path
        predicted.path = predictedPath
        CATransaction.commit()
    }

    private func clearLive() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        live.path = nil
        predicted.path = nil
        CATransaction.commit()
        builder.reset()
    }

    private func commitLiveStroke() {
        let inputs = builder.inputs
        guard !inputs.isEmpty else { clearLive(); return }
        let stroke = InkStroke(tool: liveTool, color: liveColor, width: liveWidth, points: inputs).simplified()
        let old = drawing
        drawing.strokes.append(stroke)
        // The committed stroke stays visible in a pending layer until its tiles are re-drawn
        // (tiles render asynchronously), so there is no flicker at pen-up.
        let pending = CAShapeLayer()
        pending.frame = bounds
        pending.contentsScale = live.contentsScale
        pending.fillColor = liveColor.uiColor.cgColor
        pending.path = InkRenderer.outlinePath(stroke.outline())
        pending.actions = ["path": NSNull(), "opacity": NSNull()]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.insertSublayer(pending, above: tiles)
        live.path = nil
        predicted.path = nil
        CATransaction.commit()
        builder.reset()
        syncTiles(invalidate: stroke.bounds.cgRect)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { pending.removeFromSuperlayer() }
        onCommit?(old, drawing)
        onGestureEnd?()
    }

    // MARK: Erasers

    private var eraserRadius: Double { Double(7 / max(displayScale, 0.1)) }

    private func eraserPath(_ touch: UITouch, _ event: UIEvent?) -> [InkVec] {
        var path: [InkVec] = []
        if let lastPoint { path.append(lastPoint) }
        for t in samples(touch, event) { path.append(pagePoint(t).vec) }
        lastPoint = path.last
        return path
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
            eraseAlong(eraserPath(touch, event))
            finishEdit()
        case .cancelled:
            if let o = gestureOriginal { setDrawing(o) }
            gestureOriginal = nil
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

    /// Whole-stroke eraser: touched strokes turn 30 % instantly and are removed on lift.
    private func handleStrokeErase(_ phase: InkInputGestureRecognizer.Phase, _ touch: UITouch, _ event: UIEvent?) {
        switch phase {
        case .began:
            commitHeldErase()
            lastPoint = nil
            faded = []
            fadeAlong(eraserPath(touch, event))
        case .moved:
            fadeAlong(eraserPath(touch, event))
        case .ended:
            fadeAlong(eraserPath(touch, event))
            if holdsErasePreview, !faded.isEmpty {
                heldErase = true
            } else {
                removeFaded()
            }
            onGestureEnd?()
        case .cancelled:
            let dirty = fadedBounds
            faded = []
            syncTiles(invalidate: dirty)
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
            if faded.insert(s.id).inserted { dirty = dirty.union(s.bounds.cgRect) }
        }
        if !dirty.isNull { syncTiles(invalidate: dirty) }
    }

    private func removeFaded() {
        heldErase = false
        guard !faded.isEmpty else { return }
        let old = drawing
        let dirty = fadedBounds
        let gone = faded
        drawing = InkDrawing(strokes: drawing.strokes.filter { !gone.contains($0.id) })
        faded = []
        syncTiles(invalidate: dirty)
        onCommit?(old, drawing)
    }

    /// Commits a preview kept by the UI-test hook.
    func commitHeldErase() {
        if heldErase { removeFaded() }
    }

    private func finishEdit() {
        if let o = gestureOriginal, o != drawing { onCommit?(o, drawing) }
        gestureOriginal = nil
        lastPoint = nil
        onGestureEnd?()
    }

    // MARK: Lasso

    private func handleLasso(_ phase: InkInputGestureRecognizer.Phase, _ touch: UITouch, _ event: UIEvent?) {
        let p = pagePoint(touch).vec
        switch phase {
        case .began:
            if !selection.isEmpty, selectionRect.insetBy(dx: -12, dy: -12).contains(CGPoint(x: p.x, y: p.y)) {
                beginDrag(at: p)
            } else {
                clearSelection()
                lassoPoints = [p]
            }
        case .moved:
            if dragStart != nil {
                updateDrag(to: p)
            } else {
                for t in samples(touch, event) { lassoPoints.append(pagePoint(t).vec) }
                updateLassoLayer()
            }
        case .ended:
            if dragStart != nil { endDrag(at: p) } else { finishLasso() }
        case .cancelled:
            if dragStart != nil { endDrag(at: dragStart ?? p) }
            lassoPoints = []
            lassoLayer.path = nil
        }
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
        let picked = drawing.strokes(inLasso: polygon)
        lassoPoints = []
        lassoLayer.path = nil
        guard !picked.isEmpty else { return }
        selection = Set(picked.map { drawing.strokes[$0].id })
        updateSelectionRect()
    }

    private func updateSelectionRect() {
        var r = CGRect.null
        for s in drawing.strokes where selection.contains(s.id) { r = r.union(s.bounds.cgRect) }
        selectionRect = r
        guard !r.isNull else { selectionLayer.path = nil; return }
        let scale = max(displayScale, 0.1)
        selectionLayer.lineWidth = 1.5 / scale
        selectionLayer.lineDashPattern = [NSNumber(value: Double(6 / scale)), NSNumber(value: Double(4 / scale))]
        selectionLayer.path = UIBezierPath(roundedRect: r.insetBy(dx: -6 / scale, dy: -6 / scale),
                                           cornerRadius: 6 / scale).cgPath
    }

    func clearSelection() {
        selection = []
        selectionRect = .null
        selectionLayer.path = nil
        lassoLayer.path = nil
        lassoPoints = []
    }

    private func beginDrag(at p: InkVec) {
        dragStart = p
        dragDelta = .zero
        let container = CALayer()
        container.frame = bounds
        container.actions = ["transform": NSNull(), "position": NSNull()]
        let scale = UIScreen.main.scale * max(displayScale, 1)
        for s in drawing.strokes where selection.contains(s.id) {
            let l = CAShapeLayer()
            l.frame = bounds
            l.contentsScale = min(scale, 12)
            l.path = tiles?.cache.path(for: s) ?? InkRenderer.path(for: s, cache: nil)
            l.fillColor = s.color.uiColor.cgColor
            container.addSublayer(l)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.insertSublayer(container, above: tiles)
        dragLayer = container
        CATransaction.commit()
        syncTiles(invalidate: selectionRect)          // hide originals in the tiles
    }

    private func updateDrag(to p: InkVec) {
        guard let start = dragStart, let drag = dragLayer else { return }
        dragDelta = p - start
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drag.setAffineTransform(CGAffineTransform(translationX: dragDelta.x, y: dragDelta.y))
        selectionLayer.setAffineTransform(CGAffineTransform(translationX: dragDelta.x, y: dragDelta.y))
        CATransaction.commit()
    }

    private func endDrag(at p: InkVec) {
        guard let start = dragStart else { return }
        let delta = p - start
        dragStart = nil
        let oldRect = selectionRect
        let old = drawing
        if delta.length > 0.01 {
            drawing = drawing.translating(strokeIDs: selection, by: delta)
        }
        let drag = dragLayer
        dragLayer = nil                             // tiles draw the moved strokes again
        selectionLayer.setAffineTransform(.identity)
        updateSelectionRect()
        syncTiles(invalidate: oldRect.union(selectionRect))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { drag?.removeFromSuperlayer() }
        if old != drawing { onCommit?(old, drawing) }
    }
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
            let thinning = s.tool == .pen ? InkStrokeOptions.pen().thinning : 0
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
