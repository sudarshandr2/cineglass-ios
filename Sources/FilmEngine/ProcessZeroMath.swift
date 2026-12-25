import Foundation

/// Swift mirror of `struct ProcessZeroParams` in `Shaders/ProcessZero.metal` (64 bytes,
/// four `float4`s, 16-byte aligned). Field order must stay identical to the Metal declaration.
struct ProcessZeroParams: Sendable, Equatable {
    /// xyz = linear white-balance gains, w = exposure gain (mid-gray normalization).
    var whiteBalanceGains: SIMD4<Float>
    /// x = toeStrength, y = toeKnee, z = shoulderStart, w = shoulderCeiling.
    var curve: SIMD4<Float>
    /// x = grainAmplitude, y = seedA, z = seedB, w = grainEnabled (0 / 1).
    var grain: SIMD4<Float>
    /// x = width, y = height, z = reserved, w = reserved.
    var geometry: SIMD4<Float>
}

/// Pure math for the Halide-style **Process Zero** RAW developer (Stage 9A).
///
/// Zero denoising, zero sharpening, zero Smart HDR local tone mapping: only optical-grade
/// linear white balance, scene-key exposure normalization to mid-gray `0.18`, a gentle
/// photographic toe / shoulder curve and the exact linear-to-sRGB OETF + honest grain.
/// The kernels in `ProcessZero.metal` mirror every function here 1:1.
enum ProcessZeroMath {
    static let midGray: Float = 0.18
    /// Deep-shadow toe strength (0 = off, 0.5 = maximum); slope at 0 is `1 - toeStrength`.
    static let toeStrength: Float = 0.25
    /// Shadow toe knee in linear light; values above it are untouched (mid-gray stays exact).
    static let toeKnee: Float = 0.035
    /// Highlight shoulder knee in linear light.
    static let shoulderStart: Float = 0.72
    /// Shoulder asymptote (display white).
    static let shoulderCeiling: Float = 1.0
    /// Honest organic grain amplitude in display-encoded sRGB (~3 / 255 at midtones).
    static let defaultGrainAmplitude: Float = 0.012
    /// Physical exposure-normalization bounds (±2 EV around mid-gray).
    static let maximumExposureGainEV: Float = 2.0
    static let minimumExposureGain: Float = 0.25
    static let maximumExposureGain: Float = 4.0
    /// Fraction of the gray-world white-balance correction applied (pure linear, no tint look).
    static let whiteBalanceStrength: Float = 0.5
    static let whiteBalanceGainRange: ClosedRange<Float> = 0.75...1.35
    /// Deterministic default grain seed for Process Zero.
    static let defaultGrainSeed: UInt32 = 0x0505_2A01

    /// `[toeStrength, toeKnee, shoulderStart, shoulderCeiling]`.
    static let defaultCurve = SIMD4<Float>(toeStrength, toeKnee, shoulderStart, shoulderCeiling)

    // MARK: - Analysis → develop parameters

    /// Mild gray-world linear white-balance gains derived from the scene illuminant estimate.
    ///
    /// `LightAnalyzer` returns the illuminant RGB normalized to green = 1, so the neutral
    /// correction is `(1/r, 1, 1/b)`; only `whiteBalanceStrength` of that correction is applied,
    /// clamped to `[0.75, 1.35]` so a strongly colored scene can never produce a wild tint.
    static func whiteBalanceGains(for analysis: LightAnalysisResult) -> SIMD3<Float> {
        let r = sanitizedPositive(analysis.illuminantRGB.x, fallback: 1.0)
        let b = sanitizedPositive(analysis.illuminantRGB.z, fallback: 1.0)
        let rawRed = 1.0 / r
        let rawBlue = 1.0 / b
        let red = 1.0 + (rawRed - 1.0) * whiteBalanceStrength
        let blue = 1.0 + (rawBlue - 1.0) * whiteBalanceStrength
        return SIMD3<Float>(
            clamp(red, whiteBalanceGainRange),
            1.0,
            clamp(blue, whiteBalanceGainRange)
        )
    }

    /// Scene-key exposure gain that maps the geometric-mean scene luminance to mid-gray `0.18`,
    /// bounded to `±2 EV` (`0.25× ... 4×`) so dark or bright scenes stay physically plausible.
    static func exposureGain(for analysis: LightAnalysisResult) -> Float {
        let key = analysis.logAverageKey
        guard key.isFinite, key > 0 else { return 1.0 }
        let gain = midGray / key
        guard gain.isFinite else { return 1.0 }
        return min(max(gain, minimumExposureGain), maximumExposureGain)
    }

    /// Exposure gain expressed in stops for telemetry.
    static func exposureGainEV(_ gain: Float) -> Float {
        guard gain.isFinite, gain > 0 else { return 0 }
        return log2(gain)
    }

    // MARK: - Pure CPU mirror of the develop / export kernels

    /// CPU mirror of `processZeroDevelopKernel`.
    static func develop(
        _ rgb: SIMD3<Float>,
        whiteBalanceGains: SIMD3<Float>,
        exposureGain: Float,
        curve: SIMD4<Float> = defaultCurve
    ) -> SIMD3<Float> {
        let gains = SIMD3<Float>(
            max(whiteBalanceGains.x, 0.05),
            max(whiteBalanceGains.y, 0.05),
            max(whiteBalanceGains.z, 0.05)
        )
        let gain = max(exposureGain, 0.01)
        var color = sanitize(rgb) * gains * gain
        color = sanitize(color)

        // Gentle toe.
        let toeKneeValue = max(curve.y, 1e-4)
        let toe = clamp(curve.x, 0.0, 0.5)
        let t = SIMD3<Float>(
            clamp(color.x / toeKneeValue, 0, 1),
            clamp(color.y / toeKneeValue, 0, 1),
            clamp(color.z / toeKneeValue, 0, 1)
        )
        let soft = t * t * (SIMD3<Float>(repeating: 3) - 2 * t)
        color *= SIMD3<Float>(repeating: 1) - toe * (SIMD3<Float>(repeating: 1) - soft)

        // Soft photographic shoulder.
        let start = clamp(curve.z, 0.1, 0.98)
        let ceiling = max(curve.w, start + 0.01)
        let span = ceiling - start
        let over = SIMD3<Float>(
            max(color.x - start, 0),
            max(color.y - start, 0),
            max(color.z - start, 0)
        )
        let shouldered = SIMD3<Float>(
            min(color.x, start) + span * (over.x / (over.x + span)),
            min(color.y, start) + span * (over.y / (over.y + span)),
            min(color.z, start) + span * (over.z / (over.z + span))
        )
        return sanitize(shouldered)
    }

    /// Exact sRGB OETF (linear `[0, 1]` → display-encoded `[0, 1]`).
    static func srgbOETF(_ value: Float) -> Float {
        guard value.isFinite else { return value > 0 ? 1 : 0 }
        let x = clamp(value, 0, 1)
        if x <= 0.0031308 {
            return 12.92 * x
        }
        return 1.055 * Float(pow(Double(x), 1.0 / 2.4)) - 0.055
    }

    /// Full CPU mirror of develop + OETF (without grain) for unit tests and parity checks.
    static func developDisplay(
        _ rgb: SIMD3<Float>,
        whiteBalanceGains: SIMD3<Float>,
        exposureGain: Float,
        curve: SIMD4<Float> = defaultCurve
    ) -> SIMD3<Float> {
        let linear = develop(
            rgb,
            whiteBalanceGains: whiteBalanceGains,
            exposureGain: exposureGain,
            curve: curve
        )
        return SIMD3<Float>(srgbOETF(linear.x), srgbOETF(linear.y), srgbOETF(linear.z))
    }

    /// Builds the 64-byte Metal uniform block for one render.
    static func makeParams(
        analysis: LightAnalysisResult,
        width: Int,
        height: Int,
        grainSeed: UInt32 = defaultGrainSeed,
        grainAmplitude: Float = defaultGrainAmplitude,
        grainEnabled: Bool = true
    ) -> ProcessZeroParams {
        let gains = whiteBalanceGains(for: analysis)
        let gain = exposureGain(for: analysis)
        let seedA = Float(grainSeed & 0x00FF_FFFF)
        let seedB = Float((grainSeed &+ 0x9E37_79B9) & 0x00FF_FFFF)
        return ProcessZeroParams(
            whiteBalanceGains: SIMD4<Float>(gains.x, gains.y, gains.z, gain),
            curve: defaultCurve,
            grain: SIMD4<Float>(max(grainAmplitude, 0), seedA, seedB, grainEnabled ? 1 : 0),
            geometry: SIMD4<Float>(Float(max(width, 0)), Float(max(height, 0)), 0, 0)
        )
    }

    // MARK: - Helpers

    private static func sanitizedPositive(_ value: Float, fallback: Float) -> Float {
        guard value.isFinite, value > 1e-3 else { return fallback }
        return value
    }

    private static func sanitize(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        guard rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite else { return SIMD3<Float>(repeating: 0) }
        return SIMD3<Float>(max(rgb.x, 0), max(rgb.y, 0), max(rgb.z, 0))
    }

    private static func clamp(_ value: Float, _ lower: Float, _ upper: Float) -> Float {
        min(max(value, lower), upper)
    }

    private static func clamp(_ value: Float, _ range: ClosedRange<Float>) -> Float {
        min(max(value, range.lowerBound), range.upperBound)
    }
}
