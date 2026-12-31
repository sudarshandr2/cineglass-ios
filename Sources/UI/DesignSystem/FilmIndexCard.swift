import SwiftUI

/// One Rams industrial film index card: 4 pt signature color-key bar across the top, bold tabular
/// stock code, quiet subtitle, generous padding, matte `tactileKey` fill, and a 1.5 pt
/// `signalAmber` active border. Shared by the Viewfinder Film drawer and the Gallery Photo Mode
/// Film tab so both surfaces render the exact same `FilmStockCardSpec` card.
struct FilmIndexCard: View {
    let spec: FilmStockCardSpec
    let isSelected: Bool
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rectangle()
                .fill(spec.keyHex.map { ThemeTokens.hex($0) } ?? ThemeTokens.dimGraphite)
                .frame(height: 4)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: ThemeTokens.Spacing.xs) {
                Text(spec.code)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
                if !spec.subtitle.isEmpty {
                    Text(spec.subtitle)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                        .foregroundStyle(ThemeTokens.graphite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(.horizontal, ThemeTokens.Spacing.sm)
            .padding(.top, ThemeTokens.Spacing.sm)
            .padding(.bottom, ThemeTokens.Spacing.md)
            Spacer(minLength: 0)
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .background(ThemeTokens.tactileKey)
        .clipShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous)
                .strokeBorder(
                    isSelected ? ThemeTokens.signalAmber : ThemeTokens.tactileHairline,
                    lineWidth: isSelected ? 1.5 : 1
                )
                .allowsHitTesting(false)
        }
    }
}
