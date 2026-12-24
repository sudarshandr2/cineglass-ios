import SwiftUI

/// Thumb-zone manual control popover that floats directly above the bottom deck.
///
/// Shows the parameter title, live SF Mono readout, precision ruler scrubber, and an explicit
/// "Reset to Auto" button. Tap-outside, the Close button, or re-tapping the owning pill dismisses
/// it; tapping another pill swaps the popover content in place.
struct ManualScrubberPopover: View {
    let appState: AppState
    let parameter: ActiveParameterPopover

    var body: some View {
        let scale = appState.scale(for: parameter)
        let stepIndex = appState.currentStepIndex(for: parameter)
        let isManual = appState.isParameterManual(parameter)
        let isFilmStock = parameter == .filmStock

        VStack(spacing: 10) {
            ScrubberPopoverHeader(
                title: parameter.title,
                readout: readoutText,
                statusText: isFilmStock ? "STOCK" : (isManual ? "MANUAL" : "AUTO"),
                isActive: isManual,
                onClose: { appState.dismissPopover() }
            )

            PrecisionRulerScrubber(
                scale: scale,
                stepIndex: stepIndex,
                title: parameter.title,
                hint: scrubberHint(isManual: isManual, isFilmStock: isFilmStock),
                onStepChange: { index in
                    appState.applyStep(index, for: parameter)
                }
            )

            ScrubberResetButton(
                title: isFilmStock ? "Reset to Default Stock" : "Reset to Auto",
                isEnabled: isManual || (isFilmStock && appState.selectedFilmStock != .default)
            ) {
                appState.resetParameterToAuto(parameter)
            }
        }
        .padding(14)
        .cineGlassDeck()
    }

    private var readoutText: String {
        switch parameter {
        case .aperture:
            ParameterScale.formatAperture(appState.controlState.aperture)
        case .focal:
            ParameterScale.formatFocal(appState.controlState.targetFocalLength35mm)
        case .shutter:
            ParameterScale.formatShutter(seconds: appState.displayedShutterSeconds)
        case .iso:
            "ISO " + ParameterScale.formatISO(appState.displayedISO)
        case .whiteBalance:
            ParameterScale.formatKelvin(appState.controlState.whiteBalanceKelvin)
        case .filmStock:
            appState.selectedFilmStock.shortName
        }
    }

    private func scrubberHint(isManual: Bool, isFilmStock: Bool) -> String {
        if isFilmStock {
            return "Swipe up or down to change film stock."
        }
        if isManual {
            return "Swipe up or down to adjust. Reset to Auto returns to lens auto."
        }
        return "Swipe up or down to override automatically."
    }
}
