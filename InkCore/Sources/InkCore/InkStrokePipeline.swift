// InkCore — the complete live-stroke pipeline, shared by the app and the tests so live drawing
// and the committed stroke are produced by exactly the same code:
//
//   raw page points ──(× scale)── 1€ filter in SCREEN points ──(÷ scale)── pen dynamics
//     ── InkLiveStrokeBuilder (options re-chosen when the running length crosses the taper
//        thresholds, by replaying the inputs) ── finish(): snap onto the last raw point.
//
// Smoothing therefore behaves the same at any zoom, small handwriting is filtered lightly
// (the 1€ filter's adaptive cutoff + low streamline) and nothing lags at pen-up.

import Foundation

/// What to draw for the live stroke in one frame.
/// - `body`: outline polygon of the FINAL samples only (every input except the newest two), so
///   ink already drawn never changes between frames.
/// - `tail`: centre line from the body's end to the newest filtered point, drawn as a round-capped
///   line of `tipRadius` — a direction-independent tip that ends exactly on the latest point.
public struct InkLiveFrame: Equatable {
    public var body: [InkVec]
    /// Number of leading `body` points that form the left side (the part that is frozen).
    public var bodyLeftCount: Int
    public var tail: [InkVec]
    public var tipRadius: Double
    /// Round caps on the tail (pens). False for the highlighter: its saved stroke has flat caps, so
    /// the live tail is drawn with butt caps (round joins) to match.
    public var roundTip: Bool = true
}

public final class InkStrokePipeline {
    public let tool: InkTool
    public let color: InkColor
    public let width: Double
    /// Screen points per page point.
    public let scale: Double

    private var filter: InkSmoothingFilter
    private var dynamics: InkPenDynamics
    private let builder: InkLiveStrokeBuilder
    /// Live options = saved options (`InkStrokeOptions.forStroke`): no tapers, no end-noise skip,
    /// so the committed stroke renders like the last live frame.
    private let liveOptions: InkStrokeOptions

    // Frozen body (append-only, Google Ink "stable" portion / tldraw anchor): outline left/right
    // up to `frozenIndex` plus the outline state before it; each frame only the volatile part
    // after it is recomputed — O(1) per frame and bit-identical where frozen.
    private var frozenLeft: [InkVec] = []
    private var frozenRight: [InkVec] = []
    private var frozenState: PerfectFreehand.OutlineState?
    private var frozenIndex = 0

    public init(tool: InkTool, color: InkColor, width: Double, scale: Double = 1) {
        self.tool = tool
        self.color = color
        self.width = width
        self.scale = Swift.max(scale, 0.05)
        var params: InkSmoothingParameters = tool == .highlighter ? .highlighter : .pen
        if tool != .highlighter {
            // Small, slow writing: a higher low-speed cutoff so loops don't shrink from lag
            // (still smoothed — not raw).
            params.minCutoff = 5
            params.beta = 0.06
        }
        params.catchUpSteps = 0               // no pen-up glide: commit == last live frame
        params.pressureCutoff = 9             // ≈ 18 ms pressure EMA: no width jitter at the tip
        filter = InkSmoothingFilter(parameters: params)
        dynamics = InkPenDynamics(tool: tool)
        dynamics.scale = self.scale
        dynamics.thinning = InkStrokeOptions.forTool(tool, width: width).thinning
        let o = InkStrokeOptions.forStroke(tool, width: width)
        liveOptions = o
        builder = InkLiveStrokeBuilder(options: o)
    }

    public var inputs: [InkPoint] { builder.inputs }
    public var options: InkStrokeOptions { liveOptions }
    public var isEmpty: Bool { builder.isEmpty }

    private func toScreen(_ p: InkPoint) -> InkPoint {
        InkPoint(x: p.x * scale, y: p.y * scale, pressure: p.pressure, time: p.time)
    }

    private func toPage(_ p: InkPoint) -> InkPoint {
        InkPoint(x: p.x / scale, y: p.y / scale, pressure: p.pressure, time: p.time)
    }

    /// Adds one REAL (coalesced) raw input point, page coordinates. Emitted points are final.
    public func add(_ raw: InkPoint) {
        builder.add(dynamics.apply(toPage(filter.filter(toScreen(raw)))))
    }

    /// Positions for predicted touches, filtered through COPIES of the filter/dynamics state
    /// (the real state is untouched). Page coordinates.
    public func predicted(_ raws: [InkPoint]) -> [InkVec] {
        var f = filter
        var d = dynamics
        return raws.map { d.apply(toPage(f.filter(toScreen($0)))).vec }
    }

    /// Full live outline (round caps, no tapers) — kept for callers that want a single polygon.
    public func outline() -> [InkVec] { builder.outline() }

    /// Radius of the stroke at `pressure` with the live options.
    private func radius(_ pressure: Double) -> Double {
        PerfectFreehand.strokeRadius(size: liveOptions.size, thinning: liveOptions.thinning,
                                     pressure: pressure, easing: liveOptions.easing)
    }

    /// Stable live frame: frozen body + round tip on the provisional (streamlined) newest point.
    public func liveFrame() -> InkLiveFrame {
        guard let tipPoint = builder.provisionalPoint() else {
            return InkLiveFrame(body: [], bodyLeftCount: 0, tail: [], tipRadius: 0, roundTip: tool != .highlighter)
        }
        // Final stroke points, minus the newest one (its outline still depends on what follows).
        var final = builder.finalStrokePoints
        if !final.isEmpty { final.removeLast() }
        guard final.count >= 2 else {
            // Touchdown (≤ 3 samples): draw exactly what the saved stroke would be (same function,
            // same per-point pressures), so the start does not change at pen-up. The tail is just
            // the tip point, at the saved end radius (inside the saved end cap).
            let body = PerfectFreehand.stroke(builder.inputs, options: commitOptions(length: 0))
            return InkLiveFrame(body: body, bodyLeftCount: 0, tail: [tipPoint.point],
                                tipRadius: Swift.max(radius(tipPoint.pressure), 0.05), roundTip: tool != .highlighter)
        }
        final[0].vector = final[1].vector
        var params = PerfectFreehand.OutlineParams(points: final, options: liveOptions)
        params.endSkip = 0
        // The initial state averages the first 10 pressures: only freeze once they all exist.
        let canFreeze = final.count > 12
        var state = (canFreeze ? frozenState : nil) ?? PerfectFreehand.OutlineState(points: final, params: params)
        var from = 0
        var left: [InkVec] = [], right: [InkVec] = []
        if canFreeze, frozenState != nil {
            from = frozenIndex
            left = frozenLeft
            right = frozenRight
        }
        // A point is stable when ≥ 4 real samples behind the newest AND ≥ max(size, 3) behind by
        // length; freeze up to there (the volatile part restarts from the frozen state, so the
        // join direction is exact).
        let total = final[final.count - 1].runningLength
        let minBack = Swift.max(liveOptions.size, 3)
        var target = from
        if canFreeze {
            while target + 1 <= final.count - 1 - 4 && total - final[target + 1].runningLength >= minBack { target += 1 }
        }
        var snapshot: PerfectFreehand.OutlineSnapshot?
        PerfectFreehand.runOutline(final, from: from, state: &state, left: &left, right: &right, params: params,
                                   snapshotAt: canFreeze && target > from ? target : -1, snapshot: &snapshot)
        if let snapshot {
            frozenState = snapshot.state
            frozenIndex = target
            frozenLeft = Array(left.prefix(snapshot.leftCount))
            frozenRight = Array(right.prefix(snapshot.rightCount))
        }
        let body = PerfectFreehand.finishOutline(final, state: state, left: left, right: right, params: params)
        // Tail: body end → the newest final point → provisional tip (where the next frame's body
        // will be), as a round line at the body's radius at the join (no width step).
        var tail = [final[final.count - 1].point]
        if let next = builder.finalStrokePoints.last, next.point != tail.last { tail.append(next.point) }
        if tipPoint.point != tail.last { tail.append(tipPoint.point) }
        let joinRadius = state.radius > 0 ? state.radius : radius(final[final.count - 1].pressure)
        return InkLiveFrame(body: body, bodyLeftCount: left.count, tail: tail, tipRadius: Swift.max(joinRadius, 0.05), roundTip: tool != .highlighter)
    }

    /// Saved-stroke options (== `InkStroke.strokeOptions()`); identical to the live options.
    public func commitOptions(length: Double = 0) -> InkStrokeOptions {
        var o = InkStrokeOptions.forStroke(tool, width: width, length: length)
        o.last = InkStroke.outlineUsesLast
        return o
    }

    /// Pen-up: the committed stroke is the live input sequence (no extra snap / glide, no taper),
    /// so nothing changes at pen-up.
    public func finish() -> InkStroke {
        InkStroke(tool: tool, color: color, width: width, points: builder.inputs)
    }
}
