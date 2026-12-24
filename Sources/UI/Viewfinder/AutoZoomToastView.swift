import SwiftUI

/// Floating auto-zoom confirmation pill (`51mm · AUTO ZOOM`) that appears on lens switch.
/// Content updates in place when the user switches lenses rapidly; dismissal timing is owned by
/// `AppState`'s token-checked task, so the pill never flickers or unmounts early.
struct AutoZoomToastView: View {
    let toast: AutoZoomToast

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(ThemeTokens.tungstenAmber)
                .frame(width: 6, height: 6)
            Text(toast.message)
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .cineGlassPill(tone: .floating)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(toast.message.replacing("·", with: ","))
        .accessibilityAddTraits(.updatesFrequently)
    }
}
