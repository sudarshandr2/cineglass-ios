import Foundation

/// Aspect-fill crop rectangle (absolute source pixels, exclusive max) used to feed one
/// `854 × 480` Depth Pro 2 pass. Mirrors Apple's demo preprocessing:
/// `fillScale = max(modelWidth / w, modelHeight / h)` with a centered crop.
///
/// Retained for the legacy metric helpers/tests; the live estimator uses the upright,
/// aspect-preserving `DepthModelCanvasFit` (no 90° rotation, no anisotropic stretch).
struct DepthModelCrop: Sendable, Equatable {
    let x0: Int
    let y0: Int
    let x1: Int
    let y1: Int

    var width: Int { x1 - x0 }
    var height: Int { y1 - y0 }
}
