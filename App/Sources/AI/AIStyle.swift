import SwiftUI

/// AI-surface styling built on Theme tokens. AI UI uses ONE solid accent (no gradients);
/// change the token in Theme and every AI surface follows.
enum AIStyle {
    /// Solid AI accent (chip icons, default chip fill, thinking dots, send buttons).
    static var accent: Color { Theme.Colors.ai }
    /// AI line-work (selection outline, outlined buttons, badge text) — brighter on dark.
    static var line: Color { Theme.Colors.aiLine }
    static var accentSoft: Color { Theme.Colors.aiSoft }
    /// Visible 1 pt separators.
    static let hairline: CGFloat = Theme.Line.rule
}

/// 1 pt separator line in the stroke color.
struct AIHairline: View {
    var vertical = false
    var body: some View {
        Rectangle()
            .fill(Theme.Colors.rule)
            .frame(width: vertical ? AIStyle.hairline : nil, height: vertical ? nil : AIStyle.hairline)
    }
}

extension View {
    /// Solid, grounded surface: fill + 1 pt stroke + calm shadow.
    func aiSurface(radius: CGFloat, fill: Color = Theme.Colors.surface, elevation level: Elevation = .low) -> some View {
        background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Theme.Colors.rule, lineWidth: AIStyle.hairline))
            .elevation(level)
    }
}

/// Crop thumbnail loaded asynchronously through the controller's thumbnail cache.
struct AIThumbnail: View {
    /// Not observed: rows must not re-render on unrelated controller changes.
    let controller: AIController
    let thread: AIThread
    let side: CGFloat
    let radius: CGFloat
    /// Changes when the crop becomes available, so a blank thumbnail retries.
    var version: Int = 0
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            // The crop is a piece of the (paper-white) page: show all of it, letterboxed on page
            // paper, so a wide selection reads as the region the student circled.
            if let image = image ?? controller.cropImage(for: thread) {
                Theme.Colors.solutionPaper
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFit()
                    .padding(side >= 48 ? 4 : 2)
            } else {
                Theme.Colors.surfaceSunken
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
            .strokeBorder(Theme.Colors.rule, lineWidth: AIStyle.hairline))
        .task(id: "\(thread.id.uuidString)-\(version)") {
            if image == nil { image = await controller.thumbnail(for: thread) }
        }
        .accessibilityHidden(true)
    }
}

/// 34×34 Cobalt send button (arrow.up), dimmed when disabled.
struct AISendButton: View {
    var enabled: Bool
    var identifier: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.up")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(Theme.Colors.onAi)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.Colors.ai))
                .opacity(enabled ? 1 : 0.3)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(AIL.a("Send"))
        .accessibilityIdentifier(identifier)
    }
}

/// Wrapping row layout used for chips.
struct AIFlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0 && x + sz.width > maxW { y += rowH + spacing; x = 0; rowH = 0 }
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, maxW), height: y + rowH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + sz.width > bounds.maxX { y += rowH + spacing; x = bounds.minX; rowH = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing
            rowH = max(rowH, sz.height)
        }
    }
}

/// Press feedback for chips: scale 0.96 + soft fill.
struct AIChipButtonStyle: ButtonStyle {
    var prominent = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed && prominent ? 0.85 : 1)
            .animation(Theme.Motion.snappy, value: configuration.isPressed)
    }
}

/// Chip: solid raised surface, 1 pt rule, AI icon. `prominent` = solid AI fill.
struct AIChipLabel: View {
    var title: String
    var symbol: String?
    var prominent = false

    var body: some View {
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(prominent ? Theme.Colors.onAi : AIStyle.accent)
            }
            Text(title)
                .font(Theme.Font.chip)
                .foregroundStyle(prominent ? Theme.Colors.onAi : Theme.Colors.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: Theme.Size.chipHeight)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
            .fill(prominent ? AIStyle.accent : Theme.Colors.surfaceRaised))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
            .strokeBorder(prominent ? AIStyle.accent : Theme.Colors.rule, lineWidth: AIStyle.hairline))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
    }
}

/// Quick-action tray buttons (DESIGN §8): the primary action is a solid Cobalt button, the next
/// two are tall outlined buttons, the rest are compact chips (`AIChipLabel`).
struct AITrayButtonLabel: View {
    enum Tier { case primary, secondary }
    var title: String
    var symbol: String
    var tier: Tier
    /// Fill the available width (narrow landscape tray).
    var stretch = false

    var body: some View {
        let primary = tier == .primary
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(primary ? Theme.Colors.onAi : AIStyle.line)
            // Width is always measured at the primary weight, so moving the emphasis between
            // buttons never changes their size or position.
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .hidden()
                .overlay {
                    Text(title)
                        .font(.system(size: 15, weight: primary ? .semibold : .medium))
                        .foregroundStyle(primary ? Theme.Colors.onAi : Theme.Colors.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
        .frame(maxWidth: stretch ? .infinity : nil)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            .fill(primary ? AIStyle.accent : Theme.Colors.surface))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
            .strokeBorder(primary ? AIStyle.accent : Theme.Colors.rule, lineWidth: AIStyle.hairline))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
    }
}

/// Outlined text button (Retry, OK): 1 pt rule, radius 8, 36 tall.
struct AIOutlinedButtonLabel: View {
    var title: String
    var symbol: String?
    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .semibold)) }
            Text(title).font(.system(size: 14, weight: .semibold))
        }
        .foregroundStyle(Theme.Colors.textPrimary)
        .padding(.horizontal, 12)
        .frame(height: 36)
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Small mono uppercase label (eyebrow).
struct AIEyebrow: View {
    var text: String
    var color: Color = Theme.Colors.textTertiary
    var body: some View {
        Text(text)
            .font(Theme.Font.eyebrow)
            .textCase(.uppercase)
            .tracking(0.8)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

/// Model-suggested follow-up question: soft AI fill, AI hairline, one line.
struct AISuggestionPill: View {
    var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkle")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(AIStyle.line)
            Text(text)
                .font(Theme.Font.chip)
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .frame(height: Theme.Size.chipHeight)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous).fill(AIStyle.accentSoft))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous)
            .strokeBorder(AIStyle.line.opacity(0.35), lineWidth: AIStyle.hairline))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.chip, style: .continuous))
    }
}
