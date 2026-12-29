import SwiftUI

/// Landscape bottom floating glass bar: rounded-square thumbnail · floating `A/M` manual toggle ·
/// unified `ISO | S | EV | WB` telemetry capsule · six-stop focal capsule with the glowing amber
/// ring · `AF`/`MF` bracket button. Strictly positioned from `ViewfinderLayoutMetrics`.
struct LandscapeBottomBar: View {
    let layout: ViewfinderLayoutMetrics
    let appState: AppState
    let onOpenGallery: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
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

            AutoManualToggle(appState: appState)
                .viewfinderPlacement(layout.landscapeManualModeButton)

            TelemetryCapsule(appState: appState)
                .viewfinderPlacement(layout.landscapeTelemetryCapsule)

            FocalLengthCapsule(appState: appState, height: layout.landscapeFocalCapsule.height)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .viewfinderPlacement(layout.landscapeFocalCapsule)

            FocusModeButton(isManual: appState.controlState.focusMode == .manual) {
                appState.toggleFocusMode()
            }
            .viewfinderPlacement(layout.landscapeFocusModeButton)
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
    }
}
