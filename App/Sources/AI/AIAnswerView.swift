import SwiftUI

/// Where the answer is shown. `.panel` mode resolves to a side panel in landscape and a
/// bottom sheet in portrait; `.card` is a floating draggable card in both.
enum AIAnswerPresentation { case sidePanel, bottomSheet, card }

/// Positions the answer surface inside the overlay.
struct AIAnswerContainer: View {
    @ObservedObject var controller: AIController
    let size: CGSize

    @AppStorage("aiPanelWidth") private var panelWidth: Double = Double(Theme.Size.panelWidthDefault)
    @AppStorage("aiSheetExpanded") private var sheetExpanded = false
    @AppStorage("aiCardX") private var cardX: Double = -1
    @AppStorage("aiCardY") private var cardY: Double = -1

    @State private var widthDrag: CGFloat = 0
    @State private var sheetDrag: CGFloat = 0
    @State private var cardDrag: CGSize = .zero
    @State private var cardHeight: CGFloat = 300

    private var isPortrait: Bool { size.height > size.width }

    private var presentation: AIAnswerPresentation {
        controller.answerMode == .card ? .card : (isPortrait ? .bottomSheet : .sidePanel)
    }

    var body: some View {
        Group {
            switch presentation {
            case .sidePanel: sidePanel
            case .bottomSheet: bottomSheet
            case .card: card
            }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.98)))
    }

    // MARK: Side panel (landscape)

    private var currentPanelWidth: CGFloat {
        let r = Theme.Size.panelWidthRange
        return min(max(CGFloat(panelWidth) - widthDrag, r.lowerBound), r.upperBound)
    }

    private var sidePanel: some View {
        let top = Theme.Size.topBarHeight
        let w = currentPanelWidth
        return AIAnswerContent(controller: controller, presentation: .sidePanel, maxBodyHeight: .infinity)
            .frame(width: w, height: max(200, size.height - top))
            .background(Theme.Colors.surface)
            .overlay(alignment: .leading) { AIHairline(vertical: true) }
            .overlay(alignment: .leading) { resizeHandle }
            .offset(x: size.width - w, y: top)
            .transition(.move(edge: .trailing))
    }

    private var resizeHandle: some View {
        Capsule()
            .fill(Theme.Colors.textTertiary)
            .frame(width: 4, height: 40)
            .frame(width: 24, height: 88)
            .contentShape(Rectangle())
            .offset(x: -12)
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { widthDrag = $0.translation.width }
                    .onEnded { _ in
                        panelWidth = Double(currentPanelWidth)
                        widthDrag = 0
                    }
            )
            .accessibilityIdentifier("aiPanelResize")
    }

    // MARK: Bottom sheet (portrait)

    private var sheetHeight: CGFloat {
        let base = size.height * (sheetExpanded ? Theme.Size.sheetDetentLarge : Theme.Size.sheetDetentMedium)
        return min(max(base - sheetDrag, size.height * 0.25), size.height * 0.92)
    }

    private var bottomSheet: some View {
        let h = sheetHeight
        return AIAnswerContent(controller: controller, presentation: .bottomSheet, maxBodyHeight: .infinity,
                               headerDrag: { sheetDrag = $0.height },
                               headerDragEnded: { _, predicted in
                                   let target = size.height * (sheetExpanded ? Theme.Size.sheetDetentLarge
                                                                             : Theme.Size.sheetDetentMedium) - predicted.height
                                   let mid = size.height * (Theme.Size.sheetDetentLarge + Theme.Size.sheetDetentMedium) / 2
                                   if target < size.height * 0.2 && !sheetExpanded && predicted.height > 160 {
                                       sheetDrag = 0
                                       controller.closeAnswer()
                                       return
                                   }
                                   withAnimation(Theme.Motion.smooth) {
                                       sheetExpanded = target > mid
                                       sheetDrag = 0
                                   }
                               })
            .frame(width: size.width, height: h)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.sheet,
                                              topTrailingRadius: Theme.Radius.sheet, style: .continuous))
            // Static background that runs under the home indicator; the content (and the input
            // field) stays inside the safe area.
            .background(
                ZStack {
                    UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.sheet, topTrailingRadius: Theme.Radius.sheet,
                                           style: .continuous)
                        .fill(Theme.Colors.surface)
                        .elevation(.mid)
                    UnevenRoundedRectangle(topLeadingRadius: Theme.Radius.sheet, topTrailingRadius: Theme.Radius.sheet,
                                           style: .continuous)
                        .stroke(Theme.Colors.rule, lineWidth: AIStyle.hairline)
                }
                .ignoresSafeArea(.container, edges: .bottom)
                .allowsHitTesting(false)
            )
            .offset(y: size.height - h)
            .transition(.move(edge: .bottom))
    }

    // MARK: Floating card (both orientations)

    private var cardWidth: CGFloat { min(Theme.Size.floatingCardWidth, size.width - 32) }
    private var cardMaxHeight: CGFloat { size.height * 0.6 }

    private func defaultCardOrigin() -> CGPoint {
        let w = cardWidth, margin: CGFloat = 16
        let top = Theme.Size.topBarHeight + 12
        let estimatedH = min(cardMaxHeight, max(cardHeight, 280))
        if let sel = controller.selection, !sel.isFullPage,
           let r = controller.provider?.rectOnScreen(pageID: sel.pageID, region: sel.region) {
            if isPortrait {
                // Portrait: below the selection at the right; flip above if it doesn't fit.
                let x = size.width - w - margin
                var y = r.maxY + 16
                if y + estimatedH > size.height - margin { y = r.minY - 16 - estimatedH }
                return CGPoint(x: x, y: max(top, y))
            }
            var x = r.maxX + 16
            if x + w > size.width - margin { x = r.minX - 16 - w }
            if x < margin { x = size.width - w - margin }
            return CGPoint(x: x, y: max(top, r.minY))
        }
        return CGPoint(x: size.width - w - margin, y: top)
    }

    private func clampedCardOrigin(_ p: CGPoint) -> CGPoint {
        let margin: CGFloat = 12
        let top = Theme.Size.topBarHeight + 4
        return CGPoint(x: min(max(margin, p.x), size.width - cardWidth - margin),
                       y: min(max(top, p.y), max(top, size.height - min(cardHeight, cardMaxHeight) - margin)))
    }

    private var cardOrigin: CGPoint {
        let stored = cardX >= 0 && cardY >= 0 ? CGPoint(x: cardX, y: cardY) : defaultCardOrigin()
        let moved = CGPoint(x: stored.x + cardDrag.width, y: stored.y + cardDrag.height)
        return clampedCardOrigin(moved)
    }

    private var card: some View {
        let origin = cardOrigin
        return AIAnswerContent(controller: controller, presentation: .card,
                               maxBodyHeight: cardMaxHeight - 190,
                               headerDrag: { cardDrag = $0 },
                               headerDragEnded: { _, _ in
                                   let end = cardOrigin
                                   withAnimation(Theme.Motion.smooth) {
                                       cardX = Double(end.x)
                                       cardY = Double(end.y)
                                       cardDrag = .zero
                                   }
                               })
            .frame(width: cardWidth)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                .strokeBorder(Theme.Colors.rule, lineWidth: AIStyle.hairline)
                .allowsHitTesting(false))
            // Shadow on a static shape behind the card, not on the (changing) content.
            // Lightly translucent card: material + surface @ 88%, one static background layer
            // (with the shadow) that is not re-rendered per token.
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                        .fill(Theme.Colors.surface.opacity(0.88))
                }
                .compositingGroup()
                .elevation(.high)
            )
            .background(GeometryReader { g in
                Color.clear.onAppear { cardHeight = g.size.height }
                    .onChange(of: g.size.height) { cardHeight = $0 }
            })
            .offset(x: origin.x, y: origin.y)
    }
}

// MARK: - Content

/// Header, rendered thread, states, actions and the follow-up input. Shared by all presentations.
struct AIAnswerContent: View {
    @ObservedObject var controller: AIController
    let presentation: AIAnswerPresentation
    /// Card only: cap for the answer body (the web view scrolls beyond it).
    let maxBodyHeight: CGFloat
    var headerDrag: ((CGSize) -> Void)? = nil
    var headerDragEnded: ((CGSize, CGSize) -> Void)? = nil

    @ObservedObject private var speaker: AISpeaker
    /// Lifecycle only (thinking/streaming/done): a few updates per answer. Tokens go to AIAnswerBody.
    @ObservedObject private var status: AIAnswerStatus
    @StateObject private var dictation = AIDictation()
    @State private var followupText = ""
    @State private var copied = false
    @FocusState private var fieldFocused: Bool

    init(controller: AIController, presentation: AIAnswerPresentation, maxBodyHeight: CGFloat,
         headerDrag: ((CGSize) -> Void)? = nil, headerDragEnded: ((CGSize, CGSize) -> Void)? = nil) {
        self.controller = controller
        self.presentation = presentation
        self.maxBodyHeight = maxBodyHeight
        self.headerDrag = headerDrag
        self.headerDragEnded = headerDragEnded
        self._speaker = ObservedObject(wrappedValue: controller.speaker)
        self._status = ObservedObject(wrappedValue: controller.status)
    }

    var body: some View {
        VStack(spacing: 0) {
            if presentation == .bottomSheet { sheetHandle }
            header
            AIHairline()
            AIAnswerBody(controller: controller, stream: controller.stream, status: controller.status,
                         compact: presentation == .card, maxBodyHeight: maxBodyHeight)
            statusRows
            AIHairline()
            footer
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiAnswerSurface")
    }

    // MARK: Header

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { headerDrag?($0.translation) }
            .onEnded { headerDragEnded?($0.translation, $0.predictedEndTranslation) }
    }

    private var sheetHandle: some View {
        Capsule()
            .fill(Theme.Colors.rule)
            .frame(width: 40, height: 5)
            .frame(maxWidth: .infinity)
            .frame(height: 16)
            .contentShape(Rectangle())
            .gesture(dragGesture)
            .accessibilityIdentifier("aiSheetHandle")
    }

    /// "P. 12 · Summarize"
    private var eyebrow: String {
        guard let t = controller.thread else { return "" }
        let action = AIQuickAction.from(t.messages.first?.mode)?.label ?? AIQuickAction.custom.label
        if let n = controller.provider?.pageNumber(of: t.pageID) {
            return AIL.t("P. \(n) · \(action)")
        }
        return action
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let t = controller.thread {
                AIThumbnail(controller: controller, thread: t, side: 34, radius: 6)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("AI").aiStamp()
                    Text(eyebrow)
                        .font(Theme.Font.eyebrow)
                        .textCase(.uppercase)
                        .tracking(0.8)
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .lineLimit(1)
                }
                Text(controller.title)
                    .font(Theme.Font.serifHeadline)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            if let name = AIModelName.display(status.model) {
                Text(name)
                    .font(Theme.Font.eyebrow)
                    .textCase(.uppercase)
                    .tracking(0.8)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
                    .accessibilityIdentifier("aiModelBadge")
            }
            Spacer(minLength: 4)
            headerButton(symbol: modeToggleSymbol, label: modeToggleLabel, id: "aiModeToggle") {
                controller.toggleAnswerMode()
            }
            headerButton(symbol: "xmark", label: AIL.t("Close"), id: "aiCloseButton") {
                dictation.stop()
                controller.closeAnswer()
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(height: 58)
        .contentShape(Rectangle())
        .gesture(dragGesture, including: headerDrag == nil ? .subviews : .all)
    }

    private var modeToggleSymbol: String {
        switch presentation {
        case .card: return "rectangle.on.rectangle"
        case .sidePanel: return "sidebar.right"
        case .bottomSheet: return "rectangle.bottomthird.inset.filled"
        }
    }

    private var modeToggleLabel: String {
        presentation == .card ? AIL.t("Dock answer") : AIL.t("Float answer")
    }

    private func headerButton(symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Theme.Colors.textSecondary)
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(width: 40, height: 44)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    @ViewBuilder
    private var statusRows: some View {
        switch status.phase {
        case .thinking:
            AIThinkingRow()
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .failed(let f):
            AIFailureView(failure: f, retry: { controller.retry() }, dismiss: { controller.closeAnswer() })
                .padding(16)
        default:
            if status.downgraded && status.phase == .done {
                Label(AIL.t("Today's Opus limit is reached, so Sonnet answered."), systemImage: "info.circle")
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if status.phase == .done {
                actionRow
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(AIFollowup.allCases) { f in
                            Button { controller.sendFollowup(f) } label: {
                                AIChipLabel(title: f.label, symbol: nil)
                            }
                            .buttonStyle(AIChipButtonStyle())
                            .accessibilityIdentifier("aiFollowup-\(f.rawValue)")
                        }
                    }
                    .padding(.vertical, 1)
                }
                .contentMargins(.horizontal, 16, for: .scrollContent)
                // Soft edge so a chip never looks cut mid-word at the panel edge.
                .mask(
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 12)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                            .frame(width: 28)
                    }
                )
                .padding(.horizontal, -16)
            } else if (status.phase == .thinking || status.phase == .streaming) {
                Button { controller.cancel() } label: {
                    Label(AIL.t("Stop"), systemImage: "stop.circle")
                        .font(Theme.Font.chip)
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("aiStopButton")
            }
            inputField
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, presentation == .card ? 14 : 16)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var actionRow: some View {
        HStack(spacing: 6) {
            circleButton(symbol: speaker.isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2",
                         label: speaker.isSpeaking ? AIL.t("Stop speaking") : AIL.t("Speak"),
                         id: "aiSpeakButton", active: speaker.isSpeaking) {
                controller.toggleSpeak()
            }
            circleButton(symbol: copied ? "checkmark" : "doc.on.doc", label: AIL.t("Copy"),
                         id: "aiCopyButton", active: copied) {
                controller.copyAnswer()
                withAnimation(Theme.Motion.fade) { copied = true }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    withAnimation(Theme.Motion.fade) { copied = false }
                }
            }
            Spacer(minLength: 8)
            if status.model != "opus" {
                Button { controller.strongerSolve() } label: {
                    Label(AIL.t("Stronger solve"), systemImage: "bolt")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AIStyle.line)
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(AIStyle.line, lineWidth: Theme.Line.rule))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(AIChipButtonStyle())
                .accessibilityIdentifier("aiStrongerButton")
            }
        }
    }

    private func circleButton(symbol: String, label: String, id: String, active: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(active ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .frame(width: 38, height: 38)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(active ? Theme.Colors.ruleStrong : Theme.Colors.rule, lineWidth: Theme.Line.rule))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .frame(width: 44, height: 44)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private var canSend: Bool {
        !followupText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !(status.phase == .thinking || status.phase == .streaming)
    }

    private var inputField: some View {
        HStack(spacing: 2) {
            TextField(AIL.t("Ask a follow-up…"), text: $followupText)
                .font(Theme.Font.callout)
                .textFieldStyle(.plain)
                .focused($fieldFocused)
                .submitLabel(.send)
                .onSubmit(send)
                .padding(.leading, 16)
                .accessibilityIdentifier("aiFollowupField")
            AIMicButton(dictation: dictation, identifier: "aiFollowupMic") { followupText = $0 }
            AISendButton(enabled: canSend, identifier: "aiFollowupSend", action: send)
                .padding(.trailing, 6)
        }
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
            .fill(Theme.Colors.bg))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
            .strokeBorder(Theme.Colors.rule, lineWidth: AIStyle.hairline))
        .disabled(controller.thread == nil)
    }

    private func send() {
        guard canSend else { return }
        dictation.stop()
        controller.sendFollowup(followupText)
        followupText = ""
    }
}

// MARK: - Body (the only view that observes streaming text)

/// Rendered thread. Observes `AIStreamState`, so each (throttled) token update re-evaluates only
/// this small view; the web view then diffs and renders incrementally.
struct AIAnswerBody: View {
    let controller: AIController
    @ObservedObject var stream: AIStreamState
    @ObservedObject var status: AIAnswerStatus
    let compact: Bool
    let maxBodyHeight: CGFloat
    @State private var webHeight: CGFloat = 40

    private var pending: Bool { status.phase != .done && status.phase != .idle }

    private var renderHistory: [AIRenderTurn] {
        guard let t = controller.thread else { return [] }
        var msgs = t.messages
        if pending, msgs.last?.role == .user { msgs.removeLast() }
        return msgs.enumerated().map { i, m in
            if m.role == .user {
                // The first quick-action turn is already the header title.
                let hide = i == 0 && AIQuickAction.from(m.mode).map { $0 != .custom } == true
                return AIRenderTurn(role: "user", text: hide ? "" : m.text)
            }
            return AIRenderTurn(role: "assistant", text: m.text)
        }
    }

    private var renderLive: AIRenderLive {
        guard pending, let t = controller.thread else {
            return AIRenderLive(markdown: "", streaming: false, dim: false, question: nil)
        }
        var question: String?
        if let last = t.messages.last, last.role == .user {
            let isFirst = t.messages.count == 1
            let isQuick = AIQuickAction.from(last.mode).map { $0 != .custom } == true
            if !(isFirst && isQuick) { question = last.text }
        }
        var failed = false
        if case .failed = status.phase { failed = true }
        return AIRenderLive(markdown: stream.liveText, streaming: status.phase == .streaming,
                            dim: failed, question: question)
    }

    var body: some View {
        let web = AIAnswerWebView(history: renderHistory, live: renderLive, compact: compact,
                                  contentHeight: compact ? $webHeight : nil)
        if compact {
            // Card: sized to content (height reports are throttled in JS), scrolls beyond the cap.
            web.frame(height: min(max(webHeight, 24), max(120, maxBodyHeight)))
        } else {
            // Panel / sheet: fixed frame, the web view scrolls itself — no height round-trip.
            web.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Thinking

/// Three solid-accent dots rising in sequence + rotating "Reading… / Thinking… / Writing…". No spinner.
struct AIThinkingRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: false)) { ctx in
            let t = ctx.date.timeIntervalSince(start)
            let words = [AIL.t("Reading…"), AIL.t("Thinking…"), AIL.t("Writing…")]
            let word = words[min(words.count - 1, Int(t / 2.5))]
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { i in
                        let phase = (t - Double(i) * 0.15) * 2 * .pi / 1.6
                        let lift = reduceMotion ? 0 : -4 * max(0, sin(phase))
                        Circle()
                            .fill(AIStyle.accent)
                            .frame(width: 8, height: 8)
                            .opacity(reduceMotion ? 0.6 + 0.4 * (0.5 + 0.5 * sin(phase)) : 0.55 + 0.45 * max(0, sin(phase)))
                            .offset(y: lift)
                    }
                }
                Text(word)
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .contentTransition(.opacity)
                    .animation(Theme.Motion.fade, value: word)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(AIL.t("Thinking…"))
        .accessibilityIdentifier("aiThinking")
    }
}

// MARK: - Failure states (DESIGN §13)

struct AIFailureView: View {
    let failure: AIFailure
    let retry: () -> Void
    let dismiss: () -> Void

    var body: some View {
        switch failure {
        case .quota(let q):
            VStack(spacing: 10) {
                Image(systemName: "hourglass")
                    .font(.system(size: 28))
                    .foregroundStyle(Theme.Colors.warning)
                Text(AIL.t("You've used today's AI questions"))
                    .font(Theme.Font.headline)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .multilineTextAlignment(.center)
                Group {
                    if let q {
                        Text(AIL.t("\(q.usedTotal) of \(q.limitTotal) used. Your questions reset at midnight."))
                    } else {
                        Text(AIL.t("Your questions reset at midnight."))
                    }
                }
                .font(Theme.Font.callout)
                .foregroundStyle(Theme.Colors.textSecondary)
                .multilineTextAlignment(.center)
                Button(action: dismiss) {
                    Text(AIL.t("OK"))
                        .font(Theme.Font.subhead)
                        .foregroundStyle(Theme.Colors.onAccent)
                        .padding(.horizontal, 24)
                        .frame(height: 36)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                            .fill(Theme.Colors.accent))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("aiQuotaOK")
            }
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier("aiQuotaState")
        case .offline:
            row(symbol: "wifi.slash", tint: Theme.Colors.warning,
                text: AIL.t("You're offline. Drawing still works — try again when you're back online."),
                showRetry: true)
        case .unauthorized, .notConfigured:
            row(symbol: "exclamationmark.triangle", tint: Theme.Colors.danger,
                text: AIL.t("AI isn't available in this build."), showRetry: false)
        case .server:
            row(symbol: "exclamationmark.triangle", tint: Theme.Colors.danger,
                text: AIL.t("Something went wrong."), showRetry: true)
        }
    }

    private func row(symbol: String, tint: Color, text: String, showRetry: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(text)
                .font(Theme.Font.callout)
                .foregroundStyle(Theme.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if showRetry {
                Button(action: retry) {
                    Label(AIL.t("Retry"), systemImage: "arrow.clockwise")
                        .font(Theme.Font.chip)
                        .foregroundStyle(Theme.Colors.accent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("aiRetryButton")
            }
        }
        .accessibilityIdentifier("aiErrorState")
    }
}
