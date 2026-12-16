import SwiftUI
import UIKit
import PDFKit

// MARK: - View preferences (editor-only, UserDefaults)

/// Editor view options from the More menu. Pure display settings: never affect exports.
@MainActor
final class EditorPrefs: ObservableObject {
    static let shared = EditorPrefs()

    enum PageTone: String, CaseIterable, Identifiable {
        /// As authored.
        case original
        /// Warm dim paper (multiply tone) — kinder at night, ink colours stay as written.
        case warm
        /// Dark PDF: page content inverted (difference blend), ink not inverted.
        case dark
        var id: String { rawValue }
    }

    @AppStorage("editor.pageTone") var pageToneRaw = PageTone.original.rawValue { willSet { objectWillChange.send() } }
    /// Landscape thumbnail strip (84 pt, leading).
    @AppStorage("editor.thumbStrip") var showsThumbnailStrip = true { willSet { objectWillChange.send() } }
    /// Template used by "Insert blank page" and remembered from the "+" picker.
    @AppStorage("editor.lastTemplate") var lastTemplateRaw = PaperStyle.blank.rawValue { willSet { objectWillChange.send() } }

    var pageTone: PageTone {
        get { PageTone(rawValue: pageToneRaw) ?? .original }
        set { pageToneRaw = newValue.rawValue }
    }
    var lastTemplate: PaperStyle {
        get { PaperStyle(rawValue: lastTemplateRaw) ?? .blank }
        set { lastTemplateRaw = newValue.rawValue }
    }
}

// MARK: - Paper templates (PaperStyle is defined in Core/Models.swift)

extension PaperStyle {
    var label: Text {
        switch self {
        case .blank: return Text("Blank", tableName: "Editor")
        case .lined: return Text("Lined", tableName: "Editor")
        case .grid: return Text("Grid", tableName: "Editor")
        case .dotted: return Text("Dotted", tableName: "Editor")
        case .cornell: return Text("Cornell", tableName: "Editor")
        case .graph: return Text("Graph", tableName: "Editor")
        }
    }

    /// Draws the template for a page of `size` into `ctx`, whose user space is the page with
    /// origin top-left (points) — metrics per the spec in Core/Models.swift. Pure CoreGraphics:
    /// safe on PDFKit's background render threads and in exports.
    func draw(in ctx: CGContext, size: CGSize) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        let w = size.width, h = size.height
        let rule = UIColor(red: 0xD6 / 255, green: 0xCD / 255, blue: 0xBA / 255, alpha: 1).cgColor
        let strong = UIColor(red: 0xB9 / 255, green: 0xB0 / 255, blue: 0x9C / 255, alpha: 1).cgColor
        func hLine(_ y: CGFloat, _ x0: CGFloat, _ x1: CGFloat) {
            ctx.move(to: CGPoint(x: x0, y: y)); ctx.addLine(to: CGPoint(x: x1, y: y))
        }
        switch self {
        case .blank:
            break
        case .lined:
            ctx.setStrokeColor(rule); ctx.setLineWidth(1)
            var y: CGFloat = 84
            while y < h - 20 { hLine(y, 36, w - 36); y += 28 }
            ctx.strokePath()
        case .grid:
            ctx.setStrokeColor(rule); ctx.setLineWidth(1)
            var x: CGFloat = 28
            while x < w { ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: h)); x += 28 }
            var y: CGFloat = 28
            while y < h { hLine(y, 0, w); y += 28 }
            ctx.strokePath()
        case .dotted:
            ctx.setFillColor(strong)
            let d: CGFloat = 1.6
            var y: CGFloat = 28
            while y < h {
                var x: CGFloat = 28
                while x < w { ctx.fillEllipse(in: CGRect(x: x - d / 2, y: y - d / 2, width: d, height: d)); x += 28 }
                y += 28
            }
        case .cornell:
            let summary = h - 168
            ctx.setStrokeColor(rule); ctx.setLineWidth(1)
            var y: CGFloat = 84
            while y < summary - 4 { hLine(y, 36, w - 36); y += 28 }
            hLine(56, 0, w)
            ctx.move(to: CGPoint(x: w * 0.28, y: 56)); ctx.addLine(to: CGPoint(x: w * 0.28, y: summary))
            ctx.strokePath()
            ctx.setStrokeColor(strong); ctx.setLineWidth(1.5)
            hLine(summary, 0, w)
            ctx.strokePath()
        case .graph:
            ctx.setStrokeColor(rule); ctx.setLineWidth(0.5)
            var x: CGFloat = 14
            while x < w { ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: h)); x += 14 }
            var y: CGFloat = 14
            while y < h { hLine(y, 0, w); y += 14 }
            ctx.strokePath()
            ctx.setStrokeColor(UIColor(red: 0xC9 / 255, green: 0xBF / 255, blue: 0xAA / 255, alpha: 1).cgColor)
            ctx.setLineWidth(1)
            x = 70
            while x < w { ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: h)); x += 70 }
            y = 70
            while y < h { hLine(y, 0, w); y += 70 }
            ctx.strokePath()
        }
    }

    /// Effective style of a blank page: a per-page entry in NotebookMeta wins, then the pre-v2
    /// editor sidecar value, then the notebook's default (nil = blank).
    static func of(pageID: UUID, meta: NotebookMeta, extras: NotebookExtras) -> PaperStyle {
        if meta.pageStyles?[pageID.uuidString] != nil { return meta.style(for: pageID) }
        if let legacy = extras.paper[pageID] { return legacy }      // pre-v2 editor sidecar
        return meta.style(for: pageID)                              // notebook default; nil → blank
    }
}

// MARK: - Per-notebook extras (bookmarks, paper styles)

/// Editor-side per-notebook data: bookmarks (and legacy paper styles written before
/// NotebookMeta.pageStyles existed). Stored as `editor.json` next to `meta.json`.
struct NotebookExtras: Codable, Equatable {
    var bookmarks: Set<UUID> = []
    var paper: [UUID: PaperStyle] = [:]

    @MainActor
    static func url(for notebookID: UUID) -> URL {
        LibraryStore.shared.folder(for: notebookID).appendingPathComponent("editor.json")
    }

    @MainActor
    static func load(for notebookID: UUID) -> NotebookExtras {
        guard let data = try? Data(contentsOf: url(for: notebookID)),
              let e = try? JSONDecoder().decode(NotebookExtras.self, from: data) else { return NotebookExtras() }
        return e
    }

    @MainActor
    func save(for notebookID: UUID) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: Self.url(for: notebookID), options: .atomic)
    }

}

// MARK: - Page tone rendering (inside PDFKit's own tile drawing)

/// Current page tone for PDFKit's render threads (lock-protected), plus a per-thread opt-out
/// used while rendering thumbnails / AI images so those stay untoned.
final class PageToneState: @unchecked Sendable {
    static let shared = PageToneState()
    private let lock = NSLock()
    private var _tone: EditorPrefs.PageTone = .original
    private static let skipKey = "flowpen.pageTone.skip"

    var tone: EditorPrefs.PageTone {
        get { lock.lock(); defer { lock.unlock() }; return _tone }
        set { lock.lock(); _tone = newValue; lock.unlock() }
    }

    /// Runs `body` with toning disabled on the current thread (PDFPage.thumbnail draws synchronously).
    static func withoutTone<T>(_ body: () -> T) -> T {
        let dict = Thread.current.threadDictionary
        let previous = dict[skipKey]
        dict[skipKey] = true
        defer { dict[skipKey] = previous }
        return body()
    }

    /// Applies the tone over the content already drawn into `ctx`. Fills the context's clip
    /// bounds in whatever coordinates PDFKit set up (box origin, rotation), i.e. the whole page
    /// (or tile) — never a shifted rect. `allowDark`: only our own blank/template pages invert;
    /// imported PDF pages never do (photos would turn into negatives).
    static func apply(in ctx: CGContext, rect: CGRect, allowDark: Bool) {
        if Thread.current.threadDictionary[skipKey] != nil { return }
        let tone = shared.tone
        guard tone != .original, tone != .dark || allowDark else { return }
        let area = ctx.boundingBoxOfClipPath.union(rect)
        ctx.saveGState()
        switch tone {
        case .dark:
            ctx.setBlendMode(.difference)
            ctx.setFillColor(UIColor(white: 0.93, alpha: 1).cgColor)    // soft black page, soft white text
        case .warm:
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(UIColor(red: 0xDD / 255, green: 0xD5 / 255, blue: 0xC4 / 255, alpha: 1).cgColor)
        case .original:
            break
        }
        ctx.fill(area)
        ctx.restoreGState()
    }
}

/// Real PDF pages (instances made by PDFKit from document data, never empty pages) that apply
/// the page tone after PDFKit draws their content — no extra rendering pass.
final class TonedPDFPage: PDFPage {
    override func draw(with box: PDFDisplayBox, to context: CGContext) {
        super.draw(with: box, to: context)
        PageToneState.apply(in: context, rect: bounds(for: box), allowDark: false)
    }
}

/// Document delegate that makes PDFKit instantiate `TonedPDFPage` for every page it loads.
final class TonedPageFactory: NSObject, PDFDocumentDelegate {
    static let shared = TonedPageFactory()
    func classForPage() -> AnyClass { TonedPDFPage.self }
}
