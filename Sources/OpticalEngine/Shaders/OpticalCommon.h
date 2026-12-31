#ifndef OPTICAL_COMMON_H
#define OPTICAL_COMMON_H

#include <metal_stdlib>
using namespace metal;

// ===========================================================================
// CineGlass Optical Engine Stages 1-9 — shared Metal uniform ABI.
//
// Every struct member is 16-byte aligned (float4 / uint4) so the Swift mirrors
// in Sources/OpticalEngine/OpticalShaderUniforms.swift match MemoryLayout
// byte-for-byte (verified in CoCAndPSFTests).
// ===========================================================================

// Stage 7 dual-sign chromatic RGB PSF baker (240 bytes).
struct PSFBakerUniforms {
    uint4 dimensions;    // x=cellSize, y=cols, z=rows, w=pupilSamplesN
    float4 cell;         // x=apertureFactor, y=signNum(-1 front,+1 rear), z=clipStrength, w=fieldOverride(-1=atlas)
    float4 lens;         // x=locaShiftDiopters, y=lateralCACornerPx, z=sphericalAberration, w=comaStrength
    float4 lens2;        // x=astigmatismRatio, y=anamorphicSqueeze, z=catsEyeStrength, w=tangentialSwirl
    float4 shapeA;       // x=shiftGain, y=clipAngleDeg, z=fieldPower, w=irisElongation
    float4 shapeB;       // x=baffleScale, y=baffleAspect, z=baffleRoundness, w=baffleFacets
    float4 shapeC;       // x=crescentCarve, y=crescentOffset, z=crescentOffsetV, w=crescentRadius
    float4 shapeD;       // x=crescentStartField, y=crescentEndField, z=sphericalGain, w=comaGain
    float4 shapeE;       // x=comaStartField, y=comaEndField, z=glowStrength, w=glowStartField
    float4 shapeF;       // x=glowPeakField, y=glowEndField, z=glowSigma, w=glowDownshift
    float4 shapeG;       // x=rimBias, y=gradU, z=gradV, w=edgeSoftness
    float4 shapeH;       // x=locaGain, y=reserved, z=reserved, w=reserved
    float4 locaScaleRGB; // rgb=locaScaleRGB, w=reserved
    float4 chromaShiftU; // rgb=chromaShiftU, w=reserved
    float4 chromaShiftV; // rgb=chromaShiftV, w=reserved
};

// Stages 6, 8 & 9 — focus median, luma-guided bilateral CoC, tile bounds (96 bytes).
struct CoCUniforms {
    uint4 image;      // x=width, y=height, z=tileSize, w=reserved
    uint4 tap;        // x=tapX, y=tapY, z=tileCols, w=tileRows
    float4 focus;     // x=focusDistanceMeters, y=maxCoCPx, z=guideScale, w=manualFocusFlag
    float4 lens;      // x=equivalentFocalMM, y=equivalentAperture, z=aperturePhysical, w=reserved
    float4 options;   // x=sigmaS, y=sigmaR, z=eps, w=reserved
    uint4 extra;      // x=dilationSearchRadiusTiles, y=histogramBins, z=reserved, w=reserved
};

// Stage 13A — volumetric mist / haze pass (48 bytes).
struct VolumetricMistUniforms {
    uint4 image;    // x=workingWidth, y=workingHeight, z=depthWidth, w=depthHeight
    float4 params;  // x=mistDensity, y=mistStartMeters, z=mistWarmth, w=reserved
    float4 options; // x=reserved, y=reserved, z=reserved, w=reserved
};

// Stage 13A — Vision hair-sharp bokeh matte depth fusion (32 bytes).
struct HairMatteFusionUniforms {
    uint4 image;    // x=width, y=height, z=radius (<=3), w=reserved
    float4 params;  // x=leakRatio(1.45), y=minAlpha(0.1), z=confidentAlpha(0.5), w=fullAlpha(0.95)
};

// Per-16x16-tile signed CoC bounds (16 bytes).
struct TileBoundsRecord {
    float4 bounds;    // x=maxBgRadius(px), y=maxFgRadius(px), z=minCoC(px), w=maxCoC(px)
};

// Stage 6 focus median readout (16 bytes).
struct FocusResult {
    float4 focus;     // x=z_focus_meters, y=median_sample_count, z=reserved, w=reserved
};

// ===========================================================================
// CineGlass Optical Engine Stages 10-23 — shared Metal uniform ABI.
//
// Added in Stage 6. Every struct stays 16-byte aligned with Swift mirrors in
// Sources/OpticalEngine/OpticalShaderUniforms.swift (MemoryLayout verified in
// OpticalPipeline23Tests).
// ===========================================================================

// Stage 12 & 18 — sparse specular point record (48 bytes).
//
// `pos` = pixel coordinates (x, y) in pixels, `coc` = signed CoC px at the point,
// `rgb` = peak linear RGB with peak luma in `.w`, `energy` = integrated excess
// RGB flux above the ring-median background with the RL-sharpened peak luma in
// `.w` (0 when RL was skipped).
struct SpecularPointRecord {
    float2 pos;
    float coc;
    float _pad;
    float4 rgb;
    float4 energy;
};

// Stage 12 & 18 — atomic append counter (16 bytes).
struct SpecularAtomicCounter {
    uint count;
    uint maxCount;
    uint _pad0;
    uint _pad1;
};

// Generic separable Gaussian blur / resize uniforms (32 bytes).
struct BlurUniforms {
    uint4 image;   // x=width, y=height, z=radius, w=channels
    float4 params; // x=sigma, y=reserved, z=reserved, w=reserved
};

// Stages 10 & 11 — Pull-Push inpainting + structure tensor uniforms (80 bytes).
struct InpaintUniforms {
    uint4 image;    // x=width, y=height, z=level, w=levelCount
    uint4 stage;    // x=flags(bit0 steering), y=dilationRadiusPx, z=reserved, w=reserved
    float4 options; // x=cocThreshold(-0.5), y=stepPx(0.8), z=coherenceGain(1.6), w=agreementSigma(0.30)
    float4 tensor;  // x=tensorSigma(1.6), y=integrationSigma(2.2), z=maxTraceSteps, w=reserved
    float4 extra;   // x=reserved, y=reserved, z=reserved, w=reserved
};

// Stages 12 & 18 — linear-space specular extraction (80 bytes).
struct SpecularExtractUniforms {
    uint4 image;       // x=width, y=height, z=maxPoints, w=sign (0=background, 1=foreground)
    uint4 kernelParams; // x=nmsRadius, y=coreRadius, z=removeRadius, w=layerIndex (0xFFFFFFFF=any)
    float4 thresholds; // x=absThreshold, y=relThreshold, z=localSigmaPx, w=logSigmaPx
    float4 options;    // x=cocGate, y=blobThreshold, z=removeThresholdRatio, w=fillSigma
    float4 extra;      // x=layerMaskEnable, y=reserved, z=reserved, w=reserved
};

// Stages 14 & 19 — discontinuity-only 4-layer occlusion split (112 bytes).
struct OcclusionLayerUniforms {
    float4 layerMinCoC;    // |CoC| lower bound per layer (L0 far -> L3 near)
    float4 layerMaxCoC;    // |CoC| upper bound per layer
    float4 layerCenterCoC; // signed center CoC per layer (negative)
    uint layerCount;
    uint activeLayer;
    uint flags;            // bit0 = median cleanup enable, bit1 = remap pass
    uint histBins;         // 256 first-pass bins / 48 second-pass bins
    uint4 remap;           // raw histogram peak index -> final layer (0xFFFFFFFF dropped)
    float4 options;        // x=bgThreshold, y=jumpThreshold, z=minLayerFraction, w=sRangeMax
    uint4 extra;           // x=maxLayers, y=width, z=height, w=reserved
};

// Stages 15 & 19 — radial PSF gather uniforms (112 bytes).
struct GatherUniforms {
    uint4 image;     // x=width, y=height, z=tileCols, w=tileRows
    uint4 kernelParams; // x=samples, y=atlasCellSize, z=atlasCols, w=atlasRows
    uint4 options;   // x=qualityTier, y=radialRotationEnable, z=mipLevelCount, w=jitterEnable
    float4 coc;      // x=maxCoCPx(diameter), y=minCoCPx, z=radiusCapFactor, w=occlusionRejectStrength
    float4 jitter;   // x=jitterAmplitude, y=seed, z=occlusionCocRatio, w=reserved
    float4 selector; // x=tileSize, y=layerMode(0 bg,1 fg), z=atlasSign, w=layerCocMagnitude
    float4 outside;  // x=outsideValue, y=bgThreshold, z=anamorphicSqueeze (1=spherical), w=reserved
};

// Stages 16 & 20 — Richardson-Lucy deconvolution + bokeh splat (96 bytes).
struct RLDeconvUniforms {
    uint4 info;    // x=pointCount, y=width, z=height, w=iterations
    uint4 patchParams; // x=patchRadius, y=kernelSize, z=tileSize, w=flags(bit0 skipRL, bit1 additive canvas)
    float4 kernelParams; // x=nativeSigmaPx, y=eps, z=energyScale, w=maxRadiusPx
    float4 frame;  // x=frameWidth, y=frameHeight, z=reserved, w=reserved
    uint4 atlas;   // x=atlasCell, y=atlasCols, z=atlasRows, w=flags (bit0 sensor-aligned anamorphic basis)
    float4 extra;  // x=tileEntryCapacity, y=reserved, z=reserved, w=reserved
};

// Stage 16 & 20 — splat tile linked-list entry (8 bytes).
struct SplatTileEntry {
    uint pointIndex;
    uint next;
};

// Stage 17 — MAP silhouette color decomposition + soft-alpha defringe (64 bytes).
struct MAPDefringeUniforms {
    uint4 image;  // x=width, y=height, z=bandRadius, w=layerCount
    uint4 layer;  // x=activeLayer, y=flags(bit0 useMaskAsDefinite), z=reserved, w=reserved
    float4 params; // x=lambdaReg, y=statsSigma, z=alphaSmoothSigma, w=definitePriorGain(0.65)
    float4 extra; // x=eps, y=reserved, z=reserved, w=reserved
};

// Stages 21-23 — lens finishing uniforms (112 bytes).
struct LensFinishingUniforms {
    uint4 image;       // x=width, y=height, z=stage(21/22/23/24 srgb), w=flags
    float4 geometry;   // x=halfDiagMM, y=physicalFocalMM, z=tanCorner, w=rMaxNorm
    float4 vignette;   // x=cos4Weight, y=mechK1, z=mechK2, w=apertureMechScale
    float4 tint;       // rgb=glassTintRGB, w=glareStrength
    float4 glare;      // x=angularGlareSigma(small px), y=streak, z=glareGain, w=downsampleFactor
    float4 distortion; // x=k1, y=k2, z=cropScale, w=reserved
    float4 extra;      // x=smallWidth, y=smallHeight, z=dstWidth, w=dstHeight
};

// Stage 11B — compact anamorphic HDR streak pass uniforms (48 bytes).
struct AnamorphicStreakUniforms {
    uint4 image;   // x=fullWidth, y=fullHeight, z=compactWidth, w=compactHeight
    float4 params; // x=threshold(1.5), y=strength, z=decayLambdaCompactPx, w=reserved
    float4 tint;   // rgb=anamorphicStreakTint, w=reserved
};

// Pre-Stage 6 — RGB-guided depth upsampler uniforms (64 bytes).
struct GuidedDepthUniforms {
    uint4 image;       // x=fullWidth, y=fullHeight, z=coarseWidth, w=coarseHeight
    uint4 params;      // x=radius(legacy working px), y=flags(bit0 enabled), z=workingWidth, w=workingHeight
    float4 options;    // x=eps legacy, y=sigmaRange(encoded RGB), z=strength, w=reserved
    float4 extra;      // x=matteWidth, y=matteHeight, z=hasMatte(>0.5), w=reserved
};

#endif // OPTICAL_COMMON_H
