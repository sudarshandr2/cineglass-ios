import Foundation

/// Selects the film renderer for capture, Darkroom preview and export.
///
/// * `.v2` (`Standard V2`) — the existing 15-step Film V2 pipeline. Default so existing
///   captures, Live View and exports stay bit-compatible.
/// * `.v3` (`Spectral V3 (Beta)`) — opt-in `SpectralFilmV3` multi-stage engine
///   (Stage 10E 4-stage 3D color science: row-normalized spectral matrix + deep-shadow damping →
///   process-specific H&D curve → OKLab 6-sector hue/sat + split-tone + gamut compression →
///   halation/grain).
/// * `.v4` (`Spectral V4 (Beta)`) — opt-in photochemical-physics upgrade of V3: physical
///   µm-scale dye-cloud grain (clump field, density-dependent binomial variance, resolution-
///   invariant 48 µm aperture RMS), spatial DIR inhibition (Gaussian + exponential tail,
///   variance-preserving) and multi-bounce halation + in-emulsion scatter. Same calibrated V3
///   point transform.
///
/// Persisted in `UserDefaults` under `filmEngineVersion`. Live View always stays on the
/// lightweight V2 live shader; only capture / Darkroom render paths consult this value.
enum FilmEngineVersion: String, Sendable, Codable, CaseIterable, Equatable {
    case v2 = "v2"
    case v3 = "v3"
    case v4 = "v4"

    static let storageKey = "filmEngineVersion"
    static let defaultVersion: FilmEngineVersion = .v2

    /// Compact label used by the Settings → Advanced picker row.
    var displayName: String {
        switch self {
        case .v2: "Standard V2"
        case .v3: "Spectral V3 (Beta)"
        case .v4: "Spectral V4 (Beta)"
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
/// `Sources/FilmEngine/SpectralV3/Shaders/SpectralFilmV3Common.h`.
///
/// ABI contract (Stage 10E 3D color science): 26 × 16-byte fields = **416 bytes**, stride 416,
/// alignment 16. The first 14 fields keep their Stage 10A offsets (0…208); the 12 appended
/// fields (224…400) carry the row-normalized spectral matrix, process type, 6-sector OKLab hue
/// shaping, saturation-by-tone and split-toning. Field order and offsets must stay byte-identical
/// to the MSL struct; `Stage10SpectralV3Tests` verifies `MemoryLayout` size/stride/alignment and
/// every offset.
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
    /// xyz=row-normalized spectral sensitization row 0 (mono: channel weights summing to 1)
    var specMatrixRow0: SIMD4<Float>
    /// xyz=row-normalized spectral sensitization row 1
    var specMatrixRow1: SIMD4<Float>
    /// xyz=row-normalized spectral sensitization row 2
    var specMatrixRow2: SIMD4<Float>
    /// x=processType (0 ecn2Print, 1 c41Negative, 2 e6Slide, 3 bwSilver)
    var process: SIMD4<UInt32>
    /// x=Red, y=Yellow, z=Green, w=Cyan hue shift (radians)
    var hueShiftA: SIMD4<Float>
    /// x=Blue, y=Magenta hue shift (radians)
    var hueShiftB: SIMD4<Float>
    /// x=Red, y=Yellow, z=Green, w=Cyan hue saturation multipliers
    var hueSatA: SIMD4<Float>
    /// x=Blue, y=Magenta hue saturation multipliers
    var hueSatB: SIMD4<Float>
    /// x=satShadow, y=satMid, z=satHighlight, w=reserved
    var satTone: SIMD4<Float>
    /// xy=OKLab a/b shadow split-tone tint
    var shadowTintAB: SIMD4<Float>
    /// xy=OKLab a/b midtone split-tone tint
    var midTintAB: SIMD4<Float>
    /// xy=OKLab a/b highlight split-tone tint
    var highTintAB: SIMD4<Float>

    /// Byte size of the Metal ABI struct (`MemoryLayout<SpectralV3Uniforms>.size`).
    static let byteSize = 416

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
        saturation: Float? = nil,
        printContrast: Float = 1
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
                max(params.printGamma * Self.contrastMultiplier(printContrast), 0.1),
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
            ),
            specMatrixRow0: Self.row(params.specMatrixRow0, w: 0),
            specMatrixRow1: Self.row(params.specMatrixRow1, w: 0),
            specMatrixRow2: Self.row(params.specMatrixRow2, w: 0),
            process: SIMD4<UInt32>(params.processType, 0, 0, 0),
            hueShiftA: Self.sixA(params.hueShift, fallback: 0),
            hueShiftB: Self.sixB(params.hueShift, fallback: 0),
            hueSatA: Self.sixA(params.hueSat, fallback: 1),
            hueSatB: Self.sixB(params.hueSat, fallback: 1),
            satTone: SIMD4<Float>(
                params.satShadow.isFinite ? max(params.satShadow, 0) : 0,
                params.satMid.isFinite ? max(params.satMid, 0) : 0,
                params.satHighlight.isFinite ? max(params.satHighlight, 0) : 0,
                0
            ),
            shadowTintAB: Self.tintAB(params.shadowTintAB),
            midTintAB: Self.tintAB(params.midTintAB),
            highTintAB: Self.tintAB(params.highTintAB)
        )
    }

    /// Packs the first four of six canonical hue values (Red, Yellow, Green, Cyan).
    private static func sixA(_ values: [Float], fallback: Float) -> SIMD4<Float> {
        SIMD4<Float>(
            values.count > 0 && values[0].isFinite ? values[0] : fallback,
            values.count > 1 && values[1].isFinite ? values[1] : fallback,
            values.count > 2 && values[2].isFinite ? values[2] : fallback,
            values.count > 3 && values[3].isFinite ? values[3] : fallback
        )
    }

    /// Packs the last two of six canonical hue values (Blue, Magenta).
    private static func sixB(_ values: [Float], fallback: Float) -> SIMD4<Float> {
        SIMD4<Float>(
            values.count > 4 && values[4].isFinite ? values[4] : fallback,
            values.count > 5 && values[5].isFinite ? values[5] : fallback,
            0,
            0
        )
    }

    private static func tintAB(_ values: [Float]) -> SIMD4<Float> {
        let a = values.count > 0 && values[0].isFinite ? values[0] : 0
        let b = values.count > 1 && values[1].isFinite ? values[1] : 0
        return SIMD4<Float>(a, b, 0, 0)
    }

    /// Clamps the active Film Lab print-contrast multiplier (1.0 = stock profile) to a safe range.
    private static func contrastMultiplier(_ value: Float) -> Float {
        guard value.isFinite else { return 1 }
        return min(max(value, 0.25), 4.0)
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

/// Swift mirror of `struct SpectralV4Uniforms` in
/// `Sources/FilmEngine/SpectralV3/Shaders/SpectralFilmV4.metal` (Stage 10D).
///
/// ABI contract: 8 × 16-byte fields = **128 bytes**, stride 128, alignment 16. Field order and
/// offsets (0, 16, … 112) must stay byte-identical to the MSL struct; `Stage10SpectralV3Tests`
/// verifies `MemoryLayout<SpectralV4Uniforms>.size/.stride/.alignment` and every offset.
struct SpectralV4Uniforms: Sendable, Equatable {
    /// x=width, y=height, z=seed, w=flags (bit0 mono, bit1 grainEnabled, bit2 spatialDir, bit3 dirTail)
    var dimensions: SIMD4<UInt32>
    /// x=grainSigma (per-pixel linear std at the 12 MP gauge, includes grainScale), y=binomialResidual, z=clumpRatio, w=reserved
    var grain: SIMD4<Float>
    /// xyz=cloud σ µm (R,G,B), w=pixelSizeUM (µm/px)
    var grainCloudUM: SIMD4<Float>
    /// xyz=per-channel per-pixel std scale vs the 12 MP gauge, w=reserved
    var grainStdScale: SIMD4<Float>
    /// x=gamma, y=sigmaPx, z=tailWeight, w=tailLambdaPx
    var spatialDir: SIMD4<Float>
    /// x=c0 (2D kernel centre weight), y=c1 (2D kernel energy Σh²), z/w=reserved
    var dirMoments: SIMD4<Float>
    /// x=scatterAmount, y=bounce1Weight, z=bounce2Weight, w=bounce3Weight
    var halation: SIMD4<Float>
    /// x=halationStrength, yzw=halation tint RGB
    var halationLook: SIMD4<Float>

    static let byteSize = 128

    /// Builds the V4 GPU uniform block. Mirrors `v4_make_uniforms()` in
    /// `Tests/PythonReference/test_spectral_v3.py`.
    static func make(
        params: SpectralStockParams,
        v4: SpectralV4StockParams,
        width: Int,
        height: Int,
        seed: UInt32 = 0,
        grainEnabled: Bool = true,
        grainScale: Float = 1,
        halationScale: Float = 1,
        halationStrength: Float? = nil,
        preview: Bool = false
    ) -> SpectralV4Uniforms {
        let safeWidth = max(width, 1)
        let safeHeight = max(height, 1)
        let pixelUM = SpectralV4Math.pixelSizeUM(longEdge: max(safeWidth, safeHeight))
        let safeGrainScale = grainScale.isFinite ? max(grainScale, 0) : 0
        let grainSigma = max(v4.grainSigma, 0) * safeGrainScale
        let cloud = (0..<3).map { index -> Float in
            let value = v4.cloudSigmaUM.count > index ? v4.cloudSigmaUM[index] : 1
            return value.isFinite && value > 0 ? value : 1
        }
        let stdScale = cloud.map { SpectralV4Math.pixelStdScale(cloudSigmaUM: $0, pixelUM: pixelUM) }
        let spatialDirOn = !v4.monochrome && v4.spatialDirGamma > 0
        let tailWeightRaw = min(max(v4.spatialDirTailWeight, 0), 1)
        let tailOn = spatialDirOn && !preview && tailWeightRaw > 0
        let dirSigmaPx = max(v4.spatialDirSigmaUM / max(pixelUM, 1e-3), 0.25)
        let tailLambdaPx = dirSigmaPx * SpectralV4Math.dirTailLambdaFactor
        let tailWeight = tailOn ? tailWeightRaw : 0
        let moments = SpectralV4Math.spatialDirKernelMoments(
            sigmaPx: Double(dirSigmaPx),
            tailWeight: Double(tailWeight),
            tailLambdaPx: Double(tailLambdaPx)
        )
        let bounceCount = preview ? 2 : 3
        let decay = v4.bounceDecay.isFinite ? max(v4.bounceDecay, 0) : 0
        var raw: [Float] = []
        for index in 0..<bounceCount {
            raw.append(pow(decay, Float(index)))
        }
        let total = raw.reduce(0, +)
        let weights = total > 0 ? raw.map { $0 / total } : [Float(1), 0, 0]
        let w1 = weights.count > 0 ? weights[0] : 0
        let w2 = weights.count > 1 ? weights[1] : 0
        let w3 = weights.count > 2 ? weights[2] : 0
        let safeHalationScale = halationScale.isFinite ? max(halationScale, 0) : 0
        let scatter = min(max(v4.scatterAmount * safeHalationScale, 0), 1)
        let strength = max(halationStrength ?? params.halationStrength, 0)
        let tint = Self.tint(params.halationTint)
        var flags: UInt32 = 0
        if v4.monochrome { flags |= 1 }
        if grainEnabled && grainSigma > 0 { flags |= 2 }
        if spatialDirOn { flags |= 4 }
        if tailOn { flags |= 8 }
        return SpectralV4Uniforms(
            dimensions: SIMD4<UInt32>(UInt32(safeWidth), UInt32(safeHeight), seed, flags),
            grain: SIMD4<Float>(grainSigma, min(max(v4.binomialResidual, 0), 1), max(v4.clumpRatio, 1), 0),
            grainCloudUM: SIMD4<Float>(cloud[0], cloud[1], cloud[2], pixelUM),
            grainStdScale: SIMD4<Float>(stdScale[0], stdScale[1], stdScale[2], 0),
            spatialDir: SIMD4<Float>(max(v4.spatialDirGamma, 0), dirSigmaPx, tailWeight, tailLambdaPx),
            dirMoments: SIMD4<Float>(Float(moments.c0), Float(moments.c1), 0, 0),
            halation: SIMD4<Float>(scatter, w1, w2, w3),
            halationLook: SIMD4<Float>(strength, tint.x, tint.y, tint.z)
        )
    }

    private static func tint(_ values: [Float]) -> SIMD3<Float> {
        let r = values.count > 0 ? values[0] : 1.0
        let g = values.count > 1 ? values[1] : 0.3
        let b = values.count > 2 ? values[2] : 0.07
        return SIMD3<Float>(r.isFinite ? r : 1.0, g.isFinite ? g : 0.3, b.isFinite ? b : 0.07)
    }
}

/// Swift mirror of `struct SpectralV4DirFilterUniforms` in `SpectralFilmV4.metal` (Stage 10D).
///
/// One-dimensional 3-channel separable filter used for the spatial-DIR Gaussian/tail kernels
/// (`mode = 0` Gaussian σ, `mode = 1` exponential λ) and for the in-emulsion scatter PSF.
/// ABI contract: 2 × 16-byte fields = **32 bytes**, stride 32, alignment 16.
struct SpectralV4DirFilterUniforms: Sendable, Equatable {
    /// x=width, y=height, z=radius(px), w=axis (0=horizontal, 1=vertical)
    var geometry: SIMD4<UInt32>
    /// x=sigma(px) or lambda(px), y=mode (0=Gaussian, 1=exponential), z/w=reserved
    var params: SIMD4<Float>

    static let byteSize = 32

    static func gaussian(width: Int, height: Int, axis: UInt32, sigma: Float) -> SpectralV4DirFilterUniforms {
        let safeSigma = max(sigma.isFinite ? sigma : 0.35, 0.1)
        let radius = UInt32(max(1, min(192, Int((3.0 * Double(safeSigma)).rounded(.up)))))
        return SpectralV4DirFilterUniforms(
            geometry: SIMD4<UInt32>(UInt32(max(width, 1)), UInt32(max(height, 1)), radius, axis),
            params: SIMD4<Float>(safeSigma, 0, 0, 0)
        )
    }

    static func exponential(width: Int, height: Int, axis: UInt32, lambda: Float) -> SpectralV4DirFilterUniforms {
        let safeLambda = max(lambda.isFinite ? lambda : 1.0, 0.25)
        let radius = UInt32(max(1, min(192, Int((6.0 * Double(safeLambda)).rounded(.up)))))
        return SpectralV4DirFilterUniforms(
            geometry: SIMD4<UInt32>(UInt32(max(width, 1)), UInt32(max(height, 1)), radius, axis),
            params: SIMD4<Float>(safeLambda, 1, 0, 0)
        )
    }
}

/// Per-stock physical parameters for the Spectral V4 photochemical-physics stage (dye-cloud
/// grain, spatial DIR inhibition, multi-bounce halation + in-emulsion scatter). Derived
/// deterministically from the calibrated `SpectralStockParams` so all 23 catalog stocks resolve
/// with zero new data files (mirrored by `v4_params()` in `Tests/PythonReference/test_spectral_v3.py`).
struct SpectralV4StockParams: Sendable, Equatable {
    var monochrome: Bool
    /// Per-pixel linear grain std at the 12 MP gauge (the calibrated Stage 10B `grainSigma`).
    var grainSigma: Float
    /// Per-channel dye-cloud Gaussian σ (µm): `[1.65, 1.15, 0.85] × (dyeCloudSize / 1.6)`.
    var cloudSigmaUM: [Float]
    /// Clump-field σ relative to the fine cloud σ (≈ 3.3).
    var clumpRatio: Float
    /// High-density (p = 1) packed-site binomial residual variance fraction (0.245).
    var binomialResidual: Float
    /// Spatial DIR inhibition strength γ in `α(ΔD) = γΔD / (1 + γΔD)` (0 = disabled / mono).
    var spatialDirGamma: Float
    /// Spatial DIR inhibition Gaussian σ (µm).
    var spatialDirSigmaUM: Float
    /// Fraction of the spatial DIR kernel carried by the long-range exponential tail (0.06).
    var spatialDirTailWeight: Float
    /// In-emulsion scatter blend fraction `s` (whole-scene veiling scatter).
    var scatterAmount: Float
    /// Multi-bounce halation back-reflection decay ρ (0.5).
    var bounceDecay: Float
}

/// Spectral V4 physics constants + analytic helpers shared by the uniform factory and tests.
/// Mirrors the `V4_*` constants in `Tests/PythonReference/test_spectral_v3.py`
/// (`test_v4_constants_match_swift` asserts 1:1 equality).
enum SpectralV4Math {
    static let baseCloudSigmaUM: [Float] = [1.65, 1.15, 0.85]
    static let cloudSizeReference: Float = 1.6
    /// Value-noise lattice spacing relative to the Gaussian cloud σ: the bilinear tent
    /// interpolation shortens the integrated correlation length, so 1.75× matches the continuous
    /// cloud's autocorrelation (verified by the 48 µm aperture RMS invariance test).
    static let cloudCellFactor: Float = 1.75
    static let clumpRatio: Float = 3.3
    static let binomialResidual: Float = 0.245
    static let dirGammaReference: Float = 2.11
    static let dirCouplerReference: Float = 0.85
    static let dirSigmaUM: Float = 5.074
    static let dirTailWeight: Float = 0.06
    static let dirTailLambdaFactor: Float = 10
    static let scatterFactor: Float = 0.35
    static let scatterMax: Float = 0.25
    static let bounceDecay: Float = 0.5
    static let scatterCoreUM: Float = 2.0
    static let scatterTailUM: Float = 9.0
    static let boostGain: Float = 28
    static let protectEV: Float = 3
    /// Canvas pixel-count threshold above which the smooth low-frequency V4 passes (multi-bounce
    /// halation blur chain, in-emulsion scatter, spatial-DIR Gaussian/exponential tail) run on a
    /// half-resolution pyramid (box downsample → blur with σ/2, λ/2 → bilinear upsample).
    /// 12 MP (4032×3024 = 12.2 MP) stays full resolution; 24/48 MP exports take the half-res path.
    static let pyramidThresholdPixels = 16_000_000
    static let pixelUM12MP: Float = 8.9286
    static let gaugeLongEdge: Float = 4032

    /// Pixel pitch in µm for an image long edge (`12 MP gauge = 4032 px = 8.9286 µm/px`,
    /// `48 MP = 8064 px = 4.4643 µm/px`; previews clamp to the 12 MP gauge).
    static func pixelSizeUM(longEdge: Int) -> Float {
        let gauge = max(Float(max(longEdge, 1)) / gaugeLongEdge, 1)
        return pixelUM12MP / gauge
    }

    /// Returns 2 when the canvas exceeds `pyramidThresholdPixels` (24/48 MP exports), else 1.
    static func pyramidScale(width: Int, height: Int) -> Int {
        let pixels = max(width, 1) * max(height, 1)
        return pixels > pyramidThresholdPixels ? 2 : 1
    }

    /// Ceil-divided half-resolution canvas for a pyramid scale (1 = unchanged).
    static func downsampledSize(width: Int, height: Int, scale: Int) -> (width: Int, height: Int) {
        let s = max(scale, 1)
        return (
            max((max(width, 1) + s - 1) / s, 1),
            max((max(height, 1) + s - 1) / s, 1)
        )
    }

    /// 1D Parseval transfer of a unit-area Gaussian dye cloud of std `sigmaUM` averaged over a
    /// square pixel of width `pixelUM`:
    /// `T1D = (1/p)[erf(p/2σ) − (2σ/(√π p))(1 − e^{−p²/4σ²})]`.
    static func squarePixelTransfer1D(sigmaUM: Double, pixelUM: Double) -> Double {
        let p = max(pixelUM, 1e-9)
        let sigma = max(sigmaUM, 1e-9)
        let invP = 1.0 / p
        if sigma <= 1e-9 {
            return invP
        }
        let z = p / (2.0 * sigma)
        if z < 1e-4 {
            return (1.0 / (2.0 * sqrt(Double.pi) * sigma)) * (1.0 - (z * z) / 6.0)
        }
        let term = (1.0 - exp(-z * z)) / (sqrt(Double.pi) * z)
        return invP * max(0.0, erf(z) - term)
    }

    static func squarePixelTransfer(sigmaUM: Double, pixelUM: Double) -> Double {
        let t = squarePixelTransfer1D(sigmaUM: sigmaUM, pixelUM: pixelUM)
        return t * t
    }

    /// Combined 1D spatial-DIR kernel `h = (1−w)·Gauss(σ) + w·Exp(λ)` (both normalized 1D
    /// kernels) 2D separable moments for white-noise grain:
    /// `c0 = h[0]²` (2D centre weight) and `c1 = (Σ h[k]²)²` (2D kernel energy).
    static func spatialDirKernelMoments(sigmaPx: Double, tailWeight: Double, tailLambdaPx: Double) -> (c0: Double, c1: Double) {
        let sigma = max(sigmaPx, 0.1)
        let lambda = max(tailLambdaPx, 0.25)
        let gRadius = max(1, Int((3.0 * sigma).rounded(.up)))
        let eRadius = max(1, Int((6.0 * lambda).rounded(.up)))
        let radius = max(gRadius, eRadius)
        var g = [Double](repeating: 0, count: 2 * gRadius + 1)
        var gSum = 0.0
        for k in -gRadius...gRadius {
            let w = exp(-0.5 * pow(Double(k) / sigma, 2))
            g[k + gRadius] = w
            gSum += w
        }
        for i in 0..<g.count { g[i] /= max(gSum, 1e-300) }
        let a = exp(-1.0 / lambda)
        var e = [Double](repeating: 0, count: 2 * eRadius + 1)
        var eSum = 0.0
        for k in -eRadius...eRadius {
            let w = pow(a, Double(abs(k)))
            e[k + eRadius] = w
            eSum += w
        }
        for i in 0..<e.count { e[i] /= max(eSum, 1e-300) }
        let tw = min(max(tailWeight, 0), 1)
        var h = [Double](repeating: 0, count: 2 * radius + 1)
        for k in -radius...radius {
            let gv = abs(k) <= gRadius ? g[k + gRadius] : 0
            let ev = abs(k) <= eRadius ? e[k + eRadius] : 0
            h[k + radius] = (1.0 - tw) * gv + tw * ev
        }
        let h0 = h[radius]
        let sumSq = h.reduce(0.0) { $0 + $1 * $1 }
        return (h0 * h0, sumSq * sumSq)
    }

    /// Per-channel per-pixel std scale vs the 12 MP gauge:
    /// `sqrt(T_square(σ, p) / T_square(σ, p12))` (1.0 at the 12 MP gauge; > 1 at 48 MP because the
    /// finer pixel resolves more of the continuous grain field while the 48 µm aperture RMS stays
    /// invariant).
    static func pixelStdScale(cloudSigmaUM: Float, pixelUM: Float) -> Float {
        let sigma = Double(max(cloudSigmaUM, 1e-3))
        let pRef = Double(pixelUM12MP)
        let pCur = Double(max(pixelUM, 1e-3))
        let tRef = squarePixelTransfer(sigmaUM: sigma, pixelUM: pRef)
        let tCur = squarePixelTransfer(sigmaUM: sigma, pixelUM: pCur)
        guard tRef > 1e-18 else { return 1 }
        let ratio = tCur / tRef
        return Float(ratio.isFinite && ratio > 0 ? sqrt(ratio) : 1)
    }

}

/// Per-stock physical parameters for the Spectral V3 film engine.
///
/// All 23 CineGlass catalog stocks are declared explicitly in
/// `SpectralFilmV3Stocks.explicitStocks` (mirrored 1:1 in
/// `Tests/PythonReference/test_spectral_v3.py`) with hand-calibrated 3D profiles; the defensive
/// neutral fallback only covers unknown non-catalog IDs.
struct SpectralStockParams: Sendable, Equatable {
    var id: String
    var printStockName: String
    var monochrome: Bool
    /// 0 = ECN-2 cinema print, 1 = C-41 negative, 2 = E-6 slide, 3 = B&W silver gelatin.
    var processType: UInt32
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
    /// Row-normalized 3×3 spectral sensitization matrix (color rows sum to 1; mono row 0 = weights).
    var specMatrixRow0: [Float]
    var specMatrixRow1: [Float]
    var specMatrixRow2: [Float]
    /// 6-sector OKLab hue shift in radians (Red, Yellow, Green, Cyan, Blue, Magenta).
    var hueShift: [Float]
    /// 6-sector OKLab hue saturation multipliers (same canonical order).
    var hueSat: [Float]
    var satShadow: Float
    var satMid: Float
    var satHighlight: Float
    var shadowTintAB: [Float]
    var midTintAB: [Float]
    var highTintAB: [Float]
}
