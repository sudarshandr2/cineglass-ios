import SwiftUI

/// Chooses the floating refractive-glass panel for the currently active `ViewfinderPanel`.
/// `.id(panel.id)` gives every panel a distinct identity so switching parameters cross-fades the
/// old panel out and the new one in from the same bottom anchor.
///
/// Film Stock and Film Lab popovers were retired in Stage 9B-Fix-1C (replaced by the compact
/// `FilmStockStripView` and the full-screen `FilmStudioSheet`).
struct ViewfinderPanelHost: View {
    let panel: ViewfinderPanel
    let appState: AppState
    let maxHeight: CGFloat

    var body: some View {
        Group {
            switch panel {
            case .scrubber, .exposureBias, .manualFocus:
                ManualScrubberPopover(appState: appState, panel: panel)
            case .lensAperture:
                LensApertureSheet(appState: appState, maxHeight: maxHeight)
            case .optics:
                OpticsDrawer(appState: appState, maxHeight: maxHeight)
            }
        }
        .id(panel.id)
    }
}
