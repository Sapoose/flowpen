import SwiftUI

/// Grid cell: cover + title + relative date, with the long-press menu.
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

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                TileCover(notebook: notebook)
                    .zoomSource(id: notebook.id, in: zoomNamespace)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notebook.title)
                        .font(Theme.Font.subhead)
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(RelativeDate.string(for: notebook.openedAt))
                        .font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 2)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(TilePressStyle())
        .accessibilityIdentifier("notebookTile-\(notebook.title)")
        .accessibilityLabel(Text(notebook.title))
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
