import SwiftUI

/// Portrait lower camera deck (two calm rows above the home indicator, 16 pt side margins):
/// 1. **Instrument strip** — LENS and FILM matte `tactileKey` tiles side by side.
/// 2. **Shutter dock** — 48 pt last-photo thumbnail (opens Gallery) · 72 pt machined shutter ·
///    44 pt mechanical `A/M` toggle · 44 pt Live Depth toggle.
struct PortraitBottomDeck: View {
    let layout: ViewfinderLayoutMetrics
    let appState: AppState
    let installer: ModelInstallerModel
    let onOpenGallery: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            LensTileButton(appState: appState)
                .viewfinderPlacement(layout.lensTile)

            FilmTileButton(appState: appState)
                .viewfinderPlacement(layout.filmTile)

            CaptureThumbnailButton(
                thumbnailData: appState.lastThumbnailData,
                thumbnailToken: appState.lastCapture?.timestamp,
                summaryText: appState.lastCapture?.summaryText,
                pendingCount: appState.captureQueuePendingCount,
                progress: appState.captureQueueProgress,
                diameter: layout.thumbnailButton.width,
                action: onOpenGallery
            )
            .viewfinderPlacement(layout.thumbnailButton)

            MachinedShutterButton(
                isFilmMode: appState.cameraMode == .film,
                isCapturing: appState.isCapturing,
                onPressDown: { appState.shutterPressFeedback() },
                action: { appState.capture() }
            )
            .viewfinderPlacement(layout.shutterButton)

            AutoManualToggle(appState: appState, size: layout.manualModeButton.width)
                .viewfinderPlacement(layout.manualModeButton)

            LiveDepthToggleButton(
                appState: appState,
                installer: installer,
                size: layout.depthButton.width,
                onOpenSettings: onOpenSettings
            )
            .viewfinderPlacement(layout.depthButton)
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
    }
}
