// InkCore — pen dynamics applied to filtered input points before they reach the outline builder.
//
// Fountain pen:
//  * pressure calibration — the app's force curve gives ≈ 0.6–1 for ordinary writing; it is
//    re-centred so ordinary writing (≈ 0.7) is 0.5 = the nominal width, and the hardest press
//    (1.0) ≈ 0.875 ≈ 1.3 × nominal with the fountain thinning (0.4). Nothing boosts it further.
//  * calligraphic effects (only on LARGE strokes — bounding-box diagonal ramps 80 → 140 screen pt;
//    letters, digits and "=" bars are never affected):
//      speed — fast strokes are slightly thinner (factor 1 → 0.8 at ≥ 1200 pt/s), and
//      direction relative to a fixed nib angle (default 45°, rising to the right on screen):
//      moving along the nib edge gives 0.55 × width, across it the full width.
// The factor is low-passed so width changes stay smooth. Other tools pass through unchanged.
// Pure value type: the same input sequence always gives the same output (live == committed —
// the stored stroke points are the dynamics' output).

import Foundation

public struct InkPenDynamics: Sendable {
    public var tool: InkTool
    /// Nib angle in radians (screen coordinates, y down). Default 45° rising to the right.
    public var nibAngle: Double
    /// Thinnest width factor across the nib (0…1).
    public var hairline: Double
    /// Thinnest width factor at high speed (0…1).
    public var speedFloor: Double = 0.8

    private var last: InkPoint?
    private var factor: Double = 1
    /// Tangent over the last ~2.5 screen pt (stable on tiny segments) and its anchor.
    private var tangent: InkVec?
    private var anchor: InkPoint?
    /// Page-space bounding box of the stroke so far.
    private var bbox = InkRect.null
    /// Screen points per page point (zoom); dynamics thresholds are in screen points.
    public var scale: Double = 1
    /// Thinning of the stroke's outline options (for the minimum-width floor).
    public var thinning: Double = 0.4

    /// Stroke size (bounding-box diagonal, screen pt) where the calligraphic effects start / are full.
    public static let effectStart = 80.0
    public static let effectFull = 140.0

    public init(tool: InkTool, nibAngle: Double = -Double.pi / 4, hairline: Double = 0.55) {
        self.tool = tool
        self.nibAngle = nibAngle
        self.hairline = hairline
    }

    public mutating func reset() {
        last = nil
        factor = 1
        bbox = .null
        tangent = nil
        anchor = nil
    }

    /// Lowest pressure that keeps the outline ≥ `minWidth` × nominal width
    /// (perfect-freehand: diameter = size · (1 − t + 2t·p)).
    static func pressureFloor(thinning t: Double, minWidth: Double) -> Double {
        guard t > 1e-6 else { return 0 }
        return Swift.max(0, (t - (1 - minWidth)) / (2 * t))
    }

    /// App pressure (ordinary writing ≈ 0.7) → outline pressure (ordinary writing = 0.5).
    public static func calibrated(_ p: Double) -> Double {
        Swift.max(0, Swift.min(1, 1.25 * p - 0.375))
    }

    public mutating func apply(_ p: InkPoint) -> InkPoint {
        guard tool == .pen, p.isFinite else { return p }
        defer { last = p }
        bbox.include(p.vec)
        // Small strokes (letters, dots) keep ≥ 70 % of the nominal width.
        let floor = Self.pressureFloor(thinning: thinning, minWidth: 0.7)
        let pressure = Self.calibrated(p.pressure)
        guard let l = last else {
            var out = p
            out.pressure = Swift.max(floor, pressure)
            return out
        }
        let d = p.vec - l.vec
        let len = d.length
        // Direction for the nib: a tangent over ≥ 2.5 screen pt, only updated by segments
        // > 0.5 screen pt, so tiny back-and-forth samples never flip it.
        if anchor == nil { anchor = l }
        if let a = anchor, len * scale > 0.5 || tangent == nil {
            let span = p.vec - a.vec
            if span.length * scale >= 2.5 {
                tangent = span.normalized
                anchor = p
            }
        }
        // Calligraphic effects only on large strokes (bounding-box diagonal, screen pt), so small
        // handwriting behaves like an ordinary pen whatever its running length.
        let diag = (bbox.width * bbox.width + bbox.height * bbox.height).squareRoot() * scale
        let weight = Swift.min(1, Swift.max(0, (diag - Self.effectStart) / (Self.effectFull - Self.effectStart)))
        var target = factor
        if weight > 0, len > 0.05, let tan = tangent {
            let dt = Swift.max(p.time - l.time, 1.0 / 240)
            let speed = len * scale / dt
            let velocity = 1 - (1 - speedFloor) * Swift.min(1, speed / 1200)
            let nib = InkVec(cos(nibAngle), sin(nibAngle))
            let across = abs(tan.cross(nib))               // |sin(angle to the nib edge)|
            let direction = hairline + (1 - hairline) * across
            target = 1 + (velocity * direction - 1) * weight
        } else if weight == 0 {
            target = 1
        }
        factor += (target - factor) * 0.35
        var out = p
        let minPressure = weight < 1 ? floor * (1 - weight) : 0
        out.pressure = Swift.max(Swift.max(0.02, minPressure), Swift.min(1, pressure * factor))
        return out
    }
}
