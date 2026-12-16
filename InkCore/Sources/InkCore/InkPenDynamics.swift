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

    public init(tool: InkTool, nibAngle: Double = -Double.pi / 4, hairline: Double = 0.3) {
        self.tool = tool
        self.nibAngle = nibAngle
        self.hairline = hairline
    }

    public mutating func reset() {
        last = nil
        factor = 1
    }

    public mutating func apply(_ p: InkPoint) -> InkPoint {
        guard tool == .pen, p.isFinite else { return p }
        defer { last = p }
        guard let l = last else { return p }
        let d = p.vec - l.vec
        let len = d.length
        var target = factor
        if len > 0.05 {
            let dt = Swift.max(p.time - l.time, 1.0 / 240)
            let speed = len / dt
            let velocity = 1 - 0.45 * Swift.min(1, speed / 1200)
            let nib = InkVec(cos(nibAngle), sin(nibAngle))
            let across = abs(d.cross(nib)) / len           // |sin(angle to the nib edge)|
            let direction = hairline + (1 - hairline) * across
            target = velocity * direction
        }
        factor += (target - factor) * 0.35
        var out = p
        out.pressure = Swift.max(0.02, Swift.min(1, p.pressure * factor * 1.35))
        return out
    }
}
