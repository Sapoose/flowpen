import SwiftUI
import UIKit

// MARK: - Localization helpers

/// `Text` from the Library string catalog.
func L(_ key: LocalizedStringKey) -> Text {
    Text(key, tableName: "Library")
}

/// Label whose title comes from the Library string catalog.
struct LLabel: View {
    let key: LocalizedStringKey
    let systemImage: String
    init(_ key: LocalizedStringKey, _ systemImage: String) {
        self.key = key
        self.systemImage = systemImage
    }
    var body: some View {
        Label(title: { L(key) }, icon: { Image(systemName: systemImage) })
    }
}

// MARK: - Zoom transition (iOS 18+, graceful on iOS 17)

extension View {
    @ViewBuilder
    func zoomSource(id: UUID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            self.matchedTransitionSource(id: id, in: namespace)
        } else {
            self
        }
    }

    @ViewBuilder
    func zoomDestination(id: UUID, in namespace: Namespace.ID) -> some View {
        if #available(iOS 18.0, *) {
            self.navigationTransition(.zoom(sourceID: id, in: namespace))
        } else {
            self
        }
    }
}

// MARK: - Relative dates

enum RelativeDate {
    private static let formatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        f.dateTimeStyle = .named
        return f
    }()

    static func string(for date: Date) -> String {
        if Date().timeIntervalSince(date) < 60 {
            return String(localized: "Just now", table: "Library")
        }
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: - Book-cloth cover

/// Flat cloth cover: darker spine band, inset blind-stamp frame, glyph, mono page count.
struct BookCover: View {
    let color: Theme.TileColor
    let symbol: String
    var pageCount: Int?

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3,
                                           bottomTrailingRadius: 6, topTrailingRadius: 6,
                                           style: .continuous)
        GeometryReader { geo in
            let w = geo.size.width
            let spine = w * 0.075
            let inset = w * 0.057
            ZStack(alignment: .topLeading) {
                color.fill
                color.spine.frame(width: spine)
                color.onFill.opacity(0.22).frame(width: 1).offset(x: spine - 1)

                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .strokeBorder(color.onFill.opacity(0.3), lineWidth: 1)
                    .overlay {
                        Image(systemName: symbol)
                            .font(.system(size: w * 0.195, weight: .light))
                            .foregroundStyle(color.onFill)
                            .offset(y: -geo.size.height * 0.04)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let pageCount {
                            VStack(alignment: .trailing, spacing: 6) {
                                Text(String(localized: "\(pageCount) pp", table: "Library"))
                                    .font(Theme.Font.eyebrow)
                                    .textCase(.uppercase)
                                    .tracking(0.8)
                                    .foregroundStyle(color.onFill.opacity(0.75))
                                Rectangle().fill(color.onFill.opacity(0.3)).frame(height: 1)
                            }
                            .padding(.horizontal, 10)
                            .padding(.bottom, 10)
                        }
                    }
                    .padding(.leading, spine + inset)
                    .padding(.trailing, inset)
                    .padding(.vertical, inset)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipShape(shape)
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .elevation(.low)
    }
}

/// Cover for a notebook.
struct TileCover: View {
    let notebook: Notebook
    var showsBadge = true

    var body: some View {
        BookCover(color: notebook.color, symbol: notebook.symbol,
                  pageCount: showsBadge ? notebook.pageCount : nil)
    }
}

// MARK: - Styles

struct TilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(Theme.Motion.snappy, value: configuration.isPressed)
    }
}

/// Primary ink button ("Import PDF").
struct PrimaryCapsuleLabel: View {
    let key: LocalizedStringKey
    let systemImage: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage).font(.system(size: 16, weight: .bold))
            L(key).font(Theme.Font.subhead)
        }
        .foregroundStyle(Theme.Colors.onAccent)
        .padding(.horizontal, 16)
        .frame(height: 42)
        .background(Theme.Colors.accent,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
    }
}

// MARK: - Share sheet

@MainActor
enum SharePresenter {
    static func present(url: URL) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first,
              var top = window.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let vc = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let pop = vc.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        top.present(vc, animated: true)
    }
}
