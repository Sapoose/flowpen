import SwiftUI
import PDFKit

// MARK: - Per-notebook info (read off the main thread)

/// Extra per-notebook info: last opened page and AI thread count.
struct TileMeta: Equatable {
    var lastPage: Int
    var aiCount: Int
}

enum TileMetaLoader {
    static func load(metaURL: URL, threadsURL: URL, lastPageHint: UUID?) async -> TileMeta {
        await Task.detached(priority: .utility) {
            var last = 1
            if let data = try? Data(contentsOf: metaURL),
               let meta = try? JSONDecoder.flowpen.decode(NotebookMeta.self, from: data),
               let id = meta.lastPageID,
               let idx = meta.pages.firstIndex(where: { $0.id == id }) {
                last = idx + 1
            }
            var ai = 0
            if let data = try? Data(contentsOf: threadsURL),
               let threads = try? JSONDecoder.flowpen.decode([AIThread].self, from: data) {
                ai = threads.count
            }
            return TileMeta(lastPage: last, aiCount: ai)
        }.value
    }
}

/// Thumbnail of the page a notebook was last left on (PDF pages only; blank pages return nil).
enum LastPageThumb {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 60
        return c
    }()

    static func load(metaURL: URL, pdfURL: URL, key: String) async -> UIImage? {
        if let hit = cache.object(forKey: key as NSString) { return hit }
        let image: UIImage? = await Task.detached(priority: .utility) {
            guard let data = try? Data(contentsOf: metaURL),
                  let meta = try? JSONDecoder.flowpen.decode(NotebookMeta.self, from: data) else { return nil }
            let ref = meta.pages.first(where: { $0.id == meta.lastPageID }) ?? meta.pages.first
            guard let ref else { return nil }
            var index: Int?
            switch ref.kind {
            case .pdf(let i, _): index = i
            case .pdfSpaced(let i, _, _): index = i
            case .blank: index = nil
            }
            guard let index, let page = PDFDocument(url: pdfURL)?.page(at: index) else { return nil }
            let img = page.thumbnail(of: CGSize(width: 220, height: 300), for: .cropBox)
            return img.preparingForDisplay() ?? img
        }.value
        if let image { cache.setObject(image, forKey: key as NSString) }
        return image
    }
}

// MARK: - Shared model of what a card/row can do

struct TileEnv {
    var folders: [String]
    var zoomNamespace: Namespace.ID
    var selecting = false
    var isSelected = false
    var isRenaming = false
    var showsSubject = true
    var subjectColor: Color?
    var dragPayload: String?
}

struct TileActions {
    var open: () -> Void
    var toggleSelect: () -> Void
    var startRename: () -> Void
    var commitRename: () -> Void
    var cancelRename: () -> Void
    var style: () -> Void
    var move: (String?) -> Void
    var newFolder: () -> Void
    var export: () -> Void
    var duplicate: () -> Void
    var favorite: () -> Void
    var trash: () -> Void
    var showInSubject: (() -> Void)?
}

/// Long-press / "…" menu contents.
struct NotebookMenuItems: View {
    let notebook: Notebook
    let env: TileEnv
    let actions: TileActions

    var body: some View {
        Button(action: actions.startRename) { LLabel("Rename", "pencil") }
        Button(action: actions.style) { LLabel("Color & Icon", "paintpalette") }
        Button(action: actions.favorite) {
            if notebook.favorite == true { LLabel("Remove from Favorites", "star.slash") }
            else { LLabel("Add to Favorites", "star") }
        }
        Button(action: actions.duplicate) { LLabel("Duplicate", "plus.square.on.square") }
        Menu {
            if notebook.folder != nil {
                Button { actions.move(nil) } label: { LLabel("No Subject", "tray") }
            }
            ForEach(env.folders, id: \.self) { name in
                Button { actions.move(name) } label: {
                    if notebook.folder == name { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
            Divider()
            Button(action: actions.newFolder) { LLabel("New Subject…", "plus") }
        } label: {
            LLabel("Move to Subject", "folder")
        }
        if let show = actions.showInSubject {
            Button(action: show) { LLabel("Show in subject", "arrow.turn.down.right") }
        }
        Button(action: actions.export) { LLabel("Export PDF", "square.and.arrow.up") }
        Divider()
        Button(role: .destructive, action: actions.trash) { LLabel("Delete", "trash") }
    }
}

/// Selection mark: ink ring + filled check when selected.
private struct SelectionMark: View {
    let selected: Bool
    var body: some View {
        ZStack {
            Circle().fill(selected ? LibraryColors.primaryFill : Theme.Colors.surface.opacity(0.92))
            Circle().strokeBorder(selected ? Color.clear : Theme.Colors.ruleStrong.opacity(0.6), lineWidth: 1.5)
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(LibraryColors.onPrimary)
            }
        }
        .frame(width: 26, height: 26)
        .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
    }
}

private struct ConditionalDrag: ViewModifier {
    let payload: String?
    func body(content: Content) -> some View {
        if let payload { content.draggable(payload) } else { content }
    }
}

private struct ProgressRule: View {
    let fraction: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.Colors.rule)
                if fraction > 0 {
                    Rectangle().fill(Theme.Colors.ruleStrong)
                        .frame(width: max(3, g.size.width * min(1, fraction)))
                }
            }
        }
        .frame(height: 2)
    }
}

private struct AICount: View {
    let count: Int
    var body: some View {
        HStack(spacing: 3) {
            Image("FlowNib")
                .resizable()
                .renderingMode(.template)
                .scaledToFit()
                .frame(width: 12, height: 12)
            Text("\(count)").font(.system(size: 12, weight: .medium, design: .monospaced))
        }
        .foregroundStyle(Theme.Colors.aiLine)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(localized: "\(count) AI questions", table: "Library")))
    }
}

/// Inline title editor (return = save, escape = cancel, focus loss = save).
private struct InlineRename: View {
    @Binding var text: String
    let font: Font
    let actions: TileActions
    @FocusState private var focused: Bool

    var body: some View {
        TextField(text: $text) { L("Name") }
            .font(font)
            .foregroundStyle(Theme.Colors.textPrimary)
            .focused($focused)
            .submitLabel(.done)
            .padding(.horizontal, 6)
            .frame(height: 30)
            .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Theme.Colors.ruleStrong, lineWidth: 1.5))
            .onSubmit { actions.commitRename() }
            .onKeyPress(.escape) { actions.cancelRename(); return .handled }
            .onChange(of: focused) { _, now in if !now { actions.commitRename() } }
            .task { focused = true }
            .accessibilityIdentifier("renameField")
    }
}

// MARK: - Grid card

/// Grid cell: fixed 3:4 preview (subject-colour spine), reading-progress rule, single-line title and meta.
struct NotebookCard: View {
    let notebook: Notebook
    let env: TileEnv
    let actions: TileActions
    @Binding var renameText: String

    @State private var info = TileMeta(lastPage: 1, aiCount: 0)

    private var progress: Double {
        guard notebook.pageCount > 1 else { return 0 }
        return Double(info.lastPage) / Double(notebook.pageCount)
    }

    var body: some View {
        Group {
            if env.isRenaming {
                content
            } else {
                Button(action: { env.selecting ? actions.toggleSelect() : actions.open() }) {
                    content
                }
                .buttonStyle(TilePressStyle())
                .accessibilityIdentifier("notebookTile-\(notebook.title)")
                .accessibilityLabel(Text(notebook.title))
                .accessibilityValue(Text(env.isSelected ? "selected" : ""))
            }
        }
        .modifier(ConditionalDrag(payload: env.dragPayload))
        .contextMenu {
            if !env.selecting { NotebookMenuItems(notebook: notebook, env: env, actions: actions) }
        } preview: {
            TileCover(notebook: notebook)
                .frame(width: 260)
                .padding(Theme.Space.l)
                .background(Theme.Colors.bg)
        }
        .task(id: notebook.id) { await loadInfo() }
        .onChange(of: notebook.openedAt) { _, _ in Task { await loadInfo() } }
    }

    private func loadInfo() async {
        let store = LibraryStore.shared
        info = await TileMetaLoader.load(
            metaURL: store.metaURL(for: notebook.id),
            threadsURL: store.aiFolder(for: notebook.id).appendingPathComponent("threads.json"),
            lastPageHint: nil)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                TileCover(notebook: notebook)
                    .zoomSource(id: notebook.id, in: env.zoomNamespace)
                    .hoverEffect(.lift)
                    .overlay {
                        if env.selecting && env.isSelected {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Theme.Colors.ruleStrong, lineWidth: 2.5)
                                .padding(.trailing, 5).padding(.bottom, 5)
                        }
                    }
                if env.selecting {
                    SelectionMark(selected: env.isSelected).padding(8).padding(.trailing, 5)
                }
            }
            ProgressRule(fraction: progress)
                .padding(.trailing, 5)
                .padding(.top, -2)

            VStack(alignment: .leading, spacing: 3) {
                if env.isRenaming {
                    InlineRename(text: $renameText, font: Theme.Font.subhead, actions: actions)
                } else {
                    HStack(spacing: 4) {
                        Text(notebook.title)
                            .font(Theme.Font.subhead)
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if notebook.favorite == true {
                            Image(systemName: "star.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Theme.Colors.textSecondary)
                        }
                    }
                    .frame(height: 30, alignment: .leading)
                }
                HStack(spacing: 5) {
                    if env.showsSubject, let folder = notebook.folder {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(env.subjectColor ?? notebook.color.fill)
                            .frame(width: 7, height: 7)
                        Text(folder).lineLimit(1).layoutPriority(0)
                        Text("·")
                    }
                    Text(RelativeDate.string(for: notebook.openedAt)).lineLimit(1).layoutPriority(1)
                    Spacer(minLength: 0)
                    if info.aiCount > 0 { AICount(count: info.aiCount) }
                }
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textTertiary)
                .frame(height: 16)
            }
            .padding(.trailing, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - List row

struct NotebookListRow: View {
    let notebook: Notebook
    let env: TileEnv
    let actions: TileActions
    @Binding var renameText: String

    @State private var info = TileMeta(lastPage: 1, aiCount: 0)

    private var progress: Double {
        guard notebook.pageCount > 1 else { return 0 }
        return Double(info.lastPage) / Double(notebook.pageCount)
    }

    var body: some View {
        HStack(spacing: 14) {
            if env.selecting { SelectionMark(selected: env.isSelected) }
            Group {
                if env.isRenaming { rowContent } else {
                    Button(action: { env.selecting ? actions.toggleSelect() : actions.open() }) { rowContent }
                        .buttonStyle(TilePressStyle())
                        .accessibilityIdentifier("notebookTile-\(notebook.title)")
                        .accessibilityLabel(Text(notebook.title))
                }
            }
            if !env.selecting {
                Menu {
                    NotebookMenuItems(notebook: notebook, env: env, actions: actions)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("rowMenu-\(notebook.title)")
            }
        }
        .padding(.vertical, 8)
        .modifier(ConditionalDrag(payload: env.dragPayload))
        .contextMenu {
            if !env.selecting { NotebookMenuItems(notebook: notebook, env: env, actions: actions) }
        }
        .background(alignment: .bottom) { Rectangle().fill(Theme.Colors.ruleSoft).frame(height: 1) }
        .task(id: notebook.id) {
            let store = LibraryStore.shared
            info = await TileMetaLoader.load(
                metaURL: store.metaURL(for: notebook.id),
                threadsURL: store.aiFolder(for: notebook.id).appendingPathComponent("threads.json"),
                lastPageHint: nil)
        }
    }

    private var rowContent: some View {
        HStack(spacing: 14) {
            TileCover(notebook: notebook)
                .frame(width: 44)
                .zoomSource(id: notebook.id, in: env.zoomNamespace)
            VStack(alignment: .leading, spacing: 3) {
                if env.isRenaming {
                    InlineRename(text: $renameText, font: Theme.Font.subhead, actions: actions)
                } else {
                    HStack(spacing: 4) {
                        Text(notebook.title)
                            .font(Theme.Font.subhead)
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .lineLimit(1)
                        if notebook.favorite == true {
                            Image(systemName: "star.fill").font(.system(size: 10))
                                .foregroundStyle(Theme.Colors.textSecondary)
                        }
                    }
                }
                HStack(spacing: 5) {
                    if let folder = notebook.folder {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(env.subjectColor ?? notebook.color.fill).frame(width: 7, height: 7)
                        Text(folder).lineLimit(1)
                        Text("·")
                    }
                    Text(RelativeDate.string(for: notebook.openedAt)).lineLimit(1)
                }
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textTertiary)
            }
            Spacer(minLength: 8)
            if info.aiCount > 0 { AICount(count: info.aiCount) }
            VStack(alignment: .trailing, spacing: 6) {
                Text(String(localized: "p. \(info.lastPage) / \(notebook.pageCount)", table: "Library"))
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(Theme.Colors.textSecondary)
                ProgressRule(fraction: progress).frame(width: 72)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Continue shelf

/// "Continue" shelf: the last (up to 3) notebooks you opened, with the real last page and a progress rule.
struct ContinueShelf: View {
    let notebooks: [Notebook]
    let compact: Bool
    let onOpen: (Notebook) -> Void

    var body: some View {
        let shown = compact ? Array(notebooks.prefix(1)) : notebooks
        VStack(alignment: .leading, spacing: 10) {
            Eyebrow("Continue")
            HStack(spacing: 12) {
                ForEach(shown) { nb in
                    ContinueMiniCard(notebook: nb) { onOpen(nb) }
                }
                if shown.count < 3 && !compact {
                    ForEach(0..<(3 - shown.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("continueShelf")
    }
}

struct ContinueMiniCard: View {
    let notebook: Notebook
    let onOpen: () -> Void

    @State private var info = TileMeta(lastPage: 1, aiCount: 0)
    @State private var thumb: UIImage?

    private var progress: Double {
        guard notebook.pageCount > 1 else { return 0 }
        return Double(info.lastPage) / Double(notebook.pageCount)
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                ZStack {
                    if let thumb {
                        Image(uiImage: thumb).resizable().scaledToFill()
                            .blendMode(.multiply)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 54, height: 72)
                .background(Color(light: Color(hex: 0xFFFEFA), dark: Color(hex: 0xE9E5DC)))
                .overlay(alignment: .leading) { notebook.color.fill.frame(width: 4) }
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(Theme.Colors.pageEdge, lineWidth: 1))

                VStack(alignment: .leading, spacing: 4) {
                    Text(notebook.title)
                        .font(Theme.Font.subhead)
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                    Text(RelativeDate.string(for: notebook.openedAt))
                        .font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .lineLimit(1)
                    Text(String(localized: "p. \(info.lastPage) / \(notebook.pageCount)", table: "Library"))
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(Theme.Colors.textSecondary)
                    ProgressRule(fraction: progress)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 92, alignment: .leading)
            .background(Theme.Colors.surface,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .hairline(radius: Theme.Radius.card)
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        }
        .buttonStyle(TilePressStyle())
        .hoverEffect(.lift)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("continueCard-\(notebook.title)")
        .task(id: notebook.id) {
            let store = LibraryStore.shared
            info = await TileMetaLoader.load(
                metaURL: store.metaURL(for: notebook.id),
                threadsURL: store.aiFolder(for: notebook.id).appendingPathComponent("threads.json"),
                lastPageHint: nil)
            thumb = await LastPageThumb.load(metaURL: store.metaURL(for: notebook.id),
                                             pdfURL: store.pdfURL(for: notebook.id),
                                             key: "\(notebook.id.uuidString)-\(info.lastPage)")
        }
    }
}
