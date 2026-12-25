import Foundation

/// Every floating glass panel or precision ruler the Stage 8 viewfinder can present above the deck.
enum ViewfinderPanel: Equatable, Identifiable, Sendable, Hashable {
    /// Floating glass Film Stock selector opened from the top-center film stock pill.
    case filmStockPicker
    /// Engraved lens roster + virtual aperture / manual focal override sheet.
    case lensAperture
    /// Quick Optics drawer: aperture, focal length, and pipeline mode.
    case optics
    /// Quick Film Lab popover: stock, printer lights R/G/B, halation, grain.
    case filmLab
    /// Precision ruler for one of the Stage 2 parameter scales (aperture / focal / shutter / ISO / WB / film stock).
    case scrubber(ActiveParameterPopover)
    /// Exposure-compensation ruler (`-3.0 ... +3.0 EV`, 1/3-stop detents).
    case exposureBias
    /// Manual focus lens-position ruler (`0 = infinity ... 1 = closest`).
    case manualFocus

    var id: String {
        switch self {
        case .filmStockPicker: "filmStockPicker"
        case .lensAperture: "lensAperture"
        case .optics: "optics"
        case .filmLab: "filmLab"
        case .scrubber(let parameter): "scrubber.\(parameter.rawValue)"
        case .exposureBias: "exposureBias"
        case .manualFocus: "manualFocus"
        }
    }

    /// Header title shown inside the floating glass panel.
    var title: String {
        switch self {
        case .filmStockPicker: "Film Stock"
        case .lensAperture: "Lens & Aperture"
        case .optics: "Optics"
        case .filmLab: "Film Lab"
        case .scrubber(let parameter): parameter.title
        case .exposureBias: "Exposure Bias"
        case .manualFocus: "Manual Focus"
        }
    }

    /// `true` for precision ruler panels (handled by `ManualScrubberPopover`).
    var isScrubber: Bool {
        switch self {
        case .scrubber, .exposureBias, .manualFocus: true
        case .filmStockPicker, .lensAperture, .optics, .filmLab: false
        }
    }
}
