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

    /// Paper style of blank notebooks (from `blank.marker`), so re-created tiles draw it on their first frame.
    @MainActor private static var blankStyles: [UUID: PaperStyle] = [:]

    static func cached(_ id: UUID) -> UIImage? { cache.object(forKey: id as NSUUID) }
    @MainActor static func cachedBlankStyle(_ id: UUID) -> PaperStyle? { blankStyles[id] }
    @MainActor static func setBlankStyle(_ style: PaperStyle, for id: UUID) { blankStyles[id] = style }
    @MainActor static func invalidate(_ id: UUID) {
        cache.removeObject(forKey: id as NSUUID)
        blankStyles[id] = nil
    }
    @MainActor static func removeAll() {
        cache.removeAllObjects()
        blankStyles.removeAll()
    }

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

/// Fixed 3:4 preview box: first page on paper (aligned to the bottom edge, letterboxed when landscape),
/// 6 pt subject-colour spine, 1 pt page edge. Multi-page notebooks show two page edges behind it.
/// Blank notebooks draw their paper template (lined / grid / dotted ...) with the title.
struct PageCover: View {
    let notebook: Notebook
    var showsBadge = true   // kept for source compatibility; badges moved off the preview (see NotebookCard)

    @State private var page: UIImage?
    @State private var blankStyle: PaperStyle?

    /// Seeds the cover from the caches so a tile SwiftUI re-creates (popover dismissal, list reorder,
    /// return from the editor) paints its page on the first frame instead of flashing blank paper.
    @MainActor
    init(notebook: Notebook, showsBadge: Bool = true) {
        self.notebook = notebook
        self.showsBadge = showsBadge
        _blankStyle = State(initialValue: CoverCache.cachedBlankStyle(notebook.id))
        _page = State(initialValue: CoverCache.cached(notebook.id))
    }

    private let paper = Color(light: Color(hex: 0xFFFEFA), dark: Color(hex: 0xE9E5DC))
    private let paperInk = Color(hex: 0x1B1915)

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 3, bottomLeadingRadius: 3,
                                           bottomTrailingRadius: 5, topTrailingRadius: 5,
                                           style: .continuous)
        GeometryReader { geo in
            let spine: CGFloat = 6
            ZStack(alignment: .topLeading) {
                paper
                if let style = blankStyle {
                    PaperPreview(style: style, showsPaper: false)
                    Text(notebook.title)
                        .font(Theme.Font.brand(geo.size.width * 0.095))
                        .foregroundStyle(paperInk)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                        .padding(.leading, spine + 10)
                        .padding(.trailing, 10)
                        .padding(.top, 14)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else if let page {
                    let landscape = page.size.width / max(page.size.height, 1) > 0.9
                    Image(uiImage: page)
                        .resizable()
                        .aspectRatio(contentMode: landscape ? .fit : .fill)
                        .frame(width: geo.size.width, height: geo.size.height,
                               alignment: landscape ? .bottom : .top)
                        .clipped()
                        .blendMode(.multiply)
                        .transition(.opacity)
                }
                notebook.color.fill.frame(width: spine)
                notebook.color.onFill.opacity(0.22).frame(width: 1).offset(x: spine - 1)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Theme.Colors.pageEdge, lineWidth: 1))
            .background(alignment: .topLeading) {
                if notebook.pageCount > 1 {
                    ZStack(alignment: .topLeading) {
                        pageEdge(shape).offset(x: 5, y: 5)
                        pageEdge(shape).offset(x: 2.5, y: 2.5)
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                }
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        // Always reserve the stack offset so single- and multi-page tiles line up in the grid.
        .padding(.trailing, 5)
        .padding(.bottom, 5)
        .elevation(.low)
        .task(id: notebook.id) {
            let store = LibraryStore.shared
            let marker = store.folder(for: notebook.id).appendingPathComponent("blank.marker")
            if let data = try? Data(contentsOf: marker) {
                let style = PaperStyle(rawValue: String(decoding: data, as: UTF8.self)) ?? .blank
                CoverCache.setBlankStyle(style, for: notebook.id)
                blankStyle = style
                return
            }
            if let hit = CoverCache.cached(notebook.id) { page = hit; return }
            let img = await CoverCache.load(id: notebook.id,
                                            coverURL: store.coverURL(for: notebook.id),
                                            pdfURL: store.pdfURL(for: notebook.id))
            withAnimation(Theme.Motion.fade) { page = img }
        }
    }

    private func pageEdge(_ shape: UnevenRoundedRectangle) -> some View {
        shape.fill(paper)
            .overlay(shape.strokeBorder(Theme.Colors.pageEdge, lineWidth: 1))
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

// MARK: - Sorting

/// Library sort order (persisted in `@AppStorage("librarySort")`).
enum LibrarySort: String, CaseIterable, Identifiable {
    case recent, name, created, subject
    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .recent: return "Recently opened"
        case .name: return "Name"
        case .created: return "Date created"
        case .subject: return "Subject"
        }
    }

    var symbol: String {
        switch self {
        case .recent: return "clock"
        case .name: return "textformat"
        case .created: return "calendar"
        case .subject: return "folder"
        }
    }

    func apply(_ list: [Notebook]) -> [Notebook] {
        switch self {
        case .recent:
            return list.sorted { $0.openedAt > $1.openedAt }
        case .name:
            return list.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .created:
            return list.sorted { $0.createdAt > $1.createdAt }
        case .subject:
            return list.sorted {
                let a = $0.folder ?? "\u{10FFFF}", b = $1.folder ?? "\u{10FFFF}"
                if a != b { return a.localizedStandardCompare(b) == .orderedAscending }
                return $0.openedAt > $1.openedAt
            }
        }
    }
}

// MARK: - Styles

struct TilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.92 : 1)
            .animation(Theme.Motion.snappy, value: configuration.isPressed)
    }
}

/// Sidebar / list row: soft ink wash when selected or pressed, radius 8.
struct LibraryRowStyle: ButtonStyle {
    var selected: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.Colors.accentSoft)
                    .opacity(selected ? 1 : (configuration.isPressed ? 0.7 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .animation(Theme.Motion.fade, value: configuration.isPressed)
    }
}

/// Primary ink button ("Import PDF").
struct PrimaryCapsuleLabel: View {
    let key: LocalizedStringKey
    let systemImage: String
    var showsChevron = false
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage).font(.system(size: 15, weight: .bold))
            L(key).font(Theme.Font.subhead)
            if showsChevron {
                Rectangle().fill(LibraryColors.onPrimary.opacity(0.28)).frame(width: 1, height: 18)
                    .padding(.leading, 2)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                    .opacity(0.85)
            }
        }
        .foregroundStyle(LibraryColors.onPrimary)
        .padding(.horizontal, 16)
        .frame(height: 42)
        .background(LibraryColors.primaryFill,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
    }
}

/// Secondary outlined button label (1 pt rule, paper surface).
struct SecondaryButtonLabel: View {
    let key: LocalizedStringKey
    var systemImage: String?
    var body: some View {
        HStack(spacing: 8) {
            if let systemImage { Image(systemName: systemImage).font(.system(size: 15, weight: .semibold)) }
            L(key).font(Theme.Font.subhead)
        }
        .foregroundStyle(Theme.Colors.textPrimary)
        .padding(.horizontal, 16)
        .frame(height: 42)
        .background(Theme.Colors.surface,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
        .hairline(radius: Theme.Radius.button)
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
    }
}

/// Mono uppercase eyebrow in the Library table.
struct Eyebrow: View {
    let text: Text
    var color: Color = Theme.Colors.textTertiary
    init(_ key: LocalizedStringKey, color: Color = Theme.Colors.textTertiary) {
        self.text = L(key)
        self.color = color
    }
    init(verbatim: String, color: Color = Theme.Colors.textTertiary) {
        self.text = Text(verbatim)
        self.color = color
    }
    var body: some View {
        text
            .font(Theme.Font.eyebrow)
            .textCase(.uppercase)
            .tracking(0.8)
            .foregroundStyle(color)
            .lineLimit(1)
    }
}

// MARK: - Share sheet

@MainActor
enum SharePresenter {
    static func present(url: URL) { present(urls: [url]) }

    static func present(urls: [URL]) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first,
              var top = window.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let vc = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        if let pop = vc.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        // Exports and backups live in our temp folder: remove them once the share sheet is done.
        vc.completionWithItemsHandler = { _, _, _, _ in
            urls.forEach { TempFiles.cleanup($0) }
        }
        top.present(vc, animated: true)
    }
}
