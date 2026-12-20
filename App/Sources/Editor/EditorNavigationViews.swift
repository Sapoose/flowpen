import SwiftUI
import UIKit
import PDFKit

// MARK: - Page scrubber (right-edge "scroll wheel")

/// Finger-only pan strip (Pencil ignored, so writing near the edge is never hijacked).
struct ScrubStrip: UIViewRepresentable {
    var onChange: (CGFloat) -> Void      // 0…1 along the strip
    var onEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .clear
        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        v.addGestureRecognizer(pan)
        let tap = UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pan(_:)))
        tap.minimumPressDuration = 0
        tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        tap.require(toFail: pan)
        v.addGestureRecognizer(tap)
        v.accessibilityIdentifier = "pageScrubber"
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onChange = onChange
        context.coordinator.onEnd = onEnd
    }

    final class Coordinator: NSObject {
        var onChange: ((CGFloat) -> Void)?
        var onEnd: (() -> Void)?

        @objc func pan(_ g: UIGestureRecognizer) {
            guard let v = g.view, v.bounds.height > 0 else { return }
            let f = min(1, max(0, g.location(in: v).y / v.bounds.height))
            switch g.state {
            case .began, .changed: onChange?(f)
            case .ended, .cancelled, .failed: onEnd?()
            default: break
            }
        }
    }
}

/// Thin track + handle at the right edge; while dragging shows a preview bubble
/// (mini page, "4 / 14", ink/AI hints). Visible while scrolling or dragging.
struct PageScrubber: View {
    @ObservedObject var editor: EditorController
    let visible: Bool
    @State private var dragging = false
    @State private var dragFraction: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let count = max(editor.pageCount - 1, 1)
            let fraction = dragging ? dragFraction : CGFloat(editor.currentIndex) / CGFloat(count)
            let handleY = 20 + fraction * max(h - 40, 1)
            ZStack(alignment: .topTrailing) {
                if visible || dragging {
                    Capsule()
                        .fill(Theme.Colors.textTertiary.opacity(0.35))
                        .frame(width: 3)
                        .padding(.vertical, 20)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.trailing, 7)
                    Capsule()
                        .fill(Theme.Colors.textPrimary.opacity(dragging ? 0.85 : 0.6))
                        .frame(width: dragging ? 8 : 6, height: 36)
                        .position(x: geo.size.width - 8.5, y: handleY)
                    if dragging { bubble.position(x: geo.size.width - 120, y: min(max(handleY, 60), h - 60)) }
                }
                ScrubStrip(onChange: { f in
                    if !dragging { dragging = true }
                    dragFraction = f
                    editor.scrub(to: f)
                }, onEnd: {
                    withAnimation(Theme.Motion.fade) { dragging = false }
                })
                .frame(width: 24)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .allowsHitTesting(visible || dragging)
            }
            .animation(Theme.Motion.fade, value: visible)
        }
    }

    private var bubble: some View {
        let i = editor.currentIndex
        let id = i < editor.pages.count ? editor.pageID(for: editor.pages[i]) : nil
        return HStack(spacing: 10) {
            if let id, i < editor.pages.count {
                ThumbnailCell(page: editor.pages[i], pageID: id, number: i + 1, isCurrent: false,
                              hasAI: false, compact: true, loader: editor.thumbnails, inkFolder: editor.ink.folder)
                    .frame(width: 44, height: 70)
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(verbatim: "\(i + 1)").font(Theme.Font.title)
                    Text(verbatim: "/ \(editor.pageCount)").font(Theme.Font.number).foregroundStyle(Theme.Colors.textTertiary)
                }
                if let id, editor.hasThreads(id) {
                    Text(verbatim: "AI").aiStamp()
                }
            }
        }
        .padding(10)
        .floatingChrome(radius: Theme.Radius.card)
        .allowsHitTesting(false)
        .accessibilityIdentifier("scrubberPreview")
    }
}

// MARK: - Search stepper

/// "5 / 17 ⌃ ⌄ ✕" at the bottom centre while there are search results.
struct SearchStepper: View {
    @ObservedObject var editor: EditorController

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: "\((editor.currentHitIndex ?? -1) + 1) / \(editor.searchResults.count)")
                .font(Theme.Font.number)
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(minWidth: 64)
                .accessibilityIdentifier("searchStepperCount")
            Hairline(vertical: true, length: 18)
            stepButton("chevron.up", id: "searchPrev") { editor.stepHit(-1) }
            stepButton("chevron.down", id: "searchNext") { editor.stepHit(1) }
            Hairline(vertical: true, length: 18)
            stepButton("xmark", id: "searchEnd") { withAnimation(Theme.Motion.smooth) { editor.endSearch() } }
        }
        .padding(.horizontal, 8)
        .frame(height: 44)
        .floatingChrome(radius: 22)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("searchStepper")
    }

    private func stepButton(_ symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }
}

// MARK: - Undo toast

struct UndoToastView: View {
    let toast: EditorToast
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Theme.Colors.textSecondary)
            message.font(Theme.Font.footnote).foregroundStyle(Theme.Colors.textPrimary)
            if toast.undoable {
                Hairline(vertical: true, length: 16)
                Button(action: onUndo) {
                    Text("Undo", tableName: "Editor").font(Theme.Font.subhead).foregroundStyle(Theme.Colors.accent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("toastUndo")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .floatingChrome(radius: 18)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("undoToast")
    }

    private var icon: String {
        switch toast {
        case .erased, .spaceRemoved: return "trash"
        case .undone: return "arrow.uturn.backward"
        case .redone: return "arrow.uturn.forward"
        case .savedToPocket: return "rectangle.on.rectangle.angled"
        case .cantUndo: return "exclamationmark.arrow.circlepath"
        case .pageAdded: return "doc.badge.plus"
        }
    }

    private var message: Text {
        switch toast {
        case .erased: return Text("Erased", tableName: "Editor")
        case .spaceRemoved: return Text("Space removed", tableName: "Editor")
        case .undone: return Text("Undone", tableName: "Editor")
        case .redone: return Text("Redone", tableName: "Editor")
        case .savedToPocket: return Text("Saved to Pocket", tableName: "Pocket")
        case .cantUndo: return Text("Can't undo — the page changed since", tableName: "Editor")
        case .pageAdded(let n): return Text("Page \(n) added", tableName: "Editor")
        }
    }
}

// MARK: - "+" between pages → template picker

struct GapPlusView: View {
    let request: GapPlusRequest
    let rootSize: CGSize
    let onPick: (PaperStyle) -> Void
    let onDismiss: () -> Void
    @State private var expanded = false

    private let width: CGFloat = 330

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)
                .accessibilityHidden(true)
            Button {
                withAnimation(Theme.Motion.snappy) { expanded = true }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Theme.Colors.onAccent)
                    .frame(width: 32, height: 32)
                    .background(Theme.Colors.accent, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .position(request.point)
            .accessibilityIdentifier("pageGapPlus")
            if expanded {
                TemplatePicker(afterPage: request.afterIndex + 1, onPick: onPick)
                    .frame(width: width)
                    .position(x: min(max(request.point.x, width / 2 + 12), rootSize.width - width / 2 - 12),
                              y: min(request.point.y + 28 + 120, rootSize.height - 130))
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .frame(width: rootSize.width, height: rootSize.height)
    }
}

/// "After p. 4" + 6 templates (Blank, Lined, Grid, Dotted, Cornell, Graph).
struct TemplatePicker: View {
    let afterPage: Int
    let onPick: (PaperStyle) -> Void
    @ObservedObject private var prefs = EditorPrefs.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("After p. \(afterPage)", tableName: "Editor")
                .font(Theme.Font.eyebrow)
                .textCase(.uppercase)
                .tracking(0.8)
                .foregroundStyle(Theme.Colors.textTertiary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(PaperStyle.allCases) { style in
                    Button { onPick(style) } label: {
                        VStack(spacing: 4) {
                            TemplateSwatch(style: style)
                                .frame(height: 78)
                                .overlay(RoundedRectangle(cornerRadius: 3)
                                    .strokeBorder(style == prefs.lastTemplate ? Theme.Colors.ruleStrong : Theme.Colors.rule,
                                                  lineWidth: style == prefs.lastTemplate ? 2 : 1))
                            style.label.font(Theme.Font.caption).foregroundStyle(Theme.Colors.textPrimary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("template-\(style.rawValue)")
                }
            }
        }
        .padding(12)
        .floatingChrome(radius: Theme.Radius.popover)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("templatePicker")
    }
}

/// Small rendering of a paper template (same drawing code as the pages).
struct TemplateSwatch: View {
    let style: PaperStyle

    var body: some View {
        Canvas { ctx, size in
            ctx.withCGContext { cg in
                cg.setFillColor(UIColor.white.cgColor)
                cg.fill(CGRect(origin: .zero, size: size))
                // Scaled-down page (template metrics are in page points, origin top-left).
                let s = size.width / 300
                cg.scaleBy(x: s, y: s)
                style.draw(in: cg, size: CGSize(width: 300, height: size.height / s))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 3))
    }
}

// MARK: - Landscape thumbnail strip

/// 84 pt leading strip of page thumbnails (landscape), current page highlighted, tap to jump.
struct ThumbnailStrip: View {
    @ObservedObject var editor: EditorController
    static let width: CGFloat = 84

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 10) {
                    ForEach(0..<min(editor.pageCount, editor.pages.count), id: \.self) { i in
                        if let id = editor.pageID(for: editor.pages[i]) {
                            Button { editor.goToPage(i) } label: {
                                ThumbnailCell(page: editor.pages[i], pageID: id, number: i + 1,
                                              isCurrent: i == editor.currentIndex, hasAI: editor.hasThreads(id),
                                              isBookmarked: editor.extras.bookmarks.contains(id), compact: true,
                                              loader: editor.thumbnails, inkFolder: editor.ink.folder)
                            }
                            .buttonStyle(.plain)
                            .id(i)
                            .accessibilityIdentifier("strip-\(i + 1)")
                        }
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
            }
            .onAppear { proxy.scrollTo(editor.currentIndex, anchor: .center) }
            .onChange(of: editor.currentIndex) {
                withAnimation(Theme.Motion.smooth) { proxy.scrollTo(editor.currentIndex, anchor: .center) }
            }
        }
        .frame(width: Self.width)
        .background(Theme.Colors.surfaceSunken)
        .overlay(alignment: .trailing) { Rectangle().fill(Theme.Colors.rule).frame(width: Theme.Line.rule) }
        .accessibilityIdentifier("thumbnailStrip")
    }
}
