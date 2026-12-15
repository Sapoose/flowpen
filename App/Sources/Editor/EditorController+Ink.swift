import SwiftUI
import UIKit
import PDFKit
import PencilKit

/// State of one whole-stroke eraser drag (strokes are previewed at 30% and removed on lift).
struct StrokeEraseSession {
    let pageID: UUID
    let original: PKDrawing
    var hits: Set<Int> = []
    var last: CGPoint
}

// MARK: - Snapshot undo, smoothing, stroke eraser

extension EditorController {

    /// Sets a canvas drawing without triggering smoothing; marks the page dirty.
    func setDrawingSilently(_ c: InkCanvasView, _ drawing: PKDrawing, markDirty: Bool = true) {
        c.isProgrammaticChange = true
        c.drawing = drawing
        c.isProgrammaticChange = false
        c.lastStrokeCount = drawing.strokes.count
        guard markDirty, let id = c.pageID else { return }
        dirty.insert(id)
        thumbnails.invalidate(id)
        scheduleSave()
    }

    /// Registers an undo step that restores `old` (and whose redo restores `new`).
    /// Snapshots are re-applied on the next run loop too, so the final state is ours even if
    /// PencilKit's own action for the same step runs after it.
    func registerSnapshotUndo(_ c: InkCanvasView, restore old: PKDrawing, redo new: PKDrawing) {
        sharedUndo.registerUndo(withTarget: c) { [weak self] canvas in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.registerSnapshotUndo(canvas, restore: new, redo: old)
                self.setDrawingSilently(canvas, old)
                DispatchQueue.main.async { [weak self, weak canvas] in
                    guard let self, let canvas else { return }
                    self.setDrawingSilently(canvas, old)
                    self.updateUndoState()
                }
            }
        }
        updateUndoState()
    }

    /// Invisible post-stroke smoothing of the stroke that was just added.
    func smoothLastStroke(_ c: InkCanvasView) {
        let drawing = c.drawing
        guard let last = drawing.strokes.last, let smoothed = StrokeSmoother.smooth(last) else { return }
        var strokes = drawing.strokes
        let before = PKDrawing(strokes: Array(strokes.dropLast()))
        strokes[strokes.count - 1] = smoothed
        let after = PKDrawing(strokes: strokes)
        setDrawingSilently(c, after, markDirty: false)
        registerSnapshotUndo(c, restore: before, redo: after)
    }

    // MARK: Whole-stroke eraser with preview

    @objc func handleStrokeErase(_ g: UIGestureRecognizer) {
        guard let o = g.view as? PageOverlayView else { return }
        let c = o.canvas
        let p = g.location(in: o)
        switch g.state {
        case .began:
            guard o.isLoaded else { return }
            eraseSession = StrokeEraseSession(pageID: o.pageID, original: c.drawing, last: p)
            eraseHit(from: p, to: p, canvas: c)
        case .changed:
            guard let s = eraseSession, s.pageID == o.pageID else { return }
            eraseHit(from: s.last, to: p, canvas: c)
            eraseSession?.last = p
        case .ended:
            guard let s = eraseSession, s.pageID == o.pageID else { return }
            eraseSession = nil
            if s.hits.isEmpty {
                setDrawingSilently(c, s.original, markDirty: false)
            } else {
                let kept = s.original.strokes.enumerated().filter { !s.hits.contains($0.offset) }.map(\.element)
                let final = PKDrawing(strokes: kept)
                setDrawingSilently(c, final)
                registerSnapshotUndo(c, restore: s.original, redo: final)
            }
            strokeDidEnd()                                  // auto-return-to-pen after double-tap
        default:
            cancelEraseSession()
        }
    }

    func cancelEraseSession() {
        guard let s = eraseSession else { return }
        eraseSession = nil
        if let o = overlays[s.pageID] { setDrawingSilently(o.canvas, s.original, markDirty: false) }
    }

    private func eraseHit(from a: CGPoint, to b: CGPoint, canvas c: InkCanvasView) {
        guard var s = eraseSession else { return }
        let tolerance = 6 / max(pdfView.scaleFactor, 0.1)        // ~6 pt on screen at any zoom
        let new = InkGeometry.hitStrokes(in: s.original, from: a, to: b, tolerance: tolerance, excluding: s.hits)
        guard !new.isEmpty else { return }
        s.hits.formUnion(new)
        eraseSession = s
        var strokes = s.original.strokes
        for i in s.hits where i < strokes.count {
            var st = strokes[i]
            let color = st.ink.color
            st.ink = PKInk(st.ink.inkType, color: color.withAlphaComponent(color.cgColor.alpha * 0.3))
            strokes[i] = st
        }
        setDrawingSilently(c, PKDrawing(strokes: strokes), markDirty: false)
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
        let y = min(max(request.overlayY, 0), height)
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

        let newDrawing = InkGeometry.shift(oldDrawing, below: y, by: h)
        if let spaceID { freshSpaceIDs.insert(spaceID) }
        applyPageEdit(ref.id, kind: newKind, drawing: newDrawing,
                      undoKind: ref.kind, undoDrawing: oldDrawing,
                      actionName: String(localized: "Insert space", table: "Editor"))
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Long-press "Remove space": asks first if the space contains ink.
    func requestRemoveSpace(_ request: SpaceMenuRequest) {
        spaceMenu = nil
        guard let id = request.spaceID, let layout = spacedLayout(for: request.pageID),
              let rect = layout.spaceRects.first(where: { $0.space.id == id })?.rect else { return }
        saveAllInk()
        let drawing = currentDrawing(for: request.pageID)
        if InkGeometry.strokes(in: drawing, within: rect.minY...rect.maxY) > 0 {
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
        let newDrawing = InkGeometry.shift(oldDrawing, below: rect.maxY, by: -rect.height,
                                           removing: rect.minY...rect.maxY)
        applyPageEdit(ref.id, kind: newKind, drawing: newDrawing,
                      undoKind: ref.kind, undoDrawing: oldDrawing,
                      actionName: String(localized: "Remove space", table: "Editor"))
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Replaces one page's kind + ink in place (same page id, so AI threads stay anchored)
    /// and registers the inverse on the shared undo stack (⌘Z / undo button).
    func applyPageEdit(_ id: UUID, kind: PageRef.Kind, drawing: PKDrawing,
                       undoKind: PageRef.Kind, undoDrawing: PKDrawing, actionName: String) {
        guard let idx = indexByID[id], idx < meta.pages.count else { return }
        cancelEraseSession()
        dropOverlay(id)                       // the canvas is recreated for the new page size
        dirty.remove(id)
        ink.write(drawing, for: id)
        ink.flush()                           // ink on disk before meta points at the new layout
        replacePages(idx..<(idx + 1), with: [PageRef(id: id, kind: kind)], recreate: [id])
        persistMeta()
        sharedUndo.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.applyPageEdit(id, kind: undoKind, drawing: undoDrawing,
                                     undoKind: kind, undoDrawing: drawing, actionName: actionName)
            }
        }
        sharedUndo.setActionName(actionName)
        updateUndoState()
    }
}
