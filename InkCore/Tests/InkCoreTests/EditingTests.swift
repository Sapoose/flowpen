import XCTest
@testable import InkCore

final class EditingTests: XCTestCase {
    func testWholeStrokeEraserHit() {
        let d = InkDrawing(strokes: [
            InkStroke(width: 2, points: line(from: 0, to: 100, y: 0)),
            InkStroke(width: 2, points: line(from: 0, to: 100, y: 50)),
            InkStroke(width: 2, points: [InkPoint(x: 200, y: 200)]),
        ])
        XCTAssertEqual(d.strokesHit(byEraserPath: [InkVec(50, -10), InkVec(50, 10)], radius: 2), [0])
        // Eraser passing between the lines misses both (gap 25 - 1 - 3 > 0).
        XCTAssertEqual(d.strokesHit(byEraserPath: [InkVec(0, 25), InkVec(100, 25)], radius: 3), [])
        // Long sweep hits both lines even though no eraser sample is near a stroke point.
        XCTAssertEqual(d.strokesHit(byEraserPath: [InkVec(30, -100), InkVec(30, 100)], radius: 1), [0, 1])
        // Single-sample eraser (tap) and dot stroke.
        XCTAssertEqual(d.strokesHit(byEraserPath: [InkVec(202, 201)], radius: 2), [2])
        XCTAssertEqual(d.erasingStrokes(alongPath: [InkVec(202, 201)], radius: 2).strokes.count, 2)
    }

    func testPartialEraserSplitsStroke() {
        let original = InkStroke(width: 2, points: line(from: 0, to: 100, y: 0, n: 11))   // samples every 10 pt
        let other = InkStroke(width: 2, points: line(from: 0, to: 100, y: 80))
        let d = InkDrawing(strokes: [original, other])
        // Vertical eraser through x = 55 (between samples 50 and 60), radius 4 → reach 5.
        let out = d.erasePartial(alongPath: [InkVec(55, -20), InkVec(55, 20)], radius: 4)
        XCTAssertEqual(out.strokes.count, 3)
        let left = out.strokes[0], right = out.strokes[1]
        XCTAssertEqual(out.strokes[2], other, "untouched stroke keeps identity")
        XCTAssertNotEqual(left.id, original.id)
        XCTAssertNotEqual(left.id, right.id)
        XCTAssertEqual(left.points.first!.x, 0, accuracy: 1e-9)
        XCTAssertEqual(left.points.last!.x, 50, accuracy: 0.01)          // cut exactly at 55 - 5
        XCTAssertEqual(right.points.first!.x, 60, accuracy: 0.01)        // 55 + 5
        XCTAssertEqual(right.points.last!.x, 100, accuracy: 1e-9)
        XCTAssertEqual(left.tool, original.tool)
        XCTAssertEqual(left.color, original.color)
        // Cut points interpolate time.
        XCTAssertEqual(right.points.first!.time, 0.6, accuracy: 0.01)
        // No surviving point lies within reach of the eraser.
        for s in out.strokes.prefix(2) { for p in s.points { XCTAssertGreaterThanOrEqual(abs(p.x - 55), 4.99) } }
    }

    func testPartialEraserMultipleCutsEndsAndFullRemoval() {
        let s = InkStroke(width: 1, points: line(from: 0, to: 100, n: 101))
        let d = InkDrawing(strokes: [s])
        // Zig-zag eraser crossing at x=20 and x=70 → 3 pieces.
        let path = [InkVec(20, -10), InkVec(20, 10), InkVec(70, 10), InkVec(70, -10)]
        let out = d.erasePartial(alongPath: path, radius: 2)
        XCTAssertEqual(out.strokes.count, 3)
        XCTAssertEqual(out.strokes.map { $0.points.count > 1 }, [true, true, true])
        // Eraser over the end trims it.
        let trimmed = d.erasePartial(alongPath: [InkVec(100, -5), InkVec(100, 5)], radius: 4.5)
        XCTAssertEqual(trimmed.strokes.count, 1)
        XCTAssertEqual(trimmed.strokes[0].points.last!.x, 95, accuracy: 0.01)
        // Eraser covering the whole stroke removes it.
        XCTAssertTrue(d.erasePartial(alongPath: [InkVec(0, 0), InkVec(100, 0)], radius: 3).isEmpty)
        // Missing eraser leaves the drawing unchanged.
        XCTAssertEqual(d.erasePartial(alongPath: [InkVec(0, 50), InkVec(100, 50)], radius: 3), d)
    }

    func testLassoSelection() {
        let square = [InkVec(0, 0), InkVec(100, 0), InkVec(100, 100), InkVec(0, 100)]
        let d = InkDrawing(strokes: [
            InkStroke(width: 2, points: line(from: 10, to: 90, y: 50)),          // fully inside
            InkStroke(width: 2, points: line(from: 40, to: 140, y: 20)),         // 60 % inside
            InkStroke(width: 2, points: line(from: 70, to: 170, y: 30)),         // 30 % inside
            InkStroke(width: 2, points: [InkPoint(x: 50, y: 90)]),               // dot inside
            InkStroke(width: 2, points: [InkPoint(x: 150, y: 90)]),              // dot outside
            InkStroke(width: 2, points: [InkPoint(x: 90, y: 10), InkPoint(x: 120, y: 10)]),   // short, one inside
        ])
        XCTAssertEqual(d.strokes(inLasso: square), [0, 1, 3, 5])
        XCTAssertEqual(d.strokes(inLasso: square, threshold: 0.9), [0, 3, 5])
        // Concave lasso (U shape): stroke across the notch is not selected.
        let u = [InkVec(0, 0), InkVec(30, 0), InkVec(30, 70), InkVec(70, 70), InkVec(70, 0), InkVec(100, 0),
                 InkVec(100, 100), InkVec(0, 100)]
        let d2 = InkDrawing(strokes: [InkStroke(width: 2, points: line(from: 35, to: 65, y: 30)),
                                      InkStroke(width: 2, points: line(from: 35, to: 65, y: 85))])
        XCTAssertEqual(d2.strokes(inLasso: u), [1])
    }

    func testTranslate() {
        let a = InkStroke(width: 2, points: line(from: 0, to: 10))
        let b = InkStroke(width: 2, points: line(from: 0, to: 10, y: 5))
        let d = InkDrawing(strokes: [a, b])
        let moved = d.translating(strokesAt: [1], by: InkVec(3, 4))
        XCTAssertEqual(moved.strokes[0], a)
        XCTAssertEqual(moved.strokes[1].points[0].x, 3)
        XCTAssertEqual(moved.strokes[1].pointBounds.minY, 9)
        XCTAssertEqual(moved.strokes[1].id, b.id)
        let byID = d.translating(strokeIDs: [a.id], by: InkVec(0, -1))
        XCTAssertEqual(byID.strokes[0].pointBounds.minY, -1)
        XCTAssertEqual(byID.strokes[1], b)
    }

    func testShiftForInsertedAndRemovedSpace() {
        let above = InkStroke(width: 2, points: line(from: 0, to: 100, y: 50))
        let inside = InkStroke(width: 2, points: line(from: 0, to: 100, y: 210))
        let below = InkStroke(width: 2, points: line(from: 0, to: 100, y: 400))
        let d = InkDrawing(strokes: [above, inside, below])

        let inserted = d.shiftStrokes(below: 200, by: 100)
        XCTAssertEqual(inserted.strokes[0], above)
        XCTAssertEqual(inserted.strokes[1].pointBounds.minY, 310)
        XCTAssertEqual(inserted.strokes[2].pointBounds.minY, 500)

        // Remove the band 200...300: ink inside is dropped, ink below moves up.
        let removed = d.shiftStrokes(below: 300, by: -100, removingBetween: 200...300)
        XCTAssertEqual(removed.strokes.count, 2)
        XCTAssertEqual(removed.strokes[0], above)
        XCTAssertEqual(removed.strokes[1].pointBounds.minY, 300)
        XCTAssertEqual(d.strokeCount(withMidYIn: 200...300), 1)
    }

    func testSimplification() {
        // Straight constant-pressure line collapses to its endpoints.
        let straight = InkStroke(width: 2, points: line(from: 0, to: 500, n: 1000))
        XCTAssertEqual(straight.simplified().points.count, 2)

        // A circle keeps enough points to stay within tolerance.
        let circle = (0...720).map { i -> InkPoint in
            let a = Double(i) / 720 * 2 * Double.pi
            return InkPoint(x: 50 * cos(a), y: 50 * sin(a), pressure: 0.5, time: Double(i))
        }
        let sc = InkSimplify.rdp(circle, tolerance: 0.05)
        XCTAssertLessThan(sc.count, circle.count / 3)
        let poly = sc.map { $0.vec }
        for p in circle { XCTAssertLessThanOrEqual(InkMath.distance(p.vec, polyline: poly), 0.05 + 1e-9) }

        // Pressure changes along a straight line are preserved.
        var ramp = line(from: 0, to: 100, n: 101)
        for i in 50..<101 { ramp[i].pressure = 0.9 }
        let sr = InkSimplify.rdp(ramp)
        XCTAssertGreaterThan(sr.count, 2)
        XCTAssertTrue(sr.contains { abs($0.pressure - 0.9) < 1e-9 && abs($0.x - 50) < 1.01 })
        XCTAssertEqual(sr.first, ramp.first)
        XCTAssertEqual(sr.last, ramp.last)
    }
}
