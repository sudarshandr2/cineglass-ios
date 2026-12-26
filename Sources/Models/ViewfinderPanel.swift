import Foundation

/// Every floating glass panel or precision ruler the viewfinder can present above the deck.
///
/// Stage 9B-Fix-1C retired the mid-screen Film Stock and Film Lab popovers: film stock preview
/// now lives in the compact horizontal `FilmStockStripView` under the top Film pill, and the
/// full-screen `FilmStudioSheet` is presented from the bottom-right Film Reel button.
enum ViewfinderPanel: Equatable, Identifiable, Sendable, Hashable {
    /// Engraved lens roster + virtual aperture / manual focal override sheet.
    case lensAperture
    /// Quick Optics drawer: aperture, focal length, and pipeline mode.
    case optics
    /// Precision ruler for one of the Stage 2 parameter scales (aperture / focal / shutter / ISO / WB / film stock).
    case scrubber(ActiveParameterPopover)
    /// Exposure-compensation ruler (`-3.0 ... +3.0 EV`, 1/3-stop detents).
    case exposureBias
    /// Manual focus lens-position ruler (`0 = infinity ... 1 = closest`).
    case manualFocus

    var id: String {
        switch self {
        case .lensAperture: "lensAperture"
        case .optics: "optics"
        case .scrubber(let parameter): "scrubber.\(parameter.rawValue)"
        case .exposureBias: "exposureBias"
        case .manualFocus: "manualFocus"
        }
    }

    /// Header title shown inside the floating glass panel.
    var title: String {
        switch self {
        case .lensAperture: "Lens & Aperture"
        case .optics: "Optics"
        case .scrubber(let parameter): parameter.title
        case .exposureBias: "Exposure Bias"
        case .manualFocus: "Manual Focus"
        }
    }
}
