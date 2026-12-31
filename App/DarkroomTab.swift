import Foundation

/// Top-level category tabs of the Gallery Photo Mode integrated bottom settings deck.
///
/// Maps every canonical `DarkroomState` control group:
/// `Looks` (presets + save look) · `Film` (stock + grain/halation/lights) · `Lens` (lens cards +
/// aperture ruler + aspect) · `Depth` (blur/focus/depth) · `Tone` (chroma/swirl/tone).
enum DarkroomTab: String, CaseIterable, Identifiable, Sendable {
    case looks
    case film
    case lens
    case depth
    case tone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .looks: "Looks"
        case .film: "Film"
        case .lens: "Lens"
        case .depth: "Depth"
        case .tone: "Tone"
        }
    }
}
