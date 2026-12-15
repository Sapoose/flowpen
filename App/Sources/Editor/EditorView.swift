import SwiftUI
import UIKit

/// Full-screen notebook editor (presented by the Library). Dismiss with `@Environment(\.dismiss)`.
struct EditorView: View {
    /// Named coordinate space of the editor root (same space as `AIOverlay` and `rectOnScreen`).
    static let rootSpace = "editorRoot"

    @StateObject private var editor: EditorController
    @StateObject private var ai = AIController()
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismiss) private var dismiss

    /// Measured long side of the tool toolbar (same in horizontal and vertical layouts).
    @State private var toolbarLength: CGFloat = 440
    @State private var toolbarDragLocation: CGPoint?
    @State private var toolbarPreviewDock: AppSettings.ToolbarDock?
    @State private var isDraggingToolbar = false
    @State private var isRenaming = false
    @State private var renameText = ""

    init(notebook: Notebook) {
        _editor = StateObject(wrappedValue: EditorController(notebook: notebook))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                EditorCanvasRepresentable(controller: editor)
                    .ignoresSafeArea()

                if isDraggingToolbar {
                    DockTargets(size: geo.size)
                }

                topRow(size: geo.size)

                sidePanel

                toolbar(size: geo.size)

                PagePill(current: editor.currentIndex + 1,
                         total: editor.pageCount,
                         isActive: editor.isScrolling) { n in
                    guard n >= 1, n <= editor.pageCount else { return false }
                    editor.goToPage(n - 1)
                    return true
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(20)
                .padding(.trailing, trailingPanelWidth)
                .opacity(ai.chipsVisible ? 0 : 1)
                .allowsHitTesting(!ai.chipsVisible)
                .animation(Theme.Motion.fade, value: ai.chipsVisible)

                if let request = editor.spaceMenu {
                    SpaceMenuView(request: request, rootSize: geo.size,
                                  onSize: { editor.insertSpace($0, at: request) },
                                  onRemoveSpace: { editor.requestRemoveSpace(request) },
                                  onBlankAfter: { editor.insertBlankPage(after: request.pageID) },
                                  onDismiss: { editor.spaceMenu = nil })
                }

                AIOverlay(controller: ai)

                if TestMode.isUITest {
                    // Invisible probe for UI tests: stroke count of the current page.
                    Rectangle().fill(Color.white.opacity(0.001))
                        .frame(width: 2, height: 2)
                        .accessibilityElement()
                        .accessibilityIdentifier("inkStrokeCount")
                        .accessibilityValue(Text(verbatim: "\(editor.debugStrokeCount)"))
                        .allowsHitTesting(false)
                }
            }
            .coordinateSpace(name: Self.rootSpace)
            .animation(Theme.Motion.fade, value: isDraggingToolbar)
            .animation(Theme.Motion.snappy, value: editor.spaceMenu)
            .onAppear {
                editor.rootOriginInWindow = geo.frame(in: .global).origin
                editor.bind(ai: ai)
            }
            .onChange(of: geo.frame(in: .global)) {
                editor.rootOriginInWindow = geo.frame(in: .global).origin
            }
        }
        .background(Theme.Colors.canvas.ignoresSafeArea())
        .onChange(of: settings.toolbarDockRaw) { editor.applyTopInset() }
        .onPreferenceChange(BubbleWidthKey.self) { widths in
            if let w = widths["toolbar"], abs(w - toolbarLength) > 0.5, !isDraggingToolbar { toolbarLength = w }
        }
        .onAppear { editor.topChromeInset = EditorChrome.top + EditorChrome.barHeight; editor.applyTopInset() }
        .alert(Text("Rename notebook", tableName: "Editor"), isPresented: $isRenaming) {
            TextField(String(localized: "Notebook name", table: "Editor"), text: $renameText)
                .accessibilityIdentifier("editorTitleField")
            Button {
                editor.rename(renameText)
            } label: {
                Text("Save", tableName: "Editor")
            }
            Button(role: .cancel) {} label: { Text("Cancel", tableName: "Editor") }
        }
        .onChange(of: settings.useClassicInk) { editor.inkModeDidChange() }
        // Not teardown here: a full-screen presentation on top (Settings) also fires onDisappear,
        // and tearing the AI layer down then left the lasso dead until the notebook was reopened.
        .onDisappear { editor.saveAll() }
        .alert(Text("Remove this space?", tableName: "Editor"),
               isPresented: Binding(get: { editor.pendingSpaceRemoval != nil },
                                    set: { if !$0 { editor.pendingSpaceRemoval = nil } })) {
            Button(role: .destructive) {
                if let r = editor.pendingSpaceRemoval { editor.removeSpace(r) }
            } label: {
                Text("Remove", tableName: "Editor")
            }
            .accessibilityIdentifier("confirmRemoveSpace")
            Button(role: .cancel) {
                editor.pendingSpaceRemoval = nil
            } label: {
                Text("Cancel", tableName: "Editor")
            }
        } message: {
            Text("The ink inside this space will be deleted.", tableName: "Editor")
        }
    }

    // MARK: Side bars (non-modal; one at a time; overlay the canvas edge)

    /// Thumbnails go on the leading edge, search on the trailing edge (AI history is drawn by
    /// AIOverlay on the trailing edge). Each moves to the other edge to avoid a side-docked toolbar.
    private var thumbnailsOnTrailing: Bool { settings.toolbarDock == .left }
    private var searchOnTrailing: Bool { settings.toolbarDock != .right }

    @ViewBuilder
    private var sidePanel: some View {
        switch editor.activeSidePanel {
        case .thumbnails:
            ThumbnailsPanel(editor: editor) { closePanel() }
                .editorSidePanel(trailing: thumbnailsOnTrailing)
        case .search:
            SearchPanel(editor: editor) { closePanel() }
                .editorSidePanel(trailing: searchOnTrailing)
        case .aiHistory, .none:
            EmptyView()
        }
    }

    private func closePanel() {
        withAnimation(Theme.Motion.smooth) { editor.activeSidePanel = nil }
    }

    private func toggle(_ panel: EditorSidePanel) {
        endEditing()
        withAnimation(Theme.Motion.smooth) { editor.toggleSidePanel(panel) }
    }

    private var leadingPanelWidth: CGFloat {
        switch editor.activeSidePanel {
        case .thumbnails: return thumbnailsOnTrailing ? 0 : ThumbnailsPanel.width
        case .search: return searchOnTrailing ? 0 : SearchPanel.width
        default: return 0
        }
    }

    private var trailingPanelWidth: CGFloat {
        switch editor.activeSidePanel {
        case .thumbnails: return thumbnailsOnTrailing ? ThumbnailsPanel.width : 0
        case .search: return searchOnTrailing ? SearchPanel.width : 0
        default: return 0
        }
    }

    // MARK: Top row (one slim row: back · title · toolbar · actions; pages scroll underneath)

    private struct RowLayout {
        var compact: Bool          // thumbnails + AI history moved into the More menu
        var titleWidth: CGFloat    // 0 = title hidden
        var toolbarCenterX: CGFloat
        var trailingWidth: CGFloat
    }

    /// Everything stays in one row: first the title shrinks/hides, then less-used actions move
    /// into the More menu (never a second row).
    private func rowLayout(_ size: CGSize) -> RowLayout {
        let m = EditorChrome.margin, gap: CGFloat = 8
        let back = EditorChrome.barHeight
        let toolbarInRow = (toolbarPreviewDock ?? settings.toolbarDock) == .top
        let tb = toolbarInRow ? toolbarLength : 0
        func extra(_ trailing: CGFloat) -> CGFloat { size.width - 2 * m - back - trailing - gap * 2 - tb }
        var compact = false
        var trailing = EditorChrome.trailingFull
        var e = extra(trailing)
        if e < 0 {
            compact = true
            trailing = EditorChrome.trailingCompact
            e = extra(trailing)
        }
        let titleW: CGFloat = e >= 70 ? min(170, e - gap) : 0
        let left = m + back + gap + (titleW > 0 ? titleW + gap : 0)
        let right = size.width - m - trailing - gap
        return RowLayout(compact: compact, titleWidth: titleW, toolbarCenterX: (left + right) / 2, trailingWidth: trailing)
    }

    private func topRow(size: CGSize) -> some View {
        let layout = rowLayout(size)
        return HStack(alignment: .center, spacing: 8) {
            backButton
            if layout.titleWidth > 0 {
                Text(editor.title)
                    .font(Theme.Font.subhead)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: layout.titleWidth, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { beginRename() }
                    .accessibilityIdentifier("editorTitle")
                    .accessibilityAddTraits(.isButton)
            }
            Spacer(minLength: 0)
            actionsCapsule(compact: layout.compact)
        }
        .frame(height: EditorChrome.barHeight)
        .padding(.horizontal, EditorChrome.margin)
        .padding(.top, EditorChrome.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var backButton: some View {
        Button(action: close) {
            Image(systemName: "chevron.left")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(width: Theme.Size.hitTarget, height: Theme.Size.hitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: EditorChrome.barHeight, height: EditorChrome.barHeight)
        .editorBarChrome(radius: EditorChrome.barHeight / 2)
        .accessibilityIdentifier("backButton")
        .accessibilityLabel(Text("Back", tableName: "Editor"))
    }

    private func actionsCapsule(compact: Bool) -> some View {
        HStack(spacing: 0) {
            BarIconButton(symbol: "magnifyingglass", id: "searchButton",
                          label: Text("Search", tableName: "Editor")) {
                toggle(.search)
            }
            if !compact {
                BarIconButton(symbol: "square.grid.2x2", id: "thumbnailsButton",
                              label: Text("Pages", tableName: "Editor")) {
                    toggle(.thumbnails)
                }
                BarIconButton(symbol: "bubble.left.and.text.bubble.right", id: "aiHistoryButton",
                              label: Text("AI history", tableName: "Editor"), tint: Theme.Colors.aiLine) {
                    toggle(.aiHistory)
                }
            }
            moreMenu(compact: compact)
        }
        .padding(2)
        .frame(height: EditorChrome.barHeight)
        .editorBarChrome(radius: Theme.Radius.toolbar)
        .fixedSize()
    }

    private func moreMenu(compact: Bool) -> some View {
        Menu {
            if compact {
                Button { toggle(.thumbnails) } label: {
                    Label { Text("Pages", tableName: "Editor") } icon: { Image(systemName: "square.grid.2x2") }
                }
                .accessibilityIdentifier("thumbnailsButton")
                Button { toggle(.aiHistory) } label: {
                    Label { Text("AI history", tableName: "Editor") } icon: { Image(systemName: "bubble.left.and.text.bubble.right") }
                }
                .accessibilityIdentifier("aiHistoryButton")
                Divider()
            }
            Button { beginRename() } label: {
                Label { Text("Rename", tableName: "Editor") } icon: { Image(systemName: "pencil") }
            }
            .accessibilityIdentifier("renameNotebook")
            Button {
                editor.insertBlankPageAfterCurrent()
            } label: {
                Label { Text("Insert blank page", tableName: "Editor") } icon: { Image(systemName: "doc.badge.plus") }
            }
            .accessibilityIdentifier("insertBlankPage")
            Toggle(isOn: $settings.useClassicInk) {
                Label { Text("Classic pen (PencilKit)", tableName: "Editor") } icon: { Image(systemName: "pencil.and.scribble") }
            }
            .accessibilityIdentifier("classicInkToggle")
            Button {
                endEditing()
                editor.activeSidePanel = nil
                // Presented by UIKit from the top view controller once the menu has finished
                // dismissing (retries while a presentation/dismissal is in progress).
                editor.presentSettings()
            } label: {
                Label { Text("Settings", tableName: "Editor") } icon: { Image(systemName: "gearshape") }
            }
            .accessibilityIdentifier("editorSettings")
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(Theme.Colors.textSecondary)
                .frame(width: Theme.Size.hitTarget, height: Theme.Size.hitTarget)
                .contentShape(Rectangle())
        }
        .accessibilityIdentifier("moreMenu")
        .accessibilityLabel(Text("More", tableName: "Editor"))
    }

    private func beginRename() {
        endEditing()
        renameText = editor.title
        isRenaming = true
    }

    // MARK: Toolbar placement

    /// One toolbar view in every state (docked, dragging, morphing) so the drag gesture is never
    /// interrupted; only its position and layout change.
    private func toolbarCenter(_ size: CGSize) -> CGPoint {
        let half = EditorChrome.barHeight / 2
        let rowBottom = EditorChrome.top + EditorChrome.barHeight
        if let loc = toolbarDragLocation {
            // Grabber (leading end) stays under the finger.
            let horizontal = (toolbarPreviewDock ?? settings.toolbarDock) == .top
            return horizontal
                ? CGPoint(x: loc.x + toolbarLength / 2 - 11, y: loc.y)
                : CGPoint(x: loc.x, y: loc.y + toolbarLength / 2 - 11)
        }
        switch settings.toolbarDock {
        case .top:
            return CGPoint(x: rowLayout(size).toolbarCenterX, y: EditorChrome.top + half)
        case .left:
            return CGPoint(x: EditorChrome.margin + half, y: rowBottom + (size.height - rowBottom) / 2)
        case .right:
            return CGPoint(x: size.width - EditorChrome.margin - half, y: rowBottom + (size.height - rowBottom) / 2)
        }
    }

    private func toolbar(size: CGSize) -> some View {
        EditorToolbar(tools: editor.tools, editor: editor, ai: ai, settings: settings, rootSize: size,
                      dragLocation: $toolbarDragLocation, previewDock: $toolbarPreviewDock,
                      isDragging: $isDraggingToolbar)
            .fixedSize()
            .background(GeometryReader { g in
                Color.clear.preference(key: BubbleWidthKey.self, value: ["toolbar": max(g.size.width, g.size.height)])
            })
            .position(toolbarCenter(size))
            .animation(isDraggingToolbar ? nil : Theme.Motion.smooth, value: settings.toolbarDock)
            .animation(isDraggingToolbar ? nil : Theme.Motion.smooth, value: rowLayout(size).toolbarCenterX)
    }

    private func close() {
        editor.saveAllAndFlush()
        ai.teardown()
        dismiss()
    }
}

/// 44 pt top-bar icon button; pressed state shows an `accentSoft` circle.
struct BarIconButton: View {
    let symbol: String
    let id: String
    let label: Text
    var tint: Color = Theme.Colors.textSecondary
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .frame(width: Theme.Size.hitTarget, height: Theme.Size.hitTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(BarIconStyle(tint: tint))
        .accessibilityIdentifier(id)
        .accessibilityLabel(label)
    }
}

private struct BarIconStyle: ButtonStyle {
    var tint: Color = Theme.Colors.textSecondary
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(tint)
            .background(
                Circle()
                    .fill(configuration.isPressed ? Theme.Colors.accentSoft : Color.clear)
                    .frame(width: Theme.Size.toolHighlight, height: Theme.Size.toolHighlight)
            )
    }
}


/// Dismisses the keyboard from any text field (page jump, search…), so the next tap on a
/// toolbar button acts immediately instead of only closing the keyboard.
@MainActor
func endEditing() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// Geometry of the single top row (points below the safe-area top).
enum EditorChrome {
    static let margin: CGFloat = 12
    static let top: CGFloat = 10
    /// 44 pt targets + 2 pt padding each side (back button, toolbar, actions capsule).
    static let barHeight: CGFloat = 48
    /// Actions capsule widths: search, pages, AI history, more — or search + more when compact.
    static let trailingFull: CGFloat = 4 * 44 + 4
    static let trailingCompact: CGFloat = 2 * 44 + 4
    /// Where side panels start (below the row).
    static var panelTop: CGFloat { top + barHeight + 8 }
}

/// Measured widths of the top bubbles and the toolbar (keys "leading", "trailing", "toolbar").
struct BubbleWidthKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}
