// InkCore — live input smoothing for Apple Pencil (1€ filter, Casiez et al. 2012).
//
// The 1€ filter is an adaptive low-pass: at low speed the cutoff is `minCutoff` (strong jitter
// removal while writing slowly / holding still), and it rises with speed (`beta`) so fast strokes
// do not lag. The worst-case steady-state lag at high speed is ≈ 1 / (2π·beta) points, plus
// ≈ v / (2π·minCutoff) at low speed v. Position is filtered as a 2D vector (shared cutoff, so the
// filter never bends a straight line); pressure gets its own fixed low-pass.
//
// Usage per stroke: `reset()`, then `filter(_:)` every coalesced touch, and on pencil-up append
// `finish()` so the stroke ends exactly where the pencil lifted (no lag at the end point).

import Foundation

public struct InkSmoothingParameters: Equatable, Sendable {
    /// Cutoff frequency (Hz) at zero speed. Lower = smoother slow strokes, more lag at low speed.
    public var minCutoff: Double
    /// Speed coefficient (1/pt). Higher = less lag at speed, a bit more jitter in fast strokes.
    public var beta: Double
    /// Cutoff (Hz) for the speed estimate.
    public var derivativeCutoff: Double
    /// Cutoff (Hz) for pressure; `0` disables pressure filtering.
    public var pressureCutoff: Double
    /// Lower bound for the sample interval (seconds), guards duplicate/zero timestamps.
    public var minInterval: Double
    /// Number of interpolated points `finish()` emits to glide onto the raw final point.
    public var catchUpSteps: Int

    public init(minCutoff: Double = 3.0, beta: Double = 0.06, derivativeCutoff: Double = 1.0,
                pressureCutoff: Double = 12, minInterval: Double = 1.0 / 1000, catchUpSteps: Int = 3) {
        self.minCutoff = minCutoff; self.beta = beta; self.derivativeCutoff = derivativeCutoff
        self.pressureCutoff = pressureCutoff; self.minInterval = minInterval; self.catchUpSteps = catchUpSteps
    }

    /// Recommended for the pen (Apple Pencil at 120/240 Hz, page coordinates in points).
    public static let pen = InkSmoothingParameters()
    /// Highlighter: slightly stronger smoothing (wide strokes hide lag, show wobble).
    public static let highlighter = InkSmoothingParameters(minCutoff: 2.0, beta: 0.04)
    /// Pass-through (no smoothing).
    public static let off = InkSmoothingParameters(minCutoff: .infinity, beta: 0, pressureCutoff: 0, catchUpSteps: 0)
}

public struct InkSmoothingFilter {
    public var parameters: InkSmoothingParameters

    private var last: InkPoint?        // last filtered output
    private var lastRaw: InkPoint?
    private var lastTime: Double = 0
    private var velocity = InkVec.zero  // filtered velocity (pt/s)

    public init(parameters: InkSmoothingParameters = .pen) {
        self.parameters = parameters
    }

    public mutating func reset() {
        last = nil
        lastRaw = nil
        velocity = .zero
        lastTime = 0
    }

    /// Last raw (unfiltered) point fed in.
    public var lastRawPoint: InkPoint? { lastRaw }

    @inline(__always) private static func alpha(cutoff: Double, dt: Double) -> Double {
        guard cutoff.isFinite else { return 1 }
        let tau = 1.0 / (2 * Double.pi * cutoff)
        return 1.0 / (1.0 + tau / dt)
    }

    /// Filters one raw point and returns the smoothed point (same time stamp).
    public mutating func filter(_ raw: InkPoint) -> InkPoint {
        guard raw.isFinite else { return last ?? raw }
        lastRaw = raw
        guard let prev = last else {
            last = raw
            lastTime = raw.time
            return raw
        }
        let p = parameters
        let dt = Swift.max(p.minInterval, raw.time - lastTime)
        lastTime = Swift.max(lastTime, raw.time)

        // Speed estimate from raw motion relative to the previous output.
        let rawVel = (raw.vec - prev.vec) / dt
        let ad = Self.alpha(cutoff: p.derivativeCutoff, dt: dt)
        velocity = velocity.lerp(to: rawVel, ad)
        let cutoff = p.minCutoff + p.beta * velocity.length
        let a = Self.alpha(cutoff: cutoff, dt: dt)
        let pos = prev.vec.lerp(to: raw.vec, a)

        var pressure = raw.pressure
        if p.pressureCutoff > 0 {
            let ap = Self.alpha(cutoff: p.pressureCutoff, dt: dt)
            pressure = prev.pressure + (raw.pressure - prev.pressure) * ap
        }
        let out = InkPoint(x: pos.x, y: pos.y, pressure: pressure, time: raw.time)
        last = out
        return out
    }

    /// Filters a batch (e.g. a touch's coalesced touches).
    public mutating func filter<S: Sequence>(_ raws: S) -> [InkPoint] where S.Element == InkPoint {
        raws.map { filter($0) }
    }

    /// Points to append when the pencil lifts: a short glide from the last filtered point onto the
    /// last raw point, so the committed stroke ends exactly at the pencil-up location.
    public mutating func finish() -> [InkPoint] {
        guard let f = last, let r = lastRaw, f.vec != r.vec else { return [] }
        let n = Swift.max(1, parameters.catchUpSteps)
        var out: [InkPoint] = []
        for i in 1...n {
            var p = f.lerp(to: r, Double(i) / Double(n))
            p.time = r.time
            out.append(p)
        }
        last = r
        return out
    }
}
