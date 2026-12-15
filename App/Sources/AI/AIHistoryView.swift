import SwiftUI

/// This notebook's AI questions, shown as a non-modal trailing side bar by AIOverlay while
/// `controller.historyPresented` is true. Grouped by day (newest first). Tap → scroll to the
/// region and reopen the answer; swipe to delete.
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

    /// Day sections, newest first (items are already sorted newest first).
    private struct DaySection: Identifiable {
        let day: Date
        var threads: [AIThread]
        var id: Date { day }
    }

    private var sections: [DaySection] {
        let cal = Calendar.current
        var out: [DaySection] = []
        for t in items {
            let day = cal.startOfDay(for: t.createdAt)
            if let last = out.last, last.day == day {
                out[out.count - 1].threads.append(t)
            } else {
                out.append(DaySection(day: day, threads: [t]))
            }
        }
        return out
    }

    private func dayTitle(_ day: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(day) { return AIL.t("Today") }
        if cal.isDateInYesterday(day) { return AIL.t("Yesterday") }
        if cal.isDate(day, equalTo: Date(), toGranularity: .year) {
            return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        }
        return day.formatted(.dateTime.day().month(.wide).year())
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
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.threads) { t in
                                Button {
                                    if closeOnOpen() { close() }
                                    controller.reveal(t)
                                } label: {
                                    AIHistoryRow(controller: controller, thread: t,
                                                 page: controller.provider?.pageNumber(of: t.pageID))
                                }
                                .buttonStyle(AIHistoryRowStyle())
                                .listRowBackground(Theme.Colors.surface)
                                .listRowSeparatorTint(Theme.Colors.ruleSoft)
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                                .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 12))
                                .accessibilityIdentifier("aiHistoryRow")
                            }
                            .onDelete { offsets in
                                let ids = offsets.map { section.threads[$0].id }
                                UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
                                withAnimation { ids.forEach(controller.deleteThread) }
                            }
                        } header: {
                            sectionHeader(dayTitle(section.day), count: section.threads.count)
                        }
                        .listSectionSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .environment(\.defaultMinListHeaderHeight, 1)
                .scrollContentBackground(.hidden)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.Colors.surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiHistory")
    }

    /// Eyebrow day label under a 1 pt rule (DESIGN §10), solid so it reads when pinned.
    private func sectionHeader(_ title: String, count: Int) -> some View {
        HStack {
            AIEyebrow(text: title, color: Theme.Colors.textSecondary)
            Spacer(minLength: 8)
            AIEyebrow(text: "\(count)")
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.Colors.surface)
        .overlay(alignment: .top) { AIHairline() }
        .listRowInsets(EdgeInsets())
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(AIL.t("Questions"))
                    .font(Theme.Font.title)
                    .foregroundStyle(Theme.Colors.textPrimary)
                if !controller.threads.isEmpty {
                    Text("\(controller.threads.count)")
                        .font(Theme.Font.number)
                        .foregroundStyle(Theme.Colors.textTertiary)
                }
                Spacer(minLength: 8)
                // The only close control.
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(width: 36, height: 36)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 6 }
                .accessibilityLabel(AIL.t("Close"))
                .accessibilityIdentifier("aiHistoryClose")
            }
            scopePicker
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    /// Segmented control per DESIGN §10: track `surfaceSunken`, selected `surface` + 1 pt rule.
    private var scopePicker: some View {
        HStack(spacing: 0) {
            scopeButton(AIL.t("This page"), .page)
            scopeButton(AIL.t("All"), .all)
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.Colors.surfaceSunken))
        .padding(.trailing, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiHistoryScope")
    }

    private func scopeButton(_ title: String, _ value: Scope) -> some View {
        let selected = scope == value
        return Button {
            withAnimation(Theme.Motion.snappy) { scope = value }
        } label: {
            Text(title)
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(Theme.Colors.surface)
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image("FlowNib")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 40, height: 40)
                .foregroundStyle(Theme.Colors.ai)
                .padding(.bottom, 4)
            Text(scope == .page && !controller.threads.isEmpty
                 ? AIL.t("No questions on this page.") : AIL.t("No questions yet."))
                .font(Theme.Font.serifHeadline)
                .foregroundStyle(Theme.Colors.textPrimary)
                .multilineTextAlignment(.center)
            Text(AIL.t("Circle a region with the AI pen, or scribble over it, then pick an action."))
                .font(Theme.Font.callout)
                .foregroundStyle(Theme.Colors.textSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 260)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: -30)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("aiHistoryEmpty")
    }
}

/// Pressed rows get the soft accent fill.
private struct AIHistoryRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Theme.Colors.accentSoft : Color.clear)
    }
}

private struct AIHistoryRow: View {
    let controller: AIController
    let thread: AIThread
    let page: Int?

    private var action: AIQuickAction {
        AIQuickAction.from(thread.messages.first?.mode) ?? .custom
    }

    private var title: String {
        let first = thread.messages.first
        if action != .custom { return action.label }
        return first?.text ?? ""
    }

    private var preview: String {
        if thread.queued == true { return AIL.t("Queued — sends when you're back online") }
        let answer = thread.messages.first(where: { $0.role == .assistant })?.text ?? ""
        if let check = AICheckResult.parse(answer), !check.summary.isEmpty { return check.summary }
        let line = answer.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty && !$0.hasPrefix("```") && !$0.hasPrefix("|") && !$0.hasPrefix("{") && !$0.hasPrefix("[") }) ?? ""
        return AIAnswerText.plain(line)
    }

    private var followups: Int {
        max(0, thread.messages.filter { $0.role == .user }.count - 1)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AIThumbnail(controller: controller, thread: thread, side: 56, radius: 6)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: action.symbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AIStyle.line)
                    Text(title)
                        .font(.system(.callout, weight: .semibold))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(1)
                }
                Text(preview.isEmpty ? AIL.t("No answer yet") : preview)
                    .font(Theme.Font.footnote)
                    .foregroundStyle(preview.isEmpty ? Theme.Colors.textTertiary : Theme.Colors.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                if followups > 0 {
                    Text(AIL.t("+\(followups) follow-ups"))
                        .font(Theme.Font.eyebrow)
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .padding(.top, 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .trailing, spacing: 6) {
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
                        .fixedSize()
                }
                Text(thread.createdAt, format: .dateTime.hour().minute())
                    .font(Theme.Font.footnote)
                    .monospacedDigit()
                    .foregroundStyle(Theme.Colors.textTertiary)
            }
        }
        .padding(.vertical, 12)
        .frame(minHeight: 80)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
