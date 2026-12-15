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

    @State private var leadingBubbleWidth: CGFloat = 240
    @State private var trailingBubbleWidth: CGFloat = 190
    @State private var toolbarWidth: CGFloat = 460
    @State private var toolbarDrag: CGSize = .zero
    @State private var isDraggingToolbar = false
    @State private var isRenaming = false
    @State private var renameText = ""
    @FocusState private var renameFocused: Bool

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

                topBubbles(size: geo.size)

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
            if let w = widths["leading"], abs(w - leadingBubbleWidth) > 0.5 { leadingBubbleWidth = w }
            if let w = widths["trailing"], abs(w - trailingBubbleWidth) > 0.5 { trailingBubbleWidth = w }
            if let w = widths["toolbar"], abs(w - toolbarWidth) > 0.5, !isDraggingToolbar { toolbarWidth = w }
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

    // MARK: Toolbar placement

    /// Docked-top toolbar fits in the row between the two top bubbles (landscape), otherwise it
    /// sits just below them (portrait).
    private func toolbarInline(_ size: CGSize) -> Bool {
        let gap: CGFloat = 12
        let free = size.width - EditorChrome.margin * 2 - leadingBubbleWidth - trailingBubbleWidth
            - leadingPanelWidth - trailingPanelWidth - gap * 2
        return toolbarWidth <= free
    }

    /// Height of the floating chrome at the top (from the safe-area top), used for the PDF's top
    /// content inset and the dock target.
    private func topChromeHeight(_ size: CGSize) -> CGFloat {
        let base = EditorChrome.top + EditorChrome.bubbleHeight
        guard settings.toolbarDock == .top, !toolbarInline(size) else { return base }
        return base + EditorChrome.rowGap + EditorChrome.bubbleHeight
    }

    @ViewBuilder
    private func toolbar(size: CGSize) -> some View {
        let dock = settings.toolbarDock
        let inline = toolbarInline(size)
        // Inline: centred in the free space between the bubbles.
        let leftEdge = EditorChrome.margin + leadingBubbleWidth
        let rightEdge = size.width - EditorChrome.margin - trailingBubbleWidth
        let inlineOffset = (leftEdge + rightEdge) / 2 - size.width / 2
        EditorToolbar(tools: editor.tools, editor: editor, ai: ai, settings: settings,
                      rootSize: size, dragOffset: $toolbarDrag, isDragging: $isDraggingToolbar)
            .background(GeometryReader { g in
                Color.clear.preference(key: BubbleWidthKey.self,
                                       value: ["toolbar": dock == .top ? g.size.width : max(g.size.width, g.size.height)])
            })
            .offset(x: dock == .top && inline ? inlineOffset : 0)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: dock == .top ? .top : (dock == .left ? .leading : .trailing))
            .padding(.top, dock == .top
                     ? (inline ? EditorChrome.top : EditorChrome.top + EditorChrome.bubbleHeight + EditorChrome.rowGap)
                     : EditorChrome.top + EditorChrome.bubbleHeight)
            .padding(.leading, dock == .left ? EditorChrome.margin : (dock == .top && !inline ? leadingPanelWidth : 0))
            .padding(.trailing, dock == .right ? EditorChrome.margin : (dock == .top && !inline ? trailingPanelWidth : 0))
            .animation(Theme.Motion.smooth, value: dock)
            .animation(Theme.Motion.smooth, value: inline)
            .onAppear { editor.topChromeInset = topChromeHeight(size); editor.applyTopInset() }
            .onChange(of: topChromeHeight(size)) { editor.topChromeInset = topChromeHeight(size); editor.applyTopInset() }
    }

    // MARK: Top bubbles (floating chrome; pages scroll underneath)

    private func topBubbles(size: CGSize) -> some View {
        HStack(alignment: .top, spacing: 0) {
            leadingBubble(maxTitle: min(260, size.width * 0.28))
            Spacer(minLength: 12)
            trailingBubble
        }
        .padding(.horizontal, EditorChrome.margin)
        .padding(.top, EditorChrome.top)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private func leadingBubble(maxTitle: CGFloat) -> some View {
        HStack(spacing: 2) {
            Button(action: close) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .frame(width: Theme.Size.hitTarget, height: Theme.Size.hitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("backButton")
            .accessibilityLabel(Text("Back", tableName: "Editor"))

            titleView
                .frame(maxWidth: maxTitle, alignment: .leading)
                .padding(.trailing, 12)
        }
        .padding(4)
        .frame(height: EditorChrome.bubbleHeight)
        .editorChrome(radius: Theme.Radius.toolbar)
        .fixedSize(horizontal: true, vertical: false)
        .background(GeometryReader { g in
            Color.clear.preference(key: BubbleWidthKey.self, value: ["leading": g.size.width])
        })
    }

    private var trailingBubble: some View {
        HStack(spacing: 2) {
            BarIconButton(symbol: "magnifyingglass", id: "searchButton",
                          label: Text("Search", tableName: "Editor")) {
                toggle(.search)
            }

            BarIconButton(symbol: "square.grid.2x2", id: "thumbnailsButton",
                          label: Text("Pages", tableName: "Editor")) {
                toggle(.thumbnails)
            }

            BarIconButton(symbol: "bubble.left.and.text.bubble.right", id: "aiHistoryButton",
                          label: Text("AI history", tableName: "Editor"), tint: Theme.Colors.aiLine) {
                toggle(.aiHistory)
            }

            Menu {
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
        .padding(4)
        .frame(height: EditorChrome.bubbleHeight)
        .editorChrome(radius: Theme.Radius.toolbar)
        .fixedSize()
        .background(GeometryReader { g in
            Color.clear.preference(key: BubbleWidthKey.self, value: ["trailing": g.size.width])
        })
    }

    @ViewBuilder
    private var titleView: some View {
        if isRenaming {
            TextField(String(localized: "Notebook name", table: "Editor"), text: $renameText)
                .font(Theme.Font.headline)
                .textFieldStyle(.plain)
                .focused($renameFocused)
                .submitLabel(.done)
                .onSubmit(commitRename)
                .frame(maxWidth: 320)
                .onChange(of: renameFocused) {
                    if !renameFocused { commitRename() }
                }
                .accessibilityIdentifier("editorTitleField")
        } else {
            Text(editor.title)
                .font(Theme.Font.headline)
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1)
                .contentShape(Rectangle())
                .onTapGesture {
                    renameText = editor.title
                    isRenaming = true
                    DispatchQueue.main.async { renameFocused = true }
                }
                .accessibilityIdentifier("editorTitle")
                .accessibilityAddTraits(.isButton)
        }
    }

    private func commitRename() {
        guard isRenaming else { return }
        isRenaming = false
        editor.rename(renameText)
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

/// Geometry of the floating top chrome (points below the safe-area top).
enum EditorChrome {
    static let margin: CGFloat = 12
    static let top: CGFloat = 10
    /// 44 pt targets + 4 pt padding each side, same as the tool toolbar.
    static let bubbleHeight: CGFloat = 52
    static let rowGap: CGFloat = 10
    /// Where side panels start (below the bubbles).
    static var panelTop: CGFloat { top + bubbleHeight + 8 }
}

/// Measured widths of the top bubbles and the toolbar (keys "leading", "trailing", "toolbar").
struct BubbleWidthKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}
