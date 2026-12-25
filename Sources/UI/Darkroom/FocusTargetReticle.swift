import SwiftUI

/// Retroactive tap-to-focus reticle placed at the tapped focal plane on the Darkroom canvas,
/// with a metric distance chip sampled from the cached depth map via `DarkroomState`.
struct FocusTargetReticle: View {
    let distanceMeters: Double?

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                CornerBracketsShape(cornerLength: 13)
                    .stroke(
                        ThemeTokens.obsidian.opacity(0.66),
                        style: StrokeStyle(lineWidth: 4, lineCap: .square, lineJoin: .miter)
                    )
                CornerBracketsShape(cornerLength: 13)
                    .stroke(
                        ThemeTokens.tungstenAmber,
                        style: StrokeStyle(lineWidth: 2, lineCap: .square, lineJoin: .miter)
                    )
                Circle()
                    .fill(ThemeTokens.obsidian.opacity(0.66))
                    .frame(width: 9, height: 9)
                Circle()
                    .fill(ThemeTokens.tungstenAmber)
                    .frame(width: 5, height: 5)
            }
            .frame(width: 46, height: 46)

            Text(distanceText)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(ThemeTokens.obsidian.opacity(0.80), in: Capsule())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Focus plane")
        .accessibilityValue(distanceText)
    }

    private var distanceText: String {
        guard let distanceMeters, distanceMeters.isFinite, distanceMeters > 0 else { return "FOCUS" }
        let fractionDigits = distanceMeters < 10 ? 1 : 0
        let text = distanceMeters.formatted(
            .number.precision(.fractionLength(fractionDigits)).grouping(.never)
        )
        return "\(text) m"
    }
}
