import SwiftUI

/// Compact `0.6 m` SF Mono tabular distance readout shown under the focus reticle ONLY while Live
/// Depth is active (`distanceMeters != nil`). Purely visual (AppState announces lock + distance to
/// VoiceOver). Zero border chrome.
struct FocusReticleReadoutChip: View {
    let distanceMeters: Double?
    let isLocked: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let distanceMeters {
            Text(distanceMeters.formatted(.number.precision(.fractionLength(1)).grouping(.never)) + " m")
                .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isLocked ? ThemeTokens.signalAmber : ThemeTokens.boneWhite)
                .contentTransition(.numericText())
                .lineLimit(1)
                .padding(.horizontal, ThemeTokens.Spacing.sm)
                .padding(.vertical, ThemeTokens.Spacing.xs)
                .background(
                    ThemeTokens.opticalCanvas.opacity(0.78),
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .fixedSize(horizontal: true, vertical: true)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isLocked)
                .accessibilityHidden(true)
        }
    }
}
