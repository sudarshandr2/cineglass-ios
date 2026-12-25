import SwiftUI

/// Compact translucent HUD shown during Full Cinema Export: live optical stage readout
/// (`"Stage 15/23 · Gathering Background Bokeh"`), progress bar, and a depth source badge.
struct RenderProgressHUD: View {
    let progress: RenderProgressState
    let depthSourceLabel: String
    let depthSourceBadge: String

    var body: some View {
        VStack(alignment: .leading, spacing: ThemeTokens.Spacing.sm) {
            HStack(alignment: .center, spacing: ThemeTokens.Spacing.sm) {
                Text(progress.titleText)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Text(progress.phaseBadge)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(ThemeTokens.tungstenAmber.opacity(0.14), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(ThemeTokens.tungstenAmber.opacity(0.5), lineWidth: 1)
                    }
                    .fixedSize()
            }

            ProgressView(value: min(max(progress.fraction, 0), 1))
                .tint(ThemeTokens.tungstenAmber)
                .accessibilityHidden(true)

            HStack(alignment: .center, spacing: ThemeTokens.Spacing.sm) {
                Text(progress.captionText)
                    .font(.caption2)
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Image(systemName: "cube.transparent")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                    Text(depthSourceBadge)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .foregroundStyle(ThemeTokens.opticalWhite)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(ThemeTokens.subtleFill, in: Capsule())
                .overlay {
                    Capsule().strokeBorder(ThemeTokens.hairline, lineWidth: 1)
                }
                .fixedSize()
            }
        }
        .padding(ThemeTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cineGlassSurface(
            outline: .rounded(cornerRadius: ThemeTokens.Radius.card),
            tone: .floating,
            hasShadow: true
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Export progress")
        .accessibilityValue("\(progress.titleText). \(progress.captionText). Depth source \(depthSourceLabel).")
    }
}
