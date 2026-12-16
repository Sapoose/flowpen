import SwiftUI

/// "Recently Deleted": restore or permanently delete (two-step inline confirm, no alerts).
/// Used by the library (Recently Deleted filter) and by Settings > Storage & Backup.
struct TrashManager: View {
    @ObservedObject private var store = LibraryStore.shared
    var query = ""

    @State private var confirmID: UUID?
    @State private var confirmEmpty = false

    private var items: [Notebook] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty ? store.trashed : store.trashed.filter { $0.title.localizedCaseInsensitiveContains(q) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                L("Notebooks are permanently deleted after 30 days.")
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if !store.trashed.isEmpty {
                    Button {
                        if confirmEmpty {
                            withAnimation(Theme.Motion.smooth) { store.emptyTrash() }
                            confirmEmpty = false
                        } else {
                            confirmEmpty = true
                            Task {
                                try? await Task.sleep(nanoseconds: 3_000_000_000)
                                confirmEmpty = false
                            }
                        }
                    } label: {
                        (confirmEmpty ? L("Tap again to delete all") : L("Empty trash"))
                            .font(Theme.Font.footnote.weight(.semibold))
                            .foregroundStyle(confirmEmpty ? Theme.Colors.danger : Theme.Colors.textPrimary)
                            .padding(.horizontal, 12)
                            .frame(height: 34)
                            .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .hairline(radius: 8)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("emptyTrashButton")
                }
            }
            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "trash").font(.system(size: 30, weight: .light))
                        .foregroundStyle(Theme.Colors.textTertiary)
                    L("Nothing deleted").font(Theme.Font.serifHeadline).foregroundStyle(Theme.Colors.textPrimary)
                    L("Deleted notebooks stay here for 30 days so you can bring them back.")
                        .font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
            } else {
                VStack(spacing: 0) {
                    ForEach(items) { nb in row(nb) }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("trashManager")
    }

    private func daysLeft(_ nb: Notebook) -> Int {
        let gone = Date().timeIntervalSince(nb.deletedAt ?? Date()) / 86_400
        return max(0, LibraryStore.trashDays - Int(gone))
    }

    private func row(_ nb: Notebook) -> some View {
        HStack(spacing: 14) {
            TileCover(notebook: nb, showsBadge: false)
                .frame(width: 44)
                .opacity(0.8)
            VStack(alignment: .leading, spacing: 3) {
                Text(nb.title).font(Theme.Font.subhead).foregroundStyle(Theme.Colors.textPrimary).lineLimit(1)
                Text(String(localized: "Deleted \(RelativeDate.string(for: nb.deletedAt ?? Date())) · \(daysLeft(nb)) days left",
                            table: "Library"))
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                withAnimation(Theme.Motion.smooth) { store.restore(nb.id) }
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } label: {
                L("Restore").font(Theme.Font.footnote.weight(.semibold))
                    .foregroundStyle(LibraryColors.onPrimary)
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(LibraryColors.primaryFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("restore-\(nb.title)")
            Button {
                if confirmID == nb.id {
                    withAnimation(Theme.Motion.smooth) { store.delete(nb.id) }
                    CoverCache.invalidate(nb.id)
                    confirmID = nil
                } else {
                    confirmID = nb.id
                    let id = nb.id
                    Task {
                        try? await Task.sleep(nanoseconds: 3_000_000_000)
                        if confirmID == id { confirmID = nil }
                    }
                }
            } label: {
                (confirmID == nb.id ? L("Confirm") : L("Delete forever"))
                    .font(Theme.Font.footnote.weight(.semibold))
                    .foregroundStyle(Theme.Colors.danger)
                    .padding(.horizontal, 12).frame(height: 34)
                    .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .hairline(radius: 8)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("deleteForever-\(nb.title)")
        }
        .padding(.vertical, 10)
        .background(alignment: .bottom) { Rectangle().fill(Theme.Colors.ruleSoft).frame(height: 1) }
    }
}
