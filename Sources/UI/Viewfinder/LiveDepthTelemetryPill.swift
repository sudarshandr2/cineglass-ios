import SwiftUI

/// Compact floating live-depth telemetry pill (`mode · FPS · ms`) for the Live View Depth
/// Experiment Lab. Non-interactive and tap-through; SF Mono monospaced digits.
struct LiveDepthTelemetryPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(ThemeTokens.opticalWhite)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .cineGlassPill(tone: .floating)
            .allowsHitTesting(false)
            .accessibilityLabel("Live depth telemetry")
            .accessibilityValue(text)
    }
}
