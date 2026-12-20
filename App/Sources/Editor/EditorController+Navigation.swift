import SwiftUI
import UIKit
import PDFKit

// Phase A navigation: zoom / fit, search stepping, gap "+" page insertion with templates,
// bookmarks, page tone, two/three-finger undo/redo, undo toast, scrubber.

extension EditorController {

    // MARK: Zoom / fit

    func updateZoomState() {
        let fit = pdfView.scaleFactorForSizeToFit
        guard fit > 0 else { return }
        let rel = pdfView.scaleFactor / fit
        let percent = Int((rel * 100).rounded())
        if percent != zoomPercent { zoomPercent = percent }
        let atFit = abs(rel - 1) < 0.03
        if atFit != isAtFit { isAtFit = atFit }
    }

    /// Back to fit-to-width.
    func fitToWidth() {
        let fit = pdfView.scaleFactorForSizeToFit
        guard fit > 0 else { return }
        pdfView.scaleFactor = fit
        pdfView.autoScales = true
        updateZoomState()
    }

    // MARK: Search stepping

    func selectHit(_ index: Int) {
        guard searchResults.indices.contains(index) else { return }
        currentHitIndex = index
        reveal(searchResults[index])
    }

    /// Next / previous match across the whole document ("5 / 17 ⌃ ⌄").
    func stepHit(_ delta: Int) {
        guard !searchResults.isEmpty else { return }
        let n = searchResults.count
        let i = ((currentHitIndex ?? (delta > 0 ? -1 : 0)) + delta + n) % n
        selectHit(i)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    func endSearch() {
        clearSearchHighlights()
        searchResults = []
        currentHitIndex = nil
        if activeSidePanel == .search { activeSidePanel = nil }
    }

    // MARK: Toast

    func showToast(_ t: EditorToast) {
        toast = t
        toastTask?.cancel()
        toastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: t.undoable ? 4_000_000_000 : 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    /// Hides the toast at once (a menu or panel is opening over its area).
    func dismissToast() {
        toastTask?.cancel()
        toastTask = nil
        if toast != nil { toast = nil }
    }

    func undoFromToast() {
        toast = nil
        undo()
    }

    // MARK: Gestures

    func installNavigationGestures() {
        let undoTap = UITapGestureRecognizer(target: self, action: #selector(handleTwoFingerTap(_:)))
        undoTap.numberOfTouchesRequired = 2
        undoTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        undoTap.delegate = self
        undoTap.cancelsTouchesInView = false
        container.addGestureRecognizer(undoTap)

        let redoTap = UITapGestureRecognizer(target: self, action: #selector(handleThreeFingerTap(_:)))
        redoTap.numberOfTouchesRequired = 3
        redoTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        redoTap.delegate = self
        redoTap.cancelsTouchesInView = false
        container.addGestureRecognizer(redoTap)
        undoTap.require(toFail: redoTap)
        undoTapRecognizer = undoTap
        redoTapRecognizer = redoTap

        let gap = UITapGestureRecognizer(target: self, action: #selector(handleGapTap(_:)))
        gap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        gap.delegate = self
        gap.cancelsTouchesInView = false
        pdfView.addGestureRecognizer(gap)
        gapTapRecognizer = gap
    }

    /// No undo/redo taps while the Pencil writes (or just lifted): resting palms would otherwise
    /// abandon the current stroke.
    func multiFingerTapAllowed() -> Bool {
        if overlays.values.contains(where: { $0.inkView?.isInGesture == true }) { return false }
        return CACurrentMediaTime() - InkPageView.lastPencilActivity > 0.5
    }

    @objc func handleTwoFingerTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, sharedUndo.canUndo else { return }
        undo()
        showToast(.undone)
    }

    @objc func handleThreeFingerTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, sharedUndo.canRedo else { return }
        redo()
        showToast(.redone)
    }

    /// Gap between two pages, horizontally within the page column.
    private func gapTarget(at p: CGPoint) -> (after: Int, point: CGPoint)? {
        guard pdfView.page(for: p, nearest: false) == nil,
              let near = pdfView.page(for: p, nearest: true), let id = pageID(for: near),
              let idx = indexByID[id] else { return nil }
        let r = pdfView.convert(near.bounds(for: .cropBox), from: near)
        guard p.x >= r.minX, p.x <= r.maxX else { return nil }
        if p.y > r.maxY { return (idx, CGPoint(x: r.midX, y: r.maxY + Self.pageGap)) }
        if p.y < r.minY, idx > 0 { return (idx - 1, CGPoint(x: r.midX, y: r.minY - Self.pageGap)) }
        return nil
    }

    /// Space under a finger tap (page id, space id), if any.
    private func spaceTarget(at p: CGPoint) -> (UUID, UUID)? {
        guard let page = pdfView.page(for: p, nearest: false), let id = pageID(for: page),
              spacedLayout(for: id) != nil else { return nil }
        let pp = pdfView.convert(p, to: page)
        let y = page.bounds(for: .cropBox).maxY - pp.y
        guard let space = space(at: y, on: id) else { return nil }
        return (id, space.id)
    }

    func gapTapShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        let p = g.location(in: pdfView)
        return gapTarget(at: p) != nil || spaceTarget(at: p) != nil || activeSpace != nil
    }

    @objc func handleGapTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        let p = g.location(in: pdfView)
        if let (pid, sid) = spaceTarget(at: p) {
            activateSpace(pageID: pid, spaceID: sid)
            return
        }
        activeSpace = nil
        guard let t = gapTarget(at: p) else { return }
        let win = pdfView.convert(t.point, to: nil)
        gapPlus = GapPlusRequest(afterIndex: t.after,
                                 point: CGPoint(x: win.x - rootOriginInWindow.x, y: win.y - rootOriginInWindow.y))
    }

    // MARK: Pages with templates

    /// Inserts a blank page with `template` after page `index` (same size as that page).
    func insertPage(after index: Int, template: PaperStyle) {
        gapPlus = nil
        spaceMenu = nil
        guard index >= 0, index < pages.count, index < meta.pages.count else { return }
        let size = displayedSize(pages[index])
        let ref = PageRef(id: UUID(), kind: .blank(width: Double(size.width), height: Double(size.height)))
        var styles = meta.pageStyles ?? [:]
        styles[ref.id.uuidString] = template.rawValue
        meta.pageStyles = styles
        EditorPrefs.shared.lastTemplate = template
        replacePages((index + 1)..<(index + 1), with: [ref])
        persistMeta()
        DispatchQueue.main.async { [weak self] in self?.revealInsertedPage(at: index + 1) }
    }

    /// Shows a freshly inserted page at fit-to-width (not at the previous page's zoom / offset)
    /// and confirms it with a short "Page N added" cue.
    func revealInsertedPage(at index: Int) {
        guard index >= 0, index < pages.count else { return }
        fitToWidth()
        pdfView.layoutDocumentView()
        goToPage(index)
        showToast(.pageAdded(index + 1))
        DispatchQueue.main.async { [weak self] in self?.ensureVisibleOverlays() }
    }

    // MARK: Bookmarks

    var isCurrentPageBookmarked: Bool {
        guard let id = currentPageID else { return false }
        return extras.bookmarks.contains(id)
    }

    func toggleBookmark() {
        guard let id = currentPageID else { return }
        if extras.bookmarks.contains(id) { extras.bookmarks.remove(id) } else { extras.bookmarks.insert(id) }
        extras.save(for: notebookID)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    // MARK: Page tone

    /// The tone is drawn by the pages themselves (TonedPDFPage / BlankPaperPage) inside
    /// PDFKit's tile rendering; re-attach the document so every visible tile is redrawn,
    /// keeping zoom and scroll position.
    /// Dark PDF is only offered (and applied) for notebooks made of our own blank pages.
    var hasPDFPages: Bool {
        meta.pages.contains { if case .blank = $0.kind { return false } else { return true } }
    }

    /// The tone actually used: "Dark" falls back to "Original" when the notebook has PDF pages.
    var effectivePageTone: EditorPrefs.PageTone {
        let t = EditorPrefs.shared.pageTone
        return t == .dark && hasPDFPages ? .original : t
    }

    func applyPageTone() {
        let tone = effectivePageTone
        guard PageToneState.shared.tone != tone else { return }
        PageToneState.shared.tone = tone
        for o in overlays.values { o.inkView?.darkPage = tone == .dark }
        reattachDocument()
    }

    // MARK: Scrubber

    /// Jumps to the page at `fraction` (0…1) of the document; returns the page index.
    @discardableResult
    func scrub(to fraction: CGFloat) -> Int {
        guard pageCount > 0 else { return 0 }
        let i = min(pageCount - 1, max(0, Int((fraction * CGFloat(pageCount - 1)).rounded())))
        if i != currentIndex {
            goToPage(i)
            UISelectionFeedbackGenerator().selectionChanged()
        }
        return i
    }
}
