import SwiftUI

/// Routes the single active drawer/popover (`ViewfinderPanel`): the compact format popover
/// (anchored directly below the top instrument bar) and the bottom Lens & Aperture drawer. The
/// Film Strip drawer is toggled through `AppState.isFilmStripPresented`; only one drawer can be
/// open at a time and `.id(panel.id)` cross-fades between panels.
struct ViewfinderPanelHost: View {
    let panel: ViewfinderPanel
    let appState: AppState
    let layout: ViewfinderLayoutMetrics

    var body: some View {
        let formatRect = layout.formatPopoverRect
        let lensRect = layout.lensDrawerRect
        return ZStack(alignment: .topLeading) {
            switch panel {
            case .format:
                FormatPopover(appState: appState)
                    .frame(width: formatRect.width, height: formatRect.height)
                    .offset(x: formatRect.minX, y: formatRect.minY)
            case .lensAperture:
                LensDrawer(appState: appState)
                    .frame(width: lensRect.width, height: lensRect.height)
                    .offset(x: lensRect.minX, y: lensRect.minY)
            default:
                EmptyView()
            }
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
        .id(panel.id)
    }
}
