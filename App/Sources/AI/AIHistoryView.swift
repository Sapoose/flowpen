import SwiftUI

/// This notebook's AI questions, shown as a non-modal trailing side bar by AIOverlay while
/// `controller.historyPresented` is true. Tap → scroll to the region and reopen the answer;
/// swipe to delete.
struct AIHistoryView: View {
    @ObservedObject var controller: AIController
    @State private var scope: Scope = .all
    /// Whether opening a thread should also close the side bar (set by the overlay when the
    /// answer surface would overlap it).
    var closeOnOpen: () -> Bool = { true }

    enum Scope: Hashable { case page, all }

    init(controller: AIController) {
        self.controller = controller
    }

    init(controller: AIController, closeOnOpen: @escaping () -> Bool) {
        self.controller = controller
        self.closeOnOpen = closeOnOpen
    }

    private var items: [AIThread] {
        let all = controller.sortedThreads
        guard scope == .page, let page = controller.provider?.currentPageID else { return all }
        return all.filter { $0.pageID == page }
    }

    private func close() {
        withAnimation(Theme.Motion.smooth) { controller.historyPresented = false }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            AIHairline()
            if items.isEmpty {
                empty
            } else {
                List {
                    ForEach(items) { t in
                        Button {
                            if closeOnOpen() { close() }
                            controller.reveal(t)
                        } label: {
                            AIHistoryRow(controller: controller, thread: t,
                                         page: controller.provider?.pageNumber(of: t.pageID))
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Theme.Colors.surface)
                        .listRowSeparatorTint(Theme.Colors.rule)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 12))
                        .accessibilityIdentifier("aiHistoryRow")
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { items[$0].id }
                        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                        withAnimation { ids.forEach(controller.deleteThread) }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.Colors.surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiHistory")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(AIL.t("Questions"))
                    .font(Theme.Font.title)
                    .foregroundStyle(Theme.Colors.textPrimary)
                Spacer(minLength: 8)
                // The only close control.
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(width: 40, height: 40)
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(AIL.t("Close"))
                .accessibilityIdentifier("aiHistoryClose")
            }
            Picker(AIL.t("Scope"), selection: $scope) {
                Text(AIL.t("This page")).tag(Scope.page)
                Text(AIL.t("All")).tag(Scope.all)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("aiHistoryScope")
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image("FlowNib")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 40, height: 40)
                .foregroundStyle(Theme.Colors.ai)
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
    let controller: AIController
    let thread: AIThread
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
            AIThumbnail(controller: controller, thread: thread, side: 56, radius: 4)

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
                        .font(Theme.Font.eyebrow)
                        .textCase(.uppercase)
                        .tracking(0.8)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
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
