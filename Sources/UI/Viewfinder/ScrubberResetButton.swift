import SwiftUI

/// Explicit "Reset to Auto" (or "Reset to Default Stock") action at the foot of the scrubber
/// popover. 44 pt tall; dims to Secondary Ink and disables when there is nothing to reset.
struct ScrubberResetButton: View {
    let title: String
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.footnote.weight(.semibold))
                Text(title)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(isEnabled ? ThemeTokens.tungstenAmber : ThemeTokens.secondaryInk)
            .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
            .background(
                Capsule().fill(
                    isEnabled ? ThemeTokens.tungstenAmber.opacity(0.14) : ThemeTokens.opticalWhite.opacity(0.06)
                )
            )
            .overlay {
                Capsule().strokeBorder(
                    isEnabled ? ThemeTokens.tungstenAmber.opacity(0.80) : ThemeTokens.hairline,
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
