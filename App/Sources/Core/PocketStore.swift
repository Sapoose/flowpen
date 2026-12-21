import Foundation
import ImageIO
import PDFKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Pocket ("Cep"): a small, global collection of reference images (periodic table, formula sheet…)
// the student can float over any notebook as stickers. Never inserted into a notebook.
//
//   Application Support/Pocket/
//     index.json            [PocketItem] (+ index.json.bak, written first)
//     images/<uuid>.heic    the stored image (JPEG fallback "<uuid>.jpg"), longest side ≤ 4096 px
//
// Under `-uitest` the store lives in a fresh temp folder and is seeded with two samples.
//
// Editor API (lasso "Save to Pocket"):
//
//     PocketStore.shared.add(image: renderedSelection, title: nil)
//
// Returns immediately with the new item; encoding and the disk write happen off the main thread.

/// One saved reference image.
struct PocketItem: Identifiable, Codable, Hashable {
    var id: UUID
    var title: String
    var createdAt: Date
    /// File name inside `PocketStore.imagesFolder`.
    var imageFile: String
    /// Image width / height.
    var aspect: Double
    /// Last floating frame of the sticker in `PocketLayer` coordinates (points). nil = default placement.
    var lastFrame: CodableRect?
    /// Pinned stickers stay on screen when the drawer closes (and come back on the next launch).
    var pinned: Bool
    /// Sticker opacity, 0.5…1.
    var opacity: Double
}

@MainActor
final class PocketStore: ObservableObject {
    static let shared = PocketStore()

    /// Drawer order (index 0 first).
    @Published private(set) var items: [PocketItem] = []
    /// Stickers currently floating, back to front. In memory; pinned items are restored at launch.
    @Published private(set) var openIDs: [UUID] = []
    /// Last deleted item while its undo window (6 s) is open.
    @Published private(set) var recentlyDeleted: PocketItem?
    /// Number of imports still being decoded / written (drawer shows a placeholder cell).
    @Published private(set) var importsInFlight = 0

    let root: URL
    var imagesFolder: URL { root.appendingPathComponent("images", isDirectory: true) }
    private var indexURL: URL { root.appendingPathComponent("index.json") }

    private let io = DispatchQueue(label: "flowpen.pocket.io", qos: .utility)
    /// Images added by `add(image:)` that are not on disk yet (display reads from here meanwhile).
    private var pending: [UUID: UIImage] = [:]
    private let cache = NSCache<NSString, UIImage>()
    private var saveWork: DispatchWorkItem?
    private var purgeTask: Task<Void, Never>?
    private var deletedIndex = 0
    private var backgroundObserver: NSObjectProtocol?

    init(root: URL? = nil) {
        let fm = FileManager.default
        if let root {
            self.root = root
        } else if TestMode.isUITest {
            self.root = fm.temporaryDirectory.appendingPathComponent("PocketUITest-\(UUID().uuidString)", isDirectory: true)
        } else {
            self.root = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Pocket", isDirectory: true)
        }
        try? fm.createDirectory(at: imagesFolder, withIntermediateDirectories: true)
        cache.totalCostLimit = 64 * 1024 * 1024
        cache.countLimit = 120

        load()
        if TestMode.isUITest && items.isEmpty { seedSamples() }
        openIDs = items.filter(\.pinned).map(\.id)
        purgeOrphans()

        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flush() }
        }
    }

    // MARK: Public API

    /// Saves an image to the Pocket and returns the new item (inserted first in the drawer).
    /// Cheap on the main thread: downscaling, HEIC encoding and the write run in the background.
    /// `title` nil or blank → a dated default ("Snippet · 15 Dec, 14:30").
    @discardableResult
    func add(image: UIImage, title: String? = nil) -> PocketItem {
        let id = UUID()
        let px = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let aspect = px.height > 0 ? Double(px.width / px.height) : 1
        let item = PocketItem(id: id, title: Self.cleanTitle(title) ?? Self.defaultTitle(),
                              createdAt: Date(), imageFile: "\(id.uuidString).heic",
                              aspect: aspect, lastFrame: nil, pinned: false, opacity: 1)
        pending[id] = image
        items.insert(item, at: 0)
        scheduleSave()

        let folder = imagesFolder
        Task.detached(priority: .utility) {
            let written = PocketImaging.write(image: image, id: id, folder: folder)
            await MainActor.run { self.finishPendingWrite(id: id, written: written) }
        }
        return item
    }

    /// Imports image data (Photos). Decoding and encoding run off the main thread.
    @discardableResult
    func add(imageData: Data, title: String?) async -> PocketItem? {
        let id = UUID(), folder = imagesFolder
        importsInFlight += 1
        defer { importsInFlight -= 1 }
        let written = await Task.detached(priority: .userInitiated) {
            CGImageSourceCreateWithData(imageData as CFData, nil).flatMap {
                PocketImaging.importImage(source: $0, id: id, folder: folder)
            }
        }.value
        return insertImported(id: id, written: written, title: title)
    }

    /// Imports an image file (Files). Security-scoped URLs are handled.
    @discardableResult
    func add(imageAt url: URL, title: String?) async -> PocketItem? {
        let id = UUID(), folder = imagesFolder
        importsInFlight += 1
        defer { importsInFlight -= 1 }
        let written = await Task.detached(priority: .userInitiated) { () -> PocketImaging.Written? in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return PocketImaging.importImage(source: src, id: id, folder: folder)
        }.value
        return insertImported(id: id, written: written,
                              title: title ?? url.deletingPathExtension().lastPathComponent)
    }

    /// Imports one page (0-based) of a PDF, rendered at ~2400 px on its long side.
    @discardableResult
    func add(pdfAt url: URL, pageIndex: Int, title: String?) async -> PocketItem? {
        let id = UUID(), folder = imagesFolder
        importsInFlight += 1
        defer { importsInFlight -= 1 }
        let written = await Task.detached(priority: .userInitiated) { () -> PocketImaging.Written? in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let cg = PocketImaging.renderPDFPage(url: url, index: pageIndex, longSide: 2400) else { return nil }
            return PocketImaging.write(cgImage: cg, id: id, folder: folder)
        }.value
        return insertImported(id: id, written: written, title: title)
    }

    func rename(_ id: UUID, to title: String) {
        guard let i = index(of: id), let t = Self.cleanTitle(title) else { return }
        items[i].title = t
        scheduleSave()
    }

    /// Removes the item; `undoDelete()` brings it back within 6 s, after that the file is deleted.
    func delete(_ id: UUID) {
        guard let i = index(of: id) else { return }
        commitDeletion()
        let item = items.remove(at: i)
        openIDs.removeAll { $0 == id }
        recentlyDeleted = item
        deletedIndex = i
        scheduleSave()
        purgeTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            self?.commitDeletion()
        }
    }

    func undoDelete() {
        guard let item = recentlyDeleted else { return }
        purgeTask?.cancel()
        recentlyDeleted = nil
        items.insert(item, at: min(deletedIndex, items.count))
        scheduleSave()
    }

    /// Ends the undo window now (e.g. when the drawer closes).
    func commitDeletion() {
        purgeTask?.cancel()
        purgeTask = nil
        guard let item = recentlyDeleted else { return }
        recentlyDeleted = nil
        pending[item.id] = nil
        let url = imagesFolder.appendingPathComponent(item.imageFile)
        io.async { try? FileManager.default.removeItem(at: url) }
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
        scheduleSave()
    }

    /// Moves `id` to the position of `targetID` (drag-to-reorder in the drawer grid).
    func move(_ id: UUID, to targetID: UUID) {
        guard id != targetID, let from = index(of: id), let to = index(of: targetID) else { return }
        items.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        scheduleSave()
    }

    // MARK: Stickers

    func isOpen(_ id: UUID) -> Bool { openIDs.contains(id) }

    /// Floats the sticker (or brings it to the front if it is already open).
    func open(_ id: UUID) {
        guard index(of: id) != nil else { return }
        openIDs.removeAll { $0 == id }
        openIDs.append(id)
    }

    /// Closing a sticker also unpins it.
    func close(_ id: UUID) {
        openIDs.removeAll { $0 == id }
        if let i = index(of: id), items[i].pinned {
            items[i].pinned = false
            scheduleSave()
        }
    }

    func bringToFront(_ id: UUID) {
        guard openIDs.last != id, openIDs.contains(id) else { return }
        openIDs.removeAll { $0 == id }
        openIDs.append(id)
    }

    func setFrame(_ id: UUID, _ frame: CGRect) {
        guard let i = index(of: id) else { return }
        items[i].lastFrame = CodableRect(frame)
        scheduleSave()
    }

    func setPinned(_ id: UUID, _ pinned: Bool) {
        guard let i = index(of: id) else { return }
        items[i].pinned = pinned
        scheduleSave()
    }

    func setOpacity(_ id: UUID, _ opacity: Double) {
        guard let i = index(of: id) else { return }
        items[i].opacity = min(max(opacity, 0.5), 1)
        scheduleSave()
    }

    // MARK: Images

    /// Downsampled image for display, decoded off the main thread and cached.
    /// `maxPixel` is rounded up to a bucket (256…4096) so resizing does not re-decode constantly.
    func image(for item: PocketItem, maxPixel: CGFloat) async -> UIImage? {
        let bucket = PocketImaging.bucket(maxPixel)
        let key = Self.cacheKey(item.id, bucket)
        if let hit = cache.object(forKey: key) { return hit }
        let result: UIImage?
        if let p = pending[item.id] {
            result = await Task.detached(priority: .userInitiated) { PocketImaging.downsample(p, maxPixel: bucket) }.value
        } else {
            let url = imagesFolder.appendingPathComponent(item.imageFile)
            result = await Task.detached(priority: .userInitiated) { PocketImaging.downsample(url: url, maxPixel: bucket) }.value
        }
        if let result {
            let cost = Int(result.size.width * result.size.height * result.scale * result.scale * 4)
            cache.setObject(result, forKey: key, cost: cost)
        }
        return result
    }

    /// Synchronous cache peek (no decoding) — avoids a placeholder flash for already-loaded images.
    func cachedImage(for item: PocketItem, maxPixel: CGFloat) -> UIImage? {
        cache.object(forKey: Self.cacheKey(item.id, PocketImaging.bucket(maxPixel)))
    }

    // MARK: Persistence

    private func index(of id: UUID) -> Int? { items.firstIndex { $0.id == id } }

    private static func cacheKey(_ id: UUID, _ bucket: CGFloat) -> NSString {
        "\(id.uuidString)-\(Int(bucket))" as NSString
    }

    private func load() {
        let fm = FileManager.default
        let decode: (URL) -> [PocketItem]? = { url in
            (try? Data(contentsOf: url)).flatMap { try? JSONDecoder.flowpen.decode([PocketItem].self, from: $0) }
        }
        let list = decode(indexURL) ?? decode(indexURL.appendingPathExtension("bak")) ?? []
        // Drop entries whose image never made it to disk (app killed mid-write).
        items = list.filter { fm.fileExists(atPath: imagesFolder.appendingPathComponent($0.imageFile).path) }
        if items.count != list.count { scheduleSave() }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flush() }
        }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    /// Writes index.json now (atomic; backup first). Called debounced and when the app backgrounds.
    func flush() {
        saveWork?.cancel()
        saveWork = nil
        // Items still being encoded are saved too; load() drops them if the file never arrives.
        guard let data = try? JSONEncoder.flowpen.encode(items) else { return }
        let url = indexURL
        io.async {
            try? data.write(to: url.appendingPathExtension("bak"), options: .atomic)
            try? data.write(to: url, options: .atomic)
        }
    }

    private func finishPendingWrite(id: UUID, written: PocketImaging.Written?) {
        pending[id] = nil
        guard let i = index(of: id) else {
            // Deleted (and committed) before the write finished: remove the orphan file.
            if let written, recentlyDeleted?.id != id {
                let url = imagesFolder.appendingPathComponent(written.file)
                io.async { try? FileManager.default.removeItem(at: url) }
            } else if let written, recentlyDeleted?.id == id {
                recentlyDeleted?.imageFile = written.file
            }
            return
        }
        guard let written else {
            items.remove(at: i)
            openIDs.removeAll { $0 == id }
            scheduleSave()
            return
        }
        if items[i].imageFile != written.file {
            items[i].imageFile = written.file
            scheduleSave()
        }
    }

    private func insertImported(id: UUID, written: PocketImaging.Written?, title: String?) -> PocketItem? {
        guard let written else { return nil }
        let item = PocketItem(id: id, title: Self.cleanTitle(title) ?? Self.defaultTitle(),
                              createdAt: Date(), imageFile: written.file, aspect: written.aspect,
                              lastFrame: nil, pinned: false, opacity: 1)
        items.insert(item, at: 0)
        scheduleSave()
        return item
    }

    /// Removes image files no index entry points to (deletes interrupted by a quit).
    private func purgeOrphans() {
        let keep = Set(items.map(\.imageFile))
        let folder = imagesFolder
        io.async {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(atPath: folder.path) else { return }
            for f in files where !keep.contains(f) {
                try? fm.removeItem(at: folder.appendingPathComponent(f))
            }
        }
    }

    private static func cleanTitle(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return String(t.prefix(80))
    }

    private static func defaultTitle() -> String {
        let base = String(localized: "Snippet", table: "Pocket")
        return "\(base) · \(Date().formatted(date: .abbreviated, time: .shortened))"
    }
}

// MARK: - Imaging (thread-safe, no main-actor state)

enum PocketImaging {
    struct Written { var file: String; var aspect: Double }

    /// Longest side kept on disk.
    static let maxStoredPixel: CGFloat = 4096

    static func bucket(_ px: CGFloat) -> CGFloat {
        var b: CGFloat = 256
        while b < px && b < maxStoredPixel { b *= 2 }
        return b
    }

    /// ImageIO thumbnail of a file: never decodes the full image.
    static func downsample(url: URL, maxPixel: CGFloat) -> UIImage? {
        let opts = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let src = CGImageSourceCreateWithURL(url as CFURL, opts) else { return nil }
        return thumbnail(src, maxPixel: maxPixel).map { UIImage(cgImage: $0) }
    }

    static func downsample(_ image: UIImage, maxPixel: CGFloat) -> UIImage? {
        let px = max(image.size.width * image.scale, image.size.height * image.scale)
        guard px > maxPixel, px > 0 else { return image }
        let k = maxPixel / px
        let size = CGSize(width: (image.size.width * image.scale * k).rounded(),
                          height: (image.size.height * image.scale * k).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func thumbnail(_ src: CGImageSource, maxPixel: CGFloat) -> CGImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxPixel)
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }

    /// Imported image → oriented, ≤ 4096 px, encoded to disk.
    static func importImage(source: CGImageSource, id: UUID, folder: URL) -> Written? {
        guard CGImageSourceGetCount(source) > 0,
              let cg = thumbnail(source, maxPixel: maxStoredPixel) else { return nil }
        return write(cgImage: cg, id: id, folder: folder)
    }

    static func write(image: UIImage, id: UUID, folder: URL) -> Written? {
        // Render through UIKit so orientation and CIImage-backed images are handled; caps the size.
        guard let small = downsample(image, maxPixel: maxStoredPixel) else { return nil }
        let cg: CGImage?
        if let c = small.cgImage, small.imageOrientation == .up {
            cg = c
        } else {
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let size = CGSize(width: small.size.width * small.scale, height: small.size.height * small.scale)
            cg = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                small.draw(in: CGRect(origin: .zero, size: size))
            }.cgImage
        }
        guard let cg else { return nil }
        return write(cgImage: cg, id: id, folder: folder)
    }

    /// HEIC (keeps alpha), falling back to JPEG flattened on white where HEIC encoding is unavailable.
    static func write(cgImage: CGImage, id: UUID, folder: URL) -> Written? {
        guard cgImage.width > 0, cgImage.height > 0 else { return nil }
        let aspect = Double(cgImage.width) / Double(cgImage.height)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let heic = "\(id.uuidString).heic"
        if encode(cgImage, type: UTType.heic, quality: 0.8, to: folder.appendingPathComponent(heic)) {
            return Written(file: heic, aspect: aspect)
        }
        let jpg = "\(id.uuidString).jpg"
        let flat = flattened(cgImage) ?? cgImage
        if encode(flat, type: UTType.jpeg, quality: 0.85, to: folder.appendingPathComponent(jpg)) {
            return Written(file: jpg, aspect: aspect)
        }
        return nil
    }

    private static func encode(_ cg: CGImage, type: UTType, quality: CGFloat, to url: URL) -> Bool {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, cg, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest), data.length > 0 else { return false }
        do { try (data as Data).write(to: url, options: .atomic); return true } catch { return false }
    }

    private static func flattened(_ cg: CGImage) -> CGImage? {
        switch cg.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return cg
        default: break
        }
        guard let ctx = CGContext(data: nil, width: cg.width, height: cg.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let r = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(r)
        ctx.draw(cg, in: r)
        return ctx.makeImage()
    }

    static func pdfPageCount(url: URL) -> Int {
        CGPDFDocument(url as CFURL)?.numberOfPages ?? 0
    }

    /// Renders a PDF page (0-based) on white with CoreGraphics (thread-safe), honouring rotation.
    static func renderPDFPage(url: URL, index: Int, longSide: CGFloat) -> CGImage? {
        guard let doc = CGPDFDocument(url as CFURL), !doc.isEncrypted || doc.isUnlocked,
              let page = doc.page(at: index + 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let rotated = page.rotationAngle % 180 != 0
        let size = rotated ? CGSize(width: box.height, height: box.width) : box.size
        let k = longSide / max(size.width, size.height)
        let w = Int((size.width * k).rounded()), h = Int((size.height * k).rounded())
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(UIColor.white.cgColor)
        ctx.fill(rect)
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: k, y: k)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size),
                                                 rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }
}

// MARK: - UI-test samples

extension PocketStore {
    /// Two deterministic samples drawn with CoreGraphics, written synchronously (test mode only).
    fileprivate func seedSamples() {
        var samples: [(String, UIImage)] = [
            ("Periodic table", PocketSamples.periodicTable()),
            ("Formula sheet", PocketSamples.formulaSheet())
        ]
        if MarketingDemo.isOn { samples.insert(("Unit circle", MarketingDemo.unitCircle()), at: 1) }
        for (title, image) in samples.reversed() {
            let id = UUID()
            guard let cg = image.cgImage,
                  let w = PocketImaging.write(cgImage: cg, id: id, folder: imagesFolder) else { continue }
            items.insert(PocketItem(id: id, title: title, createdAt: Date(), imageFile: w.file, aspect: w.aspect,
                                    lastFrame: nil, pinned: false, opacity: 1), at: 0)
        }
        scheduleSave()
    }
}

enum PocketSamples {
    private static let symbols = """
    H He Li Be B C N O F Ne Na Mg Al Si P S Cl Ar K Ca Sc Ti V Cr Mn Fe Co Ni Cu Zn Ga Ge As Se Br Kr \
    Rb Sr Y Zr Nb Mo Tc Ru Rh Pd Ag Cd In Sn Sb Te I Xe Cs Ba La Ce Pr Nd Pm Sm Eu Gd Tb Dy Ho Er Tm Yb Lu \
    Hf Ta W Re Os Ir Pt Au Hg Tl Pb Bi Po At Rn Fr Ra Ac Th Pa U Np Pu Am Cm Bk Cf Es Fm Md No Lr \
    Rf Db Sg Bh Hs Mt Ds Rg Cn Nh Fl Mc Lv Ts Og
    """.split(separator: " ").map(String.init)

    /// (row, column) in an 18-column table; rows 8–9 hold the lanthanides / actinides.
    private static func position(_ z: Int) -> (row: Int, col: Int) {
        switch z {
        case 1: return (0, 0)
        case 2: return (0, 17)
        case 3...4: return (1, z - 3)
        case 5...10: return (1, z - 5 + 12)
        case 11...12: return (2, z - 11)
        case 13...18: return (2, z - 13 + 12)
        case 19...36: return (3, z - 19)
        case 37...54: return (4, z - 37)
        case 55...56: return (5, z - 55)
        case 57...71: return (8, z - 57 + 2)
        case 72...86: return (5, z - 72 + 3)
        case 87...88: return (6, z - 87)
        case 89...103: return (9, z - 89 + 2)
        default: return (6, z - 104 + 3)
        }
    }

    private static func tint(z: Int, row: Int, col: Int) -> UIColor {
        if row >= 8 { return UIColor(red: 0.34, green: 0.24, blue: 0.45, alpha: 0.18) }    // f-block, plum
        if z == 1 || col == 17 { return UIColor(red: 0.29, green: 0.32, blue: 0.37, alpha: 0.14) } // slate
        if col <= 1 { return UIColor(red: 0.71, green: 0.33, blue: 0.23, alpha: 0.18) }    // s-block, coral
        if col <= 11 { return UIColor(red: 0.12, green: 0.39, blue: 0.38, alpha: 0.16) }   // d-block, lagoon
        return UIColor(red: 0.78, green: 0.56, blue: 0.17, alpha: 0.20)                    // p-block, ochre
    }

    static func periodicTable() -> UIImage {
        let cell: CGFloat = 92, pad: CGFloat = 40, gap: CGFloat = 4, header: CGFloat = 90
        let size = CGSize(width: pad * 2 + cell * 18, height: header + pad + cell * 10 - cell * 0.5 + pad)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let ink = UIColor(red: 0.106, green: 0.098, blue: 0.082, alpha: 1)
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(red: 1, green: 0.992, blue: 0.973, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ("Periodic table of the elements" as NSString).draw(
                at: CGPoint(x: pad, y: 26),
                withAttributes: [.font: UIFont.systemFont(ofSize: 40, weight: .semibold), .foregroundColor: ink])
            let symFont = UIFont.systemFont(ofSize: 34, weight: .semibold)
            let numFont = UIFont.monospacedSystemFont(ofSize: 15, weight: .medium)
            let rule = UIColor(red: 0.84, green: 0.80, blue: 0.73, alpha: 1)
            for (i, sym) in symbols.enumerated() {
                let z = i + 1
                let p = position(z)
                let extra: CGFloat = p.row >= 8 ? -cell * 0.5 : 0
                let r = CGRect(x: pad + CGFloat(p.col) * cell, y: header + CGFloat(p.row) * cell + extra,
                               width: cell, height: cell).insetBy(dx: gap / 2, dy: gap / 2)
                tint(z: z, row: p.row, col: p.col).setFill()
                // `fill(_:)` uses the copy blend mode (UIRectFill): translucent tints would punch to black.
                ctx.fill(r, blendMode: .normal)
                rule.setStroke()
                ctx.cgContext.setLineWidth(1.5)
                ctx.cgContext.stroke(r)
                ("\(z)" as NSString).draw(at: CGPoint(x: r.minX + 7, y: r.minY + 5),
                                          withAttributes: [.font: numFont, .foregroundColor: ink.withAlphaComponent(0.7)])
                let s = sym as NSString
                let attrs: [NSAttributedString.Key: Any] = [.font: symFont, .foregroundColor: ink]
                let sz = s.size(withAttributes: attrs)
                s.draw(at: CGPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2 + 8), withAttributes: attrs)
            }
        }
    }

    static func formulaSheet() -> UIImage {
        let size = CGSize(width: 1200, height: 1560)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let ink = UIColor(red: 0.106, green: 0.098, blue: 0.082, alpha: 1)
        let rule = UIColor(red: 0.84, green: 0.80, blue: 0.73, alpha: 1)
        let sections: [(String, [String])] = [
            ("ALGEBRA", ["(a + b)² = a² + 2ab + b²", "a² − b² = (a − b)(a + b)",
                         "x = (−b ± √(b² − 4ac)) / 2a", "logₐ(xy) = logₐx + logₐy"]),
            ("TRIGONOMETRY", ["sin²x + cos²x = 1", "sin 2x = 2 sin x cos x",
                              "cos 2x = cos²x − sin²x", "tan x = sin x / cos x"]),
            ("CALCULUS", ["d/dx xⁿ = n·xⁿ⁻¹", "d/dx eˣ = eˣ    d/dx ln x = 1/x",
                          "∫ xⁿ dx = xⁿ⁺¹/(n + 1) + C", "(fg)′ = f′g + fg′"]),
            ("PHYSICS", ["F = m·a", "v = v₀ + a·t", "x = v₀t + ½at²", "PV = nRT"])
        ]
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(red: 1, green: 0.992, blue: 0.973, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            ("Formula sheet" as NSString).draw(
                at: CGPoint(x: 70, y: 56),
                withAttributes: [.font: UIFont.systemFont(ofSize: 56, weight: .semibold), .foregroundColor: ink])
            ink.setFill()
            ctx.fill(CGRect(x: 70, y: 140, width: size.width - 140, height: 3))
            var y: CGFloat = 180
            let eyebrow: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 22, weight: .medium), .kern: 2.4,
                .foregroundColor: ink.withAlphaComponent(0.6)]
            let body: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 38, weight: .regular), .foregroundColor: ink]
            for (title, lines) in sections {
                (title as NSString).draw(at: CGPoint(x: 70, y: y), withAttributes: eyebrow)
                y += 44
                for line in lines {
                    (line as NSString).draw(at: CGPoint(x: 70, y: y), withAttributes: body)
                    y += 58
                }
                y += 12
                rule.setFill()
                ctx.fill(CGRect(x: 70, y: y, width: size.width - 140, height: 2))
                y += 26
            }
        }
    }
}
