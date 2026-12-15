import UIKit

/// Captures an AI lasso stroke (Pencil or finger), draws it with a subtle two-colour shimmer,
/// auto-closes it on lift and settles into a solid AI-accent dashed outline.
///
/// Two gestures select a region:
/// - **Circle** (a loop that comes back near its start and encloses area) → the drawn loop.
/// - **Scribble / scan** (back-and-forth strokes, an open or near-straight drag) → the stroke's
///   bounding box padded by a few points, sent as a rectangle path. While scribbling, the stroke
///   widens into a translucent highlighter band so the student sees they're covering an area.
/// The editor adds it above the PDF view while `tool == .aiLasso`.
final class AILassoView: UIView {

    /// Closed path in this view's coordinates (the loop, or a rectangle for a scribble).
    /// Not called for taps / near-zero-size strokes.
    var onComplete: ((CGPath) -> Void)?

    // Layers
    private let fillLayer = CAShapeLayer()
    private let strokeGradient = CAGradientLayer()
    private let strokeMask = CAShapeLayer()
    /// Wide translucent highlighter band, shown once the gesture reads as a scribble.
    private let bandLayer = CAShapeLayer()

    /// Scribble detection while drawing: direction reversals of the (resampled) stroke.
    private var reversals = 0
    private var lastDirAnchor: CGPoint?
    private var lastDir: CGVector?
    private var scribbleLive = false

    private static let bandWidth: CGFloat = 14
    private static let bandAlpha: CGFloat = 0.18
    private static let scribblePad: CGFloat = 7

    // Stroke state
    private var points: [CGPoint] = []
    private var activeTouch: UITouch?
    private var fadeWork: DispatchWorkItem?

    /// Solid AI accent (finished outline) and the subtle 2-colour shimmer used only while drawing.
    private var accent: UIColor { UIColor(AIStyle.line).resolvedColor(with: traitCollection) }
    private var shimmerCG: [CGColor] {
        Theme.aiShimmerColors.map { UIColor($0).resolvedColor(with: traitCollection).cgColor }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = false
        accessibilityIdentifier = "aiLassoView"

        fillLayer.fillColor = accent.withAlphaComponent(0.06).cgColor
        fillLayer.strokeColor = nil
        fillLayer.opacity = 0
        layer.addSublayer(fillLayer)

        bandLayer.fillColor = nil
        bandLayer.strokeColor = accent.withAlphaComponent(Self.bandAlpha).cgColor
        bandLayer.lineWidth = Self.bandWidth
        bandLayer.lineCap = .round
        bandLayer.lineJoin = .round
        bandLayer.opacity = 0
        layer.addSublayer(bandLayer)

        strokeMask.fillColor = nil
        strokeMask.strokeColor = UIColor.black.cgColor
        strokeMask.lineWidth = 3
        strokeMask.lineCap = .round
        strokeMask.lineJoin = .round
        configure(strokeGradient)
        strokeGradient.mask = strokeMask
        layer.addSublayer(strokeGradient)
    }

    private func configure(_ g: CAGradientLayer) {
        g.colors = shimmerCG
        g.locations = nil
        g.startPoint = CGPoint(x: 0, y: 0)
        g.endPoint = CGPoint(x: 1, y: 1)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [strokeGradient, fillLayer, bandLayer] as [CALayer] { l.frame = bounds }
        strokeMask.frame = bounds
        CATransaction.commit()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { clear(animated: false) }
    }

    // MARK: Shimmer

    private func startShimmer() {
        strokeGradient.colors = shimmerCG
        guard !UIAccessibility.isReduceMotionEnabled, strokeGradient.animation(forKey: "flow") == nil else { return }
        // Very subtle: the two-colour gradient slowly slides along the bounding box while drawing.
        let start = CABasicAnimation(keyPath: "startPoint")
        start.fromValue = NSValue(cgPoint: CGPoint(x: 0, y: 0))
        start.toValue = NSValue(cgPoint: CGPoint(x: 1, y: 0))
        let end = CABasicAnimation(keyPath: "endPoint")
        end.fromValue = NSValue(cgPoint: CGPoint(x: 1, y: 1))
        end.toValue = NSValue(cgPoint: CGPoint(x: 0, y: 1))
        let group = CAAnimationGroup()
        group.animations = [start, end]
        group.duration = 2.4
        group.autoreverses = true
        group.repeatCount = .infinity
        strokeGradient.add(group, forKey: "flow")
    }

    private func stopShimmer() {
        strokeGradient.removeAnimation(forKey: "flow")
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard activeTouch == nil, let t = touches.first else { return }
        fadeWork?.cancel()
        clear(animated: false)
        activeTouch = t
        points = [t.location(in: self)]
        resetScribbleTracking(at: points[0])
        layer.removeAllAnimations()
        alpha = 1
        startShimmer()
        updatePath(closed: false)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = activeTouch, touches.contains(t) else { return }
        let samples = event?.coalescedTouches(for: t) ?? [t]
        for s in samples {
            let p = s.location(in: self)
            if let last = points.last, hypot(p.x - last.x, p.y - last.y) < 1.5 { continue }
            points.append(p)
            trackDirection(p)
        }
        updatePath(closed: false)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = activeTouch, touches.contains(t) else { return }
        activeTouch = nil
        points.append(t.location(in: self))
        finish()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = activeTouch, touches.contains(t) else { return }
        activeTouch = nil
        clear(animated: true)
    }

    // MARK: Path

    private func smoothPath(closed: Bool) -> CGPath {
        let path = UIBezierPath()
        guard let first = points.first else { return path.cgPath }
        path.move(to: first)
        if points.count < 3 {
            for p in points.dropFirst() { path.addLine(to: p) }
        } else {
            for i in 1..<points.count {
                let mid = CGPoint(x: (points[i - 1].x + points[i].x) / 2, y: (points[i - 1].y + points[i].y) / 2)
                path.addQuadCurve(to: mid, controlPoint: points[i - 1])
            }
            path.addLine(to: points[points.count - 1])
        }
        if closed { path.close() }
        return path.cgPath
    }

    private func updatePath(closed: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let p = smoothPath(closed: closed)
        strokeMask.path = p
        if scribbleLive {
            bandLayer.path = p
            bandLayer.strokeColor = accent.withAlphaComponent(Self.bandAlpha).cgColor
        }
        CATransaction.commit()
    }

    // MARK: Gesture classification

    private func resetScribbleTracking(at p: CGPoint) {
        reversals = 0
        lastDirAnchor = p
        lastDir = nil
        scribbleLive = false
    }

    /// Resamples the stroke every ~10 pt and counts sharp direction reversals (> ~110°).
    /// Two or more reversals → the student is scanning back and forth: show the band.
    private func trackDirection(_ p: CGPoint) {
        guard let anchor = lastDirAnchor else { lastDirAnchor = p; return }
        let dx = p.x - anchor.x, dy = p.y - anchor.y
        let len = hypot(dx, dy)
        guard len >= 10 else { return }
        let dir = CGVector(dx: dx / len, dy: dy / len)
        if let prev = lastDir, prev.dx * dir.dx + prev.dy * dir.dy < -0.35 { reversals += 1 }
        lastDir = dir
        lastDirAnchor = p
        if !scribbleLive && reversals >= 2 {
            scribbleLive = true
            // Fade the highlighter band in once; the thin shimmer line stays on top.
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.15
            bandLayer.add(fade, forKey: "fadeIn")
            bandLayer.opacity = 1
        }
    }

    /// Loop when the stroke returns near its start, mostly encloses area and isn't a dense
    /// back-and-forth. Everything else (zig-zag, open or near-straight drags) is a scribble.
    private func isLoop(box: CGRect) -> Bool {
        guard points.count >= 8, let first = points.first, let last = points.last else { return false }
        let diag = hypot(box.width, box.height)
        guard diag > 0 else { return false }
        let gap = hypot(last.x - first.x, last.y - first.y)
        var length: CGFloat = 0
        var area2: CGFloat = 0
        for i in 0..<points.count {
            let a = points[i], b = points[(i + 1) % points.count]
            if i < points.count - 1 { length += hypot(b.x - a.x, b.y - a.y) }
            area2 += a.x * b.y - b.x * a.y
        }
        let perimeter = 2 * (box.width + box.height)
        let enclosed = abs(area2) / 2 / max(1, box.width * box.height)
        return gap < 0.35 * diag && enclosed > 0.3 && length <= 2.5 * perimeter && reversals < 4
    }

    private func finish() {
        let loopPath = smoothPath(closed: true)
        let box = loopPath.boundingBoxOfPath
        // Taps and tiny scribbles select nothing.
        guard points.count >= 3, box.width >= 12 || box.height >= 12, max(box.width, box.height) >= 16 else {
            clear(animated: true)
            return
        }
        let loop = isLoop(box: box)
        let path: CGPath = loop ? loopPath
            : UIBezierPath(rect: box.insetBy(dx: -Self.scribblePad, dy: -Self.scribblePad)
                .intersection(bounds.isEmpty ? .infinite : bounds)).cgPath

        // Morph: close the path, settle into a solid accent dashed outline, fade in the fill.
        stopShimmer()
        if !loop {
            // Different point structure: swap to the rectangle directly (a path morph would
            // tangle); the band fade + dashed outline below carry the transition.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            strokeMask.path = path
            fillLayer.path = path
            CATransaction.commit()
        }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.28)
        CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        strokeMask.path = path
        fillLayer.path = path
        fillLayer.fillColor = accent.withAlphaComponent(0.06).cgColor
        strokeGradient.colors = [accent.cgColor, accent.cgColor]
        strokeMask.lineWidth = Theme.Line.aiOutline
        strokeMask.lineDashPattern = Theme.Line.aiDash.map { NSNumber(value: Double($0)) }
        fillLayer.opacity = 1
        bandLayer.opacity = 0   // the highlighter band dissolves into the rectangle selection
        CATransaction.commit()

        if !UIAccessibility.isReduceMotionEnabled {
            let dash = CABasicAnimation(keyPath: "lineDashPhase")
            dash.fromValue = 0
            dash.toValue = -40
            dash.duration = 8
            dash.repeatCount = .infinity
            strokeMask.add(dash, forKey: "dash")
        }

        let haptic = UIImpactFeedbackGenerator(style: .soft)
        haptic.impactOccurred(intensity: 0.7)

        onComplete?(path)

        // The overlay takes over the persistent outline; fade ours out gently.
        let work = DispatchWorkItem { [weak self] in self?.clear(animated: true) }
        fadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }

    /// Removes the stroke/outline.
    func clear(animated: Bool) {
        let reset = { [weak self] in
            guard let self else { return }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.strokeMask.path = nil
            self.fillLayer.path = nil
            self.fillLayer.opacity = 0
            self.strokeMask.lineWidth = 3
            self.strokeMask.lineDashPattern = nil
            self.strokeMask.removeAnimation(forKey: "dash")
            self.bandLayer.path = nil
            self.bandLayer.opacity = 0
            self.bandLayer.removeAllAnimations()
            CATransaction.commit()
            self.scribbleLive = false
            self.reversals = 0
            self.stopShimmer()
            self.points = []
        }
        guard animated, strokeMask.path != nil else { reset(); return }
        UIView.animate(withDuration: 0.25, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            self.alpha = 0
        } completion: { [weak self] _ in
            guard let self, self.activeTouch == nil else { return }
            reset()
            self.alpha = 1
        }
    }
}
