import Foundation

/// Serialized native depth map delivered with a capture (`AVDepthData` fallback for Stage 5+).
///
/// Encoded as a binary property list so the pixel values stay compact and `Sendable`.
struct DepthMapArchive: Sendable, Codable, Equatable {
    let width: Int
    let height: Int
    /// `true` when `values` are disparity (inverse depth) rather than meters.
    let isDisparity: Bool
    /// `AVDepthData.Accuracy` raw value of the source depth data.
    let depthDataAccuracyRawValue: Int
    /// `true` when the system filled invalid depth pixels.
    let isFiltered: Bool
    /// Row-major Float32 values: meters when `isDisparity == false`, otherwise disparity.
    let values: [Float]
}
