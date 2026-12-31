import SwiftUI

/// Transient matte notice for capture failures and live camera errors. On physical iPhones the
/// notice reports the real camera failure and carries a tappable **Retry Camera** button; on the
/// Simulator the shutter explains there is no physical camera. Uses `instrumentRed` for the
/// critical error glyph and `boneWhite` for human-readable copy. Stays on screen until the next
/// capture attempt, lens switch, or successful operation clears it.
struct StatusNoticeToastView: View {
    let message: String
    var onRetry: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: onRetry == nil ? .top : .center, spacing: ThemeTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.footnote.weight(.bold))
                .foregroundStyle(ThemeTokens.instrumentRed)
                .accessibilityHidden(true)
            Text(message)
                .font(.system(.footnote, design: .default, weight: .medium))
                .foregroundStyle(ThemeTokens.boneWhite)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            if let onRetry {
                Button(action: onRetry) {
                    Text("Retry Camera")
                        .font(.system(.caption, design: .default, weight: .semibold))
                        .foregroundStyle(ThemeTokens.chassis)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, ThemeTokens.Spacing.md)
                        .frame(minHeight: 32)
                        .background(ThemeTokens.boneWhite, in: Capsule())
                        // Expand the hit region to the 44 pt HIG minimum without inflating the pill.
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(CineGlassPressStyle())
                .accessibilityLabel("Retry Camera")
                .accessibilityHint("Restarts the capture session.")
                .fixedSize()
            }
        }
        .padding(.horizontal, ThemeTokens.Spacing.md)
        .padding(.vertical, ThemeTokens.Spacing.sm)
        .background(
            ThemeTokens.recessedWell.opacity(0.96),
            in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(message)
    }
}
