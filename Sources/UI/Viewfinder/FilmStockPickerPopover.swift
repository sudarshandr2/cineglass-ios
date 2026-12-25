import SwiftUI

/// Floating refractive-glass Film Stock selector opened from the top-center film stock pill.
/// Lists the four calibrated Film V2 stocks with their print-curve badge; the selected stock gets
/// an amber fill and a checkmark. Tapping a row selects it and dismisses the popover.
struct FilmStockPickerPopover: View {
    let appState: AppState
    let maxHeight: CGFloat

    var body: some View {
        let scrollHeight = min(232, max(maxHeight - 88, 96))
        VStack(alignment: .leading, spacing: 10) {
            GlassPanelHeader(
                title: "Film Stock",
                subtitle: appState.selectedFilmStock.displayName,
                onClose: { appState.dismissPanel() }
            )
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(FilmStockOption.allCases) { option in
                        stockRow(option)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: scrollHeight)
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .cineGlassDeck()
    }

    private func stockRow(_ option: FilmStockOption) -> some View {
        let isSelected = appState.selectedFilmStock == option
        let subtitle = FilmStockLoader.profile(for: option, in: appState.filmStocks)?.shortBadge ?? option.shortName
        return Button {
            appState.selectFilmStock(option)
        } label: {
            HStack(spacing: 10) {
                FilmCanisterIcon(size: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.displayName)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                    Text(subtitle)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                        .opacity(0.82)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.body.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(isSelected ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .background(
                isSelected ? AnyShapeStyle(ThemeTokens.tungstenAmber) : AnyShapeStyle(Color.white.opacity(0.07)),
                in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                    .strokeBorder(
                        isSelected ? ThemeTokens.tungstenAmber : Color.white.opacity(0.14),
                        lineWidth: 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(option.displayName)
        .accessibilityValue("\(option.pillLabel), \(isSelected ? "selected" : "not selected")")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}
