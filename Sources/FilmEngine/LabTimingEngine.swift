import Foundation

/// Result of a CAT16 chromatic adaptation matrix build (fp64 math, fp32 rows for Metal).
struct CAT16MatrixResult: Sendable, Equatable {
    let degree: Float
    let row0: SIMD4<Float>
    let row1: SIMD4<Float>
    let row2: SIMD4<Float>
}

/// Film V2 timing telemetry surfaced in `FilmRenderOutput`, the Capture Inspector, and tests.
struct FilmTimingTelemetry: Sendable, Equatable {
    let autoNegativeExposureEV: Float
    let negativeExposureEV: Float
    let printerLightsRGB: SIMD3<Float>
    let printContrast: Float
    let printSaturation: Float
    let printStockFamily: String
    let printStockName: String
    let halationScale: Float
    let grainScale: Float
    let grainEnabled: Bool
    let grainSeed: UInt32
    let sceneIlluminantXY: SIMD2<Float>
    let negativeFadeEnabled: Bool
    let printFadeEnabled: Bool
    let analysisMilliseconds: Double
    let colorMathMilliseconds: Double
    let encodeMilliseconds: Double
    let totalMilliseconds: Double

    /// Convenience label used by the Capture Inspector (`2383` / `3513`).
    var printCurveLabel: String {
        switch printStockFamily.lowercased() {
        case "kodak2383": "2383"
        case "fuji3513": "3513"
        default: printStockFamily
        }
    }
}

/// Pure Swift Film V2 lab timing, chromatic adaptation math, and profile → Metal uniform builders.
///
/// Mirrors `ref_film_v2.py` constants exactly (MID_GRAY 0.18, LUMINANCE_SCALE_CD 100,
/// printer-light neutral 25 on the 0–50 scale, Planckian locus approximation by Kang et al.,
/// CAT16 matrix & inverse, sRGB↔XYZ D65 matrices) so Windows Swift logic checks and the
/// macOS CI suite can validate parity before touching the GPU.
enum LabTimingEngine {
    // MARK: Constants (mirror ref_film_v2.py)

    static let midGray = 0.18
    static let luminanceScaleCD = 100.0
    static let printerLightMin: Float = 0
    static let printerLightMax: Float = 50
    static let printerLightNeutral: Float = 25
    /// Stage 9A physical safety bound for the negative exposure shift (`-2.5 ... +2.5 EV`).
    /// Auto timing and manual Film Lab overrides are both clamped to this range so dark or bright
    /// scenes (or stale persisted overrides) can never push the negative six stops into pure white.
    static let negativeExposureEVRange: ClosedRange<Float> = -2.5...2.5

    // MARK: Resolved timing

    /// Fully resolved per-render lab timing values before automatic printer lights are derived.
    struct Resolved: Sendable, Equatable {
        let autoNegativeExposureEV: Float
        let negativeExposureEV: Float
        let printerLightsOverride: SIMD3<Float>?
        let printContrast: Float
        let printSaturation: Float
        let halationScale: Float
        let grainScale: Float
        let grainEnabled: Bool
        let grainSeed: UInt32
        let sceneIlluminantXY: SIMD2<Float>
        let negativeFadeEnabled: Bool
        let printFadeEnabled: Bool
        let printStockFamily: String
        let printStockName: String
    }

    // MARK: Step 3 — Lab timing

    /// Zone-weighted automatic negative exposure offset in stops (mirrors `compute_auto_exposure_offset`).
    static func computeAutoExposureOffset(
        analysis: LightAnalysisResult,
        timing: FilmStockProfile.Timing
    ) -> Float {
        let weights = analysis.zoneWeights
        let centers = timing.zoneCentersStops
        let count = min(weights.count, centers.count)
        var weightSum = 0.0
        var zoneKey = 0.0
        if count > 0 {
            for index in 0..<count {
                let weight = Double(weights[index])
                weightSum += weight
                zoneKey += weight * centers[index]
            }
        }
        zoneKey /= max(weightSum, 1e-9)

        let key = 0.65 * clampDouble(Double(analysis.keyStops), -3.5, 3.5)
            + 0.35 * clampDouble(zoneKey, -3.5, 3.5)
        let lift = timing.specularBoostStops
            * min(1.0, 4.0 * Double(analysis.specularFraction) + 2.0 * Double(analysis.backlightFraction))
        let pull = timing.highKeyPullStops * min(1.0, 2.0 * Double(analysis.highKeyFraction))
        let raw = -timing.keyWeight * key + lift - pull
        return clampNegativeExposureEV(Float(raw))
    }

    /// Clamps any requested negative exposure shift to the realistic physical bounds.
    static func clampNegativeExposureEV(_ value: Float) -> Float {
        guard value.isFinite else { return 0 }
        return clampFloat(value, negativeExposureEVRange.lowerBound, negativeExposureEVRange.upperBound)
    }

    /// Resolves manual overrides against the automatic timing derived from Light Analysis.
    static func resolveTiming(
        stock: FilmStockProfile,
        analysis: LightAnalysisResult,
        overrides: LabTimingOverrides
    ) -> Resolved {
        let autoEV = computeAutoExposureOffset(analysis: analysis, timing: stock.timing)
        let negativeEV = clampNegativeExposureEV(overrides.negativeExposureEV ?? autoEV)
        let contrast = overrides.printContrast ?? Float(stock.timing.printContrast)
        // Stage 10E P0 fix: every monochrome (B&W silver) stock must render strictly achromatic in
        // Film V2 preview/export too. The B&W JSONs carry timing.printSaturation = 1.0, so force
        // Hunt saturation to 0 for monochrome stocks (Live Film LUT already did this); color stocks
        // keep their exact V2 saturation path untouched.
        let saturation: Float = stock.isMonochrome
            ? 0
            : (overrides.saturation ?? Float(stock.timing.printSaturation))
        let sceneXY = resolveIlluminantXY(overrides: overrides, analysis: analysis)
        let negFade = overrides.negativeFadeOverride ?? stock.negativeFade.enabled
        let printFade = overrides.printFadeOverride ?? stock.printFade.enabled
        let printerOverride = overrides.printerLightsRGB.map { light in
            SIMD3<Float>(
                clampFloat(light.x, printerLightMin, printerLightMax),
                clampFloat(light.y, printerLightMin, printerLightMax),
                clampFloat(light.z, printerLightMin, printerLightMax)
            )
        }
        let scale = max(overrides.grainScale, 0)
        let grainActive = overrides.grainEnabled && scale > 0
        return Resolved(
            autoNegativeExposureEV: autoEV,
            negativeExposureEV: negativeEV,
            printerLightsOverride: printerOverride,
            printContrast: contrast,
            printSaturation: saturation,
            halationScale: overrides.halationScale,
            grainScale: grainActive ? scale : 0,
            grainEnabled: grainActive,
            grainSeed: overrides.grainSeed,
            sceneIlluminantXY: sceneXY,
            negativeFadeEnabled: negFade,
            printFadeEnabled: printFade,
            printStockFamily: stock.printStock.family,
            printStockName: stock.printStock.name
        )
    }

    /// Manual scene chromaticity override → manual Kelvin override → analyzed illuminant.
    static func resolveIlluminantXY(
        overrides: LabTimingOverrides,
        analysis: LightAnalysisResult
    ) -> SIMD2<Float> {
        if let xy = overrides.sceneIlluminantXYOverride {
            return xy
        }
        if let kelvin = overrides.sceneIlluminantKelvinOverride {
            let xy = cctToXY(Double(kelvin))
            return SIMD2<Float>(Float(xy.x), Float(xy.y))
        }
        return analysis.illuminantXY
    }

    /// Automatic R/G/B printer lights (0–50) from negative-density means (mirrors `compute_auto_printer_lights`).
    ///
    /// The channel with higher negative density prints brighter, so its light is raised to darken it.
    /// Uses banker's rounding (`np.rint`) and clips the trim to ±6 lights before clamping to 0–50.
    static func computeAutoPrinterLights(meansRGB: SIMD3<Float>, trimGain: Float) -> SIMD3<Float> {
        let base = meansRGB.y
        let trims = SIMD3<Float>(
            Float(clampDouble(Double(trimGain * (meansRGB.x - base)), -6.0, 6.0)),
            Float(clampDouble(Double(trimGain * (meansRGB.y - base)), -6.0, 6.0)),
            Float(clampDouble(Double(trimGain * (meansRGB.z - base)), -6.0, 6.0))
        )
        let rounded = SIMD3<Float>(
            trims.x.rounded(.toNearestOrEven),
            trims.y.rounded(.toNearestOrEven),
            trims.z.rounded(.toNearestOrEven)
        )
        let lights = rounded + SIMD3<Float>(repeating: printerLightNeutral)
        return SIMD3<Float>(
            clampFloat(lights.x, printerLightMin, printerLightMax),
            clampFloat(lights.y, printerLightMin, printerLightMax),
            clampFloat(lights.z, printerLightMin, printerLightMax)
        )
    }

    /// Converts the GPU printer-light reduction into automatic R/G/B printer lights.
    static func resolveAutoPrinterLights(
        stats: PrinterStatsResult,
        timing: FilmStockProfile.Timing
    ) -> SIMD3<Float> {
        let maskedCount = stats.maskedSum.w
        let means: SIMD3<Float>
        if maskedCount >= 16 {
            let denom = max(maskedCount, 1e-9)
            means = SIMD3<Float>(stats.maskedSum.x / denom, stats.maskedSum.y / denom, stats.maskedSum.z / denom)
        } else {
            let denom = max(stats.allSum.w, 1e-9)
            means = SIMD3<Float>(stats.allSum.x / denom, stats.allSum.y / denom, stats.allSum.z / denom)
        }
        return computeAutoPrinterLights(meansRGB: means, trimGain: Float(timing.printerLightTrimGain))
    }

    // MARK: CCT & CAT16 chromatic adaptation (fp64 mirror of ref_film_v2)

    /// Approximate Planckian locus chromaticity (Kang et al. 2002, 1667 K … 25000 K).
    static func cctToXY(_ kelvin: Double) -> SIMD2<Double> {
        let t = clampDouble(kelvin, 1667.0, 25000.0)
        let x: Double
        if t <= 4000.0 {
            x = -0.2661239e9 / (t * t * t)
                - 0.2343589e6 / (t * t)
                + 0.8776956e3 / t
                + 0.179910
        } else {
            x = -3.0258469e9 / (t * t * t)
                + 2.1070379e6 / (t * t)
                + 0.2226347e3 / t
                + 0.240390
        }
        let y: Double
        if t <= 2222.0 {
            y = -1.1063814 * x * x * x - 1.34811020 * x * x + 2.18555832 * x - 0.20219683
        } else if t <= 4000.0 {
            y = -0.9549476 * x * x * x - 1.37418593 * x * x + 2.09137015 * x - 0.16748867
        } else {
            y = 3.0817580 * x * x * x - 5.87338670 * x * x + 3.75112997 * x - 0.37001483
        }
        return SIMD2<Double>(x, y)
    }

    static func xyToXYZ(_ xy: SIMD2<Double>, luminance: Double = 1.0) -> SIMD3<Double> {
        let y = max(xy.y, 1e-6)
        return SIMD3<Double>(xy.x / y, 1.0, (1.0 - xy.x - xy.y) / y) * luminance
    }

    /// CIE 2004 incomplete adaptation degree `D` scaled by the stock's `cat16DegreeFactor`.
    static func adaptationDegree(degreeFactor: Double, adaptingLuminance: Double) -> Double {
        let la = max(adaptingLuminance, 0.0)
        let degreeCIE = 1.0 - exp(-(la + 42.0) / 92.0) / 3.6
        return clampDouble(degreeFactor * degreeCIE, 0.0, 1.0)
    }

    /// Builds the linear-sRGB CAT16 adaptation matrix (scene xy → stock balance Kelvin).
    ///
    /// Mirrors `cat16_matrix(scene_xy, balance_kelvin, degree_factor, adapting_luminance)` in
    /// double precision and returns fp32 row-major rows ready for `CAT16AndExposure.metal`.
    static func cat16Matrix(
        sceneXY: SIMD2<Float>,
        balanceKelvin: Float,
        degreeFactor: Float,
        adaptingLuminance: Float
    ) -> CAT16MatrixResult {
        let degree = adaptationDegree(
            degreeFactor: Double(degreeFactor),
            adaptingLuminance: Double(adaptingLuminance)
        )
        let srcXYZ = xyToXYZ(SIMD2<Double>(Double(sceneXY.x), Double(sceneXY.y)), luminance: 1.0)
        let dstXY = cctToXY(Double(balanceKelvin))
        let dstXYZ = xyToXYZ(dstXY, luminance: 1.0)

        let srcCone = mulVec(cat16, srcXYZ)
        let dstCone = mulVec(cat16, dstXYZ)
        let gains = SIMD3<Double>(
            degree * (dstCone.x / max(srcCone.x, 1e-9)) + (1.0 - degree),
            degree * (dstCone.y / max(srcCone.y, 1e-9)) + (1.0 - degree),
            degree * (dstCone.z / max(srcCone.z, 1e-9)) + (1.0 - degree)
        )
        let scaledCone = Mat3(r0: cat16.r0 * gains.x, r1: cat16.r1 * gains.y, r2: cat16.r2 * gains.z)
        let mXYZ = mulMat(cat16Inverse, scaledCone)
        let mRGB = mulMat(mulMat(xyzToSRGB, mXYZ), srgbToXYZ)

        return CAT16MatrixResult(
            degree: Float(degree),
            row0: SIMD4<Float>(Float(mRGB.r0.x), Float(mRGB.r0.y), Float(mRGB.r0.z), 0),
            row1: SIMD4<Float>(Float(mRGB.r1.x), Float(mRGB.r1.y), Float(mRGB.r1.z), 0),
            row2: SIMD4<Float>(Float(mRGB.r2.x), Float(mRGB.r2.y), Float(mRGB.r2.z), 0)
        )
    }

    static func cat16Params(
        sceneXY: SIMD2<Float>,
        balanceKelvin: Float,
        degreeFactor: Float,
        adaptingLuminance: Float
    ) -> CAT16Params {
        let matrix = cat16Matrix(
            sceneXY: sceneXY,
            balanceKelvin: balanceKelvin,
            degreeFactor: degreeFactor,
            adaptingLuminance: adaptingLuminance
        )
        return CAT16Params(
            row0: matrix.row0,
            row1: matrix.row1,
            row2: matrix.row2,
            params: SIMD4<Float>(sceneXY.x, sceneXY.y, balanceKelvin, matrix.degree)
        )
    }

    // MARK: Profile → Metal uniform builders

    static func negativeCurveParams(from curve: FilmStockProfile.NegativeCurve) -> NegativeCurveParams {
        let logMid = log10(midGray)
        let speeds = curve.layerSpeedLogE
        return NegativeCurveParams(
            gamma: vec4(curve.gammaRGB),
            dMin: vec4(curve.dMinRGB),
            dMax: vec4(curve.dMaxRGB),
            logERef: SIMD4<Float>(
                Float(logMid + value(speeds, 0)),
                Float(logMid + value(speeds, 1)),
                Float(logMid + value(speeds, 2)),
                0
            )
        )
    }

    static func halationParams(from halation: FilmStockProfile.Halation, scale: Float) -> HalationParams {
        HalationParams(
            config: SIMD4<Float>(
                Float(halation.threshold),
                Float(halation.strength) * scale,
                Float(halation.radiusFraction),
                0
            ),
            tint: vec4(halation.tintRGB)
        )
    }

    static func dirCouplerParams(
        from dir: FilmStockProfile.DirCoupler,
        negative: FilmStockProfile.NegativeCurve
    ) -> DirCouplerParams {
        let rows = dir.interlayerMatrix3x3
        let row0 = matrixRow(rows, index: 0)
        let row1 = matrixRow(rows, index: 1)
        let row2 = matrixRow(rows, index: 2)
        let dMin = negative.dMinRGB
        let dMax = negative.dMaxRGB
        let count = min(dMin.count, dMax.count)
        var dMinSum = 0.0
        var deltaSum = 0.0
        var span = 0
        if count > 0 {
            for index in 0..<count {
                dMinSum += dMin[index]
                deltaSum += dMax[index] - dMin[index]
                span += 1
            }
        }
        let meanDMin = span > 0 ? dMinSum / Double(span) : 0.0
        let meanDeltaD = span > 0 ? max(deltaSum / Double(span), 1e-9) : 1e-9
        return DirCouplerParams(
            row0: row0,
            row1: row1,
            row2: row2,
            options: SIMD4<Float>(
                Float(dir.edgeStrength),
                Float(dir.densityModulation),
                Float(meanDMin),
                Float(meanDeltaD)
            )
        )
    }

    static func grainParams(
        from grain: FilmStockProfile.Grain,
        seed: UInt32,
        grainScale: Float,
        width: Int,
        height: Int
    ) -> GrainParams {
        let clumpSigma = max(Float(grain.clumpSigmaPx), 1e-3)
        return GrainParams(
            sigma: SIMD4<Float>(
                Float(value(grain.sigmaRGB, 0)),
                Float(value(grain.sigmaRGB, 1)),
                Float(value(grain.sigmaRGB, 2)),
                Float(grain.dMin)
            ),
            options: SIMD4<Float>(
                grainScale,
                Float(grain.clumpSigmaPx),
                clumpSigma > 0.05 ? 1 : 0,
                0
            ),
            source: SIMD4<UInt32>(seed, UInt32(max(width, 0)), UInt32(max(height, 0)), 0)
        )
    }

    static func negativeFadeParams(
        from fade: FilmStockProfile.NegativeFade,
        enabled: Bool
    ) -> NegativeFadeParams {
        NegativeFadeParams(
            fogLift: vec4(fade.baseFogLiftRGB),
            options: SIMD4<Float>(
                Float(fade.shoulderSoften),
                Float(fade.shoulderKnee),
                enabled ? 1 : 0,
                0
            )
        )
    }

    static func printCurveParams(
        from printStock: FilmStockProfile.PrintStock,
        printerLights: SIMD3<Float>,
        contrast: Float
    ) -> PrintCurveParams {
        PrintCurveParams(
            gamma: vec4(printStock.gammaRGB),
            dMin: vec4(printStock.dMinRGB),
            dMax: vec4(printStock.dMaxRGB),
            midDensity: vec4(printStock.midDensityRGB),
            options: SIMD4<Float>(Float(printStock.printerLightStepLogE), contrast, 0, 0),
            lights: SIMD4<Float>(printerLights.x, printerLights.y, printerLights.z, printerLightNeutral)
        )
    }

    static func printFadeParams(
        from fade: FilmStockProfile.PrintFade,
        enabled: Bool
    ) -> PrintFadeParams {
        PrintFadeParams(
            attenuation: vec4(fade.dyeAttenuationCMY),
            lift: SIMD4<Float>(
                Float(value(fade.densityLiftRGB, 0)),
                Float(value(fade.densityLiftRGB, 1)),
                Float(value(fade.densityLiftRGB, 2)),
                enabled ? 1 : 0
            )
        )
    }

    static func viewingParams(from viewing: FilmStockProfile.Viewing) -> ViewingParams {
        ViewingParams(
            config: SIMD4<Float>(
                Float(viewing.surroundGamma),
                Float(viewing.flareStrength),
                Float(viewing.flareBlurFraction),
                Float(viewing.blackTighten)
            )
        )
    }

    static func perceptualParams(
        from perceptual: FilmStockProfile.Perceptual,
        saturation: Float
    ) -> PerceptualParams {
        PerceptualParams(
            config: SIMD4<Float>(
                Float(perceptual.huntDarkDesatStrength),
                Float(perceptual.huntLumaKnee),
                saturation,
                0
            )
        )
    }

    static func exportParams(from export: FilmStockProfile.Export) -> ExportParams {
        let rows = export.dyeMatrix3x3
        return ExportParams(
            row0: matrixRow(rows, index: 0),
            row1: matrixRow(rows, index: 1),
            row2: matrixRow(rows, index: 2),
            config: SIMD4<Float>(
                Float(export.highlightDesatStart),
                Float(export.highlightDesatStrength),
                0,
                0
            )
        )
    }

    // MARK: Small helpers

    private static let srgbToXYZ = Mat3(
        r0: SIMD3<Double>(0.4124564, 0.3575761, 0.1804375),
        r1: SIMD3<Double>(0.2126729, 0.7151522, 0.0721750),
        r2: SIMD3<Double>(0.0193339, 0.1191920, 0.9503041)
    )
    private static let xyzToSRGB = Mat3(
        r0: SIMD3<Double>(3.2404542, -1.5371385, -0.4985314),
        r1: SIMD3<Double>(-0.9692660, 1.8760108, 0.0415560),
        r2: SIMD3<Double>(0.0556434, -0.2040259, 1.0572252)
    )
    private static let cat16 = Mat3(
        r0: SIMD3<Double>(0.401288, 0.650173, -0.051461),
        r1: SIMD3<Double>(-0.250268, 1.204414, 0.045854),
        r2: SIMD3<Double>(-0.002079, 0.048952, 0.953127)
    )
    private static let cat16Inverse = Mat3(
        r0: SIMD3<Double>(1.86206786, -1.01125463, 0.14918677),
        r1: SIMD3<Double>(0.38752654, 0.62144744, -0.00897398),
        r2: SIMD3<Double>(-0.01584150, -0.03412294, 1.04996444)
    )

    private struct Mat3: Sendable {
        var r0: SIMD3<Double>
        var r1: SIMD3<Double>
        var r2: SIMD3<Double>
    }

    private static func dot3(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        a.x * b.x + a.y * b.y + a.z * b.z
    }

    private static func mulVec(_ m: Mat3, _ v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3<Double>(dot3(m.r0, v), dot3(m.r1, v), dot3(m.r2, v))
    }

    private static func mulMat(_ a: Mat3, _ b: Mat3) -> Mat3 {
        let col0 = SIMD3<Double>(b.r0.x, b.r1.x, b.r2.x)
        let col1 = SIMD3<Double>(b.r0.y, b.r1.y, b.r2.y)
        let col2 = SIMD3<Double>(b.r0.z, b.r1.z, b.r2.z)
        return Mat3(
            r0: SIMD3<Double>(dot3(a.r0, col0), dot3(a.r0, col1), dot3(a.r0, col2)),
            r1: SIMD3<Double>(dot3(a.r1, col0), dot3(a.r1, col1), dot3(a.r1, col2)),
            r2: SIMD3<Double>(dot3(a.r2, col0), dot3(a.r2, col1), dot3(a.r2, col2))
        )
    }

    private static func clampDouble(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(max(value, lower), upper)
    }

    private static func clampFloat(_ value: Float, _ lower: Float, _ upper: Float) -> Float {
        min(max(value, lower), upper)
    }

    private static func value(_ values: [Double], _ index: Int) -> Double {
        values.indices.contains(index) ? values[index] : 0.0
    }

    private static func vec4(_ values: [Double]) -> SIMD4<Float> {
        SIMD4<Float>(
            Float(value(values, 0)),
            Float(value(values, 1)),
            Float(value(values, 2)),
            Float(value(values, 3))
        )
    }

    private static func matrixRow(_ rows: [[Double]], index: Int) -> SIMD4<Float> {
        guard rows.indices.contains(index) else {
            return SIMD4<Float>(repeating: 0)
        }
        let row = rows[index]
        return SIMD4<Float>(
            Float(value(row, 0)),
            Float(value(row, 1)),
            Float(value(row, 2)),
            Float(value(row, 3))
        )
    }
}
