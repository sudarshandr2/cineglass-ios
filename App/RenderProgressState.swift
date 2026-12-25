import Foundation

/// Live Full Cinema Export progress surfaced by `RenderProgressHUD`.
///
/// Optical stages stream `OpticalStageProgress` (1…23) from `MasterRenderCoordinator`; the film,
/// encoding, and Photos-save phases follow as compact phase states.
struct RenderProgressState: Sendable, Equatable {
    enum Phase: Sendable, Equatable {
        case optical
        case film
        case encoding
        case saving
    }

    var phase: Phase
    var stage: Int
    var total: Int
    var label: String

    init(phase: Phase, stage: Int, total: Int, label: String) {
        self.phase = phase
        self.stage = stage
        self.total = max(total, 1)
        self.label = label
    }

    /// Maps one streamed `OpticalStageProgress` event onto the HUD state.
    init(opticalEvent: OpticalStageProgress) {
        self.phase = .optical
        self.stage = min(max(opticalEvent.stage, 1), max(opticalEvent.total, 1))
        self.total = max(opticalEvent.total, 1)
        self.label = opticalEvent.label
    }

    static let filmPhase = RenderProgressState(
        phase: .film,
        stage: 23,
        total: 23,
        label: "Film V2 · Halation → Negative → Print → Export"
    )

    static let encodingPhase = RenderProgressState(
        phase: .encoding,
        stage: 23,
        total: 23,
        label: "Encoding 10-bit HEIF + CineGlass EXIF"
    )

    static let savingPhase = RenderProgressState(
        phase: .saving,
        stage: 23,
        total: 23,
        label: "Saving to Photos"
    )

    /// `"Stage 15/23 · Gathering Background Bokeh"` for optical stages; the phase label otherwise.
    var titleText: String {
        switch phase {
        case .optical:
            "Stage \(stage)/\(total) · \(label)"
        case .film, .encoding, .saving:
            label
        }
    }

    var phaseBadge: String {
        switch phase {
        case .optical: "OPTICAL 23"
        case .film: "FILM V2"
        case .encoding: "ENCODE"
        case .saving: "PHOTOS"
        }
    }

    /// Overall completion fraction in `[0, 1]`.
    var fraction: Double {
        switch phase {
        case .optical:
            let clamped = Double(min(max(stage, 0), total))
            return 0.04 + 0.88 * clamped / Double(max(total, 1))
        case .film: return 0.95
        case .encoding: return 0.98
        case .saving: return 0.99
        }
    }

    var captionText: String {
        switch phase {
        case .optical:
            stage >= total
                ? "Next · Film V2 halation, negative, print & export"
                : "Full resolution · all 23 optical stages"
        case .film:
            "Film V2 Steps 6–15 on the optically rendered frame"
        case .encoding:
            "10-bit HEIF with lens + film EXIF metadata"
        case .saving:
            "Writing to the Photos library"
        }
    }
}
