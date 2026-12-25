import SwiftUI

/// Thumb-zone floating Liquid Glass precision ruler popover for every scrubable parameter:
/// ISO / Shutter / WB / Aperture / Focal / Film Stock, plus Exposure Compensation (EV) and
/// Manual Focus. Shows the parameter title, live SF Mono readout, precision ruler, and an explicit
/// reset-to-Auto button. Re-tapping the owning control, tapping outside, or Close dismisses it;
/// switching to another parameter swaps the content in place.
struct ManualScrubberPopover: View {
    let appState: AppState
    let panel: ViewfinderPanel

    var body: some View {
        let activeScale = appState.scale(for: panel)
        let stepIndex = appState.currentStepIndex(for: panel)
        let isManual = appState.isPanelManual(panel)

        VStack(spacing: 10) {
            ScrubberPopoverHeader(
                title: panel.title,
                readout: appState.readout(for: panel),
                statusText: appState.panelStatusText(for: panel),
                isActive: isManual,
                onClose: { appState.dismissPanel() }
            )

            PrecisionRulerScrubber(
                scale: activeScale,
                stepIndex: stepIndex,
                title: panel.title,
                hint: appState.panelScrubberHint(for: panel),
                onStepChange: { index in
                    appState.applyStep(index, for: panel)
                }
            )

            ScrubberResetButton(
                title: resetTitle,
                isEnabled: isManual
            ) {
                appState.resetPanel(panel)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity)
        .cineGlassDeck()
    }

    private var resetTitle: String {
        switch panel {
        case .exposureBias: "Reset to Zero EV"
        case .manualFocus: "Reset to Autofocus"
        case .scrubber(.filmStock): "Reset to Default Stock"
        default: "Reset to Auto"
        }
    }
}
