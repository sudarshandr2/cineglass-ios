import SwiftUI

/// Explicit "Reset to Auto" (or "Reset to Zero EV" / "Reset to Autofocus") action at the foot of
/// the scrubber popover. 44 pt tall; dims to secondary glass and disables when nothing can reset.
struct ScrubberResetButton: View {
    let title: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.footnote.weight(.semibold))
                    .accessibilityHidden(true)
                Text(title)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(isEnabled ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.55))
            .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
            .background(
                Capsule().fill(
                    isEnabled ? Color.black.opacity(0.28) : ThemeTokens.opticalWhite.opacity(0.08)
                )
            )
            .overlay {
                Capsule().strokeBorder(
                    isEnabled ? ThemeTokens.tungstenAmber.opacity(0.85) : ThemeTokens.opticalWhite.opacity(0.16),
                    lineWidth: 1
                )
            }
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(title)
    }
}
