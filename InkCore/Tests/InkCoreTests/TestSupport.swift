import Foundation
@testable import InkCore

/// Deterministic RNG (SplitMix64) so tests are reproducible on every platform.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func uniform() -> Double { Double(next() >> 11) / Double(1 << 53) }
    mutating func gaussian() -> Double {
        let u1 = Swift.max(1e-12, uniform()), u2 = uniform()
        return (-2 * log(u1)).squareRoot() * cos(2 * Double.pi * u2)
    }
}

/// Horizontal line from (x0, y) to (x1, y), `n` points, constant pressure.
func line(from x0: Double, to x1: Double, y: Double = 0, n: Int = 50, pressure: Double = 0.5) -> [InkPoint] {
    (0..<n).map { i in
        let t = Double(i) / Double(n - 1)
        return InkPoint(x: x0 + (x1 - x0) * t, y: y, pressure: pressure, time: t)
    }
}

/// A wobbly handwriting-like stroke.
func scribble(count: Int, seed: UInt64 = 1) -> [InkPoint] {
    var rng = SplitMix64(seed: seed)
    var pts: [InkPoint] = []
    var x = 0.0, y = 0.0, angle = 0.0
    for i in 0..<count {
        angle += (rng.uniform() - 0.5) * 0.6 + 0.05 * sin(Double(i) * 0.05)
        x += cos(angle) * 1.5 + rng.gaussian() * 0.2
        y += sin(angle) * 1.5 + rng.gaussian() * 0.2
        let p = 0.5 + 0.4 * sin(Double(i) * 0.03) + rng.gaussian() * 0.02
        pts.append(InkPoint(x: x, y: y, pressure: Swift.max(0, Swift.min(1, p)), time: Double(i) / 240))
    }
    return pts
}

/// Half-height of the outline near x (for horizontal strokes).
func halfWidth(of outline: [InkVec], nearX x: Double, window: Double = 3) -> Double {
    outline.filter { abs($0.x - x) < window }.map { abs($0.y) }.max() ?? 0
}

func polygonArea(_ p: [InkVec]) -> Double {
    guard p.count >= 3 else { return 0 }
    var a = 0.0
    for i in 0..<p.count { a += p[i].cross(p[(i + 1) % p.count]) }
    return abs(a) / 2
}

func timeIt(_ iterations: Int, _ body: () -> Void) -> Double {
    body() // warm-up
    let start = Date()
    for _ in 0..<iterations { body() }
    return Date().timeIntervalSince(start) / Double(iterations)
}
