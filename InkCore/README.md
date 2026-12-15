# InkCore

Platform-independent core of FlowPen's ink engine: perfect-freehand outlines, live Pencil smoothing,
stroke model + compact storage, eraser / lasso / space editing, PencilKit import. Foundation only — no
CoreGraphics/UIKit — so it builds and tests on Linux:

```sh
~/.local/swift/usr/bin/swift build
~/.local/swift/usr/bin/swift test              # debug
~/.local/swift/usr/bin/swift test -c release   # real perf numbers
```

The iOS app compiles `Sources/InkCore/*.swift` directly (Swift 5 mode; also clean under
`-strict-concurrency=complete`). Coordinates are page points at 1x; the app renders the outline
polygon as a filled `CGPath` in page space, so ink is resolution-independent at any zoom.
License of the port: see `THIRD_PARTY_NOTICES.md`.

## API

| Area | API |
|---|---|
| Geometry | `InkVec` (+ − × ÷, `dot`, `cross`, `length`, `normalized`, `perpendicular`, `lerp`, `rotated`), `InkPoint {x, y, pressure 0…1, time s}`, `InkRect` (`null`, `union`, `outset`, `intersects`, `contains`), `InkMath` (point/segment distances, `polygonContains`) |
| Outline | `PerfectFreehand.stroke(points, options) -> [InkVec]` (TS `getStroke`), `.strokePoints` (`getStrokePoints`), `.outline` (`getStrokeOutlinePoints`), `.strokeRadius` |
| Options | `InkStrokeOptions {size, thinning, smoothing, streamline, easing, simulatePressure, start, end, last}`, `InkTaperOptions {cap, taper: .none/.full/.distance(d), easing}`, presets `.pen(width:)`, `.highlighter(width:)` |
| Live | `InkLiveStrokeBuilder(options:)`: `add(_:)`, `add(contentsOf:)`, `outline(last:)`, `reset()`, `inputs` |
| Smoothing | `InkSmoothingFilter(parameters:)`: `filter(_:)` (point or batch), `finish()`, `reset()`; `InkSmoothingParameters {minCutoff, beta, derivativeCutoff, pressureCutoff, minInterval, catchUpSteps}`, presets `.pen`, `.highlighter`, `.off` |
| Model | `InkTool {.pen, .highlighter}`, `InkColor(rgba: 0xRRGGBBAA)` / `(red:green:blue:alpha:)`, `InkStroke {id, tool, color, width, points, pointBounds, bounds}` + `strokeOptions()`, `outline()`, `InkDrawing {strokes, bounds, pointCount}` |
| Storage | `InkDrawing.serializedData()` / `init(serializedData:)` (binary v1), `Codable` (JSON v1), `InkStroke.quantized()` |
| Editing | `strokesHit(byEraserPath:radius:)`, `erasingStrokes(alongPath:radius:)`, `erasePartial(alongPath:radius:minPieceLength:)`, `strokes(inLasso:threshold:shortStrokePointCount:)`, `translating(strokesAt:by:)`, `translating(strokeIDs:by:)`, `shiftStrokes(below:by:removingBetween:)`, `strokeCount(withMidYIn:)`, `InkStroke.isHit/translated/erasing/simplified`, `InkSimplify.rdp` |
| Migration | `InkStroke.fromLegacy(points: [(x, y, force, timeOffset, size)], tool:, color:, width:, thinning:, maxForce:)` |

All editing functions are pure (return a new `InkDrawing`), which makes undo trivial.

## Recommended pipeline (live drawing)

```swift
// touchesBegan
filter.reset(); builder.reset(options: .pen(width: 2.5))
// touchesMoved — for each coalesced touch (page coords, pressure = force / maximumPossibleForce)
let p = filter.filter(InkPoint(x:, y:, pressure:, time: touch.timestamp - t0))
builder.add(p); path = builder.outline()            // fill this polygon
// touchesEnded
builder.add(contentsOf: filter.finish())             // glide onto the exact pen-up point
let stroke = InkStroke(tool: .pen, color:, width: 2.5, points: builder.inputs)   // optionally .simplified()
// committed rendering: stroke.outline()  == builder.outline(last: true)
```

Store the *filtered* input points (not outline points); `stroke.outline()` re-derives the identical
shape with the same options, at any zoom.

### Pen
`InkStrokeOptions.pen(width:)`: size 2.2–3 pt at 1x (default 2.5), thinning 0.55, smoothing 0.5,
streamline 0.45, `simulatePressure: false` (Apple Pencil has real pressure; set it `true` for finger
input), round caps, no taper. A small end taper (`.distance(width * 4)`) looks pen-like; avoid
`.full` tapers while drawing because they re-shape the whole stroke as it grows.
Filter: `InkSmoothingParameters.pen` (minCutoff 3 Hz, beta 0.06, dCutoff 1 Hz, pressure 12 Hz).

### Highlighter
`InkStrokeOptions.highlighter(width:)`: constant width (thinning 0), flat caps (`cap: false`) at
both ends, no taper, streamline 0.5. Draw with a translucent colour (alpha ≈ 0.3–0.4) and
`.multiply` blend; fill each outline once (non-zero) so self-overlaps don't darken.
Filter: `InkSmoothingParameters.highlighter` (minCutoff 2 Hz, beta 0.04).

### Tuning the 1€ filter
Jitter at rest is damped by `minCutoff` (lower = smoother, more lag when slow). Worst-case lag at speed
is ≈ 1 / (2π·beta) pt (beta 0.06 → ≈ 2.6 pt) and `finish()` removes it at pen-up. Measured on a
synthetic 240 Hz line with σ = 0.5 pt noise: residual jitter 37 % (30 pt/s), 51 % (150 pt/s),
62 % (400 pt/s), 73 % (1000 pt/s) with live end lag 0.7–2.1 pt. perfect-freehand's streamline then
smooths further.

## Performance (Linux x86-64, `swift test -c release`)

- 1,000-point stroke → full outline: **≈ 0.03 ms**. Full recompute is therefore already far below a
  frame budget; `InkLiveStrokeBuilder` adds checkpointing anyway (frozen outline prefix, only the
  tail ≥ max(3 pt, end taper) from the end is recomputed): ≈ 0.003 ms average per added point,
  0.04 ms worst frame over a 1,000-point stroke. Its output is bit-identical to a full recompute
  (tested at every step, with and without tapers; `.full` tapers fall back to full recompute).
- 30k points / 200 strokes: binary encode 1.6 ms, decode 1.1 ms; partial erase along a 40-segment
  path 2.6 ms.

## Storage format

Quantised to 0.01 pt (x, y), 1/1024 (pressure), 0.1 ms (time); delta + zigzag varints.
Binary v1 (`"FPIK"`, version byte) ≈ 5.5 bytes/point; JSON v1 (`{"v":1,"strokes":[…"p":[ints]]}`)
≈ 14 bytes/point. Decode → encode is byte-identical. Unknown versions throw
`InkSerializationError.unsupportedVersion`.

## Editing semantics

- Eraser reach = `radius + stroke.width / 2` (ink edge, not centre line), tested segment-to-segment
  so fast sweeps between samples still hit.
- `erasePartial` densifies segments, cuts exactly on the eraser boundary (bisection, pressure/time
  interpolated), gives new ids to pieces, keeps untouched strokes as-is, drops crumbs shorter than
  `minPieceLength`.
- Lasso: even-odd point-in-polygon; selected when ≥ `threshold` (default 50 %) of points are inside, or
  any point for strokes with ≤ 3 points.
- `shiftStrokes` mirrors the current PencilKit rule (render-bounds midY): insert space
  `shiftStrokes(below: y, by: h)`; remove band r `shiftStrokes(below: r.maxY, by: -r.height, removingBetween: r)`.
- `simplified()` = duplicate removal + RDP (0.05 pt, pressure 0.02); invisible at 4× zoom.

## PencilKit migration

App maps each `PKStroke` with `path.interpolatedPoints(by: .distance(1))` (on-curve samples — the raw
path elements are B-spline control points), applying `stroke.transform`, to
`(x, y, force, timeOffset, size: max(size.width, size.height))`, then calls `InkStroke.fromLegacy`.
Pressure is solved from the per-point size via perfect-freehand's width law so widths match the
old rendering; falls back to `force / 4.17`, else 0.5. See the doc comment in `InkLegacy.swift`.
