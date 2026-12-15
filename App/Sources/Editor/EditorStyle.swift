import SwiftUI
import UIKit

/// Editor-wide visual helpers built only from Theme tokens (single place to follow token changes).
enum EditorStyle {
    /// Solid AI accent (Cobalt) for AI tool icons, markers and AI highlights. No gradients.
    static var ai: Color { Theme.Colors.ai }
    static var aiUIColor: UIColor { UIColor(Theme.Colors.aiLine) }
    /// Soft AI background (active AI tool).
    static var aiSoft: Color { Theme.Colors.aiSoft }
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
    /// Slim translucent bar chrome for the top row (Study Paper palette: paper-white translucent
    /// in light mode, graphite translucent in dark mode) with a crisp hairline.
    func editorBarChrome(radius: CGFloat) -> some View {
        background {
            ZStack {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Theme.Colors.surface.opacity(0.6))
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule)
        )
        .elevation(.low)
    }
}
