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

/// Per-page ink files: `<pageID>.ink` (InkDrawing binary v1, canonical format).
/// - Writes: serial queue; encoding happens there; atomic file writes.
/// - Reads: separate concurrent queue, cancellable per overlay. Drawings whose write is still
///   pending are served from memory so a read never sees a stale file.
/// - Migration: a page with a legacy `<pageID>.drawing` (PencilKit) and no `.ink` is converted
///   on first read, `.ink` is written and the legacy file is kept as `.drawing.bak` (never deleted).
/// - A file that fails to decode is renamed to `.bad` (never silently overwritten).
final class InkStore: @unchecked Sendable {
    let folder: URL
    private let writeQueue = DispatchQueue(label: "flowpen.editor.ink.write", qos: .userInitiated)
    private let readQueue = DispatchQueue(label: "flowpen.editor.ink.read", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    /// id -> (generation, drawing or nil for delete) for writes not yet on disk.
    private var pending: [UUID: (Int, InkDrawing?)] = [:]
    private var generation = 0

    init(folder: URL) {
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    func url(for id: UUID) -> URL { Self.inkURL(folder: folder, id: id) }

    static func inkURL(folder: URL, id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).ink") }
    static func legacyURL(folder: URL, id: UUID) -> URL { folder.appendingPathComponent("\(id.uuidString).drawing") }

    private func pendingDrawing(_ id: UUID) -> (Bool, InkDrawing?) {
        lock.lock(); defer { lock.unlock() }
        if let p = pending[id] { return (true, p.1) }
        return (false, nil)
    }

    func load(_ id: UUID, token: InkLoadToken, completion: @escaping @MainActor (InkDrawing?) -> Void) {
        readQueue.async { [self] in
            guard !token.isCancelled else { return }
            let (hasPending, p) = pendingDrawing(id)
            let drawing = hasPending ? p : readMigrating(id, token: token)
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
    func loadSync(_ id: UUID) -> InkDrawing? {
        let (hasPending, p) = pendingDrawing(id)
        if hasPending { return p }
        return readMigrating(id, token: nil)
    }

    /// Queues a write. An empty (or nil) drawing is written as an empty file — never deleted —
    /// so a bug can't silently remove a page's ink. Simplification for storage (invisible, 0.05 pt)
    /// and encoding run on the write queue.
    func write(_ drawing: InkDrawing?, for id: UUID) {
        let u = url(for: id)
        let value = drawing ?? InkDrawing()
        lock.lock()
        generation += 1
        let gen = generation
        pending[id] = (gen, value)
        lock.unlock()
        writeQueue.async { [self] in
            try? value.simplified().serializedData().write(to: u, options: .atomic)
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

    /// Reads `.ink`; migrates a legacy `.drawing` once (writes `.ink`, keeps `.drawing.bak`).
    private func readMigrating(_ id: UUID, token: InkLoadToken?) -> InkDrawing? {
        let inkURL = url(for: id)
        if FileManager.default.fileExists(atPath: inkURL.path) {
            return Self.decode(inkURL, token: token)
        }
        let legacy = Self.legacyURL(folder: folder, id: id)
        let bak = legacy.appendingPathExtension("bak")
        let fm = FileManager.default
        // Source: the legacy file, or (if an earlier migration renamed it but no .ink exists) the .bak.
        let source: URL
        if fm.fileExists(atPath: legacy.path) { source = legacy }
        else if fm.fileExists(atPath: bak.path) { source = bak }
        else { return nil }
        guard let converted = Self.convertLegacy(source) else { return nil }
        // Write the canonical file through the write queue so it is ordered with later saves,
        // then verify it reads back before touching the legacy file.
        let data = converted.serializedData()
        var verified = false
        writeQueue.sync {
            if !fm.fileExists(atPath: inkURL.path) {
                try? data.write(to: inkURL, options: .atomic)
            }
            if let back = try? Data(contentsOf: inkURL), let d = try? InkDrawing(serializedData: back),
               d.strokes.count == converted.strokes.count {
                verified = true
            }
        }
        if verified, source == legacy {
            var target = bak
            if fm.fileExists(atPath: target.path) {
                target = legacy.appendingPathExtension("\(Int(Date().timeIntervalSince1970)).bak")
            }
            try? fm.moveItem(at: legacy, to: target)
        }
        return converted
    }

    /// Read-only access (thumbnails, export): `.ink`, else an in-memory conversion of `.drawing`.
    static func readOnly(folder: URL, id: UUID) -> InkDrawing? {
        let inkURL = inkURL(folder: folder, id: id)
        if let data = try? Data(contentsOf: inkURL) { return try? InkDrawing(serializedData: data) }
        let legacy = legacyURL(folder: folder, id: id)
        return convertLegacy(legacy) ?? convertLegacy(legacy.appendingPathExtension("bak"))
    }

    private static func convertLegacy(_ url: URL) -> InkDrawing? {
        guard let data = try? Data(contentsOf: url), let pk = try? PKDrawing(data: data) else { return nil }
        let d = PencilKitBridge.inkDrawing(from: pk)
        return d.isEmpty ? nil : d
    }

    private static func decode(_ u: URL, token: InkLoadToken?) -> InkDrawing? {
        guard let data = try? Data(contentsOf: u) else { return nil }
        if token?.isCancelled == true { return nil }
        do {
            return try InkDrawing(serializedData: data)
        } catch {
            // Keep the corrupt file for recovery instead of overwriting it later.
            let stamp = Int(Date().timeIntervalSince1970)
            let bad = u.deletingPathExtension().appendingPathExtension("\(stamp).bad")
            try? FileManager.default.moveItem(at: u, to: bad)
            return nil
        }
    }
}

// MARK: - Classic canvas (PencilKit safety net)

/// PKCanvasView that shares one undo manager across all pages so the toolbar's undo/redo work everywhere.
final class InkCanvasView: PKCanvasView {
    var pageID: UUID?
    weak var sharedUndoManager: UndoManager?
    /// True while the editor assigns a drawing loaded from disk (not a user edit).
    var isLoadingDrawing = false

    override var undoManager: UndoManager? { sharedUndoManager ?? super.undoManager }
}

/// Overlay PDFKit places on top of a page (page overlay coordinates: points, origin top-left,
/// size = displayed crop box). Hosts the ink surface (native `InkPageView`, or the classic
/// PencilKit canvas) and the AI margin markers.
final class PageOverlayView: UIView {
    let pageID: UUID
    /// Native ink engine surface (nil in classic mode).
    let inkView: InkPageView?
    /// Classic PencilKit canvas (nil in native mode).
    let canvas: InkCanvasView?
    var isLoaded = false
    /// Token of the in-flight ink load (cancelled when the overlay is released).
    var loadToken: InkLoadToken?
    var onMarkerTap: ((UUID) -> Void)?

    /// Classic mode only — zoom compensation for the PencilKit canvas (see layoutCanvasForZoom).
    var inkZoom: CGFloat = 1 {
        didSet { if abs(oldValue - inkZoom) > 0.001 { appliedInkLayout = .zero; setNeedsLayout() } }
    }
    private var appliedInkLayout: CGRect = .zero
    private var appliedZoom: CGFloat = 0

    /// 1 / zoom, so markers keep a constant on-screen size.
    var markerScale: CGFloat = 1 {
        didSet { if abs(oldValue - markerScale) > 0.001 { setNeedsLayout() } }
    }

    /// GPU page tone (warm dim = multiply, dark PDF = difference), below the ink.
    private let toneLayer = CALayer()
    private var markers: [MarginMarkerButton] = []
    private var spaceEdges: [CAShapeLayer] = []
    private var spaceRects: [CGRect] = []
    private var spaceLabel: UILabel?
    private var spaceLabelRect: CGRect = .zero
    private var markerSignature = ""

    init(pageID: UUID, undoManager: UndoManager, classic: Bool) {
        self.pageID = pageID
        if classic {
            let c = InkCanvasView(frame: .zero)
            c.pageID = pageID
            c.sharedUndoManager = undoManager
            c.backgroundColor = .clear
            c.isOpaque = false
            c.isScrollEnabled = false
            c.showsVerticalScrollIndicator = false
            c.showsHorizontalScrollIndicator = false
            c.contentInsetAdjustmentBehavior = .never
            // Ink keeps its authored colors in dark mode (PencilKit would otherwise invert black ink).
            c.overrideUserInterfaceStyle = .light
            c.accessibilityIdentifier = "inkCanvas"
            canvas = c
            inkView = nil
        } else {
            canvas = nil
            inkView = InkPageView(pageID: pageID)
        }
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        layer.shouldRasterize = false
        toneLayer.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(),
                             "opacity": NSNull(), "compositingFilter": NSNull()]
        toneLayer.isHidden = true
        layer.insertSublayer(toneLayer, at: 0)
        if let canvas { addSubview(canvas) }
        if let inkView { addSubview(inkView) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let inkView, inkView.frame != bounds { inkView.frame = bounds }
        if toneLayer.frame != bounds {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            toneLayer.frame = bounds
            CATransaction.commit()
        }
        layoutCanvasForZoom()
        // 1 pt page edge at constant on-screen width (Theme v2: pages are outlined).
        layer.borderColor = UIColor(Theme.Colors.pageEdge).resolvedColor(with: traitCollection).cgColor
        layer.borderWidth = Theme.Line.rule * markerScale
        layoutSolutionSpace()
        layoutMarkers()
    }

    private func layoutCanvasForZoom() {
        guard let canvas, bounds.width > 0, bounds.height > 0 else { return }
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

    /// Page tone composited on the GPU over the PDF content and under the ink. No re-rendering;
    /// exports are unaffected (the layer only exists on screen).
    /// - warm: multiply with a warm tone (opacity chosen so that even a plain alpha blend would
    ///   give the same paper colour and readable text).
    /// - dark: difference with near-white → inverted page content, ink drawn above stays as is.
    func applyTone(_ tone: EditorPrefs.PageTone) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch tone {
        case .original:
            toneLayer.isHidden = true
            toneLayer.compositingFilter = nil
        case .warm:
            toneLayer.isHidden = false
            toneLayer.backgroundColor = UIColor(red: 0xB8 / 255, green: 0xA9 / 255, blue: 0x8A / 255, alpha: 1).cgColor
            toneLayer.opacity = 0.42
            toneLayer.compositingFilter = "multiplyBlendMode"
        case .dark:
            toneLayer.isHidden = false
            toneLayer.backgroundColor = UIColor.white.cgColor
            toneLayer.opacity = 0.9
            toneLayer.compositingFilter = "differenceBlendMode"
        }
        CATransaction.commit()
    }

    /// Let touches that hit nothing interactive fall through to the PDF view (scrolling).
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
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

/// Writing paper used for `.blank` pages: white with the page's template (dotted by default).
final class BlankPaperPage: PDFPage {
    /// Set once before the page is inserted (read on PDFKit's render threads afterwards).
    var style: PaperStyle = .dotted

    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        let r = bounds(for: box)
        context.saveGState()
        context.setFillColor(UIColor.white.cgColor)
        context.fill(r)
        // Page space is bottom-left; templates are specified top-left.
        context.translateBy(x: r.minX, y: r.maxY)
        context.scaleBy(x: 1, y: -1)
        style.draw(in: context, size: r.size)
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
