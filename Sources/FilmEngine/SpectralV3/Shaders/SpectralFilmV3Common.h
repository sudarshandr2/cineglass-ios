#ifndef SPECTRAL_FILM_V3_COMMON_H
#define SPECTRAL_FILM_V3_COMMON_H

#include <metal_stdlib>
using namespace metal;

// ===========================================================================
// CineGlass Spectral Film Engine — shared uniform ABI + inline helpers for V3
// and V4. Mirrored byte-for-byte by SpectralFilmV3Types.swift and the NumPy
// reference in Tests/PythonReference/test_spectral_v3.py.
// ===========================================================================

// --- Shared uniform ABI (416 bytes, 16-byte aligned; mirror in Swift) -------
// Stage 10E 3D color science: the first 14 fields keep their Stage 10A offsets
// (0..208); the 12 appended fields (224..400) carry the row-normalized spectral
// sensitization matrix, process type, 6-sector OKLab hue shaping, saturation-by-
// tone envelope and split-toning.
struct SpectralV3Uniforms {
    uint4 dimensions;    // x=width, y=height, z=grain seed, w=flags (bit0 mono, bit1 grain)
    float4 exposure;     // x=evOffset, y=channelCrosstalk, z=log10(midGray), w=layerSpeedLogE
    float4 negCurve;     // x=gamma, y=toeWidth, z=toeKnee, w=shoulderKnee
    float4 negRange;     // x=dMin, y=dMax, z=shoulderSoftness, w=reserved
    float4 couplerRow0;  // xyz=row0, w=couplerStrength
    float4 couplerRow1;  // xyz=row1
    float4 couplerRow2;  // xyz=row2
    float4 printTone;    // x=filterWarmth, y=filterTint, z=printGamma, w=printMidTone fraction
    float4 printRange;   // x=printDMin, y=printDMax, z=paperBlack, w=fadeLift
    float4 printLook;    // x=saturation, y/z/w=inputBalanceRGB film balance gain (1 = identity)
    float4 halation;     // x=threshold, y=strength, z=wideSigmaPx, w=coreSigmaPx
    float4 halationTint; // xyz=tint, w=reserved
    float4 grain;        // x=sigma, y=scale, z=dyeCloudSize, w=reserved
    float4 display;      // x=highlightDesatStart, y=highlightDesatStrength, z=whitePoint
    float4 specMatrixRow0; // xyz=row-normalized spectral row 0 (mono: channel weights summing to 1)
    float4 specMatrixRow1; // xyz=row-normalized spectral row 1
    float4 specMatrixRow2; // xyz=row-normalized spectral row 2
    uint4 process;       // x=processType (0 ecn2Print, 1 c41Negative, 2 e6Slide, 3 bwSilver)
    float4 hueShiftA;    // x=Red, y=Yellow, z=Green, w=Cyan hue shift (radians)
    float4 hueShiftB;    // x=Blue, y=Magenta hue shift (radians)
    float4 hueSatA;      // x=Red, y=Yellow, z=Green, w=Cyan hue saturation multipliers
    float4 hueSatB;      // x=Blue, y=Magenta hue saturation multipliers
    float4 satTone;      // x=satShadow, y=satMid, z=satHighlight, w=reserved
    float4 shadowTintAB; // xy=OKLab a/b shadow split-tone tint
    float4 midTintAB;    // xy=OKLab a/b midtone split-tone tint
    float4 highTintAB;   // xy=OKLab a/b highlight split-tone tint
};

// --- Blur uniform ABI (32 bytes, 16-byte aligned) ---------------------------
struct SpectralV3BlurUniforms {
    uint4 geometry;     // x=width, y=height, z=radius(px), w=axis (0=H, 1=V)
    float4 params;      // x=sigma(px), y/z/w=reserved
};

inline float v3Sanitize(float x) {
    if (isnan(x)) {
        return 0.0f;
    }
    if (isinf(x)) {
        return x > 0.0f ? 65504.0f : 0.0f;
    }
    return clamp(x, -65504.0f, 65504.0f);
}

inline float3 v3Sanitize3(float3 v) {
    return float3(v3Sanitize(v.r), v3Sanitize(v.g), v3Sanitize(v.b));
}

inline float3 v3ClampFinite01(float3 v) {
    float3 s = v3Sanitize3(v);
    return clamp(s, float3(0.0f), float3(1.0f));
}

inline float v3Luma(float3 rgb) {
    return dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
}

inline float v3Smoothstep(float edge0, float edge1, float x) {
    float t = clamp((x - edge0) / max(edge1 - edge0, 1e-6f), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

inline float v3SRGBOETF(float x) {
    float c = clamp(x, 0.0f, 1.0f);
    if (c <= 0.0031308f) {
        return 12.92f * c;
    }
    return 1.055f * pow(c, 1.0f / 2.4f) - 0.055f;
}

// --- Deterministic PCG / Box-Muller / value-noise helpers -------------------

inline uint v3PCGHash(uint value) {
    uint state = value * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

inline float v3UnitFromHash(uint h) {
    return (float(h >> 8u) + 0.5f) * (1.0f / 16777216.0f);
}

inline float v3Gaussian(uint seed, uint x, uint y, uint channel) {
    uint base = seed ^ (x * 0x9E3779B9u) ^ (y * 0x85EBCA6Bu) ^ (channel * 0xC2B2AE35u);
    uint h1 = v3PCGHash(base ^ 0xA511E9B3u);
    uint h2 = v3PCGHash(base ^ 0x63D83595u);
    float u1 = v3UnitFromHash(h1);
    float u2 = v3UnitFromHash(h2);
    float r = sqrt(-2.0f * log(max(u1, 1e-7f)));
    return r * cos(6.283185307179586f * u2);
}

// Bilinear value noise with variance-preserving normalization (unit variance at any cell size).
inline float v3CloudNoise(uint seed, float fx, float fy, uint channel) {
    float ix = floor(fx);
    float iy = floor(fy);
    float tx = fx - ix;
    float ty = fy - iy;
    float sx = tx * tx * (3.0f - 2.0f * tx);
    float sy = ty * ty * (3.0f - 2.0f * ty);
    uint x0 = uint(max(ix, 0.0f));
    uint y0 = uint(max(iy, 0.0f));
    float n00 = v3Gaussian(seed, x0, y0, channel);
    float n10 = v3Gaussian(seed, x0 + 1u, y0, channel);
    float n01 = v3Gaussian(seed, x0, y0 + 1u, channel);
    float n11 = v3Gaussian(seed, x0 + 1u, y0 + 1u, channel);
    float wx0 = 1.0f - sx;
    float wx1 = sx;
    float wy0 = 1.0f - sy;
    float wy1 = sy;
    float nx0 = n00 * wx0 + n10 * wx1;
    float nx1 = n01 * wx0 + n11 * wx1;
    float value = nx0 * wy0 + nx1 * wy1;
    float norm = sqrt((wx0 * wx0 + wx1 * wx1) * (wy0 * wy0 + wy1 * wy1));
    return value / max(norm, 1e-6f);
}


// ===========================================================================
// Stage 10E — Exact Björn Ottosson OKLab forward/inverse helpers + 6-sector
// hue shaping / gamut-safe compression (mirrored 1:1 by test_spectral_v3.py).
// ===========================================================================

inline float v3Cbrt(float x) {
    if (x == 0.0f) {
        return 0.0f;
    }
    return copysign(pow(abs(x), 1.0f / 3.0f), x);
}

inline float3 v3LinearSRGBToOKLab(float3 c) {
    float3 rgb = max(c, float3(0.0f));
    float l = 0.4122214708f * rgb.r + 0.5363325363f * rgb.g + 0.0514459929f * rgb.b;
    float m = 0.2119034982f * rgb.r + 0.6806995451f * rgb.g + 0.1073969566f * rgb.b;
    float s = 0.0883024619f * rgb.r + 0.2817188376f * rgb.g + 0.6299787005f * rgb.b;
    float l_ = v3Cbrt(l);
    float m_ = v3Cbrt(m);
    float s_ = v3Cbrt(s);
    return float3(
        0.2104542553f * l_ + 0.7936177850f * m_ - 0.0040720468f * s_,
        1.9779984951f * l_ - 2.4285922050f * m_ + 0.4505937099f * s_,
        0.0259040371f * l_ + 0.7827717662f * m_ - 0.8086757660f * s_
    );
}

inline float3 v3OKLabToLinearSRGB(float3 lab) {
    float l_ = lab.x + 0.3963377774f * lab.y + 0.2158037573f * lab.z;
    float m_ = lab.x - 0.1055613458f * lab.y - 0.0638541728f * lab.z;
    float s_ = lab.x - 0.0894841775f * lab.y - 1.2914855480f * lab.z;
    float l = l_ * l_ * l_;
    float m = m_ * m_ * m_;
    float s = s_ * s_ * s_;
    return float3(
        4.0767416621f * l - 3.3077115913f * m + 0.2309699292f * s,
        -1.2684380046f * l + 2.6097574011f * m - 0.3413193965f * s,
        -0.0041960863f * l - 0.7034186147f * m + 1.7076147010f * s
    );
}

inline bool v3InGamut(float3 rgb) {
    return rgb.x >= 0.0f && rgb.y >= 0.0f && rgb.z >= 0.0f
        && rgb.x <= 1.0f && rgb.y <= 1.0f && rgb.z <= 1.0f;
}

// Smooth out-of-gamut chroma compression at constant OKLab L: in-gamut pixels return
// unchanged; out-of-gamut pixels binary-search the largest in-gamut chroma scale in 8 steps.
inline float3 v3GamutSafeOKLabToLinear(float3 lab) {
    float3 rgb = v3OKLabToLinearSRGB(lab);
    if (v3InGamut(rgb)) {
        return rgb;
    }
    float lo = 0.0f;
    float hi = 1.0f;
    float3 best = v3OKLabToLinearSRGB(float3(lab.x, 0.0f, 0.0f));
    for (int i = 0; i < 8; ++i) {
        float mid = 0.5f * (lo + hi);
        float3 cand = v3OKLabToLinearSRGB(float3(lab.x, lab.y * mid, lab.z * mid));
        if (v3InGamut(cand)) {
            lo = mid;
            best = cand;
        } else {
            hi = mid;
        }
    }
    return clamp(best, float3(0.0f), float3(1.0f));
}

inline float v3Smootherstep01(float t) {
    float c = clamp(t, 0.0f, 1.0f);
    return c * c * c * (c * (c * 6.0f - 15.0f) + 10.0f);
}

inline float v3HueValue(uint idx, float4 a, float4 b) {
    switch (idx) {
        case 0u: return a.x;
        case 1u: return a.y;
        case 2u: return a.z;
        case 3u: return a.w;
        case 4u: return b.x;
        default: return b.y;
    }
}

// Canonical 6 OKLab hue anchors (radians): Red, Yellow, Green, Cyan, Blue, Magenta.
// Adjacent anchors are blended with a C2 smootherstep; weights sum strictly to 1.0.
inline float2 v3HueShiftAndSat(
    float h,
    float4 shiftA,
    float4 shiftB,
    float4 satA,
    float4 satB
) {
    const float a0 = 0.51f;
    const float a1 = 1.92f;
    const float a2 = 2.48f;
    const float a3 = 3.40f;
    const float a4 = 4.61f;
    const float a5 = 5.75f;
    const float twoPi = 6.283185307179586f;
    uint i0;
    uint i1;
    float t;
    if (h < a0) {
        i0 = 5u; i1 = 0u; t = (h + twoPi - a5) / (a0 + twoPi - a5);
    } else if (h < a1) {
        i0 = 0u; i1 = 1u; t = (h - a0) / (a1 - a0);
    } else if (h < a2) {
        i0 = 1u; i1 = 2u; t = (h - a1) / (a2 - a1);
    } else if (h < a3) {
        i0 = 2u; i1 = 3u; t = (h - a2) / (a3 - a2);
    } else if (h < a4) {
        i0 = 3u; i1 = 4u; t = (h - a3) / (a4 - a3);
    } else if (h < a5) {
        i0 = 4u; i1 = 5u; t = (h - a4) / (a5 - a4);
    } else {
        i0 = 5u; i1 = 0u; t = (h - a5) / (a0 + twoPi - a5);
    }
    float w1 = v3Smootherstep01(t);
    float w0 = 1.0f - w1;
    float dh = w0 * v3HueValue(i0, shiftA, shiftB) + w1 * v3HueValue(i1, shiftA, shiftB);
    float hs = w0 * v3HueValue(i0, satA, satB) + w1 * v3HueValue(i1, satA, satB);
    return float2(dh, hs);
}

#endif // SPECTRAL_FILM_V3_COMMON_H
