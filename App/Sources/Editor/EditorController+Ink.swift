import SwiftUI
import UIKit
import PDFKit
import PencilKit

// MARK: - Native ink: commits, undo, classic toggle, stress seeding

extension EditorController {

    /// A native page surface committed an edit: save (debounced) and register undo.
    func inkCommitted(_ view: InkPageView, old: InkDrawing, new: InkDrawing) {
        markInkChanged(view.pageID)
        registerInkUndo(view, restore: old, redo: new)
        if new.pointCount < old.pointCount { showToast(.erased) }   // erase / delete: offer Undo
    }

    private func markInkChanged(_ id: UUID) {
        dirty.insert(id)
        thumbnails.invalidate(id)
        scheduleSave()
    }

    /// Per-page drawing snapshots on the shared undo stack (target = the page surface, so its
    /// actions are dropped together with it).
    func registerInkUndo(_ view: InkPageView, restore old: InkDrawing, redo new: InkDrawing) {
        sharedUndo.registerUndo(withTarget: view) { [weak self] v in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.registerInkUndo(v, restore: new, redo: old)
                v.setDrawing(old, invalidate: old.bounds.cgRect.union(new.bounds.cgRect))
                self.markInkChanged(v.pageID)
            }
        }
        updateUndoState()
    }

    /// Called when `AppSettings.useClassicInk` changes (editor menu or Settings): everything is
    /// saved (each surface writes its own format → `.ink`) and the document is rebuilt so every
    /// visible page gets the other surface. No data is converted destructively.
    func inkModeDidChange() {
        let wantClassic = AppSettings.shared.useClassicInk
        guard overlays.values.contains(where: { ($0.canvas != nil) != wantClassic }) else { return }
        saveAllAndFlush()
        rebuildDocument(preserveScroll: true)
    }

    /// `-uitest -seedHeavyInk`: ≥ 30 pages, 300 strokes each (written directly as `.ink`).
    func seedHeavyInkForStressTest() {
        while meta.pages.count < 30 {
            meta.pages.append(PageRef(id: UUID(), kind: .blank(width: 612, height: 792)))
        }
        persistMeta()
        let colors = Theme.Ink.pens.map { InkColor($0) }
        for (pi, ref) in meta.pages.prefix(30).enumerated() {
            var strokes: [InkStroke] = []
            strokes.reserveCapacity(300)
            for k in 0..<300 {
                let y0 = 30 + Double(k % 60) * 12
                let x0 = 30 + Double(k / 60) * 110
                var pts: [InkPoint] = []
                for i in 0..<40 {
                    let t = Double(i) / 39
                    pts.append(InkPoint(x: x0 + t * 100, y: y0 + sin(t * 9 + Double(pi + k)) * 4,
                                        pressure: 0.35 + 0.3 * sin(t * 3), time: t * 0.4))
                }
                strokes.append(InkStroke(tool: .pen, color: colors[k % colors.count], width: 2.2, points: pts))
            }
            ink.write(InkDrawing(strokes: strokes), for: ref.id)
        }
        ink.flush()
    }
}

// MARK: - Solution space (one continuous page)

extension EditorController {

    func spacedLayout(for pageID: UUID) -> SpacedLayout? {
        guard let i = indexByID[pageID], i < pages.count, i < meta.pages.count,
              case .pdfSpaced = meta.pages[i].kind,
              let layout = SpacedPDFPage.layout(for: pages[i]) else { return nil }
        return layout
    }

    func space(at overlayY: CGFloat, on pageID: UUID) -> InsertedSpace? {
        spacedLayout(for: pageID)?.space(atDest: overlayY)
    }

    func applySpaceDecor(to o: PageOverlayView) {
        guard let layout = spacedLayout(for: o.pageID) else {
            o.setSolutionSpaces([], fresh: nil)
            return
        }
        let rects = layout.spaceRects
        var fresh: CGRect?
        if let f = rects.first(where: { freshSpaceIDs.contains($0.space.id) }) {
            fresh = f.rect
            freshSpaceIDs.remove(f.space.id)
        }
        o.setSolutionSpaces(rects.map(\.rect), fresh: fresh)
    }

    /// Inserts blank space at the pressed line: the page grows, content and ink below move down.
    func insertSpace(_ size: SpaceSize, at request: SpaceMenuRequest) {
        spaceMenu = nil
        guard request.canInsert, request.spaceID == nil,
              let idx = indexByID[request.pageID], idx < pages.count, idx < meta.pages.count,
              pages[idx].rotation % 360 == 0 else { return }
        saveAllInk()
        let ref = meta.pages[idx]
        let oldDrawing = currentDrawing(for: ref.id)
        let height = displayedSize(pages[idx]).height
        // Snap to the nearest gap between text lines so a line is never cut in half.
        let pageWidth = displayedSize(pages[idx]).width
        let y = min(max(snappedSpaceLine(request.overlayY, on: request.pageID, pageWidth: pageWidth), 0), height)
        let h = size.height
        let newKind: PageRef.Kind
        var spaceID: UUID?

        switch ref.kind {
        case .pdf(let index, let crop):
            let s = InsertedSpace(id: UUID(), y: Double(y), height: Double(h))
            spaceID = s.id
            newKind = .pdfSpaced(index: index, crop: crop, spaces: [s])
        case .pdfSpaced(let index, let crop, var spaces):
            guard let layout = spacedLayout(for: ref.id) else { return }
            if let existing = layout.space(atDest: y), let j = spaces.firstIndex(where: { $0.id == existing.id }) {
                spaces[j].height += Double(h)                // pressed inside a space: make it taller
                spaceID = existing.id
            } else if let baseY = layout.baseY(forDest: y) {
                let s = InsertedSpace(id: UUID(), y: Double(baseY), height: Double(h))
                spaces.append(s)
                spaceID = s.id
            } else { return }
            newKind = .pdfSpaced(index: index, crop: crop, spaces: spaces)
        case .blank(let w, let bh):
            newKind = .blank(width: w, height: bh + Double(h))   // blank paper: just grow
        }

        let newDrawing = oldDrawing.shiftStrokes(below: Double(y), by: Double(h))
        if let spaceID { freshSpaceIDs.insert(spaceID) }
        applyPageEdit(ref.id, kind: newKind, drawing: newDrawing,
                      undoKind: ref.kind, undoDrawing: oldDrawing,
                      actionName: String(localized: "Insert space", table: "Editor"))
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if let spaceID {
            let pid = ref.id
            DispatchQueue.main.async { [weak self] in self?.activateSpace(pageID: pid, spaceID: spaceID) }
        }
    }

    /// Long-press "Remove space": asks first if the space contains ink.
    func requestRemoveSpace(_ request: SpaceMenuRequest) {
        spaceMenu = nil
        guard let id = request.spaceID, let layout = spacedLayout(for: request.pageID),
              let rect = layout.spaceRects.first(where: { $0.space.id == id })?.rect else { return }
        saveAllInk()
        let drawing = currentDrawing(for: request.pageID)
        if drawing.strokeCount(withMidYIn: Double(rect.minY)...Double(rect.maxY)) > 0 {
            pendingSpaceRemoval = request
        } else {
            removeSpace(request)
        }
    }

    /// Removes a space: ink inside it is deleted, ink below moves back up. Undoable.
    func removeSpace(_ request: SpaceMenuRequest) {
        pendingSpaceRemoval = nil
        guard let spaceID = request.spaceID, let idx = indexByID[request.pageID], idx < meta.pages.count,
              case .pdfSpaced(let index, let crop, let spaces) = meta.pages[idx].kind,
              let layout = spacedLayout(for: request.pageID),
              let rect = layout.spaceRects.first(where: { $0.space.id == spaceID })?.rect else { return }
        saveAllInk()
        let ref = meta.pages[idx]
        let oldDrawing = currentDrawing(for: ref.id)
        let remaining = spaces.filter { $0.id != spaceID }
        let newKind: PageRef.Kind = remaining.isEmpty
            ? .pdf(index: index, crop: crop)
            : .pdfSpaced(index: index, crop: crop, spaces: remaining)
        let newDrawing = oldDrawing.shiftStrokes(below: Double(rect.maxY), by: -Double(rect.height),
                                                 removingBetween: Double(rect.minY)...Double(rect.maxY))
        applyPageEdit(ref.id, kind: newKind, drawing: newDrawing,
                      undoKind: ref.kind, undoDrawing: oldDrawing,
                      actionName: String(localized: "Remove space", table: "Editor"))
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        showToast(.spaceRemoved)
    }

    /// Replaces one page's kind + ink in place (same page id, so AI threads stay anchored)
    /// and registers the inverse on the shared undo stack (⌘Z / undo button).
    func applyPageEdit(_ id: UUID, kind: PageRef.Kind, drawing: InkDrawing,
                       undoKind: PageRef.Kind, undoDrawing: InkDrawing, actionName: String) {
        guard let idx = indexByID[id], idx < meta.pages.count else { return }
        dropOverlay(id)                       // the canvas is recreated for the new page size
        dirty.remove(id)
        ink.write(drawing, for: id)
        ink.flush()                           // ink on disk before meta points at the new layout
        replacePages(idx..<(idx + 1), with: [PageRef(id: id, kind: kind)], recreate: [id])
        persistMeta()
        sharedUndo.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                // The page's ink must still be what this edit produced; if strokes were drawn or
                // changed since (e.g. after its ink view was released), a snapshot would wipe them.
                guard target.currentDrawing(for: id).structurallyMatches(drawing) else {
                    target.showToast(.cantUndo)
                    return
                }
                target.applyPageEdit(id, kind: undoKind, drawing: undoDrawing,
                                     undoKind: kind, undoDrawing: drawing, actionName: actionName)
            }
        }
        sharedUndo.setActionName(actionName)
        updateUndoState()
    }
}
