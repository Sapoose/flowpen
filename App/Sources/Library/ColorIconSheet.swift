import SwiftUI

/// Colour + icon picker shown as a popover anchored to the notebook card. Applies changes immediately.
struct ColorIconSheet: View {
    @State private var notebook: Notebook
    let onChange: (Notebook) -> Void

    init(notebook: Notebook, onChange: @escaping (Notebook) -> Void) {
        _notebook = State(initialValue: notebook)
        self.onChange = onChange
    }

    private let iconColumns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 6)

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(spacing: 14) {
                    BookCover(color: notebook.color, symbol: notebook.symbol)
                        .frame(width: 72)
                    VStack(alignment: .leading, spacing: 4) {
                        L("Color & Icon").font(Theme.Font.title).foregroundStyle(Theme.Colors.textPrimary)
                        Text(notebook.title).font(Theme.Font.footnote)
                            .foregroundStyle(Theme.Colors.textTertiary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 0) {
                    ForEach(Theme.TileColor.allCases) { color in
                        swatch(color).frame(maxWidth: .infinity)
                    }
                }

                LazyVGrid(columns: iconColumns, spacing: 6) {
                    ForEach(Theme.tileSymbols, id: \.self) { symbol in
                        iconCell(symbol)
                    }
                }
            }
            .padding(16)
        }
        .frame(width: 340)
        .frame(minHeight: 360, maxHeight: 460)
        .background(Theme.Colors.bg)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("colorIconSheet")
    }

    private func swatch(_ color: Theme.TileColor) -> some View {
        let selected = notebook.color == color
        return Button {
            withAnimation(Theme.Motion.snappy) { notebook.color = color }
            onChange(notebook)
        } label: {
            Circle()
                .fill(color.fill)
                .frame(width: 28, height: 28)
                .padding(3)
                .overlay(Circle().strokeBorder(Theme.Colors.ruleStrong, lineWidth: selected ? 2 : 0))
                .frame(minWidth: 36, minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("colorSwatch-\(color.rawValue)")
        .accessibilityLabel(Text(color.rawValue.capitalized))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func iconCell(_ symbol: String) -> some View {
        let selected = notebook.symbol == symbol
        return Button {
            withAnimation(Theme.Motion.snappy) { notebook.symbol = symbol }
            onChange(notebook)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .regular))
                .foregroundStyle(Theme.Colors.textPrimary)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? Theme.Colors.accentSoft : Theme.Colors.surface))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Theme.Colors.ruleStrong : Theme.Colors.rule, lineWidth: 1))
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
