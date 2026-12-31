import Foundation

/// Every drawer / popover the Rams viewfinder can present. Only one can be open at a time:
/// * `.format` — compact resolution + aspect popover anchored below the top instrument bar.
/// * `.lensAperture` — bottom Lens & Aperture drawer opened by the LENS tile.
/// * `.scrubber` / `.exposureBias` / `.manualFocus` / `.optics` — legacy precision-ruler panels
///   kept for `AppState`'s unified scrubber API; the Rams manual tray drives the same parameter
///   plumbing directly through `ActiveParameterPopover`.
///
/// The Film Strip drawer is tracked separately by `AppState.isFilmStripPresented` and is mutually
/// exclusive with `activePanel`.
enum ViewfinderPanel: Equatable, Identifiable, Sendable, Hashable {
    /// Compact Resolution (`12MP | 24MP | 48MP`) + Aspect (`Native | 4:3 | 3:2 | 16:9 | ...`) popover.
    case format
    /// Engraved lens roster + virtual aperture / manual focal override drawer.
    case lensAperture
    /// Legacy quick Optics panel: aperture, focal length, and pipeline mode.
    case optics
    /// Legacy precision ruler for one of the Stage 2 parameter scales (aperture / focal / shutter / ISO / WB / film stock).
    case scrubber(ActiveParameterPopover)
    /// Legacy exposure-compensation ruler (`-3.0 ... +3.0 EV`, 1/3-stop detents).
    case exposureBias
    /// Legacy manual focus lens-position ruler (`0 = infinity ... 1 = closest`).
    case manualFocus

    var id: String {
        switch self {
        case .format: "format"
        case .lensAperture: "lensAperture"
        case .optics: "optics"
        case .scrubber(let parameter): "scrubber.\(parameter.rawValue)"
        case .exposureBias: "exposureBias"
        case .manualFocus: "manualFocus"
        }
    }

    /// Header title shown inside the panel.
    var title: String {
        switch self {
        case .format: "Format"
        case .lensAperture: "Lens & Aperture"
        case .optics: "Optics"
        case .scrubber(let parameter): parameter.title
        case .exposureBias: "Exposure Bias"
        case .manualFocus: "Manual Focus"
        }
    }
}
