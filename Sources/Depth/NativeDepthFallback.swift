import Foundation

/// Offline / pre-download `DepthEstimatorProtocol` implementation.
///
/// Converts native `AVDepthData` stored in `DepthMapArchive` (`DepthFloat32/16` in meters
/// or `DisparityFloat32/16` in `1/meters`) into a normalized metric inverse-depth map whose
/// `focalLengthPx` is scaled by EXIF 35mm-equivalent focal length. If no usable native depth
/// is present (Simulator, stripped import), synthesizes a smooth, finite metric depth plane
/// so every downstream optical stage remains safe and deterministic.
struct NativeDepthFallback: DepthEstimatorProtocol {
    static let defaultEquivalentFocalLengthMM = 50.0
    /// Minimum recognized subject distance and maximum metric inverse depth (`1 / 0.05 m`).
    static let maximumInverseDepth: Double = 20.0
    /// Maximum recognized subject distance (`1000 m`) and minimum metric inverse depth.
    static let minimumInverseDepth: Double = 0.001

    func estimateMetricDepth(for input: DepthEstimationInput) async throws -> MetricDepthMap {
        Self.makeMetricDepthMap(for: input)
    }

    /// Pure conversion entry point (unit-testable off-device).
    static func makeMetricDepthMap(for input: DepthEstimationInput) -> MetricDepthMap {
        if let archive = input.depthArchive,
           let converted = convertArchive(archive, exifFocalLength35mm: input.exifFocalLength35mm) {
            return converted
        }
        return heuristicPlane(
            width: max(input.width, 1),
            height: max(input.height, 1),
            exifFocalLength35mm: input.exifFocalLength35mm
        )
    }

    /// Converts a captured `DepthMapArchive` into a metric inverse-depth map.
    ///
    /// Returns `nil` when the archive is empty, malformed, or contains no valid pixels.
    static func convertArchive(
        _ archive: DepthMapArchive,
        exifFocalLength35mm: Double?
    ) -> MetricDepthMap? {
        let width = archive.width
        let height = archive.height
        guard width > 0, height > 0, archive.values.count >= width * height else {
            return nil
        }
        let equivalentFocalMM = resolvedEquivalentFocalLengthMM(exifFocalLength35mm: exifFocalLength35mm)
        let focalLengthPx = pixelFocalLength(equivalentFocalMM: equivalentFocalMM, widthPx: width)
        let count = width * height
        var inverse = [Float](repeating: 0, count: count)
        var validCount = 0

        if archive.isDisparity {
            // AVDepthData disparity formats (`kCVPixelFormatType_DisparityFloat*`) are
            // normalized disparity in 1/meters: `pixelShift / (focalPx * baselineMeters)`.
            for index in 0..<count {
                let raw = Double(archive.values[index])
                guard raw.isFinite, raw > 0 else { continue }
                let clamped = min(max(raw, minimumInverseDepth), maximumInverseDepth)
                inverse[index] = Float(clamped)
                validCount += 1
            }
        } else {
            // Depth formats are in meters; convert to inverse meters.
            for index in 0..<count {
                let meters = Double(archive.values[index])
                guard meters.isFinite, meters > 0 else { continue }
                let inv = 1.0 / meters
                guard inv.isFinite else { continue }
                let clamped = min(max(inv, minimumInverseDepth), maximumInverseDepth)
                inverse[index] = Float(clamped)
                validCount += 1
            }
        }

        guard validCount > 0 else { return nil }
        return MetricDepthMap(
            width: width,
            height: height,
            inverseDepth: inverse,
            focalLengthPx: focalLengthPx,
            source: .avDepthData
        )
    }

    /// Smooth deterministic metric depth plane used when no native depth exists.
    ///
    /// Depth ramps gently from 3.0 m (top-left) to 4.25 m (bottom-right); the
    /// inverse-depth buffer is strictly finite and positive everywhere.
    static func heuristicPlane(
        width: Int,
        height: Int,
        exifFocalLength35mm: Double? = nil
    ) -> MetricDepthMap {
        let safeWidth = max(width, 1)
        let safeHeight = max(height, 1)
        let equivalentFocalMM = resolvedEquivalentFocalLengthMM(exifFocalLength35mm: exifFocalLength35mm)
        let focalLengthPx = pixelFocalLength(equivalentFocalMM: equivalentFocalMM, widthPx: safeWidth)
        var inverse = [Float](repeating: 0, count: safeWidth * safeHeight)
        let invW = 1.0 / Double(safeWidth)
        let invH = 1.0 / Double(safeHeight)
        for y in 0..<safeHeight {
            let yn = (Double(y) + 0.5) * invH
            for x in 0..<safeWidth {
                let xn = (Double(x) + 0.5) * invW
                let depth = 3.0 + 0.9 * xn + 0.35 * yn
                inverse[y * safeWidth + x] = Float(1.0 / depth)
            }
        }
        return MetricDepthMap(
            width: safeWidth,
            height: safeHeight,
            inverseDepth: inverse,
            focalLengthPx: focalLengthPx,
            source: .heuristicFallback
        )
    }

    /// Resolves 35mm-equivalent focal length from EXIF with a 50mm fallback.
    static func resolvedEquivalentFocalLengthMM(exifFocalLength35mm: Double?) -> Double {
        if let value = exifFocalLength35mm, value.isFinite, value > 0 {
            return value
        }
        return defaultEquivalentFocalLengthMM
    }

    /// Pixel focal length for a map of `widthPx` spanning the 36mm full-frame width.
    static func pixelFocalLength(equivalentFocalMM: Double, widthPx: Int) -> Double {
        max((equivalentFocalMM / 36.0) * Double(max(widthPx, 1)), 1.0)
    }
}
