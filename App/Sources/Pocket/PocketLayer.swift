import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Full-size overlay the editor places above the canvas (below the AI overlay). Hosts the Pocket
/// drawer and the floating stickers. Only the drawer and the sticker cards take touches; everything
/// else passes through to the page.
///
///     PocketLayer(isDrawerOpen: $pocketOpen)
///
/// Closing the drawer hides unpinned stickers; opening it again restores them where they were.
struct PocketLayer: View {
    @Binding var isDrawerOpen: Bool
    /// Distance from the layer's top to where the drawer starts (below the editor's top bar).
    var topInset: CGFloat

    @ObservedObject private var store = PocketStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let drawerWidth: CGFloat = 300

    init(isDrawerOpen: Binding<Bool>, topInset: CGFloat = 66) {
        _isDrawerOpen = isDrawerOpen
        self.topInset = topInset
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(width: geo.size.width, height: geo.size.height)
                    .allowsHitTesting(false)

                ForEach(visibleStickers) { item in
                    PocketSticker(item: item, bounds: geo.size,
                                  fallbackFrame: cascadeFrame(for: item, in: geo.size),
                                  store: store)
                        .transition(stickerTransition)
                        .zIndex(Double(store.openIDs.firstIndex(of: item.id) ?? 0))
                }

                if isDrawerOpen {
                    PocketDrawer(store: store, maxHeight: max(240, geo.size.height - topInset - 16),
                                 onOpen: { open($0, in: geo.size) },
                                 onClose: { isDrawerOpen = false })
                        .frame(width: Self.drawerWidth)
                        .padding(.top, topInset)
                        .padding(.trailing, 12)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .topTrailing)
                        .transition(reduceMotion ? .opacity
                                    : .move(edge: .trailing).combined(with: .opacity))
                        .zIndex(10_000)
                }
            }
            .coordinateSpace(name: PocketSticker.space)
            .animation(reduceMotion ? Theme.Motion.fade : Theme.Motion.smooth, value: isDrawerOpen)
            .animation(reduceMotion ? Theme.Motion.fade : Theme.Motion.snappy, value: store.openIDs)
        }
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: store.openIDs.count)
        .onAppear {
            // Temporary UI-test path until the editor's Pocket button exists.
            if TestMode.isUITest, ProcessInfo.processInfo.arguments.contains("-pocket-open") {
                isDrawerOpen = true
            }
        }
    }

    private var stickerTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.94).combined(with: .opacity)
    }

    /// Open stickers, back to front; unpinned ones only while the drawer is open.
    private var visibleStickers: [PocketItem] {
        store.openIDs.compactMap { id in store.items.first { $0.id == id } }
            .filter { isDrawerOpen || $0.pinned }
    }

    /// First placement: left of the drawer, in the first free spot so a new sticker never lands on
    /// top of one that is already out (it would hide that sticker's pin / close buttons). Falls back
    /// to a small cascade when the screen is full.
    private func defaultFrame(for item: PocketItem, in size: CGSize) -> CGRect {
        let w = min(340, max(PocketSticker.minWidth, size.width * 0.36))
        let aspect = CGFloat(max(item.aspect, 0.05))
        let maxImageH = max(80, size.height - topInset - 24 - PocketSticker.headerHeight)
        let width = min(w, maxImageH * aspect)
        let imageH = width / aspect
        let cardH = imageH + PocketSticker.headerHeight
        let m = PocketSticker.margin
        let reserved = isDrawerOpen ? Self.drawerWidth + 12 + 20 : 20
        let maxX = max(m, size.width - reserved - width)
        let minY = topInset + 12

        let others: [CGRect] = visibleStickers.compactMap { other in
            guard other.id != item.id, let f = other.lastFrame?.cgRect else { return nil }
            return CGRect(x: f.minX, y: f.minY, width: f.width, height: f.height + PocketSticker.headerHeight)
                .insetBy(dx: -8, dy: -8)
        }
        let step: CGFloat = 24
        var y = minY
        while y + cardH <= size.height - m {
            var x = maxX
            while x >= m {
                let r = CGRect(x: x, y: y, width: width, height: cardH)
                if !others.contains(where: { $0.intersects(r) }) {
                    return CGRect(x: x, y: y, width: width, height: imageH)
                }
                x -= step
            }
            y += step
        }
        return cascadeFrame(for: item, in: size)
    }

    /// Cheap placement used while rendering (items opened before their frame was saved) and as the
    /// fallback when no free spot exists.
    private func cascadeFrame(for item: PocketItem, in size: CGSize) -> CGRect {
        let aspect = CGFloat(max(item.aspect, 0.05))
        let w = min(340, max(PocketSticker.minWidth, size.width * 0.36))
        let k = CGFloat(store.openIDs.firstIndex(of: item.id) ?? 0).truncatingRemainder(dividingBy: 5)
        let reserved = isDrawerOpen ? Self.drawerWidth + 12 + 20 : 20
        let x = max(PocketSticker.margin, size.width - reserved - w - 24 * k)
        return CGRect(x: x, y: topInset + 12 + 28 * k, width: w, height: w / aspect)
    }

    /// Tap in the drawer: float it (remembering its last frame), or put it away if it is already out.
    private func open(_ item: PocketItem, in size: CGSize) {
        if store.isOpen(item.id) {
            store.close(item.id)
            return
        }
        store.open(item.id)
        if item.lastFrame == nil {
            store.setFrame(item.id, defaultFrame(for: item, in: size))
        }
    }
}

// MARK: - Drawer

struct PocketDrawer: View {
    @ObservedObject var store: PocketStore
    let maxHeight: CGFloat
    let onOpen: (PocketItem) -> Void
    let onClose: () -> Void

    @State private var renaming: PocketItem?
    @State private var renameText = ""
    @State private var showPhotos = false
    @State private var photoSelection: [PhotosPickerItem] = []
    @State private var showFiles = false
    @State private var pdfChoice: PocketPDFChoice?
    @State private var failed = false
    @State private var swipe: CGFloat = 0
    @State private var deleteTick = 0

    private let columns = [GridItem(.flexible(), spacing: Theme.Space.m),
                           GridItem(.flexible(), spacing: Theme.Space.m)]
    private static let cellImageHeight: CGFloat = 96
    private static let headerHeight: CGFloat = 56

    var body: some View {
        VStack(spacing: 0) {
            header
            if store.items.isEmpty && store.importsInFlight == 0 {
                emptyState
            } else {
                grid
                footer
            }
            if let deleted = store.recentlyDeleted {
                undoBar(deleted)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(height: min(maxHeight, preferredHeight))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
        .floatingChrome(radius: Theme.Radius.panel)
        .offset(x: max(0, swipe))
        .animation(Theme.Motion.snappy, value: store.recentlyDeleted?.id)
        .animation(Theme.Motion.smooth, value: store.items.count)
        .sensoryFeedback(.impact(weight: .heavy), trigger: deleteTick)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pocketDrawer")
        .onDisappear { store.commitDeletion() }
        .alert(Text("Rename", tableName: "Pocket"),
               isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(String(localized: "Title", table: "Pocket"), text: $renameText)
                .accessibilityIdentifier("pocketRenameField")
            Button {
                if let r = renaming { store.rename(r.id, to: renameText) }
                renaming = nil
            } label: { Text("Save", tableName: "Pocket") }
            Button(role: .cancel) { renaming = nil } label: { Text("Cancel", tableName: "Pocket") }
        }
        .alert(Text("Couldn't add this file", tableName: "Pocket"), isPresented: $failed) {
            Button(role: .cancel) {} label: { Text("OK", tableName: "Pocket") }
        } message: {
            Text("Choose an image or a PDF that isn't password protected.", tableName: "Pocket")
        }
        .photosPicker(isPresented: $showPhotos, selection: $photoSelection,
                      maxSelectionCount: 10, matching: .images, preferredItemEncoding: .compatible)
        .onChange(of: photoSelection) { _, picked in
            guard !picked.isEmpty else { return }
            photoSelection = []
            importPhotos(picked)
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image, .pdf],
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { for url in urls { await importFile(url) } }
        }
        .sheet(item: $pdfChoice, onDismiss: nil) { choice in
            PocketPDFPagePicker(choice: choice, onPick: { index in
                pdfChoice = nil
                Task {
                    let ok = await store.add(pdfAt: choice.url, pageIndex: index,
                                             title: "\(choice.title) · \(index + 1)") != nil
                    try? FileManager.default.removeItem(at: choice.url)
                    if !ok { failed = true }
                }
            }, onCancel: {
                pdfChoice = nil
                try? FileManager.default.removeItem(at: choice.url)
            })
        }
    }

    private var preferredHeight: CGFloat {
        if store.items.isEmpty && store.importsInFlight == 0 { return 340 }
        let count = store.items.count + store.importsInFlight
        let rows = CGFloat((count + 1) / 2)
        let cell = Self.cellImageHeight + 6 + 18
        let grid = rows * cell + max(0, rows - 1) * Theme.Space.l + Theme.Space.l * 2
        let undo: CGFloat = store.recentlyDeleted == nil ? 0 : 52
        return Self.headerHeight + grid + 40 + undo
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .center, spacing: Theme.Space.xs) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Reference sheets", tableName: "Pocket")
                    .font(Theme.Font.eyebrow)
                    .textCase(.uppercase)
                    .tracking(0.8)
                    .foregroundStyle(Theme.Colors.textTertiary)
                HStack(alignment: .firstTextBaseline, spacing: Theme.Space.s) {
                    Text("Pocket", tableName: "Pocket")
                        .font(Theme.Font.title)
                        .foregroundStyle(Theme.Colors.textPrimary)
                    if !store.items.isEmpty {
                        Text(verbatim: "\(store.items.count)")
                            .font(Theme.Font.number)
                            .foregroundStyle(Theme.Colors.textTertiary)
                    }
                }
            }
            Spacer(minLength: 0)
            addMenu {
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text("Add image", tableName: "Pocket"))
            .accessibilityIdentifier("pocketAddButton")
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Close Pocket", tableName: "Pocket"))
            .accessibilityIdentifier("pocketDrawerClose")
        }
        .padding(.leading, Theme.Space.l)
        .padding(.trailing, Theme.Space.xs)
        .frame(height: Self.headerHeight)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.Colors.ruleStrong).frame(height: Theme.Line.section)
                .padding(.horizontal, Theme.Space.l)
        }
        .contentShape(Rectangle())
        // Swipe the header toward the edge to put the drawer away.
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { swipe = $0.translation.width }
                .onEnded { v in
                    if v.translation.width > 80 || v.predictedEndTranslation.width > 180 {
                        onClose()
                    }
                    withAnimation(Theme.Motion.smooth) { swipe = 0 }
                }
        )
    }

    private func addMenu<L: View>(@ViewBuilder label: () -> L) -> some View {
        let menuLabel = label()
        return Menu {
            Button { showPhotos = true } label: {
                Label { Text("Photos", tableName: "Pocket") } icon: { Image(systemName: "photo.on.rectangle") }
            }
            .accessibilityIdentifier("pocketAddPhotos")
            Button { showFiles = true } label: {
                Label { Text("Files (image or PDF)", tableName: "Pocket") } icon: { Image(systemName: "folder") }
            }
            .accessibilityIdentifier("pocketAddFiles")
        } label: {
            menuLabel
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
    }

    // MARK: Grid

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: Theme.Space.l) {
                ForEach(0..<store.importsInFlight, id: \.self) { _ in
                    importingCell
                }
                ForEach(store.items) { item in
                    cell(item)
                }
            }
            .padding(Theme.Space.l)
        }
        .scrollIndicators(.hidden)
    }

    private func cell(_ item: PocketItem) -> some View {
        let isOpen = store.isOpen(item.id)
        return Button { onOpen(item) } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .topTrailing) {
                    Theme.Colors.surfaceSunken
                    PocketImageView(item: item, maxPixel: 320)
                        .padding(Theme.Space.s)
                    if item.pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Theme.Colors.onAccent)
                            .frame(width: 18, height: 18)
                            .background(Theme.Colors.accent, in: Circle())
                            .padding(5)
                    }
                }
                .frame(height: Self.cellImageHeight)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
                        .strokeBorder(isOpen ? Theme.Colors.ruleStrong : Theme.Colors.rule,
                                      lineWidth: isOpen ? 1.5 : Theme.Line.rule)
                )
                HStack(spacing: 5) {
                    if isOpen {
                        Circle().fill(Theme.Colors.accent).frame(width: 5, height: 5)
                            .transition(.scale.combined(with: .opacity))
                    }
                    Text(item.title)
                        .font(Theme.Font.footnote)
                        .foregroundStyle(isOpen ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(height: 18, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PocketCellStyle())
        // One accessibility element per cell (the image and title were exposed as separate children).
        .accessibilityElement(children: .combine)
        .animation(Theme.Motion.snappy, value: isOpen)
        .contextMenu {
            Button {
                renameText = item.title
                renaming = item
            } label: {
                Label { Text("Rename", tableName: "Pocket") } icon: { Image(systemName: "pencil") }
            }
            Button {
                if !store.isOpen(item.id) { onOpen(item) }
                store.setPinned(item.id, !item.pinned)
            } label: {
                if item.pinned {
                    Label { Text("Unpin", tableName: "Pocket") } icon: { Image(systemName: "pin.slash") }
                } else {
                    Label { Text("Pin on screen", tableName: "Pocket") } icon: { Image(systemName: "pin") }
                }
            }
            Button(role: .destructive) {
                deleteTick += 1
                store.delete(item.id)
            } label: {
                Label { Text("Delete", tableName: "Pocket") } icon: { Image(systemName: "trash") }
            }
        }
        .draggable(item.id.uuidString) {
            PocketImageView(item: item, maxPixel: 320)
                .frame(width: 120, height: 90)
        }
        .dropDestination(for: String.self) { ids, _ in
            guard let raw = ids.first, let id = UUID(uuidString: raw) else { return false }
            withAnimation(Theme.Motion.smooth) { store.move(id, to: item.id) }
            return true
        }
        .accessibilityLabel(Text(item.title))
        .accessibilityHint(Text("Shows it on screen. Touch and hold for options.", tableName: "Pocket"))
        .accessibilityIdentifier("pocketItem-\(item.title)")
    }

    private var importingCell: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
                .fill(Theme.Colors.surfaceSunken)
                .overlay(ProgressView().controlSize(.small))
                .frame(height: Self.cellImageHeight)
            Text("Adding…", tableName: "Pocket")
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textTertiary)
                .frame(height: 18)
        }
    }

    private var footer: some View {
        Text("Tap to place on screen · Hold for options", tableName: "Pocket")
            .font(Theme.Font.footnote)
            .foregroundStyle(Theme.Colors.textTertiary)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity)
            .frame(height: 40)
            .overlay(alignment: .top) {
                Rectangle().fill(Theme.Colors.ruleSoft).frame(height: Theme.Line.rule)
            }
    }

    // MARK: Empty / undo

    private var emptyState: some View {
        VStack(spacing: Theme.Space.m) {
            Spacer(minLength: 0)
            Image(systemName: "rectangle.on.rectangle.angled")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(Theme.Colors.textTertiary)
            Text("Nothing in your pocket yet", tableName: "Pocket")
                .font(Theme.Font.serifHeadline)
                .foregroundStyle(Theme.Colors.textPrimary)
                .multilineTextAlignment(.center)
            Text("Keep a periodic table or a formula sheet here and float it over any page while you work.",
                 tableName: "Pocket")
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            addMenu {
                Label { Text("Add image", tableName: "Pocket") } icon: { Image(systemName: "plus") }
                    .font(Theme.Font.subhead)
                    .foregroundStyle(Theme.Colors.onAccent)
                    .padding(.horizontal, Theme.Space.l)
                    .frame(height: 40)
                    .background(Theme.Colors.accent,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            }
            .accessibilityIdentifier("pocketEmptyAddButton")
            .padding(.top, Theme.Space.xs)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func undoBar(_ item: PocketItem) -> some View {
        HStack(spacing: Theme.Space.s) {
            Text("Deleted “\(item.title)”", tableName: "Pocket")
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textSecondary)
                .lineLimit(1)
            Spacer(minLength: Theme.Space.xs)
            Button {
                withAnimation(Theme.Motion.smooth) { store.undoDelete() }
            } label: {
                Text("Undo", tableName: "Pocket")
                    .font(Theme.Font.subhead)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .padding(.horizontal, Theme.Space.m)
                    .frame(height: 32)
                    .hairline(radius: Theme.Radius.chip)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("pocketUndoDelete")
        }
        .padding(.horizontal, Theme.Space.l)
        .frame(height: 52)
        .background(Theme.Colors.surfaceSunken)
        .overlay(alignment: .top) { Rectangle().fill(Theme.Colors.rule).frame(height: Theme.Line.rule) }
    }

    // MARK: Import

    private func importPhotos(_ picked: [PhotosPickerItem]) {
        Task {
            var anyFailed = false
            for p in picked {
                guard let data = try? await p.loadTransferable(type: Data.self),
                      await store.add(imageData: data, title: Self.datedTitle(String(localized: "Photo", table: "Pocket"))) != nil
                else { anyFailed = true; continue }
            }
            if anyFailed { failed = true }
        }
    }

    private func importFile(_ url: URL) async {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        let title = url.deletingPathExtension().lastPathComponent
        guard type?.conforms(to: .pdf) == true else {
            if await store.add(imageAt: url, title: title) == nil { failed = true }
            return
        }
        // Copy to a private temp file so the page picker does not need the security scope.
        let copied: (URL, Int)? = await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("PocketImport-\(UUID().uuidString).pdf")
            guard (try? FileManager.default.copyItem(at: url, to: tmp)) != nil else { return nil }
            let count = PocketImaging.pdfPageCount(url: tmp)
            guard count > 0 else { try? FileManager.default.removeItem(at: tmp); return nil }
            return (tmp, count)
        }.value
        guard let copy = copied else { failed = true; return }
        let (tmp, count) = copy
        if count == 1 {
            let ok = await store.add(pdfAt: tmp, pageIndex: 0, title: title) != nil
            try? FileManager.default.removeItem(at: tmp)
            if !ok { failed = true }
        } else {
            pdfChoice = PocketPDFChoice(url: tmp, title: title, pageCount: count)
        }
    }

    private static func datedTitle(_ base: String) -> String {
        "\(base) · \(Date().formatted(date: .abbreviated, time: .shortened))"
    }
}

/// Calm press feedback for drawer cells (no bounce on content).
private struct PocketCellStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(Theme.Motion.snappy, value: configuration.isPressed)
    }
}
