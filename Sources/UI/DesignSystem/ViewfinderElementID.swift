import Foundation

/// Identifies every framed element of the floating refractive-glass viewfinder chrome.
enum ViewfinderElementID: String, Sendable, CaseIterable {
    // Top deck (Portrait Row A + Row B · Landscape single row)
    case topBar
    case settingsButton
    case flashButton
    case histogramPill
    case filmStockPill
    case aspectPill
    /// Slice 9D consolidated Format + Resolution picker pill.
    case formatPickerPill

    // Portrait Zone 2 framed optical window
    case viewfinderWindow

    // Portrait bottom deck
    case portraitDeck
    case focalCapsule
    case cinemaGlassPill
    /// Slice 9D floating `A/M` manual overlay toggle (replaced the RAW toggle badge).
    case manualModeButton
    case telemetryCapsule
    case focusModeButton
    case thumbnailButton
    case opticsButton
    case shutterButton
    case gridButton
    case reelButton

    // Landscape right rail
    case landscapeRail
    case railReelButton
    case railISOPill
    case railWBPill
    case railShutterButton
    case railLensButton

    // Landscape bottom bar
    case landscapeBottomBar
    case landscapeThumbnailButton
    case landscapeManualModeButton
    case landscapeTelemetryCapsule
    case landscapeFocalCapsule
    case landscapeFocusModeButton
}
