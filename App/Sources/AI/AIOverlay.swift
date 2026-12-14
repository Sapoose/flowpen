import SwiftUI

/// Full-size overlay placed by the editor on top of everything, in the same coordinate space as
/// `AIPageProvider.rectOnScreen`. Hosts the selection outline, quick-action chips, the answer
/// surface (side panel / bottom sheet / floating card), the offline banner and the history sheet.
/// It only takes touches where it draws something.
struct AIOverlay: View {
    @ObservedObject var controller: AIController

    @StateObject private var dictation = AIDictation()
    @State private var askExpanded = false
    @State private var askText = ""
    @FocusState private var askFocused: Bool

    init(controller: AIController) {
        self.controller = controller
    }

    var body: some View {
        GeometryReader { geo in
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

                if let sel = controller.selection, !sel.isFullPage,
                   controller.chipsVisible || controller.answerVisible {
                    AISelectionOutline(controller: controller, selection: sel)
                        .allowsHitTesting(false)
                }

                if controller.chipsVisible {
                    chipPanel(in: geo.size)
                        .transition(.opacity)
                }

                if controller.answerVisible {
                    AIAnswerContainer(controller: controller, size: geo.size)
                }

                if controller.isOffline {
                    AIOfflineBanner(nudge: controller.offlineNudge)
                        .frame(width: geo.size.width)
                        .padding(.top, Theme.Size.topBarHeight + 8)
                        .allowsHitTesting(false)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(Theme.Motion.smooth, value: controller.isOffline)
        }
        .sheet(isPresented: $controller.historyPresented) {
            AIHistoryView(controller: controller)
        }
        .onChange(of: controller.chipsVisible) { visible in
            if !visible {
                askExpanded = false
                askText = ""
                dictation.stop()
            }
        }
    }

    private func dismissChips() {
        dictation.stop()
        controller.dismissChips()
    }

    // MARK: Chips

    private static let panelWidth: CGFloat = 320

    private func chipOrigin(in size: CGSize, height: CGFloat) -> CGPoint {
        let w = Self.panelWidth
        let topLimit = Theme.Size.topBarHeight + 64
        guard let sel = controller.selection, let provider = controller.provider else {
            return CGPoint(x: (size.width - w) / 2, y: topLimit)
        }
        if sel.isFullPage {
            // Anchored under the toolbar, centered.
            return CGPoint(x: (size.width - w) / 2, y: topLimit)
        }
        guard let r = provider.rectOnScreen(pageID: sel.pageID, region: sel.region) else {
            return CGPoint(x: (size.width - w) / 2, y: topLimit)
        }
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
        let estimatedHeight: CGFloat = askExpanded ? 56 : 160
        let origin = chipOrigin(in: size, height: estimatedHeight)
        Group {
            if askExpanded {
                askField
            } else {
                AIFlowLayout(spacing: 8) {
                    ForEach(Array(AIQuickAction.allCases.enumerated()), id: \.element) { i, action in
                        AIStaggeredChip(index: i, generation: controller.chipsGeneration) {
                            Button {
                                if action == .custom {
                                    withAnimation(Theme.Motion.snappy) { askExpanded = true }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { askFocused = true }
                                } else {
                                    controller.run(action)
                                }
                            } label: {
                                AIChipLabel(title: action.label, symbol: action.symbol, prominent: i == 0)
                            }
                            .buttonStyle(AIChipButtonStyle(prominent: i == 0))
                            .accessibilityIdentifier("aiChip-\(action.rawValue)")
                        }
                    }
                }
                .frame(width: Self.panelWidth, alignment: .leading)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .offset(x: origin.x, y: origin.y)
    }

    private var askField: some View {
        HStack(spacing: 4) {
            TextField(AIL.t("Ask about this…"), text: $askText)
                .font(Theme.Font.callout)
                .textFieldStyle(.plain)
                .focused($askFocused)
                .submitLabel(.send)
                .onSubmit(sendAsk)
                .padding(.leading, 16)
                .accessibilityIdentifier("aiAskField")
            AIMicButton(dictation: dictation, identifier: "aiAskMic") { askText = $0 }
            Button(action: sendAsk) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(AIStyle.accent)
                    .opacity(askText.trimmingCharacters(in: .whitespaces).isEmpty ? 0.3 : 1)
            }
            .buttonStyle(.plain)
            .disabled(askText.trimmingCharacters(in: .whitespaces).isEmpty)
            .padding(.trailing, 7)
            .accessibilityLabel(AIL.t("Send"))
            .accessibilityIdentifier("aiAskSend")
        }
        .frame(width: 300, height: 42)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
            .fill(Theme.Colors.surfaceRaised))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
            .strokeBorder(Theme.Colors.rule, lineWidth: AIStyle.hairline))
        .elevation(.mid)
    }

    private func sendAsk() {
        let q = askText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        dictation.stop()
        controller.run(.custom, question: q)
        askText = ""
        askExpanded = false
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
    @ObservedObject var controller: AIController
    let selection: AISelection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: false)) { ctx in
            if let r = controller.provider?.rectOnScreen(pageID: selection.pageID, region: selection.region) {
                let t = ctx.date.timeIntervalSinceReferenceDate
                let thinking = controller.phase == .thinking
                let breathe = thinking && !reduceMotion ? 0.55 + 0.45 * (0.5 + 0.5 * sin(t * 2 * .pi / 1.6)) : 1
                let rect = r.insetBy(dx: -6, dy: -6)
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(AIStyle.accentSoft)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(AIStyle.line,
                                    style: StrokeStyle(lineWidth: Theme.Line.aiOutline, dash: Theme.Line.aiDash,
                                                       dashPhase: reduceMotion ? 0 : CGFloat(-t * 5)))
                    )
                    .frame(width: rect.width, height: rect.height)
                    .opacity(breathe)
                    .offset(x: rect.minX, y: rect.minY)
            }
        }
    }
}

/// "Offline — drawing works; AI returns when you're back." Persistent while offline; shakes on nudge.
struct AIOfflineBanner: View {
    var nudge: Int
    @State private var shake: CGFloat = 0

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
                .foregroundStyle(Theme.Colors.warning)
            Text(AIL.t("Offline — drawing works; AI returns when you're back."))
                .font(Theme.Font.footnote)
                .foregroundStyle(Theme.Colors.textPrimary)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .background(Capsule().fill(Theme.Colors.surfaceRaised))
        .overlay(Capsule().strokeBorder(Theme.Colors.rule, lineWidth: AIStyle.hairline))
        .elevation(.low)
        .modifier(AIShake(amount: shake))
        .onChange(of: nudge) { _ in
            withAnimation(.linear(duration: 0.3)) { shake += 1 }
        }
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
