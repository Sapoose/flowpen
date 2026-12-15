import SwiftUI
import UIKit
import VisionKit
import PhotosUI

/// Builds a PDF (one page per image, 595 pt wide, page height follows the image) in the temp folder.
enum ImagePDF {
    static func make(images: [UIImage], name: String) -> URL? {
        guard !images.isEmpty else { return nil }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FlowPenImport-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>")).joined(separator: "-")
        let url = dir.appendingPathComponent((safe.isEmpty ? "Scan" : safe) + ".pdf")
        let width: CGFloat = 595
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: width, height: 842))
        do {
            try renderer.writePDF(to: url) { ctx in
                for image in images {
                    let ratio = image.size.height / max(image.size.width, 1)
                    let height = min(max(width * ratio, 200), 1600)
                    let rect = CGRect(x: 0, y: 0, width: width, height: height)
                    ctx.beginPage(withBounds: rect, pageInfo: [:])
                    UIColor.white.setFill()
                    UIRectFill(rect)
                    image.draw(in: rect)
                }
            }
            return url
        } catch {
            return nil
        }
    }
}

enum ImportSourceAvailability {
    /// VisionKit's scanner needs the camera usage string; without it the app would crash, so the button hides.
    static var canScan: Bool {
        VNDocumentCameraViewController.isSupported
            && Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil
    }
}

// MARK: - Scan (VisionKit)

struct DocumentScanner: UIViewControllerRepresentable {
    let onFinish: ([UIImage]) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let vc = VNDocumentCameraViewController()
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let parent: DocumentScanner
        init(_ parent: DocumentScanner) { self.parent = parent }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFinishWith scan: VNDocumentCameraScan) {
            let images = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
            parent.onFinish(images)
        }
        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            parent.onCancel()
        }
        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFailWithError error: Error) {
            parent.onCancel()
        }
    }
}

// MARK: - Photos (PHPicker)

struct PhotoPicker: UIViewControllerRepresentable {
    let onFinish: ([UIImage]) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = 0
        config.selection = .ordered
        let vc = PHPickerViewController(configuration: config)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: PhotoPicker
        init(_ parent: PhotoPicker) { self.parent = parent }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard !results.isEmpty else { parent.onCancel(); return }
            let group = DispatchGroup()
            var images = [UIImage?](repeating: nil, count: results.count)
            let lock = NSLock()
            for (i, r) in results.enumerated() where r.itemProvider.canLoadObject(ofClass: UIImage.self) {
                group.enter()
                r.itemProvider.loadObject(ofClass: UIImage.self) { obj, _ in
                    if let img = obj as? UIImage {
                        lock.lock(); images[i] = img; lock.unlock()
                    }
                    group.leave()
                }
            }
            group.notify(queue: .main) { [parent] in
                parent.onFinish(images.compactMap { $0 })
            }
        }
    }
}

// MARK: - Paste

enum PasteImport {
    static var hasContent: Bool {
        let pb = UIPasteboard.general
        return pb.hasImages || pb.contains(pasteboardTypes: ["com.adobe.pdf"])
    }

    /// A PDF file in the temp folder built from the pasteboard (PDF data, or images), or nil.
    static func makeFile(name: String) -> URL? {
        let pb = UIPasteboard.general
        if let data = pb.data(forPasteboardType: "com.adobe.pdf") {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FlowPenImport-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(name + ".pdf")
            if (try? data.write(to: url)) != nil { return url }
        }
        if let images = pb.images, !images.isEmpty {
            return ImagePDF.make(images: images, name: name)
        }
        return nil
    }
}
