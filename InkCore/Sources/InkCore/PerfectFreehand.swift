// InkCore — Swift port of perfect-freehand (getStroke / getStrokePoints / getStrokeOutlinePoints).
//
// Original TypeScript library: https://github.com/steveruizok/perfect-freehand
//
// MIT License
//
// Copyright (c) 2021 Stephen Ruiz Ltd
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.
//
// Port notes (behaviour is kept identical to the TS original unless stated):
// - Pressure < 0 means "no pressure" (the TS `undefined`): 0.25 for the first point, 0.5 otherwise.
// - `taper: true` is `.full`, a number is `.distance(n)`, false/0 is `.none`.
// - The outline loop is written as a resumable state machine so `InkLiveStrokeBuilder` can keep a
//   frozen prefix of the outline for live drawing. A full run and a resumed run produce identical output.
// - Non-finite input points are dropped by `PerfectFreehand.stroke` (the TS version would emit NaN).

import Foundation

// MARK: - Options

/// How far a stroke end tapers.
public enum InkTaper: Equatable {
    /// No taper (TS `false` / `0`).
    case none
    /// Taper over the whole stroke length (TS `true`). Depends on total length, so live outlines with
    /// a full taper are always recomputed in full.
    case full
    /// Taper over a fixed distance in points (TS number).
    case distance(Double)
}

/// Start / end options (TS `start` / `end`).
public struct InkTaperOptions {
    /// Round cap when not tapering; `false` gives a flat (butt) cap.
    public var cap: Bool
    public var taper: InkTaper
    /// Taper easing; nil uses perfect-freehand's defaults (start: t*(2-t), end: (t-1)^3+1).
    public var easing: ((Double) -> Double)?

    public init(cap: Bool = true, taper: InkTaper = .none, easing: ((Double) -> Double)? = nil) {
        self.cap = cap; self.taper = taper; self.easing = easing
    }
}

/// perfect-freehand `StrokeOptions`. Defaults equal the TS defaults.
public struct InkStrokeOptions {
    /// Base diameter of the stroke.
    public var size: Double = 16
    /// Effect of pressure on width (-1...1; 0 = constant width).
    public var thinning: Double = 0.5
    /// Softens the outline edges (0...1).
    public var smoothing: Double = 0.5
    /// Pulls input points toward the previous point (0...1); higher = smoother but laggier.
    public var streamline: Double = 0.5
    /// Pressure easing.
    public var easing: (Double) -> Double = { $0 }
    /// Derive pressure from velocity (use for finger/mouse input; turn off for Apple Pencil).
    public var simulatePressure: Bool = true
    public var start = InkTaperOptions()
    public var end = InkTaperOptions()
    /// The stroke is complete (TS `last`): the final point is used as-is instead of being streamlined.
    public var last: Bool = false
    /// Outline points closer than this (stroke length) to the end are skipped (TS
    /// END_NOISE_THRESHOLD = 3). FlowPen pens use 0 so a finished stroke keeps every point the live
    /// stroke showed (3 pt is a whole small letter's tail).
    public var endSkip: Double = 3
    /// Minimum spacing between consecutive outline points; nil = TS (`size · smoothing`). Small values
    /// keep curves round when zoomed in (outline count stays ≤ 1 per stroke point per side).
    public var outlineSpacing: Double?
    /// Input is ignored until the stroke is this long (TS: `size`), which draws the start as a
    /// straight segment. nil = TS behaviour.
    public var minimumLength: Double?
    /// A direction reversal only gets a sharp-corner cap when the reversing segment is longer than
    /// this × radius; shorter reversals (sensor jitter, pen-lift flicks) are dropped as noise.
    /// 0 = TS behaviour (every reversal gets a cap).
    public var cornerMinSegment: Double = 0

    public init(size: Double = 16, thinning: Double = 0.5, smoothing: Double = 0.5, streamline: Double = 0.5,
                easing: @escaping (Double) -> Double = { $0 }, simulatePressure: Bool = true,
                start: InkTaperOptions = InkTaperOptions(), end: InkTaperOptions = InkTaperOptions(),
                last: Bool = false) {
        self.size = size; self.thinning = thinning; self.smoothing = smoothing; self.streamline = streamline
        self.easing = easing; self.simulatePressure = simulatePressure
        self.start = start; self.end = end; self.last = last
    }

    /// Recommended Apple Pencil pen: pressure-varying width, light streamline (the live filter does
    /// most of the smoothing), round caps. `width` is the nominal stroke width in points.
    public static func pen(width: Double = 2.5) -> InkStrokeOptions {
        var o = InkStrokeOptions(size: width, thinning: 0.55, smoothing: 0.5, streamline: 0.45,
                                 easing: { $0 }, simulatePressure: false,
                                 start: InkTaperOptions(cap: true, taper: .none),
                                 end: InkTaperOptions(cap: true, taper: .none))
        o.applyHandwritingFidelity()
        return o
    }

    /// FlowPen handwriting settings shared by every tool (small letters must survive intact):
    /// no end-noise skip, dense outline (≈ 0.1 × size, ≥ 0.05 pt), a tiny minimum length (no
    /// straight first segment) and no corner caps on jitter-sized reversals.
    mutating func applyHandwritingFidelity() {
        endSkip = 0
        outlineSpacing = Swift.max(0.05, size * 0.1)
        minimumLength = Swift.min(size, 0.15)
        cornerMinSegment = 0.3
    }

    /// Fountain pen: moderate pressure thinning (typical writing ≈ nominal width, hardest ≈ 1.3×
    /// after `InkPenDynamics`' pressure calibration). Pair with `InkPenDynamics` for speed +
    /// nib-angle variation on large strokes. Tapers are only used by callers that ask for them;
    /// strokes drawn in the editor (`forStroke`) have none, so pen-up never reshapes the ink.
    public static func fountain(width: Double = 2.5) -> InkStrokeOptions {
        var o = pen(width: width)
        o.thinning = 0.4
        o.streamline = 0.2
        o.start = InkTaperOptions(cap: true, taper: .distance(width * 2.5))
        o.end = InkTaperOptions(cap: true, taper: .distance(width * 3.5))
        return o
    }

    /// Ballpoint: nearly constant width, no taper, a bit more smoothing.
    public static func ballpoint(width: Double = 2.2) -> InkStrokeOptions {
        var o = pen(width: width)
        o.thinning = 0.1
        o.smoothing = 0.6
        o.streamline = 0.2
        return o
    }

    /// Pencil: low width variation (pressure mostly drives opacity at render time).
    public static func pencil(width: Double = 2) -> InkStrokeOptions {
        var o = pen(width: width)
        o.thinning = 0.12
        o.smoothing = 0.6
        o.streamline = 0.2
        return o
    }

    /// Options for a finished (saved) stroke. Identical to the live options — no tapers for any
    /// tool — so the saved stroke renders like the last live frame (pen-up never reshapes ink).
    /// `length` is kept for API compatibility and no longer changes the result.
    public static func forStroke(_ tool: InkTool, width: Double, length: Double = 0) -> InkStrokeOptions {
        var o = forTool(tool, width: width)
        o.start.taper = .none
        o.end.taper = .none
        return o
    }

    /// Pressure (after `InkPenDynamics`) of ordinary writing for `tool`; used for the hover preview.
    public static func typicalPressure(_ tool: InkTool) -> Double {
        tool == .pen ? 0.5 : 0.7
    }

    /// Rendered diameter of ordinary writing with `tool` at nominal `width` (hover preview).
    public static func typicalDiameter(_ tool: InkTool, width: Double) -> Double {
        let o = forTool(tool, width: width)
        return 2 * PerfectFreehand.strokeRadius(size: o.size, thinning: o.thinning,
                                                pressure: typicalPressure(tool), easing: o.easing)
    }

    /// Options for a stroke tool.
    public static func forTool(_ tool: InkTool, width: Double) -> InkStrokeOptions {
        switch tool {
        case .pen: return fountain(width: width)
        case .highlighter: return highlighter(width: width)
        case .ballpoint: return ballpoint(width: width)
        case .pencil: return pencil(width: width)
        }
    }

    /// Recommended highlighter: constant width, no thinning, flat caps.
    public static func highlighter(width: Double = 14) -> InkStrokeOptions {
        var o = InkStrokeOptions(size: width, thinning: 0, smoothing: 0.5, streamline: 0.5,
                                 easing: { $0 }, simulatePressure: false,
                                 start: InkTaperOptions(cap: false, taper: .none),
                                 end: InkTaperOptions(cap: false, taper: .none))
        o.endSkip = 0
        o.outlineSpacing = Swift.max(0.5, width * 0.1)
        o.minimumLength = Swift.min(width, 0.5)
        o.cornerMinSegment = 0.3
        return o
    }
}

// MARK: - Stroke point

/// perfect-freehand `StrokePoint`: a streamlined point with its direction and running length.
public struct InkStrokePoint: Equatable {
    public var point: InkVec
    public var pressure: Double
    /// Unit vector pointing from this point back to the previous one.
    public var vector: InkVec
    public var distance: Double
    public var runningLength: Double
}

// MARK: - Algorithm

public enum PerfectFreehand {
    static let rateOfPressureChange = 0.275
    static let fixedPi = Double.pi + 0.0001

    /// TS `getStroke`: points → outline polygon to fill (nonzero or even-odd both work).
    public static func stroke(_ points: [InkPoint], options: InkStrokeOptions = InkStrokeOptions()) -> [InkVec] {
        let clean = points.allSatisfy { $0.isFinite } ? points : points.filter { $0.isFinite }
        return outline(strokePoints(clean, options: options), options: options)
    }

    /// TS `getStrokeRadius`.
    @inlinable public static func strokeRadius(size: Double, thinning: Double, pressure: Double,
                                               easing: (Double) -> Double = { $0 }) -> Double {
        size * easing(0.5 - thinning * (0.5 - pressure))
    }

    /// TS `getStrokePoints`.
    public static func strokePoints(_ input: [InkPoint], options: InkStrokeOptions = InkStrokeOptions()) -> [InkStrokePoint] {
        if input.isEmpty { return [] }
        let t = 0.15 + (1 - options.streamline) * 0.85
        let size = options.size
        let isComplete = options.last

        var pts = input
        if pts.count == 2 {
            let last = pts[1]
            pts.removeLast()
            for i in 1..<5 { pts.append(lerpTS(pts[0], last, Double(i) / 4)) }
        }
        if pts.count == 1 {
            var p = pts[0]
            p.x += 1; p.y += 1
            pts.append(p)
        }

        var out: [InkStrokePoint] = []
        out.reserveCapacity(pts.count)
        out.append(firstStrokePoint(pts[0]))
        var walker = StreamlineWalker(prev: out[0], t: t, size: options.minimumLength ?? size)
        let max = pts.count - 1
        for i in 1..<pts.count {
            if let sp = walker.step(pts[i], isLast: i == max, isComplete: isComplete) { out.append(sp) }
        }
        out[0].vector = out.count > 1 ? out[1].vector : .zero
        return out
    }

    /// TS `getStrokeOutlinePoints`.
    public static func outline(_ points: [InkStrokePoint], options: InkStrokeOptions = InkStrokeOptions()) -> [InkVec] {
        guard !points.isEmpty, options.size > 0 else { return [] }
        let params = OutlineParams(points: points, options: options)
        var state = OutlineState(points: points, params: params)
        var left: [InkVec] = [], right: [InkVec] = []
        left.reserveCapacity(points.count + 32)
        right.reserveCapacity(points.count + 32)
        var snapshot: OutlineSnapshot?
        runOutline(points, from: 0, state: &state, left: &left, right: &right, params: params,
                   snapshotAt: -1, snapshot: &snapshot)
        return finishOutline(points, state: state, left: left, right: right, params: params)
    }

    // MARK: Internals shared with InkLiveStrokeBuilder

    /// TS `lrp` on [x, y, pressure] arrays (time interpolated too for completeness).
    static func lerpTS(_ a: InkPoint, _ b: InkPoint, _ t: Double) -> InkPoint { a.lerp(to: b, t) }

    static func firstStrokePoint(_ p: InkPoint) -> InkStrokePoint {
        InkStrokePoint(point: p.vec, pressure: p.pressure >= 0 ? p.pressure : 0.25,
                       vector: InkVec(1, 1), distance: 0, runningLength: 0)
    }

    /// The streamline loop body of getStrokePoints, as a resumable walker.
    struct StreamlineWalker {
        var prev: InkStrokePoint
        var t: Double
        var size: Double
        var runningLength: Double = 0
        var hasReachedMinimumLength = false

        init(prev: InkStrokePoint, t: Double, size: Double) {
            self.prev = prev; self.t = t; self.size = size
        }

        /// Processes one input point. Mutates the walker (use a copy for a provisional last point).
        mutating func step(_ p: InkPoint, isLast: Bool, isComplete: Bool) -> InkStrokePoint? {
            let point = (isComplete && isLast) ? p.vec : prev.point.lerp(to: p.vec, t)
            if prev.point == point { return nil }
            let distance = point.distance(to: prev.point)
            runningLength += distance
            if !isLast && !hasReachedMinimumLength {
                if runningLength < size { return nil }
                hasReachedMinimumLength = true
            }
            let sp = InkStrokePoint(point: point, pressure: p.pressure >= 0 ? p.pressure : 0.5,
                                    vector: (prev.point - point).normalized,
                                    distance: distance, runningLength: runningLength)
            prev = sp
            return sp
        }
    }

    struct OutlineParams {
        var size: Double
        var thinning: Double
        var simulatePressure: Bool
        var easing: (Double) -> Double
        var capStart: Bool
        var capEnd: Bool
        var taperStartEase: (Double) -> Double
        var taperEndEase: (Double) -> Double
        var isComplete: Bool
        var totalLength: Double
        var taperStart: Double
        var taperEnd: Double
        var minDistance: Double
        /// perfect-freehand END_NOISE_THRESHOLD: outline points within this length of the end are
        /// skipped (the end cap covers them). Live bodies set it to 0 so already-drawn ink never
        /// retracts/bulges as the stroke grows.
        var endSkip: Double
        /// Reversals shorter than this × radius are noise (no corner cap, point skipped).
        var cornerMinSegment: Double

        init(points: [InkStrokePoint], options o: InkStrokeOptions) {
            size = o.size
            thinning = o.thinning
            simulatePressure = o.simulatePressure
            easing = o.easing
            capStart = o.start.cap
            capEnd = o.end.cap
            taperStartEase = o.start.easing ?? { t in t * (2 - t) }
            taperEndEase = o.end.easing ?? { t in let u = t - 1; return u * u * u + 1 }
            isComplete = o.last
            totalLength = points[points.count - 1].runningLength
            func resolve(_ t: InkTaper, size: Double, total: Double) -> Double {
                switch t {
                case .none: return 0
                case .full: return Swift.max(size, total)
                case .distance(let d): return d
                }
            }
            taperStart = resolve(o.start.taper, size: o.size, total: totalLength)
            taperEnd = resolve(o.end.taper, size: o.size, total: totalLength)
            let md = o.outlineSpacing ?? o.size * o.smoothing
            minDistance = md * md
            endSkip = o.endSkip
            cornerMinSegment = o.cornerMinSegment
        }
    }

    struct OutlineState {
        var prevPressure: Double
        var radius: Double
        var firstRadius: Double?
        var prevVector: InkVec
        var pl: InkVec
        var pr: InkVec
        var tl: InkVec
        var tr: InkVec
        var isPrevPointSharpCorner = false
        /// Direction used for the end cap (set by the last point; nil = its own vector).
        var endVector: InkVec?

        init(points: [InkStrokePoint], params p: OutlineParams) {
            // Initial pressure: average of the first ten points' (possibly simulated) pressures.
            var acc = points[0].pressure
            for curr in points.prefix(10) {
                var pressure = curr.pressure
                if p.simulatePressure {
                    let sp = Swift.min(1, curr.distance / p.size)
                    let rp = Swift.min(1, 1 - sp)
                    pressure = Swift.min(1, acc + (rp - acc) * (sp * rateOfPressureChange))
                }
                acc = (acc + pressure) / 2
            }
            prevPressure = acc
            radius = strokeRadius(size: p.size, thinning: p.thinning,
                                  pressure: points[points.count - 1].pressure, easing: p.easing)
            firstRadius = nil
            prevVector = points[0].vector
            pl = points[0].point
            pr = pl; tl = pl; tr = pr
        }
    }

    struct OutlineSnapshot {
        var state: OutlineState
        var leftCount: Int
        var rightCount: Int
    }

    /// Main outline loop over `points[from...]`. If `snapshotAt` is reached, the state *before*
    /// processing that index is stored in `snapshot`.
    static func runOutline(_ points: [InkStrokePoint], from: Int, state s: inout OutlineState,
                           left: inout [InkVec], right: inout [InkVec], params p: OutlineParams,
                           snapshotAt: Int, snapshot: inout OutlineSnapshot?) {
        let count = points.count
        let totalLength = p.totalLength
        var i = from
        while i < count {
            if i == snapshotAt {
                snapshot = OutlineSnapshot(state: s, leftCount: left.count, rightCount: right.count)
            }
            defer { i += 1 }
            let sp = points[i]
            var pressure = sp.pressure
            let point = sp.point, vector = sp.vector, distance = sp.distance, runningLength = sp.runningLength

            // Skip points that are too close to the end of the line (except the last one).
            if i < count - 1 && totalLength - runningLength < p.endSkip { continue }

            if p.thinning != 0 {
                if p.simulatePressure {
                    let spd = Swift.min(1, distance / p.size)
                    let rp = Swift.min(1, 1 - spd)
                    pressure = Swift.min(1, s.prevPressure + (rp - s.prevPressure) * (spd * rateOfPressureChange))
                }
                s.radius = strokeRadius(size: p.size, thinning: p.thinning, pressure: pressure, easing: p.easing)
            } else {
                s.radius = p.size / 2
            }
            if s.firstRadius == nil { s.firstRadius = s.radius }

            let ts = runningLength < p.taperStart ? p.taperStartEase(runningLength / p.taperStart) : 1
            let te = totalLength - runningLength < p.taperEnd
                ? p.taperEndEase((totalLength - runningLength) / p.taperEnd) : 1
            s.radius = Swift.max(0.01, s.radius * Swift.min(ts, te))

            let nextVector = (i < count - 1 ? points[i + 1] : points[i]).vector
            let nextDpr = i < count - 1 ? vector.dot(nextVector) : 1.0
            let prevDpr = vector.dot(s.prevVector)
            // Jitter-sized back-and-forth (a short reversal after which the stroke resumes its
            // direction, or a tiny flick at the very end) is noise: no corner cap, and the point
            // keeps the previous direction instead of flipping the outline. A real cusp (the
            // stroke keeps going back) still gets its corner cap.
            let noiseLength = p.cornerMinSegment * s.radius
            if i > 0 && prevDpr < 0 && distance < noiseLength && !s.isPrevPointSharpCorner
                && (i == count - 1 || nextVector.dot(s.prevVector) > 0) {
                if i == count - 1 {
                    let offset = s.prevVector.perpendicular * s.radius
                    left.append(point - offset)
                    right.append(point + offset)
                    s.endVector = s.prevVector
                }
                continue
            }
            let nextIsNoise = i < count - 1 && nextDpr < 0 && points[i + 1].distance < noiseLength
                && (i + 1 == count - 1 || points[i + 2].vector.dot(vector) > 0)
            let isPointSharpCorner = prevDpr < 0 && !s.isPrevPointSharpCorner
            let isNextPointSharpCorner = nextDpr < 0 && !nextIsNoise

            if isPointSharpCorner || isNextPointSharpCorner {
                // Draw a half-circle cap around a sharp corner.
                let offset = s.prevVector.perpendicular * s.radius
                let step = 1.0 / 13
                var t = 0.0
                while t <= 1 {
                    s.tl = (point - offset).rotated(around: point, by: fixedPi * t)
                    left.append(s.tl)
                    s.tr = (point + offset).rotated(around: point, by: fixedPi * -t)
                    right.append(s.tr)
                    t += step
                }
                s.pl = s.tl
                s.pr = s.tr
                if isNextPointSharpCorner { s.isPrevPointSharpCorner = true }
                continue
            }
            s.isPrevPointSharpCorner = false

            if i == count - 1 {
                let offset = vector.perpendicular * s.radius
                left.append(point - offset)
                right.append(point + offset)
                s.endVector = vector
                continue
            }

            let offset = (nextIsNoise ? vector : nextVector.lerp(to: vector, nextDpr)).perpendicular * s.radius
            s.tl = point - offset
            if i <= 1 || s.pl.distanceSquared(to: s.tl) > p.minDistance {
                left.append(s.tl)
                s.pl = s.tl
            }
            s.tr = point + offset
            if i <= 1 || s.pr.distanceSquared(to: s.tr) > p.minDistance {
                right.append(s.tr)
                s.pr = s.tr
            }
            s.prevPressure = pressure
            s.prevVector = vector
        }
    }

    /// Caps and assembly: left + endCap + reversed(right) + startCap.
    static func finishOutline(_ points: [InkStrokePoint], state s: OutlineState,
                              left: [InkVec], right: [InkVec], params p: OutlineParams) -> [InkVec] {
        let firstPoint = points[0].point
        let lastPoint = points.count > 1 ? points[points.count - 1].point : points[0].point + InkVec(1, 1)
        var startCap: [InkVec] = []
        var endCap: [InkVec] = []

        if points.count == 1 {
            if !(p.taperStart != 0 || p.taperEnd != 0) || p.isComplete {
                // A dot.
                let r = (s.firstRadius.map { $0 != 0 ? $0 : s.radius }) ?? s.radius
                let start = firstPoint + (firstPoint - lastPoint).perpendicular.normalized * -r
                var dot: [InkVec] = []
                let step = 1.0 / 13
                var t = step
                while t <= 1 {
                    dot.append(start.rotated(around: firstPoint, by: fixedPi * 2 * t))
                    t += step
                }
                return dot
            }
        } else {
            if p.taperStart != 0 || (p.taperEnd != 0 && points.count == 1) {
                // Already tapered to a point.
            } else if p.capStart, let r0 = right.first {
                let step = 1.0 / 13
                var t = step
                while t <= 1 {
                    startCap.append(r0.rotated(around: firstPoint, by: fixedPi * t))
                    t += step
                }
            } else if let l0 = left.first, let r0 = right.first {
                let corners = l0 - r0
                let offsetA = corners * 0.5
                let offsetB = corners * 0.51
                startCap.append(firstPoint - offsetA)
                startCap.append(firstPoint - offsetB)
                startCap.append(firstPoint + offsetB)
                startCap.append(firstPoint + offsetA)
            }

            let direction = (-(s.endVector ?? points[points.count - 1].vector)).perpendicular
            if p.taperEnd != 0 || (p.taperStart != 0 && points.count == 1) {
                endCap.append(lastPoint)
            } else if p.capEnd {
                let start = lastPoint + direction * s.radius
                let step = 1.0 / 29
                var t = step
                while t < 1 {
                    endCap.append(start.rotated(around: lastPoint, by: fixedPi * 3 * t))
                    t += step
                }
            } else {
                endCap.append(lastPoint + direction * s.radius)
                endCap.append(lastPoint + direction * (s.radius * 0.99))
                endCap.append(lastPoint - direction * (s.radius * 0.99))
                endCap.append(lastPoint - direction * s.radius)
            }
        }

        var out: [InkVec] = []
        out.reserveCapacity(left.count + endCap.count + right.count + startCap.count)
        out.append(contentsOf: left)
        out.append(contentsOf: endCap)
        out.append(contentsOf: right.reversed())
        out.append(contentsOf: startCap)
        return out
    }
}
