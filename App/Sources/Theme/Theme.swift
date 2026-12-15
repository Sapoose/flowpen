import SwiftUI
import UIKit

// FlowPen Theme v2 — "Study Paper".
// Warm paper, ink-black chrome, crisp opaque 1 pt rules, Fraunces (72pt Soft SemiBold) headings,
// and exactly one strong colour: Cobalt, reserved for AI. No gradients: the legacy
// gradient symbols (`flowGradient`, `flowAngular`, `TileColor.gradient`) are kept so
// existing call sites compile, but they now resolve to flat fills.

// MARK: - Helpers

extension Color {
    /// Hex like 0x2F3FD0, optional alpha.
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: alpha)
    }

    /// Dynamic light/dark color.
    init(light: Color, dark: Color) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(dark) : UIColor(light)
        })
    }
}

// MARK: - Theme

enum Theme {

    // MARK: Colors
    enum Colors {
        // Surfaces (warm paper in light, neutral graphite in dark)
        static let canvas        = Color(light: Color(hex: 0xEBE6DA), dark: Color(hex: 0x0B0B0C))
        static let bg            = Color(light: Color(hex: 0xF5F1E8), dark: Color(hex: 0x111112))
        static let surface       = Color(light: Color(hex: 0xFFFDF8), dark: Color(hex: 0x1A1A1C))
        static let surfaceRaised = Color(light: Color(hex: 0xFFFDF8), dark: Color(hex: 0x222225))
        static let surfaceSunken = Color(light: Color(hex: 0xEDE8DC), dark: Color(hex: 0x151517))

        // Rules — opaque so they render crisp. `stroke` is the legacy name of `rule`.
        static let rule          = Color(light: Color(hex: 0xD6CDBA), dark: Color(hex: 0x323236))
        static let stroke        = rule
        /// Faint rule inside groups (list rows within a card).
        static let ruleSoft      = Color(light: Color(hex: 0xE6DFD0), dark: Color(hex: 0x29292C))
        /// Editorial section rule (2 pt, above section headers) and strong outlines.
        static let ruleStrong    = Color(light: Color(hex: 0x1B1915), dark: Color(hex: 0xEDEAE3))

        // Text
        static let textPrimary   = Color(light: Color(hex: 0x1B1915), dark: Color(hex: 0xEDEAE3))
        static let textSecondary = Color(light: Color(hex: 0x57524A), dark: Color(hex: 0xA9A59D))
        static let textTertiary  = Color(light: Color(hex: 0x8C857A), dark: Color(hex: 0x75716A))
        /// Text/glyphs on `accent` fills (white in both modes, so legacy `.white` call sites stay legible).
        static let onAccent      = Color(hex: 0xFFFFFF)

        // UI accent is Ink (light) / Stone (dark): primary buttons, active tool, selection, links, tint.
        // Dark uses a mid stone rather than paper-white so white labels on accent fills keep contrast.
        static let accent        = Color(light: Color(hex: 0x1B1915), dark: Color(hex: 0x8A8478))
        static let accentSoft    = Color(light: Color(hex: 0x1B1915, alpha: 0.07), dark: Color(hex: 0xEDEAE3, alpha: 0.10))

        // AI — Cobalt. The only saturated colour in the chrome. Never used for non‑AI UI.
        /// Fills, chip icons, stamps. White text on it passes in both modes.
        static let ai            = Color(light: Color(hex: 0x2F3FD0), dark: Color(hex: 0x5E6CF2))
        /// Line-work on dark backgrounds (selection outline, graph line, AI text links). Light == `ai`.
        static let aiLine        = Color(light: Color(hex: 0x2F3FD0), dark: Color(hex: 0x8F9BFF))
        static let aiSoft        = Color(light: Color(hex: 0x2F3FD0, alpha: 0.07), dark: Color(hex: 0x8F9BFF, alpha: 0.14))
        /// Text/glyphs on an `ai` fill.
        static let onAi          = Color(hex: 0xFFFFFF)
        /// Second stop of the only allowed gradient (lasso stroke shimmer while drawing).
        static let aiShimmer     = Color(light: Color(hex: 0x7483FF), dark: Color(hex: 0xC4CBFF))

        // Status
        static let success       = Color(light: Color(hex: 0x2E7D4F), dark: Color(hex: 0x5FC48A))
        static let warning       = Color(light: Color(hex: 0xB7761C), dark: Color(hex: 0xE8A94A))
        static let danger        = Color(light: Color(hex: 0xC2412D), dark: Color(hex: 0xF07A64))

        static let pageShadow    = Color(light: Color(hex: 0x3A2E18, alpha: 0.10), dark: Color.black.opacity(0.55))
        /// PDF page edge (1 pt) — pages are outlined, not floated.
        static let pageEdge      = Color(light: Color(hex: 0xCFC6B3), dark: Color(hex: 0x000000))
        static let solutionPaper = Color(light: Color(hex: 0xFFFEFA), dark: Color(hex: 0xEEEAE1))

        // Legacy AI "Flow" names — now all Cobalt (flat), kept for source compatibility.
        static let flowViolet = ai
        static let flowBlue   = ai
        static let flowCyan   = ai
    }

    /// Legacy: all stops are Cobalt, so anything filled with these renders solid.
    static let flowColors: [Color] = [Colors.flowViolet, Colors.flowBlue, Colors.flowCyan]
    /// Legacy: effectively a solid Cobalt fill.
    static let flowGradient = LinearGradient(colors: flowColors,
                                             startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Legacy: effectively a solid Cobalt fill.
    static let flowAngular = AngularGradient(colors: flowColors + [Colors.flowViolet], center: .center)
    /// The ONLY real gradient in the app: AI lasso stroke shimmer while it is being drawn.
    static let aiShimmerColors: [Color] = [Colors.ai, Colors.aiShimmer, Colors.ai]

    // MARK: Notebook tile colors (flat book-cloth fills)
    enum TileColor: String, CaseIterable, Identifiable, Codable {
        case ink, lagoon, moss, sun, coral, rose, plum, slate
        var id: String { rawValue }

        private var hexes: (fill: UInt32, spine: UInt32, darkFill: UInt32, darkSpine: UInt32) {
            switch self {
            case .ink:    return (0x2D3A73, 0x232E5C, 0x35437F, 0x2A3566)
            case .lagoon: return (0x1E6461, 0x17504D, 0x267370, 0x1D5B59)
            case .moss:   return (0x56683A, 0x45542E, 0x627646, 0x4E5E38)
            case .sun:    return (0xC8902C, 0xA87724, 0xC8922E, 0xA67826)
            case .coral:  return (0xB5533A, 0x95432F, 0xBD5D44, 0x9C4B36)
            case .rose:   return (0xA44D6B, 0x873F58, 0xAE5976, 0x90485F)
            case .plum:   return (0x563E73, 0x45315D, 0x634A82, 0x503B69)
            case .slate:  return (0x4A525E, 0x3B424C, 0x57606C, 0x464D57)
            }
        }
        /// Flat cover fill.
        var fill: Color  { Color(light: Color(hex: hexes.fill), dark: Color(hex: hexes.darkFill)) }
        /// Darker spine band / pressed state.
        var spine: Color { Color(light: Color(hex: hexes.spine), dark: Color(hex: hexes.darkSpine)) }
        /// Legacy: equals `fill`.
        var top: Color    { fill }
        /// Legacy: equals `fill`.
        var bottom: Color { fill }
        /// Legacy: a flat fill (top == bottom).
        var gradient: LinearGradient {
            LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
        }
        /// Glyph / blind-stamp colour on the cover.
        var onFill: Color { Color(hex: 0xF5F1E8) }
    }

    static let tileSymbols: [String] = [
        "book.closed", "function", "atom", "flask", "leaf", "globe.europe.africa",
        "text.book.closed", "character.book.closed", "brain.head.profile", "chart.xyaxis.line",
        "building.columns", "music.note", "paintbrush.pointed", "laptopcomputer",
        "stethoscope", "scalemass", "pencil.and.ruler", "graduationcap"
    ]

    // MARK: Ink
    enum Ink {
        // Black, Navy ballpoint, Red, Green, Purple, Orange. Navy is deliberately darker
        // than AI Cobalt so student ink never reads as AI.
        static let pens: [UIColor] = ([0x1B1915, 0x1F3478, 0xD03B2F, 0x2C7A4B, 0x6E3A96, 0xE0661C] as [UInt32])
            .map { UIColor(Color(hex: $0)) }
        static let penWidths: [CGFloat] = [1.5, 3, 5.5]
        static let highlighterAlpha: CGFloat = 0.35
        static let highlighters: [UIColor] = ([0xFFE15A, 0x9BE59A, 0x8FCBF5, 0xF7A1C8, 0xFFB866] as [UInt32])
            .map { UIColor(Color(hex: $0)) }
        static let highlighterWidths: [CGFloat] = [14, 22, 32]
    }

    // MARK: Typography
    // Headings: Fraunces 72pt Soft SemiBold (bundled, SIL OFL, App/Resources/Fonts). Reading & UI: SF Pro.
    // Labels/numbers: SF Mono. Fraunces is registered via UIAppFonts; if it is missing, `.custom` falls back
    // to the system font at the same size.
    enum Font {
        /// PostScript name of the bundled brand face.
        static let brandName = "Fraunces72ptSoft-SemiBold"
        /// Brand heading face at any size (Dynamic Type scales it relative to `style`).
        static func brand(_ size: CGFloat, relativeTo style: SwiftUI.Font.TextStyle = .title) -> SwiftUI.Font {
            SwiftUI.Font.custom(brandName, size: size, relativeTo: style)
        }
        /// Library title "Kütüphane" (44; apply `.tracking(-0.6)`).
        static let largeTitle = brand(44, relativeTo: .largeTitle)
        static let display  = brand(34, relativeTo: .largeTitle)
        static let title    = brand(22, relativeTo: .title2)
        static let headline = SwiftUI.Font.system(.headline)
        static let body     = SwiftUI.Font.system(.body)
        static let callout  = SwiftUI.Font.system(.callout)
        static let subhead  = SwiftUI.Font.system(.subheadline, weight: .semibold)
        static let footnote = SwiftUI.Font.system(.footnote)
        static let caption  = SwiftUI.Font.system(size: 12, weight: .semibold)
        static let chip     = SwiftUI.Font.system(size: 14, weight: .medium)
        static let mono     = SwiftUI.Font.system(.callout, design: .monospaced)
        static let number   = SwiftUI.Font.system(size: 14, weight: .medium, design: .monospaced)
        /// Uppercase label (apply `.textCase(.uppercase)` + `.tracking(0.8)`): eyebrows, AI stamp, model tag.
        static let eyebrow  = SwiftUI.Font.system(size: 11, weight: .medium, design: .monospaced)
        /// Serif lede / answer titles.
        static let serifHeadline = brand(19, relativeTo: .headline)
        /// Step numerals in answers ("01").
        static let stepNumber = SwiftUI.Font.system(size: 13, weight: .semibold, design: .monospaced)
    }

    // MARK: Spacing
    enum Space {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 24
        static let xxxl: CGFloat = 32
        static let huge: CGFloat = 48
        static let screenMargin: CGFloat = 24
        static let gridGutter: CGFloat = 20
        static let pageGap: CGFloat = 20
    }

    // MARK: Radii (tighter, more grounded)
    enum Radius {
        static let page: CGFloat = 2
        static let chip: CGFloat = 8
        static let button: CGFloat = 10
        static let field: CGFloat = 10
        static let popover: CGFloat = 14
        static let tile: CGFloat = 6
        static let card: CGFloat = 14
        static let toolbar: CGFloat = 14
        static let panel: CGFloat = 16
        static let sheet: CGFloat = 18
        static let stamp: CGFloat = 3
    }

    // MARK: Line widths
    enum Line {
        /// Every border and separator.
        static let rule: CGFloat = 1
        /// Section rule above editorial headers.
        static let section: CGFloat = 2
        /// AI selection outline.
        static let aiOutline: CGFloat = 1.5
        static let aiDash: [CGFloat] = [6, 4]
    }

    // MARK: Sizes
    enum Size {
        static let hitTarget: CGFloat = 44
        static let toolHighlight: CGFloat = 36
        static let chipHeight: CGFloat = 34
        static let pagePillHeight: CGFloat = 30
        static let topBarHeight: CGFloat = 52
        static let panelWidthDefault: CGFloat = 420
        static let panelWidthRange: ClosedRange<CGFloat> = 380...460
        static let floatingCardWidth: CGFloat = 400
        static let marginMarker: CGFloat = 22
        /// Portrait answer sheet detents (fraction of height).
        static let sheetDetentMedium: CGFloat = 0.45
        static let sheetDetentLarge: CGFloat = 0.85
    }

    // MARK: Motion
    enum Motion {
        static let snappy  = Animation.spring(response: 0.28, dampingFraction: 0.88)
        static let smooth  = Animation.spring(response: 0.42, dampingFraction: 0.92)
        static let bouncy  = Animation.spring(response: 0.32, dampingFraction: 0.78)
        static let fade    = Animation.easeOut(duration: 0.18)
        /// Dash-phase march of the AI outline and lasso shimmer phase.
        static let flow    = Animation.linear(duration: 2.4).repeatForever(autoreverses: false)
        static let breathe = Animation.easeInOut(duration: 1.6).repeatForever(autoreverses: true)
        static let chipStagger: Double = 0.025
    }
}

// MARK: - Shadows (calm; borders do the separating)

enum Elevation { case low, mid, high }

private struct ElevationModifier: ViewModifier {
    let level: Elevation
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let (a1, r1, y1, a2, r2, y2): (Double, CGFloat, CGFloat, Double, CGFloat, CGFloat) = {
            switch level {
            case .low:  return (0.05, 0.5, 1, 0.00, 0, 0)
            case .mid:  return (0.06, 0.5, 1, 0.07, 12, 4)
            case .high: return (0.07, 1, 1, 0.12, 28, 12)
            }
        }()
        let k: Double = dark ? 3 : 1
        let tint = dark ? Color.black : Color(hex: 0x3A2E18)
        return content
            .shadow(color: tint.opacity(min(a1 * k, 1)), radius: r1, x: 0, y: y1)
            .shadow(color: tint.opacity(min(a2 * k, 1)), radius: r2, x: 0, y: y2)
    }
}

extension View {
    func elevation(_ level: Elevation) -> some View {
        modifier(ElevationModifier(level: level))
    }

    /// Crisp 1 pt rule border matching a continuous rounded rect.
    func hairline(radius: CGFloat) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule)
        )
    }

    /// Standard floating chrome: solid raised surface + crisp 1 pt rule + calm shadow. No blur material.
    func floatingChrome(radius: CGFloat = Theme.Radius.toolbar) -> some View {
        background(Theme.Colors.surfaceRaised,
                   in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .hairline(radius: radius)
            .elevation(.mid)
    }

    /// Solid separator line (use instead of `Divider()` for visible rules).
    func ruleBelow(_ color: Color = Theme.Colors.rule) -> some View {
        overlay(alignment: .bottom) { Rectangle().fill(color).frame(height: Theme.Line.rule) }
    }

    /// Small mono "AI" stamp / label style: Cobalt fill, white mono uppercase.
    func aiStamp() -> some View {
        self.font(Theme.Font.eyebrow)
            .textCase(.uppercase)
            .tracking(0.8)
            .foregroundStyle(Theme.Colors.onAi)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(Theme.Colors.ai,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.stamp, style: .continuous))
    }
}
