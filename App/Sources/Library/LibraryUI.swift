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

// MARK: - Cover cache

enum CoverCache {
    private static let cache: NSCache<NSUUID, UIImage> = {
        let c = NSCache<NSUUID, UIImage>()
        c.countLimit = 400
        return c
    }()

    static func cached(_ id: UUID) -> UIImage? {
        cache.object(forKey: id as NSUUID)
    }

    static func invalidate(_ id: UUID) {
        cache.removeObject(forKey: id as NSUUID)
    }

    /// Decodes the cover JPEG off the main thread and caches it.
    static func load(id: UUID, url: URL) async -> UIImage? {
        if let hit = cached(id) { return hit }
        let image: UIImage? = await Task.detached(priority: .utility) {
            guard let raw = UIImage(contentsOfFile: url.path) else { return nil }
            return raw.preparingForDisplay() ?? raw
        }.value
        if let image { cache.setObject(image, forKey: id as NSUUID) }
        return image
    }
}

// MARK: - Tile cover

/// The 3:4 gradient cover: color, symbol, subtle first-page texture, page badge.
struct TileCover: View {
    let notebook: Notebook
    var showsBadge = true

    @State private var cover: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.tile, style: .continuous)
        GeometryReader { geo in
            ZStack {
                shape.fill(notebook.color.gradient)

                if let cover {
                    Image(uiImage: cover)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .opacity(0.2)
                        .blendMode(.softLight)
                        .transition(.opacity)
                }

                // top highlight
                LinearGradient(colors: [Color.white.opacity(0.18), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: geo.size.height * 0.4)
                    .frame(maxHeight: .infinity, alignment: .top)

                // spine
                LinearGradient(colors: [Color.black.opacity(0.14), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: 10)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: notebook.symbol)
                    .font(.system(size: geo.size.width * 0.32, weight: .light))
                    .foregroundStyle(.white.opacity(0.96))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 2)

                if showsBadge {
                    Text(String(localized: "\(notebook.pageCount) pp", table: "Library"))
                        .font(Theme.Font.caption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.22), in: Capsule())
                        .padding(10)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .elevation(.low)
        .task(id: notebook.id) {
            if let hit = CoverCache.cached(notebook.id) { cover = hit; return }
            let url = LibraryStore.shared.coverURL(for: notebook.id)
            let img = await CoverCache.load(id: notebook.id, url: url)
            withAnimation(Theme.Motion.fade) { cover = img }
        }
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

/// Primary capsule button ("Import PDF").
struct PrimaryCapsuleLabel: View {
    let key: LocalizedStringKey
    let systemImage: String
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage).font(.system(size: 14, weight: .semibold))
            L(key).font(Theme.Font.subhead)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .frame(height: 40)
        .background(Theme.Colors.accent, in: Capsule())
        .elevation(.low)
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
