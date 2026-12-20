import SwiftUI

enum ImportSource { case files, scan, photos, paste }

enum PageSizeChoice: String, CaseIterable, Identifiable {
    case a4p, a4l, letterp, letterl
    var id: String { rawValue }
    var size: CGSize {
        switch self {
        case .a4p: return CGSize(width: 595, height: 842)
        case .a4l: return CGSize(width: 842, height: 595)
        case .letterp: return CGSize(width: 612, height: 792)
        case .letterl: return CGSize(width: 792, height: 612)
        }
    }
    var title: LocalizedStringKey {
        switch self {
        case .a4p: return "A4 portrait"
        case .a4l: return "A4 landscape"
        case .letterp: return "Letter portrait"
        case .letterl: return "Letter landscape"
        }
    }
}

struct NewNotebookSpec {
    var name: String
    var paper: PaperStyle
    var size: CGSize
    var pages: Int
    var subject: String?
    var color: Theme.TileColor?
    var symbol: String
}

/// Popover anchored to the "New" button: name, paper, subject, cover, create — plus import sources.
struct NewNotebookPopover: View {
    let subjects: [String]
    let initialSubject: String?
    let suggestedName: String
    let subjectColor: (String) -> Theme.TileColor?
    let onCreate: (NewNotebookSpec) -> Void
    let onImport: (ImportSource) -> Void

    @AppStorage("defaultPaper") private var paperRaw = PaperStyle.lined.rawValue
    @AppStorage("defaultPageSize") private var sizeRaw = PageSizeChoice.a4p.rawValue
    @State private var name = ""
    @State private var pages = 1
    @State private var subject: String?
    @State private var color: Theme.TileColor?
    @State private var symbol = Theme.tileSymbols[0]
    @FocusState private var nameFocused: Bool

    private var paper: PaperStyle { PaperStyle(rawValue: paperRaw) ?? .lined }
    private var sizeChoice: PageSizeChoice { PageSizeChoice(rawValue: sizeRaw) ?? .a4p }
    private var effectiveColor: Theme.TileColor {
        color ?? subject.flatMap(subjectColor) ?? Theme.TileColor.defaultFor(name)
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                field.id(Self.topID)
                section("Paper") { paperGrid }
                HStack(spacing: 10) {
                    Menu {
                        Picker(selection: $sizeRaw) {
                            ForEach(PageSizeChoice.allCases) { c in L(c.title).tag(c.rawValue) }
                        } label: { L("Page size") }
                    } label: {
                        menuChip(icon: "doc", text: L(sizeChoice.title))
                    }
                    .accessibilityIdentifier("pageSizeMenu")
                    Stepper(value: $pages, in: 1...50) {
                        Text(String(localized: "\(pages) pages", table: "Library"))
                            .font(Theme.Font.footnote.weight(.medium))
                            .foregroundStyle(Theme.Colors.textPrimary)
                    }
                    .accessibilityIdentifier("pagesStepper")
                }
                if !subjects.isEmpty {
                    section("Subject") { subjectChips }
                }
                section("Cover") { coverPickers }

                Button {
                    onCreate(NewNotebookSpec(name: name, paper: paper, size: sizeChoice.size, pages: pages,
                                             subject: subject, color: color ?? (subject == nil ? nil : effectiveColor),
                                             symbol: symbol))
                } label: {
                    HStack {
                        Spacer()
                        L("Create notebook").font(Theme.Font.subhead)
                        Spacer()
                    }
                    .foregroundStyle(LibraryColors.onPrimary)
                    .frame(height: 44)
                    .background(LibraryColors.primaryFill,
                                in: RoundedRectangle(cornerRadius: Theme.Radius.button, style: .continuous))
                }
                .buttonStyle(TilePressStyle())
                .accessibilityIdentifier("createNotebookButton")

                HStack(spacing: 10) {
                    Rectangle().fill(Theme.Colors.rule).frame(height: 1)
                    Eyebrow("Or import")
                    Rectangle().fill(Theme.Colors.rule).frame(height: 1)
                }
                importRow
            }
            .padding(18)
        }
        // Always open on the Name field, never mid-way down the form.
        .defaultScrollAnchor(.top)
        .frame(width: 380)
        .frame(minHeight: 420, idealHeight: 640, maxHeight: 700)
        // Elevated surface (not the library `bg`) so the popover reads as a card above the covers;
        // the 1 pt rule gives it a crisp edge in both modes (DESIGN.md: solid surface + rule, no material).
        .presentationBackground(Theme.Colors.surfaceRaised)
        .overlay {
            RoundedRectangle(cornerRadius: Theme.Radius.popover, style: .continuous)
                .strokeBorder(Theme.Colors.rule, lineWidth: Theme.Line.rule)
                .allowsHitTesting(false)
        }
        .onAppear {
            name = suggestedName
            subject = initialSubject
            if let s = initialSubject, let c = subjectColor(s) { color = c }
            proxy.scrollTo(Self.topID, anchor: .top)
            // The popover settles its height after the first layout pass; pin to the top again then.
            DispatchQueue.main.async { proxy.scrollTo(Self.topID, anchor: .top) }
        }
        }
    }

    private static let topID = "newNotebookTop"

    // MARK: Pieces

    private var field: some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow("Name")
            TextField(text: $name) { L("Name") }
                .focused($nameFocused)
                .font(Theme.Font.body)
                .padding(.horizontal, 12)
                .frame(height: 42)
                .background(Theme.Colors.surface,
                            in: RoundedRectangle(cornerRadius: Theme.Radius.field, style: .continuous))
                .hairline(radius: Theme.Radius.field)
                .submitLabel(.done)
                .accessibilityIdentifier("newNotebookName")
        }
    }

    private func section<Content: View>(_ key: LocalizedStringKey, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Eyebrow(key)
            content()
        }
    }

    private var paperGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 12) {
            ForEach(PaperStyle.allCases) { style in
                let selected = style == paper
                Button { withAnimation(Theme.Motion.snappy) { paperRaw = style.rawValue } } label: {
                    VStack(spacing: 6) {
                        PaperPreview(style: style)
                            .aspectRatio(3.0 / 4.0, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(selected ? Theme.Colors.ruleStrong : Theme.Colors.rule,
                                              lineWidth: selected ? 2 : 1))
                        L(style.title)
                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("paper-\(style.rawValue)")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func menuChip(icon: String, text: Text) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).font(.system(size: 12, weight: .medium))
            text.font(Theme.Font.footnote.weight(.medium)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
        }
        .foregroundStyle(Theme.Colors.textPrimary)
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .hairline(radius: 8)
    }

    private var subjectChips: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 8)], alignment: .leading, spacing: 8) {
            chip(title: L("None"), square: nil, selected: subject == nil, id: "subject-none") {
                subject = nil
            }
            ForEach(subjects, id: \.self) { s in
                chip(title: Text(s), square: subjectColor(s)?.fill, selected: subject == s, id: "subject-\(s)") {
                    subject = s
                    if let c = subjectColor(s) { color = c }
                }
            }
        }
    }

    private func chip(title: Text, square: Color?, selected: Bool, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let square {
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(square).frame(width: 8, height: 8)
                }
                title.font(.system(size: 13, weight: selected ? .semibold : .regular)).lineLimit(1)
            }
            .foregroundStyle(selected ? Theme.Colors.textPrimary : Theme.Colors.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .frame(maxWidth: .infinity)
            .background(selected ? Theme.Colors.accentSoft : Theme.Colors.surface,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(selected ? Theme.Colors.ruleStrong : Theme.Colors.rule, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
    }

    private var coverPickers: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ForEach(Theme.TileColor.allCases) { c in
                    let selected = effectiveColor == c
                    Button { color = c } label: {
                        Circle().fill(c.fill).frame(width: 26, height: 26)
                            .padding(3)
                            .overlay(Circle().strokeBorder(Theme.Colors.ruleStrong, lineWidth: selected ? 2 : 0))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("newColor-\(c.rawValue)")
                    .accessibilityLabel(Text(c.rawValue.capitalized))
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Theme.tileSymbols, id: \.self) { sym in
                        let selected = symbol == sym
                        Button { symbol = sym } label: {
                            Image(systemName: sym)
                                .font(.system(size: 16))
                                .foregroundStyle(Theme.Colors.textPrimary)
                                .frame(width: 38, height: 38)
                                .background(selected ? Theme.Colors.accentSoft : Theme.Colors.surface,
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(selected ? Theme.Colors.ruleStrong : Theme.Colors.rule, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var importRow: some View {
        HStack(spacing: 8) {
            importButton("Files", "folder", .files, "importFilesButton")
            if ImportSourceAvailability.canScan { importButton("Scan", "doc.viewfinder", .scan, "scanButton") }
            importButton("Photos", "photo", .photos, "photosButton")
            importButton("Paste", "doc.on.clipboard", .paste, "pasteButton")
        }
    }

    private func importButton(_ title: LocalizedStringKey, _ icon: String, _ source: ImportSource,
                              _ id: String) -> some View {
        Button { onImport(source) } label: {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 18, weight: .regular))
                L(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(Theme.Colors.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: 58)
            .background(Theme.Colors.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .hairline(radius: 10)
        }
        .buttonStyle(TilePressStyle())
        .accessibilityIdentifier(id)
    }
}
