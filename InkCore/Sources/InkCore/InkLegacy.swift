// InkCore — import of legacy PencilKit strokes as plain data.
//
// App side (PencilKit → tuples), recommended:
//   let t = pkStroke.transform
//   let pts = pkStroke.path.interpolatedPoints(by: .distance(1)).map { p in
//       let l = p.location.applying(t)
//       return (x: Double(l.x), y: Double(l.y), force: Double(p.force),
//               timeOffset: p.timeOffset, size: Double(max(p.size.width, p.size.height)))
//   }
// Use `interpolatedPoints` (on-curve samples), NOT the raw `PKStrokePath` elements: those are
// B-spline control points and do not lie on the rendered curve. Apply the stroke transform first.
// Colour: `pkStroke.ink.color` → RGBA; tool: `.marker` ink → `.highlighter`, everything else `.pen`.

import Foundation

extension InkStroke {
    public typealias LegacyPoint = (x: Double, y: Double, force: Double, timeOffset: Double, size: Double)

    /// Converts a PencilKit stroke (as plain tuples) to an `InkStroke`.
    ///
    /// Conversion rules:
    /// - Position: copied as-is (page coordinates). Non-finite points are dropped.
    /// - Time: `timeOffset` relative to the first point (seconds, clamped ≥ 0).
    /// - Pressure: PencilKit bakes pressure into the per-point `size` (≈ rendered width at that
    ///   point). When sizes vary and the tool thins, pressure is solved from perfect-freehand's
    ///   width law `diameter = width · (1 − thinning + 2·thinning·pressure)` so the new rendering
    ///   reproduces the old widths. Otherwise pressure = force / `maxForce` (clamped 0...1) when the
    ///   forces vary, else a constant 0.5 (= nominal width).
    /// - Width: `width` if > 0, otherwise the median point size (pressure 0.5 ↔ median width).
    /// - Parameters:
    ///   - thinning: the thinning the stroke will be rendered with (default: pen 0.55, highlighter 0).
    ///   - maxForce: force that maps to pressure 1 (Apple Pencil's UITouch maximumPossibleForce ≈ 4.17).
    /// - Returns: nil when no usable points remain.
    public static func fromLegacy(points legacy: [LegacyPoint], tool: InkTool, color: InkColor,
                                  width: Double, thinning: Double? = nil,
                                  maxForce: Double = 4.166_666_666_666_667) -> InkStroke? {
        let pts = legacy.filter { $0.x.isFinite && $0.y.isFinite }
        guard let first = pts.first else { return nil }
        let thin = thinning ?? (tool == .pen ? InkStrokeOptions.pen().thinning : 0)

        let sizes = pts.map { $0.size }.filter { $0.isFinite && $0 > 0 }
        let sorted = sizes.sorted()
        let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
        var w = width.isFinite && width > 0 ? width : median
        if !(w > 0) { w = tool == .pen ? 2.5 : 14 }

        let sizesVary = (sorted.last ?? 0) > (sorted.first ?? 0) * 1.05 + 1e-9
        let forces = pts.map { $0.force }.filter { $0.isFinite && $0 > 0 }
        let forcesVary = (forces.max() ?? 0) - (forces.min() ?? 0) > 1e-6

        let t0 = first.timeOffset.isFinite ? first.timeOffset : 0
        var out: [InkPoint] = []
        out.reserveCapacity(pts.count)
        for p in pts {
            var pressure = 0.5
            if sizesVary && abs(thin) > 1e-6 && p.size.isFinite && p.size > 0 {
                pressure = (p.size / w - 1 + thin) / (2 * thin)
            } else if forcesVary && p.force.isFinite && maxForce > 0 {
                pressure = p.force / maxForce
            }
            pressure = Swift.max(0, Swift.min(1, pressure.isFinite ? pressure : 0.5))
            let t = p.timeOffset.isFinite ? Swift.max(0, p.timeOffset - t0) : 0
            out.append(InkPoint(x: p.x, y: p.y, pressure: pressure, time: t))
        }
        return InkStroke(tool: tool, color: color, width: w, points: out)
    }
}
