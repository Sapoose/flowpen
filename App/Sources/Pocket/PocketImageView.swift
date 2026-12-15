import SwiftUI
import UIKit

/// Displays a Pocket image downsampled to `maxPixel` (ImageIO, off the main thread, cached).
/// When the requested size bucket changes (resize / zoom) the previous image stays until the sharper one arrives.
struct PocketImageView: View {
    let item: PocketItem
    let maxPixel: CGFloat
    var contentMode: ContentMode = .fit

    @State private var image: UIImage?

    init(item: PocketItem, maxPixel: CGFloat, contentMode: ContentMode = .fit) {
        self.item = item
        self.maxPixel = maxPixel
        self.contentMode = contentMode
        _image = State(initialValue: PocketStore.shared.cachedImage(for: item, maxPixel: maxPixel))
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .antialiased(true)
                    .aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else {
                Theme.Colors.surfaceSunken
            }
        }
        .animation(Theme.Motion.fade, value: image == nil)
        .task(id: "\(item.id.uuidString)|\(item.imageFile)|\(Int(PocketImaging.bucket(maxPixel)))") {
            if let hit = PocketStore.shared.cachedImage(for: item, maxPixel: maxPixel) {
                image = hit
                return
            }
            if let loaded = await PocketStore.shared.image(for: item, maxPixel: maxPixel), !Task.isCancelled {
                image = loaded
            }
        }
    }
}

// MARK: - PDF page choice (multi-page PDFs from Files)

/// A multi-page PDF waiting for the user to pick a page. `url` is a private temp copy.
struct PocketPDFChoice: Identifiable {
    let id = UUID()
    let url: URL
    let title: String
    let pageCount: Int
}

struct PocketPDFPagePicker: View {
    let choice: PocketPDFChoice
    let onPick: (Int) -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 180), spacing: Theme.Space.l)],
                          spacing: Theme.Space.xl) {
                    ForEach(0..<choice.pageCount, id: \.self) { i in
                        Button { onPick(i) } label: {
                            VStack(spacing: Theme.Space.s) {
                                PocketPDFThumb(url: choice.url, index: i)
                                    .frame(height: 190)
                                Text(verbatim: "\(i + 1)")
                                    .font(Theme.Font.number)
                                    .foregroundStyle(Theme.Colors.textSecondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("pocketPDFPage-\(i + 1)")
                    }
                }
                .padding(Theme.Space.xl)
            }
            .background(Theme.Colors.bg)
            .navigationTitle(Text("Choose a page", tableName: "Pocket"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel, action: onCancel) { Text("Cancel", tableName: "Pocket") }
                }
            }
        }
        .tint(Theme.Colors.accent)
    }
}

/// One rendered PDF page (CoreGraphics, background thread).
private struct PocketPDFThumb: View {
    let url: URL
    let index: Int
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay(Rectangle().strokeBorder(Theme.Colors.pageEdge, lineWidth: Theme.Line.rule))
                    .elevation(.low)
            } else {
                Rectangle().fill(Theme.Colors.surfaceSunken)
                    .aspectRatio(0.72, contentMode: .fit)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            let url = url, index = index
            let cg = await Task.detached(priority: .userInitiated) {
                PocketImaging.renderPDFPage(url: url, index: index, longSide: 380)
            }.value
            if let cg { image = UIImage(cgImage: cg) }
        }
    }
}
