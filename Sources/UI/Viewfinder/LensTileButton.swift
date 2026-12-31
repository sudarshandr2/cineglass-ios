import SwiftUI

/// LENS instrument tile: shows `Q 28 · f/1.7` (or `None`) and opens the bottom Lens & Aperture
/// drawer. The amber dot marks an active lens simulation; the amber border marks the open drawer.
struct LensTileButton: View {
    let appState: AppState

    var body: some View {
        let lens = appState.selectedLens
        let aperture = ParameterScale.formatAperture(appState.controlState.aperture)
        let value = lens.map { "\($0.engravingLabel) · \(aperture)" } ?? CameraNoneSelection.displayName
        InstrumentTile(
            title: "LENS",
            value: value,
            isActive: lens != nil,
            isPresented: appState.activePanel == .lensAperture,
            accessibilityLabel: "Lens",
            accessibilityValue: lens.map { "\($0.displayName), \(aperture)" } ?? "None, no lens simulation",
            accessibilityHint: "Opens the lens and aperture drawer.",
            action: { appState.togglePanel(.lensAperture) }
        )
    }
}
