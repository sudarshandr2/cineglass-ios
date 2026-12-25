import SwiftUI

/// `AF` / `MF` corner-bracket focus-mode button. Auto mode is neutral refractive glass; manual
/// focus glows Tungsten Amber with the active ring. Tapping toggles autofocus versus manual focus
/// (entering manual focus opens its focus-distance precision ruler).
struct FocusModeButton: View {
    let isManual: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            AutoFocusBracketIcon(mode: isManual ? .manual : .auto)
                .foregroundStyle(isManual ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .cineGlassPill(isActive: isManual, tone: .control)
                .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Focus mode")
        .accessibilityValue(isManual ? "Manual focus" : "Autofocus")
        .accessibilityHint(
            isManual
                ? "Switches back to autofocus."
                : "Switches to manual focus and opens the focus distance ruler."
        )
    }
}
