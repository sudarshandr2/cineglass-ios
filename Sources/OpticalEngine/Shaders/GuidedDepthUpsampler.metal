#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Optical Guided Depth Upsampler (pre-Stage 6, before Signed CoC)
//
// Refines a lower-resolution Depth Pro 2 metric depth map against the
// full-resolution scene-linear RGB guide so bokeh edges snap onto thin stems,
// stray hair and high-contrast silhouettes instead of bleeding through the
// coarse bilinear depth upsampling.
//
// Algorithm: fast joint-bilateral upsampling in coarse texel space (R = 2
// coarse texels around each full-resolution pixel). Each coarse texel's mapped
// full-resolution guide colour is pre-sampled once by
// `guidedDepthPrepareGuideKernel` (tone-encoded `c / (1 + c)`), then the main
// kernel weights every coarse depth candidate by
//   ws = exp(-|q - u|² / (2 σs²))          (coarse-cell spatial Gaussian)
//   wr = exp(-‖I(q) - I(p)‖² / (2 σr²))   (RGB edge-similarity Gaussian)
// A spatial-AND-range weighted mean cannot pull foreground depth across a
// sharp RGB boundary, so the output edge aligns with the guide within ~1 px
// while flat interiors average identical depths exactly (zero bias).
// `options.z` blends toward the plain bilinear baseline (0 = off, 1 = full).
//
// Kernel list:
//   guidedDepthPrepareGuideKernel — full-res guide → encoded coarse guide.
//   guidedDepthUpsampleKernel     — edge-aware coarse depth → full-res depth (m).
// ===========================================================================

inline float3 guidedEncodeColor(float3 color) {
    float3 values = max(color, float3(0.0f));
    return values / (float3(1.0f) + values);
}

inline float3 guidedBilinearGuideRead(
    texture2d<float, access::read> guide,
    float x,
    float y,
    uint width,
    uint height
) {
    float cx = clamp(x, 0.0f, float(max(int(width) - 1, 0)));
    float cy = clamp(y, 0.0f, float(max(int(height) - 1, 0)));
    int x0 = int(floor(cx));
    int y0 = int(floor(cy));
    int x1 = min(x0 + 1, int(width) - 1);
    int y1 = min(y0 + 1, int(height) - 1);
    float fx = cx - float(x0);
    float fy = cy - float(y0);
    float3 v00 = guide.read(uint2(uint(x0), uint(y0))).rgb;
    float3 v10 = guide.read(uint2(uint(x1), uint(y0))).rgb;
    float3 v01 = guide.read(uint2(uint(x0), uint(y1))).rgb;
    float3 v11 = guide.read(uint2(uint(x1), uint(y1))).rgb;
    float3 top = mix(v00, v10, fx);
    float3 bottom = mix(v01, v11, fx);
    return mix(top, bottom, fy);
}

inline float guidedBilinearDepthRead(
    texture2d<float, access::read> coarseDepth,
    float u,
    float v,
    uint coarseWidth,
    uint coarseHeight
) {
    int maxX = max(int(coarseWidth) - 1, 0);
    int maxY = max(int(coarseHeight) - 1, 0);
    float cx = clamp(u, 0.0f, float(maxX));
    float cy = clamp(v, 0.0f, float(maxY));
    int x0 = int(floor(cx));
    int y0 = int(floor(cy));
    int x1 = min(x0 + 1, maxX);
    int y1 = min(y0 + 1, maxY);
    float fx = cx - float(x0);
    float fy = cy - float(y0);
    float v00 = coarseDepth.read(uint2(uint(x0), uint(y0))).r;
    float v10 = coarseDepth.read(uint2(uint(x1), uint(y0))).r;
    float v01 = coarseDepth.read(uint2(uint(x0), uint(y1))).r;
    float v11 = coarseDepth.read(uint2(uint(x1), uint(y1))).r;
    float top = mix(v00, v10, fx);
    float bottom = mix(v01, v11, fx);
    float result = mix(top, bottom, fy);
    return (isnan(result) || isinf(result) || result <= 0.0f) ? 4.0f : result;
}

kernel void guidedDepthPrepareGuideKernel(
    texture2d<float, access::read> guide [[texture(0)]],
    texture2d<float, access::write> coarseGuide [[texture(1)]],
    constant GuidedDepthUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint fullW = u.image.x;
    uint fullH = u.image.y;
    uint coarseW = u.image.z;
    uint coarseH = u.image.w;
    if (fullW == 0u || fullH == 0u || coarseW == 0u || coarseH == 0u ||
        gid.x >= coarseW || gid.y >= coarseH) {
        return;
    }
    float fx = (float(gid.x) + 0.5f) * float(fullW) / float(coarseW) - 0.5f;
    float fy = (float(gid.y) + 0.5f) * float(fullH) / float(coarseH) - 0.5f;
    float3 color = guidedBilinearGuideRead(guide, fx, fy, fullW, fullH);
    float3 encoded = guidedEncodeColor(color);
    coarseGuide.write(float4(encoded, 1.0f), gid);
}

kernel void guidedDepthUpsampleKernel(
    texture2d<float, access::read> guide [[texture(0)]],
    texture2d<float, access::read> coarseGuide [[texture(1)]],
    texture2d<float, access::read> coarseDepth [[texture(2)]],
    texture2d<float, access::write> outDepth [[texture(3)]],
    constant GuidedDepthUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint fullW = u.image.x;
    uint fullH = u.image.y;
    uint coarseW = u.image.z;
    uint coarseH = u.image.w;
    if (fullW == 0u || fullH == 0u || gid.x >= fullW || gid.y >= fullH) {
        return;
    }
    if (coarseW == 0u || coarseH == 0u) {
        outDepth.write(float4(4.0f, 0.0f, 0.0f, 1.0f), gid);
        return;
    }

    // Coarse texel-index coordinate of this full-resolution pixel's center.
    float uu = (float(gid.x) + 0.5f) * float(coarseW) / float(fullW) - 0.5f;
    float vv = (float(gid.y) + 0.5f) * float(coarseH) / float(fullH) - 0.5f;
    float baseline = guidedBilinearDepthRead(coarseDepth, uu, vv, coarseW, coarseH);
    float strength = clamp(u.options.z, 0.0f, 1.0f);
    bool enabled = ((u.params.y & 1u) != 0u) && strength > 1e-4f;
    if (!enabled) {
        outDepth.write(float4(baseline, 0.0f, 0.0f, 1.0f), gid);
        return;
    }

    float3 centerColor = guidedEncodeColor(guide.read(gid).rgb);
    // Bounded 5×5 joint-bilateral support (radius 1...2): at most 25 taps per pixel even at the
    // 6000 px / 24 MP export cap, so the dispatch can never stall the Metal watchdog.
    int radius = min(max(int(u.params.x), 1), 2);
    int maxQX = max(int(coarseW) - 1, 0);
    int maxQY = max(int(coarseH) - 1, 0);
    int cx = clamp(int(floor(uu + 0.5f)), 0, maxQX);
    int cy = clamp(int(floor(vv + 0.5f)), 0, maxQY);
    float invSpatial = 1.0f / max(2.0f * u.options.x * u.options.x, 1e-6f);
    float invRange = 1.0f / max(2.0f * u.options.y * u.options.y, 1e-8f);

    float acc = 0.0f;
    float weightSum = 0.0f;
    for (int dy = -radius; dy <= radius; ++dy) {
        int qy = clamp(cy + dy, 0, maxQY);
        float dqy = float(qy) - vv;
        float spatialY = exp(-(dqy * dqy) * invSpatial);
        if (spatialY < 1e-6f) {
            continue;
        }
        uint uy = uint(qy);
        for (int dx = -radius; dx <= radius; ++dx) {
            int qx = clamp(cx + dx, 0, maxQX);
            uint2 coord = uint2(uint(qx), uy);
            float depth = coarseDepth.read(coord).r;
            if (!(depth > 0.0f) || isnan(depth) || isinf(depth)) {
                continue;
            }
            float3 tapColor = coarseGuide.read(coord).rgb;
            float3 deltaColor = tapColor - centerColor;
            float dqx = float(qx) - uu;
            float spatialWeight = exp(-(dqx * dqx) * invSpatial) * spatialY;
            float rangeWeight = exp(-dot(deltaColor, deltaColor) * invRange);
            float weight = spatialWeight * rangeWeight;
            acc += weight * depth;
            weightSum += weight;
        }
    }
    float guided = weightSum > 1e-12f ? acc / weightSum : baseline;
    float result = mix(baseline, guided, strength);
    if (isnan(result) || isinf(result) || result <= 0.0f) {
        result = baseline;
    }
    outDepth.write(float4(result, 0.0f, 0.0f, 1.0f), gid);
}
