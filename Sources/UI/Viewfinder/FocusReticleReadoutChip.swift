import SwiftUI

/// Tiny translucent distance readout under the focus reticle (`1.8m`). Turns amber with a scope
/// glyph when focus locks; purely visual (AppState announces lock + distance to VoiceOver).
struct FocusReticleReadoutChip: View {
    let distanceMeters: Double?
    let ev100: Double
    let isLocked: Bool

    private var readoutText: String {
        if let distanceMeters {
            return distanceMeters.formatted(.number.precision(.fractionLength(1)).grouping(.never)) + "m"
        }
        return isLocked ? "FOCUS" : "…"
    }

    var body: some View {
        HStack(spacing: 4) {
            if isLocked {
                Image(systemName: "scope")
                    .font(.caption2.weight(.bold))
                    .accessibilityHidden(true)
            }
            Text(readoutText)
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .contentTransition(.numericText())
        }
        .foregroundStyle(isLocked ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.black.opacity(0.58), in: Capsule())
        .overlay {
            Capsule().strokeBorder(
                isLocked ? ThemeTokens.tungstenAmber.opacity(0.68) : ThemeTokens.opticalWhite.opacity(0.24),
                lineWidth: 1
            )
        }
        .fixedSize(horizontal: true, vertical: true)
        .animation(.easeOut(duration: 0.16), value: isLocked)
        .accessibilityHidden(true)
    }
}
