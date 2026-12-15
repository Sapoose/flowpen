import SwiftUI

/// Extra per-notebook info read off the main thread (last page, AI thread count).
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

/// Grid cell: cover + title + "date · p. 47", with the long-press menu.
struct NotebookTile: View {
    let notebook: Notebook
    let folders: [String]
    let zoomNamespace: Namespace.ID
    let onOpen: () -> Void
    let onRename: () -> Void
    let onStyle: () -> Void
    let onMove: (String?) -> Void
    let onNewFolder: () -> Void
    let onExport: () -> Void
    let onDelete: () -> Void

    /// Show the subject eyebrow above the title (off when the grid is already scoped to that subject).
    var showsSubject = true

    @State private var info = TileMeta(lastPage: 1, aiCount: 0)

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 10) {
                TileCover(notebook: notebook)
                    .zoomSource(id: notebook.id, in: zoomNamespace)
                    .hoverEffect(.lift)
                VStack(alignment: .leading, spacing: 3) {
                    if showsSubject, let folder = notebook.folder {
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(notebook.color.fill)
                                .frame(width: 6, height: 6)
                            Eyebrow(verbatim: folder)
                        }
                        .padding(.bottom, 1)
                    }
                    Text(notebook.title)
                        .font(Theme.Font.subhead)
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 5) {
                        Text(RelativeDate.string(for: notebook.openedAt))
                            .font(Theme.Font.footnote)
                        Text("·").font(Theme.Font.footnote)
                        Text(String(localized: "p. \(info.lastPage)", table: "Library"))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                        Spacer(minLength: 0)
                        if info.aiCount > 0 {
                            HStack(spacing: 3) {
                                Image("FlowNib")
                                    .resizable()
                                    .renderingMode(.template)
                                    .scaledToFit()
                                    .frame(width: 12, height: 12)
                                Text("\(info.aiCount)").font(.system(size: 12, weight: .medium, design: .monospaced))
                            }
                            .foregroundStyle(Theme.Colors.aiLine)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(String(localized: "\(info.aiCount) AI questions", table: "Library")))
                        }
                    }
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .lineLimit(1)
                }
                .padding(.trailing, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TilePressStyle())
        .accessibilityIdentifier("notebookTile-\(notebook.title)")
        .accessibilityLabel(Text(notebook.title))
        .task(id: notebook.id) {
            let store = LibraryStore.shared
            info = await TileMetaLoader.load(
                metaURL: store.metaURL(for: notebook.id),
                threadsURL: store.aiFolder(for: notebook.id).appendingPathComponent("threads.json"),
                lastPageHint: nil)
        }
        .contextMenu {
            Button(action: onRename) { LLabel("Rename", "pencil") }
            Button(action: onStyle) { LLabel("Color & Icon", "paintpalette") }
            Menu {
                if notebook.folder != nil {
                    Button { onMove(nil) } label: { LLabel("No Subject", "tray") }
                }
                ForEach(folders, id: \.self) { name in
                    Button { onMove(name) } label: {
                        if notebook.folder == name {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                }
                Divider()
                Button(action: onNewFolder) { LLabel("New Subject…", "plus") }
            } label: {
                LLabel("Move to Subject", "folder")
            }
            Button(action: onExport) { LLabel("Export PDF", "square.and.arrow.up") }
            Divider()
            Button(role: .destructive, action: onDelete) { LLabel("Delete", "trash") }
        } preview: {
            TileCover(notebook: notebook)
                .frame(width: 260)
                .padding(Theme.Space.l)
                .background(Theme.Colors.bg)
        }
    }
}

/// "Continue" strip above the grid: the last notebook you opened, its page and a reading-progress rule.
struct ContinueCard: View {
    let notebook: Notebook
    let onOpen: () -> Void

    @State private var info = TileMeta(lastPage: 1, aiCount: 0)

    private var progress: Double {
        guard notebook.pageCount > 1 else { return 1 }
        return min(1, max(0, Double(info.lastPage) / Double(notebook.pageCount)))
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: Theme.Space.xl) {
                PageCover(notebook: notebook, showsBadge: false)
                    .frame(width: 70)
                VStack(alignment: .leading, spacing: 6) {
                    Eyebrow(verbatim: String(localized: "Continue", table: "Library")
                            + " · " + RelativeDate.string(for: notebook.openedAt))
                    Text(notebook.title)
                        .font(Theme.Font.title)
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(String(localized: "Page \(info.lastPage) of \(notebook.pageCount)", table: "Library"))
                            .font(Theme.Font.footnote)
                            .foregroundStyle(Theme.Colors.textSecondary)
                        if let folder = notebook.folder {
                            Text("·").font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textTertiary)
                            Text(folder).font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textTertiary)
                        }
                    }
                    .lineLimit(1)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Theme.Colors.rule)
                            Rectangle().fill(Theme.Colors.ruleStrong)
                                .frame(width: max(4, g.size.width * progress))
                        }
                    }
                    .frame(maxWidth: 240)
                    .frame(height: 2)
                    .padding(.top, 4)
                }
                Spacer(minLength: Theme.Space.m)
                Image(systemName: "arrow.right")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.Colors.onAccent)
                    .frame(width: 44, height: 44)
                    .background(Theme.Colors.accent,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            }
            .padding(Theme.Space.l)
            .background(Theme.Colors.surface,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .hairline(radius: Theme.Radius.card)
            .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        }
        .buttonStyle(TilePressStyle())
        .hoverEffect(.lift)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("continueCard")
        .task(id: notebook.id) {
            let store = LibraryStore.shared
            info = await TileMetaLoader.load(
                metaURL: store.metaURL(for: notebook.id),
                threadsURL: store.aiFolder(for: notebook.id).appendingPathComponent("threads.json"),
                lastPageHint: nil)
        }
    }
}
