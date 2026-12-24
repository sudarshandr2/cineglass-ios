import Foundation

/// Swift representation of the GPU Light Analysis reduction (Step 2), mirroring
/// `ref_film_v2.analyze_light()` / `LightAnalysis` in `Tests/PythonReference/ref_film_v2.py`.
struct LightAnalysisResult: Sendable, Equatable {
    let ev100: Float
    let adaptingLuminance: Float
    /// Geometric-mean luminance (`exp(mean(log(max(luma, 1e-6))))`).
    let logAverageKey: Float
    /// `log2(max(logAverageKey, 1e-6) / 0.18)` in stops relative to mid-gray.
    let keyStops: Float
    let meanLuma: Float
    let medianLuma: Float
    let backlightFraction: Float
    let highKeyFraction: Float
    let specularFraction: Float
    /// 7-class luminance zone occupancy weights (sum to 1).
    let zoneWeights: [Float]
    let zoneCentersStops: [Float]
    /// Estimated scene illuminant chromaticity `(x_s, y_s)` (CIE xy, clipped 0.22–0.45 / 0.24–0.44).
    let illuminantXY: SIMD2<Float>
    /// Illuminant RGB normalized to green = 1.
    let illuminantRGB: SIMD3<Float>
    /// McCamy correlated color temperature of `illuminantXY` in Kelvin.
    let illuminantKelvin: Float

    /// Zone-weighted camera key in stops (used by Lab Timing auto exposure).
    var zoneKeyStops: Float {
        let count = min(zoneWeights.count, zoneCentersStops.count)
        guard count > 0 else { return 0 }
        var weightSum = 0.0
        var weighted = 0.0
        for index in 0..<count {
            let weight = Double(zoneWeights[index])
            weightSum += weight
            weighted += weight * Double(zoneCentersStops[index])
        }
        return Float(weighted / max(weightSum, 1e-9))
    }
}

/// Builders and median helpers for the Step 2 GPU light-analysis reduction.
enum LightAnalyzer {
    static let defaultZoneBoundaries: [Float] = [-4.0, -2.0, -0.7, 0.7, 2.2, 4.0]
    static let defaultZoneCenters: [Float] = [-5.0, -3.0, -1.35, 0.0, 1.45, 3.1, 5.0]

    /// Builds the GPU uniform config from the stock's timing block and the selected median luma.
    static func makeConfig(
        timing: FilmStockProfile.Timing,
        medianLuma: Float,
        pixelCount: Int
    ) -> LightAnalysisConfig {
        let boundaries = (0..<6).map { index -> Float in
            timing.zoneBoundariesStops.indices.contains(index)
                ? Float(timing.zoneBoundariesStops[index])
                : defaultZoneBoundaries[index]
        }
        let centers = (0..<7).map { index -> Float in
            timing.zoneCentersStops.indices.contains(index)
                ? Float(timing.zoneCentersStops[index])
                : defaultZoneCenters[index]
        }
        return LightAnalysisConfig(
            boundariesA: SIMD4<Float>(boundaries[0], boundaries[1], boundaries[2], boundaries[3]),
            boundariesB: SIMD4<Float>(boundaries[4], boundaries[5], 0, 0),
            centersA: SIMD4<Float>(centers[0], centers[1], centers[2], centers[3]),
            centersB: SIMD4<Float>(centers[4], centers[5], centers[6], 0),
            scale: SIMD4<Float>(
                Float(LabTimingEngine.midGray),
                Float(LabTimingEngine.luminanceScaleCD),
                1e-6,
                1e-4
            ),
            medianAndCount: SIMD4<Float>(medianLuma, Float(pixelCount), 0, 0)
        )
    }

    /// Converts the GPU `LightAnalysisResult` uniform into the Swift telemetry model.
    static func makeResult(from uniform: LightAnalysisResultUniform) -> LightAnalysisResult {
        LightAnalysisResult(
            ev100: uniform.luminance.y,
            adaptingLuminance: uniform.luminance.x,
            logAverageKey: uniform.lumaStats.z,
            keyStops: uniform.lumaStats.w,
            meanLuma: uniform.lumaStats.x,
            medianLuma: uniform.lumaStats.y,
            backlightFraction: uniform.luminance.z,
            highKeyFraction: uniform.luminance.w,
            specularFraction: uniform.fractions.x,
            zoneWeights: [
                uniform.zoneWeightsA.x,
                uniform.zoneWeightsA.y,
                uniform.zoneWeightsA.z,
                uniform.zoneWeightsA.w,
                uniform.zoneWeightsB.x,
                uniform.zoneWeightsB.y,
                uniform.zoneWeightsB.z
            ],
            zoneCentersStops: [
                uniform.zoneCentersA.x,
                uniform.zoneCentersA.y,
                uniform.zoneCentersA.z,
                uniform.zoneCentersA.w,
                uniform.zoneCentersB.x,
                uniform.zoneCentersB.y,
                uniform.zoneCentersB.z
            ],
            illuminantXY: SIMD2<Float>(uniform.fractions.y, uniform.fractions.z),
            illuminantRGB: SIMD3<Float>(
                uniform.illuminantRGB.x,
                uniform.illuminantRGB.y,
                uniform.illuminantRGB.z
            ),
            illuminantKelvin: uniform.fractions.w
        )
    }

    /// np.median-compatible median from the two selected order-statistic bit patterns.
    static func medianFromKeys(lower: UInt32, upper: UInt32) -> Float {
        let low = Double(Float(bitPattern: lower))
        let high = Double(Float(bitPattern: upper))
        return Float((low + high) * 0.5)
    }
}
