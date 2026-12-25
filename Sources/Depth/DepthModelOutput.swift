import Foundation

/// Result of one Depth Pro 2 CoreML pass, already converted from Apple's focal-normalized
/// `inverse_depth` output into metric depth in meters.
struct ModelDepthOutput: Sendable, Equatable {
    let width: Int
    let height: Int
    /// Row-major metric depth in meters (`f_px / (W * max(inverse_depth, 1e-6))`).
    let depthMeters: [Double]
}
