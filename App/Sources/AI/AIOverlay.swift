import SwiftUI

/// Full-size overlay placed by the editor on top of everything, in the same coordinate space as
/// `AIPageProvider.rectOnScreen`. Hosts the selection outline, quick-action chips, the answer
/// surface (side panel / bottom sheet / floating card), the offline banner and the history sheet.
/// It only takes touches where it draws something.
struct AIOverlay: View {
    @ObservedObject var controller: AIController

    @StateObject private var dictation = AIDictation()
    /// Moves page-anchored AI layers only when the viewport changes (no always-on timers).
    @StateObject private var tracker = AIViewportTracker()
    /// Docked software keyboard, so the tray / answer input is never covered while typing.
    @StateObject private var keyboard = AIKeyboardObserver()
    @State private var askText = ""
    /// "Fix": editing what the AI read in the selection.
    @State private var fixingReading = false
    @State private var readingDraft = ""
    /// Offline pill: shown briefly when we go offline and whenever an AI action is tried offline.
    @State private var offlineBannerVisible = false
    @State private var offlineHideTask: Task<Void, Never>?
    /// Last time the tray's layout or emphasis changed: taps landing within `tapSettle` after it are
    /// ignored, so a finger already on its way can't hit a button that just moved under it.
    @State private var trayChangedAt = Date.distantPast
    @State private var traySize: CGSize = .zero
    private static let tapSettle: TimeInterval = 0.3
    @FocusState private var askFocused: Bool

    init(controller: AIController) {
        self.controller = controller
    }

    var body: some View {
        GeometryReader { geo in
            // Space above a docked keyboard (the whole overlay when there is none, or when the
            // host already shrank this view for it).
            let avail = CGSize(width: geo.size.width,
                               height: geo.size.height - keyboard.overlap(with: geo.frame(in: .global)))
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(width: geo.size.width, height: geo.size.height)
                    .allowsHitTesting(false)

                if controller.chipsVisible {
                    // Tap outside dismisses the chips.
                    Color.black.opacity(0.001)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .contentShape(Rectangle())
                        .onTapGesture { dismissChips() }
                        .accessibilityHidden(true)
                }

                if let sel = controller.selection,
                   controller.chipsVisible || controller.answerVisible {
                    AISelectionOutline(controller: controller, selection: sel, bounds: geo.size, tracker: tracker)
                        .allowsHitTesting(false)
                        // New selection → fresh view, so the full-page scan replays.
                        .id(controller.chipsGeneration)
                }

                // AI notes on the page (not ink) and the line-check pins.
                AIPageNotesLayer(controller: controller, tracker: tracker, bounds: geo.size)
                if controller.answerVisible && !controller.checkPins.isEmpty {
                    AICheckPinsLayer(controller: controller, tracker: tracker, bounds: geo.size)
                }

                if controller.chipsVisible {
                    chipPanel(in: avail)
                }

                if controller.answerVisible {
                    AIAnswerContainer(controller: controller, size: avail)
                }

                if controller.historyPresented {
                    historySideBar(in: geo.size)
                }

                if offlineBannerVisible && controller.isOffline {
                    // Bottom-center (portrait) / bottom-leading (landscape): never over the toolbar
                    // or the page pill. Only the pill itself takes touches.
                    let portrait = geo.size.height > geo.size.width
                    AIOfflineBanner(nudge: controller.offlineNudge, dismiss: hideOfflineBanner)
                        .frame(maxWidth: min(460, geo.size.width - 32))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: geo.size.width, height: geo.size.height - 24,
                               alignment: portrait ? .bottom : .bottomLeading)
                        .padding(.leading, portrait ? 0 : 20)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(Theme.Motion.smooth, value: offlineBannerVisible)
            .animation(Theme.Motion.smooth, value: controller.historyPresented)
        }
        .onAppear {
            if controller.isOffline { showOfflineBanner() }
            startTracker()
        }
        .onDisappear { tracker.stop() }
        // Tap outside / swipe down counts as "Not now".
        .sheet(isPresented: $controller.consentPresented, onDismiss: { controller.declineConsent() }) {
            AIConsentSheet(allow: { controller.allowConsent() }, decline: { controller.declineConsent() })
        }
        .overlay(alignment: .topLeading) {
            if TestMode.probesRequests { AIRequestProbeView() }
        }
        .onChange(of: controller.selection) { _ in tracker.poke() }
        .onChange(of: controller.checkPins) { _ in tracker.poke() }
        .onChange(of: controller.threads) { _ in tracker.poke() }
        .onChange(of: controller.isOffline) { offline in
            if offline { showOfflineBanner() } else { hideOfflineBanner() }
        }
        .onChange(of: controller.offlineNudge) { _ in
            if controller.isOffline { showOfflineBanner() }
        }
        .onChange(of: controller.chipsVisible) { visible in
            if !visible {
                askText = ""
                dictation.stop()
            }
        }
    }

    // MARK: History side bar

    private static let historyWidth: CGFloat = 340

    /// Non-modal trailing side bar: the page stays readable and drawable beside it.
    private func historySideBar(in size: CGSize) -> some View {
        let top = EditorChrome.panelTop
        let w = min(Self.historyWidth, size.width - 32)
        let portrait = size.height > size.width
        return AIHistoryView(controller: controller, closeOnOpen: {
            // The docked answer (side panel / bottom sheet) would overlap the bar; the floating
            // card in landscape can sit beside it.
            portrait || controller.answerMode == .panel
        })
        .frame(width: w, height: max(200, size.height - top))
        .background(Theme.Colors.surface)
        .overlay(alignment: .leading) { AIHairline(vertical: true) }
        .offset(x: size.width - w, y: top)
        .transition(.move(edge: .trailing))
    }

    /// Probes: the selection, the first check pin and one 100 pt square per page with notes.
    /// A change in any of them (scroll, zoom, rotation) bumps the tracker's version.
    private func startTracker() {
        tracker.start { [weak controller] in
            guard let c = controller, let p = c.provider else { return [] }
            var rects: [CGRect] = []
            if let sel = c.selection, c.chipsVisible || c.answerVisible {
                rects.append(p.rectOnScreen(pageID: sel.pageID, region: sel.region) ?? .null)
            }
            if c.answerVisible, let pin = c.checkPins.first {
                rects.append(p.rectOnScreen(pageID: pin.pageID, region: pin.rect) ?? .null)
            }
            for page in c.notePageIDs {
                rects.append(p.rectOnScreen(pageID: page, region: CGRect(x: 0, y: 0, width: 100, height: 100)) ?? .null)
            }
            return rects
        }
    }

    private func showOfflineBanner() {
        offlineBannerVisible = true
        offlineHideTask?.cancel()
        offlineHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            offlineBannerVisible = false
        }
    }

    private func hideOfflineBanner() {
        offlineHideTask?.cancel()
        offlineHideTask = nil
        offlineBannerVisible = false
    }

    private func dismissChips() {
        dictation.stop()
        controller.dismissChips()
    }

    // MARK: Chips

    /// Landscape: card beside the selection.
    private static let panelWidth: CGFloat = 360
    private static let estimatedPanelHeight: CGFloat = 320

    private func isPortrait(_ size: CGSize) -> Bool { size.height > size.width }

    private func chipOrigin(in size: CGSize, height: CGFloat) -> CGPoint {
        let w = Self.panelWidth
        let topLimit = EditorChrome.panelTop + 64
        let centered = CGPoint(x: (size.width - w) / 2, y: topLimit)
        guard let sel = controller.selection, let provider = controller.provider, !sel.isFullPage,
              let r = provider.rectOnScreen(pageID: sel.pageID, region: sel.region) else { return centered }
        let gap: CGFloat = 12, margin: CGFloat = 16
        var x: CGFloat
        var y = r.minY
        if r.maxX + gap + w <= size.width - margin {
            x = r.maxX + gap
        } else if r.minX - gap - w >= margin {
            x = r.minX - gap - w
        } else {
            x = min(max(margin, r.minX), size.width - w - margin)
            y = r.maxY + gap
            if y + height > size.height - margin { y = r.minY - gap - height }
        }
        y = min(max(topLimit, y), max(topLimit, size.height - height - margin))
        x = min(max(margin, x), size.width - w - margin)
        return CGPoint(x: x, y: y)
    }

    @ViewBuilder
    private func chipPanel(in size: CGSize) -> some View {
        if isPortrait(size) {
            // Portrait: docked bottom tray so the page above stays visible.
            chipCard
                .frame(width: max(200, size.width - 32))
                .frame(width: size.width, height: size.height - 16, alignment: .bottom)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        } else {
            let origin = chipOrigin(in: size, height: Self.estimatedPanelHeight)
            chipCard
                .frame(width: Self.panelWidth)
                .offset(x: origin.x, y: origin.y)
                .transition(.opacity)
        }
    }

    private var modelName: String {
        AIModelName.display(controller.defaultTier) ?? AIL.a("Auto")
    }

    private var quotaExhausted: Bool { controller.quota?.isExhausted == true }

    private var chipCard: some View {
        let ranked = controller.rankedActions
        let recommended = controller.recommendedAction
        // Emphasis only: the recommended main action takes the fill; positions never change.
        let lead = recommended.flatMap { ranked.main.contains($0) ? $0 : nil } ?? ranked.main.first
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("AI").aiStamp()
                Text(quotaExhausted ? AIL.a("No new questions left today.")
                                    : AIActionRanking.headline(for: controller.reading))
                    .font(Theme.Font.footnote)
                    .foregroundStyle(quotaExhausted ? Theme.Colors.warning : Theme.Colors.textSecondary)
                    .lineLimit(1)
                    .animation(Theme.Motion.fade, value: controller.reading)
                Spacer(minLength: 8)
                AIEyebrow(text: modelName)
                if let left = controller.remainingQuestions {
                    AIHairline(vertical: true).frame(height: 14)
                    AIEyebrow(text: AIL.af("%lld left", left))
                        .foregroundStyle(left <= 5 ? Theme.Colors.warning : Theme.Colors.textTertiary)
                        .accessibilityIdentifier("aiTrayQuota")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            AIHairline()
            VStack(alignment: .leading, spacing: 12) {
                readingRow
                leadActions(ranked.main, lead: lead)
                    .disabled(quotaExhausted)
                    .animation(Theme.Motion.fade, value: lead)
                HStack(alignment: .center, spacing: 8) {
                    AIFlowLayout(spacing: 4) {
                        ForEach(Array(ranked.rest.enumerated()), id: \.element) { i, action in
                            stagger(i + 3) {
                                HStack(spacing: 4) {
                                    if i > 0 {
                                        Text("·").font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textTertiary)
                                    }
                                    Button { settled { controller.run(action) } } label: {
                                        // Colour-only emphasis (no weight change → no width change).
                                        Text(action.label)
                                            .font(Theme.Font.callout)
                                            .foregroundStyle(action == recommended && lead != recommended
                                                             ? AIStyle.line : Theme.Colors.textSecondary)
                                            .frame(minHeight: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(AIChipButtonStyle())
                                    .accessibilityIdentifier("aiChip-\(action.rawValue)")
                                }
                            }
                        }
                    }
                    .disabled(quotaExhausted)
                    Spacer(minLength: 4)
                    Toggle(isOn: $controller.tryFirst) {
                        Text(AIL.a("Don't show the answer right away"))
                            .font(Theme.Font.footnote)
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .multilineTextAlignment(.trailing)
                    }
                    .toggleStyle(.switch)
                    .tint(AIStyle.accent)
                    .fixedSize()
                    .accessibilityIdentifier("aiTryFirstToggle")
                }
                askField
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 14)
        }
        // floatingChrome look, but the shadow sits on a static shape so the animating chips
        // don't force shadow re-rasterization.
        .hairline(radius: Theme.Radius.card)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
            .fill(Theme.Colors.surfaceRaised)
            .elevation(.high))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .background(GeometryReader { g in
            Color.clear
                .onAppear { traySize = g.size }
                .onChange(of: g.size) { size in
                    if traySize != .zero && size != traySize { trayChanged() }
                    traySize = size
                }
        })
        .onChange(of: controller.reading) { _ in trayChanged() }
        .onChange(of: controller.recommendedAction) { _ in trayChanged() }
        .onChange(of: controller.chipsGeneration) { _ in fixingReading = false }
    }

    private func trayChanged() { trayChangedAt = Date() }

    /// Runs a tray tap unless the tray changed in the last `tapSettle` seconds.
    private func settled(_ action: () -> Void) {
        guard Date().timeIntervalSince(trayChangedAt) >= Self.tapSettle else { return }
        action()
    }

    /// "I READ: … · Fix" — what the pre-pass read, so a misreading is caught before answering.
    /// The row is reserved (two-line skeleton) from the moment the tray opens, so the reading
    /// landing ~1.5 s later never pushes the actions around; all states share the same height.
    @ViewBuilder
    private var readingRow: some View {
        let text = controller.readingOverride ?? controller.reading.map { AIMathText.readable($0.text) }
        if fixingReading {
            readingRowFrame {
                AIEyebrow(text: AIL.a("It says"))
                TextField(AIL.a("What does the selection say?"), text: $readingDraft)
                    .font(Theme.Font.callout)
                    .textFieldStyle(.plain)
                    .submitLabel(.done)
                    .onSubmit(commitReading)
                    .accessibilityIdentifier("aiReadingField")
                Button(action: commitReading) {
                    Text(AIL.a("Done"))
                        .font(Theme.Font.chip)
                        .foregroundStyle(AIStyle.line)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        } else if let text {
            readingRowFrame {
                AIEyebrow(text: AIL.a("I read"))
                Text(text)
                    .font(Theme.Font.callout)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity)
                fixButton(draft: text)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("aiReadingRow")
        } else if controller.readingRowReserved {
            readingRowFrame {
                AIEyebrow(text: AIL.a("I read"))
                // Same metrics as the real text (two reserved lines), drawn as two flat bars.
                Text(" ")
                    .font(Theme.Font.callout)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .leading) {
                        if controller.readingPending {
                            VStack(alignment: .leading, spacing: 8) {
                                Capsule().fill(Theme.Colors.rule).frame(height: 7)
                                Capsule().fill(Theme.Colors.rule).frame(height: 7).frame(maxWidth: 140)
                            }
                            .accessibilityHidden(true)
                        } else {
                            // The pre-pass failed: keep the row, invite a manual reading.
                            Text(AIL.a("What does the selection say?"))
                                .font(Theme.Font.callout)
                                .foregroundStyle(Theme.Colors.textTertiary)
                                .lineLimit(2)
                        }
                    }
                fixButton(draft: "")
            }
            .accessibilityIdentifier("aiReadingPending")
        }
    }

    /// Shared frame for every reading-row state (same padding and height).
    private func readingRowFrame<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 10) { content() }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .padding(.vertical, 4)
            .frame(minHeight: 52)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous).fill(Theme.Colors.surfaceSunken))
    }

    private func fixButton(draft: String) -> some View {
        Button {
            settled {
                readingDraft = draft
                fixingReading = true
            }
        } label: {
            Label(AIL.a("Fix"), systemImage: "pencil")
                .font(Theme.Font.chip)
                .foregroundStyle(Theme.Colors.textSecondary)
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("aiReadingFix")
    }

    private func commitReading() {
        controller.setReadingOverride(readingDraft)
        fixingReading = false
    }

    private func stagger<C: View>(_ i: Int, @ViewBuilder _ content: @escaping () -> C) -> some View {
        AIStaggeredChip(index: i, generation: controller.chipsGeneration, content: content)
    }

    private func leadButton(_ action: AIQuickAction, index: Int, lead: AIQuickAction?,
                            stretch: Bool = false) -> some View {
        let primary = action == lead
        return stagger(index) {
            Button {
                settled { controller.run(action) }
            } label: {
                AITrayButtonLabel(title: action.label, symbol: action.symbol,
                                  tier: primary ? .primary : .secondary, stretch: stretch)
            }
            .buttonStyle(AIChipButtonStyle(prominent: primary))
            .accessibilityIdentifier("aiChip-\(action.rawValue)")
        }
    }

    /// Three main actions in a fixed order on one row when it fits; `lead` gets the fill.
    private func leadActions(_ main: [AIQuickAction], lead: AIQuickAction?) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ForEach(Array(main.enumerated()), id: \.element) { i, a in leadButton(a, index: i, lead: lead) }
            }
            .fixedSize()
            VStack(alignment: .leading, spacing: 8) {
                if let first = main.first { leadButton(first, index: 0, lead: lead, stretch: true) }
                HStack(spacing: 8) {
                    ForEach(Array(main.dropFirst().enumerated()), id: \.element) { i, a in
                        leadButton(a, index: i + 1, lead: lead, stretch: true)
                    }
                }
            }
        }
    }

    private var askField: some View {
        HStack(spacing: 4) {
            TextField(AIL.a("Ask about this…"), text: $askText)
                .font(Theme.Font.callout)
                .textFieldStyle(.plain)
                .focused($askFocused)
                .submitLabel(.send)
                .onSubmit(sendAsk)
                .padding(.leading, 14)
                // The whole 46 pt box is the field (not just the ~20 pt text line).
                .frame(maxHeight: .infinity)
                .accessibilityIdentifier("aiAskField")
            AIMicButton(dictation: dictation, identifier: "aiAskMic", gate: controller.withConsent) { askText = $0 }
            AISendButton(enabled: !askText.trimmingCharacters(in: .whitespaces).isEmpty,
                         identifier: "aiAskSend", action: sendAsk)
                .padding(.trailing, 6)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
            .fill(Theme.Colors.bg)
            .onTapGesture { askFocused = true })
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
            .strokeBorder(Theme.Colors.rule, lineWidth: AIStyle.hairline))
    }

    private func sendAsk() {
        let q = askText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        dictation.stop()
        controller.withConsent {
            controller.run(.custom, question: q)
            askText = ""
        }
    }
}

/// Fades + scales a chip in, staggered by index.
private struct AIStaggeredChip<Content: View>: View {
    let index: Int
    let generation: Int
    @ViewBuilder var content: () -> Content
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        content()
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : 0.9)
            .onAppear { appear() }
            .onChange(of: generation) { _ in
                shown = false
                appear()
            }
    }

    private func appear() {
        let anim = reduceMotion ? Theme.Motion.fade : Theme.Motion.snappy
        withAnimation(anim.delay(Double(index) * Theme.Motion.chipStagger)) { shown = true }
    }
}

/// Solid AI-line dashed outline that follows the selection while the page scrolls,
/// breathing gently while the answer is being prepared.
struct AISelectionOutline: View {
    /// Light-mode Cobalt (Theme.Colors.ai light value): the PDF page is paper-white in both modes.
    static let cobalt = Color(hex: 0x2F3FD0)
    @ObservedObject var controller: AIController
    let selection: AISelection
    /// Overlay size (the visible area), to scan only the visible part of the page.
    var bounds: CGSize = .zero
    @ObservedObject var tracker: AIViewportTracker
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    @State private var scanDone = false

    init(controller: AIController, selection: AISelection, bounds: CGSize, tracker: AIViewportTracker) {
        self.controller = controller
        self.selection = selection
        self.bounds = bounds
        self.tracker = tracker
        self._status = ObservedObject(wrappedValue: controller.status)
    }

    @ObservedObject private var status: AIAnswerStatus

    var body: some View {
        let _ = tracker.version   // follow scroll/zoom only when the viewport actually moved
        // Animate only while breathing (thinking) or during the full-page scan; static otherwise.
        let animating = (status.phase == .thinking && !reduceMotion) || (selection.isFullPage && !scanDone)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !animating)) { ctx in
            if let r = controller.provider?.rectOnScreen(pageID: selection.pageID, region: selection.region) {
                let t = ctx.date.timeIntervalSinceReferenceDate
                let thinking = controller.phase == .thinking
                let breathe = thinking && !reduceMotion ? 0.55 + 0.45 * (0.5 + 0.5 * sin(t * 2 * .pi / 1.6)) : 1
                if selection.isFullPage {
                    fullPage(r, elapsed: ctx.date.timeIntervalSince(start), breathe: breathe)
                } else if let loop = screenLoop(screenRegion: r) {
                    freehand(loop: loop, box: r).opacity(breathe)
                } else {
                    rectOnly(r.insetBy(dx: -10, dy: -10)).opacity(breathe)
                }
            }
        }
        // The outline is pinned to the page: it follows the viewport tracker frame by frame and
        // never springs along with tray/answer animations (no sideways slide while they run).
        .transaction { $0.animation = nil }
        .onAppear {
            guard selection.isFullPage else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { scanDone = true }
        }
    }

    /// Maps the freehand outline (page coordinates) to screen using the region → screen mapping.
    private func screenLoop(screenRegion r: CGRect) -> [CGPoint]? {
        guard let pts = selection.outline, pts.count >= 3,
              selection.region.width > 0, selection.region.height > 0 else { return nil }
        let sx = r.width / selection.region.width, sy = r.height / selection.region.height
        return pts.map { CGPoint(x: r.minX + ($0.x - selection.region.minX) * sx,
                                 y: r.minY + ($0.y - selection.region.minY) * sy) }
    }

    private var stamp: some View { stampLabel(AIL.t("Selection")) }

    private func stampLabel(_ text: String) -> some View {
        HStack(spacing: 3) {
            Image("FlowNib")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 11, height: 11)
            Text(text)
        }
        .aiStamp()
        .fixedSize()
    }

    /// Whole page: a cobalt scan band sweeps down the visible page (~0.6 s, ease-in-out), then the
    /// page outline + FULL PAGE stamp fade in and stay. Reduce Motion: outline fades in only.
    @ViewBuilder
    private func fullPage(_ page: CGRect, elapsed: TimeInterval, breathe: Double) -> some View {
        let screen = CGRect(origin: .zero, size: bounds)
        let visible = bounds == .zero ? page : page.intersection(screen.insetBy(dx: 0, dy: 0))
        if !visible.isNull, visible.height > 1 {
            let scanDuration = 0.6
            let p = min(1, max(0, elapsed / scanDuration))
            let eased = p < 0.5 ? 2 * p * p : 1 - pow(-2 * p + 2, 2) / 2
            let outlineIn = reduceMotion ? min(1, elapsed / 0.3) : min(1, max(0, (elapsed - 0.4) / 0.3))
            let inset = page.insetBy(dx: -6, dy: -6)
            ZStack(alignment: .topLeading) {
                if !reduceMotion && p < 1 {
                    let band: CGFloat = min(120, visible.height * 0.18)
                    let y = visible.minY - band + (visible.height + band) * eased
                    LinearGradient(colors: [Self.cobalt.opacity(0), Self.cobalt.opacity(0.18), Self.cobalt.opacity(0)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(width: visible.width, height: band)
                        .offset(x: visible.minX, y: y)
                        .mask(alignment: .topLeading) {
                            Rectangle().frame(width: visible.width, height: visible.height)
                                .offset(x: visible.minX, y: visible.minY)
                        }
                        .opacity(p > 0.85 ? (1 - p) / 0.15 : 1)
                }
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Self.cobalt.opacity(0.03))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Self.cobalt, style: StrokeStyle(lineWidth: Theme.Line.aiOutline, dash: Theme.Line.aiDash)))
                    .frame(width: inset.width, height: inset.height)
                    .offset(x: inset.minX, y: inset.minY)
                    .opacity(outlineIn * breathe)
                // Stamp at the top-left of the visible part of the page, so it's always on screen.
                stampLabel(AIL.t("Full page"))
                    .offset(x: max(inset.minX, 0) + 8, y: max(inset.minY, visible.minY + EditorChrome.panelTop + 12) - 9)
                    .opacity(outlineIn)
            }
            .frame(width: max(bounds.width, 1), height: max(bounds.height, 1), alignment: .topLeading)
        }
    }

    /// The exact loop the student drew (main highlight) over the faint box that is actually sent.
    private func freehand(loop: [CGPoint], box: CGRect) -> some View {
        let path = Path { p in
            p.move(to: loop[0])
            for q in loop.dropFirst() { p.addLine(to: q) }
            p.closeSubpath()
        }
        let bounds = path.boundingRect
        return ZStack(alignment: .topLeading) {
            // What is sent to the AI: the bounding rectangle, faint gray.
            Rectangle()
                .fill(Theme.Colors.textTertiary.opacity(0.08))
                .overlay(Rectangle().strokeBorder(Theme.Colors.textTertiary.opacity(0.45), lineWidth: Theme.Line.rule))
                .frame(width: box.width, height: box.height)
                .offset(x: box.minX, y: box.minY)
            // Thin and translucent so text under the loop stays readable.
            path.fill(Self.cobalt.opacity(0.035))
            path.stroke(Self.cobalt.opacity(0.55), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            stamp.offset(x: bounds.minX + 8, y: bounds.minY - 9)
        }
    }

    private func rectOnly(_ rect: CGRect) -> some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Self.cobalt.opacity(0.045))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(Self.cobalt,
                            style: StrokeStyle(lineWidth: Theme.Line.aiOutline, dash: Theme.Line.aiDash))
            )
            .overlay(alignment: .topLeading) { stamp.offset(x: 8, y: -9) }
            .frame(width: rect.width, height: rect.height)
            .offset(x: rect.minX, y: rect.minY)
    }
}

/// Tracks the docked software keyboard (window coordinates = SwiftUI `.global`).
@MainActor
final class AIKeyboardObserver: ObservableObject {
    @Published private(set) var frame: CGRect = .null
    private var tokens: [NSObjectProtocol] = []

    init() {
        let nc = NotificationCenter.default
        tokens.append(nc.addObserver(forName: UIResponder.keyboardWillChangeFrameNotification,
                                     object: nil, queue: .main) { [weak self] note in
            let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
            MainActor.assumeIsolated { self?.update(end ?? .null) }
        })
        tokens.append(nc.addObserver(forName: UIResponder.keyboardWillHideNotification,
                                     object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update(.null) }
        })
    }

    deinit { tokens.forEach { NotificationCenter.default.removeObserver($0) } }

    private func update(_ screenRect: CGRect) {
        var r = screenRect
        if !r.isNull, let window = UIApplication.shared.connectedScenes
            .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first {
            r = window.convert(r, from: window.screen.coordinateSpace)
        }
        guard r != frame else { return }
        withAnimation(.easeOut(duration: 0.25)) { frame = r }
    }

    /// How much of `area` (global coordinates) a keyboard docked at its bottom covers. 0 for a
    /// hidden, floating or hardware-keyboard bar that doesn't reach the bottom edge.
    func overlap(with area: CGRect) -> CGFloat {
        guard !frame.isNull, frame.height > 0, frame.maxY >= area.maxY - 1, frame.minY < area.maxY else { return 0 }
        let h = area.maxY - frame.minY
        return h < area.height * 0.7 ? h : 0
    }
}

/// "Offline — drawing works; AI returns when you're back." Persistent while offline; shakes on nudge.
struct AIOfflineBanner: View {
    var nudge: Int
    var dismiss: () -> Void
    @State private var shake: CGFloat = 0

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
                .foregroundStyle(Theme.Colors.warning)
            Text(AIL.t("Offline — drawing works; AI returns when you're back."))
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(2)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(AIL.t("Close"))
            .accessibilityIdentifier("aiOfflineBannerClose")
        }
        .padding(.leading, 14)
        .padding(.trailing, 4)
        .frame(minHeight: 36)
        .background(Capsule().fill(Theme.Colors.surfaceRaised))
        .overlay(Capsule().strokeBorder(Theme.Colors.rule, lineWidth: AIStyle.hairline))
        .elevation(.low)
        .contentShape(Capsule())
        .onTapGesture(perform: dismiss)
        .modifier(AIShake(amount: shake))
        .onChange(of: nudge) { _ in
            withAnimation(.linear(duration: 0.3)) { shake += 1 }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiOfflineBanner")
    }
}

/// 3 × 6 pt horizontal shake.
struct AIShake: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 6 * sin(amount * .pi * 6), y: 0))
    }
}
