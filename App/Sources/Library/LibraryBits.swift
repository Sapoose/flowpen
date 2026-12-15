import SwiftUI
import UIKit

// MARK: - Filters

enum LibraryFilter: Hashable {
    case all, recent, favorites, unfiled, trash, folder(String)
}

// MARK: - Drag payload (selected notebooks dragged onto a subject)

enum NotebookDrag {
    private static let prefix = "flowpen-notebooks:"
    static func payload(_ ids: [UUID]) -> String {
        prefix + ids.map(\.uuidString).joined(separator: ",")
    }
    static func ids(from strings: [String]) -> [UUID] {
        strings.flatMap { s -> [UUID] in
            guard s.hasPrefix(prefix) else { return [] }
            return s.dropFirst(prefix.count).split(separator: ",").compactMap { UUID(uuidString: String($0)) }
        }
    }
}

// MARK: - Subject colours (stored next to the subject name; falls back to its notebooks' colour)

enum FolderColors {
    static let key = "folderColors"

    static func decode(_ raw: String) -> [String: String] {
        guard let data = raw.data(using: .utf8),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return dict
    }

    static func encode(_ dict: [String: String]) -> String {
        guard let data = try? JSONEncoder().encode(dict), let s = String(data: data, encoding: .utf8) else { return "" }
        return s
    }
}

// MARK: - Banners (replace centered alerts)

enum BannerAction {
    case undoTrash([UUID])
    case undoImport([UUID])
    case open(UUID)
    case toggleDetail
}

struct LibraryBanner: Identifiable {
    let id = UUID()
    var icon: String
    var text: String
    var detail: String? = nil
    var isError = false
    /// (title, action)
    var actions: [(String, BannerAction)] = []
    var persistent = false
}

struct BannerView: View {
    let banner: LibraryBanner
    let expanded: Bool
    let onAction: (BannerAction) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: banner.icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(banner.isError ? Theme.Colors.danger : Theme.Colors.textPrimary)
                Text(banner.text)
                    .font(Theme.Font.footnote.weight(.medium))
                    .foregroundStyle(Theme.Colors.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 6)
                if banner.detail != nil {
                    Button { onAction(.toggleDetail) } label: {
                        L(expanded ? "Hide" : "Details")
                            .font(Theme.Font.footnote.weight(.semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .underline()
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("bannerDetails")
                }
                ForEach(Array(banner.actions.enumerated()), id: \.offset) { _, a in
                    Button { onAction(a.1) } label: {
                        Text(a.0)
                            .font(Theme.Font.footnote.weight(.semibold))
                            .foregroundStyle(Theme.Colors.textPrimary)
                            .underline()
                            .frame(minHeight: 32)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("bannerAction")
                }
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.Colors.textTertiary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Dismiss", tableName: "Library"))
            }
            if expanded, let detail = banner.detail {
                Text(detail)
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 25)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .frame(maxWidth: 560)
        .background(Theme.Colors.surfaceRaised,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .hairline(radius: 12)
        .elevation(.mid)
        .padding(.horizontal, Theme.Space.l)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("libraryBanner")
    }
}

// MARK: - Paper previews

/// Draws a paper template (see `PaperStyle`) scaled from a 595 pt wide page onto the given size.
struct PaperPreview: View {
    let style: PaperStyle
    var showsPaper = true

    var body: some View {
        Canvas { ctx, size in
            if showsPaper { ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(hex: 0xFFFEFA))) }
            let k = size.width / 595
            let rule = Color(hex: 0xD6CDBA)
            let strong = Color(hex: 0xB9B09C)
            func hline(_ y: CGFloat, from x0: CGFloat = 0, to x1: CGFloat? = nil, color: Color, width: CGFloat) {
                var p = Path()
                p.move(to: CGPoint(x: x0, y: y)); p.addLine(to: CGPoint(x: x1 ?? size.width, y: y))
                ctx.stroke(p, with: .color(color), lineWidth: width)
            }
            func vline(_ x: CGFloat, from y0: CGFloat = 0, to y1: CGFloat? = nil, color: Color, width: CGFloat) {
                var p = Path()
                p.move(to: CGPoint(x: x, y: y0)); p.addLine(to: CGPoint(x: x, y: y1 ?? size.height))
                ctx.stroke(p, with: .color(color), lineWidth: width)
            }
            let w = max(0.6, k)
            switch style {
            case .blank:
                break
            case .lined:
                var y = 84 * k
                while y < size.height { hline(y, from: 36 * k, to: size.width - 36 * k, color: rule, width: w); y += 28 * k }
            case .grid:
                var y: CGFloat = 0
                while y < size.height { hline(y, color: rule, width: w); y += 28 * k }
                var x: CGFloat = 0
                while x < size.width { vline(x, color: rule, width: w); x += 28 * k }
            case .dotted:
                var y = 28 * k
                while y < size.height {
                    var x = 28 * k
                    while x < size.width {
                        let r = max(0.7, 0.8 * k * 2)
                        ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(strong))
                        x += 28 * k
                    }
                    y += 28 * k
                }
            case .cornell:
                var y = 84 * k
                while y < size.height - 168 * k { hline(y, from: 36 * k, to: size.width - 36 * k, color: rule, width: w); y += 28 * k }
                hline(56 * k, color: strong, width: w)
                vline(size.width * 0.28, from: 56 * k, to: size.height - 168 * k, color: strong, width: w)
                hline(size.height - 168 * k, color: strong, width: max(1, 1.5 * k))
            case .graph:
                var y: CGFloat = 0, i = 0
                while y < size.height { hline(y, color: i % 5 == 0 ? Color(hex: 0xC9BFAA) : rule, width: i % 5 == 0 ? w : w * 0.6); y += 14 * k; i += 1 }
                var x: CGFloat = 0; i = 0
                while x < size.width { vline(x, color: i % 5 == 0 ? Color(hex: 0xC9BFAA) : rule, width: i % 5 == 0 ? w : w * 0.6); x += 14 * k; i += 1 }
            }
        }
    }
}

extension PaperStyle {
    var title: LocalizedStringKey {
        switch self {
        case .blank: return "Blank"
        case .lined: return "Lined"
        case .grid: return "Grid"
        case .dotted: return "Dotted"
        case .cornell: return "Cornell"
        case .graph: return "Graph"
        }
    }
}

// MARK: - Notebook colour helpers

extension Theme.TileColor {
    /// Stable default colour for a new notebook name.
    static func defaultFor(_ name: String) -> Theme.TileColor {
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return allCases[sum % allCases.count]
    }
}

// MARK: - Primary button colours (dark mode: paper-white fill, ink text)

enum LibraryColors {
    static let primaryFill = Color(light: Color(hex: 0x1B1915), dark: Color(hex: 0xEDEAE3))
    static let onPrimary = Color(light: Color(hex: 0xFFFFFF), dark: Color(hex: 0x111112))
}
