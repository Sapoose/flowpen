import SwiftUI
import UIKit
import PDFKit
import PencilKit

// MARK: - Page pill

struct PagePill: View {
    let current: Int
    let total: Int
    let isActive: Bool
    var zoomPercent: Int = 100
    var isAtFit: Bool = true
    var onFit: () -> Void = {}
    /// Returns false for an invalid page number.
    let onJump: (Int) -> Bool

    @State private var editing = false
    @State private var text = ""
    @State private var shake: CGFloat = 0
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                HStack(spacing: 6) {
                    TextField(String(localized: "Page", table: "Editor"), text: $text)
                        .keyboardType(.numberPad)
                        .submitLabel(.go)
                        .focused($focused)
                        .font(Theme.Font.number)
                        .multilineTextAlignment(.center)
                        .frame(width: 56)
                        .onSubmit(go)
                        .accessibilityIdentifier("pageJumpField")
                    Hairline(vertical: true, length: 16)
                    Button(action: go) {
                        Text("Go", tableName: "Editor")
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Colors.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("pageJumpGo")
                }
                .frame(width: 120)
            } else {
              HStack(spacing: 8) {
                Button {
                    text = ""
                    withAnimation(Theme.Motion.smooth) { editing = true }
                    DispatchQueue.main.async { focused = true }
                } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: "\(current)").foregroundStyle(Theme.Colors.textPrimary)
                        Text(verbatim: "/ \(total)").foregroundStyle(Theme.Colors.textTertiary)
                    }
                    .font(Theme.Font.number)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pagePill")
                .accessibilityLabel(Text("Page \(current) of \(total)", tableName: "Editor"))
                .accessibilityValue(Text(verbatim: "\(current) / \(total)"))
                if !isAtFit {
                    // Zoomed: "160% | ⤢ Fit" — tap Fit to return to fit-to-width.
                    Hairline(vertical: true, length: 14)
                    Text(verbatim: "\(zoomPercent)%")
                        .font(Theme.Font.number)
                        .foregroundStyle(Theme.Colors.textSecondary)
                        .accessibilityIdentifier("zoomPercent")
                    Hairline(vertical: true, length: 14)
                    Button(action: onFit) {
                        Label { Text("Fit", tableName: "Editor") } icon: { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                            .font(Theme.Font.caption)
                            .foregroundStyle(Theme.Colors.textPrimary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("fitButton")
                }
              }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Theme.Size.pagePillHeight)
        .background(Theme.Colors.surfaceRaised, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
        .elevation(.low)
        .opacity(editing || isActive || !isAtFit ? 1 : 0.55)
        .animation(Theme.Motion.snappy, value: isAtFit)
        .animation(Theme.Motion.fade, value: isActive)
        .modifier(ShakeEffect(animatableData: shake))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .onChange(of: focused) {
            if !focused { withAnimation(Theme.Motion.smooth) { editing = false } }
        }
    }

    private func go() {
        guard let n = Int(text.trimmingCharacters(in: .whitespaces)), onJump(n) else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            withAnimation(.linear(duration: 0.3)) { shake += 1 }
            return
        }
        focused = false
        endEditing()
        withAnimation(Theme.Motion.smooth) { editing = false }
    }
}

/// 3 × 6 pt horizontal shake.
struct ShakeEffect: GeometryEffect {
    var animatableData: CGFloat
    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 6 * sin(animatableData * .pi * 6), y: 0))
    }
}

// MARK: - Thumbnails

/// Resumes a continuation exactly once (render result, or nil if the operation was cancelled).
private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<UIImage?, Never>?
    init(_ c: CheckedContinuation<UIImage?, Never>) { cont = c }
    func resume(_ value: UIImage?) {
        lock.lock()
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}

/// Background thumbnail renderer (PDF page + ink) with a cost-limited NSCache.
/// One render at a time; renders are cancelled when their cell disappears.
final class ThumbnailLoader: @unchecked Sendable {
    private let cache = NSCache<NSString, UIImage>()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()

    init() {
        cache.countLimit = 400
        cache.totalCostLimit = 64 * 1024 * 1024
    }

    func cached(_ id: UUID) -> UIImage? { cache.object(forKey: id.uuidString as NSString) }
    func invalidate(_ id: UUID) { cache.removeObject(forKey: id.uuidString as NSString) }
    func removeAll() {
        queue.cancelAllOperations()
        cache.removeAllObjects()
    }

    static func displayedSize(_ page: PDFPage) -> CGSize {
        let b = page.bounds(for: .cropBox).size
        return (page.rotation % 180 != 0) ? CGSize(width: b.height, height: b.width) : b
    }

    func thumbnail(for page: PDFPage, id: UUID, inkFolder: URL, width: CGFloat) async -> UIImage? {
        if let c = cached(id) { return c }
        let cache = self.cache
        let op = BlockOperation()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<UIImage?, Never>) in
                let once = ResumeOnce(cont)
                op.addExecutionBlock { [unowned op] in
                    guard !op.isCancelled else { once.resume(nil); return }
                    let box = Self.displayedSize(page)
                    guard box.width > 0, box.height > 0 else { once.resume(nil); return }
                    let size = CGSize(width: width, height: width * box.height / box.width)
                    var result = PageToneState.withoutTone { page.thumbnail(of: size, for: .cropBox) }
                    guard !op.isCancelled else { once.resume(nil); return }
                    if let drawing = InkStore.readOnly(folder: inkFolder, id: id), !drawing.isEmpty {
                        let base = result
                        let format = UIGraphicsImageRendererFormat()
                        format.scale = base.scale
                        result = UIGraphicsImageRenderer(size: base.size, format: format).image { ctx in
                            base.draw(at: .zero)
                            ctx.cgContext.scaleBy(x: base.size.width / box.width, y: base.size.height / box.height)
                            InkRenderer.draw(drawing, in: ctx.cgContext)
                        }
                    }
                    let cost = Int(result.size.width * result.size.height * result.scale * result.scale * 4)
                    cache.setObject(result, forKey: id.uuidString as NSString, cost: cost)
                    once.resume(result)
                }
                // Runs when the op finishes, including when it was cancelled before starting.
                op.completionBlock = { once.resume(nil) }
                queue.addOperation(op)
            }
        } onCancel: {
            op.cancel()
        }
    }
}

/// Non-modal side panel of page thumbnails (the user keeps writing while it is open).
/// Non-modal side panel of page thumbnails (pushes the page; the user keeps writing).
/// Tabs: All · Bookmarked · AI. 2-column grid; ink, bookmark ribbon and AI stamp on each page;
/// last cell adds a page.
struct ThumbnailsPanel: View {
    enum Tab: String, CaseIterable { case all, bookmarked, ai }

    @ObservedObject var editor: EditorController
    let onClose: () -> Void
    var onAddPage: (() -> Void)? = nil
    @State private var jumpText = ""
    @State private var tab: Tab = .all

    static let width: CGFloat = 300

    private var indices: [Int] {
        let all = Array(0..<min(editor.pageCount, editor.pages.count))
        switch tab {
        case .all: return all
        case .bookmarked: return all.filter { i in editor.pageID(for: editor.pages[i]).map { editor.extras.bookmarks.contains($0) } ?? false }
        case .ai: return all.filter { i in editor.pageID(for: editor.pages[i]).map(editor.hasThreads) ?? false }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SidePanelHeader(title: Text("Pages", tableName: "Editor"), closeID: "thumbnailsClose", onClose: onClose)

            Picker(selection: $tab) {
                Text("All", tableName: "Editor").tag(Tab.all)
                Text("Bookmarked", tableName: "Editor").tag(Tab.bookmarked)
                Text("AI", tableName: "Editor").tag(Tab.ai)
            } label: { Text("Pages", tableName: "Editor") }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
            .accessibilityIdentifier("thumbnailsTabs")

            jumpField
            Hairline()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                        ForEach(indices, id: \.self) { i in
                            cell(i).id(i)
                        }
                        if tab == .all, let onAddPage {
                            Button(action: onAddPage) {
                                VStack(spacing: 6) {
                                    Image(systemName: "plus").font(.system(size: 20, weight: .regular))
                                    Text("Add page", tableName: "Editor").font(Theme.Font.caption)
                                }
                                .foregroundStyle(Theme.Colors.textSecondary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 170)
                                .background(RoundedRectangle(cornerRadius: Theme.Radius.page)
                                    .strokeBorder(Theme.Colors.rule, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("thumbnailsAddPage")
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                }
                .onAppear { proxy.scrollTo(editor.currentIndex, anchor: .center) }
                .onChange(of: editor.currentIndex) {
                    withAnimation(Theme.Motion.smooth) { proxy.scrollTo(editor.currentIndex, anchor: .center) }
                }
            }
        }
        .frame(width: Self.width)
        .background(Theme.Colors.surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thumbnailsSheet")
    }

    private var jumpField: some View {
        HStack(spacing: 8) {
            Image(systemName: "number").foregroundStyle(Theme.Colors.textTertiary)
            TextField(String(localized: "Go to page", table: "Editor"), text: $jumpText)
                .keyboardType(.numberPad)
                .submitLabel(.go)
                .onSubmit(jump)
                .accessibilityIdentifier("thumbnailsJumpField")
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background(Theme.Colors.surfaceSunken,
                    in: RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
            .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    private func jump() {
        guard let n = Int(jumpText), n >= 1, n <= editor.pages.count else {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            return
        }
        jumpText = ""
        editor.goToPage(n - 1)
    }

    @ViewBuilder
    private func cell(_ i: Int) -> some View {
        if i < editor.pages.count, let id = editor.pageID(for: editor.pages[i]) {
            Button { editor.goToPage(i) } label: {
                ThumbnailCell(page: editor.pages[i], pageID: id, number: i + 1,
                              isCurrent: i == editor.currentIndex,
                              hasAI: editor.hasThreads(id),
                              isBookmarked: editor.extras.bookmarks.contains(id),
                              loader: editor.thumbnails,
                              inkFolder: editor.ink.folder)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("thumb-\(i + 1)")
        }
    }
}

struct ThumbnailCell: View {
    let page: PDFPage
    let pageID: UUID
    let number: Int
    let isCurrent: Bool
    let hasAI: Bool
    var isBookmarked = false
    var compact = false
    let loader: ThumbnailLoader
    let inkFolder: URL

    @State private var image: UIImage?

    var body: some View {
        let box = ThumbnailLoader.displayedSize(page)
        let aspect = box.height > 0 ? box.width / box.height : 0.75
        VStack(spacing: compact ? 3 : 6) {
            ZStack {
                Group {
                    if let image {
                        Image(uiImage: image).resizable().aspectRatio(aspect, contentMode: .fit)
                    } else {
                        Rectangle().fill(Theme.Colors.solutionPaper).aspectRatio(aspect, contentMode: .fit)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.page, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.page, style: .continuous)
                        .strokeBorder(isCurrent ? Theme.Colors.accent : Theme.Colors.pageEdge,
                                      lineWidth: isCurrent ? 2.5 : Theme.Line.rule)
                )
                .elevation(.low)
                .overlay(alignment: .topTrailing) {
                    if hasAI {
                        Text(verbatim: "AI")
                            .font(.system(size: 8, weight: .bold, design: .monospaced))
                            .foregroundStyle(Theme.Colors.onAi)
                            .frame(width: 15, height: 15)
                            .background(EditorStyle.ai, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                            .padding(4)
                            .accessibilityIdentifier("thumbAI")
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isBookmarked {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: compact ? 9 : 12, weight: .semibold))
                            .foregroundStyle(Theme.Colors.danger)
                            .padding(.leading, 5)
                            .offset(y: -1)
                            .accessibilityIdentifier("thumbBookmark")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: compact ? 90 : 170)
            Text(verbatim: "\(number)")
                .font(compact ? Theme.Font.eyebrow : Theme.Font.number)
                .foregroundStyle(isCurrent ? Theme.Colors.accent : Theme.Colors.textSecondary)
        }
        .task(id: pageID) {
            image = loader.cached(pageID)
            if image == nil {
                image = await loader.thumbnail(for: page, id: pageID, inkFolder: inkFolder, width: 264)
            }
        }
    }
}

// MARK: - Search

/// Non-modal search side bar: results grouped by page (page number + match count + word-boundary
/// snippets); tap jumps and highlights. In-page stepping lives in `SearchStepper`.
struct SearchPanel: View {
    @ObservedObject var editor: EditorController
    let onClose: () -> Void
    @State private var query = ""
    @FocusState private var focused: Bool

    static let width: CGFloat = 320

    private struct HitGroup: Identifiable {
        let pageIndex: Int
        let hits: [(index: Int, hit: SearchHit)]
        var id: Int { pageIndex }
    }

    private var groups: [HitGroup] {
        var order: [Int] = []
        var byPage: [Int: [(Int, SearchHit)]] = [:]
        for (i, h) in editor.searchResults.enumerated() {
            if byPage[h.pageIndex] == nil { order.append(h.pageIndex) }
            byPage[h.pageIndex, default: []].append((i, h))
        }
        return order.map { p in HitGroup(pageIndex: p, hits: (byPage[p] ?? []).map { (index: $0.0, hit: $0.1) }) }
    }

    var body: some View {
        VStack(spacing: 0) {
            SidePanelHeader(title: Text("Search", tableName: "Editor"), closeID: "searchClose", onClose: onClose)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Theme.Colors.textTertiary)
                TextField(String(localized: "Search in document", table: "Editor"), text: $query)
                    .focused($focused)
                    .submitLabel(.search)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .onSubmit { editor.search(query) }
                    .accessibilityIdentifier("searchField")
                if editor.isSearching {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 36)
            .background(Theme.Colors.surfaceSunken,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous)
                .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            Hairline()

            if editor.searchResults.isEmpty {
                VStack {
                    if query.trimmingCharacters(in: .whitespaces).count >= 2 && !editor.isSearching {
                        Text("No results", tableName: "Editor")
                            .font(Theme.Font.callout)
                            .foregroundStyle(Theme.Colors.textTertiary)
                            .padding(.top, 24)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                HStack {
                    Text("\(editor.searchResults.count) results · \(groups.count) pages", tableName: "Editor")
                        .font(Theme.Font.eyebrow)
                        .textCase(.uppercase)
                        .tracking(0.8)
                        .foregroundStyle(Theme.Colors.textTertiary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(groups) { g in
                            Section {
                                ForEach(g.hits, id: \.hit.id) { item in
                                    Button { editor.selectHit(item.index) } label: { row(item.hit, current: item.index == editor.currentHitIndex) }
                                        .buttonStyle(.plain)
                                        .accessibilityIdentifier("searchResult-\(item.index)")
                                }
                            } header: {
                                HStack {
                                    Text("p. \(g.pageIndex + 1)", tableName: "Editor")
                                        .font(Theme.Font.subhead)
                                        .foregroundStyle(Theme.Colors.textPrimary)
                                    Spacer()
                                    Text(verbatim: "\(g.hits.count)")
                                        .font(Theme.Font.number)
                                        .foregroundStyle(Theme.Colors.textTertiary)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                                .background(Theme.Colors.surface)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: Self.width)
        .background(Theme.Colors.surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("searchPanel")
        .onAppear { focused = true }
        .task(id: query) {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            editor.search(query)
        }
    }

    private func row(_ hit: SearchHit, current: Bool) -> some View {
        highlighted(Self.trimToWords(hit.snippet, around: query))
            .font(Theme.Font.callout)
            .foregroundStyle(Theme.Colors.textSecondary)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(current ? Theme.Colors.accentSoft : Color.clear)
            .contentShape(Rectangle())
            .ruleBelow(Theme.Colors.ruleSoft)
    }

    /// Snippet cut at word boundaries with "…" (never starts mid-word).
    static func trimToWords(_ s: String, around q: String) -> String {
        var t = s
        if let first = t.firstIndex(where: { $0 == " " }), first != t.startIndex,
           t.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]).map({ $0.lowerBound > first }) ?? true {
            t = "… " + t[t.index(after: first)...]
        }
        if let last = t.lastIndex(where: { $0 == " " }), last != t.endIndex,
           t.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]).map({ $0.upperBound <= last }) ?? true {
            t = String(t[..<last]) + " …"
        }
        return t
    }

    private func highlighted(_ snippet: String) -> Text {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, let r = snippet.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else {
            return Text(verbatim: snippet)
        }
        return Text(verbatim: String(snippet[..<r.lowerBound]))
            + Text(verbatim: String(snippet[r])).bold().foregroundColor(Theme.Colors.textPrimary)
            + Text(verbatim: String(snippet[r.upperBound...]))
    }
}

// MARK: - Insert space menu

struct SpaceMenuView: View {
    let request: SpaceMenuRequest
    let rootSize: CGSize
    let onSize: (SpaceSize) -> Void
    let onRemoveSpace: () -> Void
    let onBlankAfter: () -> Void
    let onDismiss: () -> Void

    private let width: CGFloat = 288
    private let height: CGFloat = 156

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
                .accessibilityHidden(true)
            menu
                .position(x: clampedX, y: clampedY)
        }
        .frame(width: rootSize.width, height: rootSize.height)
    }

    private var clampedX: CGFloat {
        min(max(request.point.x + width / 2 + 8, width / 2 + 12), rootSize.width - width / 2 - 12)
    }

    private var clampedY: CGFloat {
        min(max(request.point.y, height / 2 + 12), rootSize.height - height / 2 - 12)
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            if request.spaceID != nil {
                Button(action: onRemoveSpace) {
                    Label {
                        Text("Remove space", tableName: "Editor").font(Theme.Font.callout)
                    } icon: {
                        Image(systemName: "rectangle.badge.minus")
                    }
                    .foregroundStyle(Theme.Colors.danger)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("space-remove")
            } else if request.canInsert {
                Label {
                    Text("Insert space here", tableName: "Editor").font(Theme.Font.subhead)
                } icon: {
                    Image(systemName: "rectangle.badge.plus")
                }
                .foregroundStyle(Theme.Colors.textPrimary)
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 8)

                HStack(spacing: 8) {
                    sizeButton(.small, Text("Small", tableName: "Editor"))
                    sizeButton(.medium, Text("Medium", tableName: "Editor"))
                    sizeButton(.large, Text("Large", tableName: "Editor"))
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }

            Hairline()

            Button(action: onBlankAfter) {
                Label {
                    Text("Blank page after", tableName: "Editor").font(Theme.Font.callout)
                } icon: {
                    Image(systemName: "doc.badge.plus")
                }
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("space-blankAfter")
        }
        .frame(width: width)
        .editorChrome(radius: Theme.Radius.popover)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("spaceMenu")
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
    }

    private func sizeButton(_ size: SpaceSize, _ title: Text) -> some View {
        Button { onSize(size) } label: {
            VStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(Theme.Colors.textSecondary, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    .frame(width: 28, height: size == .small ? 8 : (size == .medium ? 14 : 22))
                    .frame(height: 24)
                title.font(Theme.Font.caption).foregroundStyle(Theme.Colors.textPrimary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 56)
            .background(Theme.Colors.surfaceSunken,
                        in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous)
                .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("space-\(size.rawValue)")
    }
}

// MARK: - Side panel chrome

/// Header of every editor side bar: eyebrow title + exactly ONE close control.
struct SidePanelHeader: View {
    let title: Text
    let closeID: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            title
                .font(Theme.Font.eyebrow)
                .textCase(.uppercase)
                .tracking(0.8)
                .foregroundStyle(Theme.Colors.textSecondary)
            Spacer()
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(closeID)
            .accessibilityLabel(Text("Close", tableName: "Editor"))
        }
        .padding(.leading, 14)
        .padding(.trailing, 2)
        .frame(height: 44)
    }
}
