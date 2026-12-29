import SwiftUI

/// Compact floating `A/M` (Auto / Manual) toggle placed in the bottom control deck (Slice 9D).
///
/// * `A` — keeps the viewfinder uncluttered and hands exposure / WB / focus to continuous
///   AE / AWB / AF in `CameraActor`; the manual overlay is hidden.
/// * `M` — expands the compact floating `ManualExposureOverlay` above the shutter deck (without
///   shifting the `FramingGeometry` preview frame).
struct AutoManualToggle: View {
    let appState: AppState

    var body: some View {
        let isManual = appState.isManualModeEnabled
        Button {
            appState.toggleManualMode()
        } label: {
            HStack(spacing: 2) {
                segment("A", isActive: !isManual)
                Text("/")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.55))
                    .accessibilityHidden(true)
                segment("M", isActive: isManual)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cineGlassPill(isActive: isManual, tone: .control)
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Auto or Manual camera mode")
        .accessibilityValue(isManual ? "Manual" : "Auto")
        .accessibilityHint("Toggles the floating manual ISO, shutter, EV, white balance and focus overlay.")
    }

    private func segment(_ title: String, isActive: Bool) -> some View {
        Text(title)
            .font(ThemeTokens.monoDigits(.footnote, weight: .heavy))
            .foregroundStyle(isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.72))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityHidden(true)
    }
}
