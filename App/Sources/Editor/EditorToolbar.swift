import SwiftUI
import UIKit

/// Floating, dockable tool palette (horizontal when docked top — the portrait default — vertical on the sides).
struct EditorToolbar: View {
    @ObservedObject var tools: EditorToolState
    @ObservedObject var editor: EditorController
    @ObservedObject var ai: AIController
    @ObservedObject var settings: AppSettings
    let rootSize: CGSize
    /// Finger location (root space) while the toolbar is being dragged; nil when docked.
    @Binding var dragLocation: CGPoint?
    /// Dock the toolbar would snap to if released now (drives the live layout morph).
    @Binding var previewDock: AppSettings.ToolbarDock?
    @Binding var isDragging: Bool

    /// Layout follows the preview dock while dragging, so the user sees what they'll get.
    private var effectiveDock: AppSettings.ToolbarDock { previewDock ?? settings.toolbarDock }
    private var isHorizontal: Bool { effectiveDock == .top }

    var body: some View {
        let layout = isHorizontal ? AnyLayout(HStackLayout(spacing: 2)) : AnyLayout(VStackLayout(spacing: 2))
        layout {
            grabber
            toolButton(.hand)
            toolButton(.pen)
            toolButton(.highlighter)
            toolButton(.eraser)
            toolButton(.lasso)
            separator
            aiGroup
            separator
            undoButton
            redoButton
        }
        .padding(2)
        .editorBarChrome(radius: Theme.Radius.toolbar)
        .scaleEffect(isDragging ? 1.03 : 1)
        .animation(Theme.Motion.snappy, value: isDragging)
        .animation(Theme.Motion.smooth, value: effectiveDock)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .sensoryFeedback(.selection, trigger: tools.tool)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toolbar")
    }

    // MARK: Pieces

    private var separator: some View {
        Hairline(vertical: isHorizontal, length: 24)
            .padding(isHorizontal ? .horizontal : .vertical, 4)
    }

    private var grabber: some View {
        Capsule()
            .fill(Theme.Colors.textTertiary)
            .frame(width: isHorizontal ? 4 : 24, height: isHorizontal ? 24 : 4)
            .frame(width: isHorizontal ? 22 : 44, height: isHorizontal ? 44 : 22)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named(EditorView.rootSpace))
                    .onChanged { value in
                        if !isDragging { isDragging = true }
                        dragLocation = value.location
                        let dock = Self.dock(for: value.location, in: rootSize, current: effectiveDock)
                        if dock != previewDock {
                            withAnimation(Theme.Motion.smooth) { previewDock = dock }
                            UISelectionFeedbackGenerator().selectionChanged()
                        }
                    }
                    .onEnded { value in
                        finishDrag(at: value.location)
                    }
            )
            .accessibilityIdentifier("toolbarGrabber")
            .accessibilityLabel(Text("Move toolbar", tableName: "Editor"))
    }

    /// Live dock while dragging: near the left/right edge → vertical; elsewhere → top.
    /// Small hysteresis so the layout doesn't flicker at the boundary.
    static func dock(for p: CGPoint, in size: CGSize, current: AppSettings.ToolbarDock) -> AppSettings.ToolbarDock {
        let enter: CGFloat = 0.16, leave: CGFloat = 0.22
        let left = current == .left ? leave : enter
        let right = current == .right ? leave : enter
        if p.x < size.width * left { return .left }
        if p.x > size.width * (1 - right) { return .right }
        return .top
    }

    private func finishDrag(at location: CGPoint) {
        let nearest = Self.dock(for: location, in: rootSize, current: effectiveDock)
        withAnimation(Theme.Motion.smooth) {
            settings.toolbarDock = nearest
            dragLocation = nil
            previewDock = nil
            isDragging = false
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        editor.applyTopInset()
    }

    // MARK: Tools

    private func symbol(for tool: EditorTool) -> String {
        switch tool {
        case .hand: return "hand.raised"
        case .pen: return "pencil.tip"
        case .highlighter: return "highlighter"
        case .eraser: return tools.eraserMode == .stroke ? "eraser.line.dashed" : "eraser"
        case .lasso: return "lasso"
        case .aiLasso: return "text.viewfinder"   // not used: AI lasso uses the FlowNib asset
        }
    }

    private func label(for tool: EditorTool) -> Text {
        switch tool {
        case .hand: return Text("Hand", tableName: "Editor")
        case .pen: return Text("Pen", tableName: "Editor")
        case .highlighter: return Text("Highlighter", tableName: "Editor")
        case .eraser: return Text("Eraser", tableName: "Editor")
        case .lasso: return Text("Lasso", tableName: "Editor")
        case .aiLasso: return Text("AI lasso", tableName: "Editor")
        }
    }

    private func colorDot(for tool: EditorTool) -> Color? {
        switch tool {
        case .pen: return Color(uiColor: tools.penColor)
        case .highlighter: return Color(uiColor: tools.highlighterColor)
        default: return nil
        }
    }

    private func optionsBinding(_ tool: EditorTool) -> Binding<Bool> {
        Binding(
            get: { tools.optionsTool == tool },
            set: { shown in
                if !shown, tools.optionsTool == tool { tools.optionsTool = nil }
            }
        )
    }

    private var popoverEdge: Edge {
        switch settings.toolbarDock {
        case .top: return .top
        case .left: return .leading
        case .right: return .trailing
        }
    }

    @ViewBuilder
    private func toolButton(_ tool: EditorTool) -> some View {
        let active = tools.tool == tool
        Button {
            tools.select(tool)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .fill(active ? Theme.Colors.accent : Color.clear)
                    .frame(width: Theme.Size.toolHighlight, height: Theme.Size.toolHighlight)
                    .scaleEffect(active ? 1.04 : 1)
                let icon = Image(systemName: symbol(for: tool))
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(active ? Theme.Colors.onAccent : Theme.Colors.textPrimary)
                    .scaleEffect(active ? 1.04 : 1)
                if let dot = colorDot(for: tool) {
                    let stack = isHorizontal ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
                    stack {
                        icon
                        Circle()
                            .fill(dot)
                            .overlay(Circle().strokeBorder(Theme.Colors.surfaceRaised, lineWidth: 1))
                            .frame(width: 5, height: 5)
                    }
                } else {
                    icon
                }
            }
            .frame(width: Theme.Size.hitTarget, height: Theme.Size.hitTarget)
            .contentShape(Rectangle())
            .animation(Theme.Motion.bouncy, value: active)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("tool-\(tool.rawValue)")
        .accessibilityLabel(label(for: tool))
        .accessibilityAddTraits(active ? .isSelected : [])
        .popover(isPresented: optionsBinding(tool), arrowEdge: popoverEdge) {
            ToolOptionsView(tool: tool, tools: tools, settings: settings)
                .presentationCompactAdaptation(.popover)
                .presentationBackground(Theme.Colors.surfaceRaised)
        }
    }

    // MARK: AI (solid AI accent, never a gradient)

    /// The two AI buttons grouped on a soft AI plate (horizontal when top-docked, vertical on the sides).
    private var aiGroup: some View {
        let layout = isHorizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            aiLassoButton
            aiPageButton
        }
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.Colors.aiSoft))
    }

    private var aiLassoButton: some View {
        let active = tools.tool == .aiLasso
        return Button {
            tools.select(.aiLasso)
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                    .fill(active ? Theme.Colors.ai : Color.clear)
                    .frame(width: Theme.Size.toolHighlight, height: Theme.Size.toolHighlight)
                    .scaleEffect(active ? 1.04 : 1)
                Image("FlowNib.outline")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .foregroundStyle(active ? Theme.Colors.onAi : Theme.Colors.aiLine)
                    .scaleEffect(active ? 1.04 : 1)
            }
            .frame(width: Theme.Size.hitTarget, height: Theme.Size.hitTarget)
            .contentShape(Rectangle())
            .animation(Theme.Motion.bouncy, value: active)
        }
        .buttonStyle(.plain)
        .opacity(ai.isBusy ? 0.5 : 1)
        .accessibilityIdentifier("tool-aiLasso")
        .accessibilityLabel(Text("AI lasso", tableName: "Editor"))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var aiPageButton: some View {
        Button {
            editor.requestFullPageAI()
        } label: {
            Image(systemName: "text.viewfinder")
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(Theme.Colors.aiLine)
                .frame(width: Theme.Size.hitTarget, height: Theme.Size.hitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(ai.isBusy ? 0.5 : 1)
        .accessibilityIdentifier("tool-aiPage")
        .accessibilityLabel(Text("Ask AI about this page", tableName: "Editor"))
    }

    // MARK: Undo / redo

    private var undoButton: some View {
        Button { editor.undo() } label: {
            Image(systemName: "arrow.uturn.backward")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(width: Theme.Size.hitTarget, height: Theme.Size.hitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!editor.canUndo)
        .opacity(editor.canUndo ? 1 : 0.3)
        .keyboardShortcut("z", modifiers: .command)
        .accessibilityIdentifier("undoButton")
        .accessibilityLabel(Text("Undo", tableName: "Editor"))
    }

    private var redoButton: some View {
        Button { editor.redo() } label: {
            Image(systemName: "arrow.uturn.forward")
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(width: Theme.Size.hitTarget, height: Theme.Size.hitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!editor.canRedo)
        .opacity(editor.canRedo ? 1 : 0.3)
        .keyboardShortcut("z", modifiers: [.command, .shift])
        .accessibilityIdentifier("redoButton")
        .accessibilityLabel(Text("Redo", tableName: "Editor"))
    }
}

// MARK: - Dock targets

/// Dashed outlines shown while the toolbar is dragged.
struct DockTargets: View {
    let size: CGSize

    static func anchors(in size: CGSize) -> [(AppSettings.ToolbarDock, CGPoint)] {
        [
            (.top, CGPoint(x: size.width / 2, y: EditorChrome.top + EditorChrome.barHeight / 2)),
            (.left, CGPoint(x: 12 + 28, y: size.height / 2)),
            (.right, CGPoint(x: size.width - 12 - 28, y: size.height / 2))
        ]
    }

    var body: some View {
        let horizontalLength = min(520, size.width - 160)
        let verticalLength = min(560, size.height - 200)
        ZStack {
            target.frame(width: horizontalLength, height: EditorChrome.barHeight)
                .position(x: size.width / 2, y: EditorChrome.top + EditorChrome.barHeight / 2)
            target.frame(width: 56, height: verticalLength)
                .position(x: 12 + 28, y: size.height / 2)
            target.frame(width: 56, height: verticalLength)
                .position(x: size.width - 12 - 28, y: size.height / 2)
        }
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    private var target: some View {
        RoundedRectangle(cornerRadius: Theme.Radius.toolbar, style: .continuous)
            .strokeBorder(Theme.Colors.accent.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
    }
}

// MARK: - Tool options popover

struct ToolOptionsView: View {
    let tool: EditorTool
    @ObservedObject var tools: EditorToolState
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch tool {
            case .pen: penOptions
            case .highlighter: highlighterOptions
            case .eraser: eraserOptions
            default: EmptyView()
            }
        }
        .padding(12)
        .background(Theme.Colors.surfaceRaised)
    }

    private var penOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ForEach(Theme.Ink.pens.indices, id: \.self) { i in
                    swatch(Color(uiColor: Theme.Ink.pens[i]), selected: tools.penColorIndex == i) {
                        tools.penColorIndex = i
                    }
                    .accessibilityIdentifier("penColor-\(i)")
                }
            }
            Hairline()
            widthRow(widths: Theme.Ink.penWidths, selected: tools.penWidthIndex, idPrefix: "penWidth",
                     sample: { w in Capsule().fill(Theme.Colors.textPrimary).frame(width: 26, height: max(w, 1.5)) }) {
                tools.penWidthIndex = $0
            }
        }
    }

    private var highlighterOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ForEach(Theme.Ink.highlighters.indices, id: \.self) { i in
                    let selected = tools.highlighterColorIndex == i
                    Button { tools.highlighterColorIndex = i } label: {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color(uiColor: Theme.Ink.highlighters[i]).opacity(Theme.Ink.highlighterAlpha + 0.25))
                            .frame(width: 30, height: 18)
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(selected ? Theme.Colors.surfaceRaised : Color.clear, lineWidth: 2)
                                    .padding(-2)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(selected ? Theme.Colors.ruleStrong : Color.clear, lineWidth: 2)
                                    .padding(-4)
                            )
                            .frame(width: 40, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hlColor-\(i)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Hairline()
            widthRow(widths: Theme.Ink.highlighterWidths, selected: tools.highlighterWidthIndex, idPrefix: "hlWidth",
                     sample: { w in
                         RoundedRectangle(cornerRadius: 2)
                             .fill(Color(uiColor: tools.highlighterColor).opacity(0.6))
                             .frame(width: 26, height: w * 0.4)
                     }) {
                tools.highlighterWidthIndex = $0
            }
        }
    }

    private var eraserOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(selection: $tools.eraserMode) {
                Label { Text("Partial", tableName: "Editor") } icon: { Image(systemName: "eraser") }
                    .tag(EditorToolState.EraserMode.partial)
                Label { Text("Stroke", tableName: "Editor") } icon: { Image(systemName: "eraser.line.dashed") }
                    .tag(EditorToolState.EraserMode.stroke)
            } label: {
                Text("Eraser mode", tableName: "Editor")
            }
            .pickerStyle(.segmented)
            .frame(width: 240)
            .accessibilityIdentifier("eraserMode")
            Hairline()
            Toggle(isOn: $settings.autoReturnToPen) {
                Text("Return to pen", tableName: "Editor").font(Theme.Font.callout)
            }
            .tint(Theme.Colors.accent)
            .frame(width: 240)
            .accessibilityIdentifier("autoReturnToggle")
        }
    }

    private func swatch(_ color: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(color).frame(width: 30, height: 30)
                if selected {
                    // 2 pt surfaceRaised gap, then a 2 pt ruleStrong ring outside it.
                    Circle().strokeBorder(Theme.Colors.surfaceRaised, lineWidth: 2).frame(width: 34, height: 34)
                    Circle().strokeBorder(Theme.Colors.ruleStrong, lineWidth: 2).frame(width: 38, height: 38)
                }
            }
            .frame(width: 38, height: 38)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func widthRow<S: View>(widths: [CGFloat], selected: Int, idPrefix: String,
                                   @ViewBuilder sample: @escaping (CGFloat) -> S,
                                   onSelect: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 6) {
            ForEach(widths.indices, id: \.self) { i in
                Button { onSelect(i) } label: {
                    sample(widths[i])
                        .frame(width: 40, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected == i ? Theme.Colors.accentSoft : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(selected == i ? Theme.Colors.ruleStrong : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("\(idPrefix)-\(i)")
                .accessibilityAddTraits(selected == i ? .isSelected : [])
            }
        }
    }
}
