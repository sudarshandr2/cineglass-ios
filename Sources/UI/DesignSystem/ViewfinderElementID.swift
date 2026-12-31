import Foundation

/// Identifies every framed element of the Rams viewfinder chrome (shared by Portrait and
/// Landscape layouts, used by `ViewfinderLayoutMetrics.elementFrames` and layout bounds tests).
enum ViewfinderElementID: String, Sendable, CaseIterable {
    // Top instrument bar (single 44 pt bar shared by Portrait and Landscape)
    case topBar
    case modeSwitch
    /// Center optical format button (resolution + aspect popover trigger).
    case formatPickerPill
    /// Stage 13A quiet 44 pt HDR gain map toggle pill.
    case hdrToggle
    case flashButton
    case settingsButton

    // Optical viewfinder window
    case viewfinderWindow

    // Portrait lower camera deck
    case portraitDeck
    case lensTile
    case filmTile
    case manualModeButton
    case depthButton
    case thumbnailButton
    case shutterButton

    // Landscape right thumb rail
    case landscapeRail
    case landscapeLensTile
    case landscapeFilmTile
    case landscapeShutterButton
    case landscapeThumbnailButton
    case landscapeManualModeButton
    case landscapeDepthButton
}
