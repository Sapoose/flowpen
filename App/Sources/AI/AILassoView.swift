import UIKit

/// Captures an AI lasso stroke (Pencil or finger), draws it with a subtle two-colour shimmer,
/// auto-closes it on lift and settles into a solid AI-accent dashed outline.
/// The editor adds it above the PDF view while `tool == .aiLasso`.
final class AILassoView: UIView {

    /// Closed path in this view's coordinates. Not called for taps / near-zero-size strokes.
    var onComplete: ((CGPath) -> Void)?

    // Layers
    private let fillLayer = CAShapeLayer()
    private let strokeGradient = CAGradientLayer()
    private let strokeMask = CAShapeLayer()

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
        for l in [strokeGradient, fillLayer] as [CALayer] { l.frame = bounds }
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
        CATransaction.commit()
    }

    private func finish() {
        let path = smoothPath(closed: true)
        let box = path.boundingBoxOfPath
        // Taps and tiny scribbles select nothing.
        guard points.count >= 3, box.width >= 12 || box.height >= 12, max(box.width, box.height) >= 16 else {
            clear(animated: true)
            return
        }

        // Morph: close the path, settle into a solid accent dashed outline, fade in the fill.
        stopShimmer()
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
            CATransaction.commit()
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
