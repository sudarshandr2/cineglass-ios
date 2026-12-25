import SwiftUI

/// Chooses the floating refractive-glass panel for the currently active `ViewfinderPanel`.
/// `.id(panel.id)` gives every panel a distinct identity so switching parameters cross-fades the
/// old panel out and the new one in from the same bottom anchor.
struct ViewfinderPanelHost: View {
    let panel: ViewfinderPanel
    let appState: AppState
    let maxHeight: CGFloat

    var body: some View {
        Group {
            switch panel {
            case .scrubber, .exposureBias, .manualFocus:
                ManualScrubberPopover(appState: appState, panel: panel)
            case .filmStockPicker:
                FilmStockPickerPopover(appState: appState, maxHeight: maxHeight)
            case .lensAperture:
                LensApertureSheet(appState: appState, maxHeight: maxHeight)
            case .optics:
                OpticsDrawer(appState: appState, maxHeight: maxHeight)
            case .filmLab:
                FilmLabPopover(appState: appState, maxHeight: maxHeight)
            }
        }
        .id(panel.id)
    }
}
