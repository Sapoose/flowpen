import SwiftUI
import UIKit
import PDFKit
import PencilKit
import Combine

/// Long-press menu request ("Insert space here").
struct SpaceMenuRequest: Identifiable, Equatable {
    let id = UUID()
    let pageID: UUID
    /// Cut line in page overlay coordinates (origin top-left).
    let overlayY: CGFloat
    /// Press location in the EditorView root coordinate space.
    let point: CGPoint
    /// Inserted space under the press (long-press inside a space → "Remove space").
    var spaceID: UUID? = nil
    /// False on rotated pages (insert-space unsupported there).
    var canInsert: Bool = true
}

enum SpaceSize: String, CaseIterable, Identifiable {
    case small, medium, large
    var id: String { rawValue }
    var height: CGFloat {
        switch self {
        case .small: return 180
        case .medium: return 320
        case .large: return 560
        }
    }
}

struct SearchHit: Identifiable {
    let id = UUID()
    let pageID: UUID
    let pageIndex: Int
    let snippet: String
    let selection: PDFSelection
}

/// Non-modal side bars; at most one is open (opening one closes the others).
enum EditorSidePanel: String {
    case search, thumbnails, aiHistory
}

/// Short bottom toast after destructive actions / gesture undo.
enum EditorToast: Equatable {
    case erased, spaceRemoved, undone, redone, savedToPocket, cantUndo
    /// "Page N added" (1-based page number).
    case pageAdded(Int)
    var undoable: Bool { self == .erased || self == .spaceRemoved }
}

/// "+" shown in the gap between two pages (insert a page with a template).
struct GapPlusRequest: Identifiable, Equatable {
    let id = UUID()
    /// Insert after this page index.
    let afterIndex: Int
    /// Position in the EditorView root coordinate space.
    let point: CGPoint
}

/// Current lasso selection (drives the action strip). Its on-screen rect lives in
/// `FloatingControlsModel` so scrolling never re-renders the whole editor.
struct LassoSelection: Equatable {
    let pageID: UUID
    /// Selection bounds in page overlay coordinates.
    let pageRect: CGRect
}

/// Solution space whose controls (paper picker, resize handle) are shown.
struct ActiveSpace: Equatable {
    let pageID: UUID
    let spaceID: UUID
    var height: CGFloat
    var paper: PaperStyle
}

/// Screen geometry of the floating selection controls, observed only by those controls.
@MainActor
final class FloatingControlsModel: ObservableObject {
    /// Lasso selection rect in the EditorView root space (nil = off screen).
    @Published var lassoRect: CGRect?
    /// Active space rect in root space and root points per page point.
    @Published var spaceRect: CGRect?
    @Published var spaceScale: CGFloat = 1
    /// True while the page scrolls / zooms (controls hidden, positions not updated).
    @Published var isMoving = false
}

extension InkDrawing {
    /// Same strokes (ids, order) at the same place (bounds within 0.5 pt). Tolerates the storage
    /// simplification, so it can tell whether an undo snapshot still matches the page.
    func structurallyMatches(_ other: InkDrawing) -> Bool {
        guard strokes.count == other.strokes.count else { return false }
        for (a, b) in zip(strokes, other.strokes) {
            guard a.id == b.id else { return false }
            let ra = a.pointBounds, rb = b.pointBounds
            if abs(ra.minX - rb.minX) > 0.5 || abs(ra.minY - rb.minY) > 0.5
                || abs(ra.maxX - rb.maxX) > 0.5 || abs(ra.maxY - rb.maxY) > 0.5 { return false }
        }
        return true
    }
}

/// Holds a background task id so expiration and completion can both end it exactly once.
@MainActor
final class BackgroundTaskBox {
    var id = UIBackgroundTaskIdentifier.invalid
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// Brains of the editor: owns the PDFView, the per-page ink canvases, persistence,
/// page operations and the `AIPageProvider` implementation.
@MainActor
final class EditorController: NSObject, ObservableObject {

    // MARK: Published UI state

    @Published var title: String
    @Published private(set) var pageCount = 0
    @Published private(set) var currentIndex = 0
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    @Published private(set) var isScrolled = false
    @Published private(set) var isScrolling = false
    @Published var spaceMenu: SpaceMenuRequest?
    @Published var searchResults: [SearchHit] = []
    @Published var isSearching = false
    @Published private(set) var documentGeneration = 0
    /// Bookmarks and per-page paper templates (editor.json sidecar).
    @Published var extras: NotebookExtras
    /// Zoom relative to fit-to-width (100 = fit).
    @Published var zoomPercent = 100
    @Published var isAtFit = true
    /// Index into `searchResults` of the match shown by the in-page stepper.
    @Published var currentHitIndex: Int?
    @Published var toast: EditorToast?
    @Published var gapPlus: GapPlusRequest?
    @Published var lassoSelection: LassoSelection?
    let floating = FloatingControlsModel()
    var floatingSettleTask: Task<Void, Never>?
    weak var undoTapRecognizer: UIGestureRecognizer?
    weak var redoTapRecognizer: UIGestureRecognizer?
    @Published var activeSpace: ActiveSpace?
    /// Pocket drawer (trailing); opening it closes the side panels and vice versa.
    @Published var pocketOpen = false {
        didSet {
            if pocketOpen, activeSidePanel != nil { activeSidePanel = nil }
            if pocketOpen { dismissToast() }
        }
    }
    var toastTask: Task<Void, Never>?
    weak var longPressRecognizer: UIGestureRecognizer?
    weak var gapTapRecognizer: UIGestureRecognizer?
    /// UI tests only: stroke count of the current page's live surface.
    @Published private(set) var debugStrokeCount = 0
    /// The one open side bar. `.aiHistory` mirrors `ai.historyPresented` (rendered by AIOverlay).
    @Published var activeSidePanel: EditorSidePanel? {
        didSet {
            guard activeSidePanel != oldValue else { return }
            if activeSidePanel != nil, pocketOpen { pocketOpen = false }
            if activeSidePanel != nil { dismissToast() }   // never leave a toast over a panel
            // Search highlights stay while the stepper ("5 / 17") is visible; its ✕ ends the search.
            let wantHistory = activeSidePanel == .aiHistory
            if let ai, ai.historyPresented != wantHistory { ai.historyPresented = wantHistory }
        }
    }

    // MARK: Collaborators

    let notebookID: UUID
    let tools = EditorToolState()
    let container = EditorCanvasContainer()
    let sharedUndo = UndoManager()
    let thumbnails = ThumbnailLoader()
    let ink: InkStore
    weak var ai: AIController?
    /// Origin of the EditorView root in window coordinates (for rectOnScreen / menus).
    var rootOriginInWindow: CGPoint = .zero

    var pdfView: PDFView { container.pdfView }

    // MARK: Document state

    var meta: NotebookMeta
    let sourceDocument: PDFDocument?
    var pages: [PDFPage] = []
    var idByPage: [ObjectIdentifier: UUID] = [:]
    var indexByID: [UUID: Int] = [:]

    // MARK: Overlay cache

    var overlays: [UUID: PageOverlayView] = [:]
    var overlayLRU: [UUID] = []
    var displayed: Set<UUID> = []
    var dirty: Set<UUID> = []
    let maxCachedOverlays = 8

    // MARK: Misc

    var saveTask: Task<Void, Never>?
    var saveDeadline: CFTimeInterval?
    var scaleTask: Task<Void, Never>?
    var idleTask: Task<Void, Never>?
    var markerTask: Task<Void, Never>?
    var lastScrollTime: CFTimeInterval = 0
    var lastPencilTap: CFTimeInterval = 0
    var pendingAutoReturn = false
    var didRestoreInitialPage = false
    var pendingHits: [SearchHit] = []
    var hitFlushScheduled = false
    var scrollObservation: NSKeyValueObservation?
    weak var observedScrollView: UIScrollView?
    var observers: [NSObjectProtocol] = []
    var cancellables = Set<AnyCancellable>()
    private var lastAppliedSideMargin: CGFloat = -1
    /// Container width and fit-to-width scale at the last layout (re-fit when the width changes,
    /// e.g. a side panel opens or the iPad rotates).
    private var lastLayoutWidth: CGFloat = 0
    private var lastFitScale: CGFloat = 0
    private var refitScheduled = false
    /// Inserted spaces (InsertedSpace.id) whose corner label hasn't been shown yet.
    var freshSpaceIDs: Set<UUID> = []
    /// Long-press "Remove space" on a space that contains ink → confirm first.
    @Published var pendingSpaceRemoval: SpaceMenuRequest?
    /// "Classic pen (PencilKit)" safety net; captured when overlays are created.
    var usesClassicInk: Bool { AppSettings.shared.useClassicInk }
    /// Extra top content inset so the first page starts below the top bar / top-docked toolbar.
    var useTopInset = true
    /// Height of the floating top chrome (bubbles, plus a top-docked toolbar row when it can't sit
    /// between them), measured by EditorView.
    var topChromeInset: CGFloat = 124

    /// Top/bottom page break margin (document points; PDFKit scales it with the zoom).
    static let pageGap: CGFloat = 5

    init(notebook: Notebook) {
        let store = LibraryStore.shared
        notebookID = notebook.id
        title = notebook.title
        var m = store.meta(for: notebook.id) ?? NotebookMeta(pages: [], lastPageID: nil)
        let src = PDFDocument(url: store.pdfURL(for: notebook.id))
        if m.pages.isEmpty, let src {
            m.pages = (0..<src.pageCount).map { PageRef(id: UUID(), kind: .pdf(index: $0, crop: nil)) }
        }
        meta = m
        sourceDocument = src
        extras = NotebookExtras.load(for: notebook.id)
        ink = InkStore(folder: store.inkFolder(for: notebook.id))
        super.init()
        // Pages of the original PDF are created as TonedPDFPage (copies keep the class).
        sourceDocument?.delegate = TonedPageFactory.shared
        PageToneState.shared.tone = effectivePageTone
        sharedUndo.levelsOfUndo = 50
        if TestMode.isUITest && ProcessInfo.processInfo.arguments.contains("-seedHeavyInk") {
            seedHeavyInkForStressTest()
        }
        configurePDFView()
        configureObservers()
        tools.onChange = { [weak self] in self?.applyTool() }
        rebuildDocument()
    }

    deinit {
        for o in observers { NotificationCenter.default.removeObserver(o) }
    }

    // MARK: - Setup

    private func configurePDFView() {
        let v = pdfView
        v.pageOverlayViewProvider = self          // must be set before the document
        v.displayMode = .singlePageContinuous
        v.displayDirection = .vertical
        v.usePageViewController(false, withViewOptions: nil)
        v.autoScales = true
        v.displaysPageBreaks = true
        // XCUITest crawls the whole accessibility tree on every query; PDFKit's per-page
        // tagged-text elements make that very slow (and fragile) on CI simulators.
        // Making the view itself a leaf element keeps its "pdfView" identifier for tests.
        if TestMode.isUITest { v.isAccessibilityElement = true }
        // Pages are outlined by their overlay (1 pt edge at constant on-screen width), so no
        // drop shadow: the gap between pages stays a light, flat band at any zoom.
        v.pageShadowsEnabled = false
        v.pageBreakMargins = UIEdgeInsets(top: Self.pageGap, left: 32, bottom: Self.pageGap, right: 32)
        v.backgroundColor = UIColor(EditorStyle.canvas)
        v.isInMarkupMode = true                   // overlays (PencilKit) get Pencil touches
        v.accessibilityIdentifier = "pdfView"

        container.onLayout = { [weak self] in self?.containerDidLayout() }

        let lp = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        lp.minimumPressDuration = 0.5
        lp.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        lp.delegate = self
        v.addGestureRecognizer(lp)
        longPressRecognizer = lp
        installNavigationGestures()

        let pencil: UIPencilInteraction
        if #available(iOS 17.5, *) {
            pencil = UIPencilInteraction(delegate: self)
        } else {
            pencil = UIPencilInteraction()
            pencil.delegate = self
        }
        container.addInteraction(pencil)
    }

    private func configureObservers() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: .PDFViewPageChanged, object: pdfView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pageDidChange() }
        })
        observers.append(nc.addObserver(forName: .PDFViewScaleChanged, object: pdfView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scaleDidChange() }
        })
        observers.append(nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveInBackground() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.trimMemory() }
        })
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            observers.append(nc.addObserver(forName: name, object: sharedUndo, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateUndoState() }
            })
        }
        observers.append(nc.addObserver(forName: .PDFDocumentDidEndFind, object: nil, queue: .main) { [weak self] note in
            let doc = note.object as? PDFDocument
            MainActor.assumeIsolated {
                guard let self, doc === self.pdfView.document else { return }
                self.finishSearch()
            }
        })
    }

    func bind(ai controller: AIController) {
        // Always (re)attach the provider: it may have been cleared while the editor was covered.
        controller.provider = self
        guard ai !== controller else { return }
        ai = controller
        cancellables.removeAll()
        controller.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleMarkerRefresh() }
            .store(in: &cancellables)
        controller.$historyPresented
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] shown in
                guard let self else { return }
                if shown, self.activeSidePanel != .aiHistory {
                    self.activeSidePanel = .aiHistory
                } else if !shown, self.activeSidePanel == .aiHistory {
                    self.activeSidePanel = nil
                }
            }
            .store(in: &cancellables)
        scheduleMarkerRefresh()
    }

    // MARK: - Layout

    private func containerDidLayout() {
        let w = container.bounds.width
        guard w > 0 else { return }
        // Pages fill the width with comfortable margins (portrait first); cap page width at 900.
        let side = max(28, (w - 900) / 2)
        let marginChanged = abs(lastAppliedSideMargin - side) > 0.5
        let widthChanged = lastLayoutWidth > 0 && abs(lastLayoutWidth - w) > 0.5
        lastLayoutWidth = w
        if marginChanged {
            lastAppliedSideMargin = side
            pdfView.pageBreakMargins = UIEdgeInsets(top: Self.pageGap, left: side, bottom: Self.pageGap, right: side)
            pdfView.layoutDocumentView()
        }
        if marginChanged || widthChanged {
            // Re-fit for the new width (a side panel opened/closed, rotation, split view). A page
            // at fit stays at fit; a zoomed page keeps its zoom relative to fit. Deferred so we
            // never re-enter layout from inside layoutSubviews; it runs once per width change
            // (re-fitting doesn't change the container width, so there is no layout loop).
            let oldFit = lastFitScale
            let oldScale = pdfView.scaleFactor
            let wasAtFit = pdfView.autoScales || oldFit <= 0 || abs(oldScale / oldFit - 1) < 0.03
            let anchor = didRestoreInitialPage && !wasAtFit ? pdfView.currentDestination : nil
            if !refitScheduled {
                refitScheduled = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.refitScheduled = false
                    self.refit(atFit: wasAtFit, relativeZoom: oldFit > 0 ? oldScale / oldFit : 1, anchor: anchor)
                }
            }
        }
        updateScaleLimits()
        installScrollObserverIfNeeded()
        applyTopInset()
        if !didRestoreInitialPage, pageCount > 0 {
            didRestoreInitialPage = true
            DispatchQueue.main.async { [weak self] in self?.restoreLastPage() }
        }
    }

    /// Re-applies fit-to-width (or the same zoom relative to fit) after the width changed and
    /// brings the previously shown spot back into view.
    private func refit(atFit: Bool, relativeZoom: CGFloat, anchor: PDFDestination?) {
        if atFit {
            pdfView.autoScales = false
            pdfView.autoScales = true
        } else {
            let fit = pdfView.scaleFactorForSizeToFit
            if fit > 0 {
                pdfView.autoScales = false
                pdfView.scaleFactor = max(fit * 0.75, min(fit * 4, fit * relativeZoom))
            }
        }
        updateScaleLimits()
        if let anchor, anchor.page != nil { pdfView.go(to: anchor) }
        updateZoomState()
    }

    private func updateScaleLimits() {
        let fit = pdfView.scaleFactorForSizeToFit
        guard fit > 0 else { return }
        lastFitScale = fit
        pdfView.minScaleFactor = fit * 0.75
        pdfView.maxScaleFactor = fit * 4
    }

    private func restoreLastPage() {
        guard let id = meta.lastPageID, let i = indexByID[id], i > 0, i < pages.count else { return }
        pdfView.go(to: pages[i])
        pageDidChange()
    }

    /// PDFView's internal scroll view (first UIScrollView in its hierarchy that isn't a canvas).
    var scrollView: UIScrollView? {
        if let s = observedScrollView { return s }
        var level: [UIView] = pdfView.subviews
        for _ in 0..<3 {
            var next: [UIView] = []
            for v in level {
                if let s = v as? UIScrollView, !(s is PKCanvasView) { return s }
                next.append(contentsOf: v.subviews)
            }
            level = next
        }
        return nil
    }

    private func installScrollObserverIfNeeded() {
        guard observedScrollView == nil, let sv = scrollView else { return }
        observedScrollView = sv
        // The page scrubber replaces the scroll indicator (it also drew a stray arc at the corner).
        sv.showsVerticalScrollIndicator = false
        sv.showsHorizontalScrollIndicator = false
        scrollObservation = sv.observe(\.contentOffset, options: [.new]) { [weak self] sv, _ in
            MainActor.assumeIsolated { self?.scrollDidChange(sv) }
        }
    }

    func applyTopInset() {
        guard useTopInset, let sv = scrollView else { return }
        let top = topChromeInset + 8                  // page 1 starts just below the floating chrome
        if abs(sv.contentInset.top - top) > 0.5 {
            sv.contentInset.top = top
        }
    }

    private func scrollDidChange(_ sv: UIScrollView) {
        let y = sv.contentOffset.y + sv.adjustedContentInset.top
        let scrolled = y > 8
        if scrolled != isScrolled { isScrolled = scrolled }
        if spaceMenu != nil { spaceMenu = nil }
        if gapPlus != nil { gapPlus = nil }
        floatingControlsMoved()
        lastScrollTime = CACurrentMediaTime()
        if !isScrolling { isScrolling = true }
        if idleTask == nil {
            idleTask = Task { @MainActor [weak self] in
                while true {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard let self else { return }
                    if CACurrentMediaTime() - self.lastScrollTime > 2 {
                        self.isScrolling = false
                        self.idleTask = nil
                        return
                    }
                }
            }
        }
    }

    // MARK: - Document

    func page(for id: UUID) -> PDFPage? {
        guard let i = indexByID[id], i < pages.count else { return nil }
        return pages[i]
    }

    func pageID(for page: PDFPage) -> UUID? { idByPage[ObjectIdentifier(page)] }

    private func makePage(for ref: PageRef) -> PDFPage {
        switch ref.kind {
        case .pdf(let index, let crop):
            if let src = sourceDocument?.page(at: index), let copy = src.copy() as? PDFPage {
                if let crop { copy.setBounds(crop.cgRect, for: .cropBox) }
                return copy
            }
            return Self.blankPage(width: 612, height: 792)
        case .blank(let w, let h):
            return Self.blankPage(width: CGFloat(w), height: CGFloat(h), style: PaperStyle.of(pageID: ref.id, meta: meta, extras: extras))
        case .pdfSpaced(let index, let crop, let spaces):
            guard let src = sourceDocument?.page(at: index) else { return Self.blankPage(width: 612, height: 792) }
            if let p = SpacedPDFPage.make(base: src, crop: crop?.cgRect, spaces: spaces) { return p }
            // Rotated / unusable page: show it without the spaces rather than failing.
            return makePage(for: PageRef(id: ref.id, kind: .pdf(index: index, crop: crop)))
        }
    }

    static func blankPage(width: CGFloat, height: CGFloat, style: PaperStyle = .dotted) -> PDFPage {
        let p = BlankPaperPage()
        p.style = style
        let r = CGRect(x: 0, y: 0, width: max(width, 1), height: max(height, 1))
        p.setBounds(r, for: .mediaBox)
        p.setBounds(r, for: .cropBox)
        return p
    }

    /// Rebuilds the PDFDocument from `meta.pages`. Ink is saved first and the canvas cache cleared.
    func rebuildDocument(preserveScroll: Bool = false) {
        let savedOffset = preserveScroll ? scrollView?.contentOffset : nil
        saveAllInk()
        // Overlays whose disk drawing hasn't arrived yet: merge synchronously so no stroke is lost.
        for id in Array(dirty) { forceSave(id) }
        clearSearchHighlights()
        searchResults = []
        for o in overlays.values {
            o.loadToken?.cancel()
            o.canvas?.delegate = nil
        }
        sharedUndo.removeAllActions()
        overlays.removeAll()
        overlayLRU.removeAll()
        displayed.removeAll()

        let doc = PDFDocument()
        var newPages: [PDFPage] = []
        idByPage.removeAll()
        indexByID.removeAll()
        for (i, ref) in meta.pages.enumerated() {
            let p = makePage(for: ref)
            doc.insert(p, at: doc.pageCount)
            newPages.append(p)
            idByPage[ObjectIdentifier(p)] = ref.id
            indexByID[ref.id] = i
        }
        doc.delegate = self
        pages = newPages
        pageCount = newPages.count
        pdfView.document = doc
        documentGeneration += 1
        thumbnails.removeAll()
        updateUndoState()

        if let off = savedOffset {
            pdfView.layoutDocumentView()
            scrollView?.setContentOffset(off, animated: false)
            DispatchQueue.main.async { [weak self] in
                self?.scrollView?.setContentOffset(off, animated: false)
            }
        }
        pageDidChange()
    }

    /// Replaces `meta.pages[range]` with `newRefs` by editing the live PDFDocument in place
    /// (O(changed pages) page creation; id maps refreshed). Falls back to a full rebuild if needed.
    func replacePages(_ range: Range<Int>, with newRefs: [PageRef], recreate: Set<UUID> = []) {
        guard let doc = pdfView.document, doc.pageCount == pages.count,
              range.lowerBound >= 0, range.upperBound <= meta.pages.count else {
            meta.pages.replaceSubrange(range, with: newRefs)
            rebuildDocument(preserveScroll: true)
            return
        }
        let savedOffset = scrollView?.contentOffset
        let removedIDs = meta.pages[range].map(\.id)
        let keptIDs = Set(newRefs.map(\.id))
        clearSearchHighlights()
        searchResults = []

        // Release overlays of pages that disappear (their ink was already saved/split by the caller).
        for id in removedIDs where !keptIDs.contains(id) {
            if dirty.contains(id) { forceSave(id) }
            if let o = overlays.removeValue(forKey: id) { release(o) }
            overlayLRU.removeAll { $0 == id }
            displayed.remove(id)
            thumbnails.invalidate(id)
        }
        for id in recreate { thumbnails.invalidate(id) }

        // Keep pages that survive (same id), create only the new ones.
        var reused: [UUID: PDFPage] = [:]
        for i in range where keptIDs.contains(meta.pages[i].id) && !recreate.contains(meta.pages[i].id) {
            reused[meta.pages[i].id] = pages[i]
        }
        let newPages = newRefs.map { reused[$0.id] ?? makePage(for: $0) }
        // Model + id maps first: PDFKit asks for a new page's overlay synchronously during
        // `insert` / layout and never asks again, so the page must already resolve to its id
        // (otherwise it gets no ink view and no input until the notebook is reopened).
        pages.replaceSubrange(range, with: newPages)
        meta.pages.replaceSubrange(range, with: newRefs)
        refreshIDMaps()
        pageCount = pages.count
        for i in range.reversed() { doc.removePage(at: i) }
        for (offset, p) in newPages.enumerated() { doc.insert(p, at: range.lowerBound + offset) }
        documentGeneration += 1
        updateUndoState()
        pdfView.layoutDocumentView()
        if let off = savedOffset {
            scrollView?.setContentOffset(off, animated: false)
            DispatchQueue.main.async { [weak self] in self?.scrollView?.setContentOffset(off, animated: false) }
        }
        pageDidChange()
        DispatchQueue.main.async { [weak self] in self?.ensureVisibleOverlays() }
    }

    /// Safety net: every page PDFKit shows must carry our overlay (ink + input). If one doesn't
    /// (PDFKit skipped or lost the overlay request), re-attach the document once so PDFKit asks
    /// again; zoom and scroll position are kept.
    func ensureVisibleOverlays() {
        let missing = pdfView.visiblePages.contains { page in
            guard let id = pageID(for: page) else { return false }
            return overlays[id]?.superview == nil
        }
        guard missing else { return }
        reattachDocument()
    }

    /// Detaches and re-attaches the live document (fresh page views, tiles and overlay requests),
    /// keeping zoom and scroll position.
    func reattachDocument() {
        guard let doc = pdfView.document else { return }
        let scale = pdfView.scaleFactor
        let wasAuto = pdfView.autoScales
        let offset = scrollView?.contentOffset
        pdfView.document = nil
        pdfView.document = doc
        if !wasAuto { pdfView.autoScales = false; pdfView.scaleFactor = scale }
        pdfView.layoutDocumentView()
        if let offset {
            scrollView?.setContentOffset(offset, animated: false)
            DispatchQueue.main.async { [weak self] in self?.scrollView?.setContentOffset(offset, animated: false) }
        }
    }

    private func refreshIDMaps() {
        idByPage.removeAll(keepingCapacity: true)
        indexByID.removeAll(keepingCapacity: true)
        for (i, p) in pages.enumerated() where i < meta.pages.count {
            idByPage[ObjectIdentifier(p)] = meta.pages[i].id
            indexByID[meta.pages[i].id] = i
        }
    }

    func pageDidChange() {
        guard let p = pdfView.currentPage, let id = pageID(for: p), let i = indexByID[id] else { return }
        if i != currentIndex { currentIndex = i }
        meta.lastPageID = id
        if TestMode.isUITest { refreshDebugInk() }
    }

    /// UI tests: publish the current page's stroke count (coalesced to once per run loop).
    func refreshDebugInk() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let id = self.currentPageID, let o = self.overlays[id], o.isLoaded else { return }
            let n = self.liveDrawing(of: o).strokes.count
            if n != self.debugStrokeCount { self.debugStrokeCount = n }
        }
    }

    func goToPage(_ index: Int) {
        guard index >= 0, index < pages.count else { return }
        pdfView.go(to: pages[index])
        DispatchQueue.main.async { [weak self] in self?.pageDidChange() }
    }

    func toggleSidePanel(_ panel: EditorSidePanel) {
        if panel == .thumbnails { saveAllInk() }
        activeSidePanel = activeSidePanel == panel ? nil : panel
    }

    func rename(_ newTitle: String) {
        let t = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != title else { return }
        title = t
        let store = LibraryStore.shared
        if var nb = store.notebooks.first(where: { $0.id == notebookID }) {
            nb.title = t
            store.update(nb)
        }
    }

    // MARK: - Overlays (called from the PDFPageOverlayViewProvider extension)

    func overlayView(for page: PDFPage) -> UIView? {
        guard let id = pageID(for: page) else { return nil }
        if let o = overlays[id] {
            touch(id)
            return o
        }
        let o = PageOverlayView(pageID: id, undoManager: sharedUndo, classic: usesClassicInk)
        o.canvas?.delegate = self
        if let v = o.inkView {
            v.scrollView = scrollView
            v.allowsFinger = TestMode.isUITest
            v.holdsErasePreview = TestMode.isUITest && ProcessInfo.processInfo.arguments.contains("-erasePreviewHold")
            v.displayScale = pdfView.scaleFactor
            v.onCommit = { [weak self, weak v] old, new in
                guard let self, let v else { return }
                self.inkCommitted(v, old: old, new: new)
            }
            v.onGestureEnd = { [weak self] in self?.strokeDidEnd() }
            v.onSelectionChanged = { [weak self, weak v] rect in
                guard let self, let v else { return }
                self.selectionChanged(on: v, rect: rect)
            }
            v.onMoveOffPage = { [weak self, weak v] strokes, finger in
                guard let self, let v else { return false }
                return self.moveStrokes(strokes, from: v, finger: finger)
            }
            v.lineSnap = { [weak self] rect in self?.textLine(near: rect, on: id) }
            v.darkPage = effectivePageTone == .dark
            if TestMode.isUITest { v.onDrawingChanged = { [weak self] in self?.refreshDebugInk() } }
        }
        configure(o, tool: tools.pkTool)
        o.markerScale = 1 / max(pdfView.scaleFactor, 0.05)
        o.onMarkerTap = { [weak self] threadID in self?.ai?.open(threadID: threadID) }
        overlays[id] = o
        touch(id)
        loadDrawing(into: o)
        refreshMarkers(on: o)
        applySpaceDecor(to: o)
        o.inkZoom = fitInkZoom
        evictIfNeeded(keep: id)
        return o
    }

    func overlayWillDisplay(_ view: UIView) {
        guard let o = view as? PageOverlayView, overlays[o.pageID] === o else { return }
        displayed.insert(o.pageID)
        o.markerScale = 1 / max(pdfView.scaleFactor, 0.05)
        if let v = o.inkView {
            v.displayScale = pdfView.scaleFactor
            if v.scrollView == nil { v.scrollView = scrollView }
            v.resumeTiles()
        } else if pdfView.scaleFactor > fitInkZoom * 1.05 {
            scheduleInkZoomUpdate()
        } else {
            o.inkZoom = fitInkZoom
        }
        if !o.isLoaded, o.loadToken?.isCancelled ?? true { loadDrawing(into: o) }
    }

    func overlayDidEnd(_ view: UIView) {
        guard let o = view as? PageOverlayView, overlays[o.pageID] === o else { return }
        displayed.remove(o.pageID)
        // Not loaded and nothing drawn yet: skip decoding. (Dirty ones keep loading so they can merge + save.)
        if !o.isLoaded, !dirty.contains(o.pageID) { o.loadToken?.cancel() }
        saveIfDirty(o.pageID)
        o.inkView?.suspendTiles()                       // free tile memory while offscreen
        if o.canvas != nil { o.inkZoom = min(o.inkZoom, fitInkZoom) }
        evictIfNeeded()
    }

    private func touch(_ id: UUID) {
        overlayLRU.removeAll { $0 == id }
        overlayLRU.append(id)
    }

    /// An overlay may be dropped only if PDFKit no longer shows it and it has no unsaved ink.
    private func isEvictable(_ id: UUID, keep: UUID?) -> Bool {
        guard id != keep, !displayed.contains(id), !dirty.contains(id), let o = overlays[id] else { return false }
        return o.superview == nil
    }

    func dropOverlay(_ id: UUID) {
        if let o = overlays.removeValue(forKey: id) { release(o) }
        overlayLRU.removeAll { $0 == id }
        displayed.remove(id)
    }

    /// Cancels loading, detaches delegates and removes the overlay's undo actions.
    func release(_ o: PageOverlayView) {
        o.loadToken?.cancel()
        o.canvas?.delegate = nil
        o.inkView?.mode = .none                     // re-enables PDF scrolling if mid-gesture
        o.inkView?.onCommit = nil
        o.inkView?.onGestureEnd = nil
        o.inkView?.suspendTiles()
        if let c = o.canvas { retireUndo(target: c) }
        if let v = o.inkView { retireUndo(target: v) }
    }

    /// Removes a released surface's undo actions. Deferred (target kept alive until then) so it
    /// never mutates the undo stack while an undo/redo is running.
    func retireUndo(target: AnyObject) {
        if sharedUndo.isUndoing || sharedUndo.isRedoing {
            DispatchQueue.main.async { [weak self] in
                self?.sharedUndo.removeAllActions(withTarget: target)
                self?.updateUndoState()
            }
        } else {
            sharedUndo.removeAllActions(withTarget: target)
        }
    }

    private func evictIfNeeded(keep: UUID? = nil) {
        while overlays.count > maxCachedOverlays {
            guard let victim = overlayLRU.first(where: { isEvictable($0, keep: keep) }) else { return }
            dropOverlay(victim)
        }
    }

    private func trimMemory() {
        for o in overlays.values {
            if o.canvas != nil { o.inkZoom = min(fitInkZoom, 1) }     // drop high-res backing stores
            if !displayed.contains(o.pageID) { o.inkView?.suspendTiles() }
            o.inkView?.commitHeldErase()
        }
        for o in overlays.values { o.inkView?.pathCache.removeAll() }
        saveAllInk()
        for id in overlayLRU where isEvictable(id, keep: nil) { dropOverlay(id) }
        overlayLRU.removeAll { overlays[$0] == nil }
        thumbnails.removeAll()
    }

    private func loadDrawing(into o: PageOverlayView) {
        let id = o.pageID
        o.loadToken?.cancel()
        let token = InkLoadToken()
        o.loadToken = token
        ink.load(id, token: token) { [weak self, weak o] loaded in
            guard let self, let o, o.loadToken === token else { return }
            var drewBeforeLoad = false
            // Input is blocked until this point, so normally nothing was drawn yet. If something
            // was (defensive), merge it on top and drop undo actions that captured the pre-load
            // (empty) state — undoing them would wipe the page.
            if let v = o.inkView {
                drewBeforeLoad = !v.drawing.isEmpty
                if let loaded {
                    v.setDrawing(InkDrawing(strokes: loaded.strokes + v.drawing.strokes))
                }
                if drewBeforeLoad { self.retireUndo(target: v) }
                v.isInputReady = true
            } else if let c = o.canvas {
                drewBeforeLoad = !c.drawing.strokes.isEmpty
                if let loaded {
                    let pk = PencilKitBridge.pkDrawing(from: loaded)
                    c.isLoadingDrawing = true
                    c.drawing = drewBeforeLoad ? pk.appending(c.drawing) : pk
                    c.isLoadingDrawing = false
                }
                if drewBeforeLoad { self.retireUndo(target: c) }
            }
            o.isLoaded = true
            self.configure(o, tool: self.tools.pkTool)
            o.loadToken = nil
            if TestMode.isUITest { self.refreshDebugInk() }
            if drewBeforeLoad {
                self.dirty.insert(id)
                self.scheduleSave()
            }
        }
    }

    func configure(_ o: PageOverlayView, tool: PKTool) {
        if let v = o.inkView {
            v.mode = tools.inkMode
            v.snapsHighlighterToText = tools.snapHighlighterToText
            return
        }
        guard let canvas = o.canvas else { return }
        canvas.tool = tool
        let drawing = tools.isDrawingTool && o.isLoaded       // no input before the page's ink loaded
        if canvas.isUserInteractionEnabled != drawing { canvas.isUserInteractionEnabled = drawing }
        let policy: PKCanvasViewDrawingPolicy = (TestMode.isUITest && drawing) ? .anyInput : .pencilOnly
        if canvas.drawingPolicy != policy { canvas.drawingPolicy = policy }
    }

    // MARK: - Tools

    func applyTool() {
        let pk = tools.pkTool
        for o in overlays.values { configure(o, tool: pk) }
        if tools.tool != .eraser { pendingAutoReturn = false }
        updateLassoView()
        if spaceMenu != nil { spaceMenu = nil }
    }

    func toggleEraser() {
        if tools.tool == .eraser {
            pendingAutoReturn = false
            tools.returnToPrevious()
        } else {
            tools.set(.eraser)
            pendingAutoReturn = AppSettings.shared.autoReturnToPen
        }
    }

    func handlePencilTap() {
        let now = CACurrentMediaTime()
        guard now - lastPencilTap > 0.25 else { return }   // old + new delegate callbacks must not double-toggle
        lastPencilTap = now
        switch UIPencilInteraction.preferredTapAction {
        case .ignore:
            return
        case .switchPrevious:
            pendingAutoReturn = false
            tools.returnToPrevious()
        default:
            toggleEraser()
        }
    }

    @available(iOS 17.5, *)
    func handlePencilSqueeze(at location: CGPoint?) {
        guard UIPencilInteraction.preferredSqueezeAction != .ignore else { return }
        toggleEraser()
        // Pencil Pro haptic (felt in the Pencil).
        let feedback = UICanvasFeedbackGenerator(view: container)
        feedback.alignmentOccurred(at: location ?? CGPoint(x: container.bounds.midX, y: container.bounds.midY))
    }

    func strokeDidEnd() {
        if pendingAutoReturn, tools.tool == .eraser {
            pendingAutoReturn = false
            tools.returnToPrevious()
        }
    }

    // MARK: - Ink changes & saving

    /// Classic (PencilKit) canvas changed.
    func drawingDidChange(_ canvas: PKCanvasView) {
        guard let c = canvas as? InkCanvasView, !c.isLoadingDrawing, let id = c.pageID else { return }
        dirty.insert(id)
        thumbnails.invalidate(id)
        scheduleSave()
        DispatchQueue.main.async { [weak self] in self?.updateUndoState() }
    }

    /// Debounced save (1.2 s after the last change), but never later than 5 s after the first
    /// unsaved change, so continuous writing is saved regularly.
    func scheduleSave() {
        let now = CACurrentMediaTime()
        if saveDeadline == nil { saveDeadline = now + 5 }
        let delay = min(1.2, max(0, (saveDeadline ?? now) - now))
        saveTask?.cancel()
        saveTask = Task { @MainActor [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled, let self else { return }
            self.saveDeadline = nil
            self.saveAllInk()
        }
    }

    func saveIfDirty(_ id: UUID) {
        guard dirty.contains(id), let o = overlays[id], o.isLoaded else { return }
        dirty.remove(id)
        ink.write(liveDrawing(of: o), for: id)        // value copy; encoded on the ink queue
        thumbnails.invalidate(id)
    }

    /// The overlay's drawing in the canonical format (classic canvas converted).
    func liveDrawing(of o: PageOverlayView) -> InkDrawing {
        if let v = o.inkView { return v.drawing }
        if let c = o.canvas { return PencilKitBridge.inkDrawing(from: c.drawing) }
        return InkDrawing()
    }

    /// Saves a dirty page even if its disk drawing hasn't loaded yet (merges disk + live strokes).
    func forceSave(_ id: UUID) {
        guard dirty.contains(id) else { return }
        if overlays[id] != nil {
            ink.write(currentDrawing(for: id), for: id)
            thumbnails.invalidate(id)
        }
        dirty.remove(id)
    }

    func saveAllInk() {
        for id in Array(dirty) { saveIfDirty(id) }
    }

    func persistMeta() {
        try? LibraryStore.shared.saveMeta(meta, for: notebookID)
    }

    /// Saves ink and meta (queues writes; does not block).
    func saveAll() {
        saveAllInk()
        persistMeta()
    }

    /// Dismiss: save and wait until the ink is on disk.
    func saveAllAndFlush() {
        saveAll()
        for id in Array(dirty) { forceSave(id) }
        ink.flush()
    }

    /// App going inactive: save inside a background task so the writes finish even if suspended.
    func saveInBackground() {
        let box = BackgroundTaskBox()
        box.id = UIApplication.shared.beginBackgroundTask(withName: "FlowPen.saveInk") { MainActor.assumeIsolated { box.end() } }
        saveAll()
        for id in Array(dirty) { forceSave(id) }
        ink.whenFlushed { box.end() }
    }

    /// Current drawing of a page: live surface if loaded, otherwise from disk.
    func currentDrawing(for id: UUID) -> InkDrawing {
        if let o = overlays[id], o.isLoaded { return liveDrawing(of: o) }
        let disk = ink.loadSync(id) ?? InkDrawing()
        if let o = overlays[id] {
            let live = liveDrawing(of: o)
            if !live.isEmpty { return InkDrawing(strokes: disk.strokes + live.strokes) }
        }
        return disk
    }

    // MARK: - Undo

    func updateUndoState() {
        let u = sharedUndo.canUndo, r = sharedUndo.canRedo
        if u != canUndo { canUndo = u }
        if r != canRedo { canRedo = r }
    }

    func undo() {
        if sharedUndo.canUndo { sharedUndo.undo() }
        updateUndoState()
    }

    func redo() {
        if sharedUndo.canRedo { sharedUndo.redo() }
        updateUndoState()
    }

    // MARK: - Zoom crispness

    private func scaleDidChange() {
        let scale = pdfView.scaleFactor
        let s = 1 / max(scale, 0.05)
        for o in overlays.values {
            o.markerScale = s                              // cheap layout only, no ink re-render
            o.inkView?.displayScale = scale                // tiles re-render themselves at the new LOD
        }
        if overlays.values.contains(where: { $0.canvas != nil }) { scheduleInkZoomUpdate() }
        updateZoomState()
        floatingControlsMoved()
    }

    /// Re-renders ink at the new zoom only after the pinch/zoom has settled (never per frame).
    func scheduleInkZoomUpdate() {
        scaleTask?.cancel()
        scaleTask = Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled, let self else { return }
                if let sv = self.scrollView, sv.isZooming || sv.isZoomBouncing { continue }
                self.updateVisibleInkZoom()
                return
            }
        }
    }

    /// Fit-to-width scale: the resolution every cached / offscreen canvas falls back to.
    var fitInkZoom: CGFloat { max(0.5, min(pdfView.scaleFactorForSizeToFit, 2)) }

    /// High-res only for canvases on screen, within per-canvas (8 MP) and total (24 MP) budgets.
    func updateVisibleInkZoom() {
        let visible = overlays.values.filter { displayed.contains($0.pageID) && $0.canvas != nil }
        let perCanvasBudget = min(8_000_000, 24_000_000 / CGFloat(max(visible.count, 1)))
        for o in visible { applyCanvasScale(o, budget: perCanvasBudget) }
        for o in overlays.values where !displayed.contains(o.pageID) && o.canvas != nil {
            if abs(o.inkZoom - fitInkZoom) > 0.01 { o.inkZoom = min(o.inkZoom, fitInkZoom) }
        }
    }

    /// Zoom compensation: ink renders at z = PDF display scale (fit-to-width × user zoom),
    /// capped by `budget` backing pixels (beyond the cap a little softness is accepted).
    func applyCanvasScale(_ o: PageOverlayView, budget: CGFloat = 8_000_000) {
        let screen = container.window?.screen.scale ?? 2
        let size = o.bounds.size.width > 0 ? o.bounds.size : displayedSizeForOverlay(o)
        let area = max(size.width * size.height, 1)
        let cap = sqrt(budget / (area * screen * screen))
        let z = max(0.5, min(pdfView.scaleFactor, cap))
        if abs(o.inkZoom - z) / max(o.inkZoom, 0.01) > 0.02 { o.inkZoom = z }
    }

    private func displayedSizeForOverlay(_ o: PageOverlayView) -> CGSize {
        page(for: o.pageID).map(displayedSize) ?? CGSize(width: 612, height: 792)
    }


    // MARK: - Long press → insert space menu

    @objc func handleLongPress(_ g: UILongPressGestureRecognizer) {
        guard g.state == .began else { return }
        let pt = g.location(in: pdfView)
        guard let page = pdfView.page(for: pt, nearest: false), let id = pageID(for: page) else { return }
        let pp = pdfView.convert(pt, to: page)
        let box = page.bounds(for: .cropBox)
        let y = box.maxY - pp.y
        guard y >= 0, y <= box.height else { return }
        let win = pdfView.convert(pt, to: nil)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        spaceMenu = SpaceMenuRequest(pageID: id, overlayY: y,
                                     point: CGPoint(x: win.x - rootOriginInWindow.x, y: win.y - rootOriginInWindow.y),
                                     spaceID: space(at: y, on: id)?.id,
                                     canInsert: page.rotation % 360 == 0)
    }

    func longPressShouldBegin() -> Bool {
        if tools.tool == .aiLasso { return false }
        if TestMode.isUITest && tools.isDrawingTool { return false }   // finger draws under -uitest
        return true
    }
}

// MARK: - Delegates (nonisolated entry points hop to the main actor)

extension EditorController: PDFPageOverlayViewProvider {
    nonisolated func pdfView(_ view: PDFView, overlayViewFor page: PDFPage) -> UIView? {
        MainActor.assumeIsolated { self.overlayView(for: page) }
    }

    nonisolated func pdfView(_ pdfView: PDFView, willDisplayOverlayView overlayView: UIView, for page: PDFPage) {
        MainActor.assumeIsolated { self.overlayWillDisplay(overlayView) }
    }

    nonisolated func pdfView(_ pdfView: PDFView, willEndDisplayingOverlayView overlayView: UIView, for page: PDFPage) {
        MainActor.assumeIsolated { self.overlayDidEnd(overlayView) }
    }
}

extension EditorController: PKCanvasViewDelegate {
    nonisolated func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        MainActor.assumeIsolated { self.drawingDidChange(canvasView) }
    }

    nonisolated func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        MainActor.assumeIsolated { self.strokeDidEnd() }
    }
}

extension EditorController: UIGestureRecognizerDelegate {
    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                                       shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    nonisolated func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        MainActor.assumeIsolated {
            if gestureRecognizer === self.longPressRecognizer { return self.longPressShouldBegin() }
            if gestureRecognizer === self.gapTapRecognizer { return self.gapTapShouldBegin(gestureRecognizer) }
            if gestureRecognizer === self.undoTapRecognizer || gestureRecognizer === self.redoTapRecognizer {
                return self.multiFingerTapAllowed()
            }
            return true
        }
    }

    /// Palm contacts: large touches never count as an undo/redo tap.
    nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        MainActor.assumeIsolated {
            if gestureRecognizer === self.undoTapRecognizer || gestureRecognizer === self.redoTapRecognizer {
                return touch.majorRadius <= 30
            }
            return true
        }
    }
}

extension EditorController: UIPencilInteractionDelegate {
    /// iOS 17.0–17.4.
    nonisolated func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        MainActor.assumeIsolated { self.handlePencilTap() }
    }

    @available(iOS 17.5, *)
    nonisolated func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        MainActor.assumeIsolated { self.handlePencilTap() }
    }

    /// Apple Pencil Pro squeeze: toggles the eraser like double-tap (incl. auto-return), unless
    /// the user set the system squeeze action to "Ignore".
    @available(iOS 17.5, *)
    nonisolated func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        let location = squeeze.hoverPose?.location
        MainActor.assumeIsolated { self.handlePencilSqueeze(at: location) }
    }
}

extension EditorController: PDFDocumentDelegate {
    /// Async find callback; may arrive off the main thread, so hop explicitly.
    nonisolated func didMatchString(_ instance: PDFSelection) {
        DispatchQueue.main.async { self.addMatch(instance) }
    }
}
