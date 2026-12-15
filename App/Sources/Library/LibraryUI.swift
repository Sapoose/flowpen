import SwiftUI
import UIKit
import PDFKit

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

// MARK: - First-page cache

enum CoverCache {
    private static let cache: NSCache<NSUUID, UIImage> = {
        let c = NSCache<NSUUID, UIImage>()
        c.countLimit = 300
        return c
    }()

    static func cached(_ id: UUID) -> UIImage? { cache.object(forKey: id as NSUUID) }
    static func invalidate(_ id: UUID) { cache.removeObject(forKey: id as NSUUID) }

    /// Loads cover.jpg off the main thread; regenerates it at ~600 px tall from the PDF when it is smaller.
    static func load(id: UUID, coverURL: URL, pdfURL: URL) async -> UIImage? {
        if let hit = cached(id) { return hit }
        let image: UIImage? = await Task.detached(priority: .utility) {
            var img = UIImage(contentsOfFile: coverURL.path)
            let pixelHeight = (img?.size.height ?? 0) * (img?.scale ?? 1)
            if img == nil || pixelHeight < 500 {
                if let page = PDFDocument(url: pdfURL)?.page(at: 0) {
                    let fresh = page.thumbnail(of: CGSize(width: 450, height: 600), for: .cropBox)
                    try? fresh.jpegData(compressionQuality: 0.85)?.write(to: coverURL, options: .atomic)
                    img = fresh
                }
            }
            return img?.preparingForDisplay() ?? img
        }.value
        if let image { cache.setObject(image, forKey: id as NSUUID) }
        return image
    }
}

// MARK: - First-page tile

/// First page on paper, 1 pt rule border, cloth-colour spine band, symbol badge, mono page-count label.
struct PageCover: View {
    let notebook: Notebook
    var showsBadge = true

    @State private var page: UIImage?
    @State private var isBlank = false

    private let paper = Color(hex: 0xFFFEFA)

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3,
                                           bottomTrailingRadius: 5, topTrailingRadius: 5,
                                           style: .continuous)
        GeometryReader { geo in
            let spine = max(8, geo.size.width * 0.056)
            ZStack(alignment: .topLeading) {
                paper
                if isBlank {
                    Canvas { ctx, size in
                        let step = max(10, size.width * 0.075)
                        var y = step
                        while y < size.height {
                            var x = step * 1.6
                            while x < size.width {
                                ctx.fill(Path(ellipseIn: CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8)),
                                         with: .color(Color(hex: 0x8C857A, alpha: 0.4)))
                                x += step
                            }
                            y += step
                        }
                    }
                    Text(notebook.title)
                        .font(.system(size: geo.size.width * 0.095, weight: .semibold, design: .serif))
                        .foregroundStyle(Color(hex: 0x1B1915))
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .padding(.leading, spine + 10)
                        .padding(.trailing, 10)
                        .padding(.top, 14)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else if let page {
                    Image(uiImage: page)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                        .clipped()
                        .transition(.opacity)
                }
                notebook.color.fill.frame(width: spine)
                notebook.color.onFill.opacity(0.22).frame(width: 1).offset(x: spine - 1)

                // symbol badge at the foot of the spine
                Image(systemName: notebook.symbol)
                    .font(.system(size: geo.size.width * 0.1, weight: .regular))
                    .foregroundStyle(notebook.color.onFill)
                    .frame(width: geo.size.width * 0.17, height: geo.size.width * 0.17)
                    .background(notebook.color.spine,
                                in: UnevenRoundedRectangle(topLeadingRadius: 0, bottomLeadingRadius: 0,
                                                           bottomTrailingRadius: 0, topTrailingRadius: 4,
                                                           style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)

                if showsBadge {
                    Text(String(localized: "\(notebook.pageCount) pp", table: "Library"))
                        .font(Theme.Font.eyebrow)
                        .textCase(.uppercase)
                        .tracking(0.8)
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .background(paper, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .strokeBorder(Color(hex: 0xD6CDBA), lineWidth: 1))
                        .padding(8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.Colors.pageEdge, lineWidth: 1))
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .elevation(.low)
        .task(id: notebook.id) {
            let store = LibraryStore.shared
            if FileManager.default.fileExists(atPath: store.folder(for: notebook.id).appendingPathComponent("blank.marker").path) {
                isBlank = true
                return
            }
            if let hit = CoverCache.cached(notebook.id) { page = hit; return }
            let img = await CoverCache.load(id: notebook.id,
                                            coverURL: store.coverURL(for: notebook.id),
                                            pdfURL: store.pdfURL(for: notebook.id))
            withAnimation(Theme.Motion.fade) { page = img }
        }
    }
}

/// Notebook cover in the user's chosen style (first page by default, or book cloth).
struct TileCover: View {
    let notebook: Notebook
    var showsBadge = true
    @AppStorage("libraryCoverStyle") private var style = "pages"

    var body: some View {
        if style == "covers" {
            BookCover(color: notebook.color, symbol: notebook.symbol,
                      pageCount: showsBadge ? notebook.pageCount : nil)
        } else {
            PageCover(notebook: notebook, showsBadge: showsBadge)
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
