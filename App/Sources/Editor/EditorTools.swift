import SwiftUI
import PencilKit

/// One-tap favourite (toolbar "inkwell"): tool + pen type + colour + width.
struct ToolPreset: Codable, Equatable {
    var isHighlighter: Bool
    var penType: EditorToolState.PenType
    var rgba: UInt32
    var widthIndex: Int

    var color: UIColor { InkColor(rgba: rgba).uiColor }
}

/// Current drawing tool and its options. The editor controller applies changes to the visible canvases.
@MainActor
final class EditorToolState: ObservableObject {
    enum EraserMode: String, CaseIterable, Identifiable {
        /// Cuts strokes where the eraser passes.
        case partial
        /// Removes whole strokes (30 % preview, removed on lift).
        case stroke
        /// Removes whole highlighter strokes only; pen ink is never touched.
        case highlighter
        var id: String { rawValue }
    }

    /// Pen ink types (map to InkCore tools / PerfectFreehand options).
    enum PenType: String, CaseIterable, Identifiable, Codable {
        case fountain, ballpoint, pencil
        var id: String { rawValue }
        var inkTool: InkTool {
            switch self {
            case .fountain: return .pen
            case .ballpoint: return .ballpoint
            case .pencil: return .pencil
            }
        }
    }

    /// What the lasso picks up.
    enum LassoFilter: String, CaseIterable, Identifiable {
        case all, ink, highlighter
        var id: String { rawValue }
    }

    @Published private(set) var tool: EditorTool = .pen
    @Published private(set) var previousTool: EditorTool = .hand

    /// Index into Theme.Ink.pens, or -1 for the custom colour.
    @Published var penColorIndex: Int { didSet { changed() } }
    @Published var penCustomRGBA: UInt32 { didSet { changed() } }
    @Published var penWidthIndex: Int { didSet { changed() } }
    @Published var penType: PenType { didSet { changed() } }
    @Published var highlighterColorIndex: Int { didSet { changed() } }
    @Published var highlighterWidthIndex: Int { didSet { changed() } }
    @Published var snapHighlighterToText: Bool { didSet { changed() } }
    @Published var eraserMode: EraserMode { didSet { changed() } }
    @Published var lassoFilter: LassoFilter { didSet { changed() } }
    @Published var presets: [ToolPreset] { didSet { savePresets() } }

    /// Tool whose options popover is open (tap the active tool again).
    @Published var optionsTool: EditorTool?

    /// Called after any tool/option change.
    var onChange: (() -> Void)?

    private let defaults = UserDefaults.standard

    /// PerfectFreehand sizes (nominal diameter in page points). Ordinary writing pressure draws
    /// the nominal width (fountain pressure calibration in InkCore). Default index 2 = 1.8 pt:
    /// small handwriting stays open. (Build ≤ 156 was [1.2, 1.6, 2.6, 3.6, 4.8] with ~1.4× ink.)
    static let inkPenWidths: [Double] = [1.2, 1.5, 1.8, 2.6, 3.6]
    static let inkHighlighterWidths: [Double] = [12, 18, 26]

    init() {
        let d = UserDefaults.standard
        let storedColor = d.object(forKey: "editor.penColor") as? Int ?? 0
        penColorIndex = (storedColor >= Theme.Ink.pens.count || storedColor < -1) ? 0 : storedColor
        penCustomRGBA = (d.object(forKey: "editor.penCustom") as? Int).map { UInt32(truncatingIfNeeded: $0) } ?? 0x1F3478FF
        if let w5 = d.object(forKey: "editor.penWidth5") as? Int {
            penWidthIndex = Self.clamp(w5, Self.inkPenWidths.count)
        } else {
            // Migrate the old 3-width index (thin / medium / thick) to the 5 widths.
            penWidthIndex = [1, 2, 4][Self.clamp(d.object(forKey: "editor.penWidth") as? Int ?? 1, 3)]
        }
        penType = PenType(rawValue: d.string(forKey: "editor.penType") ?? "") ?? .fountain
        highlighterColorIndex = Self.clamp(d.object(forKey: "editor.hlColor") as? Int ?? 0, Theme.Ink.highlighters.count)
        highlighterWidthIndex = Self.clamp(d.object(forKey: "editor.hlWidth") as? Int ?? 1, Theme.Ink.highlighterWidths.count)
        snapHighlighterToText = d.object(forKey: "editor.hlSnap") as? Bool ?? true
        eraserMode = EraserMode(rawValue: d.string(forKey: "editor.eraserMode") ?? "") ?? .partial
        lassoFilter = LassoFilter(rawValue: d.string(forKey: "editor.lassoFilter") ?? "") ?? .all
        if let data = d.data(forKey: "editor.presets"),
           let p = try? JSONDecoder().decode([ToolPreset].self, from: data), p.count == 3 {
            presets = p
        } else {
            let pens = Theme.Ink.pens.map { InkColor($0).rgba }
            presets = [
                ToolPreset(isHighlighter: false, penType: .fountain, rgba: pens[0], widthIndex: 2),
                ToolPreset(isHighlighter: false, penType: .fountain, rgba: pens[1], widthIndex: 2),
                ToolPreset(isHighlighter: false, penType: .fountain, rgba: pens[2], widthIndex: 1)
            ]
        }
    }

    private static func clamp(_ v: Int, _ count: Int) -> Int { min(max(v, 0), max(count - 1, 0)) }

    private func changed() {
        defaults.set(penColorIndex, forKey: "editor.penColor")
        defaults.set(Int(penCustomRGBA), forKey: "editor.penCustom")
        defaults.set(penWidthIndex, forKey: "editor.penWidth5")
        defaults.set(penType.rawValue, forKey: "editor.penType")
        defaults.set(highlighterColorIndex, forKey: "editor.hlColor")
        defaults.set(highlighterWidthIndex, forKey: "editor.hlWidth")
        defaults.set(snapHighlighterToText, forKey: "editor.hlSnap")
        defaults.set(eraserMode.rawValue, forKey: "editor.eraserMode")
        defaults.set(lassoFilter.rawValue, forKey: "editor.lassoFilter")
        onChange?()
    }

    private func savePresets() {
        if let data = try? JSONEncoder().encode(presets) { defaults.set(data, forKey: "editor.presets") }
    }

    // MARK: Selection

    /// Toolbar tap. Tapping the active pen/highlighter/eraser/lasso opens its options; tapping the
    /// active AI lasso cancels it.
    func select(_ t: EditorTool) {
        if t == tool {
            switch t {
            case .pen, .highlighter, .eraser, .lasso: optionsTool = t
            case .aiLasso: returnToPrevious()
            case .hand: break
            }
            return
        }
        set(t)
    }

    func set(_ t: EditorTool) {
        guard t != tool else { return }
        if tool != .aiLasso { previousTool = tool }
        optionsTool = nil
        tool = t
        onChange?()
    }

    func returnToPrevious() {
        let target = (previousTool == tool || previousTool == .aiLasso) ? EditorTool.pen : previousTool
        set(target)
    }

    // MARK: Presets

    func applyPreset(_ i: Int) {
        guard presets.indices.contains(i) else { return }
        let p = presets[i]
        if p.isHighlighter {
            let hl = Theme.Ink.highlighters.map { InkColor($0).rgba }
            highlighterColorIndex = hl.firstIndex(of: p.rgba | 0xFF) ?? hl.firstIndex(of: p.rgba) ?? highlighterColorIndex
            highlighterWidthIndex = Self.clamp(p.widthIndex, Self.inkHighlighterWidths.count)
            set(.highlighter)
        } else {
            let pens = Theme.Ink.pens.map { InkColor($0).rgba }
            if let idx = pens.firstIndex(of: p.rgba) { penColorIndex = idx } else { penCustomRGBA = p.rgba; penColorIndex = -1 }
            penWidthIndex = Self.clamp(p.widthIndex, Self.inkPenWidths.count)
            penType = p.penType
            set(.pen)
        }
        onChange?()
    }

    /// Saves the current pen / highlighter into preset `i` (long-press).
    func savePreset(_ i: Int) {
        guard presets.indices.contains(i) else { return }
        if tool == .highlighter {
            presets[i] = ToolPreset(isHighlighter: true, penType: .fountain,
                                    rgba: InkColor(highlighterColor).rgba, widthIndex: highlighterWidthIndex)
        } else {
            presets[i] = ToolPreset(isHighlighter: false, penType: penType, rgba: InkColor(penColor).rgba,
                                    widthIndex: penWidthIndex)
        }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    func isPresetActive(_ i: Int) -> Bool {
        guard presets.indices.contains(i) else { return false }
        let p = presets[i]
        if p.isHighlighter {
            return tool == .highlighter && InkColor(highlighterColor).rgba == p.rgba && highlighterWidthIndex == p.widthIndex
        }
        return tool == .pen && InkColor(penColor).rgba == p.rgba && penWidthIndex == p.widthIndex && penType == p.penType
    }

    // MARK: Derived

    var penColor: UIColor {
        penColorIndex >= 0 && penColorIndex < Theme.Ink.pens.count ? Theme.Ink.pens[penColorIndex] : InkColor(rgba: penCustomRGBA).uiColor
    }
    var highlighterColor: UIColor { Theme.Ink.highlighters[highlighterColorIndex] }
    var penInkWidth: Double { Self.inkPenWidths[Self.clamp(penWidthIndex, Self.inkPenWidths.count)] }

    /// Tools that put ink on (or edit ink of) the canvas.
    var isDrawingTool: Bool {
        switch tool {
        case .pen, .highlighter, .eraser, .lasso: return true
        case .hand, .aiLasso: return false
        }
    }

    /// Mode for the native ink engine.
    var inkMode: InkPageView.Mode {
        switch tool {
        case .pen:
            // Pencil is drawn a little thinner (graphite).
            return .ink(tool: penType.inkTool, color: InkColor(penColor),
                        width: penType == .pencil ? penInkWidth * 0.8 : penInkWidth)
        case .highlighter:
            return .ink(tool: .highlighter,
                        color: InkColor(highlighterColor.withAlphaComponent(Theme.Ink.highlighterAlpha)),
                        width: Self.inkHighlighterWidths[min(highlighterWidthIndex, Self.inkHighlighterWidths.count - 1)])
        case .eraser:
            switch eraserMode {
            case .partial: return .erasePartial
            case .stroke: return .eraseStroke
            case .highlighter: return .eraseHighlighter
            }
        case .lasso:
            switch lassoFilter {
            case .all: return .lasso(nil)
            case .ink: return .lasso(false)
            case .highlighter: return .lasso(true)
            }
        case .hand, .aiLasso:
            return .none
        }
    }

    var pkTool: PKTool {
        switch tool {
        case .highlighter:
            return PKInkingTool(.marker,
                                color: highlighterColor.withAlphaComponent(Theme.Ink.highlighterAlpha),
                                width: Theme.Ink.highlighterWidths[highlighterWidthIndex])
        case .eraser:
            return PKEraserTool(eraserMode == .partial ? .bitmap : .vector)
        case .lasso:
            return PKLassoTool()
        case .pen, .hand, .aiLasso:
            let ink: PKInkingTool.InkType = penType == .pencil ? .pencil : (penType == .ballpoint ? .monoline : .pen)
            return PKInkingTool(ink, color: penColor, width: CGFloat(penInkWidth * 1.15))
        }
    }
}
