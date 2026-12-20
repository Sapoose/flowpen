import XCTest
@testable import InkCore

final class ModelTests: XCTestCase {
    func sampleDrawing() -> InkDrawing {
        InkDrawing(strokes: [
            InkStroke(tool: .pen, color: InkColor(rgba: 0x1E3A8AFF), width: 2.5, points: scribble(count: 500, seed: 3)),
            InkStroke(tool: .highlighter, color: InkColor(red: 1, green: 0.9, blue: 0, alpha: 0.35), width: 14,
                      points: line(from: 10, to: 300, y: 40, n: 200, pressure: 0.5)),
            InkStroke(tool: .pen, width: 3, points: [InkPoint(x: 50, y: 50, pressure: 0.7, time: 0)]),
        ])
    }

    func testBoundsCaching() {
        var s = InkStroke(width: 2, points: line(from: 0, to: 100, y: 10))
        XCTAssertEqual(s.pointBounds, InkRect(minX: 0, minY: 10, maxX: 100, maxY: 10))
        XCTAssertEqual(s.bounds, InkRect(minX: -2, minY: 8, maxX: 102, maxY: 12))
        s.points.append(InkPoint(x: 0, y: 200))
        XCTAssertEqual(s.pointBounds.maxY, 200)
        s.width = 4
        XCTAssertEqual(s.bounds.maxY, 204)
        let d = InkDrawing(strokes: [s, InkStroke(width: 1, points: [InkPoint(x: -50, y: 0)])])
        XCTAssertEqual(d.bounds.minX, -51)
    }

    func testColor() {
        let c = InkColor(red: 1, green: 0.5, blue: 0, alpha: 1)
        XCTAssertEqual(c.rgba, 0xFF80_00FF)
        XCTAssertEqual(c.green, 128.0 / 255, accuracy: 1e-12)
    }

    func testBinaryRoundTripAndSize() throws {
        let d = sampleDrawing()
        let data = d.serializedData()
        let back = try InkDrawing(serializedData: data)
        XCTAssertEqual(back.strokes.count, d.strokes.count)
        for (a, b) in zip(d.strokes, back.strokes) {
            XCTAssertEqual(a.id, b.id)
            XCTAssertEqual(a.tool, b.tool)
            XCTAssertEqual(a.color, b.color)
            XCTAssertEqual(a.width, b.width, accuracy: 0.005)
            XCTAssertEqual(a.points.count, b.points.count)
            for (p, q) in zip(a.points, b.points) {
                XCTAssertEqual(p.x, q.x, accuracy: 0.005 + 1e-9)
                XCTAssertEqual(p.y, q.y, accuracy: 0.005 + 1e-9)
                XCTAssertEqual(p.pressure, q.pressure, accuracy: 0.5 / 1024 + 1e-9)
                XCTAssertEqual(p.time, q.time, accuracy: 0.00005 + 1e-9)
            }
        }
        // Quantisation is idempotent: re-encoding is byte-identical, and quantized() predicts decode.
        XCTAssertEqual(back.serializedData(), data)
        XCTAssertEqual(back.strokes, d.strokes.map { $0.quantized() })
        let perPoint = Double(data.count) / Double(d.pointCount)
        print("[InkCore] binary: \(data.count) bytes for \(d.pointCount) points = \(String(format: "%.2f", perPoint)) B/pt")
        XCTAssertLessThan(perPoint, 12)
    }

    func testJSONRoundTripAndSize() throws {
        let d = sampleDrawing()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]      // deterministic key order for the byte comparison
        let json = try encoder.encode(d)
        let back = try JSONDecoder().decode(InkDrawing.self, from: json)
        XCTAssertEqual(back, try InkDrawing(serializedData: d.serializedData()))
        XCTAssertEqual(try encoder.encode(back), json)
        let perPoint = Double(json.count) / Double(d.pointCount)
        print("[InkCore] JSON: \(json.count) bytes for \(d.pointCount) points = \(String(format: "%.2f", perPoint)) B/pt")
        XCTAssertLessThan(perPoint, 40)
    }

    func testCorruptDataThrows() {
        XCTAssertThrowsError(try InkDrawing(serializedData: Data([1, 2, 3])))
        var data = sampleDrawing().serializedData()
        data[4] = 99
        XCTAssertThrowsError(try InkDrawing(serializedData: data)) { e in
            XCTAssertEqual(e as? InkSerializationError, .unsupportedVersion(99))
        }
        let good = sampleDrawing().serializedData()
        XCTAssertThrowsError(try InkDrawing(serializedData: good.prefix(good.count - 5)))
        XCTAssertEqual(try InkDrawing(serializedData: InkDrawing().serializedData()), InkDrawing())
    }

    func testLegacyImportFromSizes() throws {
        // PencilKit-like stroke: size grows from 1.5 to 3.5 pt, width 2.5, thinning 0.55.
        let legacy: [InkStroke.LegacyPoint] = (0..<20).map { (i: Int) -> InkStroke.LegacyPoint in
            let d = Double(i)
            let time: Double = 100 + d / 240
            let size: Double = 1.5 + d * 0.1053
            return (x: d * 5, y: 7, force: 1.0, timeOffset: time, size: size)
        }
        let s = try XCTUnwrap(InkStroke.fromLegacy(points: legacy, tool: .pen, color: .black, width: 2.5))
        XCTAssertEqual(s.points.count, 20)
        XCTAssertEqual(s.points[0].time, 0)
        XCTAssertEqual(s.points[19].time, 19.0 / 240, accuracy: 1e-9)
        for i in 1..<20 { XCTAssertGreaterThanOrEqual(s.points[i].pressure, s.points[i - 1].pressure) }
        // Rendered diameter reproduces the PencilKit size (where not clamped).
        for (p, l) in zip(s.points, legacy) {
            let d = 2 * PerfectFreehand.strokeRadius(size: 2.5, thinning: 0.55, pressure: p.pressure)
            if p.pressure > 0 && p.pressure < 1 { XCTAssertEqual(d, l.size, accuracy: 1e-9) }
        }
    }

    func testLegacyImportFromForceAndDefaults() throws {
        let legacy: [InkStroke.LegacyPoint] = (0..<10).map { (i: Int) -> InkStroke.LegacyPoint in
            let d = Double(i)
            return (x: d, y: 0, force: d * 0.4, timeOffset: d, size: 3)
        }
        let s = try XCTUnwrap(InkStroke.fromLegacy(points: legacy, tool: .pen, color: .black, width: 0))
        XCTAssertEqual(s.width, 3)                     // median size
        XCTAssertEqual(s.points[5].pressure, 2.0 / 4.166_666_666_666_667, accuracy: 1e-9)
        XCTAssertEqual(s.points[0].pressure, 0)
        // Constant size and force → nominal 0.5.
        let flat: [InkStroke.LegacyPoint] = [(0, 0, 1, 0, 14), (10, 0, 1, 0.1, 14), (.nan, 0, 1, 0.2, 14)]
        let h = try XCTUnwrap(InkStroke.fromLegacy(points: flat, tool: .highlighter, color: .black, width: 14))
        XCTAssertEqual(h.points.map { $0.pressure }, [0.5, 0.5])
        XCTAssertNil(InkStroke.fromLegacy(points: [], tool: .pen, color: .black, width: 2))
    }

    func testPenTypesRoundTrip() throws {
        let pts = (0..<20).map { InkPoint(x: Double($0) * 3, y: 10, pressure: 0.6, time: Double($0) / 100) }
        let d = InkDrawing(strokes: InkTool.allCases.map { InkStroke(tool: $0, width: 2.5, points: pts) })
        let back = try InkDrawing(serializedData: d.serializedData())
        XCTAssertEqual(back.strokes.map(\.tool), InkTool.allCases)
        for s in back.strokes { XCTAssertGreaterThan(s.outline().count, 4) }
        XCTAssertLessThan(InkStrokeOptions.forTool(.ballpoint, width: 2).thinning, InkStrokeOptions.forTool(.pen, width: 2).thinning)
    }

    func testFountainNibMakesDownStrokesThickerThanCrossStrokes() {
        func meanPressure(dx: Double, dy: Double) -> Double {
            var dyn = InkPenDynamics(tool: .pen)
            var sum = 0.0
            for i in 0..<70 {
                let p = dyn.apply(InkPoint(x: Double(i) * dx, y: Double(i) * dy, pressure: 0.7, time: Double(i) / 120))
                if i > 50 { sum += p.pressure }
            }
            return sum / 19
        }
        // Along the 45° nib (rising to the right) vs. across it, on a LARGE stroke (~300 pt): the
        // nib effect is full once the stroke's diagonal passes 140 screen pt; hairline 0.55.
        let along = meanPressure(dx: 3, dy: -3)
        let across = meanPressure(dx: 3, dy: 3)
        XCTAssertGreaterThan(across, along * 1.5)
        XCTAssertLessThan(across, along * 2)
        // Small strokes (a letter, ~30 screen pt): no nib or speed effect at all.
        var small = InkPenDynamics(tool: .pen)
        for i in 0..<12 {
            let p = small.apply(InkPoint(x: Double(i) * 2, y: Double(i) * -2, pressure: 0.7, time: Double(i) / 240))
            XCTAssertEqual(p.pressure, InkPenDynamics.calibrated(0.7), accuracy: 1e-9)
        }
        var ballpoint = InkPenDynamics(tool: .ballpoint)
        let p = InkPoint(x: 1, y: 2, pressure: 0.4, time: 0)
        XCTAssertEqual(ballpoint.apply(p), p)
    }

    func testTinyStrokeKeepsWidthAndEndsOnLastPoint() {
        for tool in [InkTool.pen, .ballpoint, .pencil] {
            let pipe = InkStrokePipeline(tool: tool, color: .black, width: 2.5, scale: 1.3)
            // A small "i" stem: 6 points over 4 pt, light pressure, slow.
            for i in 0..<6 {
                pipe.add(InkPoint(x: 100 + Double(i) * 0.1, y: 100 + Double(i) * 0.8, pressure: 0.15, time: Double(i) / 120))
            }
            let live = pipe.inputs
            let stroke = pipe.finish()
            XCTAssertEqual(stroke.points, live, "\(tool): commit must be the live input sequence (no pen-up snap)")
            // Width across a vertical stem = outline x-extent.
            let o = InkRect(bounding: stroke.outline())
            XCTAssertGreaterThanOrEqual(o.width, 0.6 * 2.5 * 0.98, "\(tool) tiny stroke too thin: \(o.width)")
            // Live outline at pen-up equals the committed outline (same options).
            XCTAssertEqual(stroke.strokeOptions().start.taper, .none)
        }
    }

    // MARK: Live stability (no retroactive changes, steady tip)

    private func tightCurve(rotated: Double = 0) -> [InkPoint] {
        // A small "a"/loop: 3 pt radius, 60 samples at 240 Hz, slight pressure variation.
        (0..<60).map { i in
            let t = Double(i) / 59 * 1.8 * .pi
            let x = 3 * cos(t) + Double(i) * 0.05, y = 3 * sin(t)
            let rx = x * cos(rotated) - y * sin(rotated), ry = x * sin(rotated) + y * cos(rotated)
            return InkPoint(x: 150 + rx, y: 150 + ry, pressure: 0.45 + 0.1 * sin(t * 3), time: Double(i) / 240)
        }
    }

    func testLiveBodyNeverChangesRetroactively() {
        for tool in [InkTool.pen, .ballpoint, .pencil] {
            let pipe = InkStrokePipeline(tool: tool, color: .black, width: 2.5, scale: 1.5)
            var previousLeft: [InkVec] = []
            for p in tightCurve() {
                pipe.add(p)
                let f = pipe.liveFrame()
                let left = Array(f.body.prefix(f.bodyLeftCount))
                // Every left-side outline point of the previous frame except its newest 4 must be
                // bit-identical now (frozen prefix; no end-noise skip in the live body).
                if previousLeft.count > 4 {
                    let stable = Array(previousLeft.dropLast(4))
                    XCTAssertEqual(Array(left.prefix(stable.count)), stable, "\(tool): drawn ink changed")
                }
                previousLeft = left
            }
        }
    }

    func testLiveTipIsRoundAndMovesForward() {
        let pipe = InkStrokePipeline(tool: .ballpoint, color: .black, width: 2.5, scale: 1.5)
        let raw = tightCurve()
        var lastTip: InkVec?
        for (i, p) in raw.enumerated() {
            pipe.add(p)
            let f = pipe.liveFrame()
            let tip = f.tail.last!
            XCTAssertLessThan(tip.distance(to: pipe.inputs.last!.vec), 1.0, "tip must sit at the newest point")
            if let lt = lastTip, i > 0 {
                let dir = (raw[i].vec - raw[i - 1].vec).normalized
                XCTAssertGreaterThan((tip - lt).dot(dir), -0.2, "tip jumped backwards at \(i)")
            }
            lastTip = tip
        }
        // Round tip: the same curve rotated gives the same tip radii (no direction dependence).
        let a = InkStrokePipeline(tool: .ballpoint, color: .black, width: 2.5, scale: 1)
        let b = InkStrokePipeline(tool: .ballpoint, color: .black, width: 2.5, scale: 1)
        for (p, q) in zip(tightCurve(), tightCurve(rotated: 1.1)) {
            a.add(p); b.add(q)
            XCTAssertEqual(a.liveFrame().tipRadius, b.liveFrame().tipRadius, accuracy: 1e-9)
        }
    }

    func testCommitEqualsFinalOutline() {
        let pipe = InkStrokePipeline(tool: .pen, color: .black, width: 2.5, scale: 1)
        for p in tightCurve() { pipe.add(p) }
        let live = pipe.inputs
        let stroke = pipe.finish()
        XCTAssertEqual(stroke.outline(), PerfectFreehand.stroke(stroke.points, options: pipe.commitOptions(length: stroke.length)))
        XCTAssertEqual(stroke.points, live)
        XCTAssertEqual(pipe.commitOptions(length: stroke.length).start.taper, .none, "pen-up only adds the end taper")
    }

    func testNoRetractionBehindTipOnSmallLoops() {
        // Cursive-like loops (r = 2–3 pt), 2 samples per frame: the previous frame's tip must still
        // be covered by the current frame's ink (body or round tail) — nothing retracts behind it.
        for (tool, scale) in [(InkTool.pen, 1.0), (.pen, 2.0), (.ballpoint, 1.0)] {
            let pipe = InkStrokePipeline(tool: tool, color: .black, width: 2.2, scale: scale)
            var prevTip: InkVec?
            var worst = 0.0
            var th = 0.0, t = 0.0
            while th < 6 * .pi {
                for _ in 0..<2 {
                    pipe.add(InkPoint(x: 20 + 1.0 * th - 2.5 * sin(th), y: 20 - 2.5 * cos(th), pressure: 0.5, time: t))
                    th += 0.12; t += 1.0 / 240
                }
                let f = pipe.liveFrame()
                if let p = prevTip, f.body.count > 2 {
                    var d = InkMath.polygonContains(f.body, p) ? 0 : Double.infinity
                    if f.tail.count == 1 { d = min(d, max(0, p.distance(to: f.tail[0]) - f.tipRadius)) }
                    for j in 0..<max(0, f.tail.count - 1) {
                        d = min(d, max(0, InkMath.distance(p, segment: f.tail[j], f.tail[j + 1]) - f.tipRadius))
                    }
                    worst = max(worst, d)
                }
                prevTip = f.tail.last
            }
            XCTAssertLessThan(worst, 0.05, "\(tool) @\(scale): ink retracted \(worst) pt behind the tip")
        }
    }
}
