import SwiftUI
import PencilKit

/// Renders a handwritten reply to JPEG for the request and a small data-URL thumbnail for the
/// conversation. Thread-safe helpers (no UI state).
enum AIDrawingRenderer {
    /// White-background JPEG of the drawing's used area (plus margin), longest side ≤ 1568 px.
    static func jpeg(from drawing: PKDrawing, canvasSize: CGSize) -> Data? {
        guard !drawing.strokes.isEmpty else { return nil }
        var rect = drawing.bounds.insetBy(dx: -24, dy: -24)
            .intersection(CGRect(origin: .zero, size: canvasSize))
        if rect.isNull || rect.width < 40 || rect.height < 40 { rect = CGRect(origin: .zero, size: canvasSize) }
        let scale = min(3, AIRequestBuilder.maxSide / max(rect.width, rect.height))
        // Draw in light mode so black ink stays black on white paper.
        var image = UIImage()
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: rect, scale: scale)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded())
        let flat = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return flat.jpegData(compressionQuality: AIRequestBuilder.jpegQuality)
    }

    /// ~360 px JPEG as a data URL, small enough to pass to the web renderer.
    static func thumbnailDataURL(jpeg: Data) -> String? {
        guard let img = UIImage(data: jpeg) else { return nil }
        let k = min(1, 360 / max(1, max(img.size.width, img.size.height)))
        let size = CGSize(width: max(1, img.size.width * k), height: max(1, img.size.height * k))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let small = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            img.draw(in: CGRect(origin: .zero, size: size))
        }
        guard let data = small.jpegData(compressionQuality: 0.6) else { return nil }
        return "data:image/jpeg;base64," + data.base64EncodedString()
    }
}

/// Blank paper canvas for a handwritten reply. Slides up over the answer area inside the same
/// sheet / panel / card. Pencil or finger. Clear · Undo · Cancel · Send.
struct AIDrawPad: View {
    /// The guided step being answered (shown in a band above the paper); nil = free reply.
    var context: String? = nil
    var onCancel: () -> Void
    /// (jpeg, thumbnail data URL)
    var onSend: (Data, String?) -> Void

    @State private var drawing = PKDrawing()
    @State private var canvasSize: CGSize = .zero
    @State private var undoTick = 0
    @State private var clearTick = 0

    var body: some View {
        VStack(spacing: 0) {
            if let context, !context.isEmpty {
                // Which step the student is answering.
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    AIEyebrow(text: AIL.a("Your step"))
                    Text(context)
                        .font(Theme.Font.callout)
                        .foregroundStyle(Theme.Colors.textPrimary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Theme.Colors.surfaceSunken)
                .accessibilityIdentifier("aiDrawContext")
                AIHairline()
            }
            HStack(spacing: 8) {
                Text(context == nil ? AIL.a("Write or draw your reply") : AIL.a("Write it yourself"))
                    .font(Theme.Font.footnote)
                    .foregroundStyle(Theme.Colors.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                padButton(AIL.a("Undo"), symbol: "arrow.uturn.backward", id: "aiDrawUndo") { undoTick += 1 }
                    .disabled(drawing.strokes.isEmpty)
                padButton(AIL.a("Clear"), symbol: "trash", id: "aiDrawClear") { clearTick += 1 }
                    .disabled(drawing.strokes.isEmpty)
            }
            .padding(.horizontal, 12)
            .frame(height: 44)
            AIHairline()
            AIPaperCanvas(drawing: $drawing, undoTick: undoTick, clearTick: clearTick)
                .background(AIDotPaper())
                .background(GeometryReader { g in
                    Color.clear.onAppear { canvasSize = g.size }
                        .onChange(of: g.size) { canvasSize = $0 }
                })
                .accessibilityIdentifier("aiDrawCanvas")
            AIHairline()
            HStack(spacing: 10) {
                Button(action: onCancel) {
                    AIOutlinedButtonLabel(title: AIL.a("Cancel"), symbol: nil)
                }
                .buttonStyle(AIChipButtonStyle())
                .accessibilityIdentifier("aiDrawCancel")
                Spacer()
                Button(action: send) {
                    Label(context == nil ? AIL.a("Send drawing") : AIL.a("Send and check"), systemImage: "arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Theme.Colors.onAi)
                        .padding(.horizontal, 14)
                        .frame(height: 38)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.Colors.ai))
                        .opacity(drawing.strokes.isEmpty ? 0.3 : 1)
                }
                .buttonStyle(AIChipButtonStyle(prominent: true))
                .disabled(drawing.strokes.isEmpty)
                .accessibilityIdentifier("aiDrawSend")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .background(Theme.Colors.surface)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiDrawPad")
    }

    private func padButton(_ label: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(Theme.Colors.textSecondary)
                .frame(width: 36, height: 36)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }

    private func send() {
        let d = drawing, size = canvasSize
        guard !d.strokes.isEmpty else { return }
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> (Data, String?)? in
                guard let jpeg = AIDrawingRenderer.jpeg(from: d, canvasSize: size) else { return nil }
                return (jpeg, AIDrawingRenderer.thumbnailDataURL(jpeg: jpeg))
            }.value
            if let result { onSend(result.0, result.1) }
        }
    }
}

/// White PKCanvasView with a black pen; finger drawing allowed.
private struct AIPaperCanvas: UIViewRepresentable {
    @Binding var drawing: PKDrawing
    var undoTick: Int
    var clearTick: Int

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PKCanvasView {
        let canvas = PKCanvasView()
        // Transparent over the dotted paper (the sent image is flattened onto white).
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.overrideUserInterfaceStyle = .light
        canvas.drawingPolicy = .anyInput
        canvas.tool = PKInkingTool(.pen, color: .black, width: 3)
        canvas.alwaysBounceVertical = false
        canvas.isScrollEnabled = false
        canvas.delegate = context.coordinator
        canvas.drawing = drawing
        return canvas
    }

    static func dismantleUIView(_ canvas: PKCanvasView, coordinator: Coordinator) {
        canvas.delegate = nil
        canvas.resignFirstResponder()
    }

    func updateUIView(_ canvas: PKCanvasView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.lastUndo != undoTick {
            context.coordinator.lastUndo = undoTick
            canvas.undoManager?.undo()
            if canvas.undoManager == nil, !canvas.drawing.strokes.isEmpty {
                var d = canvas.drawing
                d.strokes.removeLast()
                canvas.drawing = d
            }
        }
        if context.coordinator.lastClear != clearTick {
            context.coordinator.lastClear = clearTick
            canvas.drawing = PKDrawing()
        }
    }

    final class Coordinator: NSObject, PKCanvasViewDelegate {
        var parent: AIPaperCanvas
        var lastUndo = 0
        var lastClear = 0
        init(_ parent: AIPaperCanvas) { self.parent = parent }

        func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
            let d = canvasView.drawing
            DispatchQueue.main.async { self.parent.drawing = d }
        }
    }
}

/// Solution paper with a faint 24 pt dot grid (light in both modes, like the page).
struct AIDotPaper: View {
    var body: some View {
        Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.Colors.solutionPaper))
            let dot = Color(hex: 0x1B1915, alpha: 0.12)
            var y: CGFloat = 12
            while y < size.height {
                var x: CGFloat = 12
                while x < size.width {
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(dot))
                    x += 24
                }
                y += 24
            }
        }
        .allowsHitTesting(false)
    }
}
