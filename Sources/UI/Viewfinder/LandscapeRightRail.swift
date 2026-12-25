import SwiftUI

/// Landscape right vertical thumb-zone rail: golden Film Reel, circular `ISO` pill, circular `WB`
/// pill, the crimson cinema shutter, and the Lens / Aperture camera button. Positioned between the
/// top bar and the bottom bar inside the safe area with Dynamic Island leading clearance preserved.
struct LandscapeRightRail: View {
    let layout: ViewfinderLayoutMetrics
    let appState: AppState

    var body: some View {
        ZStack(alignment: .topLeading) {
            filmReelButton
                .viewfinderPlacement(layout.railReelButton)

            RailCircularPill(
                label: "ISO",
                value: isoValue,
                isPresented: appState.activePanel == .scrubber(.iso),
                isManual: appState.controlState.isExposureManual,
                accessibilityTitle: "ISO",
                accessibilityValue: isoValue,
                resetActionName: "Reset ISO to Auto",
                onTap: { appState.togglePanel(.scrubber(.iso)) },
                onReset: { appState.resetParameterToAuto(.iso) }
            )
            .viewfinderPlacement(layout.railISOPill)

            RailCircularPill(
                label: "WB",
                value: whiteBalanceValue,
                isPresented: appState.activePanel == .scrubber(.whiteBalance),
                isManual: appState.controlState.whiteBalanceMode == .manual,
                accessibilityTitle: "White balance",
                accessibilityValue: ParameterScale.formatKelvin(appState.controlState.whiteBalanceKelvin),
                resetActionName: "Reset white balance to Auto",
                onTap: { appState.togglePanel(.scrubber(.whiteBalance)) },
                onReset: { appState.resetParameterToAuto(.whiteBalance) }
            )
            .viewfinderPlacement(layout.railWBPill)

            CinemaShutterButton(
                isCapturing: appState.isCapturing,
                onPressDown: { appState.shutterPressFeedback() },
                action: { appState.capture() }
            )
            .viewfinderPlacement(layout.railShutterButton)

            lensButton
                .viewfinderPlacement(layout.railLensButton)
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
    }

    // MARK: - Readouts

    private var isoValue: String {
        ParameterScale.formatISO(appState.displayedISO)
    }

    /// Compact Kelvin for the 44 pt circle (`5.6K`, `9.0K`); full value stays in VoiceOver + ruler.
    private var whiteBalanceValue: String {
        let kelvin = appState.controlState.whiteBalanceKelvin
        let short = (kelvin / 1000).formatted(.number.precision(.fractionLength(1)).grouping(.never))
        return "\(short)K"
    }

    private var filmReelButton: some View {
        let isActive = appState.activePanel == .filmLab || appState.filmLab.isCustomized
        return GlassCircleButton(
            label: "Film Lab",
            value: "\(appState.selectedFilmStock.displayName)\(appState.filmLab.isCustomized ? ", custom timing" : "")",
            hint: "Opens stock, printer lights, halation, and grain.",
            diameter: layout.railReelButton.width,
            isActive: isActive,
            action: { appState.togglePanel(.filmLab) }
        ) {
            FilmReelIcon(size: layout.railReelButton.width * 0.58)
        }
    }

    private var lensButton: some View {
        let isActive = appState.activePanel == .lensAperture
            || appState.controlState.isApertureManual
            || appState.controlState.isFocalLengthManual
        return GlassCircleButton(
            label: "Lens and aperture",
            value: "\(ParameterScale.formatAperture(appState.controlState.aperture)), \(appState.selectedLens?.engravingLabel ?? "No lens")",
            hint: "Opens the lens roster, virtual aperture, and manual focal override.",
            diameter: layout.railLensButton.width,
            isActive: isActive,
            action: { appState.togglePanel(.lensAperture) }
        ) {
            Image(systemName: "camera.aperture")
                .font(.system(size: layout.railLensButton.width * 0.40, weight: .semibold))
        }
    }
}
