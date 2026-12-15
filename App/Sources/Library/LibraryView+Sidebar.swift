import SwiftUI

/// Inline "new subject" editor: name field, colour swatches, create / cancel. No alerts.
struct NewSubjectEditor: View {
    @Binding var name: String
    @Binding var color: Theme.TileColor
    let onCommit: () -> Void
    let onCancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(color.fill).frame(width: 10, height: 10)
                TextField(text: $name) { L("Subject name") }
                    .font(Theme.Font.callout)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit(onCommit)
                    .onKeyPress(.escape) { onCancel(); return .handled }
                    .accessibilityIdentifier("newFolderField")
                Button(action: onCommit) {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Theme.Colors.textPrimary).frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("newFolderCommit")
                .accessibilityLabel(Text("Create", tableName: "Library"))
                Button(action: onCancel) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Theme.Colors.textTertiary).frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Cancel", tableName: "Library"))
            }
            HStack(spacing: 0) {
                ForEach(Theme.TileColor.allCases) { c in
                    Button { color = c } label: {
                        Circle().fill(c.fill).frame(width: 18, height: 18)
                            .padding(3)
                            .overlay(Circle().strokeBorder(Theme.Colors.ruleStrong, lineWidth: color == c ? 2 : 0))
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("folderColor-\(c.rawValue)")
                    .accessibilityLabel(Text(c.rawValue.capitalized))
                }
            }
        }
        .padding(10)
        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .hairline(radius: 10)
        .task { focused = true }
    }
}

extension LibraryView {

    // MARK: Sidebar

    var sidebar: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    sidebarRow(.all, title: L("All Notebooks"), symbol: "books.vertical",
                               count: store.notebooks.count, showCount: true, id: "folder-all")
                    sidebarRow(.recent, title: L("Recent"), symbol: "clock",
                               count: 0, showCount: false, id: "folder-recent")
                    sidebarRow(.favorites, title: L("Favorites"), symbol: "star",
                               count: store.notebooks.filter { $0.favorite == true }.count,
                               showCount: true, id: "folder-favorites")
                    sidebarRow(.unfiled, title: L("Unfiled"), symbol: "tray",
                               count: store.notebooks.filter { $0.folder == nil }.count,
                               showCount: true, id: "folder-unfiled", dropFolder: .some(nil))

                    VStack(alignment: .leading, spacing: 0) {
                        Rectangle().fill(Theme.Colors.rule).frame(height: Theme.Line.rule)
                        Eyebrow("Subjects")
                            .padding(.top, 14)
                            .padding(.bottom, 6)
                            .padding(.horizontal, 10)
                    }
                    .padding(.top, 14)
                    .accessibilityAddTraits(.isHeader)

                    ForEach(allFolders, id: \.self) { name in
                        folderRow(name)
                    }

                    if creatingFolder && !sidebarHidden {
                        NewSubjectEditor(name: $newFolderName, color: $newFolderColor,
                                         onCommit: commitNewFolder, onCancel: cancelNewFolder)
                            .padding(.vertical, 4)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    } else {
                        Button { startNewFolder() } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "plus")
                                    .font(.system(size: 14, weight: .medium))
                                    .frame(width: 22)
                                L("New Subject").font(Theme.Font.callout)
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .padding(.horizontal, 10)
                            .frame(height: 40)
                        }
                        .buttonStyle(LibraryRowStyle(selected: false))
                        .hoverEffect(.highlight)
                        .accessibilityIdentifier("newFolderButton")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, Theme.Space.l)
            }
            .scrollIndicators(.hidden)

            VStack(spacing: 0) {
                Rectangle().fill(Theme.Colors.rule).frame(height: Theme.Line.rule)
                trashRow
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
        }
        .background(Theme.Colors.bg)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.Colors.rule).frame(width: 1).ignoresSafeArea()
        }
        .toolbar(.hidden, for: .navigationBar)
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 8) {
                Text("FlowPen")
                    .font(Theme.Font.title)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 22)
            .padding(.top, 14)
            .padding(.bottom, 12)
            .background(Theme.Colors.bg)
            .accessibilityAddTraits(.isHeader)
        }
        .navigationSplitViewColumnWidth(min: 230, ideal: 250, max: 270)
    }

    var trashRow: some View {
        let selected = selection == .trash
        return Button {
            withAnimation(Theme.Motion.snappy) { selection = .trash }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "trash")
                    .font(.system(size: 16, weight: selected ? .semibold : .regular))
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    L("Recently Deleted")
                        .font(.system(size: 15, weight: selected ? .semibold : .regular))
                        .lineLimit(1)
                    Text(String(localized: "Removed after \(LibraryStore.trashDays) days", table: "Library"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if !store.trashed.isEmpty { countLabel(store.trashed.count) }
            }
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 48)
        }
        .buttonStyle(LibraryRowStyle(selected: selected))
        .hoverEffect(.highlight)
        .accessibilityIdentifier("folder-trash")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    func sidebarRow(_ value: LibraryFilter, title: Text, symbol: String,
                    count: Int, showCount: Bool, id: String,
                    dropFolder: String?? = nil) -> some View {
        let selected = selection == value
        let key = id
        let row = Button {
            withAnimation(Theme.Motion.snappy) { selection = value }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: selected ? .semibold : .regular))
                    .frame(width: 22)
                title
                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if showCount { countLabel(count) }
            }
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 40)
        }
        .buttonStyle(LibraryRowStyle(selected: selected))
        .hoverEffect(.highlight)
        .overlay(dropRing(key))
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
        return Group {
            if let dropFolder {
                row.subjectDrop(key: key, folder: dropFolder, view: self)
            } else {
                row
            }
        }
    }

    func folderRow(_ name: String) -> some View {
        let selected = selection == .folder(name)
        let key = "folder-\(name)"
        return Button {
            withAnimation(Theme.Motion.snappy) { selection = .folder(name) }
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(dotColor(for: name))
                    .frame(width: 9, height: 9)
                    .frame(width: 22)
                Text(name)
                    .font(.system(size: 15, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 4)
                countLabel(count(in: name))
            }
            .foregroundStyle(Theme.Colors.textPrimary)
            .padding(.horizontal, 10)
            .frame(height: 40)
        }
        .buttonStyle(LibraryRowStyle(selected: selected))
        .hoverEffect(.highlight)
        .overlay(dropRing(key))
        .subjectDrop(key: key, folder: name, view: self)
        .accessibilityIdentifier(key)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button(role: .destructive) { deleteFolder(name) } label: {
                LLabel("Delete Subject", "trash")
            }
        }
    }

    @ViewBuilder
    func dropRing(_ key: String) -> some View {
        if dropTargetKey == key {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(LibraryColors.primaryFill.opacity(0.10))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Theme.Colors.ruleStrong, lineWidth: 1.5))
                .allowsHitTesting(false)
        }
    }

    func countLabel(_ n: Int) -> some View {
        Text("\(n)")
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .foregroundStyle(Theme.Colors.textTertiary)
            .monospacedDigit()
    }
}
