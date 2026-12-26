import Foundation

/// Top-level horizontal dock tabs of the bokeh-style Darkroom editor (Stage 9B-Fix-1C).
///
/// Replaces the tall vertical Lens / Film Lab / Recipes panel with a clean horizontal tab row:
/// `PRESETS · FILM · LENS · BLUR · CHROMA · SWIRL · SHAPE`.
enum DarkroomTab: String, CaseIterable, Identifiable, Sendable {
    case presets
    case film
    case lens
    case blur
    case chroma
    case swirl
    case shape

    var id: String { rawValue }

    var title: String {
        switch self {
        case .presets: "Presets"
        case .film: "Film"
        case .lens: "Lens"
        case .blur: "Blur"
        case .chroma: "Chroma"
        case .swirl: "Swirl"
        case .shape: "Shape"
        }
    }
}
