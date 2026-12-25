import Foundation

/// Photochemical process family of a film stock (Stage 9B).
enum FilmProcessType: String, Codable, Sendable, Hashable, CaseIterable {
    /// C-41 / ECN-2 colour negative: orange-masked coupler dyes inverted by the virtual scanner.
    case colorNegative
    /// E-6 colour reversal: direct positive-working dye image, zero orange mask.
    case e6Slide
    /// Silver gelatin black & white: panchromatic/orthopanchromatic luminance response + paper tone.
    case blackAndWhite

    var displayName: String {
        switch self {
        case .colorNegative: "Color Negative"
        case .e6Slide: "E-6 Slide"
        case .blackAndWhite: "Black & White"
        }
    }
}

/// Catalog category used for discovery and faceting.
enum FilmStockCategory: String, Codable, Sendable, Hashable, CaseIterable {
    case colorNegative
    case cinemaNegative
    case slide
    case blackAndWhite
    case archival

    var displayName: String {
        switch self {
        case .colorNegative: "Color Negative"
        case .cinemaNegative: "Cinema"
        case .slide: "Slide E-6"
        case .blackAndWhite: "B&W"
        case .archival: "Archival"
        }
    }
}

/// Physical C-41 integral orange coupler mask model (`Stage 9B PhotochemicalStages.metal`):
///
///     D_mask = D_mask0 * (1 - kappa * clamp(D_img / D_max, 0, 1))
///     T_neg  = 10^-(D_base + D_img + D_mask)
///
/// `dMask0RGB` are the unexposed mask densities (highest in blue so the base transmits orange),
/// `kappa` the mask-clearing coupling (`0...1`), and `dBaseRGB` the base+fog density.
struct OrangeMask: Codable, Sendable, Equatable, Hashable {
    var dMask0RGB: [Double] = [0.22, 0.48, 0.80]
    var kappa: Double = 0.55
    var dBaseRGB: [Double] = [0.05, 0.08, 0.14]

    /// Dense orange C-41 mask used by all colour-negative stocks without an explicit override.
    static let c41Kodak = OrangeMask(dMask0RGB: [0.20, 0.46, 0.78], kappa: 0.55, dBaseRGB: [0.05, 0.08, 0.14])
    /// Slightly warmer / thinner Fujifilm C-41 mask.
    static let c41Fuji = OrangeMask(dMask0RGB: [0.17, 0.42, 0.72], kappa: 0.48, dBaseRGB: [0.04, 0.07, 0.12])
    /// CineStill remjet-removed stock keeps its orange mask but carries less base density.
    static let c41CineStill = OrangeMask(dMask0RGB: [0.18, 0.43, 0.74], kappa: 0.52, dBaseRGB: [0.035, 0.06, 0.11])

    func resolvedDMaxRGB(_ fallback: [Double]) -> [Double] {
        let values = fallback.count == 3 ? fallback : [2.5, 2.5, 2.5]
        return values.map { $0 > 0.05 && $0.isFinite ? $0 : 2.5 }
    }
}
