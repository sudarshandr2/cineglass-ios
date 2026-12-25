import Foundation

/// Pure metric depth sampling at a normalized tap-to-focus coordinate for the Darkroom reticle
/// readout. Bilinear in inverse depth, then inverted (harmonic interpolation of depth), matching
/// `OpticalPipeline.depthMeters(from:width:height:)`.
enum FocusDepthSampler {
    static let minimumDepthMeters = 0.05
    static let maximumDepthMeters = 10_000.0

    /// Metric depth in meters at `(normalizedX, normalizedY)` in `[0, 1]`, or `nil` when the map
    /// has no valid sample there.
    static func depthMeters(
        in map: MetricDepthMap,
        normalizedX: Double,
        normalizedY: Double
    ) -> Double? {
        let width = map.width
        let height = map.height
        guard width > 0, height > 0, map.inverseDepth.count >= width * height else { return nil }
        let px = min(max(normalizedX.isFinite ? normalizedX : 0.5, 0), 1) * Double(width - 1)
        let py = min(max(normalizedY.isFinite ? normalizedY : 0.5, 0), 1) * Double(height - 1)
        let x0 = Int(floor(px))
        let y0 = Int(floor(py))
        let x1 = min(x0 + 1, width - 1)
        let y1 = min(y0 + 1, height - 1)
        let fx = px - Double(x0)
        let fy = py - Double(y0)
        let v00 = Double(map.inverseDepth[y0 * width + x0])
        let v10 = Double(map.inverseDepth[y0 * width + x1])
        let v01 = Double(map.inverseDepth[y1 * width + x0])
        let v11 = Double(map.inverseDepth[y1 * width + x1])
        let top = v00 * (1 - fx) + v10 * fx
        let bottom = v01 * (1 - fx) + v11 * fx
        let sampledInverse = top * (1 - fy) + bottom * fy
        guard sampledInverse.isFinite, sampledInverse > 1e-6 else { return nil }
        return min(max(1.0 / sampledInverse, minimumDepthMeters), maximumDepthMeters)
    }
}
