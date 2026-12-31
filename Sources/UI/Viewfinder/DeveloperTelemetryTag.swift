import SwiftUI

/// Compact, unobtrusive monospace telemetry tag rendered in a viewfinder corner ONLY when the
/// Developer HUD setting (`DeveloperHUDSetting`) is enabled. Non-interactive and tap-through so
/// the optical frame stays completely clean by default and tap-to-focus always passes through.
struct DeveloperTelemetryTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(ThemeTokens.boneWhite)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .padding(.horizontal, ThemeTokens.Spacing.sm)
            .padding(.vertical, ThemeTokens.Spacing.xs)
            .background(
                ThemeTokens.recessedWell.opacity(0.86),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
            )
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Developer telemetry")
            .accessibilityValue(text)
    }
}
