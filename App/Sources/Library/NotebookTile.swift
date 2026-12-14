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

    @State private var info = TileMeta(lastPage: 1, aiCount: 0)

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 11) {
                TileCover(notebook: notebook)
                    .zoomSource(id: notebook.id, in: zoomNamespace)
                VStack(alignment: .leading, spacing: 3) {
                    Text(notebook.title)
                        .font(Theme.Font.subhead)
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    HStack(spacing: 5) {
                        Text(RelativeDate.string(for: notebook.openedAt))
                            .font(Theme.Font.footnote)
                        Text("·").font(Theme.Font.footnote)
                        Text(String(localized: "p. \(info.lastPage)", table: "Library"))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                        Spacer(minLength: 0)
                        if info.aiCount > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "pencil.tip").font(.system(size: 11, weight: .semibold))
                                Text("\(info.aiCount)").font(.system(size: 12, weight: .medium, design: .monospaced))
                            }
                            .foregroundStyle(Theme.Colors.aiLine)
                        }
                    }
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .lineLimit(1)
                }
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
