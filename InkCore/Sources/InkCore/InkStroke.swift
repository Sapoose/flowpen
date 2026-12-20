// InkCore — stroke and drawing model.

import Foundation

/// Drawing tool of a stroke.
public enum InkTool: UInt8, Codable, CaseIterable, Sendable {
    /// Fountain pen: pressure-sensitive width (the original FlowPen pen).
    case pen = 0
    case highlighter = 1
    /// Ballpoint: near-constant width (formulas, diagrams).
    case ballpoint = 2
    /// Pencil: light pressure response, rendered slightly translucent (sketching).
    case pencil = 3

    /// True for the ink tools that draw on top (everything except the highlighter).
    public var isInk: Bool { self != .highlighter }
}

/// Colour packed as 0xRRGGBBAA.
public struct InkColor: Equatable, Hashable, Codable, Sendable {
    public var rgba: UInt32

    public init(rgba: UInt32) { self.rgba = rgba }
    /// Components 0...1.
    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        func c(_ v: Double) -> UInt32 { UInt32((Swift.max(0, Swift.min(1, v.isFinite ? v : 0)) * 255).rounded()) }
        rgba = (c(red) << 24) | (c(green) << 16) | (c(blue) << 8) | c(alpha)
    }

    public var red: Double { Double((rgba >> 24) & 0xFF) / 255 }
    public var green: Double { Double((rgba >> 16) & 0xFF) / 255 }
    public var blue: Double { Double((rgba >> 8) & 0xFF) / 255 }
    public var alpha: Double { Double(rgba & 0xFF) / 255 }

    public static let black = InkColor(rgba: 0x000000FF)

    public init(from decoder: Decoder) throws { rgba = try decoder.singleValueContainer().decode(UInt32.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rgba)
    }
}

/// One ink stroke. `width` is the perfect-freehand `size` (nominal diameter in page points).
/// Bounds are cached and kept up to date when `points` or `width` change.
public struct InkStroke: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var tool: InkTool
    public var color: InkColor
    public var width: Double { didSet { updateBounds() } }
    public var points: [InkPoint] { didSet { updateBounds() } }

    /// Bounding box of the centre-line points.
    public private(set) var pointBounds: InkRect = .null
    /// Conservative bounds of the rendered ink (centre line outset by `width`; perfect-freehand's
    /// radius can reach `size` at full pressure with thinning 1).
    public var bounds: InkRect { pointBounds.outset(by: width) }

    public init(id: UUID = UUID(), tool: InkTool = .pen, color: InkColor = .black, width: Double,
                points: [InkPoint]) {
        self.id = id
        self.tool = tool
        self.color = color
        self.width = width
        self.points = points
        updateBounds()
    }

    private mutating func updateBounds() {
        var r = InkRect.null
        for p in points { r.include(p.vec) }
        pointBounds = r
    }

    /// Centre-line length in page points.
    public var length: Double {
        guard points.count > 1 else { return 0 }
        var l = 0.0
        for i in 1..<points.count { l += points[i].vec.distance(to: points[i - 1].vec) }
        return l
    }

    /// Centre-line positions.
    public var positions: [InkVec] { points.map { $0.vec } }

    /// Saved strokes end on the streamlined last point — exactly where the live tip was drawn
    /// (`last: true` would pin it to the raw point, a visible hop on fast flicks).
    public static let outlineUsesLast = false

    /// Outline options for this stroke's tool and width: the live options (no tapers, no end-noise
    /// skip), so a saved stroke renders like its last live frame.
    public func strokeOptions() -> InkStrokeOptions {
        var o = InkStrokeOptions.forStroke(tool, width: width)
        o.last = Self.outlineUsesLast
        return o
    }

    /// Fillable outline polygon of the finished stroke. Uses the same options as live drawing, so
    /// the committed stroke looks exactly like the live one; pass options to override.
    public func outline(options: InkStrokeOptions? = nil) -> [InkVec] {
        PerfectFreehand.stroke(points, options: options ?? strokeOptions())
    }
}

/// An ordered list of strokes (one page). Back-to-front order.
public struct InkDrawing: Equatable, Sendable {
    public var strokes: [InkStroke]

    public init(strokes: [InkStroke] = []) { self.strokes = strokes }

    /// Union of stroke render bounds (computed from the per-stroke cached bounds).
    public var bounds: InkRect { strokes.reduce(InkRect.null) { $0.union($1.bounds) } }
    public var isEmpty: Bool { strokes.isEmpty }
    public var pointCount: Int { strokes.reduce(0) { $0 + $1.points.count } }
}
