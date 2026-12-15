import SwiftUI
import UIKit
import PDFKit
import PencilKit

// MARK: - Page pill

struct PagePill: View {
    let current: Int
    let total: Int
    let isActive: Bool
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
            }
        }
        .padding(.horizontal, 12)
        .frame(height: Theme.Size.pagePillHeight)
        .background(Theme.Colors.surfaceRaised, in: Capsule())
        .overlay(Capsule().strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
        .elevation(.low)
        .opacity(editing || isActive ? 1 : 0.4)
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

    func thumbnail(for page: PDFPage, id: UUID, inkURL: URL, width: CGFloat) async -> UIImage? {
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
                    var result = page.thumbnail(of: size, for: .cropBox)
                    guard !op.isCancelled else { once.resume(nil); return }
                    if let data = try? Data(contentsOf: inkURL),
                       let drawing = try? PKDrawing(data: data), !drawing.strokes.isEmpty {
                        let base = result
                        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                            let scale = base.size.width / box.width
                            let inkImage = drawing.image(from: CGRect(origin: .zero, size: box),
                                                         scale: scale * max(base.scale, 1))
                            result = UIGraphicsImageRenderer(size: base.size).image { _ in
                                base.draw(at: .zero)
                                inkImage.draw(in: CGRect(origin: .zero, size: base.size))
                            }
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
struct ThumbnailsPanel: View {
    @ObservedObject var editor: EditorController
    let onClose: () -> Void
    @State private var jumpText = ""

    static let width: CGFloat = 240

    var body: some View {
        VStack(spacing: 0) {
            SidePanelHeader(title: Text("Pages", tableName: "Editor"), closeID: "thumbnailsClose", onClose: onClose)

            jumpField
            Hairline()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 16) {
                        ForEach(0..<editor.pageCount, id: \.self) { i in
                            cell(i).id(i)
                        }
                    }
                    .padding(.horizontal, 20)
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
                              loader: editor.thumbnails,
                              inkURL: editor.ink.url(for: id))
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
    let loader: ThumbnailLoader
    let inkURL: URL

    @State private var image: UIImage?

    var body: some View {
        let box = ThumbnailLoader.displayedSize(page)
        let aspect = box.height > 0 ? box.width / box.height : 0.75
        VStack(spacing: 6) {
            ZStack(alignment: .topTrailing) {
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
                if hasAI {
                    Circle().fill(EditorStyle.ai).frame(width: 8, height: 8).padding(6)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: 180)
            Text(verbatim: "\(number)")
                .font(Theme.Font.number)
                .foregroundStyle(isCurrent ? Theme.Colors.accent : Theme.Colors.textSecondary)
        }
        .task(id: pageID) {
            image = loader.cached(pageID)
            if image == nil {
                image = await loader.thumbnail(for: page, id: pageID, inkURL: inkURL, width: 264)
            }
        }
    }
}

// MARK: - Search

/// Non-modal trailing search side bar: field, results (page + snippet); tap jumps and highlights.
struct SearchPanel: View {
    @ObservedObject var editor: EditorController
    let onClose: () -> Void
    @State private var query = ""
    @FocusState private var focused: Bool

    static let width: CGFloat = 300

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
                    Text("\(editor.searchResults.count) results", tableName: "Editor")
                        .font(Theme.Font.eyebrow)
                        .textCase(.uppercase)
                        .tracking(0.8)
                        .foregroundStyle(Theme.Colors.textTertiary)
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(editor.searchResults.enumerated()), id: \.element.id) { i, hit in
                            Button { editor.reveal(hit) } label: { row(hit) }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("searchResult-\(i)")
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

    private func row(_ hit: SearchHit) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: "\(hit.pageIndex + 1)")
                .font(Theme.Font.number)
                .foregroundStyle(Theme.Colors.textSecondary)
                .frame(width: 36, alignment: .trailing)
            highlighted(hit.snippet)
                .font(Theme.Font.callout)
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .ruleBelow(Theme.Colors.ruleSoft)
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

extension View {
    /// Places a side bar below the top bar on one edge, with a 1 pt rule on its inner edge.
    func editorSidePanel(trailing: Bool) -> some View {
        self
            .overlay(alignment: trailing ? .leading : .trailing) {
                Rectangle().fill(Theme.Colors.rule).frame(width: Theme.Line.rule)
            }
            .elevation(.mid)
            .padding(.top, Theme.Size.topBarHeight)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: trailing ? .trailing : .leading)
            .ignoresSafeArea(.keyboard)
            .ignoresSafeArea(edges: .bottom)
            .transition(.move(edge: trailing ? .trailing : .leading).combined(with: .opacity))
    }
}
