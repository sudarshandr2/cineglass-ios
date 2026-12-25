#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Optical Stages 13 & 14 — mip pyramid bases + discontinuity-only
// 4-layer foreground occlusion split.
//
// Mirrors Tests/PythonReference/ref_optical_23.py:
//   Stage 13: build_mip_pyramid — successive 2x2 box reductions with edge
//     replication (used by wide-radius PSF gathers to prevent aliasing).
//   Stage 14: partition_foreground_layers — |grad CoC| > jump threshold weights
//     a log-spaced histogram of foreground |CoC| magnitudes; peaks merged when
//     closer than 25% in log-space, capped at 4 layers (L0 far -> L3 near),
//     assigned by nearest center in log-space and cleaned with a 3x3 median.
//
// Kernel list:
//   mipDownsampleKernel       — Stage 13 2x2 box mip reduction (edge padding).
//   layerStatsHistogramKernel — Stage 14 unweighted log histogram of fg |CoC|.
//   layerWeightedHistogramKernel — jump-weighted histogram over [s_min, s_max].
//   layerAssignKernel         — nearest-center (log space) raw layer assignment.
//   layerMedianKernel         — 3x3 foreground median cleanup.
//   layerCountKernel          — per-layer pixel counts (atomic).
//   layerRemapKernel          — drop tiny layers + re-index contiguous far->near.
//
// Uniform layout notes:
//   u.extra  = (maxLayers, width, height, reserved)
//   u.flags  = bit0 median cleanup enable, bit1 remap pass
// ===========================================================================

// ---------------------------------------------------------------------------
// Stage 13: 2x2 box mip reduction with edge-replicated padding
// ---------------------------------------------------------------------------

kernel void mipDownsampleKernel(
    texture2d<float, access::read> src [[texture(0)]],
    constant BlurUniforms& u [[buffer(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint dstW = u.image.x;
    uint dstH = u.image.y;
    if (gid.x >= dstW || gid.y >= dstH) {
        return;
    }
    int srcW = int(src.get_width());
    int srcH = int(src.get_height());
    float4 sum = float4(0.0f, 0.0f, 0.0f, 0.0f);
    for (int dy = 0; dy < 2; ++dy) {
        int sy = min(int(gid.y) * 2 + dy, srcH - 1);
        for (int dx = 0; dx < 2; ++dx) {
            int sx = min(int(gid.x) * 2 + dx, srcW - 1);
            sum += src.read(uint2(uint(sx), uint(sy)));
        }
    }
    dst.write(sum * 0.25f, gid);
}

// ---------------------------------------------------------------------------
// Stage 14 helpers
// ---------------------------------------------------------------------------

static inline float occLayerCenterMagnitude(constant OcclusionLayerUniforms& u, int k) {
    float signedCenter;
    if (k == 0) {
        signedCenter = u.layerCenterCoC.x;
    } else if (k == 1) {
        signedCenter = u.layerCenterCoC.y;
    } else if (k == 2) {
        signedCenter = u.layerCenterCoC.z;
    } else {
        signedCenter = u.layerCenterCoC.w;
    }
    return max(-signedCenter, 1e-6f);
}

static inline uint occRemapValue(constant OcclusionLayerUniforms& u, uint raw) {
    if (raw == 0u) {
        return u.remap.x;
    } else if (raw == 1u) {
        return u.remap.y;
    } else if (raw == 2u) {
        return u.remap.z;
    } else if (raw == 3u) {
        return u.remap.w;
    }
    return 0xFFFFFFFFu;
}

// ---------------------------------------------------------------------------
// Stage 14a: unweighted log histogram of foreground |CoC| (256 bins)
// ---------------------------------------------------------------------------

kernel void layerStatsHistogramKernel(
    texture2d<float, access::read> cocTexture [[texture(0)]],
    constant OcclusionLayerUniforms& u [[buffer(0)]],
    device atomic_uint* valueHistogram [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint widthPx = u.extra.y;
    uint heightPx = u.extra.z;
    if (gid.x >= widthPx || gid.y >= heightPx) {
        return;
    }
    float coc = cocTexture.read(gid).r;
    float bgThreshold = u.options.x;
    if (!(coc < -bgThreshold)) {
        return;
    }
    float s = -coc;
    float sMax = max(u.options.w, bgThreshold * 1.001f);
    float bins = float(max(u.histBins, 1u));
    float t = log(max(s, bgThreshold) / bgThreshold) / log(sMax / bgThreshold);
    int bin = int(floor(clamp(t, 0.0f, 0.9999f) * bins));
    if (bin < 0) {
        bin = 0;
    }
    if (bin >= int(u.histBins)) {
        bin = int(u.histBins) - 1;
    }
    atomic_fetch_add_explicit(valueHistogram + bin, 1u, memory_order_relaxed);
}

// ---------------------------------------------------------------------------
// Stage 14b: jump-weighted histogram over [s_min, s_max] (48 bins)
// ---------------------------------------------------------------------------

kernel void layerWeightedHistogramKernel(
    texture2d<float, access::read> cocTexture [[texture(0)]],
    constant OcclusionLayerUniforms& u [[buffer(0)]],
    device atomic_uint* weightedHistogram [[buffer(1)]],
    device atomic_uint* countHistogram [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint widthPx = u.extra.y;
    uint heightPx = u.extra.z;
    if (gid.x >= widthPx || gid.y >= heightPx) {
        return;
    }
    float coc = cocTexture.read(gid).r;
    float bgThreshold = u.options.x;
    if (!(coc < -bgThreshold)) {
        return;
    }
    int w = int(widthPx);
    int h = int(heightPx);
    int x = int(gid.x);
    int y = int(gid.y);
    float left = cocTexture.read(uint2(uint(max(x - 1, 0)), gid.y)).r;
    float right = cocTexture.read(uint2(uint(min(x + 1, w - 1)), gid.y)).r;
    float up = cocTexture.read(uint2(gid.x, uint(max(y - 1, 0)))).r;
    float down = cocTexture.read(uint2(gid.x, uint(min(y + 1, h - 1)))).r;
    float gx = 0.5f * (right - left);
    float gy = 0.5f * (down - up);
    float gradMag = sqrt(gx * gx + gy * gy);
    bool jump = gradMag > u.options.y;
    uint weight = jump ? 5u : 1u;
    float s = -coc;
    float sMin = max(u.layerMinCoC.x, bgThreshold);
    float sMax = max(u.layerMaxCoC.x, sMin * 1.001f);
    float bins = float(max(u.histBins, 1u));
    float t = log(max(s, 1e-6f) / sMin) / log((sMax * 1.001f) / sMin);
    int bin = int(floor(clamp(t, 0.0f, 0.9999f) * bins));
    if (bin < 0) {
        bin = 0;
    }
    if (bin >= int(u.histBins)) {
        bin = int(u.histBins) - 1;
    }
    atomic_fetch_add_explicit(weightedHistogram + bin, weight, memory_order_relaxed);
    atomic_fetch_add_explicit(countHistogram + bin, 1u, memory_order_relaxed);
}

// ---------------------------------------------------------------------------
// Stage 14c: assign foreground pixels to the nearest center in log space
// ---------------------------------------------------------------------------

kernel void layerAssignKernel(
    texture2d<float, access::read> cocTexture [[texture(0)]],
    constant OcclusionLayerUniforms& u [[buffer(0)]],
    texture2d<uint, access::write> rawLayerIndex [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint widthPx = u.extra.y;
    uint heightPx = u.extra.z;
    if (gid.x >= widthPx || gid.y >= heightPx) {
        return;
    }
    float coc = cocTexture.read(gid).r;
    int count = int(u.layerCount);
    if (!(coc < -u.options.x) || count <= 0) {
        rawLayerIndex.write(uint4(255u, 0u, 0u, 0u), gid);
        return;
    }
    float logS = log(max(-coc, 1e-6f));
    int best = 0;
    float bestDist = 3.4e38f;
    for (int k = 0; k < count; ++k) {
        float center = occLayerCenterMagnitude(u, k);
        float d = fabs(logS - log(center));
        if (d < bestDist) {
            bestDist = d;
            best = k;
        }
    }
    rawLayerIndex.write(uint4(uint(best), 0u, 0u, 0u), gid);
}

// ---------------------------------------------------------------------------
// Stage 14d: 3x3 foreground median cleanup
// ---------------------------------------------------------------------------

kernel void layerMedianKernel(
    texture2d<uint, access::read> rawLayerIndex [[texture(0)]],
    constant OcclusionLayerUniforms& u [[buffer(0)]],
    texture2d<uint, access::write> medianLayerIndex [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint widthPx = u.extra.y;
    uint heightPx = u.extra.z;
    if (gid.x >= widthPx || gid.y >= heightPx) {
        return;
    }
    uint centerValue = rawLayerIndex.read(gid).r;
    if (centerValue >= 4u) {
        medianLayerIndex.write(uint4(255u, 0u, 0u, 0u), gid);
        return;
    }
    int w = int(widthPx);
    int h = int(heightPx);
    int x = int(gid.x);
    int y = int(gid.y);
    uint values[9];
    int n = 0;
    for (int dy = -1; dy <= 1; ++dy) {
        int sy = min(max(y + dy, 0), h - 1);
        for (int dx = -1; dx <= 1; ++dx) {
            int sx = min(max(x + dx, 0), w - 1);
            uint v = rawLayerIndex.read(uint2(uint(sx), uint(sy))).r;
            values[n] = (v >= 4u) ? 0u : v;
            n += 1;
        }
    }
    for (int i = 1; i < 9; ++i) {
        uint key = values[i];
        int j = i - 1;
        while (j >= 0 && values[j] > key) {
            values[j + 1] = values[j];
            j -= 1;
        }
        values[j + 1] = key;
    }
    medianLayerIndex.write(uint4(values[4], 0u, 0u, 0u), gid);
}

// ---------------------------------------------------------------------------
// Stage 14e: per-layer counts
// ---------------------------------------------------------------------------

kernel void layerFillIndexKernel(
    constant uint4& info [[buffer(0)]],
    texture2d<uint, access::write> dst [[texture(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= info.x || gid.y >= info.y) {
        return;
    }
    dst.write(uint4(info.z, 0u, 0u, 0u), gid);
}

kernel void layerCountKernel(
    texture2d<uint, access::read> layerIndexTexture [[texture(0)]],
    constant OcclusionLayerUniforms& u [[buffer(0)]],
    device atomic_uint* counts [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint widthPx = u.extra.y;
    uint heightPx = u.extra.z;
    if (gid.x >= widthPx || gid.y >= heightPx) {
        return;
    }
    uint value = layerIndexTexture.read(gid).r;
    if (value < 4u) {
        atomic_fetch_add_explicit(counts + value, 1u, memory_order_relaxed);
    }
}

// ---------------------------------------------------------------------------
// Stage 14f: drop negligible layers, re-index contiguous far -> near
// ---------------------------------------------------------------------------

kernel void layerRemapKernel(
    texture2d<float, access::read> cocTexture [[texture(0)]],
    texture2d<uint, access::read> rawLayerIndex [[texture(1)]],
    constant OcclusionLayerUniforms& u [[buffer(0)]],
    texture2d<uint, access::write> finalLayerIndex [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint widthPx = u.extra.y;
    uint heightPx = u.extra.z;
    if (gid.x >= widthPx || gid.y >= heightPx) {
        return;
    }
    float coc = cocTexture.read(gid).r;
    if (!(coc < -u.options.x)) {
        finalLayerIndex.write(uint4(255u, 0u, 0u, 0u), gid);
        return;
    }
    uint raw = rawLayerIndex.read(gid).r;
    if (raw < 4u) {
        uint mapped = occRemapValue(u, raw);
        if (mapped != 0xFFFFFFFFu) {
            finalLayerIndex.write(uint4(mapped, 0u, 0u, 0u), gid);
            return;
        }
    }
    // Leftover pixels from dropped layers go to the nearest kept center.
    int count = int(u.layerCount);
    if (count <= 0) {
        finalLayerIndex.write(uint4(255u, 0u, 0u, 0u), gid);
        return;
    }
    float logS = log(max(-coc, 1e-6f));
    int best = 0;
    float bestDist = 3.4e38f;
    for (int k = 0; k < count; ++k) {
        float center = occLayerCenterMagnitude(u, k);
        float d = fabs(logS - log(center));
        if (d < bestDist) {
            bestDist = d;
            best = k;
        }
    }
    finalLayerIndex.write(uint4(uint(best), 0u, 0u, 0u), gid);
}
