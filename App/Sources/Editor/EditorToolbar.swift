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
    /// Drawn inside the solid top bar (no own chrome) — bar style, docked top, not dragging.
    var embedded: Bool = false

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
            presetInkwells
            separator
            aiGroup
            separator
            undoButton
            redoButton
        }
        .padding(2)
        .background {
            if !(embedded && isHorizontal && !isDragging) {
                Color.clear.editorBarChrome(radius: Theme.Radius.toolbar)
            }
        }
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
                        // Ink drop: the dot refills with the new colour (calm 120 ms spring).
                        Circle()
                            .fill(dot)
                            .overlay(Circle().strokeBorder(Theme.Colors.surfaceRaised, lineWidth: 1))
                            .frame(width: 5, height: 5)
                            .id(dot.description)
                            .transition(.scale(scale: 0.2).combined(with: .opacity))
                            .animation(Theme.Motion.snappy, value: dot.description)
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
    /// 3 favourite pens/highlighters: tap = switch, long-press = save the current tool there.
    private var presetInkwells: some View {
        let layout = isHorizontal ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        return layout {
            ForEach(0..<tools.presets.count, id: \.self) { i in
                let p = tools.presets[i]
                let active = tools.isPresetActive(i)
                ZStack {
                    // Every inkwell carries a subtle ring so dark inks stay visible on a dark
                    // bar (and white / pale inks on a light one).
                    if p.isHighlighter {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color(uiColor: p.color))
                            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .strokeBorder(Theme.Colors.ruleStrong.opacity(0.35), lineWidth: 1))
                            .frame(width: 20, height: 12)
                    } else {
                        Circle()
                            .fill(Color(uiColor: p.color))
                            .overlay(Circle().strokeBorder(Theme.Colors.ruleStrong.opacity(0.35), lineWidth: 1))
                            .frame(width: 10 + CGFloat(p.widthIndex) * 2.5, height: 10 + CGFloat(p.widthIndex) * 2.5)
                    }
                    Circle()
                        .strokeBorder(active ? Theme.Colors.ruleStrong : Color.clear, lineWidth: 1.5)
                        .frame(width: 28, height: 28)
                }
                .frame(width: 36, height: Theme.Size.hitTarget)
                .contentShape(Rectangle())
                .onTapGesture { tools.applyPreset(i) }
                .onLongPressGesture(minimumDuration: 0.5) { tools.savePreset(i) }
                .animation(Theme.Motion.snappy, value: active)
                .accessibilityElement()
                .accessibilityIdentifier("preset-\(i)")
                .accessibilityLabel(Text("Preset \(i + 1)", tableName: "Editor"))
                .accessibilityAddTraits(.isButton)
            }
        }
    }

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
    var topY: CGFloat = EditorChrome.top + EditorChrome.barHeight / 2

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
                .position(x: size.width / 2, y: topY)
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
    @State private var customColor: Color = .black

    static let panelWidth: CGFloat = 320
    private var contentWidth: CGFloat { Self.panelWidth - 36 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch tool {
            case .pen: penOptions
            case .highlighter: highlighterOptions
            case .eraser: eraserOptions
            case .lasso: lassoOptions
            default: EmptyView()
            }
        }
        // One width for every tool panel; insets keep content well clear of the popover's
        // rounded corners (≥ 18 pt sides, 18 pt top/bottom).
        .padding(.horizontal, 18)
        .padding(.vertical, 18)
        .frame(width: Self.panelWidth, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.Colors.surfaceRaised)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("toolOptions-\(tool.rawValue)")
    }

    private func header(_ title: Text, trailing: String? = nil) -> some View {
        HStack {
            title.font(Theme.Font.eyebrow).textCase(.uppercase).tracking(0.8)
                .foregroundStyle(Theme.Colors.textTertiary)
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer()
            if let trailing {
                Text(verbatim: trailing).font(Theme.Font.eyebrow).foregroundStyle(Theme.Colors.textTertiary)
            }
        }
    }

    // MARK: Pen

    private var penOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            header(Text("Pen", tableName: "Editor"), trailing: String(format: "%.1f PT", tools.penInkWidth))
            StrokePreview(tool: tools.penType.inkTool, color: tools.penColor, width: tools.penInkWidth)
                .frame(height: 44)
                .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.Colors.rule, lineWidth: 1))
                .accessibilityIdentifier("penPreview")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 0) {
                ForEach(Theme.Ink.pens.indices, id: \.self) { i in
                    swatch(Color(uiColor: Theme.Ink.pens[i]), selected: tools.penColorIndex == i) {
                        tools.penColorIndex = i
                    }
                    .accessibilityIdentifier("penColor-\(i)")
                }
                // "+": custom colour (system picker opens inside the popover).
                ColorPicker(selection: Binding(
                    get: { Color(uiColor: InkColor(rgba: tools.penCustomRGBA).uiColor) },
                    set: { c in tools.penCustomRGBA = InkColor(UIColor(c)).rgba; tools.penColorIndex = -1 }
                ), supportsOpacity: false) { EmptyView() }
                .labelsHidden()
                .frame(width: 38, height: 38)
                .overlay(Circle().strokeBorder(tools.penColorIndex == -1 ? Theme.Colors.ruleStrong : Color.clear, lineWidth: 2).frame(width: 38, height: 38))
                .accessibilityIdentifier("penCustomColor")
            }
            Hairline()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 5), spacing: 0) {
                ForEach(EditorToolState.inkPenWidths.indices, id: \.self) { i in
                    let w = EditorToolState.inkPenWidths[i]
                    Button { tools.penWidthIndex = i } label: {
                        Circle().fill(Theme.Colors.textPrimary)
                            .frame(width: 3 + w * 1.6, height: 3 + w * 1.6)
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(tools.penWidthIndex == i ? Theme.Colors.accentSoft : Color.clear))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(tools.penWidthIndex == i ? Theme.Colors.ruleStrong : Color.clear, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("penWidth-\(i)")
                }
            }
            Picker(selection: $tools.penType) {
                Text("Fountain", tableName: "Editor").tag(EditorToolState.PenType.fountain)
                Text("Ballpoint", tableName: "Editor").tag(EditorToolState.PenType.ballpoint)
                Text("Pencil", tableName: "Editor").tag(EditorToolState.PenType.pencil)
            } label: { Text("Pen type", tableName: "Editor") }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("penType")
            Hairline()
            saveToPresets
        }
    }

    private var saveToPresets: some View {
        HStack(spacing: 8) {
            Image(systemName: "bookmark").foregroundStyle(Theme.Colors.textSecondary)
            Text("Save to presets", tableName: "Editor").font(Theme.Font.callout).foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 8)
            ForEach(0..<3, id: \.self) { i in
                Button { tools.savePreset(i) } label: {
                    Text(verbatim: "\(i + 1)")
                        .font(Theme.Font.number)
                        .frame(width: 30, height: 30)
                        .background(Theme.Colors.surfaceSunken, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("savePreset-\(i)")
            }
        }
    }

    // MARK: Highlighter

    private var highlighterOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            header(Text("Highlighter", tableName: "Editor"))
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 5), spacing: 0) {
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
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hlColor-\(i)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Hairline()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 0) {
                ForEach(EditorToolState.inkHighlighterWidths.indices, id: \.self) { i in
                    Button { tools.highlighterWidthIndex = i } label: {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(uiColor: tools.highlighterColor).opacity(0.6))
                            .frame(width: 30, height: EditorToolState.inkHighlighterWidths[i] * 0.45)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(tools.highlighterWidthIndex == i ? Theme.Colors.accentSoft : Color.clear))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(tools.highlighterWidthIndex == i ? Theme.Colors.ruleStrong : Color.clear, lineWidth: 1))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("hlWidth-\(i)")
                }
            }
            Hairline()
            Toggle(isOn: $tools.snapHighlighterToText) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Snap to text", tableName: "Editor").font(Theme.Font.callout)
                        .lineLimit(1).minimumScaleFactor(0.8)
                    Text("Straightens onto the text line", tableName: "Editor").font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .lineLimit(1).minimumScaleFactor(0.75)
                }
            }
            .tint(Theme.Colors.accent)
            .accessibilityIdentifier("hlSnapToggle")
            saveToPresets
        }
    }

    // MARK: Eraser

    private var eraserOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            header(Text("Eraser", tableName: "Editor"))
            Picker(selection: $tools.eraserMode) {
                Text("Partial", tableName: "Editor").tag(EditorToolState.EraserMode.partial)
                Text("Stroke", tableName: "Editor").tag(EditorToolState.EraserMode.stroke)
                Text("Highlight", tableName: "Editor").tag(EditorToolState.EraserMode.highlighter)
            } label: {
                Text("Eraser mode", tableName: "Editor")
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("eraserMode")
            Text(eraserHint, tableName: "Editor").font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textTertiary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Hairline()
            Toggle(isOn: $settings.autoReturnToPen) {
                Text("Return to pen", tableName: "Editor").font(Theme.Font.callout)
                    .lineLimit(1).minimumScaleFactor(0.8)
            }
            .tint(Theme.Colors.accent)
            .accessibilityIdentifier("autoReturnToggle")
        }
    }

    private var eraserHint: LocalizedStringKey {
        switch tools.eraserMode {
        case .partial: return "Erases only where the Pencil passes"
        case .stroke: return "Removes whole strokes"
        case .highlighter: return "Removes highlighter only; pen ink stays"
        }
    }

    // MARK: Lasso

    private var lassoOptions: some View {
        VStack(alignment: .leading, spacing: 10) {
            header(Text("Lasso", tableName: "Editor"))
            Picker(selection: $tools.lassoFilter) {
                Text("All", tableName: "Editor").tag(EditorToolState.LassoFilter.all)
                Text("Handwriting", tableName: "Editor").tag(EditorToolState.LassoFilter.ink)
                Text("Highlights", tableName: "Editor").tag(EditorToolState.LassoFilter.highlighter)
            } label: { Text("Selects", tableName: "Editor") }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("lassoFilter")
            Text("A straight drag selects a rectangle.", tableName: "Editor")
                .font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textTertiary)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func swatch(_ color: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle().fill(color).frame(width: 28, height: 28)
                if selected {
                    Circle().strokeBorder(Theme.Colors.surfaceRaised, lineWidth: 2).frame(width: 32, height: 32)
                    Circle().strokeBorder(Theme.Colors.ruleStrong, lineWidth: 2).frame(width: 36, height: 36)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Live sample stroke drawn exactly like real ink: the same dynamics (fountain nib / speed),
/// outline options and renderer (pencil grain / opacity), so the three pen types read differently.
struct StrokePreview: View {
    let tool: InkTool
    let color: UIColor
    let width: Double

    var body: some View {
        Canvas { ctx, size in
            let w = Double(size.width), h = Double(size.height)
            let pipe = InkStrokePipeline(tool: tool, color: InkColor(color),
                                         width: tool == .pencil ? width * 0.8 : width, scale: 1)
            // A loop-and-wave like handwriting: down-strokes, cross-strokes, speed changes.
            for i in 0..<90 {
                let t = Double(i) / 89
                let x = 16 + t * (w - 32) + sin(t * .pi * 6) * 10
                let y = h / 2 + sin(t * .pi * 3) * h * 0.25 + cos(t * .pi * 6) * h * 0.12
                let pressure = 0.35 + 0.45 * sin(t * .pi)
                pipe.add(InkPoint(x: x, y: y, pressure: pressure, time: t * (0.5 + 0.4 * t)))
            }
            let stroke = pipe.finish()
            ctx.withCGContext { cg in InkRenderer.draw(InkDrawing(strokes: [stroke]), in: cg) }
        }
        .animation(Theme.Motion.snappy, value: width)
    }
}
