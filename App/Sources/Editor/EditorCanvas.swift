import SwiftUI
import UIKit
import PDFKit
import PencilKit

// MARK: - Ink storage

/// Cancellation flag for one pending ink load (set when the overlay goes away).
final class InkLoadToken: @unchecked Sendable {
    private let lock = NSLock()
    private var _cancelled = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return _cancelled }
    func cancel() { lock.lock(); _cancelled = true; lock.unlock() }
}

/// Reads/writes `PKDrawing` files off the main thread.
/// - Writes: serial queue; encoding (`dataRepresentation()`) happens there; atomic file writes.
/// - Reads: separate concurrent queue, cancellable per overlay. Drawings whose write is still
///   pending are served from memory so a read never sees a stale file.
/// - A file that fails to decode is renamed to `.bad` (never silently overwritten).
final class InkStore: @unchecked Sendable {
    let folder: URL
    private let writeQueue = DispatchQueue(label: "flowpen.editor.ink.write", qos: .userInitiated)
    private let readQueue = DispatchQueue(label: "flowpen.editor.ink.read", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    /// id -> (generation, drawing or nil for delete) for writes not yet on disk.
    private var pending: [UUID: (Int, PKDrawing?)] = [:]
    private var generation = 0

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func url(for id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).drawing") }

    private func pendingDrawing(_ id: UUID) -> (Bool, PKDrawing?) {
        lock.lock(); defer { lock.unlock() }
        if let p = pending[id] { return (true, p.1) }
        return (false, nil)
    }

    func load(_ id: UUID, token: InkLoadToken, completion: @escaping @MainActor (PKDrawing?) -> Void) {
        let u = url(for: id)
        readQueue.async { [self] in
            guard !token.isCancelled else { return }
            let (hasPending, p) = pendingDrawing(id)
            let drawing = hasPending ? p : Self.read(u, token: token)
            guard !token.isCancelled else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard !token.isCancelled else { return }
                    completion(drawing)
                }
            }
        }
    }

    /// Synchronous read on the calling thread (pending writes win over the file).
    func loadSync(_ id: UUID) -> PKDrawing? {
        let (hasPending, p) = pendingDrawing(id)
        if hasPending { return p }
        return Self.read(url(for: id), token: nil)
    }

    /// Queues a write; nil or an empty drawing deletes the file. Encoding runs on the write queue.
    func write(_ drawing: PKDrawing?, for id: UUID) {
        let u = url(for: id)
        let value: PKDrawing? = (drawing?.strokes.isEmpty ?? true) ? nil : drawing
        lock.lock()
        generation += 1
        let gen = generation
        pending[id] = (gen, value)
        lock.unlock()
        writeQueue.async { [self] in
            if let value {
                let data = value.dataRepresentation()
                try? data.write(to: u, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: u)
            }
            lock.lock()
            if pending[id]?.0 == gen { pending[id] = nil }
            lock.unlock()
        }
    }

    /// Blocks until all queued writes are on disk.
    func flush() { writeQueue.sync {} }

    /// Calls `completion` (on main) once all currently queued writes are on disk.
    func whenFlushed(_ completion: @escaping @MainActor () -> Void) {
        writeQueue.async {
            DispatchQueue.main.async { MainActor.assumeIsolated { completion() } }
        }
    }

    private static func read(_ u: URL, token: InkLoadToken?) -> PKDrawing? {
        guard let data = try? Data(contentsOf: u) else { return nil }
        if token?.isCancelled == true { return nil }
        do {
            return try PKDrawing(data: data)
        } catch {
            // Keep the corrupt file for recovery instead of overwriting it later.
            let stamp = Int(Date().timeIntervalSince1970)
            let bad = u.deletingPathExtension().appendingPathExtension("\(stamp).bad")
            try? FileManager.default.moveItem(at: u, to: bad)
            return nil
        }
    }
}

// MARK: - Canvas

/// PKCanvasView that shares one undo manager across all pages so the toolbar's undo/redo work everywhere.
final class InkCanvasView: PKCanvasView {
    var pageID: UUID?
    weak var sharedUndoManager: UndoManager?
    /// True while the editor assigns a drawing loaded from disk (not a user edit).
    var isLoadingDrawing = false
    /// True while the editor sets the drawing itself (smoothing, eraser preview, undo snapshots).
    var isProgrammaticChange = false
    /// Stroke count after the last change, to detect "one new stroke was added".
    var lastStrokeCount = 0

    override var undoManager: UndoManager? { sharedUndoManager ?? super.undoManager }
}

/// Overlay PDFKit places on top of a page (page overlay coordinates: points, origin top-left,
/// size = displayed crop box). Hosts the ink canvas and the AI margin markers.
final class PageOverlayView: UIView {
    let pageID: UUID
    let canvas: InkCanvasView
    var isLoaded = false
    /// Token of the in-flight ink load (cancelled when the overlay is released).
    var loadToken: InkLoadToken?
    /// Whole-stroke eraser with preview (enabled only in that eraser mode).
    let strokeEraser = ImmediatePanGestureRecognizer()
    /// When true the overlay itself takes touches (stroke eraser) instead of passing them through.
    var capturesTouches = false
    var onMarkerTap: ((UUID) -> Void)?

    /// Ink render zoom `z` (zoom compensation): the canvas is laid out at page size × z with a
    /// 1/z transform and its own zoomScale = z, so PDFKit's ×z transform cancels out and PencilKit
    /// renders at native pixel density. Drawing coordinates stay in page points.
    var inkZoom: CGFloat = 1 {
        didSet { if abs(oldValue - inkZoom) > 0.001 { appliedInkLayout = .zero; setNeedsLayout() } }
    }
    private var appliedInkLayout: CGRect = .zero
    private var appliedZoom: CGFloat = 0

    /// Faded image of strokes being erased (whole-stroke eraser preview).
    let erasePreview = UIImageView()
    /// During a stroke-erase drag the canvas is hidden and this image shows the kept strokes
    /// (UIKit image updates render immediately; PencilKit may defer re-rendering mid-gesture).
    let eraseSnapshot = UIImageView()
    private var snapshotScale: CGFloat = 2

    /// 1 / zoom, so markers keep a constant on-screen size.
    var markerScale: CGFloat = 1 {
        didSet { if abs(oldValue - markerScale) > 0.001 { setNeedsLayout() } }
    }

    private var markers: [MarginMarkerButton] = []
    private var spaceEdges: [CAShapeLayer] = []
    private var spaceRects: [CGRect] = []
    private var spaceLabel: UILabel?
    private var spaceLabelRect: CGRect = .zero
    private var markerSignature = ""

    init(pageID: UUID, undoManager: UndoManager) {
        self.pageID = pageID
        canvas = InkCanvasView(frame: .zero)
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        canvas.pageID = pageID
        canvas.sharedUndoManager = undoManager
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.showsVerticalScrollIndicator = false
        canvas.showsHorizontalScrollIndicator = false
        canvas.contentInsetAdjustmentBehavior = .never
        // Ink keeps its authored colors in dark mode (PencilKit would otherwise invert black ink).
        canvas.overrideUserInterfaceStyle = .light
        canvas.accessibilityIdentifier = "inkCanvas"
        canvas.layer.shouldRasterize = false
        layer.shouldRasterize = false
        addSubview(canvas)
        erasePreview.isUserInteractionEnabled = false
        erasePreview.alpha = 0.3
        erasePreview.isHidden = true
        erasePreview.accessibilityIdentifier = "erasePreview"
        eraseSnapshot.isUserInteractionEnabled = false
        eraseSnapshot.isHidden = true
        addSubview(eraseSnapshot)
        addSubview(erasePreview)
        strokeEraser.isEnabled = false
        strokeEraser.cancelsTouchesInView = true
        addGestureRecognizer(strokeEraser)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutCanvasForZoom()
        // 1 pt page edge at constant on-screen width (Theme v2: pages are outlined).
        layer.borderColor = UIColor(Theme.Colors.pageEdge).resolvedColor(with: traitCollection).cgColor
        layer.borderWidth = Theme.Line.rule * markerScale
        layoutSolutionSpace()
        layoutMarkers()
    }

    private func layoutCanvasForZoom() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let z = max(inkZoom, 0.25)
        guard appliedInkLayout != bounds || abs(appliedZoom - z) > 0.001 else { return }
        appliedInkLayout = bounds
        appliedZoom = z
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        canvas.transform = .identity
        canvas.frame = CGRect(x: 0, y: 0, width: bounds.width * z, height: bounds.height * z)
        canvas.minimumZoomScale = z
        canvas.maximumZoomScale = z
        canvas.zoomScale = z
        canvas.contentInset = .zero
        canvas.contentOffset = .zero
        canvas.transform = CGAffineTransform(scaleX: 1 / z, y: 1 / z)
        canvas.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    /// Starts erase feedback: hides the live canvas behind an image of the current ink.
    func beginEraseSnapshot(_ drawing: PKDrawing) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let screen = window?.screen.scale ?? 2
        let cap = sqrt(8_000_000 / (bounds.width * bounds.height))
        snapshotScale = max(1, min(screen * min(max(inkZoom, 1), 2), cap))
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: bounds, scale: snapshotScale)
        }
        eraseSnapshot.image = image
        eraseSnapshot.frame = bounds
        eraseSnapshot.isHidden = false
        canvas.isHidden = true
    }

    /// Re-renders only `dirty` (page coordinates) of the snapshot with the strokes that remain.
    func updateEraseSnapshot(kept: PKDrawing, dirty: CGRect) {
        guard let base = eraseSnapshot.image else { return }
        let r = dirty.insetBy(dx: -2, dy: -2).intersection(bounds).integral
        guard !r.isNull, r.width > 0, r.height > 0 else { return }
        var patch: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            patch = kept.image(from: r, scale: snapshotScale)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = base.scale
        format.opaque = false
        eraseSnapshot.image = UIGraphicsImageRenderer(size: base.size, format: format).image { ctx in
            base.draw(at: .zero)
            ctx.cgContext.clear(r)
            patch?.draw(in: r)
        }
    }

    /// Ends erase feedback once the canvas holds the final drawing (next run loop, so PencilKit
    /// has rendered it before the image disappears).
    func endEraseSnapshot() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self else { return }
            self.canvas.isHidden = false
            self.eraseSnapshot.isHidden = true
            self.eraseSnapshot.image = nil
            self.showErasePreview(nil)
        }
    }

    /// Shows `drawing` (strokes being erased) faded at their page position; nil hides the preview.
    func showErasePreview(_ drawing: PKDrawing?) {
        guard let drawing, !drawing.strokes.isEmpty else {
            erasePreview.image = nil
            erasePreview.isHidden = true
            return
        }
        let rect = drawing.bounds.insetBy(dx: -2, dy: -2).intersection(bounds)
        guard !rect.isNull, rect.width > 0, rect.height > 0 else { return }
        let screen = window?.screen.scale ?? 2
        let scale = min(screen * max(inkZoom, 1), 6)
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: rect, scale: scale)
        }
        erasePreview.image = image
        erasePreview.frame = rect
        erasePreview.isHidden = false
        bringSubviewToFront(erasePreview)
    }

    /// Let touches that hit nothing interactive fall through to the PDF view (scrolling).
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        if capturesTouches, hit === self || hit === canvas || hit?.isDescendant(of: canvas) == true { return self }
        return hit === self ? nil : hit
    }

    // MARK: Markers

    func setThreads(_ threads: [AIThread]) {
        let signature = threads.map { "\($0.id)\($0.region.y)" }.joined(separator: "|")
        guard signature != markerSignature else { return }
        markerSignature = signature
        markers.forEach { $0.removeFromSuperview() }
        markers = threads.map { thread in
            let b = MarginMarkerButton(threadID: thread.id, anchorY: CGFloat(thread.region.y))
            b.addTarget(self, action: #selector(markerTapped(_:)), for: .touchUpInside)
            addSubview(b)
            return b
        }
        setNeedsLayout()
    }

    @objc private func markerTapped(_ sender: MarginMarkerButton) {
        onMarkerTap?(sender.threadID)
    }

    private func layoutMarkers() {
        let size = Theme.Size.marginMarker
        var lastBottom: CGFloat = -.greatestFiniteMagnitude
        for m in markers.sorted(by: { $0.anchorY < $1.anchorY }) {
            let s = markerScale
            m.bounds = CGRect(x: 0, y: 0, width: size, height: size)
            m.transform = CGAffineTransform(scaleX: s, y: s)
            let visual = size * s
            var y = max(m.anchorY, 0) + visual / 2
            y = max(y, lastBottom + visual / 2 + 4 * s)            // avoid overlapping markers
            y = min(y, bounds.height - visual / 2)
            lastBottom = y + visual / 2
            m.center = CGPoint(x: bounds.width - visual / 2 - 6 * s, y: y)
        }
    }

    // MARK: Solution space decor (overlay only; never drawn into the PDF / exports)

    /// Dashed top/bottom edges (#1B1915 @ 30%, [4, 4]) for each inserted space (overlay coordinates)
    /// and, for a freshly inserted one, a "SOLUTION SPACE" corner label that fades after 2 s.
    func setSolutionSpaces(_ rects: [CGRect], fresh: CGRect?) {
        spaceRects = rects
        while spaceEdges.count < rects.count * 2 {
            let l = CAShapeLayer()
            l.strokeColor = UIColor(red: 0x1B / 255, green: 0x19 / 255, blue: 0x15 / 255, alpha: 0.30).cgColor
            l.fillColor = nil
            layer.addSublayer(l)
            spaceEdges.append(l)
        }
        while spaceEdges.count > rects.count * 2 { spaceEdges.removeLast().removeFromSuperlayer() }
        if let fresh, spaceLabel == nil {
            let label = UILabel()
            let font = UIFont.monospacedSystemFont(ofSize: 11, weight: .medium)
            label.attributedText = NSAttributedString(
                string: String(localized: "SOLUTION SPACE", table: "Editor"),
                attributes: [.font: font, .kern: 0.8,
                             .foregroundColor: UIColor(red: 0x8C / 255, green: 0x85 / 255, blue: 0x7A / 255, alpha: 1)])
            label.sizeToFit()
            label.isUserInteractionEnabled = false
            label.accessibilityIdentifier = "solutionSpaceLabel"
            addSubview(label)
            spaceLabel = label
            spaceLabelRect = fresh
            UIView.animate(withDuration: 0.4, delay: 2, options: [.curveEaseOut, .allowUserInteraction]) {
                label.alpha = 0
            } completion: { [weak self, weak label] _ in
                label?.removeFromSuperview()
                if self?.spaceLabel === label { self?.spaceLabel = nil }
            }
        }
        setNeedsLayout()
    }

    private func layoutSolutionSpace() {
        let w = Theme.Line.rule * markerScale
        var i = 0
        for r in spaceRects {
            for y in [r.minY + w / 2, r.maxY - w / 2] where i < spaceEdges.count {
                let l = spaceEdges[i]
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: bounds.width, y: y))
                l.path = path.cgPath
                l.lineWidth = w
                l.lineDashPattern = [NSNumber(value: Double(4 * markerScale)), NSNumber(value: Double(4 * markerScale))]
                l.frame = bounds
                i += 1
            }
        }
        if let label = spaceLabel {
            label.transform = CGAffineTransform(scaleX: markerScale, y: markerScale)
            let size = label.bounds.size
            label.center = CGPoint(x: spaceLabelRect.minX + 10 * markerScale + size.width * markerScale / 2,
                                   y: spaceLabelRect.minY + 10 * markerScale + size.height * markerScale / 2)
        }
    }

    // MARK: Flash

    /// Briefly outlines a region (after AI reveal).
    func flash(region: CGRect) {
        let layer = CAShapeLayer()
        let r = region.insetBy(dx: -4, dy: -4)
        layer.path = UIBezierPath(roundedRect: r, cornerRadius: 8).cgPath
        layer.fillColor = EditorStyle.aiUIColor.withAlphaComponent(0.06).cgColor
        layer.strokeColor = EditorStyle.aiUIColor.cgColor
        layer.lineWidth = 2 * markerScale
        layer.opacity = 0
        self.layer.addSublayer(layer)
        let anim = CAKeyframeAnimation(keyPath: "opacity")
        anim.values = [0, 1, 0.25, 1, 0]
        anim.keyTimes = [0, 0.2, 0.5, 0.7, 1]
        anim.duration = 1.2
        CATransaction.begin()
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        layer.add(anim, forKey: "flash")
        CATransaction.commit()
    }
}

/// Small sparkle badge at a page's right edge for an AI thread.
final class MarginMarkerButton: UIControl {
    let threadID: UUID
    let anchorY: CGFloat

    init(threadID: UUID, anchorY: CGFloat) {
        self.threadID = threadID
        self.anchorY = anchorY
        let size = Theme.Size.marginMarker
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        backgroundColor = UIColor(Theme.Colors.surface)
        layer.cornerRadius = size / 2
        layer.borderWidth = 0.5
        layer.borderColor = UIColor(Theme.Colors.stroke).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.08
        layer.shadowRadius = 2
        layer.shadowOffset = CGSize(width: 0, height: 1)

        let icon = UIImageView(image: UIImage(named: "FlowNib")?.withRenderingMode(.alwaysTemplate))
        icon.tintColor = UIColor(red: 0x2F / 255, green: 0x3F / 255, blue: 0xD0 / 255, alpha: 0.75)
        icon.contentMode = .scaleAspectFit
        icon.frame = bounds.insetBy(dx: 5, dy: 5)
        icon.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        icon.isUserInteractionEnabled = false
        addSubview(icon)

        alpha = 0.7
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "aiMarker"
        accessibilityLabel = String(localized: "Open AI answer", table: "Editor")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed: alpha = 1
        default: alpha = 0.7
        }
    }

    /// Generous hit area (≥ 44pt on screen at fit zoom).
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -11, dy: -11).contains(point)
    }
}

// MARK: - Blank pages

/// Writing paper used for `.blank` pages (inserted solution space / blank pages): white with a faint dot grid.
final class BlankPaperPage: PDFPage {
    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        let r = bounds(for: box)
        context.saveGState()
        context.setFillColor(UIColor.white.cgColor)
        context.fill(r)
        context.setFillColor(UIColor(red: 0x1C / 255, green: 0x1E / 255, blue: 0x24 / 255, alpha: 0.10).cgColor)
        let pitch: CGFloat = 24
        let dot: CGFloat = 1.4
        var y = r.minY + pitch / 2
        while y < r.maxY {
            var x = r.minX + pitch / 2
            while x < r.maxX {
                context.fillEllipse(in: CGRect(x: x - dot / 2, y: y - dot / 2, width: dot, height: dot))
                x += pitch
            }
            y += pitch
        }
        context.restoreGState()
    }
}

// MARK: - Container + representable

/// Hosts the single PDFView and (while the AI lasso tool is active) the AI lasso capture view above it.
final class EditorCanvasContainer: UIView {
    let pdfView = PDFView(frame: .zero)
    var lassoView: UIView?
    var onLayout: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(pdfView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if pdfView.frame != bounds { pdfView.frame = bounds }
        if let lassoView, lassoView.frame != bounds { lassoView.frame = bounds }
        onLayout?()
    }
}

struct EditorCanvasRepresentable: UIViewRepresentable {
    let controller: EditorController

    func makeUIView(context: Context) -> EditorCanvasContainer { controller.container }
    func updateUIView(_ uiView: EditorCanvasContainer, context: Context) {}
}
