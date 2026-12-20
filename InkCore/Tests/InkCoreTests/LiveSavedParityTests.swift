import XCTest
@testable import InkCore

/// The saved stroke must render like the last live frame (no ink lost / added at pen-up), and
/// small handwriting must keep a natural, even width.
final class LiveSavedParityTests: XCTestCase {
    // MARK: Rasteriser (nonzero fill of the outline; tail = capped polyline of tipRadius)

    struct Grid {
        var x0: Double, y0: Double, g: Double, nx: Int, ny: Int
        func center(_ k: Int) -> InkVec { InkVec(x0 + (Double(k % nx) + 0.5) * g, y0 + (Double(k / nx) + 0.5) * g) }
    }

    static func fill(_ o: [InkVec], _ grid: Grid, into m: inout [Bool]) {
        guard o.count > 2 else { return }
        for r in 0..<grid.ny {
            let y = grid.y0 + (Double(r) + 0.5) * grid.g
            var xs: [(Double, Int)] = []
            for j in o.indices {
                let a = o[j], b = o[(j + 1) % o.count]
                if (a.y <= y) != (b.y <= y) {
                    let t = (y - a.y) / (b.y - a.y)
                    xs.append((a.x + t * (b.x - a.x), b.y > a.y ? 1 : -1))
                }
            }
            xs.sort { $0.0 < $1.0 }
            var w = 0
            for k in 0..<max(0, xs.count - 1) {
                w += xs[k].1
                guard w != 0 else { continue }
                let c0 = max(0, Int(((xs[k].0 - grid.x0) / grid.g - 0.5).rounded(.up)))
                let c1 = min(grid.nx - 1, Int(((xs[k + 1].0 - grid.x0) / grid.g - 0.5).rounded(.down)))
                if c0 <= c1 { for c in c0...c1 { m[r * grid.nx + c] = true } }
            }
        }
    }

    static func cover(_ f: InkLiveFrame, _ grid: Grid) -> [Bool] {
        var m = [Bool](repeating: false, count: grid.nx * grid.ny)
        fill(f.body, grid, into: &m)
        let r = f.tipRadius
        for k in m.indices where !m[k] {
            let p = grid.center(k)
            if f.roundTip {
                if f.tail.count == 1 { if p.distance(to: f.tail[0]) <= r { m[k] = true }; continue }
                for j in 0..<max(0, f.tail.count - 1) where InkMath.distance(p, segment: f.tail[j], f.tail[j + 1]) <= r {
                    m[k] = true; break
                }
            } else {
                // Butt caps, round joins.
                for j in 0..<max(0, f.tail.count - 1) {
                    let a = f.tail[j], b = f.tail[j + 1], ab = b - a
                    let l2 = ab.dot(ab)
                    guard l2 > 0 else { continue }
                    let t = (p - a).dot(ab) / l2
                    if t >= 0, t <= 1, InkMath.distance(p, segment: a, b) <= r { m[k] = true; break }
                    // Round join: the wedge past the end of the previous segment and before the
                    // start of this one (not a full disk, which would overshoot a butt cap).
                    if j > 0, p.distance(to: a) <= r, (p - a).dot(a - f.tail[j - 1]) >= 0, (p - a).dot(ab) <= 0 {
                        m[k] = true; break
                    }
                }
            }
        }
        return m
    }

    /// Symmetric difference / union of live-final-frame ink vs saved-stroke ink.
    static func liveVsSaved(tool: InkTool, width: Double, scale: Double,
                            raws: [InkPoint]) -> (diff: Double, liveArea: Double, savedArea: Double) {
        let pipe = InkStrokePipeline(tool: tool, color: .black, width: width, scale: scale)
        for r in raws { pipe.add(r) }
        let live = pipe.liveFrame()
        let saved = pipe.finish().outline()
        var box = InkRect.null
        for v in saved + live.body + live.tail { box.include(v) }
        let pad = width * 1.5
        let g = width / 50
        let grid = Grid(x0: box.minX - pad, y0: box.minY - pad, g: g,
                        nx: Int((box.width + 2 * pad) / g) + 1, ny: Int((box.height + 2 * pad) / g) + 1)
        let a = cover(live, grid)
        var b = [Bool](repeating: false, count: a.count)
        fill(saved, grid, into: &b)
        var x = 0, u = 0, la = 0, sa = 0
        for k in a.indices {
            if a[k] != b[k] { x += 1 }
            if a[k] || b[k] { u += 1 }
            if a[k] { la += 1 }
            if b[k] { sa += 1 }
        }
        return (Double(x) / Double(max(u, 1)), Double(la) * g * g, Double(sa) * g * g)
    }

    static func sample(_ dur: Double, pressure: @escaping (Double) -> Double = { _ in 0.7 },
                       _ path: (Double) -> InkVec) -> [InkPoint] {
        let n = max(1, Int(dur * 240))
        return (0...n).map { i in
            let u = Double(i) / Double(n)
            let v = path(u)
            return InkPoint(x: v.x, y: v.y, pressure: pressure(u), time: Double(i) / 240)
        }
    }

    // Small handwriting shapes (page pt), written zoomed in.
    static let shapes: [(String, [InkPoint])] = [
        ("s", sample(0.25) { u in
            if u < 0.5 {
                let th = -0.2 - u / 0.5 * Double.pi * 0.9
                return InkVec(10 + 1.4 * cos(th + .pi), 8.6 + 1.4 * sin(th + .pi))
            }
            let th = -Double.pi / 2 + (u - 0.5) / 0.5 * Double.pi * 1.2
            return InkVec(10 + 1.5 * cos(th), 11.4 + 1.5 * sin(th))
        }),
        ("o-loop", sample(0.3, pressure: { 0.6 + 0.2 * sin($0 * 9) }) { u in
            let th = u * 2.1 * Double.pi
            return InkVec(10 + 1.6 * cos(th) + u * 0.4, 10 + 1.8 * sin(th))
        }),
        ("hook", sample(0.2) { u in
            u < 0.85 ? InkVec(10 + 8 * u / 0.85, 10)
                : InkVec(18 - 1.2 * (u - 0.85) / 0.15, 10 + 0.8 * (u - 0.85) / 0.15)
        }),
        ("eq-bar", sample(0.12, pressure: { 0.55 + 0.3 * $0 }) { u in InkVec(10 + 5 * u, 10 + 0.1 * u) }),
        ("cursive", sample(0.6) { u in
            let th = u * 6 * Double.pi
            return InkVec(10 + 6 * u * 2 - 1.2 * sin(th), 10 - 1.4 * cos(th))
        }),
        ("dot", sample(1.0 / 120) { u in InkVec(10 + 0.1 * u, 10) }),
        ("i-stem", sample(0.05, pressure: { _ in 0.3 }) { u in InkVec(10 + 0.2 * u, 10 + 3 * u) }),
    ]

    func testSavedStrokeMatchesLastLiveFrame() {
        var worst = 0.0
        for tool in [InkTool.pen, .ballpoint, .pencil] {
            for scale in [3.8, 1.5] {
                for (name, raws) in Self.shapes {
                    let r = Self.liveVsSaved(tool: tool, width: 1.8, scale: scale, raws: raws)
                    worst = max(worst, r.diff)
                    XCTAssertLessThan(r.diff, 0.01, "\(tool) \(name) @\(scale): live vs saved differ \(r.diff * 100)%")
                    XCTAssertGreaterThan(r.savedArea, 0, "\(tool) \(name): saved stroke has no ink")
                }
            }
        }
        // Highlighter (flat caps, butt-capped live tail).
        for (name, raws) in Self.shapes where name == "hook" || name == "eq-bar" {
            let scaled = raws.map { InkPoint(x: $0.x * 8, y: $0.y * 8, pressure: $0.pressure, time: $0.time) }
            let r = Self.liveVsSaved(tool: .highlighter, width: 18, scale: 1, raws: scaled)
            worst = max(worst, r.diff)
            XCTAssertLessThan(r.diff, 0.01, "highlighter \(name): live vs saved differ \(r.diff * 100)%")
        }
        print(String(format: "[InkCore] live vs saved: worst symmetric difference %.3f%%", worst * 100))
    }

    func testSavedStrokeKeepsEndInk() {
        // Points near the end are no longer dropped: the saved "s" covers the whole live ink.
        let raws = Self.shapes[0].1
        let r = Self.liveVsSaved(tool: .pen, width: 1.8, scale: 3.8, raws: raws)
        XCTAssertGreaterThan(r.savedArea, r.liveArea * 0.99)
    }

    // MARK: Width of small handwriting

    func testTypicalPressureGivesNominalWidth() {
        // A short vertical stem written with ordinary pressure (0.7) is ≈ the nominal width.
        let pipe = InkStrokePipeline(tool: .pen, color: .black, width: 1.8, scale: 3.8)
        for p in Self.sample(0.1, { u in InkVec(10, 10 + 4 * u) }) { pipe.add(p) }
        let s = pipe.finish()
        let out = s.outline().filter { $0.y > 11 && $0.y < 13 }
        let w = (out.map(\.x).max() ?? 0) - (out.map(\.x).min() ?? 0)
        XCTAssertEqual(w, 1.8, accuracy: 0.15, "typical pressure should draw the nominal width")
        // Hardest press is at most ≈ 1.3 × nominal.
        let hard = InkStrokePipeline(tool: .pen, color: .black, width: 1.8, scale: 3.8)
        for p in Self.sample(0.1, pressure: { _ in 1 }, { u in InkVec(10, 10 + 4 * u) }) { hard.add(p) }
        let ho = hard.finish().outline().filter { $0.y > 11 && $0.y < 13 }
        let hw = (ho.map(\.x).max() ?? 0) - (ho.map(\.x).min() ?? 0)
        XCTAssertLessThan(hw, 1.8 * 1.35)
        // Hover preview shows that typical width.
        XCTAssertEqual(InkStrokeOptions.typicalDiameter(.pen, width: 1.8), 1.8, accuracy: 1e-9)
    }

    func testSmallBarHasEvenWidth() {
        // "=" bar, 5 pt at 3.8× zoom, fast: no nib / speed thinning inside small strokes.
        let pipe = InkStrokePipeline(tool: .pen, color: .black, width: 1.8, scale: 3.8)
        for p in Self.sample(0.06, { u in InkVec(10 + 5 * u, 10) }) { pipe.add(p) }
        let o = pipe.finish().outline()
        let widths = stride(from: 11.0, through: 14.0, by: 0.5).map { x -> Double in
            let near = o.filter { abs($0.x - x) < 0.2 }.map(\.y)
            return (near.max() ?? 0) - (near.min() ?? 0)
        }
        XCTAssertGreaterThan(widths.min()!, widths.max()! * 0.9, "bar width varies: \(widths)")
    }

    func testOutlineDensityIsBounded() {
        // Dense outline for round curves, but never more than ~1 point per stroke point per side.
        let pts = scribble(count: 1000, seed: 5)
        let s = InkStroke(tool: .pen, width: 1.8, points: pts)
        XCTAssertLessThan(s.outline().count, 2 * pts.count + 80)
    }
}
