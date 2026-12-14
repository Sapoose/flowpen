import SwiftUI

/// This notebook's AI questions. Tap → scroll to the region and reopen the answer; swipe to delete.
struct AIHistoryView: View {
    @ObservedObject var controller: AIController
    @Environment(\.dismiss) private var dismiss
    @State private var scope: Scope = .all

    enum Scope: Hashable { case page, all }

    init(controller: AIController) {
        self.controller = controller
    }

    private var items: [AIThread] {
        let all = controller.sortedThreads
        guard scope == .page, let page = controller.provider?.currentPageID else { return all }
        return all.filter { $0.pageID == page }
    }

    var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty {
                    empty
                } else {
                    List {
                        ForEach(items) { t in
                            Button {
                                dismiss()
                                // Let the sheet start dismissing before scrolling the editor.
                                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { controller.reveal(t) }
                            } label: {
                                AIHistoryRow(thread: t, thumbnail: controller.cropImage(for: t),
                                             page: controller.provider?.pageNumber(of: t.pageID))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("aiHistoryRow")
                        }
                        .onDelete { offsets in
                            let ids = offsets.map { items[$0].id }
                            UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                            withAnimation { ids.forEach(controller.deleteThread) }
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle(AIL.t("Questions"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker(AIL.t("Scope"), selection: $scope) {
                        Text(AIL.t("This page")).tag(Scope.page)
                        Text(AIL.t("All")).tag(Scope.all)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 240)
                    .accessibilityIdentifier("aiHistoryScope")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .frame(width: 30, height: 30)
                            .background(Circle().fill(Theme.Colors.surfaceSunken))
                    }
                    .accessibilityLabel(AIL.t("Close"))
                    .accessibilityIdentifier("aiHistoryClose")
                }
            }
        }
        .presentationDetents([.large])
        .accessibilityIdentifier("aiHistory")
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: 40))
                .foregroundStyle(AIStyle.accent)
            Text(AIL.t("No questions yet. Circle a region with the AI pen."))
                .font(Theme.Font.callout)
                .foregroundStyle(Theme.Colors.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("aiHistoryEmpty")
    }
}

private struct AIHistoryRow: View {
    let thread: AIThread
    let thumbnail: UIImage?
    let page: Int?

    private var title: String {
        let first = thread.messages.first
        if let a = AIQuickAction.from(first?.mode), a != .custom { return a.label }
        return first?.text ?? ""
    }

    private var preview: String {
        let answer = thread.messages.first(where: { $0.role == .assistant })?.text ?? ""
        let line = answer.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty && !$0.hasPrefix("```") }) ?? ""
        return AISpeaker.plainText(line)
    }

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else {
                    Theme.Colors.surfaceSunken
                }
            }
            .frame(width: 56, height: 56)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(Theme.Colors.rule, lineWidth: AIStyle.hairline))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(Theme.Font.callout)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                Text(preview)
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                if let page {
                    Text(AIL.t("p. \(page)"))
                        .font(Theme.Font.number)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(Capsule().fill(Theme.Colors.surfaceSunken))
                }
                Text(thread.createdAt, format: .relative(presentation: .named))
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textTertiary)
            }
        }
        .frame(minHeight: 72)
        .contentShape(Rectangle())
    }
}
