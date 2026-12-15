import SwiftUI
import UIKit

// MARK: - Lasso action strip

/// Strip above (or below) a lasso selection: Copy · Cut · Duplicate · Colour · Delete · Paste ·
/// Save to Pocket | Ask AI (cobalt). "Colour" turns the strip into a palette in place.
struct LassoActionStrip: View {
    @ObservedObject var editor: EditorController
    let selection: LassoSelection
    let rect: CGRect
    let rootSize: CGSize
    @State private var recoloring = false

    private let height: CGFloat = 46

    var body: some View {
        let width: CGFloat = recoloring ? 300 : 520
        let above = rect.minY - height / 2 - 12
        let y = above > height ? above : min(rect.maxY + height / 2 + 12, rootSize.height - height)
        let x = min(max(rect.midX, width / 2 + 12), rootSize.width - width / 2 - 12)
        return Group {
            if recoloring { palette } else { actions }
        }
        .padding(.horizontal, 6)
        .frame(height: height)
        .floatingChrome(radius: Theme.Radius.button + 4)
        .fixedSize()
        .position(x: x, y: y)
        .animation(Theme.Motion.snappy, value: recoloring)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lassoStrip")
    }

    private var actions: some View {
        HStack(spacing: 0) {
            item("doc.on.doc", Text("Copy", tableName: "Editor"), id: "lassoCopy") { editor.lassoCopy() }
            item("scissors", Text("Cut", tableName: "Editor"), id: "lassoCut") { editor.lassoCut() }
            item("plus.square.on.square", nil, id: "lassoDuplicate") { editor.lassoDuplicate() }
            Button { recoloring = true } label: {
                HStack(spacing: 5) {
                    Circle().fill(Theme.Colors.textPrimary).frame(width: 12, height: 12)
                    Text("Color", tableName: "Editor").font(Theme.Font.chip)
                }
                .foregroundStyle(Theme.Colors.textPrimary)
                .padding(.horizontal, 10)
                .frame(height: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("lassoColor")
            item("trash", nil, id: "lassoDelete", tint: Theme.Colors.danger) { editor.lassoDelete() }
            if editor.canPaste {
                item("doc.on.clipboard", nil, id: "lassoPaste") { editor.lassoPaste() }
            }
            item("rectangle.on.rectangle.angled", nil, id: "lassoPocket") { editor.lassoSaveToPocket() }
                .accessibilityLabel(Text("Save to Pocket", tableName: "Pocket"))
            Hairline(vertical: true, length: 24).padding(.horizontal, 4)
            Button { editor.lassoAskAI() } label: {
                HStack(spacing: 5) {
                    Image("FlowNib.outline").renderingMode(.template).resizable().scaledToFit().frame(width: 15, height: 15)
                    Text("Ask AI", tableName: "Editor").font(Theme.Font.chip)
                }
                .foregroundStyle(Theme.Colors.onAi)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Theme.Colors.ai, in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("lassoAskAI")
        }
    }

    private var palette: some View {
        HStack(spacing: 6) {
            Button { recoloring = false } label: {
                Image(systemName: "chevron.left").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textSecondary).frame(width: 32, height: 40)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("lassoColorBack")
            ForEach(Theme.Ink.pens.indices, id: \.self) { i in
                Button {
                    editor.lassoRecolor(Theme.Ink.pens[i])
                } label: {
                    Circle().fill(Color(uiColor: Theme.Ink.pens[i])).frame(width: 24, height: 24)
                        .frame(width: 36, height: 40).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("lassoColor-\(i)")
            }
        }
    }

    private func item(_ symbol: String, _ label: Text?, id: String, tint: Color = Theme.Colors.textPrimary,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 15, weight: .regular))
                if let label { label.font(Theme.Font.chip) }
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 9)
            .frame(height: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

// MARK: - Solution space controls

/// Shown for the active solution space: cut lines with scissors + label, a paper picker at the top
/// right and a bottom resize handle ("310 PT", 24 pt grid, 80–1200, applied on release, undoable).
struct SpaceControls: View {
    @ObservedObject var editor: EditorController
    let space: ActiveSpace
    let rootRect: CGRect
    let scale: CGFloat
    @State private var dragDelta: CGFloat = 0
    @State private var dragging = false

    var body: some View {
        let r = rootRect
        let previewHeight = min(1200, max(80, ((space.height + dragDelta / max(scale, 0.01)) / 24).rounded() * 24))
        let bottomY = r.minY + previewHeight * scale
        ZStack(alignment: .topLeading) {
            // Cut lines with scissors marks.
            cutLine(y: r.minY, rect: r)
            cutLine(y: bottomY, rect: r)
            Text("SOLUTION SPACE", tableName: "Editor")
                .font(Theme.Font.eyebrow)
                .tracking(0.8)
                .foregroundStyle(Theme.Colors.textTertiary)
                .position(x: r.maxX - 90, y: r.minY + 14)
                .allowsHitTesting(false)
            paperPicker
                .position(x: r.maxX - 100, y: r.minY + 44)
            handle(height: previewHeight)
                .position(x: r.midX, y: bottomY)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("spaceControls")
    }

    private func cutLine(y: CGFloat, rect r: CGRect) -> some View {
        ZStack(alignment: .leading) {
            Path { p in p.move(to: CGPoint(x: r.minX, y: y)); p.addLine(to: CGPoint(x: r.maxX, y: y)) }
                .stroke(Theme.Colors.ruleStrong.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            Image(systemName: "scissors")
                .font(.system(size: 10))
                .foregroundStyle(Theme.Colors.textTertiary)
                .position(x: r.minX - 10, y: y)
        }
        .allowsHitTesting(false)
    }

    private var paperPicker: some View {
        HStack(spacing: 2) {
            ForEach([PaperStyle.blank, .dotted, .grid, .lined, .graph, .cornell]) { style in
                Button {
                    editor.updateSpace(pageID: space.pageID, spaceID: space.spaceID, paper: style)
                } label: {
                    TemplateSwatch(style: style)
                        .frame(width: 22, height: 22)
                        .overlay(RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(style == space.paper ? Theme.Colors.ruleStrong : Theme.Colors.rule,
                                          lineWidth: style == space.paper ? 2 : 1))
                        .frame(width: 30, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("spacePaper-\(style.rawValue)")
            }
        }
        .padding(.horizontal, 4)
        .floatingChrome(radius: Theme.Radius.button)
    }

    private func handle(height: CGFloat) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(Theme.Colors.textSecondary).frame(width: 18, height: 3)
            Text(verbatim: "\(Int(height)) PT").font(Theme.Font.eyebrow).foregroundStyle(Theme.Colors.textSecondary)
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .floatingChrome(radius: 15)
        .frame(width: 120, height: 44)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(EditorView.rootSpace))
                .onChanged { v in dragging = true; dragDelta = v.translation.height }
                .onEnded { v in
                    let newHeight = space.height + v.translation.height / max(scale, 0.01)
                    dragging = false
                    dragDelta = 0
                    editor.updateSpace(pageID: space.pageID, spaceID: space.spaceID, height: newHeight)
                }
        )
        .accessibilityIdentifier("spaceResizeHandle")
    }
}
