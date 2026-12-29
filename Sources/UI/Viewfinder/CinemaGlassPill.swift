import SwiftUI

/// Compact glass Cinema Glass pill (`Q 28` / `HC 80` / …) paired with the physical hardware
/// focal stops in Zone 3 Row 1. Tapping opens the 6-lens Cinema Glass & Virtual Aperture picker
/// (`.lensAperture` panel), replacing the duplicate lens menu from the old top bar.
struct CinemaGlassPill: View {
    let appState: AppState

    private var lens: LensProfile? { appState.selectedLens }

    private var isActive: Bool {
        appState.activePanel == .lensAperture
            || appState.controlState.isApertureManual
            || appState.controlState.isFocalLengthManual
    }

    var body: some View {
        let title = lens?.dialName ?? CameraNoneSelection.displayName
        let aperture = lens == nil ? "Bypass" : ParameterScale.formatAperture(appState.controlState.aperture)
        Button {
            appState.togglePanel(.lensAperture)
        } label: {
            VStack(spacing: 1) {
                Text(title)
                    .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                    .foregroundStyle(isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.58)
                Text(aperture)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.84))
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cineGlassPill(isActive: isActive, tone: .control)
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Cinema Glass lens and virtual aperture")
        .accessibilityValue("\(title), \(aperture)")
        .accessibilityHint("Opens the six-lens Cinema Glass roster and Virtual Aperture picker.")
    }
}
