import Foundation

/// Upright, aspect-preserving fit of an image inside a Depth Pro 2 `W×H` canvas.
///
/// The source orientation is always preserved (portrait stays portrait, landscape stays
/// landscape), the same scale is applied to both axes, and the active region is centered with
/// neutral mid-grey (`0.5` in sRGB `[0, 1]`) padding on the inactive sidebars. The predicted
/// model depth is cropped/unpadded back to the exact active region before resampling to the
/// working map.
struct DepthModelCanvasFit: Sendable, Equatable {
    let sourceWidth: Int
    let sourceHeight: Int
    let modelWidth: Int
    let modelHeight: Int
    /// Isotropic source-pixels -> model-pixels scale (`min(modelW/srcW, modelH/srcH)`).
    let scale: Double
    /// Active image rectangle inside the model canvas (exclusive max).
    let activeX: Int
    let activeY: Int
    let activeWidth: Int
    let activeHeight: Int

    /// Long edge of the active image inside the model canvas (orientation-independent focal
    /// reference for the 36 mm full-frame convention).
    var activeLongEdge: Int { max(activeWidth, activeHeight) }
    /// `true` only if preprocessing rotated the source image. Always `false` (upright contract).
    var rotated: Bool { false }
}
