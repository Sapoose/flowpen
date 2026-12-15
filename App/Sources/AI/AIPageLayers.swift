import SwiftUI

// Page-anchored AI layers drawn by AIOverlay: notes dropped from answers and the status pins of
// a line-by-line check. Positions follow the page via `provider.rectOnScreen` (re-evaluated in a
// light TimelineView so they track scrolling/zooming; unchanged positions cause no redraw).

/// AI note cards on the visible pages. Movable (drag the grip), collapsible, deletable; tap opens
/// the conversation. Never ink, never exported into the PDF.
struct AIPageNotesLayer: View {
    @ObservedObject var controller: AIController
    let bounds: CGSize
    @State private var drag: (id: UUID, offset: CGSize)?

    var body: some View {
        let items = controller.allNotes
        if !items.isEmpty, let provider = controller.provider {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: false)) { _ in
                ZStack(alignment: .topLeading) {
                    ForEach(items, id: \.note.id) { item in
                        let n = item.note
                        // A 100 × 100 pt probe gives the page → screen scale (zoom) and origin.
                        if let probe = provider.rectOnScreen(pageID: n.pageID,
                                                             region: CGRect(x: n.x, y: n.y, width: 100, height: 100)),
                           probe.maxY > 0, probe.minY < bounds.height, probe.maxX > 0, probe.minX < bounds.width {
                            let k = probe.width / 100
                            let off = drag?.id == n.id ? drag!.offset : .zero
                            AINoteCard(note: n, scale: min(1.3, max(0.6, k)),
                                       onToggle: {
                                           controller.updateNote(n.id, in: item.threadID) { $0.collapsed.toggle() }
                                       },
                                       onDelete: { controller.deleteNote(n.id, in: item.threadID) },
                                       onOpen: { controller.open(threadID: item.threadID) },
                                       onDrag: { drag = (n.id, $0) },
                                       onDragEnd: { t in
                                           drag = nil
                                           guard k > 0 else { return }
                                           controller.updateNote(n.id, in: item.threadID) {
                                               $0.x += Double(t.width / k)
                                               $0.y += Double(t.height / k)
                                           }
                                       })
                                .offset(x: probe.minX + off.width, y: probe.minY + off.height)
                        }
                    }
                }
                .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
            }
        }
    }
}

/// Paper-coloured note: AI NOTE stamp + source label, readable formula text, grip and collapse.
struct AINoteCard: View {
    let note: AIPageNote
    let scale: CGFloat
    var onToggle: () -> Void
    var onDelete: () -> Void
    var onOpen: () -> Void
    var onDrag: (CGSize) -> Void
    var onDragEnd: (CGSize) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(AIL.t("AI note")).aiStamp()
                Text(note.title)
                    .font(Theme.Font.eyebrow)
                    .textCase(.uppercase)
                    .tracking(0.8)
                    .foregroundStyle(Color(hex: 0x57524A))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button(action: onToggle) {
                    Image(systemName: note.collapsed ? "chevron.down" : "chevron.up")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(note.collapsed ? AIL.t("Expand") : AIL.t("Collapse"))
                .accessibilityIdentifier("aiNoteToggle")
                Menu {
                    Button(AIL.t("Open conversation"), systemImage: "bubble.left.and.text.bubble.right", action: onOpen)
                    Button(AIL.t("Delete note"), systemImage: "trash", role: .destructive, action: onDelete)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("aiNoteMenu")
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                        .onChanged { onDrag($0.translation) }
                        .onEnded { onDragEnd($0.translation) })
                    .accessibilityLabel(AIL.t("Move note"))
            }
            .foregroundStyle(Color(hex: 0x57524A))
            if !note.collapsed {
                Text(AIMathText.readable(note.markdown))
                    .font(.system(size: 15))
                    .foregroundStyle(Color(hex: 0x1B1915))
                    .lineLimit(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .onTapGesture(perform: onOpen)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: 300, alignment: .leading)
        // Paper colour in both modes: the note sits on the (light) page.
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(hex: 0xFFFDF8)))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .strokeBorder(Color(hex: 0xD6CDBA), lineWidth: 1))
        .shadow(color: Color(hex: 0x3A2E18, alpha: 0.08), radius: 4, y: 2)
        .scaleEffect(scale, anchor: .topLeading)
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("aiPageNote")
    }
}

/// "1 ✓  2 ✓  3 –" pins at the right end of each checked student line. Tap scrolls the answer.
struct AICheckPinsLayer: View {
    @ObservedObject var controller: AIController
    let bounds: CGSize

    var body: some View {
        let pins = controller.checkPins
        if !pins.isEmpty, let provider = controller.provider {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: false)) { _ in
                ZStack(alignment: .topLeading) {
                    ForEach(pins) { pin in
                        if let r = provider.rectOnScreen(pageID: pin.pageID, region: pin.rect),
                           r.maxY > 0, r.minY < bounds.height {
                            Button { controller.focusCheckLine(pin.index) } label: {
                                HStack(spacing: 3) {
                                    Text("\(pin.index)").font(.system(size: 11, weight: .bold, design: .monospaced))
                                    Image(systemName: symbol(pin.status)).font(.system(size: 10, weight: .bold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .frame(height: 22)
                                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(color(pin.status)))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(AIL.t("Line \(pin.index)"))
                            .accessibilityIdentifier("aiCheckPin-\(pin.index)")
                            .offset(x: min(bounds.width - 52, r.maxX + 4), y: r.midY - 22)
                        }
                    }
                }
                .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
            }
        }
    }

    private func symbol(_ s: AICheckLine.Status) -> String {
        switch s {
        case .ok: return "checkmark"
        case .missing: return "minus"
        case .wrong: return "xmark"
        }
    }

    private func color(_ s: AICheckLine.Status) -> Color {
        switch s {
        case .ok: return Color(hex: 0x2E7D4F)      // page is paper: light-mode status colours
        case .missing: return Color(hex: 0xB7761C)
        case .wrong: return Color(hex: 0xC2412D)
        }
    }
}
