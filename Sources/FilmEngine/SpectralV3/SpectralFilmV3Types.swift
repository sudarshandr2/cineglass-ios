import Foundation

/// Selects the film renderer for capture, Darkroom preview and export.
///
/// * `.v2` (`Standard V2`) — the existing 15-step Film V2 pipeline. Default so existing
///   captures, Live View and exports stay bit-compatible.
/// * `.v3` (`Spectral V3 (Beta)`) — opt-in `SpectralFilmV3` multi-stage engine
///   (log-exposure → H&D negative → DIR couplers → print coupling → halation/grain).
///
/// Persisted in `UserDefaults` under `filmEngineVersion`. Live View always stays on the
/// lightweight V2 live shader; only capture / Darkroom render paths consult this value.
enum FilmEngineVersion: String, Sendable, Codable, CaseIterable, Equatable {
    case v2 = "v2"
    case v3 = "v3"

    static let storageKey = "filmEngineVersion"
    static let defaultVersion: FilmEngineVersion = .v2

    /// Compact label used by the Settings → Advanced picker row.
    var displayName: String {
        switch self {
        case .v2: "Standard V2"
        case .v3: "Spectral V3 (Beta)"
        }
    }

    /// Loads the persisted choice; unknown/missing values resolve to `.v2` (default).
    static func load(from defaults: UserDefaults = .standard) -> FilmEngineVersion {
        guard let raw = defaults.string(forKey: storageKey),
              let version = FilmEngineVersion(rawValue: raw) else {
            return defaultVersion
        }
        return version
    }

    /// Persists the choice.
    static func save(_ version: FilmEngineVersion, to defaults: UserDefaults = .standard) {
        defaults.set(version.rawValue, forKey: storageKey)
    }

    /// Convenience read of the persisted setting.
    static var current: FilmEngineVersion { load() }

    /// Convenience write of the persisted setting.
    static func setCurrent(_ version: FilmEngineVersion, defaults: UserDefaults = .standard) {
        save(version, to: defaults)
    }
}

/// Swift mirror of `struct SpectralV3Uniforms` in
/// `Sources/FilmEngine/SpectralV3/Shaders/SpectralFilmV3.metal`.
///
/// ABI contract: 14 × 16-byte SIMD4 fields = **224 bytes**, stride 224, alignment 16.
/// Field order and offsets (0, 16, 32, … 208) must stay byte-identical to the MSL struct
/// (`SpectralV3Uniforms` in the shader header); `Stage10SpectralV3Tests` verifies
/// `MemoryLayout<SpectralV3Uniforms>.size/.stride/.alignment`.
struct SpectralV3Uniforms: Sendable, Equatable {
    /// x=width, y=height, z=grain seed, w=flags (bit0 monochrome, bit1 grainEnabled)
    var dimensions: SIMD4<UInt32>
    /// x=evOffset, y=channelCrosstalk, z=log10(midGray), w=layerSpeedLogE
    var exposure: SIMD4<Float>
    /// x=gamma, y=toeWidth, z=toeKnee, w=shoulderKnee
    var negCurve: SIMD4<Float>
    /// x=dMin, y=dMax, z=shoulderSoftness, w=reserved
    var negRange: SIMD4<Float>
    /// xyz=coupler row 0 (zero row sum), w=couplerStrength
    var couplerRow0: SIMD4<Float>
    /// xyz=coupler row 1
    var couplerRow1: SIMD4<Float>
    /// xyz=coupler row 2
    var couplerRow2: SIMD4<Float>
    /// x=filterWarmth (Y), y=filterTint (M), z=printGamma, w=printMidTone fraction
    var printTone: SIMD4<Float>
    /// x=printDMin, y=printDMax, z=paperBlack, w=fadeLift
    var printRange: SIMD4<Float>
    /// x=saturation, y/z/w=inputBalanceRGB film balance gain (1 = identity; tungsten compensation)
    var printLook: SIMD4<Float>
    /// x=threshold, y=strength, z=wideSigmaPx, w=coreSigmaPx
    var halation: SIMD4<Float>
    /// xyz=halation tint, w=reserved
    var halationTint: SIMD4<Float>
    /// x=grainSigma, y=grainScale, z=dyeCloudSize, w=reserved
    var grain: SIMD4<Float>
    /// x=highlightDesatStart, y=highlightDesatStrength, z=whitePoint, w=reserved
    var display: SIMD4<Float>

    /// Byte size of the Metal ABI struct (`MemoryLayout<SpectralV3Uniforms>.size`).
    static let byteSize = 224

    /// Builds the GPU uniform block from stock parameters + per-render overrides.
    /// Mirrors `make_uniforms()` in `Tests/PythonReference/test_spectral_v3.py`.
    static func make(
        params: SpectralStockParams,
        width: Int,
        height: Int,
        seed: UInt32 = 0,
        grainEnabled: Bool = true,
        evOffset: Float = 0,
        filterWarmth: Float = 0,
        filterTint: Float = 0,
        halationStrength: Float? = nil,
        grainScale: Float? = nil,
        saturation: Float? = nil
    ) -> SpectralV3Uniforms {
        let safeWidth = max(width, 1)
        let safeHeight = max(height, 1)
        let flags: UInt32 = (params.monochrome ? 1 : 0) | (grainEnabled ? 2 : 0)
        let wideSigma = max(params.halationRadiusWide * Float(safeWidth), 0.35)
        let coreSigma = max(params.halationRadiusCore * Float(safeWidth), 0.25)
        let row0 = Self.row(params.couplerRow0, w: max(params.couplerStrength, 0))
        let row1 = Self.row(params.couplerRow1, w: 0)
        let row2 = Self.row(params.couplerRow2, w: 0)
        let warmth = (filterWarmth.isFinite ? filterWarmth : 0)
            + (params.printFilterWarmth.isFinite ? params.printFilterWarmth : 0)
        let tint = (filterTint.isFinite ? filterTint : 0)
            + (params.printFilterTint.isFinite ? params.printFilterTint : 0)
        return SpectralV3Uniforms(
            dimensions: SIMD4<UInt32>(UInt32(safeWidth), UInt32(safeHeight), seed, flags),
            exposure: SIMD4<Float>(
                evOffset.isFinite ? min(max(evOffset, -8), 8) : 0,
                min(max(params.channelCrosstalk, 0), 1),
                Float(log10(0.18)),
                0
            ),
            negCurve: SIMD4<Float>(
                max(params.negativeGamma, 0.001),
                max(params.negToeWidth, 0.02),
                params.negToeKnee,
                params.negShoulderKnee
            ),
            negRange: SIMD4<Float>(
                params.negDMin,
                max(params.negDMax, params.negDMin + 1e-4),
                max(params.negShoulderSoftness, 0.05),
                0
            ),
            couplerRow0: row0,
            couplerRow1: row1,
            couplerRow2: row2,
            printTone: SIMD4<Float>(
                warmth,
                tint,
                max(params.printGamma, 0.1),
                min(max(params.printMidTone, 0.01), 0.99)
            ),
            printRange: SIMD4<Float>(
                params.printDMin,
                max(params.printDMax, params.printDMin + 1e-4),
                max(params.paperBlack, 0),
                max(params.fadeLift, 0)
            ),
            printLook: Self.printLook(saturation: max(saturation ?? params.saturation, 0), balance: params.inputBalanceRGB),
            halation: SIMD4<Float>(
                params.halationThreshold,
                max(halationStrength ?? params.halationStrength, 0),
                wideSigma,
                coreSigma
            ),
            halationTint: Self.tint(params.halationTint),
            grain: SIMD4<Float>(
                max(params.grainSigma, 0),
                max(grainScale ?? params.grainScale, 0),
                max(params.grainDyeCloudSize, 1),
                0
            ),
            display: SIMD4<Float>(
                min(max(params.highlightDesatStart, 0), 0.999),
                min(max(params.highlightDesatStrength, 0), 1),
                max(params.whitePoint, 0.1),
                0
            )
        )
    }

    /// Packs a 3-value coupler row into a 16-byte SIMD4 (`w` carries `couplerStrength` on row 0).
    private static func row(_ values: [Float], w: Float) -> SIMD4<Float> {
        let x = values.count > 0 ? values[0] : 0
        let y = values.count > 1 ? values[1] : 0
        let z = values.count > 2 ? values[2] : 0
        return SIMD4<Float>(x, y, z, w)
    }

    private static func tint(_ values: [Float]) -> SIMD4<Float> {
        let r = values.count > 0 ? values[0] : 1.0
        let g = values.count > 1 ? values[1] : 0.3
        let b = values.count > 2 ? values[2] : 0.07
        return SIMD4<Float>(r, g, b, 0)
    }

    /// Packs `(saturation, balanceR, balanceG, balanceB)` into `printLook`; missing/non-finite
    /// balance gains default to `1` and are clamped to `[0.05, 8]`.
    private static func printLook(saturation: Float, balance: [Float]) -> SIMD4<Float> {
        func gain(_ index: Int) -> Float {
            guard balance.count > index else { return 1 }
            let value = balance[index]
            return value.isFinite ? min(max(value, 0.05), 8) : 1
        }
        return SIMD4<Float>(saturation, gain(0), gain(1), gain(2))
    }
}

/// Swift mirror of `struct SpectralV3BlurUniforms` in `SpectralFilmV3.metal`.
///
/// ABI contract: 2 × 16-byte SIMD4 fields = **32 bytes**, stride 32, alignment 16.
struct SpectralV3BlurUniforms: Sendable, Equatable {
    /// x=width, y=height, z=radius(px), w=axis (0=horizontal, 1=vertical)
    var geometry: SIMD4<UInt32>
    /// x=sigma(px), y/z/w=reserved
    var params: SIMD4<Float>

    static let byteSize = 32

    static func make(width: Int, height: Int, axis: UInt32, sigma: Float) -> SpectralV3BlurUniforms {
        let safeSigma = max(sigma.isFinite ? sigma : 0.35, 0.1)
        let radius = UInt32(max(1, min(192, Int((3.0 * Double(safeSigma)).rounded(.up)))))
        return SpectralV3BlurUniforms(
            geometry: SIMD4<UInt32>(UInt32(max(width, 1)), UInt32(max(height, 1)), radius, axis),
            params: SIMD4<Float>(safeSigma, 0, 0, 0)
        )
    }
}

/// Per-stock physical parameters for the Spectral V3 film engine.
///
/// Primary Stage 10 stocks are declared explicitly in `SpectralFilmV3Stocks.explicitStocks`
/// (mirrored 1:1 in `Tests/PythonReference/test_spectral_v3.py`); every other CineGlass
/// catalog stock derives deterministically from its `FilmStockProfile` so no non-`None`
/// stock ever falls back unexpectedly.
struct SpectralStockParams: Sendable, Equatable {
    var id: String
    var printStockName: String
    var monochrome: Bool
    var evOffset: Float
    var channelCrosstalk: Float
    var negativeGamma: Float
    var negToeWidth: Float
    var negToeKnee: Float
    var negShoulderKnee: Float
    var negDMin: Float
    var negDMax: Float
    var negShoulderSoftness: Float
    var couplerStrength: Float
    var couplerRow0: [Float]
    var couplerRow1: [Float]
    var couplerRow2: [Float]
    var printFilterWarmth: Float
    var printFilterTint: Float
    /// Per-channel pre-exposure film balance gain applied before log exposure (`1, 1, 1` = identity).
    /// Tungsten-balanced stocks use a cool gain to cancel the CAT16 warm bias of the shared V2
    /// prepare step (e.g. Vision3 500T `[0.742, 1.073, 1.529]` neutralizes D65 → 3200K adaptation)
    /// so 500T prints balanced relative to 250D instead of a heavy orange cast.
    var inputBalanceRGB: [Float]
    var printGamma: Float
    var printMidTone: Float
    var printDMin: Float
    var printDMax: Float
    var paperBlack: Float
    var saturation: Float
    var fadeLift: Float
    var halationThreshold: Float
    var halationStrength: Float
    var halationRadiusWide: Float
    var halationRadiusCore: Float
    var halationTint: [Float]
    var grainSigma: Float
    var grainScale: Float
    var grainDyeCloudSize: Float
    var highlightDesatStart: Float
    var highlightDesatStrength: Float
    var whitePoint: Float
}
