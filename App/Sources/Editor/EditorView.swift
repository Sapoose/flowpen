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

    @State private var showSearch = false
    @State private var showThumbnails = false
    @State private var showSettings = false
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

                VStack(spacing: 0) {
                    topBar
                    Spacer(minLength: 0)
                }

                if showThumbnails {
                    thumbnailsPanel
                }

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
                .padding(.trailing, showThumbnails && settings.toolbarDock == .left ? ThumbnailsPanel.width : 0)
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
        .onDisappear { editor.saveAll(); ai.teardown() }
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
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

    // MARK: Thumbnails side panel (non-modal; overlays the canvas edge)

    private var thumbnailsPanel: some View {
        let trailing = settings.toolbarDock == .left     // keep clear of a left-docked toolbar
        return ThumbnailsPanel(editor: editor) {
            withAnimation(Theme.Motion.smooth) { showThumbnails = false }
        }
        .overlay(alignment: trailing ? .leading : .trailing) {
            Rectangle().fill(Theme.Colors.rule).frame(width: Theme.Line.rule)
        }
        .elevation(.mid)
        .padding(.top, Theme.Size.topBarHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: trailing ? .trailing : .leading)
        .ignoresSafeArea(edges: .bottom)
        .transition(.move(edge: trailing ? .trailing : .leading).combined(with: .opacity))
    }

    // MARK: Toolbar placement

    @ViewBuilder
    private func toolbar(size: CGSize) -> some View {
        let dock = settings.toolbarDock
        EditorToolbar(tools: editor.tools, editor: editor, ai: ai, settings: settings,
                      rootSize: size, dragOffset: $toolbarDrag, isDragging: $isDraggingToolbar)
            .frame(maxWidth: .infinity, maxHeight: .infinity,
                   alignment: dock == .top ? .top : (dock == .left ? .leading : .trailing))
            .padding(.top, dock == .top ? Theme.Size.topBarHeight + 12 : 0)
            .padding(.leading, dock == .left ? 12 : (dock == .top && showThumbnails ? ThumbnailsPanel.width : 0))
            .padding(.trailing, dock == .right ? 12 : 0)
            .animation(Theme.Motion.smooth, value: dock)
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 4) {
            Button(action: close) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .frame(width: Theme.Size.hitTarget, height: Theme.Size.hitTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("backButton")
            .accessibilityLabel(Text("Back", tableName: "Editor"))

            titleView

            Spacer(minLength: 12)

            BarIconButton(symbol: "magnifyingglass", id: "searchButton",
                          label: Text("Search", tableName: "Editor")) {
                showSearch = true
            }
            .popover(isPresented: $showSearch, arrowEdge: .top) {
                SearchPanel(editor: editor)
                    .presentationCompactAdaptation(.popover)
            }

            BarIconButton(symbol: "square.grid.2x2", id: "thumbnailsButton",
                          label: Text("Pages", tableName: "Editor")) {
                editor.saveAllInk()
                withAnimation(Theme.Motion.smooth) { showThumbnails.toggle() }
            }

            BarIconButton(symbol: "bubble.left.and.text.bubble.right", id: "aiHistoryButton",
                          label: Text("AI history", tableName: "Editor"), tint: Theme.Colors.aiLine) {
                ai.historyPresented = true
            }

            Menu {
                Button {
                    editor.insertBlankPageAfterCurrent()
                } label: {
                    Label { Text("Insert blank page", tableName: "Editor") } icon: { Image(systemName: "doc.badge.plus") }
                }
                .accessibilityIdentifier("insertBlankPage")
                Button {
                    showSettings = true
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
        .padding(.horizontal, 12)
        .frame(height: Theme.Size.topBarHeight)
        .background {
            if editor.isScrolled {
                Theme.Colors.surface
                    .ignoresSafeArea(edges: .top)
                    .ruleBelow()
                    .transition(.opacity)
            }
        }
        .animation(Theme.Motion.fade, value: editor.isScrolled)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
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
