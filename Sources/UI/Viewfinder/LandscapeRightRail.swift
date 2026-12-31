import SwiftUI

/// Landscape right thumb rail: LENS and FILM matte instrument tiles at the top, the 72 pt machined
/// shutter in the lower-middle thumb zone, and a bottom row with the 48 pt last-photo thumbnail,
/// 44 pt `A/M` toggle, and 44 pt Live Depth toggle. Strictly positioned inside the trailing safe
/// area by `ViewfinderLayoutMetrics` (Dynamic Island and home indicator clear).
struct LandscapeRightRail: View {
    let layout: ViewfinderLayoutMetrics
    let appState: AppState
    let installer: ModelInstallerModel
    let onOpenGallery: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            LensTileButton(appState: appState)
                .viewfinderPlacement(layout.landscapeLensTile)

            FilmTileButton(appState: appState)
                .viewfinderPlacement(layout.landscapeFilmTile)

            MachinedShutterButton(
                isFilmMode: appState.cameraMode == .film,
                isCapturing: appState.isCapturing,
                onPressDown: { appState.shutterPressFeedback() },
                action: { appState.capture() }
            )
            .viewfinderPlacement(layout.landscapeShutterButton)

            CaptureThumbnailButton(
                thumbnailData: appState.lastThumbnailData,
                thumbnailToken: appState.lastCapture?.timestamp,
                summaryText: appState.lastCapture?.summaryText,
                pendingCount: appState.captureQueuePendingCount,
                progress: appState.captureQueueProgress,
                diameter: layout.landscapeThumbnailButton.width,
                action: onOpenGallery
            )
            .viewfinderPlacement(layout.landscapeThumbnailButton)

            AutoManualToggle(appState: appState, size: layout.landscapeManualModeButton.width)
                .viewfinderPlacement(layout.landscapeManualModeButton)

            LiveDepthToggleButton(
                appState: appState,
                installer: installer,
                size: layout.landscapeDepthButton.width,
                onOpenSettings: onOpenSettings
            )
            .viewfinderPlacement(layout.landscapeDepthButton)
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
    }
}
