import XCTest
@testable import InkCore

final class PerfectFreehandTests: XCTestCase {
    func opts(size: Double = 10, thinning: Double = 0.55) -> InkStrokeOptions {
        var o = InkStrokeOptions.pen(width: size)
        o.thinning = thinning
        o.last = true
        return o
    }

    func assertSane(_ outline: [InkVec], file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThan(outline.count, 3, file: file, line: line)
        XCTAssertTrue(outline.allSatisfy { $0.isFinite }, "NaN/inf in outline", file: file, line: line)
        XCTAssertGreaterThan(polygonArea(outline), 0, file: file, line: line)
    }

    func testEmptyAndZeroSize() {
        XCTAssertEqual(PerfectFreehand.stroke([], options: opts()), [])
        var o = opts(); o.size = 0
        XCTAssertEqual(PerfectFreehand.stroke(line(from: 0, to: 10), options: o), [])
    }

    func testLineOutlineIsSaneAndCoversStroke() {
        let o = PerfectFreehand.stroke(line(from: 0, to: 200), options: opts())
        assertSane(o)
        let box = InkRect(bounding: o)
        // Round caps extend roughly one radius beyond the ends.
        XCTAssertEqual(box.minX, -5, accuracy: 1.5)
        XCTAssertEqual(box.maxX, 205, accuracy: 1.5)
        XCTAssertEqual(halfWidth(of: o, nearX: 100, window: 6), 5, accuracy: 0.3)   // p=0.5 → radius size/2
    }

    func testClosedPolygonHasNoBigGap() {
        // Consecutive outline points (including last→first) should be close relative to the size.
        for pts in [line(from: 0, to: 200), scribble(count: 300)] {
            let o = PerfectFreehand.stroke(pts, options: opts())
            assertSane(o)
            var maxGap = 0.0
            for i in 0..<o.count { maxGap = max(maxGap, o[i].distance(to: o[(i + 1) % o.count])) }
            XCTAssertLessThan(maxGap, 15, "outline should be a closed ring without long jumps")
        }
    }

    func testWidthScalesWithPressure() {
        let light = PerfectFreehand.stroke(line(from: 0, to: 200, pressure: 0.2), options: opts())
        let heavy = PerfectFreehand.stroke(line(from: 0, to: 200, pressure: 0.9), options: opts())
        let wl = halfWidth(of: light, nearX: 100, window: 6)
        let wh = halfWidth(of: heavy, nearX: 100, window: 6)
        XCTAssertEqual(wl, 10 * (0.5 - 0.55 * (0.5 - 0.2)), accuracy: 0.2)
        XCTAssertEqual(wh, 10 * (0.5 - 0.55 * (0.5 - 0.9)), accuracy: 0.2)
        // Constant width without thinning.
        let flat = PerfectFreehand.stroke(line(from: 0, to: 200, pressure: 0.9), options: opts(thinning: 0))
        XCTAssertEqual(halfWidth(of: flat, nearX: 100, window: 6), 5, accuracy: 0.2)
    }

    func testTapering() {
        var o = opts()
        o.start.taper = .distance(60)
        o.end.taper = .distance(60)
        let out = PerfectFreehand.stroke(line(from: 0, to: 200, n: 200), options: o)
        assertSane(out)
        let mid = halfWidth(of: out, nearX: 100, window: 6)
        XCTAssertLessThan(halfWidth(of: out, nearX: 4), mid * 0.5)
        XCTAssertLessThan(halfWidth(of: out, nearX: 196), mid * 0.5)
        // Tapered ends do not get round caps beyond the ends.
        let box = InkRect(bounding: out)
        XCTAssertGreaterThan(box.minX, -1)
        XCTAssertLessThan(box.maxX, 201)
        // Full taper works too.
        o.start.taper = .full; o.end.taper = .full
        assertSane(PerfectFreehand.stroke(line(from: 0, to: 200, n: 200), options: o))
    }

    func testDotStrokes() {
        let one = PerfectFreehand.stroke([InkPoint(x: 10, y: 10, pressure: 0.5)], options: opts())
        assertSane(one)
        for v in one { XCTAssertLessThan(v.distance(to: InkVec(10.5, 10.5)), 7) }
        let box = InkRect(bounding: one)
        XCTAssertGreaterThan(box.width, 7)   // ≈ diameter 10

        // All-duplicate input still renders a dot.
        let dup = PerfectFreehand.stroke(Array(repeating: InkPoint(x: 5, y: 5), count: 20), options: opts())
        assertSane(dup)
        XCTAssertGreaterThan(InkRect(bounding: dup).width, 7)

        // Live (not last) single point also draws.
        var live = opts(); live.last = false
        assertSane(PerfectFreehand.stroke([InkPoint(x: 0, y: 0)], options: live))
    }

    func testTwoPointStroke() {
        let o = PerfectFreehand.stroke([InkPoint(x: 0, y: 0), InkPoint(x: 30, y: 0)], options: opts())
        assertSane(o)
        let box = InkRect(bounding: o)
        XCTAssertEqual(box.maxX, 35, accuracy: 1.5)
        XCTAssertEqual(box.minX, -5, accuracy: 1.5)
    }

    func testDuplicatePointsAndNaNAreIgnored() {
        var pts: [InkPoint] = []
        for p in line(from: 0, to: 100, n: 30) { pts.append(p); pts.append(p) }
        pts.insert(InkPoint(x: .nan, y: 3), at: 10)
        let o = PerfectFreehand.stroke(pts, options: opts())
        assertSane(o)
        XCTAssertEqual(o.count, PerfectFreehand.stroke(pts.filter { $0.isFinite }, options: opts()).count)
    }

    func testSharpCornerProducesFiniteOutline() {
        // A hairpin: forward then straight back.
        let pts = line(from: 0, to: 100, n: 40) + line(from: 100, to: 0, y: 0.01, n: 40)
        assertSane(PerfectFreehand.stroke(pts, options: opts()))
    }

    func testFlatCapsForHighlighter() {
        var o = InkStrokeOptions.highlighter(width: 14)
        o.last = true
        let out = PerfectFreehand.stroke(line(from: 0, to: 100), options: o)
        assertSane(out)
        let box = InkRect(bounding: out)
        XCTAssertEqual(box.minX, 0, accuracy: 0.6)       // no round cap overshoot
        XCTAssertEqual(box.maxX, 100, accuracy: 0.6)
        XCTAssertEqual(box.height, 14, accuracy: 0.3)
    }

    func testStrokePointsStreamlineAndMinimumLength() {
        let sp = PerfectFreehand.strokePoints(line(from: 0, to: 100, n: 101), options: opts())
        XCTAssertEqual(sp.first?.point, InkVec(0, 0))
        // running length is monotonic, vectors are unit length
        for i in 1..<sp.count {
            XCTAssertGreaterThan(sp[i].runningLength, sp[i - 1].runningLength)
            XCTAssertEqual(sp[i].vector.length, 1, accuracy: 1e-9)
        }
        // last: true pins the end point exactly
        XCTAssertEqual(sp.last!.point.x, 100, accuracy: 1e-9)
        // first point's vector copies the second's
        XCTAssertEqual(sp[0].vector, sp[1].vector)
    }

    // MARK: Live builder

    func testLiveBuilderMatchesFullRecompute() {
        let configs: [InkStrokeOptions] = {
            var a = InkStrokeOptions.pen(width: 3)
            var b = InkStrokeOptions.pen(width: 6); b.end.taper = .distance(20); b.start.taper = .distance(10)
            var c = InkStrokeOptions(); c.simulatePressure = true   // TS defaults
            var d = InkStrokeOptions.highlighter(width: 14)
            var e = InkStrokeOptions.pen(width: 3); e.end.taper = .full
            a.last = false; b.last = false; d.last = false
            return [a, b, c, d, e]
        }()
        let pts = scribble(count: 400, seed: 7)
        for (ci, o) in configs.enumerated() {
            let b = InkLiveStrokeBuilder(options: o)
            for (i, p) in pts.enumerated() {
                b.add(p)
                if i % 3 == 0 || i < 30 {
                    var full = o; full.last = false
                    XCTAssertEqual(b.outline(), PerfectFreehand.stroke(Array(pts[0...i]), options: full),
                                   "config \(ci) step \(i)")
                }
            }
            var fin = o; fin.last = true
            XCTAssertEqual(b.outline(last: true), PerfectFreehand.stroke(pts, options: fin), "config \(ci) final")
        }
    }

    func testLiveBuilderResetAndDuplicates() {
        let b = InkLiveStrokeBuilder(options: .pen(width: 3))
        for p in scribble(count: 50) { b.add(p); b.add(p) }
        XCTAssertEqual(b.outline(), PerfectFreehand.stroke(b.inputs, options: .pen(width: 3)))
        b.reset()
        XCTAssertTrue(b.isEmpty)
        XCTAssertEqual(b.outline(), [])
        b.add(InkPoint(x: 1, y: 1))
        XCTAssertFalse(b.outline().isEmpty)
    }
}
