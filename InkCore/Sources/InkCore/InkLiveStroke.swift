// InkCore — incremental perfect-freehand outline for live drawing.
//
// Produces exactly the same polygon as `PerfectFreehand.stroke(points, options)` but avoids redoing
// work for the stable part of the stroke:
//  * Streamlined stroke points are computed once per input point (the streamline is a running lerp,
//    so every point except the newest is final).
//  * The outline loop is checkpointed: points far enough from the end (≥ max(3 pt, end-taper) of
//    stroke length, and whose neighbours are final) can never change, so their left/right outline
//    points are kept and only the tail is recomputed each frame.
// A `.full` taper depends on the total length, so it disables the checkpoint (full recompute; still
// fast — see README for numbers).

import Foundation

public final class InkLiveStrokeBuilder {
    public private(set) var options: InkStrokeOptions
    /// Raw input points as added (after dropping non-finite ones).
    public private(set) var inputs: [InkPoint] = []

    // Streamlined stroke points for inputs[0 ..< inputs.count - 1] (processed as non-last).
    private var committed: [InkStrokePoint] = []
    private var walker: PerfectFreehand.StreamlineWalker?

    // Outline checkpoint: left/right prefixes are valid up to `snapshot`.
    private var left: [InkVec] = []
    private var right: [InkVec] = []
    private var snapshot: PerfectFreehand.OutlineSnapshot?
    private var snapshotIndex = 0

    public init(options: InkStrokeOptions) {
        var o = options
        o.last = false
        self.options = o
    }

    public var isEmpty: Bool { inputs.isEmpty }

    /// Streamlined stroke points that can no longer change (every input except the newest).
    public var finalStrokePoints: [InkStrokePoint] { committed }

    /// Streamlined position of the newest input as it will be once the next input arrives
    /// (same lerp as a committed point), so a tip drawn there never retracts.
    public func provisionalPoint() -> InkStrokePoint? {
        guard let latest = inputs.last else { return nil }
        guard var w = walker else {
            return InkStrokePoint(point: latest.vec, pressure: latest.pressure, vector: .zero, distance: 0, runningLength: 0)
        }
        return w.step(latest, isLast: true, isComplete: false)
    }

    public func reset(options: InkStrokeOptions? = nil) {
        if let options { var o = options; o.last = false; self.options = o }
        inputs.removeAll(keepingCapacity: true)
        committed.removeAll(keepingCapacity: true)
        walker = nil
        invalidateOutline()
    }

    public func add(_ point: InkPoint) {
        guard point.isFinite else { return }
        // The previous newest point now becomes a non-last point: commit it.
        if let prevLast = inputs.last {
            if walker == nil {
                let first = PerfectFreehand.firstStrokePoint(prevLast)
                committed.append(first)
                walker = PerfectFreehand.StreamlineWalker(
                    prev: first, t: 0.15 + (1 - options.streamline) * 0.85,
                    size: options.minimumLength ?? options.size)
            } else if let sp = walker!.step(prevLast, isLast: false, isComplete: false) {
                committed.append(sp)
            }
        }
        inputs.append(point)
    }

    public func add<S: Sequence>(contentsOf points: S) where S.Element == InkPoint {
        for p in points { add(p) }
    }

    /// Outline polygon for the current points. Pass `last: true` once the pencil lifts.
    public func outline(last: Bool = false) -> [InkVec] {
        var o = options
        o.last = last
        // Tiny strokes use special cases (1/2-point expansion) — just do the full thing.
        guard inputs.count > 2, let walker, o.size > 0 else { return PerfectFreehand.stroke(inputs, options: o) }

        // Assemble the stroke points: committed + provisional newest.
        var w = walker
        var points = committed
        if let sp = w.step(inputs[inputs.count - 1], isLast: true, isComplete: last) { points.append(sp) }
        points[0].vector = points.count > 1 ? points[1].vector : .zero

        let params = PerfectFreehand.OutlineParams(points: points, options: o)
        let canCheckpoint = o.start.taper != .full && o.end.taper != .full && committed.count >= 12

        guard canCheckpoint else {
            invalidateOutline()
            return PerfectFreehand.outline(points, options: o)
        }

        // Start state: either the frozen checkpoint or a fresh state.
        var state: PerfectFreehand.OutlineState
        var from: Int
        if let snap = snapshot {
            state = snap.state
            from = snapshotIndex
            if left.count > snap.leftCount { left.removeLast(left.count - snap.leftCount) }
            if right.count > snap.rightCount { right.removeLast(right.count - snap.rightCount) }
        } else {
            left.removeAll(keepingCapacity: true)
            right.removeAll(keepingCapacity: true)
            state = PerfectFreehand.OutlineState(points: points, params: params)
            from = 0
        }

        // Furthest index whose prefix can no longer change.
        let threshold = Swift.max(3, params.taperEnd) + 1e-9
        var target = from
        let maxIndex = committed.count - 1      // points[0...target] must all be committed
        while target + 1 <= maxIndex && params.totalLength - points[target].runningLength >= threshold {
            target += 1
        }

        var newSnap: PerfectFreehand.OutlineSnapshot?
        PerfectFreehand.runOutline(points, from: from, state: &state, left: &left, right: &right,
                                   params: params, snapshotAt: target > from ? target : -1, snapshot: &newSnap)
        let result = PerfectFreehand.finishOutline(points, state: state, left: left, right: right, params: params)
        if let newSnap {
            snapshot = newSnap
            snapshotIndex = target
        }
        if snapshot == nil {
            // Nothing frozen yet; drop the tail so the next call starts clean.
            left.removeAll(keepingCapacity: true)
            right.removeAll(keepingCapacity: true)
        }
        return result
    }

    private func invalidateOutline() {
        snapshot = nil
        snapshotIndex = 0
        left.removeAll(keepingCapacity: true)
        right.removeAll(keepingCapacity: true)
    }
}
