import SwiftUI
import UIKit
import PDFKit

// Phase B: lasso action strip (copy / cut / duplicate / colour / delete / paste / Ask AI /
// Save to Pocket), cross-page moves, text-line snapping, solution-space controls.

extension EditorController {

    // MARK: Lasso selection

    func selectionChanged(on view: InkPageView, rect: CGRect?) {
        guard let rect else {
            if lassoSelection?.pageID == view.pageID { lassoSelection = nil; floating.lassoRect = nil }
            return
        }
        lassoSelection = LassoSelection(pageID: view.pageID, pageRect: rect)
        floating.lassoRect = rectOnScreen(pageID: view.pageID, region: rect)
    }

    /// Scroll/zoom: hide the controls and update their geometry once movement settles
    /// (never per frame — that would re-render SwiftUI at 120 Hz).
    func floatingControlsMoved() {
        guard lassoSelection != nil || activeSpace != nil else { return }
        if !floating.isMoving { floating.isMoving = true }
        guard floatingSettleTask == nil else { return }
        floatingSettleTask = Task { @MainActor [weak self] in
            while true {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard let self else { return }
                if CACurrentMediaTime() - self.lastScrollTime > 0.15,
                   !(self.scrollView?.isZooming ?? false) {
                    self.floatingSettleTask = nil
                    self.repositionFloatingControls()
                    self.floating.isMoving = false
                    return
                }
            }
        }
    }

    func repositionFloatingControls() {
        if let sel = lassoSelection {
            let r = rectOnScreen(pageID: sel.pageID, region: sel.pageRect)
            if r != floating.lassoRect { floating.lassoRect = r }
        }
        if let a = activeSpace { refreshActiveSpace(pageID: a.pageID, spaceID: a.spaceID) }
    }

    private var selectionView: InkPageView? {
        guard let id = lassoSelection?.pageID else { return nil }
        return overlays[id]?.inkView
    }

    func lassoCopy() { selectionView?.copySelection() }
    func lassoCut() { selectionView?.cutSelection() }
    func lassoDuplicate() { selectionView?.duplicateSelection() }
    func lassoDelete() { selectionView?.deleteSelection() }
    func lassoRecolor(_ c: UIColor) { selectionView?.recolorSelection(c) }

    var canPaste: Bool { InkClipboard.shared.hasStrokes }

    /// Pastes onto the page with the selection (next to it), else the centre of the current page.
    func lassoPaste() {
        if let v = selectionView, let sel = lassoSelection {
            v.paste(at: CGPoint(x: sel.pageRect.midX + 24, y: sel.pageRect.midY + 24))
        } else if let id = currentPageID, let v = overlays[id]?.inkView {
            v.paste(at: CGPoint(x: v.bounds.midX, y: v.bounds.midY))
        }
    }

    /// Hands the selection to the AI (same as an AI lasso over that area).
    func lassoAskAI() {
        guard let sel = lassoSelection, let v = selectionView else { return }
        let size = page(for: sel.pageID).map(displayedSize) ?? v.bounds.size
        let region = sel.pageRect.insetBy(dx: -8, dy: -8).intersection(CGRect(origin: .zero, size: size))
        ai?.didSelect(pageID: sel.pageID, region: region, outline: v.selectionOutlinePath)
        v.clearSelection()
    }

    /// Renders the selection area (page + ink) at 2× and saves it to Pocket.
    func lassoSaveToPocket() {
        guard let sel = lassoSelection, let page = page(for: sel.pageID),
              let full = renderPage(sel.pageID, scale: 2), let cg = full.cgImage else { return }
        let size = displayedSize(page)
        let s = CGFloat(cg.width) / max(size.width, 1)
        let r = sel.pageRect.insetBy(dx: -8, dy: -8).intersection(CGRect(origin: .zero, size: size))
        let px = CGRect(x: r.minX * s, y: r.minY * s, width: r.width * s, height: r.height * s).integral
        guard let crop = cg.cropping(to: px) else { return }
        _ = PocketStore.shared.add(image: UIImage(cgImage: crop, scale: 2, orientation: .up), title: nil)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        showToast(.savedToPocket)
    }

    // MARK: Cross-page move

    /// Moves strokes dragged off `from` onto the page under the finger (one undo step).
    func moveStrokes(_ strokes: [InkStroke], from source: InkPageView, finger: CGPoint) -> Bool {
        let inPDF = source.convert(finger, to: pdfView)
        guard let target = pdfView.page(for: inPDF, nearest: false), let targetID = pageID(for: target),
              targetID != source.pageID, let dest = overlays[targetID]?.inkView, dest.isInputReady else { return false }
        // Same zoom on both pages: the offset between their overlay origins converts coordinates.
        let originInSource = dest.convert(CGPoint.zero, to: source)
        let d = InkVec(-Double(originInSource.x), -Double(originInSource.y))
        let moved = strokes.map { $0.translated(by: d) }
        let sourceOld = source.drawing
        let gone = Set(strokes.map(\.id))
        let sourceNew = InkDrawing(strokes: sourceOld.strokes.filter { !gone.contains($0.id) })
        let (destOld, destNew) = dest.receiveStrokes(moved)
        registerMoveUndo(sourceID: source.pageID, sourceOld: sourceOld, sourceNew: sourceNew,
                         destID: targetID, destOld: destOld, destNew: destNew)
        for id in [source.pageID, targetID] { dirty.insert(id); thumbnails.invalidate(id) }
        scheduleSave()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        return true
    }

    /// Undo for a cross-page move, on page ids (works whether or not the pages' ink views are
    /// still alive); refuses stale snapshots.
    private func registerMoveUndo(sourceID: UUID, sourceOld: InkDrawing, sourceNew: InkDrawing,
                                  destID: UUID, destOld: InkDrawing, destNew: InkDrawing) {
        sharedUndo.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                guard target.currentDrawing(for: sourceID).structurallyMatches(sourceNew),
                      target.currentDrawing(for: destID).structurallyMatches(destNew) else {
                    target.showToast(.cantUndo)
                    return
                }
                target.registerMoveUndo(sourceID: sourceID, sourceOld: sourceNew, sourceNew: sourceOld,
                                        destID: destID, destOld: destNew, destNew: destOld)
                target.setPageDrawing(sourceID, sourceOld)
                target.setPageDrawing(destID, destOld)
            }
        }
        updateUndoState()
    }

    /// Replaces a page's ink: live view if loaded, else the stored file.
    func setPageDrawing(_ id: UUID, _ d: InkDrawing) {
        if let v = overlays[id]?.inkView, overlays[id]?.isLoaded == true {
            v.setDrawing(d, invalidate: nil)
            dirty.insert(id)
            scheduleSave()
        } else {
            ink.write(d, for: id)
            dirty.remove(id)
        }
        thumbnails.invalidate(id)
    }

    // MARK: Text lines (highlighter snap, solution-space snap)

    /// Text lines intersecting `rect` (overlay coordinates) as (minY, maxY), top to bottom.
    func textLines(in rect: CGRect, on pageID: UUID) -> [(CGFloat, CGFloat)] {
        guard let page = page(for: pageID), page.rotation % 360 == 0,
              let sel = page.selection(for: pageRect(fromOverlay: rect, page: page)) else { return [] }
        var out: [(CGFloat, CGFloat)] = []
        for line in sel.selectionsByLine() {
            let r = overlayRect(fromPage: line.bounds(for: page), page: page)
            guard r.height > 2, r.height < 80 else { continue }
            out.append((r.minY, r.maxY))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    /// Text line best overlapping a highlighter stroke's rect.
    func textLine(near rect: CGRect, on pageID: UUID) -> (CGFloat, CGFloat)? {
        let lines = textLines(in: rect.insetBy(dx: 0, dy: -10), on: pageID)
        return lines.min { abs(($0.0 + $0.1) / 2 - rect.midY) < abs(($1.0 + $1.1) / 2 - rect.midY) }
    }

    /// Nearest gap between two text lines to `y` (within 40 pt); y itself for scanned pages.
    func snappedSpaceLine(_ y: CGFloat, on pageID: UUID, pageWidth: CGFloat) -> CGFloat {
        let band = CGRect(x: 0, y: y - 60, width: pageWidth, height: 120)
        let lines = textLines(in: band, on: pageID)
        guard !lines.isEmpty else { return y }
        var candidates: [CGFloat] = []
        for (i, l) in lines.enumerated() {
            candidates.append(l.0 - 2)
            if i + 1 < lines.count, lines[i + 1].0 > l.1 { candidates.append((l.1 + lines[i + 1].0) / 2) } else { candidates.append(l.1 + 2) }
        }
        // Never cut through a line: drop candidates that fall inside one.
        let ok = candidates.filter { c in !lines.contains { c > $0.0 + 1 && c < $0.1 - 1 } }
        guard let best = ok.min(by: { abs($0 - y) < abs($1 - y) }), abs(best - y) <= 40 else { return y }
        return best
    }

    // MARK: Solution space controls

    func activateSpace(pageID: UUID, spaceID: UUID) {
        refreshActiveSpace(pageID: pageID, spaceID: spaceID)
    }

    func refreshActiveSpace(pageID: UUID, spaceID: UUID) {
        guard let layout = spacedLayout(for: pageID),
              let item = layout.spaceRects.first(where: { $0.space.id == spaceID }),
              let root = rectOnScreen(pageID: pageID, region: item.rect) else {
            if activeSpace != nil { activeSpace = nil; floating.spaceRect = nil }      // scrolled away or removed
            return
        }
        let scale = root.width / max(item.rect.width, 1)
        let paper = PaperStyle(rawValue: item.space.paper ?? "") ?? .dotted
        let new = ActiveSpace(pageID: pageID, spaceID: spaceID, height: CGFloat(item.space.height), paper: paper)
        if new != activeSpace { activeSpace = new }
        if floating.spaceRect != root { floating.spaceRect = root }
        if floating.spaceScale != scale { floating.spaceScale = scale }
    }

    /// Changes one inserted space (height and/or paper) as an undoable page edit.
    func updateSpace(pageID: UUID, spaceID: UUID, height: CGFloat? = nil, paper: PaperStyle? = nil) {
        guard let idx = indexByID[pageID], idx < meta.pages.count,
              case .pdfSpaced(let index, let crop, var spaces) = meta.pages[idx].kind,
              let j = spaces.firstIndex(where: { $0.id == spaceID }),
              let layout = spacedLayout(for: pageID),
              let rect = layout.spaceRects.first(where: { $0.space.id == spaceID })?.rect else { return }
        saveAllInk()
        let ref = meta.pages[idx]
        let oldDrawing = currentDrawing(for: pageID)
        var newDrawing = oldDrawing
        if let height {
            let h = min(1200, max(80, (height / 24).rounded() * 24))     // 24 pt grid, 80–1200
            let dy = h - CGFloat(spaces[j].height)
            guard abs(dy) > 0.5 || paper != nil else { return }
            spaces[j].height = Double(h)
            // Ink below the space moves with its bottom edge; ink that would fall outside the
            // shrunk space is kept (moves up with it).
            newDrawing = oldDrawing.shiftStrokes(below: Double(rect.maxY), by: Double(dy))
        }
        if let paper { spaces[j].paper = paper.rawValue }
        applyPageEdit(pageID, kind: .pdfSpaced(index: index, crop: crop, spaces: spaces), drawing: newDrawing,
                      undoKind: ref.kind, undoDrawing: oldDrawing,
                      actionName: String(localized: "Resize space", table: "Editor"))
        DispatchQueue.main.async { [weak self] in self?.refreshActiveSpace(pageID: pageID, spaceID: spaceID) }
    }
}
