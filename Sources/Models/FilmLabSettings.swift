import Foundation

/// UI-friendly mirror of `LabTimingOverrides` used by the Stage 7 Darkroom Film Lab panel,
/// `CineGlassRecipe`, and `DarkroomSessionRecord` persistence.
///
/// Optional fields keep the Film V2 engine's automatic modes intact:
/// * `negativeExposureEV == nil` → automatic 7-class key exposure analysis
/// * `printerLights == nil` → automatic R/G/B printer-light trim
/// * `printContrast == nil` → the stock profile's `timing.printContrast`
/// * `negativeFade == nil` / `printFade == nil` → the stock profile's fade toggles
struct FilmLabSettings: Sendable, Equatable, Codable {
    /// Manual negative exposure offset in stops (`-3.0 ... +3.0`); `nil` = automatic.
    var negativeExposureEV: Double?
    /// Manual R/G/B printer lights on the `0...50` cinema scale (neutral `25/25/25`); `nil` = automatic.
    var printerLights: SIMD3<Double>?
    /// Manual print contrast multiplier around the print midpoint; `nil` = stock profile default.
    var printContrast: Double?
    /// Halation multiplier on the stock's strength (`0...2`, `1.0` = stock profile).
    var halationScale: Double = 1.0
    /// Negative-space grain sigma multiplier (`0...2`, `1.0` = stock profile, `0` = bypass).
    var grainScale: Double = 1.0
    /// Physical film grain toggle (bypasses Step 9 when `false`).
    var grainEnabled: Bool = true
    /// Override for the stock's negative fade; `nil` = stock profile value.
    var negativeFade: Bool?
    /// Override for the stock's print dye fade; `nil` = stock profile value.
    var printFade: Bool?
    /// Locked scene illuminant Kelvin passed into CAT16 (preserved from capture overrides).
    var sceneIlluminantKelvinOverride: Double?

    static let neutralPrinterLights = SIMD3<Double>(25, 25, 25)
    static let minimumNegativeEV = -3.0
    static let maximumNegativeEV = 3.0
    static let printerLightRange = 0.0...50.0
    static let printContrastRange = 0.5...1.5
    static let effectScaleRange = 0.0...2.0

    init() {}

    init(_ overrides: LabTimingOverrides) {
        negativeExposureEV = overrides.negativeExposureEV.map(Double.init)
        printerLights = overrides.printerLightsRGB.map {
            SIMD3<Double>(Double($0.x), Double($0.y), Double($0.z))
        }
        printContrast = overrides.printContrast.map(Double.init)
        halationScale = Double(overrides.halationScale)
        grainScale = Double(overrides.grainScale)
        grainEnabled = overrides.grainEnabled
        negativeFade = overrides.negativeFadeOverride
        printFade = overrides.printFadeOverride
        sceneIlluminantKelvinOverride = overrides.sceneIlluminantKelvinOverride.map(Double.init)
    }

    /// Clamped `LabTimingOverrides` for the Film V2 engine (`MasterRenderCoordinator`).
    func toOverrides() -> LabTimingOverrides {
        var overrides = LabTimingOverrides()
        overrides.negativeExposureEV = negativeExposureEV.map {
            let clamped = min(max($0, Self.minimumNegativeEV), Self.maximumNegativeEV)
            return Float(clamped.isFinite ? clamped : 0)
        }
        if let lights = printerLights {
            let range = Self.printerLightRange
            let r = min(max(lights.x.isFinite ? lights.x : 25, range.lowerBound), range.upperBound)
            let g = min(max(lights.y.isFinite ? lights.y : 25, range.lowerBound), range.upperBound)
            let b = min(max(lights.z.isFinite ? lights.z : 25, range.lowerBound), range.upperBound)
            overrides.printerLightsRGB = SIMD3<Float>(Float(r), Float(g), Float(b))
        }
        if let contrast = printContrast {
            let range = Self.printContrastRange
            let clamped = min(max(contrast.isFinite ? contrast : 1.0, range.lowerBound), range.upperBound)
            overrides.printContrast = Float(clamped)
        }
        let scaleRange = Self.effectScaleRange
        let halation = min(max(halationScale.isFinite ? halationScale : 1.0, scaleRange.lowerBound), scaleRange.upperBound)
        let grain = min(max(grainScale.isFinite ? grainScale : 1.0, scaleRange.lowerBound), scaleRange.upperBound)
        overrides.halationScale = Float(halation)
        overrides.grainScale = Float(grain)
        overrides.grainEnabled = grainEnabled
        overrides.negativeFadeOverride = negativeFade
        overrides.printFadeOverride = printFade
        overrides.sceneIlluminantKelvinOverride = sceneIlluminantKelvinOverride.map { Float($0) }
        return overrides
    }

    /// `true` when any Film Lab control differs from the stock profile's automatic timing.
    var isCustomized: Bool {
        negativeExposureEV != nil
            || printerLights != nil
            || printContrast != nil
            || abs(halationScale - 1.0) > 1e-6
            || abs(grainScale - 1.0) > 1e-6
            || !grainEnabled
            || negativeFade != nil
            || printFade != nil
    }

    mutating func resetPrinterLightsToNeutral() {
        printerLights = Self.neutralPrinterLights
    }

    mutating func resetToAutomatic() {
        let kelvin = sceneIlluminantKelvinOverride
        self = FilmLabSettings()
        sceneIlluminantKelvinOverride = kelvin
    }
}
