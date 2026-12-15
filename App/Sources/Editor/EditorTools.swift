import SwiftUI
import PencilKit

/// Current drawing tool and its options. The editor controller applies changes to the visible canvases.
@MainActor
final class EditorToolState: ObservableObject {
    enum EraserMode: String, CaseIterable, Identifiable {
        case partial, stroke
        var id: String { rawValue }
    }

    @Published private(set) var tool: EditorTool = .pen
    @Published private(set) var previousTool: EditorTool = .hand

    @Published var penColorIndex: Int { didSet { changed() } }
    @Published var penWidthIndex: Int { didSet { changed() } }
    @Published var highlighterColorIndex: Int { didSet { changed() } }
    @Published var highlighterWidthIndex: Int { didSet { changed() } }
    @Published var eraserMode: EraserMode { didSet { changed() } }

    /// Tool whose options popover is open (tap the active tool again).
    @Published var optionsTool: EditorTool?

    /// Called after any tool/option change.
    var onChange: (() -> Void)?

    private let defaults = UserDefaults.standard

    init() {
        let d = UserDefaults.standard
        penColorIndex = Self.clamp(d.object(forKey: "editor.penColor") as? Int ?? 0, Theme.Ink.pens.count)
        penWidthIndex = Self.clamp(d.object(forKey: "editor.penWidth") as? Int ?? 1, Theme.Ink.penWidths.count)
        highlighterColorIndex = Self.clamp(d.object(forKey: "editor.hlColor") as? Int ?? 0, Theme.Ink.highlighters.count)
        highlighterWidthIndex = Self.clamp(d.object(forKey: "editor.hlWidth") as? Int ?? 1, Theme.Ink.highlighterWidths.count)
        eraserMode = EraserMode(rawValue: d.string(forKey: "editor.eraserMode") ?? "") ?? .partial
    }

    private static func clamp(_ v: Int, _ count: Int) -> Int { min(max(v, 0), max(count - 1, 0)) }

    private func changed() {
        defaults.set(penColorIndex, forKey: "editor.penColor")
        defaults.set(penWidthIndex, forKey: "editor.penWidth")
        defaults.set(highlighterColorIndex, forKey: "editor.hlColor")
        defaults.set(highlighterWidthIndex, forKey: "editor.hlWidth")
        defaults.set(eraserMode.rawValue, forKey: "editor.eraserMode")
        onChange?()
    }

    // MARK: Selection

    /// Toolbar tap. Tapping the active pen/highlighter/eraser opens its options; tapping the active AI lasso cancels it.
    func select(_ t: EditorTool) {
        if t == tool {
            switch t {
            case .pen, .highlighter, .eraser: optionsTool = t
            case .aiLasso: returnToPrevious()
            case .hand, .lasso: break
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

    // MARK: Derived

    var penColor: UIColor { Theme.Ink.pens[penColorIndex] }
    var highlighterColor: UIColor { Theme.Ink.highlighters[highlighterColorIndex] }

    /// Tools that put ink on (or edit ink of) the canvas.
    var isDrawingTool: Bool {
        switch tool {
        case .pen, .highlighter, .eraser, .lasso: return true
        case .hand, .aiLasso: return false
        }
    }

    /// PerfectFreehand sizes for the 3 pen / highlighter widths (nominal diameter in page points).
    static let inkPenWidths: [Double] = [1.6, 2.6, 4.4]
    static let inkHighlighterWidths: [Double] = [12, 18, 26]

    /// Mode for the native ink engine.
    var inkMode: InkPageView.Mode {
        switch tool {
        case .pen:
            return .ink(tool: .pen, color: InkColor(penColor),
                        width: Self.inkPenWidths[min(penWidthIndex, Self.inkPenWidths.count - 1)])
        case .highlighter:
            return .ink(tool: .highlighter,
                        color: InkColor(highlighterColor.withAlphaComponent(Theme.Ink.highlighterAlpha)),
                        width: Self.inkHighlighterWidths[min(highlighterWidthIndex, Self.inkHighlighterWidths.count - 1)])
        case .eraser:
            return eraserMode == .partial ? .erasePartial : .eraseStroke
        case .lasso:
            return .lasso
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
            // `.pen` has PencilKit's built-in stroke smoothing and pressure response.
            return PKInkingTool(.pen, color: penColor, width: Theme.Ink.penWidths[penWidthIndex])
        }
    }
}
