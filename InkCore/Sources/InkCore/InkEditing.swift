// InkCore — hit testing and editing: stroke eraser, pixel (splitting) eraser, lasso, translate,
// shift for inserted/removed page space, and storage simplification.

import Foundation

// MARK: - Hit testing

extension InkStroke {
    /// True if the stroke's ink comes within `radius` of the polyline `path`
    /// (stroke ink = centre line ± width/2).
    public func isHit(byPath path: [InkVec], radius: Double) -> Bool {
        guard !path.isEmpty, !points.isEmpty else { return false }
        let reach = radius + width * 0.5
        let pathBox = InkRect(bounding: path).outset(by: reach)
        guard pathBox.intersects(pointBounds) else { return false }
        let pts = points
        if pts.count == 1 || path.count == 1 {
            // Point vs polyline in whichever direction is degenerate.
            if pts.count == 1 { return InkMath.distance(pts[0].vec, polyline: path) <= reach }
            return InkMath.distance(path[0], polyline: positions) <= reach
        }
        for j in 1..<path.count {
            let a = path[j - 1], b = path[j]
            let segBox = InkRect(bounding: [a, b]).outset(by: reach)
            guard segBox.intersects(pointBounds) else { continue }
            for i in 1..<pts.count {
                let c = pts[i - 1].vec, d = pts[i].vec
                // cheap reject
                if Swift.max(c.x, d.x) < segBox.minX || Swift.min(c.x, d.x) > segBox.maxX ||
                    Swift.max(c.y, d.y) < segBox.minY || Swift.min(c.y, d.y) > segBox.maxY { continue }
                if InkMath.distance(segment: a, b, segment: c, d) <= reach { return true }
            }
        }
        return false
    }
}

extension InkDrawing {
    /// Indices of strokes touched by the eraser polyline (whole-stroke eraser).
    public func strokesHit(byEraserPath path: [InkVec], radius: Double) -> [Int] {
        strokes.indices.filter { strokes[$0].isHit(byPath: path, radius: radius) }
    }

    /// Removes the strokes touched by the eraser polyline (whole-stroke eraser).
    public func erasingStrokes(alongPath path: [InkVec], radius: Double) -> InkDrawing {
        let hit = Set(strokesHit(byEraserPath: path, radius: radius))
        return InkDrawing(strokes: strokes.enumerated().filter { !hit.contains($0.offset) }.map { $0.element })
    }

    /// Indices of strokes selected by a closed lasso polygon. A stroke is selected when at least
    /// `threshold` of its points lie inside; strokes with ≤ `shortStrokePointCount` points (dots,
    /// taps) are selected when any point is inside.
    public func strokes(inLasso polygon: [InkVec], threshold: Double = 0.5,
                        shortStrokePointCount: Int = 3) -> [Int] {
        guard polygon.count >= 3 else { return [] }
        let box = InkRect(bounding: polygon)
        var result: [Int] = []
        for (i, s) in strokes.enumerated() where !s.points.isEmpty && s.pointBounds.intersects(box) {
            var inside = 0
            for p in s.points where box.contains(p.vec) && InkMath.polygonContains(polygon, p.vec) { inside += 1 }
            if s.points.count <= shortStrokePointCount {
                if inside > 0 { result.append(i) }
            } else if Double(inside) >= threshold * Double(s.points.count) {
                result.append(i)
            }
        }
        return result
    }

    /// Moves the given strokes by `delta`.
    public func translating(strokesAt indices: [Int], by delta: InkVec) -> InkDrawing {
        var out = self
        for i in Set(indices) where out.strokes.indices.contains(i) {
            out.strokes[i] = out.strokes[i].translated(by: delta)
        }
        return out
    }

    /// Moves the strokes with the given ids by `delta`.
    public func translating(strokeIDs ids: Set<UUID>, by delta: InkVec) -> InkDrawing {
        var out = self
        for i in out.strokes.indices where ids.contains(out.strokes[i].id) {
            out.strokes[i] = out.strokes[i].translated(by: delta)
        }
        return out
    }

    /// Inserted / removed page space (same rule as the PencilKit version): strokes whose render-bounds
    /// midY lies in `removingBetween` are dropped; strokes whose midY ≥ `y` move by `dy`; others stay.
    /// Insert space at y: `shiftStrokes(below: y, by: h)`.
    /// Remove a band r: `shiftStrokes(below: r.maxY, by: -height, removingBetween: r)`.
    public func shiftStrokes(below y: Double, by dy: Double,
                             removingBetween remove: ClosedRange<Double>? = nil) -> InkDrawing {
        var out: [InkStroke] = []
        out.reserveCapacity(strokes.count)
        let d = InkVec(0, dy)
        for s in strokes {
            let mid = s.bounds.midY
            if let remove, remove.contains(mid) { continue }
            out.append(mid >= y ? s.translated(by: d) : s)
        }
        return InkDrawing(strokes: out)
    }

    /// Number of strokes whose render-bounds midY lies in `range` (e.g. "does this space contain ink?").
    public func strokeCount(withMidYIn range: ClosedRange<Double>) -> Int {
        strokes.reduce(0) { $0 + (range.contains($1.bounds.midY) ? 1 : 0) }
    }
}

extension InkStroke {
    public func translated(by d: InkVec) -> InkStroke {
        var s = self
        s.points = points.map { InkPoint(x: $0.x + d.x, y: $0.y + d.y, pressure: $0.pressure, time: $0.time) }
        return s
    }
}

// MARK: - Pixel eraser (splits strokes)

extension InkDrawing {
    /// Pixel-eraser behaviour: removes the parts of strokes whose ink lies within `radius` of the
    /// eraser polyline and splits strokes into separate pieces where the eraser crosses them.
    /// Untouched strokes keep their identity; each surviving piece gets a new id. Cut points are
    /// placed on the eraser boundary (interpolating pressure and time).
    /// - Parameter minPieceLength: pieces shorter than this (centre-line length) are dropped as crumbs.
    public func erasePartial(alongPath path: [InkVec], radius: Double, minPieceLength: Double = 0.5) -> InkDrawing {
        guard !path.isEmpty, radius > 0 else { return self }
        var out: [InkStroke] = []
        out.reserveCapacity(strokes.count)
        for s in strokes {
            guard s.isHit(byPath: path, radius: radius) else { out.append(s); continue }
            out.append(contentsOf: s.erasing(alongPath: path, radius: radius, minPieceLength: minPieceLength))
        }
        return InkDrawing(strokes: out)
    }
}

extension InkStroke {
    /// Pieces of this stroke that survive the eraser (see `InkDrawing.erasePartial`).
    public func erasing(alongPath path: [InkVec], radius: Double, minPieceLength: Double = 0.5) -> [InkStroke] {
        let reach = radius + width * 0.5
        let pathBox = InkRect(bounding: path).outset(by: reach)
        func erased(_ v: InkVec) -> Bool {
            pathBox.contains(v) && InkMath.distance(v, polyline: path) < reach
        }
        if points.count == 1 { return erased(points[0].vec) ? [] : [self] }

        // Densify so the eraser cannot slip between two samples; cut points refined by bisection.
        let step = Swift.max(0.05, reach * 0.5)
        var pieces: [[InkPoint]] = []
        var current: [InkPoint] = []

        func boundary(_ inside: InkPoint, _ outside: InkPoint) -> InkPoint {
            var lo = outside, hi = inside        // lo kept, hi erased
            for _ in 0..<12 {
                let mid = lo.lerp(to: hi, 0.5)
                if erased(mid.vec) { hi = mid } else { lo = mid }
            }
            return lo
        }

        var prev = points[0]
        var prevErased = erased(prev.vec)
        if !prevErased { current.append(prev) }
        for i in 1..<points.count {
            let next = points[i]
            let segLen = prev.vec.distance(to: next.vec)
            let n = Swift.max(1, Int((segLen / step).rounded(.up)))
            var a = prev
            for k in 1...n {
                let b = k == n ? next : prev.lerp(to: next, Double(k) / Double(n))
                let bErased = erased(b.vec)
                switch (prevErased, bErased) {
                case (false, false):
                    if k == n { current.append(b) }
                case (false, true):
                    current.append(boundary(b, a))
                    pieces.append(current)
                    current = []
                case (true, false):
                    current = [boundary(a, b)]
                    if k == n { current.append(b) }
                case (true, true):
                    break
                }
                prevErased = bErased
                a = b
            }
            prev = next
        }
        if !current.isEmpty { pieces.append(current) }

        var result: [InkStroke] = []
        let untouched = pieces.count == 1 && pieces[0].count == points.count && !points.contains { erased($0.vec) }
        if untouched { return [self] }
        for var piece in pieces {
            // Pieces hold original samples plus the exact cut points; drop zero-length steps.
            piece = InkSimplify.removeDuplicates(piece)
            var length = 0.0
            for j in piece.indices.dropFirst() { length += piece[j - 1].vec.distance(to: piece[j].vec) }
            guard piece.count >= 2, length >= minPieceLength else { continue }
            result.append(InkStroke(tool: tool, color: color, width: width, points: piece))
        }
        return result
    }
}

// MARK: - Simplification

public enum InkSimplify {
    /// Drops consecutive points with identical positions (keeps the first of each run).
    static func removeDuplicates(_ pts: [InkPoint]) -> [InkPoint] {
        guard pts.count > 1 else { return pts }
        var out: [InkPoint] = [pts[0]]
        out.reserveCapacity(pts.count)
        for p in pts.dropFirst() where p.vec.distanceSquared(to: out[out.count - 1].vec) > 1e-12 { out.append(p) }
        return out
    }

    /// Ramer–Douglas–Peucker that also preserves pressure: a point is kept if its distance to the
    /// chord exceeds `tolerance` (points) or its pressure deviates from the chord's interpolated
    /// pressure by more than `pressureTolerance`. Endpoints are always kept. Iterative (no recursion).
    public static func rdp(_ pts: [InkPoint], tolerance: Double = 0.05, pressureTolerance: Double = 0.02) -> [InkPoint] {
        let n = pts.count
        guard n > 2 else { return pts }
        var keep = [Bool](repeating: false, count: n)
        keep[0] = true
        keep[n - 1] = true
        var stack: [(Int, Int)] = [(0, n - 1)]
        while let (s, e) = stack.popLast() {
            guard e > s + 1 else { continue }
            let a = pts[s], b = pts[e]
            let ab = b.vec - a.vec
            let l2 = ab.lengthSquared
            var worst = -1.0, worstIdx = -1
            for i in (s + 1)..<e {
                let p = pts[i]
                let t = l2 > 1e-18 ? Swift.max(0, Swift.min(1, (p.vec - a.vec).dot(ab) / l2)) : 0
                let d = p.vec.distance(to: a.vec + ab * t)
                // Expected pressure: chord pressure interpolated at the projection parameter t.
                let pd = abs(p.pressure - (a.pressure + (b.pressure - a.pressure) * t))
                let score = Swift.max(d / tolerance, pd / pressureTolerance)
                if score > worst { worst = score; worstIdx = i }
            }
            if worst > 1 {
                keep[worstIdx] = true
                stack.append((s, worstIdx))
                stack.append((worstIdx, e))
            }
        }
        var out: [InkPoint] = []
        out.reserveCapacity(n)
        for i in 0..<n where keep[i] { out.append(pts[i]) }
        return out
    }
}

extension InkStroke {
    /// Storage simplification (RDP keeping pressure). Default tolerances are invisible at 4× zoom.
    public func simplified(tolerance: Double = 0.05, pressureTolerance: Double = 0.02) -> InkStroke {
        var s = self
        s.points = InkSimplify.rdp(InkSimplify.removeDuplicates(points), tolerance: tolerance,
                                   pressureTolerance: pressureTolerance)
        return s
    }
}

extension InkDrawing {
    public func simplified(tolerance: Double = 0.05, pressureTolerance: Double = 0.02) -> InkDrawing {
        InkDrawing(strokes: strokes.map { $0.simplified(tolerance: tolerance, pressureTolerance: pressureTolerance) })
    }
}
