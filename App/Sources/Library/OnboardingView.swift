import SwiftUI

/// One-time welcome: three full-screen cards (write · circle to ask · answer language), then
/// "Get started" offers New notebook / Import PDF. Persisted with `doneKey`; never shown under `-uitest`
/// (force it with `-onboarding`).
@MainActor
struct OnboardingView: View {
    enum Start { case newNotebook, importPDF }
    static let doneKey = "onboardingDone"

    /// nil = skipped / "Not now".
    let onFinish: (Start?) -> Void

    @State private var step = 0
    @State private var choosing = false
    @AppStorage(AIAnswerLanguage.storageKey) private var answerLanguage = AIAnswerLanguage.auto.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let stepCount = 3

    init(onFinish: @escaping (Start?) -> Void) {
        self.onFinish = onFinish
    }

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 760
            VStack(spacing: 0) {
                topBar
                TabView(selection: $step) {
                    ForEach(0..<stepCount, id: \.self) { i in
                        card(i, compact: compact)
                            .tag(i)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .animation(reduceMotion ? nil : Theme.Motion.smooth, value: step)
                bottomBar
            }
        }
        .background(Theme.Colors.bg.ignoresSafeArea())
        .onChange(of: step) { _, _ in
            if choosing { withAnimation(Theme.Motion.snappy) { choosing = false } }
        }
        .accessibilityIdentifier("onboarding")
    }

    // MARK: Chrome

    private var topBar: some View {
        HStack {
            Text("FlowPen")
                .font(Theme.Font.title)
                .foregroundStyle(Theme.Colors.textPrimary)
            Spacer()
            Button { onFinish(nil) } label: {
                L("Skip")
                    .font(Theme.Font.subhead)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityIdentifier("onboardingSkip")
        }
        .padding(.horizontal, Theme.Space.screenMargin)
        .padding(.top, Theme.Space.s)
    }

    private var bottomBar: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.Colors.rule).frame(height: Theme.Line.rule)
            HStack(spacing: Theme.Space.m) {
                progressRules
                Spacer(minLength: Theme.Space.m)
                if choosing {
                    Button { onFinish(nil) } label: {
                        L("Not now")
                            .font(Theme.Font.subhead)
                            .foregroundStyle(Theme.Colors.textSecondary)
                            .padding(.horizontal, 10)
                            .frame(height: 42)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("onboardingNotNow")
                    Button { onFinish(.importPDF) } label: {
                        SecondaryButtonLabel(key: "Import PDF", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(TilePressStyle())
                    .accessibilityIdentifier("onboardingImport")
                    Button { onFinish(.newNotebook) } label: {
                        PrimaryCapsuleLabel(key: "New notebook", systemImage: "square.and.pencil")
                    }
                    .buttonStyle(TilePressStyle())
                    .accessibilityIdentifier("onboardingNew")
                } else {
                    if step > 0 {
                        Button { go(step - 1) } label: {
                            L("Back")
                                .font(Theme.Font.subhead)
                                .foregroundStyle(Theme.Colors.textSecondary)
                                .padding(.horizontal, 10)
                                .frame(height: 42)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("onboardingBack")
                    }
                    if step < stepCount - 1 {
                        Button { go(step + 1) } label: {
                            PrimaryCapsuleLabel(key: "Next", systemImage: "arrow.right")
                        }
                        .buttonStyle(TilePressStyle())
                        .accessibilityIdentifier("onboardingNext")
                    } else {
                        Button {
                            withAnimation(Theme.Motion.snappy) { choosing = true }
                        } label: {
                            PrimaryCapsuleLabel(key: "Get started", systemImage: "checkmark")
                        }
                        .buttonStyle(TilePressStyle())
                        .accessibilityIdentifier("onboardingGetStarted")
                    }
                }
            }
            .padding(.horizontal, Theme.Space.screenMargin)
            .frame(height: 76)
        }
        .background(Theme.Colors.bg)
    }

    private var progressRules: some View {
        HStack(spacing: 6) {
            ForEach(0..<stepCount, id: \.self) { i in
                Rectangle()
                    .fill(i == step ? Theme.Colors.ruleStrong : Theme.Colors.rule)
                    .frame(width: i == step ? 28 : 14, height: 2)
            }
        }
        .animation(Theme.Motion.snappy, value: step)
        .accessibilityElement()
        .accessibilityLabel(Text(String(localized: "Step \(step + 1) of \(stepCount)", table: "Library")))
    }

    private func go(_ i: Int) {
        let target = min(max(0, i), stepCount - 1)
        if reduceMotion { step = target } else { withAnimation(Theme.Motion.smooth) { step = target } }
    }

    // MARK: Cards

    @ViewBuilder
    private func card(_ i: Int, compact: Bool) -> some View {
        switch i {
        case 0:
            cardLayout(number: "01", eyebrow: "Write", title: "Write right on the page",
                       text: "Open any PDF and write with Apple Pencil. Your finger scrolls and zooms; ink stays put.",
                       compact: compact) {
                WriteIllustration(active: step == 0, reduceMotion: reduceMotion)
            }
        case 1:
            cardLayout(number: "02", eyebrow: "Ask", title: "Circle it to ask",
                       text: "Pick the blue nib and draw a loop around a problem. The tutor explains it step by step, next to your page.",
                       compact: compact) {
                AskIllustration(active: step == 1, reduceMotion: reduceMotion)
            }
        default:
            cardLayout(number: "03", eyebrow: "Language", title: "Answers in your language",
                       text: "Choose the language the tutor answers in. You can change it any time in Settings.",
                       compact: compact) {
                LanguageIllustration(choice: AIAnswerLanguage(rawValue: answerLanguage) ?? .auto)
            } extra: {
                languagePicker
            }
        }
    }

    private func cardLayout<Art: View>(number: String, eyebrow: LocalizedStringKey,
                                       title: LocalizedStringKey, text: LocalizedStringKey,
                                       compact: Bool,
                                       @ViewBuilder art: () -> Art) -> some View {
        cardLayout(number: number, eyebrow: eyebrow, title: title, text: text, compact: compact,
                   art: art, extra: { EmptyView() })
    }

    private func cardLayout<Art: View, Extra: View>(number: String, eyebrow: LocalizedStringKey,
                                                    title: LocalizedStringKey, text: LocalizedStringKey,
                                                    compact: Bool,
                                                    @ViewBuilder art: () -> Art,
                                                    @ViewBuilder extra: () -> Extra) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: Theme.Space.l)
            art()
                .frame(width: compact ? 360 : 440, height: compact ? 270 : 330)
                .accessibilityHidden(true)
            Spacer(minLength: Theme.Space.xxl).frame(maxHeight: 56)
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                HStack(spacing: 8) {
                    Eyebrow(verbatim: number, color: Theme.Colors.textPrimary)
                    Rectangle().fill(Theme.Colors.ruleStrong).frame(width: 18, height: 1)
                    Eyebrow(eyebrow)
                }
                L(title)
                    .font(Theme.Font.display)
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                L(text)
                    .font(Theme.Font.body)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                extra()
                    .padding(.top, Theme.Space.s)
            }
            .frame(maxWidth: 460, alignment: .leading)
            Spacer(minLength: Theme.Space.l)
        }
        .padding(.horizontal, Theme.Space.screenMargin)
        .frame(maxWidth: .infinity)
    }

    private var languagePicker: some View {
        HStack(spacing: 0) {
            ForEach(AIAnswerLanguage.allCases) { lang in
                let selected = answerLanguage == lang.rawValue
                Button {
                    withAnimation(Theme.Motion.snappy) { answerLanguage = lang.rawValue }
                    UISelectionFeedbackGenerator().selectionChanged()
                } label: {
                    Text(lang.label)
                        .font(.system(size: 15, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Theme.Colors.onAccent : Theme.Colors.textPrimary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Theme.Colors.accent)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("onboardingLanguage-\(lang.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.Colors.surface,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.button + 1, style: .continuous))
        .hairline(radius: Theme.Radius.button + 1)
    }
}

// MARK: - Illustrations (drawn, flat, paper + ink; Cobalt only for the AI)

/// A sheet of paper with faint "printed" lines.
private struct PaperSheet<Content: View>: View {
    @ViewBuilder var content: () -> Content
    private let paper = Color(hex: 0xFFFEFA)

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Theme.Radius.page, style: .continuous)
                .fill(paper)
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.page, style: .continuous)
                    .strokeBorder(Theme.Colors.pageEdge, lineWidth: 1))
                .shadow(color: Theme.Colors.pageShadow, radius: 14, x: 0, y: 6)
            content()
        }
    }
}

/// Grey bars standing in for printed text.
private struct PrintedLines: View {
    var widths: [CGFloat]
    var spacing: CGFloat = 11
    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            ForEach(Array(widths.enumerated()), id: \.offset) { _, w in
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color(hex: 0x8C857A, alpha: 0.28))
                    .frame(width: w, height: 5)
            }
        }
    }
}

private struct WriteIllustration: View {
    let active: Bool
    let reduceMotion: Bool
    @State private var drawn: CGFloat = 0
    private let navy = Color(hex: 0x1F3478)
    private let highlight = Color(hex: 0xFFE15A, alpha: 0.45)

    var body: some View {
        PaperSheet {
            GeometryReader { g in
                let w = g.size.width, h = g.size.height
                ZStack(alignment: .topLeading) {
                    VStack(alignment: .leading, spacing: 18) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color(hex: 0x1B1915, alpha: 0.75))
                            .frame(width: w * 0.42, height: 9)
                        ZStack(alignment: .topLeading) {
                            // highlighter swipe behind the 2nd line
                            Rectangle().fill(highlight)
                                .frame(width: w * 0.5 * drawn, height: 13)
                                .offset(x: -4, y: 12)
                            PrintedLines(widths: [w * 0.74, w * 0.62, w * 0.7, w * 0.4])
                        }
                    }
                    .padding(.leading, w * 0.1)
                    .padding(.top, h * 0.12)

                    // handwritten "x² + 1" style scribble + underline
                    InkScribble()
                        .trim(from: 0, to: drawn)
                        .stroke(navy, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
                        .frame(width: w * 0.5, height: h * 0.2)
                        .offset(x: w * 0.12, y: h * 0.62)

                    Image(systemName: "applepencil")
                        .font(.system(size: 54, weight: .ultraLight))
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .rotationEffect(.degrees(-40))
                        .offset(x: w * 0.12 + w * 0.5 * drawn + 2, y: h * 0.55 - 30)
                }
            }
        }
        .onAppear { animate() }
        .onChange(of: active) { _, _ in animate() }
    }

    private func animate() {
        guard active else { return }
        if reduceMotion { drawn = 1; return }
        drawn = 0
        withAnimation(.easeInOut(duration: 1.6).delay(0.2)) { drawn = 1 }
    }
}

/// A loose handwritten loop + underline, normalised to its frame.
private struct InkScribble: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        let w = r.width, h = r.height
        // "x"
        p.move(to: CGPoint(x: 0.02 * w, y: 0.15 * h))
        p.addLine(to: CGPoint(x: 0.16 * w, y: 0.6 * h))
        p.move(to: CGPoint(x: 0.16 * w, y: 0.15 * h))
        p.addLine(to: CGPoint(x: 0.02 * w, y: 0.6 * h))
        // "²"
        p.move(to: CGPoint(x: 0.2 * w, y: 0.05 * h))
        p.addQuadCurve(to: CGPoint(x: 0.26 * w, y: 0.08 * h), control: CGPoint(x: 0.25 * w, y: -0.06 * h))
        p.addLine(to: CGPoint(x: 0.2 * w, y: 0.25 * h))
        p.addLine(to: CGPoint(x: 0.28 * w, y: 0.25 * h))
        // "+"
        p.move(to: CGPoint(x: 0.36 * w, y: 0.38 * h))
        p.addLine(to: CGPoint(x: 0.5 * w, y: 0.38 * h))
        p.move(to: CGPoint(x: 0.43 * w, y: 0.2 * h))
        p.addLine(to: CGPoint(x: 0.43 * w, y: 0.56 * h))
        // "1"
        p.move(to: CGPoint(x: 0.6 * w, y: 0.22 * h))
        p.addLine(to: CGPoint(x: 0.66 * w, y: 0.1 * h))
        p.addLine(to: CGPoint(x: 0.66 * w, y: 0.62 * h))
        // underline swoosh
        p.move(to: CGPoint(x: 0.0, y: 0.9 * h))
        p.addCurve(to: CGPoint(x: w, y: 0.82 * h),
                   control1: CGPoint(x: 0.35 * w, y: 1.0 * h),
                   control2: CGPoint(x: 0.7 * w, y: 0.78 * h))
        return p
    }
}

private struct AskIllustration: View {
    let active: Bool
    let reduceMotion: Bool
    @State private var drawn: CGFloat = 0
    @State private var cardShown = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack(alignment: .topLeading) {
                PaperSheet {
                    ZStack(alignment: .topLeading) {
                        VStack(alignment: .leading, spacing: 22) {
                            PrintedLines(widths: [w * 0.5, w * 0.36])
                            // the "problem" being circled
                            HStack(spacing: 8) {
                                Text(verbatim: "∫ x²  dx")
                                    .font(.system(size: 22, weight: .regular, design: .serif))
                                    .foregroundStyle(Color(hex: 0x1B1915))
                            }
                            PrintedLines(widths: [w * 0.46, w * 0.52, w * 0.3])
                        }
                        .padding(.leading, w * 0.08)
                        .padding(.top, h * 0.12)

                        // AI selection: dashed Cobalt outline drawn as a loop
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Theme.Colors.aiSoft.opacity(Double(drawn)))
                            .frame(width: w * 0.36, height: 50)
                            .offset(x: w * 0.055, y: h * 0.12 + 28)
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .trim(from: 0, to: drawn)
                            .stroke(Color(hex: 0x2F3FD0),
                                    style: StrokeStyle(lineWidth: Theme.Line.aiOutline, lineCap: .round,
                                                       dash: Theme.Line.aiDash))
                            .frame(width: w * 0.36, height: 50)
                            .offset(x: w * 0.055, y: h * 0.12 + 28)

                        Image("FlowNib")
                            .resizable()
                            .renderingMode(.template)
                            .scaledToFit()
                            .frame(width: 30, height: 30)
                            .foregroundStyle(Color(hex: 0x2F3FD0))
                            .offset(x: w * 0.055 + w * 0.36 - 8, y: h * 0.12 + 28 + 36)
                            .opacity(Double(drawn))
                    }
                }
                .frame(width: w * 0.66, height: h)

                // answer panel peeking in from the right
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Text(verbatim: "AI").aiStamp()
                        Text("Step by step", tableName: "Library")
                            .font(Theme.Font.serifHeadline)
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    ForEach(1...3, id: \.self) { n in
                        HStack(alignment: .top, spacing: 8) {
                            Text(String(format: "%02d", n))
                                .font(Theme.Font.stepNumber)
                                .foregroundStyle(Theme.Colors.aiLine)
                            PrintedLines(widths: [w * 0.22, w * (n == 2 ? 0.14 : 0.18)], spacing: 6)
                                .padding(.top, 4)
                        }
                    }
                }
                .padding(14)
                .frame(width: w * 0.44, alignment: .leading)
                .background(Theme.Colors.surface,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
                .hairline(radius: Theme.Radius.card)
                .elevation(.high)
                .offset(x: w * 0.56, y: h * 0.36)
                .opacity(cardShown ? 1 : 0)
                .offset(x: cardShown ? 0 : 16)
            }
        }
        .onAppear { animate() }
        .onChange(of: active) { _, _ in animate() }
    }

    private func animate() {
        guard active else { return }
        if reduceMotion { drawn = 1; cardShown = true; return }
        drawn = 0
        cardShown = false
        withAnimation(.easeInOut(duration: 1.1).delay(0.25)) { drawn = 1 }
        withAnimation(Theme.Motion.smooth.delay(1.35)) { cardShown = true }
    }
}

private struct LanguageIllustration: View {
    let choice: AIAnswerLanguage

    private var isTurkish: Bool {
        switch choice {
        case .tr: return true
        case .en: return false
        case .auto: return (Locale.preferredLanguages.first ?? "en").hasPrefix("tr")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(verbatim: "AI").aiStamp()
                Text(verbatim: isTurkish ? "TÜRKÇE" : "ENGLISH")
                    .font(Theme.Font.eyebrow)
                    .tracking(0.8)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(Theme.Colors.rule, lineWidth: 1))
                Spacer()
            }
            Text(verbatim: isTurkish ? "Adım adım" : "Step by step")
                .font(Theme.Font.title)
                .foregroundStyle(Theme.Colors.textPrimary)
            Rectangle().fill(Theme.Colors.ruleSoft).frame(height: 1)
            VStack(alignment: .leading, spacing: 10) {
                step("01", isTurkish ? "Kuvvet kuralını uygula: xⁿ → xⁿ⁺¹ ⁄ (n+1)."
                                    : "Apply the power rule: xⁿ → xⁿ⁺¹ ⁄ (n+1).")
                step("02", isTurkish ? "Böylece ∫ x² dx = x³ ⁄ 3 olur."
                                    : "So ∫ x² dx = x³ ⁄ 3.")
                step("03", isTurkish ? "Sabiti unutma: + C."
                                    : "Don't forget the constant: + C.")
            }
            .id(isTurkish)
            .transition(.opacity)
            Spacer(minLength: 0)
        }
        .padding(22)
        .background(Theme.Colors.surface,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .hairline(radius: Theme.Radius.card)
        .elevation(.mid)
        .animation(Theme.Motion.fade, value: isTurkish)
    }

    private func step(_ n: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(n).font(Theme.Font.stepNumber).foregroundStyle(Theme.Colors.aiLine)
            Text(text).font(Theme.Font.callout).foregroundStyle(Theme.Colors.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
