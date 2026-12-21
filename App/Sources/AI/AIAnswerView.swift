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
        // One transition per surface: docked surfaces slide in from their edge; the card fades
        // (no scale, so its text is never rasterized mid-transition).
        .transition(presentationTransition)
    }

    private var presentationTransition: AnyTransition {
        switch presentation {
        case .sidePanel: return .move(edge: .trailing)
        case .bottomSheet: return .move(edge: .bottom)
        case .card: return .opacity
        }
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

    /// Where the card sits. Decided once when the answer opens (and on rotation / a new
    /// question), never re-derived from the card's live height, so the card doesn't jump while
    /// it fills in. `.bottom` = docked where the portrait tray was, growing upward.
    private enum CardAnchor: Equatable { case bottom, point(CGPoint) }

    private var cardWidth: CGFloat { min(Theme.Size.floatingCardWidth, size.width - 32) }
    private var cardMaxHeight: CGFloat { size.height * 0.6 }
    private static let cardMargin: CGFloat = 16
    /// Planning height for placement decisions (the live height is only used for clamping).
    private var cardPlanHeight: CGFloat { min(cardMaxHeight, 360) }

    private func defaultCardAnchor() -> CardAnchor {
        let w = cardWidth, margin = Self.cardMargin
        let top = EditorChrome.panelTop + 12
        let sel = selectionOnScreen
        if isPortrait {
            // Portrait: the tray was docked at the bottom, so the answer opens right there —
            // unless that would cover the selection; then it opens at the top.
            if let r = sel, r.maxY > size.height - margin - cardPlanHeight - 16 {
                return .point(CGPoint(x: size.width - w - margin, y: top))
            }
            return .bottom
        }
        if let r = sel {
            var x = r.maxX + 16
            if x + w > size.width - margin { x = r.minX - 16 - w }
            if x < margin { x = size.width - w - margin }
            return .point(CGPoint(x: x, y: max(top, r.minY)))
        }
        return .point(CGPoint(x: size.width - w - margin, y: top))
    }

    private func clampedCardOrigin(_ p: CGPoint) -> CGPoint {
        let margin: CGFloat = 12
        let top = EditorChrome.panelTop + 4
        // Layout rule: the history side bar never covers the card — keep the card left of it.
        var maxX = size.width - cardWidth - margin
        if controller.historyPresented, size.width - 340 - cardWidth - margin >= margin {
            maxX = size.width - 340 - cardWidth - margin
        }
        return CGPoint(x: min(max(margin, p.x), maxX),
                       y: min(max(top, p.y), max(top, size.height - min(cardHeight, cardMaxHeight) - margin)))
    }

    /// Selection on screen (to keep the card off it).
    private var selectionOnScreen: CGRect? {
        guard let sel = controller.selection, !sel.isFullPage else { return nil }
        return controller.provider?.rectOnScreen(pageID: sel.pageID, region: sel.region)
    }

    /// Remembered position (if any), else the default; a remembered position that would cover
    /// the selection yields to the default.
    private func placeCard() -> CardAnchor {
        guard cardX >= 0 && cardY >= 0 else { return defaultCardAnchor() }
        let stored = CGPoint(x: cardX, y: cardY)
        if let sel = selectionOnScreen,
           CGRect(origin: stored, size: CGSize(width: cardWidth, height: cardPlanHeight))
               .insetBy(dx: 8, dy: 8).intersects(sel) {
            return defaultCardAnchor()
        }
        return .point(stored)
    }

    @State private var cardAnchor: CardAnchor?

    /// Top-left of the card in overlay coordinates (for drag end / bottom-docked conversion).
    private var cardOrigin: CGPoint {
        let anchor = cardAnchor ?? placeCard()
        let base: CGPoint
        switch anchor {
        case .bottom:
            base = CGPoint(x: size.width - cardWidth - Self.cardMargin,
                           y: size.height - Self.cardMargin - min(cardHeight, cardMaxHeight))
        case .point(let p):
            base = p
        }
        return clampedCardOrigin(CGPoint(x: base.x + cardDrag.width, y: base.y + cardDrag.height))
    }

    private var card: some View {
        let anchor = cardAnchor ?? placeCard()
        let bottom = anchor == .bottom
        let origin = cardOrigin
        return AIAnswerContent(controller: controller, presentation: .card,
                               maxBodyHeight: cardMaxHeight - 214,
                               headerDrag: { cardDrag = $0 },
                               headerDragEnded: { _, _ in
                                   let end = cardOrigin
                                   withAnimation(Theme.Motion.smooth) {
                                       cardX = Double(end.x)
                                       cardY = Double(end.y)
                                       cardAnchor = .point(end)
                                       cardDrag = .zero
                                   }
                               })
            .frame(width: cardWidth)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                .strokeBorder(Theme.Colors.rule, lineWidth: AIStyle.hairline)
                .allowsHitTesting(false))
            // Solid surface (DESIGN.md: no materials) with the shadow on a static shape behind
            // the card, not on the changing content. No blur → no half-rendered first frame.
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.panel, style: .continuous)
                    .fill(Theme.Colors.surfaceRaised)
                    .elevation(.high)
            )
            .background(GeometryReader { g in
                Color.clear.onAppear { cardHeight = g.size.height }
                    .onChange(of: g.size.height) { cardHeight = $0 }
            })
            // Bottom-docked: laid out against the bottom edge so growth goes upward without any
            // height round-trip; otherwise positioned from the top-left. Same view either way.
            .offset(x: bottom ? cardDrag.width - Self.cardMargin : origin.x,
                    y: bottom ? cardDrag.height - Self.cardMargin : origin.y)
            .frame(width: size.width, height: size.height, alignment: bottom ? .bottomTrailing : .topLeading)
            .onAppear { if cardAnchor == nil { cardAnchor = placeCard() } }
            .onChange(of: controller.thread?.id) { _ in cardAnchor = placeCard() }
            // Rotation re-places the card; a height-only change (keyboard) just clamps it.
            .onChange(of: size.width) { _ in cardAnchor = placeCard() }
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
    /// The guided step the canvas answers (nil = free reply).
    @State private var drawContext: String?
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
            if controller.opinionPair != nil && status.phase == .done && !drawing {
                opinionBand
                AIHairline()
            }
            if status.phase == .thinking {
                // Before the first token: real progress at the top of the body.
                AIThinkingRow(compact: presentation == .card, stage: status.stage)
                    .padding(.horizontal, presentation == .card ? 18 : 24)
                    .padding(.top, 16)
                    .padding(.bottom, presentation == .card ? 8 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
            }
            ZStack(alignment: .bottom) {
                AIAnswerBody(controller: controller, stream: controller.stream, status: controller.status,
                             compact: presentation == .card, maxBodyHeight: maxBodyHeight,
                             minHeight: presentation == .card ? (drawing ? 360 : 120) : 0)
                if drawing {
                    AIDrawPad(context: drawContext, onCancel: closeDrawPad, onSend: { jpeg, thumb in
                        controller.withConsent {
                            controller.sendDrawing(jpeg: jpeg, thumbnail: thumb, text: followupText, context: drawContext)
                            followupText = ""
                            closeDrawPad()
                        }
                    })
                    .frame(maxWidth: .infinity)
                    .frame(height: presentation == .card ? 360 : nil)
                    .frame(maxHeight: presentation == .card ? nil : .infinity)
                    .overlay(alignment: .top) { AIHairline() }
                    // Slides in; leaves immediately. An animated removal of the UIKit-backed canvas
                    // inside this clipped container could linger (CI: still present seconds after
                    // Cancel), leaving a dead canvas over the answer.
                    .transition(.asymmetric(insertion: .move(edge: .bottom), removal: .identity))
                }
            }
            .clipped()
            if !drawing { statusRows }
            AIHairline()
            footer
        }
        .onChange(of: controller.focusFollowupTick) { _ in focusField() }
        .onChange(of: status.drawRequest) { req in
            guard let req else { return }
            openDrawPad(context: req.context)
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
            return AIL.af("P. %lld · %@", n, action)
        }
        return action
    }

    private var header: some View {
        HStack(spacing: 12) {
            if let t = controller.thread {
                AIThumbnail(controller: controller, thread: t, side: 38, radius: 6, version: status.imagesVersion)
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
            if let name = AIModelName.display(displayedModel) {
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
                headerButton(symbol: "xmark", label: AIL.a("Close"), id: "aiCloseButton") {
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
        presentation == .card ? AIL.a("Dock answer") : AIL.a("Float answer")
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
                          queued: controller.thread?.queued == true, waiting: controller.queuedCount,
                          retry: { controller.retry() }, dismiss: { controller.closeAnswer() },
                          resume: controller.canResume ? { controller.resume() } : nil,
                          openHistory: { controller.historyPresented = true })
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .transition(.opacity)
        default:
            if status.downgraded && status.phase == .done {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Theme.Colors.textTertiary)
                    Text(AIL.a("Today's Opus limit is reached, so Sonnet answered."))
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
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) {
            drawing = false
            drawContext = nil
        }
    }


    private func openDrawPad(context: String?) {
        fieldFocused = false
        drawContext = context
        withAnimation(Theme.Motion.smooth) { drawing = true }
    }

    /// Model shown in the header: the visible variant of a second opinion, else the latest.
    private var displayedModel: String? {
        if let pair = controller.opinionPair { return status.variant == 0 ? pair.first.model : pair.second.model }
        return status.model
    }

    /// Second opinion: switch between both answers + whether they agree.
    private var opinionBand: some View {
        let pair = controller.opinionPair
        let agree = controller.opinionsAgree()
        return VStack(alignment: .leading, spacing: 8) {
            Picker(AIL.a("Answer"), selection: Binding(get: { status.variant }, set: { controller.showVariant($0) })) {
                Text(AIModelName.display(pair?.first.model) ?? AIL.a("First")).tag(0)
                Text(AIModelName.display(pair?.second.model) ?? AIL.a("Second")).tag(1)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("aiOpinionPicker")
            HStack(spacing: 8) {
                Image(systemName: agree == true ? "checkmark.square.fill" : agree == false ? "exclamationmark.square.fill" : "square.split.2x1")
                    .foregroundStyle(agree == true ? Theme.Colors.success : agree == false ? Theme.Colors.warning : Theme.Colors.textTertiary)
                Text(agree == true ? AIL.a("Same result from both models.")
                     : agree == false ? AIL.a("Different results — compare both answers.")
                     : AIL.a("Two answers — switch to compare."))
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            .accessibilityIdentifier("aiOpinionVerdict")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    /// Model-suggested follow-ups for the latest answer (persisted on the thread).
    private var suggestions: [String] { Array((controller.thread?.followups ?? []).prefix(3)) }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if status.phase == .done && !drawing {
                actionRow
                // NEXT: the model's suggestions, then fixed intents — one plain chip style.
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        AIEyebrow(text: AIL.a("Next"))
                        ForEach(Array(suggestions.enumerated()), id: \.offset) { i, q in
                            Button { controller.sendFollowup(q) } label: {
                                AIChipLabel(title: q, symbol: nil)
                            }
                            .buttonStyle(AIChipButtonStyle())
                            .accessibilityIdentifier("aiSuggestion-\(i)")
                        }
                        ForEach(AIFollowup.allCases.prefix(suggestions.isEmpty ? 4 : 2)) { f in
                            Button { controller.sendFollowup(f) } label: {
                                AIChipLabel(title: f.label, symbol: nil)
                            }
                            .buttonStyle(AIChipButtonStyle())
                            .accessibilityIdentifier("aiFollowup-\(f.rawValue)")
                        }
                        if !suggestions.isEmpty {
                            // Keep "Simpler" reachable (and the UI test's identifier stable).
                            Button { controller.sendFollowup(AIFollowup.simpler) } label: {
                                AIChipLabel(title: AIFollowup.simpler.label, symbol: nil)
                            }
                            .buttonStyle(AIChipButtonStyle())
                            .accessibilityIdentifier("aiFollowup-simpler")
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
                        Text(AIL.a("Stop"))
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
            if !drawing {
                if let q = controller.pendingQuote { quoteChip(q) }
                inputField
                if status.phase == .done {
                    Text(AIL.a("AI can be wrong. Check important answers."))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("aiCaution")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, drawing ? 0 : 12)
        .padding(.bottom, drawing ? 0 : (presentation == .card ? 14 : 16))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    private var actionRow: some View {
        HStack(spacing: 6) {
            labeledButton(AIL.a("Note on page"), symbol: "note.text.badge.plus", id: "aiNoteButton") {
                controller.addAnswerNote()
            }
            labeledButton(speaker.isSpeaking ? AIL.a("Stop") : AIL.a("Listen"),
                          symbol: speaker.isSpeaking ? "speaker.wave.2.fill" : "speaker.wave.2",
                          id: "aiSpeakButton", active: speaker.isSpeaking) {
                controller.toggleSpeak()
            }
            // Tap: plain text (Markdown stripped, LaTeX kept readable). Long-press: Markdown.
            circleButton(symbol: copied ? "checkmark" : "doc.on.doc", label: AIL.a("Copy"),
                         id: "aiCopyButton", active: copied) {
                copy(markdown: false)
            }
            .contextMenu {
                Button { copy(markdown: false) } label: {
                    Label(AIL.a("Copy text"), systemImage: "doc.on.doc")
                }
                Button { copy(markdown: true) } label: {
                    Label(AIL.a("Copy as Markdown + LaTeX"), systemImage: "chevron.left.forwardslash.chevron.right")
                }
            }
            Spacer(minLength: 8)
            if !controller.hasSecondOpinion {
                Button { controller.strongerSolve() } label: {
                    Label(AIL.af("Second opinion · %@", AIModelName.display(controller.secondOpinionTier) ?? "Opus"),
                          systemImage: "arrow.triangle.branch")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AIStyle.line)
                        .lineLimit(1)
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

    private func labeledButton(_ title: String, symbol: String, id: String, active: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 38)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(active ? Theme.Colors.ruleStrong : Theme.Colors.rule, lineWidth: Theme.Line.rule))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(AIChipButtonStyle())
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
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
            .accessibilityLabel(AIL.a("Remove quote"))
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
            TextField(controller.pendingQuote != nil ? AIL.a("Ask about the quote… (or just send)") : AIL.a("Ask a follow-up…"),
                      text: $followupText)
                .font(Theme.Font.callout)
                .textFieldStyle(.plain)
                .focused($fieldFocused)
                .submitLabel(.send)
                .onSubmit(send)
                .padding(.leading, 16)
                // The whole 46 pt box is the field (not just the ~20 pt text line).
                .frame(maxHeight: .infinity)
                .accessibilityIdentifier("aiFollowupField")
            Button { openDrawPad(context: nil) } label: {
                Image(systemName: "pencil.and.scribble")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(status.phase != .done)
            .accessibilityLabel(AIL.a("Write/draw"))
            .accessibilityIdentifier("aiDrawButton")
            AIMicButton(dictation: dictation, identifier: "aiFollowupMic", gate: controller.withConsent) { followupText = $0 }
            AISendButton(enabled: canSend, identifier: "aiFollowupSend", action: send)
                .padding(.trailing, 6)
        }
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
            .fill(Theme.Colors.bg)
            // Taps on the box's padding (outside the text field itself) also start typing.
            .onTapGesture { fieldFocused = true })
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
            .strokeBorder(Theme.Colors.rule, lineWidth: AIStyle.hairline))
        .disabled(controller.thread == nil)
    }

    /// Focus the follow-up field reliably. The request usually comes from the web view (quote
    /// pill, "No, fix it"), which still holds first responder in that run-loop turn, and the quote
    /// chip is being inserted above the field; setting focus right away is dropped. Wait a beat,
    /// and reset a stale `true` first so the assignment is an actual change.
    private func focusField() {
        guard !drawing, controller.thread != nil else { return }
        if fieldFocused { fieldFocused = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { fieldFocused = true }
    }

    private func send() {
        guard canSend else { return }
        dictation.stop()
        controller.withConsent {
            controller.sendTyped(followupText)
            followupText = ""
        }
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

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    private var pending: Bool { status.phase != .done && status.phase != .idle }

    /// Thread messages with the hidden variant of a second opinion removed.
    private func visibleMessages(_ t: AIThread) -> [AIMessage] {
        var msgs = t.messages
        if controller.opinionPair != nil, msgs.count >= 2 {
            msgs.remove(at: status.variant == 0 ? msgs.count - 1 : msgs.count - 2)
        }
        return msgs
    }

    private var renderHistory: [AIRenderTurn] {
        guard let t = controller.thread else { return [] }
        var msgs = visibleMessages(t)
        if pending, msgs.last?.role == .user { msgs.removeLast() }
        var lastUserIndex = 0
        return msgs.enumerated().map { i, m in
            let time = Self.timeFormat.string(from: m.createdAt)
            if m.role == .user {
                lastUserIndex = i
                // The first quick-action turn is already the header title.
                let hide = i == 0 && AIQuickAction.from(m.mode).map { $0 != .custom } == true
                return AIRenderTurn(role: "user", text: hide ? "" : m.text,
                                    image: controller.attachmentThumbnail(for: m, in: t),
                                    time: i == 0 ? nil : time)
            }
            return AIRenderTurn(role: "assistant", text: m.text, time: time, model: m.model,
                                guided: AIAnswerFlags.has(AIAnswerFlags.guided, m.mode),
                                key: "\(t.id.uuidString)-\(lastUserIndex)")
        }
    }

    private var renderLive: AIRenderLive {
        guard pending, let t = controller.thread else {
            return AIRenderLive(markdown: "", streaming: false, dim: false, question: nil)
        }
        var question: String?
        var image: String?
        var time: String?
        if let last = t.messages.last, last.role == .user {
            let isFirst = t.messages.count == 1
            let isQuick = AIQuickAction.from(last.mode).map { $0 != .custom } == true
            if !(isFirst && isQuick) { question = last.text }
            image = controller.attachmentThumbnail(for: last, in: t)
            if !isFirst { time = Self.timeFormat.string(from: last.createdAt) }
        }
        var failed = false
        if case .failed = status.phase { failed = true }
        let userIndex = t.messages.lastIndex(where: { $0.role == .user }) ?? 0
        return AIRenderLive(markdown: stream.liveText, streaming: status.phase == .streaming,
                            dim: failed, question: question, questionImage: image,
                            guided: controller.isGuidedInFlight,
                            key: "\(t.id.uuidString)-\(userIndex)",
                            model: status.model, time: time)
    }

    var body: some View {
        let _ = status.attachmentsVersion // re-render when a drawing thumbnail arrives
        let _ = status.imagesVersion      // … or the crop for check-line snippets
        let crop = controller.thread.flatMap { controller.cropForWeb($0) }
        let web = AIAnswerWebView(history: renderHistory, live: renderLive, compact: compact,
                                  contentHeight: compact ? $webHeight : nil,
                                  onQuote: { [weak controller] text in controller?.setQuote(text) },
                                  onEvent: { [weak controller] event in
                                      switch event {
                                      case .quote(let q): controller?.setQuote(q)
                                      case .note(let title, let md): controller?.addNote(title: title, markdown: md)
                                      case .drawStep(let text): controller?.requestDrawing(context: text)
                                      }
                                  },
                                  crop: crop, command: status.jsCommand)
        if compact {
            // Card: sized to content (height reports are throttled in JS), never an empty body.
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
    /// Real progress (known on the client): preparing → sending → reading → writing.
    var stage: AIStage = .preparing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AIFlowLayout(spacing: 10) {
                ForEach([AIStage.preparing, .sending, .reading], id: \.rawValue) { st in
                    if st.rawValue < stage.rawValue {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.square.fill")
                                .font(.system(size: 13))
                                .foregroundStyle(AIStyle.accent)
                            Text(st.label)
                                .font(Theme.Font.footnote)
                                .foregroundStyle(Theme.Colors.textTertiary)
                        }
                    } else if st == stage {
                        HStack(spacing: 8) {
                            AIThinkingDots(reduceMotion: reduceMotion)
                            Text(st.label + "…")
                                .font(Theme.Font.footnote.weight(.medium))
                                .foregroundStyle(Theme.Colors.textPrimary)
                        }
                    }
                }
            }
            .animation(Theme.Motion.fade, value: stage)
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
        .accessibilityLabel(AIL.a("Thinking…"))
        .accessibilityIdentifier("aiThinking")
    }
}

/// Three 6×6 Cobalt squares rising in sequence (isolated: only this tiny view animates).
struct AIThinkingDots: View {
    var reduceMotion: Bool
    private let start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: false)) { ctx in
            let t = ctx.date.timeIntervalSince(start)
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
        }
    }
}

// MARK: - Failure states (DESIGN §13)

struct AIFailureView: View {
    let failure: AIFailure
    /// Part of the answer streamed before the failure (kept above, dimmed).
    var hasPartial = false
    /// Asked offline: saved and sent automatically when the connection returns.
    var queued = false
    var waiting = 0
    let retry: () -> Void
    let dismiss: () -> Void
    /// Continue a dropped stream from where it stopped (keeps the partial text).
    var resume: (() -> Void)? = nil
    /// Quota: earlier answers stay readable — offer the history.
    var openHistory: (() -> Void)? = nil

    var body: some View {
        if queued {
            notice(symbol: "clock", tint: Theme.Colors.warning,
                   title: AIL.a("Offline — question queued"),
                   detail: waiting > 1 ? AIL.af("%lld waiting. They're answered when you're back online.", waiting)
                                       : AIL.a("It's answered when you're back online. Keep studying."),
                   showRetry: false)
        } else if let resume {
            resumeNotice(resume)
        } else {
            failureBody
        }
    }

    /// Dropped stream: keep the partial answer, offer Resume (free) or Start over.
    private func resumeNotice(_ resume: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.Colors.danger)
                Text(failure == .offline ? AIL.a("The connection dropped.") : AIL.a("The answer stopped early."))
                    .font(Theme.Font.subhead)
                    .foregroundStyle(Theme.Colors.textPrimary)
            }
            HStack(spacing: 8) {
                Button(action: resume) {
                    Label(AIL.a("Resume where it stopped"), systemImage: "play")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(AIStyle.line)
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(AIStyle.line, lineWidth: Theme.Line.rule))
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(AIChipButtonStyle())
                .accessibilityIdentifier("aiResumeButton")
                Button(action: retry) {
                    AIOutlinedButtonLabel(title: AIL.a("Start over"), symbol: "arrow.counterclockwise")
                }
                .buttonStyle(AIChipButtonStyle())
                .accessibilityIdentifier("aiRetryButton")
            }
            Text(AIL.a("Resuming doesn't use a question from today's quota."))
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textTertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiErrorState")
    }

    @ViewBuilder
    private var failureBody: some View {
        switch failure {
        case .quota(let q):
            quota(q)
        case .offline:
            notice(symbol: "wifi.slash", tint: Theme.Colors.warning,
                   title: AIL.a("You're offline"),
                   detail: AIL.a("Drawing still works. Try again when you're back online."),
                   showRetry: true)
        case .unauthorized, .notConfigured:
            notice(symbol: "exclamationmark.triangle", tint: Theme.Colors.danger,
                   title: AIL.a("AI isn't available in this build."),
                   detail: nil, showRetry: false)
        case .server:
            notice(symbol: "exclamationmark.triangle", tint: Theme.Colors.danger,
                   title: AIL.a("Something went wrong."),
                   detail: hasPartial ? AIL.a("The answer stopped early. Your question is saved — try again.")
                                      : AIL.a("Your question is saved — try again."),
                   showRetry: true)
        }
    }

    /// Quota: hourglass, serif title, usage bar and reset time, outlined OK (DESIGN §13).
    private func quota(_ q: AIQuota?) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "hourglass")
                .font(.system(size: 28, weight: .regular))
                .foregroundStyle(Theme.Colors.warning)
            Text(AIL.a("You've used today's AI questions"))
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
                    Text(AIL.af("%lld of %lld used. Your questions reset at midnight.", q.usedTotal, q.limitTotal))
                }
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textSecondary)
                .multilineTextAlignment(.center)
            } else {
                Text(AIL.a("Your questions reset at midnight."))
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textSecondary)
            }
            Text(AIL.a("Your earlier answers and history stay open."))
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textTertiary)
                .multilineTextAlignment(.center)
            HStack(spacing: 8) {
                if let openHistory {
                    Button(action: openHistory) {
                        AIOutlinedButtonLabel(title: AIL.a("Questions"), symbol: "clock.arrow.circlepath")
                    }
                    .buttonStyle(AIChipButtonStyle())
                    .accessibilityIdentifier("aiQuotaHistory")
                }
                Button(action: dismiss) {
                    AIOutlinedButtonLabel(title: AIL.a("OK"), symbol: nil)
                        .frame(minWidth: 96)
                }
                .buttonStyle(AIChipButtonStyle())
                .accessibilityIdentifier("aiQuotaOK")
            }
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
                    AIOutlinedButtonLabel(title: AIL.a("Retry"), symbol: "arrow.clockwise")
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
