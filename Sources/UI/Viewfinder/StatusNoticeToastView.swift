import SwiftUI

/// Transient amber notice pill for capture failures and live camera errors. On physical
/// iPhones the notice reports the real camera failure and carries a tappable **Retry Camera**
/// button; on the Simulator the shutter explains there is no physical camera. Stays on screen
/// until the next capture attempt, lens switch, or successful operation clears it.
struct StatusNoticeToastView: View {
    let message: String
    var onRetry: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: onRetry == nil ? .top : .center, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .accessibilityHidden(true)
            Text(message)
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if let onRetry {
                Button(action: onRetry) {
                    Text("Retry Camera")
                        .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                        .foregroundStyle(ThemeTokens.obsidian)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 30)
                        .background(ThemeTokens.tungstenAmber, in: Capsule())
                        // Expand the hit region to the 44 pt HIG minimum without inflating the pill.
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CineGlassPressStyle())
                .accessibilityLabel("Retry Camera")
                .accessibilityHint("Restarts the capture session.")
                .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .cineGlassPill(tone: .floating)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(message)
    }
}
