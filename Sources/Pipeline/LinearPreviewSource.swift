import Foundation

/// Pre-demosaiced linear RGB pixels for fast Darkroom interactive previews (≤ 1024 px long edge).
///
/// Built once per opened session by `MasterRenderCoordinator.makePreviewSource(payload:maxLongEdge:)`
/// so lens / aperture / focus / film edits never re-run RAW demosaic or CoreML depth; each preview
/// reuses this buffer with the cached `MetricDepthMap` at the `.interactivePreview` tier.
struct LinearPreviewSource: Sendable, Equatable {
    /// Row-major linear sRGB RGB floats (`width * height * 3`).
    let rgb: [Float]
    let width: Int
    let height: Int
    /// Full-resolution dimensions of the demosaiced source (the `.fullCinemaExport` working size).
    let sourceWidth: Int
    let sourceHeight: Int

    var pixelCount: Int { max(width * height, 0) }
}
