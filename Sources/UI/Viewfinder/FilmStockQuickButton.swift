import SwiftUI

/// Film stock quick badge: shows the active print-stock code (e.g. `2383`) under a small `FILM`
/// caption. Tapping cycles through the four launch stocks with `.manualTick` feedback.
/// At accessibility text sizes the caption is dropped so the badge stays compact beside the
/// centered shutter button on 375 pt-wide screens.
struct FilmStockQuickButton: View {
    let stock: FilmStockOption
    let onCycle: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Button(action: onCycle) {
            VStack(spacing: 0) {
                if !dynamicTypeSize.isAccessibilitySize {
                    Text("FILM")
                        .font(ThemeTokens.monoDigits(.caption, weight: .medium))
                        .foregroundStyle(ThemeTokens.secondaryInk)
                }
                Text(stock.badge)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .contentTransition(.numericText())
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(minWidth: 52, minHeight: 48)
            .padding(.horizontal, 4)
            .cineGlassPill()
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityLabel("Film stock")
        .accessibilityValue(stock.displayName)
        .accessibilityHint("Double tap to cycle through the four film stocks.")
    }
}
