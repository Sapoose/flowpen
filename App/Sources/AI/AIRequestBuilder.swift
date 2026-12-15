import UIKit

/// JPEGs sent with the first turn of a thread.
struct AIImages {
    var crop: Data
    /// Full page with the selection outlined. nil for whole-page questions (the crop *is* the page).
    var page: Data?
}

/// Renders and encodes the images, and builds the JSON body for POST /v1/ask.
enum AIRequestBuilder {
    static let maxSide: CGFloat = 1568
    static let cropTargetSide: CGFloat = 1400
    static let maxRenderScale: CGFloat = 4
    /// The editor caps renders around 12 MP; stay under it.
    static let maxRenderPixels: CGFloat = 11_500_000
    static let jpegQuality: CGFloat = 0.75
    static let pageTextLimit = 3000

    /// Renders on the main actor (the provider is main-actor bound) at exactly the scales needed,
    /// then crops, outlines and JPEG-encodes off the main thread. `provider` is borrowed only for the
    /// synchronous render calls, so a closed notebook is not kept alive by a pending request.
    @MainActor
    static func makeImages(provider: AIPageProvider?, pageID: UUID, region: CGRect, isFullPage: Bool,
                           outline: [CGPoint]? = nil) async -> AIImages? {
        guard let provider, let size = provider.pageSize(of: pageID), size.width > 0, size.height > 0 else { return nil }
        let longest = max(size.width, size.height)
        let pixelCap = (maxRenderPixels / max(1, size.width * size.height)).squareRoot()
        // Full page: longest side ≤ 1568 px.
        let pageScale = min(maxSide / longest, maxRenderScale, pixelCap)

        guard let pageImage = cgImage(provider.renderPage(pageID, scale: pageScale)) else { return nil }

        if isFullPage {
            return await Task.detached(priority: .userInitiated) {
                guard let data = jpeg(pageImage) else { return nil }
                return AIImages(crop: data, page: nil)
            }.value
        }

        // Padded crop rect in page points.
        let cropRect = Self.cropRect(region: region, pageSize: size)
        guard !cropRect.isNull, cropRect.width >= 1, cropRect.height >= 1 else { return nil }

        // Crop: scale chosen from the region so its longest side ≈ 1400 px (never above the pixel cap).
        let cropScale = min(maxRenderScale, pixelCap, max(pageScale, cropTargetSide / max(cropRect.width, cropRect.height)))
        let cropSource: CGImage
        if cropScale > pageScale * 1.05, let hi = cgImage(provider.renderPage(pageID, scale: cropScale)) {
            cropSource = hi
        } else {
            cropSource = pageImage
        }
        let sourceScale = CGFloat(cropSource.width) / size.width

        return await Task.detached(priority: .userInitiated) {
            let px = CGRect(x: cropRect.minX * sourceScale, y: cropRect.minY * sourceScale,
                            width: cropRect.width * sourceScale, height: cropRect.height * sourceScale).integral
            guard let cropped = cropSource.cropping(to: px),
                  let cropData = jpeg(downscaled(cropped, maxSide: maxSide)) else { return nil }
            let toPixels = CGAffineTransform(scaleX: CGFloat(pageImage.width) / size.width,
                                             y: CGFloat(pageImage.height) / size.height)
            let outlined = Self.outline(pageImage, region: region.applying(toPixels),
                                        freehand: outline?.map { $0.applying(toPixels) })
            return AIImages(crop: cropData, page: outlined.flatMap { jpeg($0) })
        }.value
    }

    /// The padded rectangle (page points) that the crop image shows. Check boxes from the model
    /// are fractions of this rectangle.
    static func cropRect(region: CGRect, pageSize: CGSize) -> CGRect {
        let pad = max(region.width, region.height) * 0.04 + 4
        return region.insetBy(dx: -pad, dy: -pad).intersection(CGRect(origin: .zero, size: pageSize))
    }

    // MARK: Image helpers (thread-safe)

    /// CGImage for a rendered page; redraws only if the image isn't CGImage-backed.
    static func cgImage(_ image: UIImage?) -> CGImage? {
        guard let image else { return nil }
        if let cg = image.cgImage { return cg }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(at: .zero)
        }.cgImage
    }

    static func jpeg(_ image: CGImage) -> Data? {
        UIImage(cgImage: image).jpegData(compressionQuality: jpegQuality)
    }

    static func downscaled(_ image: CGImage, maxSide: CGFloat) -> CGImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let longest = max(w, h)
        guard longest > maxSide else { return image }
        let k = maxSide / longest
        let size = CGSize(width: (w * k).rounded(), height: (h * k).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let img = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }
        return img.cgImage ?? image
    }

    /// Marks what the student circled on the full page (pixel coordinates of `image`): the exact
    /// freehand loop when known (plus a faint box for the crop that was sent), else a rounded rect.
    static func outline(_ image: CGImage, region: CGRect, freehand: [CGPoint]? = nil) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let line = max(4, max(size.width, size.height) * 0.006)
        let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
            let violet = UIColor(red: 0x8B / 255, green: 0x5C / 255, blue: 0xF6 / 255, alpha: 1)
            if let pts = freehand, pts.count >= 3 {
                let box = UIBezierPath(rect: region)
                violet.withAlphaComponent(0.35).setStroke()
                box.lineWidth = max(1, line / 3)
                box.stroke()
                // Thin, semi-transparent loop with almost no fill, so a word it crosses stays legible.
                let loop = UIBezierPath()
                loop.move(to: pts[0])
                for p in pts.dropFirst() { loop.addLine(to: p) }
                loop.close()
                loop.lineJoinStyle = .round
                loop.lineCapStyle = .round
                violet.withAlphaComponent(0.05).setFill()
                loop.fill()
                violet.withAlphaComponent(0.45).setStroke()
                loop.lineWidth = max(2, min(3, size.width / 600))
                loop.stroke()
                return
            }
            let r = region.insetBy(dx: -line * 1.5, dy: -line * 1.5)
            let path = UIBezierPath(roundedRect: r, cornerRadius: line * 3)
            UIColor(red: 0x8B / 255, green: 0x5C / 255, blue: 0xF6 / 255, alpha: 0.12).setFill()
            path.fill()
            UIColor(red: 0x8B / 255, green: 0x5C / 255, blue: 0xF6 / 255, alpha: 1).setStroke()
            path.lineWidth = line
            path.stroke()
            _ = ctx
        }
        return img.cgImage
    }

    // MARK: Body

    static func imageBlock(_ data: Data) -> [String: Any] {
        ["type": "image",
         "source": ["type": "base64", "media_type": "image/jpeg", "data": data.base64EncodedString()]]
    }

    /// Text block of the first user turn.
    static func firstTurnText(action: AIQuickAction, pageNumber: Int?, isFullPage: Bool,
                              pageText: String?, question: String?) -> String {
        var lines: [String] = []
        lines.append("Action: \(action.promptLabel)")
        if let n = pageNumber { lines.append("Page: \(n)") }
        lines.append(isFullPage
                     ? "Selection: the whole page (image 1)."
                     : "Selection: image 1 is what the student circled; image 2 is the whole page with the selection outlined in violet.")
        if let q = question?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty {
            lines.append("Student's question: \(q)")
        }
        if let text = pageText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let clipped = text.count > pageTextLimit ? String(text.prefix(pageTextLimit)) + " …" : text
            lines.append("Extracted page text (may be imperfect):\n\"\"\"\n\(clipped)\n\"\"\"")
        }
        return lines.joined(separator: "\n")
    }

    /// Builds Anthropic-format messages for a thread. Images go only in the first user turn.
    /// `firstText` is the text block for turn 1 (rebuilt on every request).
    /// `attachments`: handwritten-reply JPEGs per user message id (sent as an image + text turn).
    static func messages(for thread: AIThread, images: AIImages, firstText: String,
                         attachments: [UUID: Data] = [:]) -> [[String: Any]] {
        var out: [[String: Any]] = []
        // A second opinion leaves two assistant turns in a row; the API needs alternating roles,
        // so only the later one is sent.
        var msgs: [AIMessage] = []
        for m in thread.messages {
            if m.role == .assistant, msgs.last?.role == .assistant { msgs.removeLast() }
            msgs.append(m)
        }
        for (i, msg) in msgs.enumerated() {
            if i == 0 && msg.role == .user {
                var content: [[String: Any]] = [imageBlock(images.crop)]
                if let page = images.page { content.append(imageBlock(page)) }
                content.append(["type": "text", "text": firstText])
                out.append(["role": "user", "content": content])
            } else if msg.role == .user, let drawing = attachments[msg.id] {
                let text = msg.text.isEmpty ? "…" : msg.text
                out.append(["role": "user", "content": [imageBlock(drawing), ["type": "text", "text": text]]])
            } else {
                let text = msg.text.isEmpty ? "…" : msg.text
                out.append(["role": msg.role.rawValue, "content": text])
            }
        }
        return out
    }

    static func body(mode: String, tier: String?, pageInfo: String, messages: [[String: Any]]) -> [String: Any] {
        var b: [String: Any] = [
            "mode": mode,
            "lang": AIL.answerLanguage,
            "pageInfo": pageInfo,
            "messages": messages,
            // The worker asks the model for a trailing ```followups block (hidden by the renderer).
            "followups": true
        ]
        if let tier { b["tier"] = tier }
        return b
    }
}
