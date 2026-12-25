import SwiftUI

/// Retroactive tap-to-focus reticle placed at the tapped focal plane on the Darkroom photo canvas:
/// a glowing amber open-center crosshair with a compact metric distance chip sampled from the
/// cached depth map via `DarkroomState`.
struct FocusTargetReticle: View {
    let distanceMeters: Double?

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                OpenCenterCrosshairShape(armLength: 22, centerGap: 6)
                    .stroke(ThemeTokens.obsidian.opacity(0.65), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                OpenCenterCrosshairShape(armLength: 22, centerGap: 6)
                    .stroke(ThemeTokens.tungstenAmber, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                    .shadow(color: ThemeTokens.tungstenAmber.opacity(0.45), radius: 4)
            }
            .frame(width: 48, height: 48)

            Text(distanceText)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.58), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(ThemeTokens.tungstenAmber.opacity(0.60), lineWidth: 1)
                }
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
