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
/// Coverage tracking: callers can wait until the tiles covering a rect have been drawn with the
/// current generation (used to remove the pen-up / lasso overlay layers without flicker).
final class InkTiledLayer: CATiledLayer {
    struct State {
        var drawing = InkDrawing()
        var faded: Set<UUID> = []
        var hidden: Set<UUID> = []
        var generation = 0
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
            InkRenderer.draw(s.drawing, in: ctx, clip: clip, cache: cache, faded: s.faded, hidden: s.hidden)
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
        case lasso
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
            if oldValue == .eraseStroke { commitHeldErase() }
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

    private var tiles: InkTiledLayer?
    private var generation = 0
    private let live = CAShapeLayer()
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

    // Live stroke state
    private var filter = InkSmoothingFilter(parameters: .pen)
    private let builder = InkLiveStrokeBuilder(options: .pen())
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
    private var dragCurrent: InkVec?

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
        selectionLayer.fillColor = UIColor(Theme.Colors.accent).withAlphaComponent(0.04).cgColor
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
        layer.addSublayer(live)
        layer.addSublayer(predicted)
        layer.addSublayer(lassoLayer)
        layer.addSublayer(selectionLayer)
        layer.addSublayer(trailEdge)
        layer.addSublayer(trailFill)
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
        for l in [live, predicted, lassoLayer, selectionLayer, trailEdge, trailFill] where l.frame != bounds { l.frame = bounds }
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
        tiles.state = InkTiledLayer.State(drawing: drawing, faded: faded, hidden: selectionHidden, generation: generation)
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
        guard let old = tiles, superview != nil else { return }
        let fresh = makeTiledLayer()
        fresh.state = InkTiledLayer.State(drawing: drawing, faded: faded, hidden: selectionHidden, generation: generation)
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
        case .eraseStroke: handleStrokeErase(phase, touch, event)
        case .lasso: handleLasso(phase, touch, event)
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
        case .eraseStroke: endTrail(); if commit { removeFaded(); onGestureEnd?() } else { unfade() }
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
            if let event { for t in samples(touch, event) { builder.add(filter.filter(pagePoint(t))) } }
            commitLiveStroke()
        case .cancelled:
            commitLiveStroke()                       // keep what was drawn so far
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
        builder.add(contentsOf: filter.finish())
        let inputs = builder.inputs
        guard !inputs.isEmpty else { clearLive(); return }
        // Committed from exactly the live points (storage simplification happens at save time),
        // so the shape does not shift at pen-up.
        let stroke = InkStroke(tool: liveTool, color: liveColor, width: liveWidth, points: inputs)
        let old = drawing
        drawing.strokes.append(stroke)
        let pending = CAShapeLayer()
        pending.frame = bounds
        pending.contentsScale = live.contentsScale
        pending.fillColor = liveColor.uiColor.cgColor
        pending.path = pathCache.path(for: stroke)
        pending.actions = ["path": NSNull(), "opacity": NSNull()]
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        live.path = nil
        predicted.path = nil
        CATransaction.commit()
        builder.reset()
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
        drawing = InkDrawing(strokes: drawing.strokes.filter { !gone.contains($0.id) })
        faded = []
        syncTiles(invalidate: dirty)
        refreshAllLevels()
        onCommit?(old, drawing)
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

    private func handleLasso(_ phase: InkInputGestureRecognizer.Phase, _ touch: UITouch, _ event: UIEvent?) {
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
        let picked = drawing.strokes(inLasso: polygon)
        lassoPoints = []
        lassoLayer.path = nil
        guard !picked.isEmpty else { return }
        selection = Set(picked.map { drawing.strokes[$0].id })
        selectionOutline = polygon
        updateSelectionRect()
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
        selection = []
        selectionRect = .null
        selectionOutline = []
        selectionLayer.removeAnimation(forKey: "ants")
        selectionLayer.path = nil
        lassoLayer.path = nil
        lassoPoints = []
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
            l.fillColor = s.color.uiColor.cgColor
            container.addSublayer(l)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let tiles { layer.insertSublayer(container, above: tiles) } else { layer.insertSublayer(container, at: 0) }
        dragLayer = container
        CATransaction.commit()
        syncTiles(invalidate: selectionRect)          // hide originals in the tiles
    }

    private func updateDrag(to p: InkVec) {
        guard let start = dragStart, let drag = dragLayer else { return }
        dragCurrent = p
        let d = p - start
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drag.setAffineTransform(CGAffineTransform(translationX: d.x, y: d.y))
        selectionLayer.setAffineTransform(CGAffineTransform(translationX: d.x, y: d.y))
        CATransaction.commit()
    }

    private func endDrag(at p: InkVec) {
        guard let start = dragStart else { return }
        let delta = p - start
        dragStart = nil
        dragCurrent = nil
        let oldRect = selectionRect
        let old = drawing
        if delta.length > 0.01 {
            drawing = drawing.translating(strokeIDs: selection, by: delta)
            selectionOutline = selectionOutline.map { $0 + delta }
        }
        let drag = dragLayer
        dragLayer = nil                             // tiles draw the moved strokes again
        selectionLayer.setAffineTransform(.identity)
        updateSelectionRect()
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
