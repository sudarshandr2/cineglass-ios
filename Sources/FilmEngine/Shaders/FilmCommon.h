#ifndef FILM_COMMON_H
#define FILM_COMMON_H

#include <metal_stdlib>
using namespace metal;

// ===========================================================================
// CineGlass Film V2 — shared Metal uniform ABI and inline math.
//
// Every constant, matrix and curve parameterization in this header mirrors
// Tests/PythonReference/ref_film_v2.py exactly. Swift mirrors the structs
// below byte-for-byte in Sources/FilmEngine/FilmShaderUniforms.swift using
// 16-byte SIMD4 fields only (verified by FilmV2ColorMathTests MemoryLayout).
// Color-science constants live inside inline functions (no file-scope mutable
// or external-linkage state across the six shader translation units).
// ===========================================================================

// ===========================================================================
// Uniform structs (16-byte aligned; all members float4 / uint4).
// ===========================================================================

struct FilmUniforms {
    uint4 dimensions;   // x=width, y=height, z=reserved, w=reserved
    float4 sensor;      // x=clipLevel, y=neutralizeStrength, z=clipExtensionHeadroom, w=deltaEV
    uint4 flags;        // x=grainEnabled, y=negativeFadeEnabled, z=printFadeEnabled, w=reserved
    float4 frame;       // x=width(float), y=height(float), z=reserved, w=reserved
};

struct CAT16Params {
    float4 row0;
    float4 row1;
    float4 row2;
    float4 params;      // x=sceneX, y=sceneY, z=balanceKelvin, w=degreeD
};

struct HalationParams {
    float4 config;      // x=threshold, y=strength, z=radiusFraction, w=reserved
    float4 tint;        // rgb tint, w=reserved
};

struct GaussianBlurParams {
    uint4 geometry;     // x=width, y=height, z=radius, w=mode(0=nearest, 1=reflect)
};

struct NegativeCurveParams {
    float4 gamma;       // xyz=gammaRGB, w=reserved
    float4 dMin;        // xyz=dMinRGB, w=reserved
    float4 dMax;        // xyz=dMaxRGB, w=reserved
    float4 logERef;     // xyz=log10(MID_GRAY)+layerSpeedLogE, w=reserved
};

struct DirCouplerParams {
    float4 row0;        // interlayerMatrix3x3 row 0
    float4 row1;        // row 1
    float4 row2;        // row 2
    float4 options;     // x=edgeStrength, y=densityModulation, z=meanDMin, w=meanDeltaD
};

struct GrainParams {
    float4 sigma;       // xyz=sigmaRGB, w=dMin
    float4 options;     // x=grainScale, y=clumpSigmaPx, z=clumpEnabled, w=reserved
    uint4 source;       // x=seed, y=width, z=height, w=reserved
};

struct GrainStatsPartial {
    float4 sum;
    float4 sumSq;
};

struct GrainStatsResult {
    float4 mean;
    float4 std;
};

struct NegativeFadeParams {
    float4 fogLift;     // xyz=baseFogLiftRGB, w=reserved
    float4 options;     // x=shoulderSoften, y=shoulderKnee, z=enabledFlag, w=reserved
};

struct PrintCurveParams {
    float4 gamma;       // xyz=gammaRGB, w=reserved
    float4 dMin;        // xyz=dMinRGB, w=reserved
    float4 dMax;        // xyz=dMaxRGB, w=reserved
    float4 midDensity;  // xyz=midDensityRGB, w=reserved
    float4 options;     // x=printerLightStepLogE, y=contrast, z=reserved, w=reserved
    float4 lights;      // xyz=printer lights RGB (0..50), w=neutral (25)
};

struct PrintFadeParams {
    float4 attenuation; // xyz=dyeAttenuationCMY, w=reserved
    float4 lift;        // xyz=densityLiftRGB, w=enabledFlag
};

struct ViewingParams {
    float4 config;      // x=surroundGamma, y=flareStrength, z=flareBlurFraction, w=blackTighten
};

struct PerceptualParams {
    float4 config;      // x=huntDarkDesatStrength, y=huntLumaKnee, z=saturation, w=reserved
};

struct ExportParams {
    float4 row0;        // dyeMatrix3x3 row 0
    float4 row1;        // row 1
    float4 row2;        // row 2
    float4 config;      // x=highlightDesatStart, y=highlightDesatStrength, z=reserved, w=reserved
};

struct LightAnalysisAccum {
    float4 basic;          // x=sumLuma, y=sumLogLuma, z=count, w=highKeyCount
    float4 extra;          // x=specularCount, y=zone4, z=zone5, w=zone6
    float4 zonesA;         // x=zone0, y=zone1, z=zone2, w=zone3
    float4 ill0Count;      // x=valid count for primary set (0.04 < luma < 0.95)
    float4 ill0Weighted;   // xyz=sum(rgb*w), w=sum(w)
    float4 ill0Unweighted; // xyz=sum(rgb), w=reserved
    float4 ill1Count;      // x=valid count for fallback set (1e-4 < luma < 1.5)
    float4 ill1Weighted;
    float4 ill1Unweighted;
    float4 ill2Count;      // x=valid count for all-pixel set
    float4 ill2Weighted;
    float4 ill2Unweighted;
};

struct LightAnalysisConfig {
    float4 boundariesA;     // x=-4.0, y=-2.0, z=-0.7, w=0.7
    float4 boundariesB;     // x=2.2, y=4.0, z=0, w=0
    float4 centersA;        // x=-5.0, y=-3.0, z=-1.35, w=0.0
    float4 centersB;        // x=1.45, y=3.1, z=5.0, w=0
    float4 scale;           // x=MID_GRAY(0.18), y=LUMINANCE_SCALE_CD(100), z=1e-6, w=1e-4
    float4 medianAndCount;  // x=medianLuma, y=count(float), z=0, w=0
};

struct LightAnalysisResult {
    float4 lumaStats;   // x=meanLuma, y=medianLuma, z=logAverageKey, w=keyStops
    float4 luminance;   // x=adaptingLuminance, y=ev100, z=backlightFraction, w=highKeyFraction
    float4 fractions;   // x=specularFraction, y=illuminantX, z=illuminantY, w=illuminantKelvin
    float4 zoneWeightsA; // xyz/w = zones 0..3
    float4 zoneWeightsB; // xyz = zones 4..6, w=0
    float4 zoneCentersA; // xyz/w = centers 0..3
    float4 zoneCentersB; // xyz = centers 4..6, w=0
    float4 illuminantRGB; // xyz=illum_rgb, w=0
};

struct RadixSelectParams {
    uint4 state;        // x=prefixLo, y=prefixHi, z=shift, w=mask
    uint4 grid;         // x=totalThreads, y=pixelCount, z=reserved, w=reserved
};

struct MedianParams {
    float4 median;      // x=medianLuma, y=reserved, z=reserved, w=reserved
};

struct ReductionParams {
    uint4 info;         // x=threadCount, y=pixelCount, z=reserved, w=reserved
};

struct PrinterStatsPartial {
    float4 maskedSum;   // xyz=sum rgb (masked), w=count
    float4 allSum;      // xyz=sum rgb (all), w=count
};

struct PrinterStatsResult {
    float4 maskedSum;
    float4 allSum;
};

// ===========================================================================
// Inline math helpers
// ===========================================================================

inline float filmLuma(float3 rgb) {
    // Rec.709 luminance weights (ref_film_v2.LUMA_REC709).
    return dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
}

inline float3 filmMulRows(float4 r0, float4 r1, float4 r2, float3 v) {
    return float3(dot(r0.xyz, v), dot(r1.xyz, v), dot(r2.xyz, v));
}

inline float3 filmSRGBToXYZ(float3 rgb) {
    // Linear sRGB (D65) -> CIE XYZ, IEC 61966-2-1 Lindbloom matrix.
    return filmMulRows(
        float4(0.4124564f, 0.3575761f, 0.1804375f, 0.0f),
        float4(0.2126729f, 0.7151522f, 0.0721750f, 0.0f),
        float4(0.0193339f, 0.1191920f, 0.9503041f, 0.0f),
        rgb
    );
}

inline float filmMax3(float3 v) {
    return max(max(v.r, v.g), v.b);
}

inline float filmMin3(float3 v) {
    return min(min(v.r, v.g), v.b);
}

inline float filmSmoothstep(float edge0, float edge1, float x) {
    if (edge1 <= edge0) {
        return x >= edge0 ? 1.0f : 0.0f;
    }
    float t = clamp((x - edge0) / (edge1 - edge0), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

inline float filmSRGBOETF(float x) {
    float c = clamp(x, 0.0f, 1.0f);
    if (c <= 0.0031308f) {
        return 12.92f * c;
    }
    return 1.055f * pow(c, 1.0f / 2.4f) - 0.055f;
}

inline float filmExtendSensorClip(float x, float clipLevel, float headroom) {
    if (x > clipLevel) {
        float over = x - clipLevel;
        return clipLevel + headroom * over / (headroom + over);
    }
    return x;
}

inline float filmFadeShoulder(float value, float knee, float shoulder) {
    if (shoulder > 0.0f && value > knee) {
        float over = value - knee;
        return knee + over / (1.0f + shoulder * over);
    }
    return value;
}

inline float filmApplyGamma(float x, float gamma) {
    float v = max(x, 0.0f);
    if (gamma == 1.0f) {
        return v;
    }
    return pow(v, gamma);
}

inline int filmGaussianSampleIndex(int idx, int n, int mode) {
    if (n <= 1) {
        return 0;
    }
    if (mode == 1) {
        // scipy.ndimage "reflect" = half-sample symmetric (repeats the edge sample).
        while (idx < 0 || idx >= n) {
            if (idx < 0) {
                idx = -idx - 1;
            }
            if (idx >= n) {
                idx = 2 * n - 1 - idx;
            }
        }
        return idx;
    }
    // scipy.ndimage "nearest" = clamp to edge.
    if (idx < 0) {
        return 0;
    }
    if (idx >= n) {
        return n - 1;
    }
    return idx;
}

// --- Oklab conversions (mirror ref_film_v2.linear_to_oklab / oklab_to_linear) ---
inline float3 filmLinearToOklab(float3 rgb) {
    float3 c = max(rgb, float3(0.0f));
    // Oklab (Bjorn Ottosson, 2020) M1 linear-sRGB -> LMS.
    float3 lms = filmMulRows(
        float4(0.4122214708f, 0.5363325363f, 0.0514459929f, 0.0f),
        float4(0.2119034982f, 0.6806995451f, 0.1073969566f, 0.0f),
        float4(0.0883024619f, 0.2817188376f, 0.6299787005f, 0.0f),
        c
    );
    float3 lmsCbrt = float3(pow(max(lms.r, 0.0f), 1.0f / 3.0f),
                            pow(max(lms.g, 0.0f), 1.0f / 3.0f),
                            pow(max(lms.b, 0.0f), 1.0f / 3.0f));
    // Oklab M2 LMS' -> Lab.
    return filmMulRows(
        float4(0.2104542553f, 0.7936177850f, -0.0040720468f, 0.0f),
        float4(1.9779984951f, -2.4285922050f, 0.4505937099f, 0.0f),
        float4(0.0259040371f, 0.7827717662f, -0.8086757660f, 0.0f),
        lmsCbrt
    );
}

inline float3 filmOklabToLinear(float3 lab) {
    // Oklab M2 inverse (fp64-derived, mirroring np.linalg.inv(OKLAB_M2)).
    float3 lmsCbrt = filmMulRows(
        float4(0.999999998451f, 0.396337792174f, 0.215803758061f, 0.0f),
        float4(1.000000008882f, -0.105561342324f, -0.063854174772f, 0.0f),
        float4(1.000000054672f, -0.089484182095f, -1.291485537864f, 0.0f),
        lab
    );
    float3 lms = float3(lmsCbrt.r * lmsCbrt.r * lmsCbrt.r,
                        lmsCbrt.g * lmsCbrt.g * lmsCbrt.g,
                        lmsCbrt.b * lmsCbrt.b * lmsCbrt.b);
    // Oklab M1 inverse (fp64-derived, mirroring np.linalg.inv(OKLAB_M1)).
    return filmMulRows(
        float4(4.076741661348f, -3.307711590408f, 0.230969928729f, 0.0f),
        float4(-1.268438004092f, 2.609757400663f, -0.341319396310f, 0.0f),
        float4(-0.004196086542f, -0.703418614459f, 1.707614700931f, 0.0f),
        lms
    );
}

// --- Light analysis: CIE 2004 degree + McCamy CCT (mirror ref_film_v2) ------
inline float filmAdaptationDegree(float degreeFactor, float adaptingLuminance) {
    float la = max(adaptingLuminance, 0.0f);
    float dCIE = 1.0f - exp(-(la + 42.0f) / 92.0f) / 3.6f;
    return clamp(degreeFactor * dCIE, 0.0f, 1.0f);
}

inline float filmEstimateCCTFromXY(float2 xy) {
    float denom = 0.1858f - xy.y;
    if (fabs(denom) < 1e-4f) {
        denom = denom >= 0.0f ? 1e-4f : -1e-4f;
    }
    float n = (xy.x - 0.3320f) / denom;
    float cct = 449.0f * n * n * n + 3525.0f * n * n + 6823.3f * n + 5520.33f;
    return clamp(cct, 1500.0f, 25000.0f);
}

inline LightAnalysisAccum filmEmptyLightAnalysisAccum() {
    LightAnalysisAccum acc;
    acc.basic = float4(0.0f);
    acc.extra = float4(0.0f);
    acc.zonesA = float4(0.0f);
    acc.ill0Count = float4(0.0f);
    acc.ill0Weighted = float4(0.0f);
    acc.ill0Unweighted = float4(0.0f);
    acc.ill1Count = float4(0.0f);
    acc.ill1Weighted = float4(0.0f);
    acc.ill1Unweighted = float4(0.0f);
    acc.ill2Count = float4(0.0f);
    acc.ill2Weighted = float4(0.0f);
    acc.ill2Unweighted = float4(0.0f);
    return acc;
}

inline LightAnalysisResult filmEmptyLightAnalysisResult() {
    LightAnalysisResult r;
    r.lumaStats = float4(0.0f);
    r.luminance = float4(0.0f);
    r.fractions = float4(0.0f);
    r.zoneWeightsA = float4(0.0f);
    r.zoneWeightsB = float4(0.0f);
    r.zoneCentersA = float4(0.0f);
    r.zoneCentersB = float4(0.0f);
    r.illuminantRGB = float4(0.0f);
    return r;
}

// Saturation-weighted gray-world weight for one candidate illuminant sample.
inline float filmIlluminantWeight(float3 s) {
    float maxC = filmMax3(s);
    float minC = filmMin3(s);
    float satRatio = (maxC + 1e-6f) / (minC + 1e-6f);
    float q = (satRatio - 1.0f) / 0.8f;
    return exp(-(q * q));
}

// --- PCG hash + Box-Muller Gaussian (deterministic grain PRNG) --------------
inline uint filmPCGHash(uint value) {
    uint state = value * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

inline float filmUnitFromHash(uint h) {
    // (h >> 8) is in [0, 2^24-1]; +0.5 keeps u1 strictly positive for Box-Muller.
    return (float(h >> 8u) + 0.5f) * (1.0f / 16777216.0f);
}

inline float filmGaussianFromHash(uint seed, uint x, uint y, uint channel) {
    uint base = seed ^ (x * 0x9E3779B9u) ^ (y * 0x85EBCA6Bu) ^ (channel * 0xC2B2AE35u);
    uint h1 = filmPCGHash(base ^ 0xA511E9B3u);
    uint h2 = filmPCGHash(base ^ 0x63D83595u);
    float u1 = filmUnitFromHash(h1);
    float u2 = filmUnitFromHash(h2);
    float r = sqrt(-2.0f * log(u1));
    return r * cos(6.283185307179586f * u2);
}

#endif // FILM_COMMON_H
