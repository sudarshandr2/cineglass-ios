import Foundation

/// Bottom editing tabs of the Stage 7 Darkroom editor.
enum DarkroomTab: String, CaseIterable, Identifiable, Sendable {
    case lens
    case filmLab
    case recipes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lens: "Lens"
        case .filmLab: "Film Lab"
        case .recipes: "Recipes"
        }
    }

    var systemImage: String {
        switch self {
        case .lens: "camera.aperture"
        case .filmLab: "film.stack"
        case .recipes: "bookmark"
        }
    }
}
