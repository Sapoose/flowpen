// InkCore — FlowPen ink engine core. Foundation only (no CoreGraphics/UIKit).
// Basic geometry: vectors, input points, rectangles and a few distance / containment helpers.

import Foundation

// MARK: - InkVec

/// A 2D vector / point in page coordinates (PDF points at 1x zoom).
public struct InkVec: Equatable, Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double

    @inlinable public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    @inlinable public init(x: Double, y: Double) { self.x = x; self.y = y }

    public static let zero = InkVec(0, 0)

    @inlinable public static func + (a: InkVec, b: InkVec) -> InkVec { InkVec(a.x + b.x, a.y + b.y) }
    @inlinable public static func - (a: InkVec, b: InkVec) -> InkVec { InkVec(a.x - b.x, a.y - b.y) }
    @inlinable public static func * (a: InkVec, s: Double) -> InkVec { InkVec(a.x * s, a.y * s) }
    @inlinable public static func / (a: InkVec, s: Double) -> InkVec { InkVec(a.x / s, a.y / s) }
    @inlinable public static prefix func - (a: InkVec) -> InkVec { InkVec(-a.x, -a.y) }
    @inlinable public static func += (a: inout InkVec, b: InkVec) { a.x += b.x; a.y += b.y }

    /// Dot product.
    @inlinable public func dot(_ b: InkVec) -> Double { x * b.x + y * b.y }
    /// 2D cross product (z component).
    @inlinable public func cross(_ b: InkVec) -> Double { x * b.y - y * b.x }
    @inlinable public var lengthSquared: Double { x * x + y * y }
    @inlinable public var length: Double { (x * x + y * y).squareRoot() }
    /// Unit vector. Returns `.zero` for a zero-length vector (instead of NaN).
    @inlinable public var normalized: InkVec {
        let l = length
        return l > 0 ? InkVec(x / l, y / l) : .zero
    }
    /// Perpendicular, matching perfect-freehand's `per`: (y, -x).
    @inlinable public var perpendicular: InkVec { InkVec(y, -x) }
    @inlinable public func distance(to b: InkVec) -> Double { (self - b).length }
    @inlinable public func distanceSquared(to b: InkVec) -> Double { (self - b).lengthSquared }
    /// Linear interpolation from self to b.
    @inlinable public func lerp(to b: InkVec, _ t: Double) -> InkVec {
        InkVec(x + (b.x - x) * t, y + (b.y - y) * t)
    }
    /// Rotates self around center `c` by `r` radians.
    @inlinable public func rotated(around c: InkVec, by r: Double) -> InkVec {
        let s = sin(r), co = cos(r)
        let px = x - c.x, py = y - c.y
        return InkVec(px * co - py * s + c.x, px * s + py * co + c.y)
    }
    @inlinable public var isFinite: Bool { x.isFinite && y.isFinite }
}

// MARK: - InkPoint

/// One sampled input point. `pressure` is normalised 0...1 (0.5 = "unknown / mouse / finger");
/// `time` is seconds since the stroke started (or any monotonic clock).
public struct InkPoint: Equatable, Hashable, Codable, Sendable {
    public var x: Double
    public var y: Double
    public var pressure: Double
    public var time: Double

    @inlinable public init(x: Double, y: Double, pressure: Double = 0.5, time: Double = 0) {
        self.x = x; self.y = y; self.pressure = pressure; self.time = time
    }
    @inlinable public init(_ v: InkVec, pressure: Double = 0.5, time: Double = 0) {
        self.init(x: v.x, y: v.y, pressure: pressure, time: time)
    }
    @inlinable public var vec: InkVec {
        get { InkVec(x, y) }
        set { x = newValue.x; y = newValue.y }
    }
    /// Linear interpolation of all four components.
    @inlinable public func lerp(to b: InkPoint, _ t: Double) -> InkPoint {
        InkPoint(x: x + (b.x - x) * t, y: y + (b.y - y) * t,
                 pressure: pressure + (b.pressure - pressure) * t, time: time + (b.time - time) * t)
    }
    @inlinable public var isFinite: Bool { x.isFinite && y.isFinite && pressure.isFinite && time.isFinite }
}

// MARK: - InkRect

/// Axis-aligned rectangle. `InkRect.null` is the empty rect (union identity).
public struct InkRect: Equatable, Hashable, Codable, Sendable {
    public var minX: Double
    public var minY: Double
    public var maxX: Double
    public var maxY: Double

    @inlinable public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX; self.minY = minY; self.maxX = maxX; self.maxY = maxY
    }
    @inlinable public init(x: Double, y: Double, width: Double, height: Double) {
        self.init(minX: x, minY: y, maxX: x + width, maxY: y + height)
    }

    public static let null = InkRect(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)

    @inlinable public var isNull: Bool { minX > maxX || minY > maxY }
    @inlinable public var width: Double { isNull ? 0 : maxX - minX }
    @inlinable public var height: Double { isNull ? 0 : maxY - minY }
    @inlinable public var midX: Double { (minX + maxX) / 2 }
    @inlinable public var midY: Double { (minY + maxY) / 2 }

    /// Bounding box of a set of vectors.
    public init<S: Sequence>(bounding points: S) where S.Element == InkVec {
        var r = InkRect.null
        for p in points { r.include(p) }
        self = r
    }

    @inlinable public mutating func include(_ p: InkVec) {
        if p.x < minX { minX = p.x }
        if p.x > maxX { maxX = p.x }
        if p.y < minY { minY = p.y }
        if p.y > maxY { maxY = p.y }
    }
    @inlinable public func union(_ o: InkRect) -> InkRect {
        if isNull { return o }
        if o.isNull { return self }
        return InkRect(minX: Swift.min(minX, o.minX), minY: Swift.min(minY, o.minY),
                       maxX: Swift.max(maxX, o.maxX), maxY: Swift.max(maxY, o.maxY))
    }
    /// Grows (positive) or shrinks the rect on every side.
    @inlinable public func insetBy(_ d: Double) -> InkRect {
        if isNull { return self }
        return InkRect(minX: minX + d, minY: minY + d, maxX: maxX - d, maxY: maxY - d)
    }
    @inlinable public func outset(by d: Double) -> InkRect { insetBy(-d) }
    @inlinable public func intersects(_ o: InkRect) -> Bool {
        !isNull && !o.isNull && minX <= o.maxX && o.minX <= maxX && minY <= o.maxY && o.minY <= maxY
    }
    @inlinable public func contains(_ p: InkVec) -> Bool {
        p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY
    }
    @inlinable public func offsetBy(_ d: InkVec) -> InkRect {
        if isNull { return self }
        return InkRect(minX: minX + d.x, minY: minY + d.y, maxX: maxX + d.x, maxY: maxY + d.y)
    }
}

// MARK: - Distance / containment helpers

public enum InkMath {
    /// Distance from p to segment ab.
    @inlinable public static func distance(_ p: InkVec, segment a: InkVec, _ b: InkVec) -> Double {
        let ab = b - a
        let l2 = ab.lengthSquared
        if l2 <= 1e-18 { return p.distance(to: a) }
        let t = Swift.max(0, Swift.min(1, (p - a).dot(ab) / l2))
        return p.distance(to: a + ab * t)
    }

    /// Minimum distance between segments ab and cd (0 when they intersect).
    public static func distance(segment a: InkVec, _ b: InkVec, segment c: InkVec, _ d: InkVec) -> Double {
        if segmentsIntersect(a, b, c, d) { return 0 }
        return Swift.min(Swift.min(distance(a, segment: c, d), distance(b, segment: c, d)),
                         Swift.min(distance(c, segment: a, b), distance(d, segment: a, b)))
    }

    /// Proper or touching intersection test for segments ab and cd.
    public static func segmentsIntersect(_ a: InkVec, _ b: InkVec, _ c: InkVec, _ d: InkVec) -> Bool {
        let d1 = (b - a).cross(c - a), d2 = (b - a).cross(d - a)
        let d3 = (d - c).cross(a - c), d4 = (d - c).cross(b - c)
        if ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0)) {
            return true
        }
        return false   // collinear / touching cases are covered by the endpoint distances (== 0)
    }

    /// Distance from p to a polyline (a single point counts as a degenerate segment).
    public static func distance(_ p: InkVec, polyline: [InkVec]) -> Double {
        guard let first = polyline.first else { return .infinity }
        if polyline.count == 1 { return p.distance(to: first) }
        var best = Double.infinity
        for i in 1..<polyline.count {
            best = Swift.min(best, distance(p, segment: polyline[i - 1], polyline[i]))
        }
        return best
    }

    /// Even-odd point-in-polygon test (polygon implicitly closed).
    public static func polygonContains(_ polygon: [InkVec], _ p: InkVec) -> Bool {
        let n = polygon.count
        guard n >= 3 else { return false }
        var inside = false
        var j = n - 1
        for i in 0..<n {
            let a = polygon[i], b = polygon[j]
            if (a.y > p.y) != (b.y > p.y) {
                let xCross = (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x
                if p.x < xCross { inside.toggle() }
            }
            j = i
        }
        return inside
    }
}
