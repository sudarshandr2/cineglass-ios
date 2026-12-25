import Foundation

/// The four launch film stocks (PLAN.md §6.2), exposed in Stage 2 as a selector ready for the
/// Stage 4 Film V2 engine to bind its JSON profiles to these stable identifiers.
enum FilmStockOption: String, CaseIterable, Identifiable, Sendable, Hashable {
    case vision3_500T_2383 = "vision3_500t_2383"
    case vision3_250D_2383 = "vision3_250d_2383"
    case vision3_500T_3513 = "vision3_500t_3513"
    case archivalFadedPrint = "archival_faded_print"

    var id: String { rawValue }

    /// Default stock at launch (Tungsten 500T printed on Kodak 2383).
    static let `default` = FilmStockOption.vision3_500T_2383

    /// Short print-stock badge for the neutral pill and quick badge (e.g. `"2383"`).
    var badge: String {
        switch self {
        case .vision3_500T_2383, .vision3_250D_2383: "2383"
        case .vision3_500T_3513: "3513"
        case .archivalFadedPrint: "FADE"
        }
    }

    /// Compact ruler endpoint label.
    var dialLabel: String {
        switch self {
        case .vision3_500T_2383: "500T 2383"
        case .vision3_250D_2383: "250D 2383"
        case .vision3_500T_3513: "500T 3513"
        case .archivalFadedPrint: "FADED"
        }
    }

    /// Compact label shown inside the top-center viewfinder film stock pill.
    var pillLabel: String {
        switch self {
        case .vision3_500T_2383: "500T · 2383"
        case .vision3_250D_2383: "250D · 2383"
        case .vision3_500T_3513: "500T · 3513"
        case .archivalFadedPrint: "Archival"
        }
    }

    /// Compact popover readout.
    var shortName: String {
        switch self {
        case .vision3_500T_2383: "500T · 2383"
        case .vision3_250D_2383: "250D · 2383"
        case .vision3_500T_3513: "500T · 3513"
        case .archivalFadedPrint: "FADED PRINT"
        }
    }

    /// Full human-readable stock description.
    var displayName: String {
        switch self {
        case .vision3_500T_2383: "Vision3 500T · Kodak 2383"
        case .vision3_250D_2383: "Vision3 250D · Kodak 2383"
        case .vision3_500T_3513: "Vision3 500T · Fuji 3513"
        case .archivalFadedPrint: "Archival Faded Print"
        }
    }

    /// Next stock in roster order, wrapping around (used by the quick badge).
    var next: FilmStockOption {
        let options = Self.allCases
        guard let index = options.firstIndex(of: self) else { return .default }
        return options[(index + 1) % options.count]
    }

    /// Zero-based roster index.
    var rosterIndex: Int {
        Self.allCases.firstIndex(of: self) ?? 0
    }
}
