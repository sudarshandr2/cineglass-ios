import SwiftUI

/// Transient amber notice pill for capture failures and live camera errors (e.g. pressing the
/// shutter on the Simulator). Stays on screen until the next capture attempt, lens switch, or
/// successful operation clears it, so it is never time-boxed.
struct StatusNoticeToastView: View {
    let message: String

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(ThemeTokens.tungstenAmber)
                .accessibilityHidden(true)
            Text(message)
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .cineGlassPill(tone: .floating)
        .accessibilityElement(children: .combine)
    }
}
