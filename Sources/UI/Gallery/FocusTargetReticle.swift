import SwiftUI

/// Retroactive tap-to-focus reticle placed at the tapped focal plane on the Gallery Photo Mode
/// stage: a hairline `signalAmber` open-center crosshair with a compact metric distance tag
/// (`0.6 m`) sampled from the cached depth map via `DarkroomState`. Fades away ~1.5 s after the
/// render settles so the photograph stays untouchable.
struct FocusTargetReticle: View {
    let distanceMeters: Double?

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                OpenCenterCrosshairShape(armLength: 22, centerGap: 6)
                    .stroke(ThemeTokens.opticalCanvas.opacity(0.62), style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
                OpenCenterCrosshairShape(armLength: 22, centerGap: 6)
                    .stroke(ThemeTokens.signalAmber, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            }
            .frame(width: 48, height: 48)

            Text(distanceText)
                .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                .foregroundStyle(ThemeTokens.signalAmber)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(ThemeTokens.opticalCanvas.opacity(0.62), in: Capsule())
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
