import SwiftUI
import UIKit
import PDFKit
import PencilKit

// MARK: - Insert solution space / blank pages

extension EditorController {

    /// Inserts a blank A4-ratio page (same width) after the given page.
    func insertBlankPage(after pageID: UUID?) {
        spaceMenu = nil
        let idx = pageID.flatMap { indexByID[$0] } ?? currentIndex
        guard idx >= 0, idx < meta.pages.count, idx < pages.count else { return }
        let w = displayedSize(pages[idx]).width
        let ref = PageRef(id: UUID(), kind: .blank(width: Double(w), height: Double(w * 297 / 210)))
        // Copy the paper of the page it follows (blank page), else the notebook default.
        var styles = meta.pageStyles ?? [:]
        let prev = meta.pages[idx]
        if case .blank = prev.kind { styles[ref.id.uuidString] = PaperStyle.of(pageID: prev.id, meta: meta, extras: extras).rawValue }
        meta.pageStyles = styles.isEmpty ? meta.pageStyles : styles
        replacePages((idx + 1)..<(idx + 1), with: [ref])
        persistMeta()
        DispatchQueue.main.async { [weak self] in self?.revealInsertedPage(at: idx + 1) }
    }

    func insertBlankPageAfterCurrent() {
        insertBlankPage(after: pages.indices.contains(currentIndex) ? pageID(for: pages[currentIndex]) : nil)
    }
}

// MARK: - Search

extension EditorController {

    func search(_ query: String) {
        cancelSearch()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchResults = []
        currentHitIndex = nil
        guard q.count >= 2, let doc = pdfView.document else {
            pdfView.highlightedSelections = nil
            return
        }
        isSearching = true
        doc.beginFindString(q, withOptions: [.caseInsensitive, .diacriticInsensitive])
    }

    func cancelSearch() {
        if let doc = pdfView.document, doc.isFinding { doc.cancelFindString() }
        pendingHits.removeAll()
        isSearching = false
    }

    func addMatch(_ selection: PDFSelection) {
        guard isSearching, let page = selection.pages.first, let id = pageID(for: page), let index = indexByID[id] else { return }
        // Cropped bands share the original page's text: keep only matches inside the visible band.
        let crop = page.bounds(for: .cropBox)
        guard selection.bounds(for: page).intersects(crop) else { return }
        guard searchResults.count + pendingHits.count < 500 else {
            pdfView.document?.cancelFindString()
            return
        }
        var snippet = selection.string ?? ""
        if let ext = selection.copy() as? PDFSelection {
            ext.extend(atStart: 40)
            ext.extend(atEnd: 60)
            snippet = ext.string ?? snippet
        }
        snippet = snippet.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        selection.color = UIColor.systemYellow.withAlphaComponent(0.55)
        pendingHits.append(SearchHit(pageID: id, pageIndex: index, snippet: snippet, selection: selection))
        if !hitFlushScheduled {
            hitFlushScheduled = true
            DispatchQueue.main.async { [weak self] in self?.flushHits() }
        }
    }

    private func flushHits() {
        hitFlushScheduled = false
        guard !pendingHits.isEmpty else { return }
        searchResults.append(contentsOf: pendingHits)
        pendingHits.removeAll()
        pdfView.highlightedSelections = searchResults.map(\.selection)
    }

    func finishSearch() {
        flushHits()
        isSearching = false
    }

    func reveal(_ hit: SearchHit) {
        pdfView.go(to: hit.selection)
        pdfView.setCurrentSelection(hit.selection, animate: true)
        DispatchQueue.main.async { [weak self] in self?.pageDidChange() }
    }

    func clearSearchHighlights() {
        cancelSearch()
        pdfView.highlightedSelections = nil
        pdfView.clearSelection()
    }
}

// MARK: - AI

extension EditorController: AIPageProvider {

    var currentPageID: UUID? {
        guard let p = pdfView.currentPage else { return nil }
        return pageID(for: p)
    }

    func pageNumber(of pageID: UUID) -> Int? {
        indexByID[pageID].map { $0 + 1 }
    }

    func pageSize(of pageID: UUID) -> CGSize? {
        page(for: pageID).map(displayedSize)
    }

    /// Displayed (overlay) size of a page: crop box, with width/height swapped for 90°/270° rotation.
    func displayedSize(_ page: PDFPage) -> CGSize {
        let b = page.bounds(for: .cropBox).size
        return (page.rotation % 180 != 0) ? CGSize(width: b.height, height: b.width) : b
    }

    func renderPage(_ pageID: UUID, scale: CGFloat) -> UIImage? {
        guard let page = self.page(for: pageID) else { return nil }
        let size = displayedSize(page)
        guard size.width > 0, size.height > 0 else { return nil }
        // Render only at the requested scale, capped at ~12 MP so a huge page never stalls the UI.
        // (The AI module derives the scale from the returned image width.)
        let maxPixels: CGFloat = 12_000_000
        let s = min(max(scale, 0.1), sqrt(maxPixels / (size.width * size.height)))
        let px = CGSize(width: max((size.width * s).rounded(), 1), height: max((size.height * s).rounded(), 1))
        let base = PageToneState.withoutTone { page.thumbnail(of: px, for: .cropBox) }   // untoned
        let drawing = currentDrawing(for: pageID)
        guard !drawing.isEmpty else { return base }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: px, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: px))
            base.draw(in: CGRect(origin: .zero, size: px))
            // Vector ink straight into the same context (multiply highlighter over the page).
            ctx.cgContext.scaleBy(x: px.width / size.width, y: px.height / size.height)
            InkRenderer.draw(drawing, in: ctx.cgContext)
        }
    }

    func pageText(_ pageID: UUID) -> String? {
        guard let page = self.page(for: pageID) else { return nil }
        guard let text = page.string else { return nil }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    var documentInfo: String {
        "\(title) — \(pageCount) pages"
    }

    func rectOnScreen(pageID: UUID, region: CGRect) -> CGRect? {
        guard let page = self.page(for: pageID), pdfView.window != nil else { return nil }
        let pr = pageRect(fromOverlay: region, page: page)
        let vr = pdfView.convert(pr, from: page)
        guard vr.intersects(pdfView.bounds) else { return nil }
        let wr = pdfView.convert(vr, to: nil)
        return wr.offsetBy(dx: -rootOriginInWindow.x, dy: -rootOriginInWindow.y)
    }

    func reveal(pageID: UUID, region: CGRect?) {
        guard let page = self.page(for: pageID) else { return }
        guard let region else {
            pdfView.go(to: page)
            pageDidChange()
            return
        }
        let padded = region.insetBy(dx: -24, dy: -80)
        pdfView.go(to: pageRect(fromOverlay: padded, page: page), on: page)
        pageDidChange()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            self?.overlays[pageID]?.flash(region: region)
        }
    }

    // Coordinate helpers: overlay space (origin top-left of crop box) <-> PDF page space (origin bottom-left).

    func pageRect(fromOverlay r: CGRect, page: PDFPage) -> CGRect {
        let b = page.bounds(for: .cropBox)
        return CGRect(x: b.minX + r.minX, y: b.maxY - r.maxY, width: r.width, height: r.height)
    }

    func overlayRect(fromPage r: CGRect, page: PDFPage) -> CGRect {
        let b = page.bounds(for: .cropBox)
        return CGRect(x: r.minX - b.minX, y: b.maxY - r.maxY, width: r.width, height: r.height)
    }

    // MARK: AI lasso

    func updateLassoView() {
        if tools.tool == .aiLasso {
            guard container.lassoView == nil else { return }
            let v = AILassoView(frame: container.bounds)
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            v.accessibilityIdentifier = "aiLassoView"
            v.onComplete = { [weak self, weak v] path in
                guard let self, let v else { return }
                self.lassoCompleted(path, in: v)
            }
            container.addSubview(v)
            container.lassoView = v
        } else if let v = container.lassoView {
            v.removeFromSuperview()
            container.lassoView = nil
        }
    }

    private func lassoCompleted(_ path: CGPath, in view: UIView) {
        defer {
            // Leave the lasso view's touch handling before removing it.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.tools.tool == .aiLasso else { return }
                self.tools.returnToPrevious()
            }
        }
        let bbox = path.boundingBox
        guard !bbox.isNull, bbox.width > 4, bbox.height > 4 else { return }
        let r = view.convert(bbox, to: pdfView)
        guard let page = pdfView.page(for: CGPoint(x: r.midX, y: r.midY), nearest: true),
              let id = pageID(for: page) else { return }
        let pr = pdfView.convert(r, to: page)
        let size = displayedSize(page)
        let region = overlayRect(fromPage: pr, page: page)
            .intersection(CGRect(origin: .zero, size: size))
        guard !region.isNull, region.width > 2, region.height > 2 else { return }
        let outline = overlayPath(fromLassoPath: path, in: view, page: page)
        ai?.didSelect(pageID: id, region: region, outline: outline)
    }

    /// Converts a path in the lasso view's coordinates to page overlay coordinates (point by point).
    private func overlayPath(fromLassoPath path: CGPath, in view: UIView, page: PDFPage) -> CGPath {
        let b = page.bounds(for: .cropBox)
        let convert: (CGPoint) -> CGPoint = { [pdfView] p in
            let pp = pdfView.convert(view.convert(p, to: pdfView), to: page)
            return CGPoint(x: pp.x - b.minX, y: b.maxY - pp.y)
        }
        let out = CGMutablePath()
        path.applyWithBlock { element in
            let e = element.pointee
            switch e.type {
            case .moveToPoint:
                out.move(to: convert(e.points[0]))
            case .addLineToPoint:
                out.addLine(to: convert(e.points[0]))
            case .addQuadCurveToPoint:
                out.addQuadCurve(to: convert(e.points[1]), control: convert(e.points[0]))
            case .addCurveToPoint:
                out.addCurve(to: convert(e.points[2]), control1: convert(e.points[0]), control2: convert(e.points[1]))
            case .closeSubpath:
                out.closeSubpath()
            @unknown default:
                break
            }
        }
        if !out.isEmpty { out.closeSubpath() }
        return out.copy() ?? out
    }

    func requestFullPageAI() {
        guard let id = currentPageID else { return }
        ai?.didRequestFullPage(pageID: id)
    }

    // MARK: Margin markers

    func scheduleMarkerRefresh() {
        guard markerTask == nil else { return }
        markerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self else { return }
            self.markerTask = nil
            for o in self.overlays.values { self.refreshMarkers(on: o) }
        }
    }

    func refreshMarkers(on o: PageOverlayView) {
        o.setThreads(ai?.threads(on: o.pageID) ?? [])
    }

    func hasThreads(_ pageID: UUID) -> Bool {
        !(ai?.threads(on: pageID).isEmpty ?? true)
    }
}

// MARK: - Settings presentation

extension EditorController {
    /// Presents `SettingsView` full screen from the topmost view controller. Its own Done calls
    /// `dismiss()`, which closes exactly this hosting controller; the editor underneath is
    /// untouched (same page and zoom). UIKit presentation is used because a SwiftUI
    /// `fullScreenCover` nested in the editor's own cover was dropped while the More menu was
    /// still dismissing (UIKit "presentation already in progress").
    func presentSettings() {
        attemptPresentSettings(retries: 12)
    }

    private func attemptPresentSettings(retries: Int) {
        guard let root = container.window?.rootViewController else { return }
        var top = root
        while let p = top.presentedViewController, !p.isBeingDismissed { top = p }
        let busy = top.isBeingPresented || top.isBeingDismissed || top.presentedViewController != nil
            || top.transitionCoordinator != nil
        if busy {
            guard retries > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.attemptPresentSettings(retries: retries - 1)
            }
            return
        }
        if top is SettingsHostingController { return }
        let host = SettingsHostingController(rootView: SettingsView())
        host.modalPresentationStyle = .overFullScreen   // keeps the editor (and its AI layer) in the hierarchy
        top.present(host, animated: true)
    }
}

/// Marker type so a second tap never stacks another Settings screen.
final class SettingsHostingController: UIHostingController<SettingsView> {}
