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

public final class InkStrokePipeline {
    public let tool: InkTool
    public let color: InkColor
    public let width: Double
    /// Screen points per page point.
    public let scale: Double

    private var filter: InkSmoothingFilter
    private var dynamics: InkPenDynamics
    private let builder: InkLiveStrokeBuilder
    private var length: Double = 0
    private var tier = -1

    public init(tool: InkTool, color: InkColor, width: Double, scale: Double = 1) {
        self.tool = tool
        self.color = color
        self.width = width
        self.scale = Swift.max(scale, 0.05)
        var params: InkSmoothingParameters = tool == .highlighter ? .highlighter : .pen
        params.catchUpSteps = 1               // finish() snaps straight onto the pen-up point
        filter = InkSmoothingFilter(parameters: params)
        dynamics = InkPenDynamics(tool: tool)
        dynamics.scale = self.scale
        dynamics.thinning = InkStrokeOptions.forTool(tool, width: width).thinning
        builder = InkLiveStrokeBuilder(options: InkStrokeOptions.forStroke(tool, width: width, length: 0))
        tier = Self.tier(0)
    }

    public var inputs: [InkPoint] { builder.inputs }
    public var options: InkStrokeOptions { builder.options }
    public var isEmpty: Bool { builder.isEmpty }

    private static func tier(_ length: Double) -> Int { length < 12 ? 0 : (length < 40 ? 1 : 2) }

    private func toScreen(_ p: InkPoint) -> InkPoint {
        InkPoint(x: p.x * scale, y: p.y * scale, pressure: p.pressure, time: p.time)
    }

    private func toPage(_ p: InkPoint) -> InkPoint {
        InkPoint(x: p.x / scale, y: p.y / scale, pressure: p.pressure, time: p.time)
    }

    private func append(_ p: InkPoint) {
        if let last = builder.inputs.last { length += last.vec.distance(to: p.vec) }
        builder.add(p)
        let t = Self.tier(length)
        if t != tier {
            // Taper choice depends on the length; replay so live == committed (only twice per stroke).
            tier = t
            let all = builder.inputs
            builder.reset(options: InkStrokeOptions.forStroke(tool, width: width, length: length))
            builder.add(contentsOf: all)
        }
    }

    /// Adds one raw input point (page coordinates).
    public func add(_ raw: InkPoint) {
        append(dynamics.apply(toPage(filter.filter(toScreen(raw)))))
    }

    /// Live outline polygon (page coordinates).
    public func outline() -> [InkVec] { builder.outline() }

    /// Pen-up: the stroke ends exactly at the last raw point.
    public func finish() -> InkStroke {
        for p in filter.finish() { append(dynamics.apply(toPage(p))) }
        return InkStroke(tool: tool, color: color, width: width, points: builder.inputs)
    }
}
