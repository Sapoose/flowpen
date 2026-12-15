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
        let top = EditorChrome.panelTop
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
        let top = EditorChrome.panelTop + 12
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
        let top = EditorChrome.panelTop + 4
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
    /// "Write/draw" reply canvas showing over the answer area.
    @State private var drawing = false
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
            if status.phase == .thinking {
                // Before the first token: calm placeholder at the top of the body.
                AIThinkingRow(compact: presentation == .card)
                    .padding(.horizontal, presentation == .card ? 18 : 24)
                    .padding(.top, 16)
                    .padding(.bottom, presentation == .card ? 8 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }
            ZStack(alignment: .bottom) {
                AIAnswerBody(controller: controller, stream: controller.stream, status: controller.status,
                             compact: presentation == .card, maxBodyHeight: maxBodyHeight,
                             minHeight: drawing && presentation == .card ? 340 : 0)
                if drawing {
                    AIDrawPad(onCancel: closeDrawPad, onSend: { jpeg, thumb in
                        controller.sendDrawing(jpeg: jpeg, thumbnail: thumb, text: followupText)
                        followupText = ""
                        closeDrawPad()
                    })
                    .frame(maxWidth: .infinity)
                    .frame(height: presentation == .card ? 340 : nil)
                    .frame(maxHeight: presentation == .card ? nil : .infinity)
                    .overlay(alignment: .top) { AIHairline() }
                    .transition(.move(edge: .bottom))
                }
            }
            .clipped()
            if !drawing { statusRows }
            AIHairline()
            footer
        }
        .onChange(of: controller.focusFollowupTick) { _ in fieldFocused = true }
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
        HStack(spacing: 12) {
            if let t = controller.thread {
                AIThumbnail(controller: controller, thread: t, side: 38, radius: 6)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("AI").aiStamp()
                    AIEyebrow(text: eyebrow)
                }
                Text(controller.title)
                    .font(Theme.Font.serifHeadline)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .layoutPriority(1)
            Spacer(minLength: 6)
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
                    .fixedSize()
                    .accessibilityIdentifier("aiModelBadge")
            }
            HStack(spacing: 0) {
                headerButton(symbol: modeToggleSymbol, label: modeToggleLabel, id: "aiModeToggle") {
                    controller.toggleAnswerMode()
                }
                headerButton(symbol: "xmark", label: AIL.t("Close"), id: "aiCloseButton") {
                    dictation.stop()
                    controller.closeAnswer()
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 6)
        .frame(height: 62)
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
        case .failed(let f):
            AIHairline()
            AIFailureView(failure: f, hasPartial: !controller.stream.liveText.isEmpty,
                          retry: { controller.retry() }, dismiss: { controller.closeAnswer() })
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .transition(.opacity)
        default:
            if status.downgraded && status.phase == .done {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.Colors.textTertiary)
                    Text(AIL.t("Today's Opus limit is reached, so Sonnet answered."))
                        .font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    // MARK: Footer

    private func closeDrawPad() {
        withAnimation(Theme.Motion.smooth) { drawing = false }
    }

    /// Model-suggested follow-ups for the latest answer (persisted on the thread).
    private var suggestions: [String] { controller.thread?.followups ?? [] }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if status.phase == .done && !drawing {
                actionRow
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        // Suggestions first (outlined AI pills), canned follow-ups after, quieter.
                        ForEach(Array(suggestions.enumerated()), id: \.offset) { i, q in
                            Button { controller.sendFollowup(q) } label: {
                                AISuggestionPill(text: q)
                            }
                            .buttonStyle(AIChipButtonStyle())
                            .accessibilityIdentifier("aiSuggestion-\(i)")
                        }
                        ForEach(AIFollowup.allCases) { f in
                            Button { controller.sendFollowup(f) } label: {
                                if suggestions.isEmpty {
                                    AIChipLabel(title: f.label, symbol: nil)
                                } else {
                                    Text(f.label)
                                        .font(Theme.Font.footnote)
                                        .foregroundStyle(Theme.Colors.textSecondary)
                                        .padding(.horizontal, 6)
                                        .frame(height: Theme.Size.chipHeight)
                                        .contentShape(Rectangle())
                                }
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
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Theme.Colors.textPrimary)
                            .frame(width: 9, height: 9)
                        Text(AIL.t("Stop"))
                            .font(Theme.Font.chip)
                            .foregroundStyle(Theme.Colors.textPrimary)
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(AIChipButtonStyle())
                .accessibilityIdentifier("aiStopButton")
            }
            if let q = controller.pendingQuote { quoteChip(q) }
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
            // Tap: plain text (Markdown stripped, LaTeX kept readable). Long-press: Markdown.
            circleButton(symbol: copied ? "checkmark" : "doc.on.doc", label: AIL.t("Copy"),
                         id: "aiCopyButton", active: copied) {
                copy(markdown: false)
            }
            .contextMenu {
                Button { copy(markdown: false) } label: {
                    Label(AIL.t("Copy text"), systemImage: "doc.on.doc")
                }
                Button { copy(markdown: true) } label: {
                    Label(AIL.t("Copy as Markdown + LaTeX"), systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }
            circleButton(symbol: "pencil.and.scribble", label: AIL.t("Write/draw"),
                         id: "aiDrawButton", active: drawing) {
                fieldFocused = false
                withAnimation(Theme.Motion.smooth) { drawing = true }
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

    private func copy(markdown: Bool) {
        controller.copyAnswer(asMarkdown: markdown)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(Theme.Motion.fade) { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            withAnimation(Theme.Motion.fade) { copied = false }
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
        (!followupText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || controller.pendingQuote != nil)
            && !(status.phase == .thinking || status.phase == .streaming)
    }

    /// The quoted part of the answer that the next question is about.
    private func quoteChip(_ q: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Rectangle().fill(AIStyle.line).frame(width: 2)
            Text(q)
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textSecondary)
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { controller.clearQuote() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AIL.t("Remove quote"))
            .accessibilityIdentifier("aiQuoteRemove")
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.Colors.surfaceSunken))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiQuoteChip")
    }

    private var inputField: some View {
        HStack(spacing: 2) {
            TextField(controller.pendingQuote != nil ? AIL.t("Ask about the quote… (or just send)") : AIL.t("Ask a follow-up…"),
                      text: $followupText)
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
        controller.sendTyped(followupText)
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
    var minHeight: CGFloat = 0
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
                return AIRenderTurn(role: "user", text: hide ? "" : m.text,
                                    image: controller.attachmentThumbnail(for: m, in: t))
            }
            return AIRenderTurn(role: "assistant", text: m.text)
        }
    }

    private var renderLive: AIRenderLive {
        guard pending, let t = controller.thread else {
            return AIRenderLive(markdown: "", streaming: false, dim: false, question: nil)
        }
        var question: String?
        var image: String?
        if let last = t.messages.last, last.role == .user {
            let isFirst = t.messages.count == 1
            let isQuick = AIQuickAction.from(last.mode).map { $0 != .custom } == true
            if !(isFirst && isQuick) { question = last.text }
            image = controller.attachmentThumbnail(for: last, in: t)
        }
        var failed = false
        if case .failed = status.phase { failed = true }
        return AIRenderLive(markdown: stream.liveText, streaming: status.phase == .streaming,
                            dim: failed, question: question, questionImage: image)
    }

    var body: some View {
        let _ = status.attachmentsVersion // re-render when a drawing thumbnail arrives
        let web = AIAnswerWebView(history: renderHistory, live: renderLive, compact: compact,
                                  contentHeight: compact ? $webHeight : nil,
                                  onQuote: { [weak controller] text in controller?.setQuote(text) })
        if compact {
            // Card: sized to content (height reports are throttled in JS), scrolls beyond the cap.
            web.frame(height: max(minHeight, min(max(webHeight, 24), max(120, maxBodyHeight))))
        } else {
            // Panel / sheet: fixed frame, the web view scrolls itself — no height round-trip.
            web.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Thinking

/// Three 6×6 Cobalt squares rising in sequence + rotating "Reading… / Thinking… / Writing…",
/// over three faint ruled placeholder lines. No spinner (DESIGN §9).
struct AIThinkingRow: View {
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let start = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: false)) { ctx in
                let t = ctx.date.timeIntervalSince(start)
                let words = [AIL.t("Reading…"), AIL.t("Thinking…"), AIL.t("Writing…")]
                let word = words[min(words.count - 1, Int(t / 2.5))]
                HStack(spacing: 10) {
                    HStack(spacing: 4) {
                        ForEach(0..<3, id: \.self) { i in
                            let phase = (t - Double(i) * 0.15) * 2 * .pi / 1.6
                            let wave = max(0, sin(phase))
                            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                .fill(AIStyle.accent)
                                .frame(width: 6, height: 6)
                                .opacity(reduceMotion ? 0.6 + 0.4 * (0.5 + 0.5 * sin(phase)) : 0.45 + 0.55 * wave)
                                .offset(y: reduceMotion ? 0 : -3 * wave)
                        }
                    }
                    .frame(height: 12)
                    Text(word)
                        .font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .contentTransition(.opacity)
                        .animation(Theme.Motion.fade, value: word)
                }
            }
            // Static placeholder lines hint at the answer's shape without animating.
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array((compact ? [0.92, 0.64] : [0.94, 0.82, 0.58]).enumerated()), id: \.offset) { _, f in
                    GeometryReader { g in
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Theme.Colors.ruleSoft)
                            .frame(width: g.size.width * f, height: 8)
                    }
                    .frame(height: 8)
                }
            }
            .frame(maxWidth: 560)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(AIL.t("Thinking…"))
        .accessibilityIdentifier("aiThinking")
    }
}

// MARK: - Failure states (DESIGN §13)

struct AIFailureView: View {
    let failure: AIFailure
    /// Part of the answer streamed before the failure (kept above, dimmed).
    var hasPartial = false
    let retry: () -> Void
    let dismiss: () -> Void

    var body: some View {
        switch failure {
        case .quota(let q):
            quota(q)
        case .offline:
            notice(symbol: "wifi.slash", tint: Theme.Colors.warning,
                   title: AIL.t("You're offline"),
                   detail: AIL.t("Drawing still works. Try again when you're back online."),
                   showRetry: true)
        case .unauthorized, .notConfigured:
            notice(symbol: "exclamationmark.triangle", tint: Theme.Colors.danger,
                   title: AIL.t("AI isn't available in this build."),
                   detail: nil, showRetry: false)
        case .server:
            notice(symbol: "exclamationmark.triangle", tint: Theme.Colors.danger,
                   title: AIL.t("Something went wrong."),
                   detail: hasPartial ? AIL.t("The answer stopped early. Your question is saved — try again.")
                                      : AIL.t("Your question is saved — try again."),
                   showRetry: true)
        }
    }

    /// Quota: hourglass, serif title, usage bar and reset time, outlined OK (DESIGN §13).
    private func quota(_ q: AIQuota?) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "hourglass")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(Theme.Colors.warning)
            Text(AIL.t("You've used today's AI questions"))
                .font(Theme.Font.serifHeadline)
                .foregroundStyle(Theme.Colors.textPrimary)
                .multilineTextAlignment(.center)
            if let q, q.limitTotal > 0 {
                VStack(spacing: 6) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 1).fill(Theme.Colors.surfaceSunken)
                            RoundedRectangle(cornerRadius: 1).fill(Theme.Colors.danger)
                                .frame(width: g.size.width * min(1, CGFloat(q.usedTotal) / CGFloat(q.limitTotal)))
                        }
                    }
                    .frame(width: 180, height: 4)
                    Text(AIL.t("\(q.usedTotal) of \(q.limitTotal) used. Your questions reset at midnight."))
                }
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textSecondary)
                .multilineTextAlignment(.center)
            } else {
                Text(AIL.t("Your questions reset at midnight."))
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            Button(action: dismiss) {
                AIOutlinedButtonLabel(title: AIL.t("OK"), symbol: nil)
                    .frame(minWidth: 96)
            }
            .buttonStyle(AIChipButtonStyle())
            .accessibilityIdentifier("aiQuotaOK")
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiQuotaState")
    }

    /// Error / offline: 3 pt status bar inside the leading edge, icon, title + detail, Retry.
    private func notice(symbol: String, tint: Color, title: String, detail: String?, showRetry: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(Theme.Font.subhead)
                    .foregroundStyle(Theme.Colors.textPrimary)
                if let detail {
                    Text(detail)
                        .font(Theme.Font.footnote)
                        .foregroundStyle(Theme.Colors.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if showRetry {
                Button(action: retry) {
                    AIOutlinedButtonLabel(title: AIL.t("Retry"), symbol: "arrow.clockwise")
                }
                .buttonStyle(AIChipButtonStyle())
                .accessibilityIdentifier("aiRetryButton")
            }
        }
        .padding(.leading, 15)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.Colors.surface))
        .overlay(alignment: .leading) {
            Rectangle().fill(tint).frame(width: 3).padding(.vertical, 1)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiErrorState")
    }
}
