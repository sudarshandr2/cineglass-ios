import SwiftUI

/// Subtle matte auto-zoom confirmation pill (`HC 80 · 51mm AUTO`) that appears on lens switch.
/// Content updates in place when the user switches lenses rapidly; dismissal timing is owned by
/// `AppState`'s token-checked task, so the pill never flickers or unmounts early.
struct AutoZoomToastView: View {
    let toast: AutoZoomToast

    var body: some View {
        HStack(spacing: ThemeTokens.Spacing.sm) {
            Circle()
                .fill(ThemeTokens.signalAmber)
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
            Text(toast.hudTitle)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.boneWhite)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, ThemeTokens.Spacing.md)
        .padding(.vertical, ThemeTokens.Spacing.sm)
        .background(ThemeTokens.recessedWell.opacity(0.94), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(toast.accessibilityMessage)
    }
}
