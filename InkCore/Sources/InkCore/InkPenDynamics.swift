// InkCore — pen dynamics applied to filtered input points before they reach the outline builder.
//
// Fountain pen ("calligraphic nib"): pressure is modulated by
//  * speed — fast strokes are thinner (factor 1 → 0.55 at ≥ 1200 pt/s), and
//  * direction relative to a fixed nib angle (default 45°, rising to the right on screen):
//    moving along the nib edge gives a hairline, moving across it the full width.
// The factor is low-passed so width changes stay smooth. Other tools pass through unchanged.
// Pure value type: the same input sequence always gives the same output (live == committed).

import Foundation

public struct InkPenDynamics: Sendable {
    public var tool: InkTool
    /// Nib angle in radians (screen coordinates, y down). Default 45° rising to the right.
    public var nibAngle: Double
    /// Thinnest width factor across the nib (0…1).
    public var hairline: Double

    private var last: InkPoint?
    private var factor: Double = 1
    /// Tangent over the last ~2.5 screen pt (stable on tiny segments) and its anchor.
    private var tangent: InkVec?
    private var anchor: InkPoint?
    /// Running stroke length in screen points (page length × `scale`).
    private var screenLength: Double = 0
    /// Screen points per page point (zoom); dynamics thresholds are in screen points.
    public var scale: Double = 1
    /// Thinning of the stroke's outline options (for the minimum-width floor).
    public var thinning: Double = 0.75

    public init(tool: InkTool, nibAngle: Double = -Double.pi / 4, hairline: Double = 0.3) {
        self.tool = tool
        self.nibAngle = nibAngle
        self.hairline = hairline
    }

    public mutating func reset() {
        last = nil
        factor = 1
        screenLength = 0
        tangent = nil
        anchor = nil
    }

    /// Lowest pressure that keeps the outline ≥ `minWidth` × nominal width
    /// (perfect-freehand: diameter = size · (1 − t + 2t·p)).
    static func pressureFloor(thinning t: Double, minWidth: Double) -> Double {
        guard t > 1e-6 else { return 0 }
        return Swift.max(0, (t - (1 - minWidth)) / (2 * t))
    }

    public mutating func apply(_ p: InkPoint) -> InkPoint {
        guard tool == .pen, p.isFinite else { return p }
        defer { last = p }
        // Small strokes (letters, dots) keep ≥ 60 % of the nominal width.
        let floor = Self.pressureFloor(thinning: thinning, minWidth: 0.6)
        guard let l = last else {
            var out = p
            out.pressure = Swift.max(floor, Swift.min(1, p.pressure))
            return out
        }
        let d = p.vec - l.vec
        let len = d.length
        screenLength += len * scale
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
        // Directional (nib) and speed effects fade in only after ~20 screen pt, full by ~60 pt,
        // so small handwriting behaves like an ordinary pen.
        let weight = Swift.min(1, Swift.max(0, (screenLength - 20) / 40))
        var target = factor
        if len > 0.05, let tan = tangent {
            let dt = Swift.max(p.time - l.time, 1.0 / 240)
            let speed = len * scale / dt
            let velocity = 1 - 0.45 * Swift.min(1, speed / 1200)
            let nib = InkVec(cos(nibAngle), sin(nibAngle))
            let across = abs(tan.cross(nib))               // |sin(angle to the nib edge)|
            let direction = hairline + (1 - hairline) * across
            target = 1 + (velocity * direction - 1) * weight
        }
        factor += (target - factor) * 0.35
        var out = p
        let boosted = p.pressure * (1 + 0.35 * weight) * factor
        let minPressure = weight < 1 ? floor * (1 - weight) : 0
        out.pressure = Swift.max(Swift.max(0.02, minPressure), Swift.min(1, boosted))
        return out
    }
}
