import SwiftUI
import UIKit

/// A floating Pocket image. Drag by the header (or the image when not zoomed), resize from the
/// bottom-trailing handle (keeps the aspect), pinch to zoom inside, double-tap to reset the zoom.
/// Takes touches only inside its own card, so drawing elsewhere is never blocked.
struct PocketSticker: View {
    /// Named coordinate space of `PocketLayer` (gesture translations stay stable while the card moves).
    static let space = "pocketLayer"
    static let headerHeight: CGFloat = 40
    static let opacityRowHeight: CGFloat = 44
    static let minWidth: CGFloat = 160
    static let margin: CGFloat = 8

    let item: PocketItem
    let bounds: CGSize
    let fallbackFrame: CGRect
    @ObservedObject var store: PocketStore

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var dragDelta: CGSize = .zero
    @State private var isMoving = false
    @State private var resizeWidth: CGFloat?
    @State private var showOpacity = false
    @State private var liveOpacity: Double?
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panDrag: CGSize = .zero
    @State private var liftTick = 0
    @State private var settleTick = 0

    // MARK: Geometry

    private var aspect: CGFloat { CGFloat(max(item.aspect, 0.05)) }
    private var chromeHeight: CGFloat { Self.headerHeight + (showOpacity ? Self.opacityRowHeight : 0) }
    private var stored: CGRect { item.lastFrame?.cgRect ?? fallbackFrame }

    /// Card width after clamping to the layer (both axes, aspect kept).
    private func clampedWidth(_ w: CGFloat) -> CGFloat {
        let maxW = max(Self.minWidth, bounds.width - Self.margin * 2)
        let maxH = max(80, bounds.height - Self.margin * 2 - chromeHeight)
        let maxByHeight = maxH * aspect
        return min(max(w, Self.minWidth), maxW, max(Self.minWidth, maxByHeight))
    }

    private var width: CGFloat { clampedWidth(resizeWidth ?? stored.width) }
    private var imageHeight: CGFloat { width / aspect }
    private var cardHeight: CGFloat { chromeHeight + imageHeight }

    private func clampedOrigin(_ p: CGPoint, width w: CGFloat, height h: CGFloat) -> CGPoint {
        let m = Self.margin
        let maxX = max(m, bounds.width - w - m)
        let maxY = max(m, bounds.height - h - m)
        return CGPoint(x: min(max(p.x, m), maxX), y: min(max(p.y, m), maxY))
    }

    private var origin: CGPoint {
        clampedOrigin(CGPoint(x: stored.minX + dragDelta.width, y: stored.minY + dragDelta.height),
                      width: width, height: cardHeight)
    }

    // MARK: Body

    var body: some View {
        VStack(spacing: 0) {
            header
            if showOpacity { opacityRow.transition(.opacity) }
            imageArea
        }
        .frame(width: width, height: cardHeight, alignment: .top)
        .background(Theme.Colors.surface)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .hairline(radius: Theme.Radius.card)
        .overlay(alignment: .bottomTrailing) { resizeHandle }
        .contentShape(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
        .opacity(liveOpacity ?? item.opacity)
        .elevation(isMoving || resizeWidth != nil ? .high : .mid)
        .scaleEffect(isMoving && !reduceMotion ? 1.012 : 1)
        .animation(reduceMotion ? Theme.Motion.fade : Theme.Motion.snappy, value: isMoving)
        .animation(Theme.Motion.snappy, value: showOpacity)
        .simultaneousGesture(TapGesture().onEnded { store.bringToFront(item.id) })
        .offset(x: origin.x, y: origin.y)
        .sensoryFeedback(.impact(weight: .light), trigger: liftTick)
        .sensoryFeedback(.impact(flexibility: .soft, intensity: 0.6), trigger: settleTick)
        .sensoryFeedback(.selection, trigger: item.pinned)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pocketSticker-\(item.title)")
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 0) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.Colors.textTertiary)
                .padding(.leading, Theme.Space.m)
                .padding(.trailing, Theme.Space.s)
                .accessibilityHidden(true)
            Text(item.title)
                .font(.system(.footnote, weight: .semibold))
                .foregroundStyle(Theme.Colors.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: Theme.Space.xs)
            if width >= 210 {
                headerButton("circle.lefthalf.filled", active: showOpacity,
                             label: Text("Opacity", tableName: "Pocket"), id: "pocketStickerOpacity") {
                    showOpacity.toggle()
                }
            }
            headerButton(item.pinned ? "pin.fill" : "pin", active: item.pinned,
                         label: item.pinned ? Text("Unpin", tableName: "Pocket") : Text("Pin", tableName: "Pocket"),
                         id: "pocketStickerPin") {
                store.setPinned(item.id, !item.pinned)
            }
            headerButton("xmark", active: false, label: Text("Put away", tableName: "Pocket"),
                         id: "pocketStickerClose") {
                store.close(item.id)
            }
            .padding(.trailing, Theme.Space.xxs)
        }
        .frame(height: Self.headerHeight)
        .background(Theme.Colors.surfaceRaised)
        .ruleBelow()
        .contentShape(Rectangle())
        .gesture(moveGesture)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pocketStickerHeader-\(item.title)")
    }

    private func headerButton(_ symbol: String, active: Bool, label: Text, id: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(active ? Theme.Colors.onAccent : Theme.Colors.textSecondary)
                .frame(width: 28, height: 28)
                .background(active ? Theme.Colors.accent : Color.clear,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.chip - 1, style: .continuous))
                .frame(width: 36, height: Self.headerHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier("\(id)-\(item.title)")
    }

    // MARK: Opacity

    private var opacityRow: some View {
        let value = liveOpacity ?? item.opacity
        return HStack(spacing: Theme.Space.s) {
            Image(systemName: "circle.lefthalf.filled")
                .font(.system(size: 12))
                .foregroundStyle(Theme.Colors.textTertiary)
                .accessibilityHidden(true)
            Slider(value: Binding(get: { liveOpacity ?? item.opacity }, set: { liveOpacity = $0 }),
                   in: 0.5...1,
                   onEditingChanged: { editing in
                       if !editing, let v = liveOpacity {
                           store.setOpacity(item.id, v)
                           liveOpacity = nil
                       }
                   })
            .tint(Theme.Colors.accent)
            .accessibilityLabel(Text("Opacity", tableName: "Pocket"))
            .accessibilityIdentifier("pocketStickerOpacitySlider-\(item.title)")
            Text(verbatim: "\(Int((value * 100).rounded()))%")
                .font(Theme.Font.number)
                .foregroundStyle(Theme.Colors.textSecondary)
                .frame(width: 44, alignment: .trailing)
        }
        .padding(.horizontal, Theme.Space.m)
        .frame(height: Self.opacityRowHeight)
        .background(Theme.Colors.surfaceRaised)
        .ruleBelow(Theme.Colors.ruleSoft)
    }

    // MARK: Image

    private var effectiveZoom: CGFloat { min(max(zoom * pinch, 1), 6) }

    private var imageArea: some View {
        // Decode for the on-screen size (times zoom, capped) — never the full-size original.
        let needed = max(width, imageHeight) * displayScale * min(effectiveZoom, 3)
        let offset = clampPan(CGSize(width: pan.width + panDrag.width, height: pan.height + panDrag.height),
                              zoom: effectiveZoom)
        return PocketImageView(item: item, maxPixel: needed)
            .frame(width: width, height: imageHeight)
            .scaleEffect(effectiveZoom)
            .offset(offset)
            .frame(width: width, height: imageHeight)
            .clipped()
            .background(Color.white)
            .contentShape(Rectangle())
            .gesture(imageDragGesture)
            .simultaneousGesture(pinchGesture)
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                withAnimation(Theme.Motion.smooth) { zoom = 1; pan = .zero }
            })
            .accessibilityLabel(Text(item.title))
            .accessibilityAddTraits(.isImage)
    }

    private func clampPan(_ p: CGSize, zoom z: CGFloat) -> CGSize {
        let mx = (width * z - width) / 2, my = (imageHeight * z - imageHeight) / 2
        return CGSize(width: min(max(p.width, -mx), mx), height: min(max(p.height, -my), my))
    }

    private var pinchGesture: some Gesture {
        MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onEnded { value in
                let z = min(max(zoom * value.magnification, 1), 6)
                withAnimation(Theme.Motion.snappy) {
                    zoom = z
                    pan = z <= 1.01 ? .zero : clampPan(pan, zoom: z)
                    if z <= 1.01 { zoom = 1 }
                }
            }
    }

    /// Image drag: pans inside when zoomed, otherwise moves the card.
    private var imageDragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.space))
            .onChanged { v in
                if zoom > 1.01 {
                    panDrag = v.translation
                } else {
                    moveChanged(v.translation)
                }
            }
            .onEnded { v in
                if zoom > 1.01 {
                    pan = clampPan(CGSize(width: pan.width + v.translation.width,
                                          height: pan.height + v.translation.height), zoom: zoom)
                    panDrag = .zero
                } else {
                    moveEnded(v.translation)
                }
            }
    }

    // MARK: Move

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.space))
            .onChanged { moveChanged($0.translation) }
            .onEnded { moveEnded($0.translation) }
    }

    private func moveChanged(_ t: CGSize) {
        if !isMoving {
            isMoving = true
            liftTick += 1
            store.bringToFront(item.id)
        }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) { dragDelta = t }
    }

    private func moveEnded(_ t: CGSize) {
        let w = width, h = cardHeight
        let p = clampedOrigin(CGPoint(x: stored.minX + t.width, y: stored.minY + t.height), width: w, height: h)
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            store.setFrame(item.id, CGRect(x: p.x, y: p.y, width: w, height: h - chromeHeight))
            dragDelta = .zero
        }
        isMoving = false
    }

    // MARK: Resize

    private var resizeHandle: some View {
        ZStack(alignment: .bottomTrailing) {
            Color.clear
            Path { p in
                p.move(to: CGPoint(x: 14, y: 4)); p.addLine(to: CGPoint(x: 4, y: 14))
                p.move(to: CGPoint(x: 14, y: 9)); p.addLine(to: CGPoint(x: 9, y: 14))
            }
            .stroke(Theme.Colors.textTertiary, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            .frame(width: 18, height: 18)
            .background(Theme.Colors.surfaceRaised.opacity(0.92),
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .padding(4)
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.space))
                .onChanged { v in
                    let start = clampedWidth(stored.width)
                    let byX = start + v.translation.width
                    let byY = (start / aspect + v.translation.height) * aspect
                    let target = abs(v.translation.width) >= abs(v.translation.height * aspect) ? byX : byY
                    if resizeWidth == nil { liftTick += 1; store.bringToFront(item.id) }
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) { resizeWidth = target }
                }
                .onEnded { _ in
                    let w = width
                    let p = clampedOrigin(stored.origin, width: w, height: chromeHeight + w / aspect)
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        store.setFrame(item.id, CGRect(x: p.x, y: p.y, width: w, height: w / aspect))
                        resizeWidth = nil
                    }
                    settleTick += 1
                }
        )
        .accessibilityElement()
        .accessibilityLabel(Text("Resize", tableName: "Pocket"))
        .accessibilityIdentifier("pocketStickerResize-\(item.title)")
    }

}
