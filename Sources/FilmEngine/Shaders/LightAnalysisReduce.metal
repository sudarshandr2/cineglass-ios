#include "FilmCommon.h"

// ===========================================================================
// Film V2 — Step 2: Light Analysis GPU parallel reduction.
//
// Mirrors ref_film_v2.analyze_light():
//   * EV100, adapting luminance L_A, log-average key, key stops
//   * backlight / high-key / specular pixel ratios
//   * 7-class luminance zone weights
//   * saturation-weighted gray-world scene illuminant chromaticity (x_s, y_s)
//     with the same primary / fallback / all-pixel cascade.
//
// 1D reduction kernels use a bounded number of threads (ReductionParams) with a
// deterministic per-thread accumulator and a single-thread finalize pass, so no
// floating-point atomics are required. Median luma is found with exact 4-pass
// 8-bit radix selection over positive IEEE-754 float bit patterns.
// ===========================================================================

kernel void lightAnalysisPixelKernel(
    texture2d<float, access::read> input [[texture(0)]],
    device float* lumaOut [[buffer(0)]],
    device LightAnalysisAccum* partials [[buffer(1)]],
    constant LightAnalysisConfig& cfg [[buffer(2)]],
    constant ReductionParams& rp [[buffer(3)]],
    uint gid [[thread_position_in_grid]])
{
    uint totalThreads = rp.info.x;
    if (gid >= totalThreads) {
        return;
    }
    uint width = input.get_width();
    uint height = input.get_height();
    uint pixelCount = width * height;

    LightAnalysisAccum acc = filmEmptyLightAnalysisAccum();

    for (uint idx = gid; idx < pixelCount; idx += totalThreads) {
        uint x = idx % width;
        uint y = idx / width;
        float3 rgb = max(input.read(uint2(x, y)).rgb, float3(0.0f));
        float luma = filmLuma(rgb);
        lumaOut[idx] = luma;

        acc.basic.x += luma;
        acc.basic.y += log(max(luma, cfg.scale.z));
        acc.basic.z += 1.0f;
        if (luma > 0.45f) {
            acc.basic.w += 1.0f;
        }
        if (luma > 1.0f) {
            acc.extra.x += 1.0f;
        }

        float stops = log2(max(luma, cfg.scale.z) / cfg.scale.x);
        // np.digitize(stops, boundaries, right=False): count boundaries <= stops.
        uint zone = 0u;
        if (stops >= cfg.boundariesA.x) { zone += 1u; }
        if (stops >= cfg.boundariesA.y) { zone += 1u; }
        if (stops >= cfg.boundariesA.z) { zone += 1u; }
        if (stops >= cfg.boundariesA.w) { zone += 1u; }
        if (stops >= cfg.boundariesB.x) { zone += 1u; }
        if (stops >= cfg.boundariesB.y) { zone += 1u; }
        if (zone > 6u) { zone = 6u; }

        if (zone == 0u) {
            acc.zonesA.x += 1.0f;
        } else if (zone == 1u) {
            acc.zonesA.y += 1.0f;
        } else if (zone == 2u) {
            acc.zonesA.z += 1.0f;
        } else if (zone == 3u) {
            acc.zonesA.w += 1.0f;
        } else if (zone == 4u) {
            acc.extra.y += 1.0f;
        } else if (zone == 5u) {
            acc.extra.z += 1.0f;
        } else {
            acc.extra.w += 1.0f;
        }

        // Illuminant set 0 (primary): unclipped diffuse pixels, 0.04 < luma < 0.95.
        if (luma > 0.04f && luma < 0.95f) {
            float w = filmIlluminantWeight(rgb);
            acc.ill0Count.x += 1.0f;
            acc.ill0Weighted.xyz += rgb * w;
            acc.ill0Weighted.w += w;
            acc.ill0Unweighted.xyz += rgb;
        }
        // Illuminant set 1 (fallback): 1e-4 < luma < 1.5.
        if (luma > 1e-4f && luma < 1.5f) {
            float w = filmIlluminantWeight(rgb);
            acc.ill1Count.x += 1.0f;
            acc.ill1Weighted.xyz += rgb * w;
            acc.ill1Weighted.w += w;
            acc.ill1Unweighted.xyz += rgb;
        }
        // Illuminant set 2 (final fallback): all pixels.
        {
            float w = filmIlluminantWeight(rgb);
            acc.ill2Count.x += 1.0f;
            acc.ill2Weighted.xyz += rgb * w;
            acc.ill2Weighted.w += w;
            acc.ill2Unweighted.xyz += rgb;
        }
    }

    partials[gid] = acc;
}

// Radix-select counting pass: counts the 8-bit digit at `shift` for the lower and upper
// median order statistics among keys matching the resolved prefix.
kernel void lightAnalysisRadixCountKernel(
    device const float* lumaIn [[buffer(0)]],
    device atomic_uint* countsLo [[buffer(1)]],
    device atomic_uint* countsHi [[buffer(2)]],
    constant RadixSelectParams& rp [[buffer(3)]],
    uint gid [[thread_position_in_grid]])
{
    uint totalThreads = rp.grid.x;
    uint pixelCount = rp.grid.y;
    if (gid >= totalThreads) {
        return;
    }
    uint prefixLo = rp.state.x;
    uint prefixHi = rp.state.y;
    uint shift = rp.state.z;
    uint mask = rp.state.w;

    for (uint idx = gid; idx < pixelCount; idx += totalThreads) {
        uint key = as_type<uint>(lumaIn[idx]);
        if ((key & mask) == prefixLo) {
            uint bin = (key >> shift) & 0xFFu;
            atomic_fetch_add_explicit(&countsLo[bin], 1u, memory_order_relaxed);
        }
        if ((key & mask) == prefixHi) {
            uint bin = (key >> shift) & 0xFFu;
            atomic_fetch_add_explicit(&countsHi[bin], 1u, memory_order_relaxed);
        }
    }
}

kernel void lightAnalysisBacklightKernel(
    device const float* lumaIn [[buffer(0)]],
    device float* backlightPartials [[buffer(1)]],
    constant MedianParams& mp [[buffer(2)]],
    constant ReductionParams& rp [[buffer(3)]],
    uint gid [[thread_position_in_grid]])
{
    uint totalThreads = rp.info.x;
    uint pixelCount = rp.info.y;
    if (gid >= totalThreads) {
        return;
    }
    float threshold = 4.0f * (mp.median.x + 1e-4f);
    float localCount = 0.0f;
    for (uint idx = gid; idx < pixelCount; idx += totalThreads) {
        float luma = lumaIn[idx];
        if (luma > threshold && luma > 0.25f) {
            localCount += 1.0f;
        }
    }
    backlightPartials[gid] = localCount;
}

kernel void lightAnalysisFinalizeKernel(
    device const LightAnalysisAccum* partials [[buffer(0)]],
    device const float* backlightPartials [[buffer(1)]],
    device LightAnalysisResult* resultOut [[buffer(2)]],
    constant LightAnalysisConfig& cfg [[buffer(3)]],
    constant ReductionParams& rp [[buffer(4)]])
{
    uint totalThreads = rp.info.x;

    LightAnalysisAccum t = filmEmptyLightAnalysisAccum();
    for (uint i = 0; i < totalThreads; ++i) {
        const LightAnalysisAccum a = partials[i];
        t.basic += a.basic;
        t.extra += a.extra;
        t.zonesA += a.zonesA;
        t.ill0Count += a.ill0Count;
        t.ill0Weighted += a.ill0Weighted;
        t.ill0Unweighted += a.ill0Unweighted;
        t.ill1Count += a.ill1Count;
        t.ill1Weighted += a.ill1Weighted;
        t.ill1Unweighted += a.ill1Unweighted;
        t.ill2Count += a.ill2Count;
        t.ill2Weighted += a.ill2Weighted;
        t.ill2Unweighted += a.ill2Unweighted;
    }

    float count = max(t.basic.z, 1.0f);
    float meanLuma = t.basic.x / count;
    float logAverageKey = exp(t.basic.y / count);
    float keyStops = log2(max(logAverageKey, 1e-6f) / cfg.scale.x);
    float adaptingLuminance = max(logAverageKey * cfg.scale.y, 1e-4f);
    float ev100 = log2(adaptingLuminance * 100.0f / 12.5f);
    float highKeyFraction = t.basic.w / count;
    float specularFraction = t.extra.x / count;

    float zoneDenom = max(count, 1.0f);
    float4 zoneWeightsA = float4(t.zonesA.x, t.zonesA.y, t.zonesA.z, t.zonesA.w) / zoneDenom;
    float3 zoneWeightsB = float3(t.extra.y, t.extra.z, t.extra.w) / zoneDenom;

    float backlightCount = 0.0f;
    for (uint i = 0; i < totalThreads; ++i) {
        backlightCount += backlightPartials[i];
    }
    float backlightFraction = backlightCount / count;
    float medianLuma = cfg.medianAndCount.x;

    // Illuminant cascade: primary -> fallback -> all pixels.
    float selCount = t.ill0Count.x;
    float selWeightSum = t.ill0Weighted.w;
    float3 selWeighted = t.ill0Weighted.xyz;
    float3 selUnweighted = t.ill0Unweighted.xyz;
    if (selCount < 8.0f) {
        selCount = t.ill1Count.x;
        selWeightSum = t.ill1Weighted.w;
        selWeighted = t.ill1Weighted.xyz;
        selUnweighted = t.ill1Unweighted.xyz;
    }
    if (selCount < 1.0f) {
        selCount = t.ill2Count.x;
        selWeightSum = t.ill2Weighted.w;
        selWeighted = t.ill2Weighted.xyz;
        selUnweighted = t.ill2Unweighted.xyz;
    }

    float3 illumEst;
    if (selWeightSum < 8.0f) {
        illumEst = selUnweighted / max(selCount, 1e-9f);
    } else {
        illumEst = selWeighted / max(selWeightSum, 1e-9f);
    }
    float3 meanRGB = max(illumEst, float3(1e-6f));
    float3 xyz = filmSRGBToXYZ(meanRGB);
    float xyzSum = max(xyz.x + xyz.y + xyz.z, 1e-9f);
    float2 xy = float2(xyz.x / xyzSum, xyz.y / xyzSum);
    xy = clamp(xy, float2(0.22f, 0.24f), float2(0.45f, 0.44f));
    float kelvin = filmEstimateCCTFromXY(xy);
    float3 illumRGB = meanRGB / max(meanRGB.y, 1e-6f);

    LightAnalysisResult r = filmEmptyLightAnalysisResult();
    r.lumaStats = float4(meanLuma, medianLuma, logAverageKey, keyStops);
    r.luminance = float4(adaptingLuminance, ev100, backlightFraction, highKeyFraction);
    r.fractions = float4(specularFraction, xy.x, xy.y, kelvin);
    r.zoneWeightsA = zoneWeightsA;
    r.zoneWeightsB = float4(zoneWeightsB, 0.0f);
    r.zoneCentersA = cfg.centersA;
    r.zoneCentersB = cfg.centersB;
    r.illuminantRGB = float4(illumRGB, 0.0f);
    resultOut[0] = r;
}
