import Foundation

/// Optional manual Film Lab overrides for the Stage 4 V2 photochemical pipeline.
///
/// A default-initialized value reproduces the automatic engine:
/// * negative exposure offset derived from the 7-class light analysis key
/// * automatic R/G/B printer lights (`0...50` cinema scale, neutral `25/25/25`)
/// * print contrast and saturation from the stock's `timing` block
/// * grain enabled at the stock's sigma, halation at the stock's strength
/// * negative / print fade toggles from the stock profile
struct LabTimingOverrides: Sendable, Equatable, Codable {
    /// Manual negative exposure offset in stops (`-3.0 ... +3.0`). `nil` = automatic 7-class key.
    var negativeExposureEV: Float?
    /// Manual R/G/B printer lights on the `0...50` cinema scale (neutral `25/25/25`). `nil` = automatic trim.
    var printerLightsRGB: SIMD3<Float>?
    /// Manual print contrast around the print-stock midpoint. `nil` = profile `timing.printContrast`.
    var printContrast: Float?
    /// Manual chroma trim applied in Oklab during the Hunt effect. `nil` = profile `timing.printSaturation`.
    var saturation: Float?
    /// Multiplier on the stock's halation strength (`1.0` = stock profile).
    var halationScale: Float
    /// Multiplier on the stock's negative-space grain sigma (`1.0` = stock profile, `0` = bypass).
    var grainScale: Float
    /// Physical film grain toggle (bypasses Step 9 entirely when `false`).
    var grainEnabled: Bool
    /// Deterministic PRNG seed for grain.
    var grainSeed: UInt32
    /// Override for the stock's `negativeFade.enabled` flag. `nil` = profile value.
    var negativeFadeOverride: Bool?
    /// Override for the stock's `printFade.enabled` flag. `nil` = profile value.
    var printFadeOverride: Bool?
    /// Manual scene illuminant temperature in Kelvin (locked manual WB passed into CAT16).
    var sceneIlluminantKelvinOverride: Float?
    /// Advanced manual scene illuminant chromaticity `(x, y)` override (Stage 3 golden fixtures /
    /// future Darkroom white-point sampling). Takes precedence over the Kelvin override when set.
    var sceneIlluminantXYOverride: SIMD2<Float>?

    init(
        negativeExposureEV: Float? = nil,
        printerLightsRGB: SIMD3<Float>? = nil,
        printContrast: Float? = nil,
        saturation: Float? = nil,
        halationScale: Float = 1.0,
        grainScale: Float = 1.0,
        grainEnabled: Bool = true,
        grainSeed: UInt32 = 0,
        negativeFadeOverride: Bool? = nil,
        printFadeOverride: Bool? = nil,
        sceneIlluminantKelvinOverride: Float? = nil,
        sceneIlluminantXYOverride: SIMD2<Float>? = nil
    ) {
        self.negativeExposureEV = negativeExposureEV
        self.printerLightsRGB = printerLightsRGB
        self.printContrast = printContrast
        self.saturation = saturation
        self.halationScale = halationScale
        self.grainScale = grainScale
        self.grainEnabled = grainEnabled
        self.grainSeed = grainSeed
        self.negativeFadeOverride = negativeFadeOverride
        self.printFadeOverride = printFadeOverride
        self.sceneIlluminantKelvinOverride = sceneIlluminantKelvinOverride
        self.sceneIlluminantXYOverride = sceneIlluminantXYOverride
    }
}
