import Foundation

/// Thumb-deck parameter pills; the non-`nil` value identifies the open `ManualScrubberPopover`.
enum ActiveParameterPopover: String, CaseIterable, Identifiable, Sendable, Hashable {
    case aperture
    case focal
    case shutter
    case iso
    case whiteBalance
    case filmStock

    var id: String { rawValue }

    /// Popover header title.
    var title: String {
        switch self {
        case .aperture: "Aperture"
        case .focal: "Focal Length"
        case .shutter: "Shutter"
        case .iso: "ISO"
        case .whiteBalance: "White Balance"
        case .filmStock: "Film Stock"
        }
    }

    /// `true` for parameters with an Auto / Manual hardware coupling.
    /// Film Stock is a free selector (no Auto state) until the Stage 4 Film V2 engine binds to it.
    var supportsManualAuto: Bool {
        self != .filmStock
    }
}
