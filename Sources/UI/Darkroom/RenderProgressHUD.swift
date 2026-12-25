import SwiftUI

/// Floating refractive-glass HUD shown during Full Cinema Export: crimson live dot, optical stage
/// readout (`"Stage 15/23 · Gathering Background Bokeh"`), amber phase badge, glowing amber
/// progress bar, caption, and depth source chip. VoiceOver reads one combined value.
struct RenderProgressHUD: View {
    let progress: RenderProgressState
    let depthSourceLabel: String
    let depthSourceBadge: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Circle()
                    .fill(ThemeTokens.cinemaCrimson)
                    .frame(width: 8, height: 8)
                    .shadow(color: ThemeTokens.cinemaCrimson.opacity(0.6), radius: 4)
                    .accessibilityHidden(true)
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
                    .background(ThemeTokens.tungstenAmber.opacity(0.16), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(ThemeTokens.tungstenAmber.opacity(0.60), lineWidth: 1)
                    }
                    .fixedSize()
            }

            progressBar

            HStack(alignment: .center, spacing: 8) {
                Text(progress.captionText)
                    .font(.caption2)
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.86))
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
                .background(Color.white.opacity(0.10), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                }
                .fixedSize()
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cineGlassSurface(outline: .rounded(cornerRadius: 24), tone: .floating, hasShadow: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Export progress")
        .accessibilityValue("\(progress.titleText). \(progress.captionText). Depth source \(depthSourceLabel).")
    }

    private var progressBar: some View {
        let fraction = min(max(progress.fraction.isFinite ? progress.fraction : 0, 0), 1)
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [ThemeTokens.tungstenAmber.opacity(0.85), ThemeTokens.tungstenAmber],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: max(proxy.size.width * fraction, 8))
                    .shadow(color: ThemeTokens.tungstenAmber.opacity(0.5), radius: 5)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}
