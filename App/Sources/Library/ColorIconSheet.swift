import SwiftUI

/// Small sheet: live preview, 8 color swatches, icon grid. Applies changes immediately.
struct ColorIconSheet: View {
    @State private var notebook: Notebook
    let onChange: (Notebook) -> Void
    @Environment(\.dismiss) private var dismiss

    init(notebook: Notebook, onChange: @escaping (Notebook) -> Void) {
        _notebook = State(initialValue: notebook)
        self.onChange = onChange
    }

    private let iconColumns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 6)

    var body: some View {
        sheetContent
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .modifier(FormSizing())
            .accessibilityIdentifier("colorIconSheet")
    }

    private var sheetContent: some View {
        VStack(spacing: 0) {
            HStack {
                L("Color & Icon").font(Theme.Font.title).foregroundStyle(Theme.Colors.textPrimary)
                Spacer()
                Button { dismiss() } label: {
                    L("Done").font(Theme.Font.subhead).foregroundStyle(Theme.Colors.textPrimary)
                        .padding(.horizontal, 6).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("colorSheetDone")
            }
            .padding(.horizontal, Theme.Space.xl)
            .padding(.top, Theme.Space.l)
            .ruleBelow()

            ScrollView {
                VStack(spacing: Theme.Space.xl) {
                    TileCover(notebook: notebook, showsBadge: false)
                        .frame(width: 120)
                        .padding(.top, Theme.Space.l)

                    HStack(spacing: 14) {
                        ForEach(Theme.TileColor.allCases) { color in
                            swatch(color)
                        }
                    }

                    LazyVGrid(columns: iconColumns, spacing: 8) {
                        ForEach(Theme.tileSymbols, id: \.self) { symbol in
                            iconCell(symbol)
                        }
                    }
                }
                .padding(.horizontal, Theme.Space.xl)
                .padding(.bottom, Theme.Space.xl)
            }
        }
        .background(Theme.Colors.bg)
    }

    private func swatch(_ color: Theme.TileColor) -> some View {
        let selected = notebook.color == color
        return Button {
            withAnimation(Theme.Motion.snappy) {
                notebook.color = color
            }
            onChange(notebook)
        } label: {
            Circle()
                .fill(color.fill)
                .frame(width: 36, height: 36)
                .padding(3)
                .overlay(
                    Circle().strokeBorder(Theme.Colors.ruleStrong, lineWidth: selected ? 2 : 0)
                )
                .padding(3)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("colorSwatch-\(color.rawValue)")
        .accessibilityLabel(Text(color.rawValue.capitalized))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func iconCell(_ symbol: String) -> some View {
        let selected = notebook.symbol == symbol
        return Button {
            withAnimation(Theme.Motion.snappy) {
                notebook.symbol = symbol
            }
            onChange(notebook)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .regular))
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? Theme.Colors.accentSoft : Theme.Colors.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Theme.Colors.ruleStrong : Theme.Colors.rule, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("iconCell-\(symbol)")
        .accessibilityLabel(Text(symbol))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// iOS 18+: size sheets like a form so they are not stretched on iPad.
struct FormSizing: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.presentationSizing(.form)
        } else {
            content
        }
    }
}
