import SwiftUI
import UIKit

// MARK: - Helpers

extension Color {
    /// Hex like 0x3B4FD8, optional alpha.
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
        static let canvas        = Color(light: Color(hex: 0xEFEDE8), dark: Color(hex: 0x121418))
        static let bg            = Color(light: Color(hex: 0xF7F6F2), dark: Color(hex: 0x0E1013))
        static let surface       = Color(light: Color(hex: 0xFFFFFF), dark: Color(hex: 0x1A1D23))
        static let surfaceRaised = Color(light: Color(hex: 0xFFFFFF), dark: Color(hex: 0x22262E))
        static let surfaceSunken = Color(light: Color(hex: 0xECEAE4), dark: Color(hex: 0x16181D))
        static let stroke        = Color(light: Color(hex: 0x1C1E24, alpha: 0.08), dark: Color(hex: 0xFFFFFF, alpha: 0.09))

        static let textPrimary   = Color(light: Color(hex: 0x1C1E24), dark: Color(hex: 0xF2F1EE))
        static let textSecondary = Color(light: Color(hex: 0x5E6270), dark: Color(hex: 0xA3A7B3))
        static let textTertiary  = Color(light: Color(hex: 0x9296A3), dark: Color(hex: 0x6C717E))

        static let accent        = Color(light: Color(hex: 0x3B4FD8), dark: Color(hex: 0x7D8CFF))
        static let accentSoft    = Color(light: Color(hex: 0x3B4FD8, alpha: 0.12), dark: Color(hex: 0x7D8CFF, alpha: 0.18))
        static let success       = Color(light: Color(hex: 0x2F9E6B), dark: Color(hex: 0x4CC38A))
        static let warning       = Color(light: Color(hex: 0xD98A1F), dark: Color(hex: 0xF2B04E))
        static let danger        = Color(light: Color(hex: 0xD64545), dark: Color(hex: 0xFF6B6B))
        static let pageShadow    = Color(light: Color.black.opacity(0.08), dark: Color.black.opacity(0.45))
        static let solutionPaper = Color(light: Color(hex: 0xFFFFFF), dark: Color(hex: 0xF5F4F0))

        // AI Flow
        static let flowViolet = Color(hex: 0x8B5CF6)
        static let flowBlue   = Color(hex: 0x3B82F6)
        static let flowCyan   = Color(hex: 0x22D3EE)
    }

    static let flowColors: [Color] = [Colors.flowViolet, Colors.flowBlue, Colors.flowCyan]
    static let flowGradient = LinearGradient(colors: flowColors,
                                             startPoint: .topLeading, endPoint: .bottomTrailing)
    static let flowAngular = AngularGradient(colors: flowColors + [Colors.flowViolet], center: .center)

    // MARK: Notebook tile colors
    enum TileColor: String, CaseIterable, Identifiable, Codable {
        case ink, lagoon, moss, sun, coral, rose, plum, slate
        var id: String { rawValue }

        private var hexes: (top: UInt32, bottom: UInt32, darkTop: UInt32, darkBottom: UInt32) {
            switch self {
            case .ink:    return (0x5A6CF0, 0x3B4FD8, 0x4A5AD0, 0x2F3FB0)
            case .lagoon: return (0x2CC5C0, 0x149A9B, 0x22A6A2, 0x0F7C7D)
            case .moss:   return (0x7CC36A, 0x4E9A4A, 0x66A657, 0x3D7C3A)
            case .sun:    return (0xFFC94D, 0xF2A516, 0xE0AE3A, 0xC98510)
            case .coral:  return (0xFF8A70, 0xEE5D4A, 0xE0705A, 0xC24A3A)
            case .rose:   return (0xF27BAA, 0xD9518A, 0xD06690, 0xB03F70)
            case .plum:   return (0xA780F0, 0x7E57D6, 0x8D69D6, 0x6646B4)
            case .slate:  return (0x8D95A6, 0x5F6778, 0x737B8C, 0x4A5262)
            }
        }
        var top: Color    { Color(light: Color(hex: hexes.top), dark: Color(hex: hexes.darkTop)) }
        var bottom: Color { Color(light: Color(hex: hexes.bottom), dark: Color(hex: hexes.darkBottom)) }
        var gradient: LinearGradient {
            LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom)
        }
    }

    static let tileSymbols: [String] = [
        "book.closed", "function", "atom", "flask", "leaf", "globe.europe.africa",
        "text.book.closed", "character.book.closed", "brain.head.profile", "chart.xyaxis.line",
        "building.columns", "music.note", "paintbrush.pointed", "laptopcomputer",
        "stethoscope", "scalemass", "pencil.and.ruler", "graduationcap"
    ]

    // MARK: Ink
    enum Ink {
        static let pens: [UIColor] = ([0x1C1E24, 0x2F54EB, 0xE5484D, 0x30A46C, 0x8E4EC6, 0xF76B15] as [UInt32])
            .map { UIColor(Color(hex: $0)) }
        static let penWidths: [CGFloat] = [1.5, 3, 5.5]
        static let highlighterAlpha: CGFloat = 0.35
        static let highlighters: [UIColor] = ([0xFFE45C, 0x7EF29A, 0x7CC8FF, 0xFF8FC7, 0xFFB35C] as [UInt32])
            .map { UIColor(Color(hex: $0)) }
        static let highlighterWidths: [CGFloat] = [14, 22, 32]
    }

    // MARK: Typography
    enum Font {
        static let display  = SwiftUI.Font.system(size: 34, weight: .bold, design: .rounded)
        static let title    = SwiftUI.Font.system(size: 22, weight: .semibold, design: .rounded)
        static let headline = SwiftUI.Font.system(.headline)
        static let body     = SwiftUI.Font.system(.body)
        static let callout  = SwiftUI.Font.system(.callout)
        static let subhead  = SwiftUI.Font.system(.subheadline, weight: .medium)
        static let footnote = SwiftUI.Font.system(.footnote)
        static let caption  = SwiftUI.Font.system(size: 12, weight: .semibold, design: .rounded)
        static let chip     = SwiftUI.Font.system(size: 13, weight: .medium, design: .rounded)
        static let mono     = SwiftUI.Font.system(.callout, design: .monospaced)
        static let number   = SwiftUI.Font.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit()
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
        static let pageGap: CGFloat = 16
    }

    // MARK: Radii
    enum Radius {
        static let page: CGFloat = 4
        static let chip: CGFloat = 10
        static let button: CGFloat = 12
        static let field: CGFloat = 12
        static let popover: CGFloat = 18
        static let tile: CGFloat = 20
        static let card: CGFloat = 22
        static let toolbar: CGFloat = 22
        static let panel: CGFloat = 24
    }

    // MARK: Sizes
    enum Size {
        static let hitTarget: CGFloat = 44
        static let toolHighlight: CGFloat = 36
        static let chipHeight: CGFloat = 32
        static let pagePillHeight: CGFloat = 32
        static let topBarHeight: CGFloat = 56
        static let panelWidthDefault: CGFloat = 420
        static let panelWidthRange: ClosedRange<CGFloat> = 380...460
        static let floatingCardWidth: CGFloat = 400
        static let marginMarker: CGFloat = 22
    }

    // MARK: Motion
    enum Motion {
        static let snappy  = Animation.spring(response: 0.28, dampingFraction: 0.86)
        static let smooth  = Animation.spring(response: 0.42, dampingFraction: 0.9)
        static let bouncy  = Animation.spring(response: 0.35, dampingFraction: 0.68)
        static let fade    = Animation.easeOut(duration: 0.18)
        static let flow    = Animation.linear(duration: 2.4).repeatForever(autoreverses: false)
        static let breathe = Animation.easeInOut(duration: 1.6).repeatForever(autoreverses: true)
        static let chipStagger: Double = 0.025
    }
}

// MARK: - Shadows

enum Elevation { case low, mid, high }

private struct ElevationModifier: ViewModifier {
    let level: Elevation
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let k: Double = scheme == .dark ? 2.5 : 1
        let (a1, r1, y1, a2, r2, y2): (Double, CGFloat, CGFloat, Double, CGFloat, CGFloat) = {
            switch level {
            case .low:  return (0.06, 2, 1, 0.06, 10, 4)
            case .mid:  return (0.08, 3, 1, 0.10, 20, 8)
            case .high: return (0.10, 4, 2, 0.16, 36, 16)
            }
        }()
        return content
            .shadow(color: .black.opacity(min(a1 * k, 1)), radius: r1, x: 0, y: y1)
            .shadow(color: .black.opacity(min(a2 * k, 1)), radius: r2, x: 0, y: y2)
    }
}

extension View {
    func elevation(_ level: Elevation) -> some View {
        modifier(ElevationModifier(level: level))
    }

    /// Hairline border matching a continuous rounded rect.
    func hairline(radius: CGFloat) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.Colors.stroke, lineWidth: 0.5)
        )
    }

    /// Standard floating chrome: material + hairline + mid shadow.
    func floatingChrome(radius: CGFloat = Theme.Radius.toolbar) -> some View {
        background(.regularMaterial,
                   in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .hairline(radius: radius)
            .elevation(.mid)
    }
}
