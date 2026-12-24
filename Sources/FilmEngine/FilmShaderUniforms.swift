import Foundation

// Swift mirrors of the shared Metal uniform structs in
// Sources/FilmEngine/Shaders/FilmCommon.h.
//
// Every field is a 16-byte SIMD4 (float4 / uint4) in the exact same order as
// the MSL declaration, so `MemoryLayout<T>.size` and `.stride` match the Metal
// ABI byte-for-byte (verified in FilmV2ColorMathTests). No Objective-C bridging
// header is required.

/// Mirrors `struct FilmUniforms` (64 bytes).
struct FilmUniforms: Sendable, Equatable {
    /// x=width, y=height, z=reserved, w=reserved
    var dimensions: SIMD4<UInt32>
    /// x=clipLevel, y=neutralizeStrength, z=clipExtensionHeadroom, w=deltaEV
    var sensor: SIMD4<Float>
    /// x=grainEnabled, y=negativeFadeEnabled, z=printFadeEnabled, w=reserved
    var flags: SIMD4<UInt32>
    /// x=width(float), y=height(float), z=reserved, w=reserved
    var frame: SIMD4<Float>
}

/// Mirrors `struct CAT16Params` (64 bytes).
struct CAT16Params: Sendable, Equatable {
    var row0: SIMD4<Float>
    var row1: SIMD4<Float>
    var row2: SIMD4<Float>
    /// x=sceneX, y=sceneY, z=balanceKelvin, w=degreeD
    var params: SIMD4<Float>
}

/// Mirrors `struct HalationParams` (32 bytes).
struct HalationParams: Sendable, Equatable {
    /// x=threshold, y=strength, z=radiusFraction, w=reserved
    var config: SIMD4<Float>
    /// xyz=tintRGB, w=reserved
    var tint: SIMD4<Float>
}

/// Mirrors `struct GaussianBlurParams` (16 bytes).
struct GaussianBlurParams: Sendable, Equatable {
    /// x=width, y=height, z=radius, w=mode (0=nearest, 1=reflect)
    var geometry: SIMD4<UInt32>
}

/// Mirrors `struct NegativeCurveParams` (64 bytes).
struct NegativeCurveParams: Sendable, Equatable {
    /// xyz=gammaRGB, w=reserved
    var gamma: SIMD4<Float>
    /// xyz=dMinRGB, w=reserved
    var dMin: SIMD4<Float>
    /// xyz=dMaxRGB, w=reserved
    var dMax: SIMD4<Float>
    /// xyz=log10(MID_GRAY) + layerSpeedLogE, w=reserved
    var logERef: SIMD4<Float>
}

/// Mirrors `struct DirCouplerParams` (64 bytes).
struct DirCouplerParams: Sendable, Equatable {
    var row0: SIMD4<Float>
    var row1: SIMD4<Float>
    var row2: SIMD4<Float>
    /// x=edgeStrength, y=densityModulation, z=meanDMin, w=meanDeltaD
    var options: SIMD4<Float>
}

/// Mirrors `struct GrainParams` (48 bytes).
struct GrainParams: Sendable, Equatable {
    /// xyz=sigmaRGB, w=dMin
    var sigma: SIMD4<Float>
    /// x=grainScale, y=clumpSigmaPx, z=clumpEnabled, w=reserved
    var options: SIMD4<Float>
    /// x=seed, y=width, z=height, w=reserved
    var source: SIMD4<UInt32>
}

/// Mirrors `struct GrainStatsPartial` (32 bytes).
struct GrainStatsPartial: Sendable, Equatable {
    var sum: SIMD4<Float>
    var sumSq: SIMD4<Float>
}

/// Mirrors `struct GrainStatsResult` (32 bytes).
struct GrainStatsResult: Sendable, Equatable {
    var mean: SIMD4<Float>
    var std: SIMD4<Float>
}

/// Mirrors `struct NegativeFadeParams` (32 bytes).
struct NegativeFadeParams: Sendable, Equatable {
    /// xyz=baseFogLiftRGB, w=reserved
    var fogLift: SIMD4<Float>
    /// x=shoulderSoften, y=shoulderKnee, z=enabledFlag, w=reserved
    var options: SIMD4<Float>
}

/// Mirrors `struct PrintCurveParams` (96 bytes).
struct PrintCurveParams: Sendable, Equatable {
    /// xyz=gammaRGB, w=reserved
    var gamma: SIMD4<Float>
    /// xyz=dMinRGB, w=reserved
    var dMin: SIMD4<Float>
    /// xyz=dMaxRGB, w=reserved
    var dMax: SIMD4<Float>
    /// xyz=midDensityRGB, w=reserved
    var midDensity: SIMD4<Float>
    /// x=printerLightStepLogE, y=contrast, z=reserved, w=reserved
    var options: SIMD4<Float>
    /// xyz=printer lights RGB (0..50), w=neutral (25)
    var lights: SIMD4<Float>
}

/// Mirrors `struct PrintFadeParams` (32 bytes).
struct PrintFadeParams: Sendable, Equatable {
    /// xyz=dyeAttenuationCMY, w=reserved
    var attenuation: SIMD4<Float>
    /// xyz=densityLiftRGB, w=enabledFlag
    var lift: SIMD4<Float>
}

/// Mirrors `struct ViewingParams` (16 bytes).
struct ViewingParams: Sendable, Equatable {
    /// x=surroundGamma, y=flareStrength, z=flareBlurFraction, w=blackTighten
    var config: SIMD4<Float>
}

/// Mirrors `struct PerceptualParams` (16 bytes).
struct PerceptualParams: Sendable, Equatable {
    /// x=huntDarkDesatStrength, y=huntLumaKnee, z=saturation, w=reserved
    var config: SIMD4<Float>
}

/// Mirrors `struct ExportParams` (64 bytes).
struct ExportParams: Sendable, Equatable {
    var row0: SIMD4<Float>
    var row1: SIMD4<Float>
    var row2: SIMD4<Float>
    /// x=highlightDesatStart, y=highlightDesatStrength, z=reserved, w=reserved
    var config: SIMD4<Float>
}

/// Mirrors `struct LightAnalysisAccum` (192 bytes).
struct LightAnalysisAccum: Sendable, Equatable {
    /// x=sumLuma, y=sumLogLuma, z=count, w=highKeyCount
    var basic: SIMD4<Float>
    /// x=specularCount, y=zone4, z=zone5, w=zone6
    var extra: SIMD4<Float>
    /// x=zone0, y=zone1, z=zone2, w=zone3
    var zonesA: SIMD4<Float>
    var ill0Count: SIMD4<Float>
    /// xyz=sum(rgb*w), w=weightSum
    var ill0Weighted: SIMD4<Float>
    /// xyz=sum(rgb), w=reserved
    var ill0Unweighted: SIMD4<Float>
    var ill1Count: SIMD4<Float>
    var ill1Weighted: SIMD4<Float>
    var ill1Unweighted: SIMD4<Float>
    var ill2Count: SIMD4<Float>
    var ill2Weighted: SIMD4<Float>
    var ill2Unweighted: SIMD4<Float>
}

/// Mirrors `struct LightAnalysisConfig` (96 bytes).
struct LightAnalysisConfig: Sendable, Equatable {
    var boundariesA: SIMD4<Float>
    var boundariesB: SIMD4<Float>
    var centersA: SIMD4<Float>
    var centersB: SIMD4<Float>
    /// x=MID_GRAY (0.18), y=LUMINANCE_SCALE_CD (100), z=1e-6, w=1e-4
    var scale: SIMD4<Float>
    /// x=medianLuma, y=count(float), z=reserved, w=reserved
    var medianAndCount: SIMD4<Float>
}

/// Mirrors the Metal `struct LightAnalysisResult` (128 bytes) for `setBytes` / readback.
struct LightAnalysisResultUniform: Sendable, Equatable {
    /// x=meanLuma, y=medianLuma, z=logAverageKey, w=keyStops
    var lumaStats: SIMD4<Float>
    /// x=adaptingLuminance, y=ev100, z=backlightFraction, w=highKeyFraction
    var luminance: SIMD4<Float>
    /// x=specularFraction, y=illuminantX, z=illuminantY, w=illuminantKelvin
    var fractions: SIMD4<Float>
    var zoneWeightsA: SIMD4<Float>
    var zoneWeightsB: SIMD4<Float>
    var zoneCentersA: SIMD4<Float>
    var zoneCentersB: SIMD4<Float>
    var illuminantRGB: SIMD4<Float>
}

/// Mirrors `struct RadixSelectParams` (32 bytes).
struct RadixSelectParams: Sendable, Equatable {
    /// x=prefixLo, y=prefixHi, z=shift, w=mask
    var state: SIMD4<UInt32>
    /// x=totalThreads, y=pixelCount, z=reserved, w=reserved
    var grid: SIMD4<UInt32>
}

/// Mirrors `struct MedianParams` (16 bytes).
struct MedianParams: Sendable, Equatable {
    /// x=medianLuma, y=reserved, z=reserved, w=reserved
    var median: SIMD4<Float>
}

/// Mirrors `struct ReductionParams` (16 bytes).
struct ReductionParams: Sendable, Equatable {
    /// x=threadCount, y=pixelCount, z=reserved, w=reserved
    var info: SIMD4<UInt32>
}

/// Mirrors `struct PrinterStatsPartial` (32 bytes).
struct PrinterStatsPartial: Sendable, Equatable {
    /// xyz=sum rgb (masked), w=count
    var maskedSum: SIMD4<Float>
    /// xyz=sum rgb (all), w=count
    var allSum: SIMD4<Float>
}

/// Mirrors `struct PrinterStatsResult` (32 bytes).
struct PrinterStatsResult: Sendable, Equatable {
    var maskedSum: SIMD4<Float>
    var allSum: SIMD4<Float>
}
