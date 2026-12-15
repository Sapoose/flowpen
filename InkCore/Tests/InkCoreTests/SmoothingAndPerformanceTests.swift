import XCTest
@testable import InkCore

final class SmoothingTests: XCTestCase {
    struct Result { var rawRMS: Double; var filteredRMS: Double; var endLag: Double; var maxLag: Double }

    /// Straight diagonal line at `speed` pt/s sampled at 240 Hz with Gaussian jitter `sigma`.
    func run(speed: Double, sigma: Double, duration: Double = 1.0, params: InkSmoothingParameters = .pen) -> (Result, [InkPoint]) {
        var rng = SplitMix64(seed: 42)
        let dir = InkVec(3, 1).normalized, normal = dir.perpendicular
        var f = InkSmoothingFilter(parameters: params)
        var rawSq = 0.0, filtSq = 0.0, maxLag = 0.0, endLag = 0.0
        let n = Int(duration * 240)
        var out: [InkPoint] = []
        for i in 0...n {
            let t = Double(i) / 240
            let truth = InkVec(100, 100) + dir * (speed * t)
            let raw = truth + InkVec(rng.gaussian() * sigma, rng.gaussian() * sigma)
            let p = f.filter(InkPoint(raw, pressure: 0.5, time: t))
            out.append(p)
            if i > 24 {   // skip the first 0.1 s
                rawSq += pow((raw - truth).dot(normal), 2)
                filtSq += pow((p.vec - truth).dot(normal), 2)
            }
            let lag = (truth - p.vec).dot(dir)
            maxLag = max(maxLag, lag)
            endLag = lag
        }
        let m = Double(n - 24)
        out += f.finish()
        return (Result(rawRMS: (rawSq / m).squareRoot(), filteredRMS: (filtSq / m).squareRoot(),
                       endLag: endLag, maxLag: maxLag), out)
    }

    func testFilterReducesJitterWithBoundedLag() {
        for speed in [30.0, 150.0, 400.0, 1000.0] {
            let (r, out) = run(speed: speed, sigma: 0.5)
            print(String(format: "[InkCore] 1€ speed %6.0f pt/s: jitter RMS %.3f → %.3f (%.0f%%), end lag %.2f pt",
                         speed, r.rawRMS, r.filteredRMS, 100 * r.filteredRMS / r.rawRMS, r.endLag))
            XCTAssertLessThan(r.filteredRMS, r.rawRMS * (speed <= 150 ? 0.6 : speed <= 400 ? 0.7 : 0.85), "speed \(speed)")
            XCTAssertLessThan(r.endLag, 3.5, "lag must stay small at speed \(speed)")
            XCTAssertTrue(out.allSatisfy { $0.isFinite })
        }
    }

    func testFinishLandsOnRawEndPoint() {
        var f = InkSmoothingFilter()
        var last = InkPoint(x: 0, y: 0)
        for i in 0..<100 {
            last = InkPoint(x: Double(i) * 3, y: 0, pressure: 0.5, time: Double(i) / 240)
            _ = f.filter(last)
        }
        let tail = f.finish()
        XCTAssertFalse(tail.isEmpty)
        XCTAssertEqual(tail.last?.vec, last.vec)
        XCTAssertEqual(f.finish(), [])   // idempotent
    }

    func testFilterHandlesZeroDtAndStillPen() {
        var f = InkSmoothingFilter()
        var outs: [InkPoint] = []
        for i in 0..<50 {
            // Coalesced touches sometimes share timestamps; pen held almost still.
            outs.append(f.filter(InkPoint(x: 10 + Double(i % 2) * 0.3, y: 10, pressure: 0.5, time: Double(i / 3) / 240)))
        }
        XCTAssertTrue(outs.allSatisfy { $0.isFinite })
        let spread = outs.dropFirst(10).map { $0.x }
        XCTAssertLessThan(spread.max()! - spread.min()!, 0.2, "still pen jitter should be damped")
    }

    func testOffPassesThrough() {
        var f = InkSmoothingFilter(parameters: .off)
        let p = InkPoint(x: 1, y: 2, pressure: 0.3, time: 0)
        _ = f.filter(p)
        let q = InkPoint(x: 5, y: 9, pressure: 0.8, time: 0.01)
        XCTAssertEqual(f.filter(q), q)
    }
}

final class PerformanceTests: XCTestCase {
    #if DEBUG
    static let budget = 0.030       // debug builds are ~10–20× slower; real budget checked in release
    #else
    static let budget = 0.002
    #endif

    func testOutlinePerformance1000Points() {
        let pts = scribble(count: 1000, seed: 11)
        var o = InkStrokeOptions.pen(width: 2.5)
        o.last = true
        var outline: [InkVec] = []
        let full = timeIt(200) { outline = PerfectFreehand.stroke(pts, options: o) }
        XCTAssertFalse(outline.isEmpty)

        // Live drawing: per-frame cost of add + outline with the incremental builder.
        var live = o; live.last = false
        let b = InkLiveStrokeBuilder(options: live)
        var maxFrame = 0.0, total = 0.0
        for p in pts {
            let start = Date()
            b.add(p)
            _ = b.outline()
            let dt = Date().timeIntervalSince(start)
            maxFrame = max(maxFrame, dt); total += dt
        }
        print(String(format: "[InkCore] 1000-pt outline full: %.3f ms; live builder avg %.4f ms/frame, max %.3f ms",
                     full * 1000, total / Double(pts.count) * 1000, maxFrame * 1000))
        XCTAssertLessThan(full, Self.budget)
    }

    func testSerializationAndEraserPerformance() {
        let d = InkDrawing(strokes: (0..<200).map { i in
            InkStroke(width: 2.5, points: scribble(count: 150, seed: UInt64(i)).map {
                var p = $0; p.y += Double(i % 20) * 30; p.x += Double(i / 20) * 60; return p
            })
        })
        var data = Data()
        let enc = timeIt(10) { data = d.serializedData() }
        let dec = timeIt(10) { _ = try? InkDrawing(serializedData: data) }
        let path = (0..<40).map { InkVec(Double($0) * 15, Double($0) * 15) }
        let erase = timeIt(5) { _ = d.erasePartial(alongPath: path, radius: 6) }
        print(String(format: "[InkCore] 30k pts: encode %.2f ms, decode %.2f ms (%d bytes); partial erase 40-seg path %.2f ms",
                     enc * 1000, dec * 1000, data.count, erase * 1000))
    }
}
