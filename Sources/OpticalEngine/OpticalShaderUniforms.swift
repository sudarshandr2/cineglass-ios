import Foundation

// Swift mirrors of the shared Metal uniform structs in
// Sources/OpticalEngine/Shaders/OpticalCommon.h.
//
// Every field is a 16-byte SIMD4 (float4 / uint4) in the exact same order as
// the MSL declaration, so `MemoryLayout<T>.size` and `.stride` match the Metal
// ABI byte-for-byte (verified in CoCAndPSFTests). No Objective-C bridging
// header is required.

/// Defocus sign for the dual-sign chromatic PSF atlases.
enum PSFSign: Int, Sendable, CaseIterable, Equatable {
    /// Foreground blur (`CoC < 0`).
    case front = -1
    /// Background blur (`CoC > 0`).
    case rear = 1

    var atlasKey: String { self == .front ? "front" : "rear" }
}

/// Mirrors `struct PSFBakerUniforms` (240 bytes).
struct PSFBakerUniforms: Sendable, Equatable {
    /// x=cellSize, y=cols, z=rows, w=pupilSamplesN
    var dimensions: SIMD4<UInt32>
    /// x=apertureFactor, y=signNum(-1 front, +1 rear), z=clipStrength, w=fieldOverride(-1 = atlas)
    var cell: SIMD4<Float>
    /// x=locaShiftDiopters, y=lateralCACornerPx, z=sphericalAberration, w=comaStrength
    var lens: SIMD4<Float>
    /// x=astigmatismRatio, y=anamorphicSqueeze (1 = spherical), z=catsEyeStrength, w=tangentialSwirl
    var lens2: SIMD4<Float>
    /// x=shiftGain, y=clipAngleDeg, z=fieldPower, w=irisElongation
    var shapeA: SIMD4<Float>
    /// x=baffleScale, y=baffleAspect, z=baffleRoundness, w=baffleFacets
    var shapeB: SIMD4<Float>
    /// x=crescentCarve, y=crescentOffset, z=crescentOffsetV, w=crescentRadius
    var shapeC: SIMD4<Float>
    /// x=crescentStartField, y=crescentEndField, z=sphericalGain, w=comaGain
    var shapeD: SIMD4<Float>
    /// x=comaStartField, y=comaEndField, z=glowStrength, w=glowStartField
    var shapeE: SIMD4<Float>
    /// x=glowPeakField, y=glowEndField, z=glowSigma, w=glowDownshift
    var shapeF: SIMD4<Float>
    /// x=rimBias, y=gradU, z=gradV, w=edgeSoftness
    var shapeG: SIMD4<Float>
    /// x=locaGain, y=reserved, z=reserved, w=reserved
    var shapeH: SIMD4<Float>
    /// rgb=locaScaleRGB, w=reserved
    var locaScaleRGB: SIMD4<Float>
    /// rgb=chromaShiftU, w=reserved
    var chromaShiftU: SIMD4<Float>
    /// rgb=chromaShiftV, w=reserved
    var chromaShiftV: SIMD4<Float>

    /// Builds the GPU uniform block for one lens, sign, aperture factor and field override.
    static func make(
        lens: LensProfile,
        sign: PSFSign,
        apertureFactor: Float,
        clipStrength: Float,
        fieldOverride: Float? = nil,
        cellSize: Int = 49,
        cols: Int = 13,
        rows: Int = 8
    ) -> PSFBakerUniforms {
        let shape = sign == .front ? lens.psfShape?.front : lens.psfShape?.rear
        let fallback = sign == .front
            ? LensProfile.PSFShapeSign()
            : LensProfile.PSFShapeSign.rearDefault
        let s = shape ?? fallback
        let pupilN = max(128, Int(Double(cellSize) * 2.6))
        return PSFBakerUniforms(
            dimensions: SIMD4<UInt32>(
                UInt32(cellSize),
                UInt32(cols),
                UInt32(rows),
                UInt32(pupilN)
            ),
            cell: SIMD4<Float>(
                apertureFactor,
                Float(sign.rawValue),
                clipStrength,
                fieldOverride ?? -1.0
            ),
            lens: SIMD4<Float>(
                Float(lens.opticalPSF.locaShiftDiopters),
                Float(lens.opticalPSF.lateralCACornerPx),
                Float(lens.opticalPSF.sphericalAberration),
                Float(lens.opticalPSF.comaStrength)
            ),
            lens2: SIMD4<Float>(
                Float(lens.opticalPSF.astigmatismRatio),
                lens.resolvedAnamorphicSqueeze,
                lens.resolvedCatsEyeStrength,
                lens.resolvedTangentialSwirl
            ),
            shapeA: SIMD4<Float>(
                Float(s.shiftGain),
                Float(s.clipAngleDeg),
                Float(s.fieldPower),
                Float(s.irisElongation)
            ),
            shapeB: SIMD4<Float>(
                Float(s.baffleScale),
                Float(s.baffleAspect),
                Float(s.baffleRoundness),
                Float(s.baffleFacets)
            ),
            shapeC: SIMD4<Float>(
                Float(s.crescentCarve),
                Float(s.crescentOffset),
                Float(s.crescentOffsetV),
                Float(s.crescentRadius)
            ),
            shapeD: SIMD4<Float>(
                Float(s.crescentStartField),
                Float(s.crescentEndField),
                Float(s.sphericalGain),
                Float(s.comaGain)
            ),
            shapeE: SIMD4<Float>(
                Float(s.comaStartField),
                Float(s.comaEndField),
                Float(s.glowStrength),
                Float(s.glowStartField)
            ),
            shapeF: SIMD4<Float>(
                Float(s.glowPeakField),
                Float(s.glowEndField),
                Float(s.glowSigma),
                Float(s.glowDownshift)
            ),
            shapeG: SIMD4<Float>(
                Float(s.rimBias),
                Float(s.gradU),
                Float(s.gradV),
                Float(s.edgeSoftness)
            ),
            shapeH: SIMD4<Float>(Float(s.locaGain), 0, 0, 0),
            locaScaleRGB: SIMD4<Float>(
                Float(s.locaScaleRGB[0]),
                Float(s.locaScaleRGB[1]),
                Float(s.locaScaleRGB[2]),
                0
            ),
            chromaShiftU: SIMD4<Float>(
                Float(s.chromaShiftU[0]),
                Float(s.chromaShiftU[1]),
                Float(s.chromaShiftU[2]),
                0
            ),
            chromaShiftV: SIMD4<Float>(
                Float(s.chromaShiftV[0]),
                Float(s.chromaShiftV[1]),
                Float(s.chromaShiftV[2]),
                0
            )
        )
    }
}

/// Mirrors `struct CoCUniforms` (96 bytes).
struct CoCUniforms: Sendable, Equatable {
    /// x=width, y=height, z=tileSize, w=reserved
    var image: SIMD4<UInt32>
    /// x=tapX, y=tapY, z=tileCols, w=tileRows
    var tap: SIMD4<UInt32>
    /// x=focusDistanceMeters, y=maxCoCPx, z=guideScale, w=manualFocusFlag
    var focus: SIMD4<Float>
    /// x=equivalentFocalMM, y=equivalentAperture, z=aperturePhysical, w=reserved
    var lens: SIMD4<Float>
    /// x=sigmaS, y=sigmaR, z=eps, w=reserved
    var options: SIMD4<Float>
    /// x=dilationSearchRadiusTiles, y=histogramBins, z=reserved, w=reserved
    var extra: SIMD4<UInt32>
}

/// Mirrors `struct VolumetricMistUniforms` (48 bytes) — Stage 13A physical volumetric mist.
struct VolumetricMistUniforms: Sendable, Equatable {
    /// x=workingWidth, y=workingHeight, z=depthWidth, w=depthHeight
    var image: SIMD4<UInt32>
    /// x=mistDensity, y=mistStartMeters, z=mistWarmth, w=reserved
    var params: SIMD4<Float>
    /// x=reserved, y=reserved, z=reserved, w=reserved
    var options: SIMD4<Float>

    init(
        image: SIMD4<UInt32> = .zero,
        params: SIMD4<Float> = .zero,
        options: SIMD4<Float> = .zero
    ) {
        self.image = image
        self.params = params
        self.options = options
    }

    static func make(
        workingWidth: Int,
        workingHeight: Int,
        depthWidth: Int,
        depthHeight: Int,
        density: Float,
        startMeters: Float,
        warmth: Float
    ) -> VolumetricMistUniforms {
        VolumetricMistUniforms(
            image: SIMD4<UInt32>(
                UInt32(clamping: max(workingWidth, 0)),
                UInt32(clamping: max(workingHeight, 0)),
                UInt32(clamping: max(depthWidth, 0)),
                UInt32(clamping: max(depthHeight, 0))
            ),
            params: SIMD4<Float>(
                density.isFinite ? min(max(density, 0), 1) : 0,
                startMeters.isFinite ? min(max(startMeters, 0.5), 15) : 2.0,
                warmth.isFinite ? min(max(warmth, -1), 1) : 0,
                0
            ),
            options: .zero
        )
    }
}

/// Mirrors `struct HairMatteFusionUniforms` (32 bytes) — Stage 13A Vision hair matte depth fusion.
struct HairMatteFusionUniforms: Sendable, Equatable {
    /// x=width, y=height, z=radius (<=3), w=reserved
    var image: SIMD4<UInt32>
    /// x=leakRatio(1.45), y=minAlpha(0.1), z=confidentAlpha(0.5), w=fullAlpha(0.95)
    var params: SIMD4<Float>

    init(
        image: SIMD4<UInt32> = .zero,
        params: SIMD4<Float> = SIMD4<Float>(1.45, 0.1, 0.5, 0.95)
    ) {
        self.image = image
        self.params = params
    }

    static func make(width: Int, height: Int, radius: Int = 3) -> HairMatteFusionUniforms {
        HairMatteFusionUniforms(
            image: SIMD4<UInt32>(
                UInt32(clamping: max(width, 0)),
                UInt32(clamping: max(height, 0)),
                UInt32(clamping: min(max(radius, 1), 3)),
                0
            ),
            params: SIMD4<Float>(1.45, 0.1, 0.5, 0.95)
        )
    }
}

/// Mirrors `struct GuidedDepthUniforms` (64 bytes) — RGB-guided depth upsampler.
struct GuidedDepthUniforms: Sendable, Equatable {
    /// x=fullWidth, y=fullHeight, z=coarseWidth, w=coarseHeight
    var image: SIMD4<UInt32>
    /// x=radius (legacy working px), y=flags (bit0 enabled), z=workingWidth, w=workingHeight
    var params: SIMD4<UInt32>
    /// x=eps legacy, y=sigmaRange (encoded RGB), z=strength, w=reserved
    var options: SIMD4<Float>
    /// x=matteWidth, y=matteHeight, z=hasMatte (>0.5), w=reserved (Vision person alpha matte).
    var extra: SIMD4<Float>

    static func make(
        fullWidth: Int,
        fullHeight: Int,
        coarseWidth: Int,
        coarseHeight: Int,
        radius: Int = 2,
        enabled: Bool = true,
        sigmaSpatial: Float = 1.0,
        sigmaRange: Float = 0.10,
        strength: Float = 1.0
    ) -> GuidedDepthUniforms {
        GuidedDepthUniforms(
            image: SIMD4<UInt32>(
                UInt32(clamping: max(fullWidth, 0)),
                UInt32(clamping: max(fullHeight, 0)),
                UInt32(clamping: max(coarseWidth, 0)),
                UInt32(clamping: max(coarseHeight, 0))
            ),
            params: SIMD4<UInt32>(
                UInt32(clamping: max(radius, 1)),
                enabled ? 1 : 0,
                0,
                0
            ),
            options: SIMD4<Float>(
                max(sigmaSpatial, 1e-4),
                max(sigmaRange, 1e-5),
                min(max(strength, 0), 1),
                0
            ),
            extra: .zero
        )
    }
}

/// Mirrors `struct TileBoundsRecord` (16 bytes).
///
/// `bounds = (maxBgRadius, maxFgRadius, minCoC, maxCoC)` — radii in pixels,
/// signed CoC extents in pixels.
struct TileBoundsRecord: Sendable, Equatable {
    var bounds: SIMD4<Float>

    init(bounds: SIMD4<Float> = .zero) {
        self.bounds = bounds
    }

    init(maxBgRadius: Float, maxFgRadius: Float, minCoC: Float, maxCoC: Float) {
        self.bounds = SIMD4<Float>(maxBgRadius, maxFgRadius, minCoC, maxCoC)
    }

    var maxBgRadius: Float { bounds.x }
    var maxFgRadius: Float { bounds.y }
    var minCoC: Float { bounds.z }
    var maxCoC: Float { bounds.w }
}

/// Mirrors `struct FocusResult` (16 bytes).
struct FocusResult: Sendable, Equatable {
    /// x=z_focus_meters, y=median_sample_count, z=reserved, w=reserved
    var focus: SIMD4<Float>

    init(focus: SIMD4<Float> = .zero) {
        self.focus = focus
    }

    var focusDistanceMeters: Float { focus.x }
    var sampleCount: Float { focus.y }
}

// MARK: - Stage 6 optical ABI (Stages 10-23)

/// Mirrors `struct SpecularPointRecord` (48 bytes).
///
/// `pos` = pixel coordinates, `coc` = signed CoC in pixels, `rgb` = peak linear
/// radiance with peak luma in `.w`, `energy` = integrated excess RGB flux with
/// the RL-sharpened peak luma in `.w` (0 when RL was skipped).
struct SpecularPointRecord: Sendable, Equatable {
    var pos: SIMD2<Float>
    var coc: Float
    var _pad: Float
    var rgb: SIMD4<Float>
    var energy: SIMD4<Float>

    init(
        pos: SIMD2<Float> = .zero,
        coc: Float = 0,
        rgb: SIMD4<Float> = .zero,
        energy: SIMD4<Float> = .zero
    ) {
        self.pos = pos
        self.coc = coc
        self._pad = 0
        self.rgb = rgb
        self.energy = energy
    }

    var x: Float { pos.x }
    var y: Float { pos.y }
    var peakLuma: Float { rgb.w }
    var sharpenedPeakLuma: Float { energy.w }
}

/// Mirrors `struct SpecularAtomicCounter` (16 bytes).
struct SpecularAtomicCounter: Sendable, Equatable {
    var count: UInt32
    var maxCount: UInt32
    var _pad0: UInt32
    var _pad1: UInt32

    init(count: UInt32 = 0, maxCount: UInt32 = 65_536) {
        self.count = count
        self.maxCount = maxCount
        self._pad0 = 0
        self._pad1 = 0
    }
}

/// Mirrors `struct BlurUniforms` (32 bytes).
struct BlurUniforms: Sendable, Equatable {
    /// x=width, y=height, z=radius, w=channels
    var image: SIMD4<UInt32>
    /// x=sigma, y=reserved, z=reserved, w=reserved
    var params: SIMD4<Float>

    init(image: SIMD4<UInt32>, params: SIMD4<Float> = .zero) {
        self.image = image
        self.params = params
    }

    static func make(width: Int, height: Int, radius: Int, sigma: Float = 0) -> BlurUniforms {
        BlurUniforms(
            image: SIMD4<UInt32>(
                UInt32(max(width, 0)),
                UInt32(max(height, 0)),
                UInt32(max(radius, 0)),
                0
            ),
            params: SIMD4<Float>(sigma, 0, 0, 0)
        )
    }
}

/// Mirrors `struct InpaintUniforms` (80 bytes).
struct InpaintUniforms: Sendable, Equatable {
    /// x=width, y=height, z=level, w=levelCount
    var image: SIMD4<UInt32>
    /// x=flags(bit0 steering), y=dilationRadiusPx, z=reserved, w=reserved
    var stage: SIMD4<UInt32>
    /// x=cocThreshold(-0.5), y=stepPx(0.8), z=coherenceGain(1.6), w=agreementSigma(0.30)
    var options: SIMD4<Float>
    /// x=tensorSigma(1.6), y=integrationSigma(2.2), z=maxTraceSteps, w=reserved
    var tensor: SIMD4<Float>
    /// reserved
    var extra: SIMD4<Float>

    init(
        image: SIMD4<UInt32> = .zero,
        stage: SIMD4<UInt32> = .zero,
        options: SIMD4<Float> = SIMD4<Float>(-0.5, 0.8, 1.6, 0.30),
        tensor: SIMD4<Float> = SIMD4<Float>(1.6, 2.2, 64, 0),
        extra: SIMD4<Float> = .zero
    ) {
        self.image = image
        self.stage = stage
        self.options = options
        self.tensor = tensor
        self.extra = extra
    }

    static func make(
        width: Int,
        height: Int,
        level: Int = 0,
        levelCount: Int = 1,
        steering: Bool = false,
        dilationRadius: Int = 2,
        cocThreshold: Float = -0.5,
        stepPx: Float = 0.8,
        coherenceGain: Float = 1.6,
        agreementSigma: Float = 0.30,
        tensorSigma: Float = 1.6,
        integrationSigma: Float = 2.2,
        maxTraceSteps: Int = 64
    ) -> InpaintUniforms {
        InpaintUniforms(
            image: SIMD4<UInt32>(
                UInt32(max(width, 0)),
                UInt32(max(height, 0)),
                UInt32(max(level, 0)),
                UInt32(max(levelCount, 1))
            ),
            stage: SIMD4<UInt32>(steering ? 1 : 0, UInt32(max(dilationRadius, 0)), 0, 0),
            options: SIMD4<Float>(cocThreshold, stepPx, coherenceGain, agreementSigma),
            tensor: SIMD4<Float>(tensorSigma, integrationSigma, Float(maxTraceSteps), 0)
        )
    }
}

/// Mirrors `struct SpecularExtractUniforms` (80 bytes).
struct SpecularExtractUniforms: Sendable, Equatable {
    /// x=width, y=height, z=maxPoints, w=sign (0=background, 1=foreground)
    var image: SIMD4<UInt32>
    /// x=nmsRadius, y=coreRadius, z=removeRadius, w=layerIndex (0xFFFFFFFF = any)
    var kernelParams: SIMD4<UInt32>
    /// x=absThreshold, y=relThreshold, z=localSigmaPx, w=logSigmaPx
    var thresholds: SIMD4<Float>
    /// x=cocGate, y=blobThreshold, z=removeThresholdRatio, w=fillSigma
    var options: SIMD4<Float>
    /// x=layerMaskEnable, y=reserved, z=reserved, w=reserved
    var extra: SIMD4<Float>

    init(
        image: SIMD4<UInt32> = .zero,
        kernelParams: SIMD4<UInt32> = SIMD4<UInt32>(2, 2, 3, UInt32.max),
        thresholds: SIMD4<Float> = SIMD4<Float>(2.2, 3.0, 4.0, 1.1),
        options: SIMD4<Float> = SIMD4<Float>(1.5, 0.04, 0.35, 5.0),
        extra: SIMD4<Float> = .zero
    ) {
        self.image = image
        self.kernelParams = kernelParams
        self.thresholds = thresholds
        self.options = options
        self.extra = extra
    }

    static func make(
        width: Int,
        height: Int,
        sign: Int,
        maxPoints: Int = 65_536,
        layerMaskEnable: Bool = false,
        layerIndex: Int? = nil,
        nmsRadius: Int = 2,
        coreRadius: Int = 2,
        removeRadius: Int = 3,
        absThreshold: Float = 2.2,
        relThreshold: Float = 3.0,
        localSigmaPx: Float = 4.0,
        logSigmaPx: Float = 1.1,
        cocGate: Float = 1.5,
        blobThreshold: Float = 0.04,
        removeThresholdRatio: Float = 0.35,
        fillSigma: Float = 5.0
    ) -> SpecularExtractUniforms {
        let layerValue: UInt32 = layerIndex.map { UInt32(max($0, 0)) } ?? UInt32.max
        return SpecularExtractUniforms(
            image: SIMD4<UInt32>(
                UInt32(max(width, 0)),
                UInt32(max(height, 0)),
                UInt32(max(maxPoints, 1)),
                UInt32(max(sign, 0))
            ),
            kernelParams: SIMD4<UInt32>(
                UInt32(max(nmsRadius, 0)),
                UInt32(max(coreRadius, 1)),
                UInt32(max(removeRadius, 1)),
                layerValue
            ),
            thresholds: SIMD4<Float>(absThreshold, relThreshold, localSigmaPx, logSigmaPx),
            options: SIMD4<Float>(cocGate, blobThreshold, removeThresholdRatio, fillSigma),
            extra: SIMD4<Float>(layerMaskEnable ? 1 : 0, 0, 0, 0)
        )
    }
}

/// Mirrors `struct OcclusionLayerUniforms` (112 bytes).
struct OcclusionLayerUniforms: Sendable, Equatable {
    /// |CoC| lower bound per layer (L0 far -> L3 near)
    var layerMinCoC: SIMD4<Float>
    /// |CoC| upper bound per layer
    var layerMaxCoC: SIMD4<Float>
    /// signed center CoC per layer (negative)
    var layerCenterCoC: SIMD4<Float>
    var layerCount: UInt32
    var activeLayer: UInt32
    var flags: UInt32
    var histBins: UInt32
    /// raw histogram peak index -> final layer (0xFFFFFFFF = dropped)
    var remap: SIMD4<UInt32>
    /// x=bgThreshold, y=jumpThreshold, z=minLayerFraction, w=sRangeMax
    var options: SIMD4<Float>
    /// x=maxLayers, y=reserved, z=reserved, w=reserved
    var extra: SIMD4<UInt32>

    init(
        layerMinCoC: SIMD4<Float> = .zero,
        layerMaxCoC: SIMD4<Float> = .zero,
        layerCenterCoC: SIMD4<Float> = .zero,
        layerCount: UInt32 = 0,
        activeLayer: UInt32 = 0,
        flags: UInt32 = 0,
        histBins: UInt32 = 256,
        remap: SIMD4<UInt32> = SIMD4<UInt32>(0, 1, 2, 3),
        options: SIMD4<Float> = SIMD4<Float>(0.5, 1.5, 0.004, 64),
        extra: SIMD4<UInt32> = SIMD4<UInt32>(4, 0, 0, 0)
    ) {
        self.layerMinCoC = layerMinCoC
        self.layerMaxCoC = layerMaxCoC
        self.layerCenterCoC = layerCenterCoC
        self.layerCount = layerCount
        self.activeLayer = activeLayer
        self.flags = flags
        self.histBins = histBins
        self.remap = remap
        self.options = options
        self.extra = extra
    }
}

/// Mirrors `struct GatherUniforms` (112 bytes).
struct GatherUniforms: Sendable, Equatable {
    /// x=width, y=height, z=tileCols, w=tileRows
    var image: SIMD4<UInt32>
    /// x=samples, y=atlasCellSize, z=atlasCols, w=atlasRows
    var kernelParams: SIMD4<UInt32>
    /// x=qualityTier, y=radialRotationEnable, z=mipLevelCount, w=jitterEnable
    var options: SIMD4<UInt32>
    /// x=maxCoCPx(diameter), y=minCoCPx, z=radiusCapFactor, w=occlusionRejectStrength
    var coc: SIMD4<Float>
    /// x=jitterAmplitude, y=seed, z=occlusionCocRatio, w=reserved
    var jitter: SIMD4<Float>
    /// x=tileSize, y=layerMode(0 bg, 1 fg), z=atlasSign, w=layerCocMagnitude
    var selector: SIMD4<Float>
    /// x=outsideValue, y=bgThreshold, z=anamorphicSqueeze (1 = spherical), w=reserved
    var outside: SIMD4<Float>

    init(
        image: SIMD4<UInt32> = .zero,
        kernelParams: SIMD4<UInt32> = .zero,
        options: SIMD4<UInt32> = .zero,
        coc: SIMD4<Float> = .zero,
        jitter: SIMD4<Float> = .zero,
        selector: SIMD4<Float> = .zero,
        outside: SIMD4<Float> = .zero
    ) {
        self.image = image
        self.kernelParams = kernelParams
        self.options = options
        self.coc = coc
        self.jitter = jitter
        self.selector = selector
        self.outside = outside
    }

    static func make(
        width: Int,
        height: Int,
        tileSize: Int,
        samples: Int,
        atlasCellSize: Int = 49,
        atlasCols: Int = 13,
        atlasRows: Int = 8,
        qualityTier: Int = 2,
        radialRotationEnable: Bool = true,
        mipLevelCount: Int = 1,
        jitterEnable: Bool = true,
        maxCoCPx: Float,
        minCoCPx: Float = 0.5,
        occlusionRejectStrength: Float = 1.0,
        layerMode: Int = 0,
        atlasSign: Int = 1,
        layerCocMagnitude: Float = 0,
        outsideValue: Float = 0,
        bgThreshold: Float = 0.5
    ) -> GatherUniforms {
        let safeWidth = max(width, 1)
        let safeHeight = max(height, 1)
        let safeTile = max(tileSize, 1)
        let tileCols = (safeWidth + safeTile - 1) / safeTile
        let tileRows = (safeHeight + safeTile - 1) / safeTile
        return GatherUniforms(
            image: SIMD4<UInt32>(UInt32(safeWidth), UInt32(safeHeight), UInt32(tileCols), UInt32(tileRows)),
            kernelParams: SIMD4<UInt32>(
                UInt32(max(samples, 1)),
                UInt32(max(atlasCellSize, 3)),
                UInt32(max(atlasCols, 1)),
                UInt32(max(atlasRows, 1))
            ),
            options: SIMD4<UInt32>(
                UInt32(max(qualityTier, 0)),
                radialRotationEnable ? 1 : 0,
                UInt32(max(mipLevelCount, 1)),
                jitterEnable ? 1 : 0
            ),
            coc: SIMD4<Float>(
                max(maxCoCPx, 0),
                max(minCoCPx, 0),
                0.5,
                clampUnit(occlusionRejectStrength)
            ),
            jitter: SIMD4<Float>(1.0, 0, 0.6, 0),
            selector: SIMD4<Float>(
                Float(safeTile),
                layerMode == 0 ? 0 : 1,
                Float(atlasSign),
                max(layerCocMagnitude, 0)
            ),
            outside: SIMD4<Float>(outsideValue, bgThreshold, 0, 0)
        )
    }

    private static func clampUnit(_ value: Float) -> Float {
        min(max(value, 0), 1)
    }
}

/// Mirrors `struct RLDeconvUniforms` (96 bytes).
struct RLDeconvUniforms: Sendable, Equatable {
    /// x=pointCount, y=width, z=height, w=iterations
    var info: SIMD4<UInt32>
    /// x=patchRadius, y=kernelSize, z=tileSize, w=flags(bit0 skipRL, bit1 additive canvas)
    var patchParams: SIMD4<UInt32>
    /// x=nativeSigmaPx, y=eps, z=energyScale, w=maxRadiusPx
    var kernelParams: SIMD4<Float>
    /// x=frameWidth, y=frameHeight, z=reserved, w=reserved
    var frame: SIMD4<Float>
    /// x=atlasCell, y=atlasCols, z=atlasRows, w=reserved
    var atlas: SIMD4<UInt32>
    /// x=tileEntryCapacity, y=reserved, z=reserved, w=reserved
    var extra: SIMD4<Float>

    init(
        info: SIMD4<UInt32> = .zero,
        patchParams: SIMD4<UInt32> = .zero,
        kernelParams: SIMD4<Float> = .zero,
        frame: SIMD4<Float> = .zero,
        atlas: SIMD4<UInt32> = .zero,
        extra: SIMD4<Float> = .zero
    ) {
        self.info = info
        self.patchParams = patchParams
        self.kernelParams = kernelParams
        self.frame = frame
        self.atlas = atlas
        self.extra = extra
    }

    static func make(
        pointCount: Int,
        width: Int,
        height: Int,
        iterations: Int = 4,
        patchRadius: Int = 5,
        tileSize: Int = 64,
        skipRL: Bool = false,
        additiveToCanvas: Bool = true,
        nativeSigmaPx: Float = 1.4,
        eps: Float = 1e-8,
        energyScale: Float = 1.0,
        maxRadiusPx: Float,
        atlasCell: Int = 49,
        atlasCols: Int = 13,
        atlasRows: Int = 8,
        tileEntryCapacity: Int = 0
    ) -> RLDeconvUniforms {
        var flags: UInt32 = 0
        if skipRL { flags |= 1 }
        if additiveToCanvas { flags |= 2 }
        let kernelSize = 2 * max(patchRadius, 1) + 1
        return RLDeconvUniforms(
            info: SIMD4<UInt32>(
                UInt32(max(pointCount, 0)),
                UInt32(max(width, 0)),
                UInt32(max(height, 0)),
                UInt32(max(iterations, 0))
            ),
            patchParams: SIMD4<UInt32>(
                UInt32(max(patchRadius, 1)),
                UInt32(kernelSize),
                UInt32(max(tileSize, 8)),
                flags
            ),
            kernelParams: SIMD4<Float>(
                max(nativeSigmaPx, 1e-3),
                eps,
                energyScale,
                max(maxRadiusPx, 0)
            ),
            frame: SIMD4<Float>(Float(max(width, 0)), Float(max(height, 0)), 0, 0),
            atlas: SIMD4<UInt32>(
                UInt32(max(atlasCell, 3)),
                UInt32(max(atlasCols, 1)),
                UInt32(max(atlasRows, 1)),
                0
            ),
            extra: SIMD4<Float>(Float(max(tileEntryCapacity, 0)), 0, 0, 0)
        )
    }
}

/// Mirrors `struct SplatTileEntry` (8 bytes).
struct SplatTileEntry: Sendable, Equatable {
    var pointIndex: UInt32
    var next: UInt32

    init(pointIndex: UInt32 = 0, next: UInt32 = UInt32.max) {
        self.pointIndex = pointIndex
        self.next = next
    }
}

/// Mirrors `struct MAPDefringeUniforms` (64 bytes).
struct MAPDefringeUniforms: Sendable, Equatable {
    /// x=width, y=height, z=bandRadius, w=layerCount
    var image: SIMD4<UInt32>
    /// x=activeLayer, y=flags(bit0 useMaskAsDefinite), z=reserved, w=reserved
    var layer: SIMD4<UInt32>
    /// x=lambdaReg, y=statsSigma, z=alphaSmoothSigma, w=definitePriorGain(0.65)
    var params: SIMD4<Float>
    /// x=eps, y=reserved, z=reserved, w=reserved
    var extra: SIMD4<Float>

    init(
        image: SIMD4<UInt32> = .zero,
        layer: SIMD4<UInt32> = .zero,
        params: SIMD4<Float> = SIMD4<Float>(0.05, 2.0, 0, 0.65),
        extra: SIMD4<Float> = SIMD4<Float>(1e-8, 0, 0, 0)
    ) {
        self.image = image
        self.layer = layer
        self.params = params
        self.extra = extra
    }

    static func make(
        width: Int,
        height: Int,
        activeLayer: Int,
        layerCount: Int = 1,
        bandRadius: Int = 3,
        useMaskAsDefinite: Bool = false,
        lambdaReg: Float = 0.05,
        statsSigma: Float = 2.0,
        alphaSmoothSigma: Float = 0,
        definitePriorGain: Float = 0.65
    ) -> MAPDefringeUniforms {
        MAPDefringeUniforms(
            image: SIMD4<UInt32>(
                UInt32(max(width, 0)),
                UInt32(max(height, 0)),
                UInt32(max(bandRadius, 1)),
                UInt32(max(layerCount, 1))
            ),
            layer: SIMD4<UInt32>(
                UInt32(max(activeLayer, 0)),
                useMaskAsDefinite ? 1 : 0,
                0,
                0
            ),
            params: SIMD4<Float>(
                lambdaReg,
                max(statsSigma, 1e-3),
                max(alphaSmoothSigma, 0),
                definitePriorGain
            ),
            extra: SIMD4<Float>(1e-8, 0, 0, 0)
        )
    }
}

/// Mirrors `struct LensFinishingUniforms` (112 bytes).
struct LensFinishingUniforms: Sendable, Equatable {
    /// x=width, y=height, z=stage(21/22/23/24 srgb), w=flags
    var image: SIMD4<UInt32>
    /// x=halfDiagMM, y=physicalFocalMM, z=tanCorner, w=rMaxNorm
    var geometry: SIMD4<Float>
    /// x=cos4Weight, y=mechK1, z=mechK2, w=apertureMechScale
    var vignette: SIMD4<Float>
    /// rgb=glassTintRGB, w=glareStrength
    var tint: SIMD4<Float>
    /// x=angularGlareSigma(small px), y=streak, z=glareGain, w=downsampleFactor
    var glare: SIMD4<Float>
    /// x=k1, y=k2, z=cropScale, w=reserved
    var distortion: SIMD4<Float>
    /// x=smallWidth, y=smallHeight, z=dstWidth, w=dstHeight
    var extra: SIMD4<Float>

    init(
        image: SIMD4<UInt32> = .zero,
        geometry: SIMD4<Float> = .zero,
        vignette: SIMD4<Float> = .zero,
        tint: SIMD4<Float> = .zero,
        glare: SIMD4<Float> = .zero,
        distortion: SIMD4<Float> = .zero,
        extra: SIMD4<Float> = .zero
    ) {
        self.image = image
        self.geometry = geometry
        self.vignette = vignette
        self.tint = tint
        self.glare = glare
        self.distortion = distortion
        self.extra = extra
    }

    /// Half diagonal of the physical sensor in millimetres (MF 44×33, FF 36×24).
    static func halfDiagonalMM(for lens: LensProfile) -> Float {
        switch lens.format {
        case .mediumFormat:
            return Float(0.5 * (44.0 * 44.0 + 33.0 * 33.0).squareRoot())
        case .fullFrame:
            return Float(0.5 * (36.0 * 36.0 + 24.0 * 24.0).squareRoot())
        }
    }

    /// Builds the Stage 21–23 finishing uniforms for a lens at a physical aperture.
    static func make(
        lens: LensProfile,
        aperture: Double? = nil,
        width: Int,
        height: Int,
        stage: Int = 21,
        cropScale: Float = 1.0,
        smallWidth: Int = 0,
        smallHeight: Int = 0,
        glareSigmaSmall: Float = 0,
        downsampleFactor: Float = 1
    ) -> LensFinishingUniforms {
        let fin = lens.finishing
        let halfDiag = halfDiagonalMM(for: lens)
        let physicalFocal = Float(max(lens.physicalFocalLengthMM, 1e-3))
        let tanCorner = halfDiag / physicalFocal
        let openStop = max(lens.physicalMinAperture, 1e-3)
        let activeStop = max(aperture ?? lens.physicalMinAperture, 1e-3)
        let stopRatio = Float(min(max(openStop / activeStop, 0.0), 1.0))
        let apertureMechScale = Float(pow(Double(stopRatio), 1.5))
        let tint = fin.glassTintRGB
        let tintR = Float(tint.count > 0 ? tint[0] : 1.0)
        let tintG = Float(tint.count > 1 ? tint[1] : 1.0)
        let tintB = Float(tint.count > 2 ? tint[2] : 1.0)
        return LensFinishingUniforms(
            image: SIMD4<UInt32>(
                UInt32(max(width, 0)),
                UInt32(max(height, 0)),
                UInt32(max(stage, 0)),
                0
            ),
            geometry: SIMD4<Float>(halfDiag, physicalFocal, tanCorner, 1.3),
            vignette: SIMD4<Float>(
                Float(fin.vignetteCos4Weight),
                Float(fin.mechanicalVignetteK1),
                Float(fin.mechanicalVignetteK2),
                apertureMechScale
            ),
            tint: SIMD4<Float>(tintR, tintG, tintB, Float(fin.veilingGlareStrength)),
            glare: SIMD4<Float>(
                glareSigmaSmall,
                Float(fin.veilingGlareStreak),
                0.42,
                downsampleFactor
            ),
            distortion: SIMD4<Float>(
                Float(fin.distortionK1),
                Float(fin.distortionK2),
                cropScale,
                0
            ),
            extra: SIMD4<Float>(
                Float(max(smallWidth, 0)),
                Float(max(smallHeight, 0)),
                Float(max(width, 0)),
                Float(max(height, 0))
            )
        )
    }
}

/// Mirrors `struct AnamorphicStreakUniforms` (48 bytes) in `OpticalCommon.h`.
struct AnamorphicStreakUniforms: Sendable, Equatable {
    /// x=fullWidth, y=fullHeight, z=compactWidth, w=compactHeight
    var image: SIMD4<UInt32>
    /// x=threshold (1.5 linear luma), y=strength, z=decayLambdaCompactPx, w=reserved
    var params: SIMD4<Float>
    /// rgb=anamorphicStreakTint, w=reserved
    var tint: SIMD4<Float>

    static let byteSize = 48

    static func make(
        fullWidth: Int,
        fullHeight: Int,
        compactWidth: Int,
        compactHeight: Int,
        threshold: Float = 1.5,
        strength: Float,
        decayLambda: Float,
        tint: SIMD3<Float>
    ) -> AnamorphicStreakUniforms {
        let safeStrength = strength.isFinite ? min(max(strength, 0), 1) : 0
        let safeLambda = decayLambda.isFinite ? max(decayLambda, 1) : 1
        let safeThreshold = threshold.isFinite ? max(threshold, 0) : 1.5
        return AnamorphicStreakUniforms(
            image: SIMD4<UInt32>(
                UInt32(clamping: max(fullWidth, 1)),
                UInt32(clamping: max(fullHeight, 1)),
                UInt32(clamping: max(compactWidth, 1)),
                UInt32(clamping: max(compactHeight, 1))
            ),
            params: SIMD4<Float>(safeThreshold, safeStrength, safeLambda, 0),
            tint: SIMD4<Float>(
                tint.x.isFinite ? max(tint.x, 0) : 0.35,
                tint.y.isFinite ? max(tint.y, 0) : 0.72,
                tint.z.isFinite ? max(tint.z, 0) : 1.0,
                0
            )
        )
    }
}
