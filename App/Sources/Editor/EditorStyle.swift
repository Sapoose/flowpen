import SwiftUI
import UIKit

/// Editor-wide visual helpers built only from Theme tokens (single place to follow token changes).
enum EditorStyle {
    /// Solid AI accent (Cobalt) for AI tool icons, markers and AI highlights. No gradients.
    static var ai: Color { Theme.Colors.ai }
    static var aiUIColor: UIColor { UIColor(Theme.Colors.aiLine) }
    /// Soft AI background (active AI tool).
    static var aiSoft: Color { Theme.Colors.aiSoft }
    /// Editor-only canvas around the pages: a soft, flat grey (light) / mid graphite (dark), so the
    /// gaps between pages read as light separators rather than heavy dark bars when zoomed in.
    /// (The app-wide `Theme.Colors.canvas` is left unchanged.)
    static let canvas = Color(light: Color(hex: 0xE4E3E0), dark: Color(hex: 0x2A2A2D))
}

extension View {
    /// Grounded editor chrome: solid raised surface, crisp 1 pt rule, calm shadow (no blur material).
    func editorChrome(radius: CGFloat) -> some View {
        floatingChrome(radius: radius)
    }
}

/// Visible 1 pt separator line.
struct Hairline: View {
    var vertical = false
    var length: CGFloat? = nil
    var body: some View {
        Rectangle()
            .fill(Theme.Colors.rule)
            .frame(width: vertical ? Theme.Line.rule : length, height: vertical ? length : Theme.Line.rule)
    }
}

extension View {
    /// Slim bar chrome for the top row and the floating toolbar (Study Paper palette: paper-white
    /// in light mode, graphite in dark mode) with a crisp hairline. Opaque, so page text never
    /// shows through and dark preset inks stay legible.
    func editorBarChrome(radius: CGFloat) -> some View {
        background {
            RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.Colors.surfaceRaised)
        }
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule)
        )
        .elevation(.low)
    }
}
