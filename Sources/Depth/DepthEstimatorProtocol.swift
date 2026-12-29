import Foundation

/// Where a `MetricDepthMap` originated (PLAN.md §8 depth isolation).
enum DepthSource: String, Sendable, Codable, Hashable {
    case depthPro2Tiled
    case depthPro2Global
    case avDepthData
    case heuristicFallback
}

/// Normalized metric inverse-depth map (`1 / meters`) with pixel focal length metadata.
///
/// Inverse depth is stored row-major as a `Float` buffer (values `> 0` in `1/m`;
/// non-positive / invalid samples are stored as `0`). Keeping depth in inverse form
/// matches the Stage 8 guided-bilateral refinement domain and depth-map weighting.
struct MetricDepthMap: Sendable, Equatable {
    let width: Int
    let height: Int
    /// Row-major inverse metric depth in `1 / meters`.
    let inverseDepth: [Float]
    /// Focal length in pixels for this map's resolution (`f_eq / 36 * reference edge`: long edge
    /// for the upright Depth Pro 2 estimator, width for the legacy native fallback).
    let focalLengthPx: Double
    let source: DepthSource
    /// Continuous `[0, 1]` Vision person alpha matte at this map's resolution when hybrid
    /// Depth Pro 2 + Apple Vision person/hair matting ran (`nil` for cached / non-person maps).
    let personMatte: VisionPersonMatte?

    init(
        width: Int,
        height: Int,
        inverseDepth: [Float],
        focalLengthPx: Double,
        source: DepthSource,
        personMatte: VisionPersonMatte? = nil
    ) {
        self.width = width
        self.height = height
        self.inverseDepth = inverseDepth
        self.focalLengthPx = focalLengthPx
        self.source = source
        self.personMatte = personMatte
    }

    var pixelCount: Int { max(width * height, 0) }

    /// Row-major metric depth in meters (`0` where inverse depth is invalid).
    var depthMeters: [Float] {
        inverseDepth.map { value in
            guard value.isFinite, value > 1e-6 else { return 0 }
            return 1.0 / value
        }
    }

    /// Metric depth in meters at a pixel, or `nil` when invalid / out of bounds.
    func depthMeters(atX x: Int, y: Int) -> Float? {
        guard width > 0, height > 0, x >= 0, x < width, y >= 0, y < height else { return nil }
        let value = inverseDepth[y * width + x]
        guard value.isFinite, value > 1e-6 else { return nil }
        return 1.0 / value
    }

    /// Inverse depth at a pixel, or `nil` when invalid / out of bounds.
    func inverseDepth(atX x: Int, y: Int) -> Float? {
        guard width > 0, height > 0, x >= 0, x < width, y >= 0, y < height else { return nil }
        let value = inverseDepth[y * width + x]
        guard value.isFinite, value > 1e-6 else { return nil }
        return value
    }
}

/// Immutable per-frame input shared by every `DepthEstimatorProtocol` implementation.
///
/// `rgbLinear` carries optionally available linear RGB pixels (row-major RGB, `width*height*3`)
/// for learned estimators; offline / pre-download estimators can fall back to `depthArchive` or
/// a deterministic metric plane when `rgbLinear` is absent.
struct DepthEstimationInput: Sendable {
    let width: Int
    let height: Int
    let rgbLinear: [Float]?
    /// EXIF 35mm-equivalent focal length when available.
    let exifFocalLength35mm: Double?
    let depthArchive: DepthMapArchive?

    init(
        width: Int,
        height: Int,
        rgbLinear: [Float]? = nil,
        exifFocalLength35mm: Double? = nil,
        depthArchive: DepthMapArchive? = nil
    ) {
        self.width = width
        self.height = height
        self.rgbLinear = rgbLinear
        self.exifFocalLength35mm = exifFocalLength35mm
        self.depthArchive = depthArchive
    }
}

/// Errors thrown by depth estimators.
enum DepthEstimationError: Error, LocalizedError, Sendable, Equatable {
    case invalidInput(String)
    case modelUnavailable
    case inferenceFailed(String)
    case noValidDepth
    case timedOut(Double)

    var errorDescription: String? {
        switch self {
        case .invalidInput(let detail): "Invalid depth input: \(detail)"
        case .modelUnavailable: "The depth estimation model is not installed."
        case .inferenceFailed(let detail): "Depth inference failed: \(detail)"
        case .noValidDepth: "No valid metric depth samples were produced."
        case .timedOut(let seconds):
            "Depth inference timed out after \(Int(max(seconds, 0).rounded())) s."
        }
    }
}

/// Swappable metric-depth inference boundary isolating Depth Pro 2 from optical stages.
///
/// `DepthPro2CoreMLEstimator` implements the learned tiled pipeline; `NativeDepthFallback`
/// converts native `AVDepthData` (`DepthMapArchive`) or synthesizes a smooth metric plane
/// so the app works offline before model download. Stage 6 can later swap in a LiDAR or
/// commercial model by conforming to this protocol without touching the optical engine.
protocol DepthEstimatorProtocol: Sendable {
    func estimateMetricDepth(for input: DepthEstimationInput) async throws -> MetricDepthMap

    /// Effort-aware entry point used by the optical pipeline (interactive preview vs. full
    /// export). Estimators that don't vary by effort inherit the default below.
    func estimateMetricDepth(
        for input: DepthEstimationInput,
        qualityMode: DepthPro2QualityMode
    ) async throws -> MetricDepthMap
}

extension DepthEstimatorProtocol {
    func estimateMetricDepth(
        for input: DepthEstimationInput,
        qualityMode: DepthPro2QualityMode
    ) async throws -> MetricDepthMap {
        _ = qualityMode
        return try await estimateMetricDepth(for: input)
    }
}
