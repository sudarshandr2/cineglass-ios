import SwiftUI

/// Mechanical `A` / `M` toggle pill in the shutter dock (44 × 44 pt).
///
/// * `A` (Auto): quiet `boneWhite` `A`, `graphite` `M`, `tactileKey` fill with a `white 7%` hairline.
/// * `M` (Manual): `signalAmber` `M` + 1.5 pt `signalAmber` border; expands the calm `recessedWell`
///   manual exposure tray above the deck without moving the optical frame.
struct AutoManualToggle: View {
    let appState: AppState
    var size: CGFloat = ThemeTokens.Layout.minTouchTarget

    var body: some View {
        let isManual = appState.isManualModeEnabled
        Button {
            appState.toggleManualMode()
        } label: {
            HStack(spacing: 2) {
                Text("A")
                    .foregroundStyle(isManual ? ThemeTokens.graphite : ThemeTokens.boneWhite)
                Text("M")
                    .foregroundStyle(isManual ? ThemeTokens.signalAmber : ThemeTokens.graphite)
            }
            .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
            .frame(width: size, height: size)
            .ramsTile(cornerRadius: ThemeTokens.Radius.key, isActive: isManual)
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Auto or Manual exposure")
        .accessibilityValue(isManual ? "Manual" : "Auto")
        .accessibilityHint("Toggles the manual ISO, shutter, EV, white balance, and focus tray.")
        .accessibilityAddTraits(isManual ? [.isSelected] : [])
    }
}
