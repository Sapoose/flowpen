// InkCore — compact, versioned serialization.
//
// Quantisation (shared by the binary and the Codable/JSON forms):
//   x, y      1/100 pt         pressure  1/1024 (0...1)
//   time      1/10 ms          width     1/100 pt
// Points are delta-encoded against the previous quantised point.
//
// Binary format, version 1 (all multi-byte fixed fields big-endian):
//   "FPIK" magic (4) | version u8 = 1 | flags u8 = 0 | strokeCount varint
//   per stroke: uuid (16) | tool u8 | color u32 | width varint (quantised) | pointCount varint |
//               per point: zigzag-varint dx, dy, dPressure, dTime
// A typical Pencil point costs 5–8 bytes. Decoding a stroke and re-encoding it is byte-identical
// (quantisation is idempotent).
//
// Codable form (e.g. JSON): {"v":1,"strokes":[{"id":…,"tool":0,"color":…,"w":250,"p":[x,y,p,t,dx,dy,dp,dt,…]}]}
// with the same quantised integers (≈ 12–18 bytes per point in JSON).

import Foundation

public enum InkSerializationError: Error, Equatable {
    case badMagic
    case unsupportedVersion(Int)
    case truncated
    case invalidValue
}

enum InkQuant {
    static let pos = 100.0
    static let pressure = 1024.0
    static let time = 10_000.0
    static let width = 100.0

    @inline(__always) static func q(_ v: Double, _ scale: Double) -> Int64 {
        let s = (v.isFinite ? v : 0) * scale
        return Int64(Swift.max(-9.0e15, Swift.min(9.0e15, s)).rounded())
    }
    @inline(__always) static func qp(_ p: Double) -> Int64 { q(Swift.max(0, Swift.min(1, p.isFinite ? p : 0.5)), pressure) }

    /// Flat delta array [x, y, p, t, dx, dy, dp, dt, ...].
    static func deltas(_ points: [InkPoint]) -> [Int64] {
        var out: [Int64] = []
        out.reserveCapacity(points.count * 4)
        var px: Int64 = 0, py: Int64 = 0, pp: Int64 = 0, pt: Int64 = 0
        for p in points {
            let x = q(p.x, pos), y = q(p.y, pos), pr = qp(p.pressure), t = q(p.time, time)
            out.append(x &- px); out.append(y &- py); out.append(pr &- pp); out.append(t &- pt)
            px = x; py = y; pp = pr; pt = t
        }
        return out
    }

    static func points(fromDeltas d: [Int64]) throws -> [InkPoint] {
        guard d.count % 4 == 0 else { throw InkSerializationError.invalidValue }
        var out: [InkPoint] = []
        out.reserveCapacity(d.count / 4)
        var x: Int64 = 0, y: Int64 = 0, p: Int64 = 0, t: Int64 = 0
        var i = 0
        while i < d.count {
            x = x &+ d[i]; y = y &+ d[i + 1]; p = p &+ d[i + 2]; t = t &+ d[i + 3]
            out.append(InkPoint(x: Double(x) / pos, y: Double(y) / pos,
                                pressure: Double(p) / pressure, time: Double(t) / time))
            i += 4
        }
        return out
    }
}

// MARK: - Binary

private struct ByteWriter {
    var data = [UInt8]()
    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u32(_ v: UInt32) {
        data.append(UInt8(v >> 24)); data.append(UInt8((v >> 16) & 0xFF))
        data.append(UInt8((v >> 8) & 0xFF)); data.append(UInt8(v & 0xFF))
    }
    mutating func varint(_ v: UInt64) {
        var v = v
        while v >= 0x80 { data.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
        data.append(UInt8(v))
    }
    mutating func zigzag(_ v: Int64) { varint(UInt64(bitPattern: (v << 1) ^ (v >> 63))) }
}

private struct ByteReader {
    let data: [UInt8]
    var i = 0
    init(_ d: [UInt8]) { data = d }
    mutating func u8() throws -> UInt8 {
        guard i < data.count else { throw InkSerializationError.truncated }
        defer { i += 1 }
        return data[i]
    }
    mutating func u32() throws -> UInt32 {
        var v: UInt32 = 0
        for _ in 0..<4 { v = (v << 8) | UInt32(try u8()) }
        return v
    }
    mutating func varint() throws -> UInt64 {
        var result: UInt64 = 0, shift: UInt64 = 0
        while true {
            let b = try u8()
            guard shift < 64 else { throw InkSerializationError.invalidValue }
            result |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return result }
            shift += 7
        }
    }
    mutating func zigzag() throws -> Int64 {
        let u = try varint()
        return Int64(bitPattern: u >> 1) ^ -Int64(bitPattern: u & 1)
    }
}

extension InkDrawing {
    public static let serializationVersion = 1
    static let magic: [UInt8] = Array("FPIK".utf8)

    /// Compact binary representation (see file header).
    public func serializedData() -> Data {
        var w = ByteWriter()
        w.data.reserveCapacity(16 + pointCount * 7 + strokes.count * 32)
        w.data.append(contentsOf: Self.magic)
        w.u8(UInt8(Self.serializationVersion))
        w.u8(0)
        w.varint(UInt64(strokes.count))
        for s in strokes {
            let u = s.id.uuid
            w.data.append(contentsOf: [u.0, u.1, u.2, u.3, u.4, u.5, u.6, u.7,
                                       u.8, u.9, u.10, u.11, u.12, u.13, u.14, u.15])
            w.u8(s.tool.rawValue)
            w.u32(s.color.rgba)
            w.varint(UInt64(Swift.max(0, InkQuant.q(s.width, InkQuant.width))))
            w.varint(UInt64(s.points.count))
            for d in InkQuant.deltas(s.points) { w.zigzag(d) }
        }
        return Data(w.data)
    }

    /// Decodes `serializedData()` output.
    public init(serializedData data: Data) throws {
        var r = ByteReader([UInt8](data))
        for m in Self.magic { guard try r.u8() == m else { throw InkSerializationError.badMagic } }
        let version = Int(try r.u8())
        guard version == 1 else { throw InkSerializationError.unsupportedVersion(version) }
        _ = try r.u8()   // flags
        let count = try r.varint()
        guard count <= UInt64(data.count) else { throw InkSerializationError.invalidValue }
        var strokes: [InkStroke] = []
        strokes.reserveCapacity(Int(count))
        for _ in 0..<count {
            var b = [UInt8](repeating: 0, count: 16)
            for k in 0..<16 { b[k] = try r.u8() }
            let id = UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7],
                                 b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
            let tool = InkTool(rawValue: try r.u8()) ?? .pen
            let color = InkColor(rgba: try r.u32())
            let width = Double(try r.varint()) / InkQuant.width
            let n = try r.varint()
            guard n <= UInt64(data.count) else { throw InkSerializationError.invalidValue }
            var deltas = [Int64]()
            deltas.reserveCapacity(Int(n) * 4)
            for _ in 0..<(Int(n) * 4) { deltas.append(try r.zigzag()) }
            strokes.append(InkStroke(id: id, tool: tool, color: color, width: width,
                                     points: try InkQuant.points(fromDeltas: deltas)))
        }
        self.init(strokes: strokes)
    }
}

// MARK: - Codable

extension InkStroke: Codable {
    private enum CodingKeys: String, CodingKey { case id, tool, color, w, p }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let id = try c.decode(UUID.self, forKey: .id)
        let tool = InkTool(rawValue: try c.decode(UInt8.self, forKey: .tool)) ?? .pen
        let color = try c.decode(InkColor.self, forKey: .color)
        let w = Double(try c.decode(Int64.self, forKey: .w)) / InkQuant.width
        let pts = try InkQuant.points(fromDeltas: try c.decode([Int64].self, forKey: .p))
        self.init(id: id, tool: tool, color: color, width: w, points: pts)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(tool.rawValue, forKey: .tool)
        try c.encode(color, forKey: .color)
        try c.encode(InkQuant.q(width, InkQuant.width), forKey: .w)
        try c.encode(InkQuant.deltas(points), forKey: .p)
    }
}

extension InkDrawing: Codable {
    private enum CodingKeys: String, CodingKey { case v, strokes }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let v = try c.decode(Int.self, forKey: .v)
        guard v == 1 else { throw InkSerializationError.unsupportedVersion(v) }
        self.init(strokes: try c.decode([InkStroke].self, forKey: .strokes))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(Self.serializationVersion, forKey: .v)
        try c.encode(strokes, forKey: .strokes)
    }
}

extension InkStroke {
    /// The stroke as it will look after a serialization round-trip (quantised values).
    public func quantized() -> InkStroke {
        var s = self
        s.width = Double(Swift.max(0, InkQuant.q(width, InkQuant.width))) / InkQuant.width
        s.points = (try? InkQuant.points(fromDeltas: InkQuant.deltas(points))) ?? points
        return s
    }
}
