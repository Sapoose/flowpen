import SwiftUI
import UIKit

/// Full-screen notebook editor (presented by the Library). Dismiss with `@Environment(\.dismiss)`.
struct EditorView: View {
    /// Named coordinate space of the editor root (same space as `AIOverlay` and `rectOnScreen`).
    static let rootSpace = "editorRoot"

    @StateObject private var editor: EditorController
    @StateObject private var ai = AIController()
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var prefs = EditorPrefs.shared
    @Environment(\.dismiss) private var dismiss

    /// Measured long side of the tool toolbar (same in horizontal and vertical layouts).
    @State private var toolbarLength: CGFloat = 440
    /// Measured short side of the toolbar (its height when horizontal).
    @State private var toolbarThickness: CGFloat = 48
    @State private var toolbarDragLocation: CGPoint?
    @State private var toolbarPreviewDock: AppSettings.ToolbarDock?
    @State private var isDraggingToolbar = false
    @State private var isRenaming = false
    @State private var renameText = ""

    init(notebook: Notebook) {
        _editor = StateObject(wrappedValue: EditorController(notebook: notebook))
    }

    private var isBar: Bool { settings.editorChromeStyle == .bar }

    /// Height of the top row below the safe area. The solid bar is sized from its tallest control
    /// (the embedded toolbar incl. preset inkwells) plus 8 pt above and below, so no control ever
    /// hangs below the bar's background and rule.
    private var rowH: CGFloat {
        isBar ? max(EditorChrome.solidBarHeight, ceil(toolbarThickness) + 16) : EditorChrome.rowHeight(false)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                content(size: geo.size, safeTop: geo.safeAreaInsets.top)

                if isBar { solidBar(size: geo.size) } else { floatingRow(size: geo.size) }

                if isDraggingToolbar {
                    DockTargets(size: geo.size, topY: EditorChrome.rowTop(isBar) + rowH / 2)
                }

                toolbar(size: geo.size)

                if let request = editor.spaceMenu {
                    SpaceMenuView(request: request, rootSize: geo.size,
                                  onSize: { editor.insertSpace($0, at: request) },
                                  onRemoveSpace: { editor.requestRemoveSpace(request) },
                                  onBlankAfter: { editor.insertBlankPage(after: request.pageID) },
                                  onDismiss: { editor.spaceMenu = nil })
                }

                if let space = editor.activeSpace {
                    FloatingSpaceControls(editor: editor, floating: editor.floating, space: space)
                }

                if let sel = editor.lassoSelection {
                    FloatingLassoStrip(editor: editor, floating: editor.floating, selection: sel, rootSize: geo.size)
                }

                if let gap = editor.gapPlus {
                    GapPlusView(request: gap, rootSize: geo.size,
                                onPick: { editor.insertPage(after: gap.afterIndex, template: $0) },
                                onDismiss: { editor.gapPlus = nil })
                }

                // Pocket (stickers drawer + floating stickers): above the canvas, below the AI layer.
                PocketLayer(isDrawerOpen: $editor.pocketOpen,
                            topInset: isBar ? rowH : EditorChrome.panelTop(false))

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
            .animation(Theme.Motion.snappy, value: editor.gapPlus)
            .animation(Theme.Motion.smooth, value: editor.activeSidePanel)
            .animation(Theme.Motion.snappy, value: editor.lassoSelection?.pageID)
            .animation(Theme.Motion.fade, value: editor.activeSpace?.spaceID)
            .onAppear {
                editor.rootOriginInWindow = geo.frame(in: .global).origin
                editor.bind(ai: ai)
            }
            .onChange(of: geo.frame(in: .global)) {
                editor.rootOriginInWindow = geo.frame(in: .global).origin
            }
        }
        .background(EditorStyle.canvas.ignoresSafeArea())
        // Writing near the top / bottom edge must not trigger Control Center, the Home gesture
        // or Siri by accident: the system gesture then needs a second swipe.
        .defersSystemGestures(on: .vertical)
        .onChange(of: settings.toolbarDockRaw) { editor.applyTopInset() }
        .onChange(of: settings.editorChromeStyleRaw) { updateTopInset() }
        .onChange(of: prefs.pageToneRaw) { editor.applyPageTone() }
        .onPreferenceChange(BubbleWidthKey.self) { widths in
            if let w = widths["toolbar"], abs(w - toolbarLength) > 0.5, !isDraggingToolbar { toolbarLength = w }
            if let t = widths["toolbarThickness"], abs(t - toolbarThickness) > 0.5, !isDraggingToolbar { toolbarThickness = t }
        }
        .onAppear { updateTopInset() }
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

    /// Bar style: the page area starts below the solid bar (content never scrolls under it).
    /// Floating style: pages run full height and scroll behind the slim row.
    private func updateTopInset() {
        editor.topChromeInset = isBar ? 0 : EditorChrome.rowTop(false) + EditorChrome.rowHeight(false)
        editor.applyTopInset()
    }

    // MARK: Content: strip · panels (push) · canvas

    private func content(size: CGSize, safeTop: CGFloat) -> some View {
        // Floating style: the content ignores the safe area, so offsets below the row include it.
        let panelTop = isBar ? 0 : safeTop + EditorChrome.panelTop(false)
        let landscape = size.width > size.height
        let strip = landscape && prefs.showsThumbnailStrip && editor.activeSidePanel != .thumbnails
        return VStack(spacing: 0) {
            if isBar { Color.clear.frame(height: rowH) }
            HStack(spacing: 0) {
                if strip {
                    ThumbnailStrip(editor: editor)
                        .padding(.top, panelTop)
                        .ignoresSafeArea(.keyboard)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                if let p = editor.activeSidePanel, !panelOnTrailing(p) { panelColumn(p, trailing: false, top: panelTop) }
                canvasArea(top: panelTop)
                if let p = editor.activeSidePanel, panelOnTrailing(p) { panelColumn(p, trailing: true, top: panelTop) }
            }
        }
        .ignoresSafeArea(.container, edges: isBar ? [.bottom, .leading, .trailing] : .all)
    }

    private func canvasArea(top: CGFloat) -> some View {
        ZStack {
            // The page itself never resizes for the keyboard (no PDF re-layout while typing) …
            EditorCanvasRepresentable(controller: editor)
                .ignoresSafeArea(.keyboard)
            PageScrubber(editor: editor, visible: editor.isScrolling)
                .padding(.top, top + 8)
                .padding(.bottom, 64)
                .ignoresSafeArea(.keyboard)
            // … but the pill / stepper / toast stay above the keyboard (the page-jump field and
            // its Go button must remain tappable).
            VStack(spacing: 10) {
                Spacer()
                if let t = editor.toast {
                    UndoToastView(toast: t) { editor.undoFromToast() }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if !editor.searchResults.isEmpty {
                    SearchStepper(editor: editor)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .padding(.bottom, 24)
            .animation(Theme.Motion.snappy, value: editor.toast)
            .animation(Theme.Motion.snappy, value: editor.searchResults.isEmpty)
            PagePill(current: editor.currentIndex + 1,
                     total: editor.pageCount,
                     isActive: editor.isScrolling,
                     zoomPercent: editor.zoomPercent,
                     isAtFit: editor.isAtFit,
                     onFit: { editor.fitToWidth() }) { n in
                guard n >= 1, n <= editor.pageCount else { return false }
                editor.goToPage(n - 1)
                return true
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, 28)
            .padding(.bottom, 24)
            .opacity(ai.chipsVisible ? 0 : 1)
            .allowsHitTesting(!ai.chipsVisible)
            .animation(Theme.Motion.fade, value: ai.chipsVisible)
        }
        .clipped()
    }

    // MARK: Side panels (push the page; one at a time)

    /// Thumbnails on the leading edge, search on the trailing edge (AI history is drawn by
    /// AIOverlay on the trailing edge); each moves to the other edge to avoid a side-docked toolbar.
    private func panelOnTrailing(_ p: EditorSidePanel) -> Bool {
        switch p {
        case .thumbnails: return settings.toolbarDock == .left
        case .search: return settings.toolbarDock != .right
        case .aiHistory: return true
        }
    }

    @ViewBuilder
    private func panelColumn(_ p: EditorSidePanel, trailing: Bool, top: CGFloat) -> some View {
        Group {
            switch p {
            case .thumbnails:
                ThumbnailsPanel(editor: editor, onClose: { closePanel() }, onAddPage: {
                    editor.insertPage(after: max(editor.pageCount - 1, 0), template: prefs.lastTemplate)
                })
            case .search:
                SearchPanel(editor: editor) { closePanel() }
            case .aiHistory:
                EmptyView()
            }
        }
        .padding(.top, top)
        .background(Theme.Colors.surface)
        .overlay(alignment: trailing ? .leading : .trailing) {
            if p != .aiHistory { Rectangle().fill(Theme.Colors.rule).frame(width: Theme.Line.rule) }
        }
        .transition(.move(edge: trailing ? .trailing : .leading).combined(with: .opacity))
    }

    private func closePanel() {
        withAnimation(Theme.Motion.smooth) { editor.activeSidePanel = nil }
    }

    private func toggle(_ panel: EditorSidePanel) {
        endEditing()
        withAnimation(Theme.Motion.smooth) { editor.toggleSidePanel(panel) }
        UISelectionFeedbackGenerator().selectionChanged()
    }

    // MARK: Top row layout (shared by both styles; never wraps to a second row)

    private struct RowLayout {
        var compact: Bool          // thumbnails + AI history moved into the More menu
        var titleWidth: CGFloat    // 0 = title hidden
        var toolbarCenterX: CGFloat
    }

    private func rowLayout(_ size: CGSize) -> RowLayout {
        let m = EditorChrome.margin, gap: CGFloat = 8
        let back: CGFloat = isBar ? 44 : EditorChrome.rowHeight(false)
        let full: CGFloat = isBar ? 5 * 44 : EditorChrome.trailingFull
        let compactW: CGFloat = isBar ? 3 * 44 : EditorChrome.trailingCompact
        let toolbarInRow = (toolbarPreviewDock ?? settings.toolbarDock) == .top
        let tb = toolbarInRow ? toolbarLength : 0
        func extra(_ trailing: CGFloat) -> CGFloat { size.width - 2 * m - back - trailing - gap * 2 - tb }
        var compact = false
        var trailing = full
        var e = extra(trailing)
        if e < (isBar ? 60 : 0) {
            compact = true
            trailing = compactW
            e = extra(trailing)
        }
        let titleCap: CGFloat = isBar ? 120 : 170
        let titleW: CGFloat = e >= 60 ? min(titleCap, e - gap) : 0
        let left = m + back + gap + (titleW > 0 ? titleW + gap : 0)
        let right = size.width - m - trailing - gap
        return RowLayout(compact: compact, titleWidth: titleW, toolbarCenterX: (left + right) / 2)
    }

    // MARK: Solid bar (default style)

    private func solidBar(size: CGSize) -> some View {
        let layout = rowLayout(size)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button(action: close) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("backButton")
                .accessibilityLabel(Text("Back", tableName: "Editor"))
                if layout.titleWidth > 0 {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(editor.title)
                            .font(Theme.Font.headline)
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .accessibilityIdentifier("editorTitle")
                        Text(verbatim: "\(editor.currentIndex + 1) / \(editor.pageCount)")
                            .font(Theme.Font.eyebrow)
                            .foregroundStyle(Theme.Colors.textTertiary)
                    }
                    .frame(maxWidth: layout.titleWidth, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture { beginRename() }
                    .accessibilityAddTraits(.isButton)
                }
                Spacer(minLength: 0)
                actionButtons(compact: layout.compact, landscape: size.width > size.height)
            }
            .padding(.horizontal, EditorChrome.margin)
            .frame(height: rowH)
            Spacer(minLength: 0)
        }
        .background(alignment: .top) {
            // The row-height block keeps its bottom (and rule) under the lowest control; only its
            // own background colour extends up under the status bar. (Before, a fixed-height
            // colour that itself ignored the safe area was moved up, so it ended ~safe-area
            // too high and the PDF showed behind the tools.)
            Color.clear
                .frame(height: rowH)
                .background(Theme.Colors.bg.ignoresSafeArea(edges: .top))
                .ruleBelow()
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    // MARK: Floating row (alternative style)

    private func floatingRow(size: CGSize) -> some View {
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
            actionButtons(compact: layout.compact, landscape: size.width > size.height)
                .padding(2)
                .frame(height: EditorChrome.rowHeight(false))
                .editorBarChrome(radius: Theme.Radius.toolbar)
        }
        .frame(height: EditorChrome.rowHeight(false))
        .padding(.horizontal, EditorChrome.margin)
        .padding(.top, EditorChrome.rowTop(false))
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
        .frame(width: EditorChrome.rowHeight(false), height: EditorChrome.rowHeight(false))
        .editorBarChrome(radius: EditorChrome.rowHeight(false) / 2)
        .accessibilityIdentifier("backButton")
        .accessibilityLabel(Text("Back", tableName: "Editor"))
    }

    private func actionButtons(compact: Bool, landscape: Bool) -> some View {
        HStack(spacing: 0) {
            if !compact {
                BarIconButton(symbol: "square.grid.2x2", id: "thumbnailsButton",
                              label: Text("Pages", tableName: "Editor")) {
                    toggle(.thumbnails)
                }
            }
            BarIconButton(symbol: "magnifyingglass", id: "searchButton",
                          label: Text("Search", tableName: "Editor")) {
                toggle(.search)
            }
            if !compact {
                BarIconButton(symbol: "bubble.left.and.text.bubble.right", id: "aiHistoryButton",
                              label: Text("AI history", tableName: "Editor"), tint: Theme.Colors.aiLine) {
                    toggle(.aiHistory)
                }
            }
            BarIconButton(symbol: "rectangle.on.rectangle.angled", id: "pocketButton",
                          label: Text("Pocket", tableName: "Pocket"),
                          tint: editor.pocketOpen ? Theme.Colors.accent : Theme.Colors.textSecondary) {
                endEditing()
                withAnimation(Theme.Motion.smooth) { editor.pocketOpen.toggle() }
            }
            moreMenu(compact: compact, landscape: landscape)
        }
        .fixedSize()
    }

    private func moreMenu(compact: Bool, landscape: Bool) -> some View {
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
            Button { editor.toggleBookmark() } label: {
                Label { editor.isCurrentPageBookmarked ? Text("Remove bookmark", tableName: "Editor") : Text("Bookmark page", tableName: "Editor") }
                    icon: { Image(systemName: editor.isCurrentPageBookmarked ? "bookmark.slash" : "bookmark") }
            }
            .accessibilityIdentifier("bookmarkPage")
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

            Section {
                Picker(selection: $prefs.pageToneRaw) {
                    Text("Original", tableName: "Editor").tag(EditorPrefs.PageTone.original.rawValue)
                    Text("Dim paper", tableName: "Editor").tag(EditorPrefs.PageTone.warm.rawValue)
                    if !editor.hasPDFPages {
                        Text("Dark pages", tableName: "Editor").tag(EditorPrefs.PageTone.dark.rawValue)
                    }
                } label: {
                    Label { Text("Page tone", tableName: "Editor") } icon: { Image(systemName: "circle.lefthalf.filled") }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("pageTonePicker")
                Picker(selection: $settings.editorChromeStyleRaw) {
                    Text("Bar", tableName: "Editor").tag(AppSettings.EditorChromeStyle.bar.rawValue)
                    Text("Floating", tableName: "Editor").tag(AppSettings.EditorChromeStyle.floating.rawValue)
                } label: {
                    Label { Text("Top bar style", tableName: "Editor") } icon: { Image(systemName: "rectangle.topthird.inset.filled") }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("chromeStylePicker")
                // The strip only exists in landscape, so its switch is only offered there
                // (a checked item in portrait looked like a broken setting).
                if landscape {
                    Toggle(isOn: $prefs.showsThumbnailStrip) {
                        Label { Text("Thumbnail strip", tableName: "Editor") } icon: { Image(systemName: "sidebar.left") }
                    }
                    .accessibilityIdentifier("thumbStripToggle")
                }
            }

            Toggle(isOn: $settings.useClassicInk) {
                Label { Text("Classic pen (PencilKit)", tableName: "Editor") } icon: { Image(systemName: "pencil.and.scribble") }
            }
            .accessibilityIdentifier("classicInkToggle")
            Button {
                endEditing()
                editor.activeSidePanel = nil
                editor.saveAllAndFlush()          // backup / export may run from Settings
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
        // Menu items use the primary text colour (the app tint is a muted stone in dark mode,
        // which made the item icons look faint).
        .tint(Theme.Colors.textPrimary)
        // The menu covers the toast's area: hide the toast as the menu opens.
        .simultaneousGesture(TapGesture().onEnded { editor.dismissToast() })
        .accessibilityIdentifier("moreMenu")
        .accessibilityLabel(Text("More", tableName: "Editor"))
    }

    private func beginRename() {
        endEditing()
        renameText = editor.title
        isRenaming = true
    }

    // MARK: Toolbar placement

    /// One toolbar view in every state (docked, embedded in the bar, dragging, morphing) so the
    /// drag gesture is never interrupted; only its position and layout change.
    private func toolbarCenter(_ size: CGSize) -> CGPoint {
        let half = rowH / 2
        let rowBottom = EditorChrome.rowTop(isBar) + rowH
        if let loc = toolbarDragLocation {
            // Grabber (leading end) stays under the finger.
            let horizontal = (toolbarPreviewDock ?? settings.toolbarDock) == .top
            return horizontal
                ? CGPoint(x: loc.x + toolbarLength / 2 - 11, y: loc.y)
                : CGPoint(x: loc.x, y: loc.y + toolbarLength / 2 - 11)
        }
        let sideY = rowBottom + (size.height - rowBottom) / 2
        switch settings.toolbarDock {
        case .top:
            return CGPoint(x: rowLayout(size).toolbarCenterX, y: EditorChrome.rowTop(isBar) + half)
        case .left:
            return CGPoint(x: EditorChrome.margin + 24, y: sideY)
        case .right:
            return CGPoint(x: size.width - EditorChrome.margin - 24, y: sideY)
        }
    }

    private func toolbar(size: CGSize) -> some View {
        EditorToolbar(tools: editor.tools, editor: editor, ai: ai, settings: settings, rootSize: size,
                      dragLocation: $toolbarDragLocation, previewDock: $toolbarPreviewDock,
                      isDragging: $isDraggingToolbar, embedded: isBar)
            .fixedSize()
            .background(GeometryReader { g in
                Color.clear.preference(key: BubbleWidthKey.self, value: ["toolbar": max(g.size.width, g.size.height),
                                                                          "toolbarThickness": min(g.size.width, g.size.height)])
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

/// Geometry of the top chrome (points below the safe-area top).
enum EditorChrome {
    static let margin: CGFloat = 12
    static let top: CGFloat = 10
    /// Floating row: 44 pt targets + 2 pt padding (back button, toolbar, actions capsule).
    static let barHeight: CGFloat = 48
    /// Solid bar height (bar style).
    static let solidBarHeight: CGFloat = 56
    /// Floating actions capsule widths: 4 icons, or search + more when compact.
    static let trailingFull: CGFloat = 5 * 44 + 4
    static let trailingCompact: CGFloat = 3 * 44 + 4

    static func rowTop(_ bar: Bool) -> CGFloat { bar ? 0 : top }
    static func rowHeight(_ bar: Bool) -> CGFloat { bar ? solidBarHeight : barHeight }
    /// Where side panels start in floating style (below the row). In bar style they start at
    /// the bar's bottom edge.
    static func panelTop(_ bar: Bool) -> CGFloat { bar ? 0 : top + barHeight + 8 }
    static var panelTop: CGFloat { panelTop(false) }
}

/// Measured widths of the top bubbles and the toolbar (keys "leading", "trailing", "toolbar").
struct BubbleWidthKey: PreferenceKey {
    static var defaultValue: [String: CGFloat] = [:]
    static func reduce(value: inout [String: CGFloat], nextValue: () -> [String: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

/// Lasso strip observing only the floating geometry model (scrolling doesn't re-render the editor).
private struct FloatingLassoStrip: View {
    @ObservedObject var editor: EditorController
    @ObservedObject var floating: FloatingControlsModel
    let selection: LassoSelection
    let rootSize: CGSize

    var body: some View {
        if let rect = floating.lassoRect, !floating.isMoving {
            LassoActionStrip(editor: editor, selection: selection, rect: rect, rootSize: rootSize)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
        }
    }
}

/// Space controls observing only the floating geometry model.
private struct FloatingSpaceControls: View {
    @ObservedObject var editor: EditorController
    @ObservedObject var floating: FloatingControlsModel
    let space: ActiveSpace

    var body: some View {
        if let rect = floating.spaceRect, !floating.isMoving {
            SpaceControls(editor: editor, space: space, rootRect: rect, scale: floating.spaceScale)
                .transition(.opacity)
        }
    }
}
