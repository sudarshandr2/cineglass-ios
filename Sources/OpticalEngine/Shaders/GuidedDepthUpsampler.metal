#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Optical Guided Depth Upsampler (pre-Stage 6, before Signed CoC)
//
// Stage 9B-Fix-3: true He et al. Fast Guided Filter.
//
// A fixed radius-2 joint-bilateral pass spanned less than one coarse depth
// texel at 4500×6000 (576×768 coarse map = 7.8× smaller), so wavy / soft depth
// boundaries bled through along keycaps and monitor edges. The Fast Guided
// Filter instead:
//
//   1. builds (I, p, I², Ip) at a bounded working guide resolution (≤ 1024 px
//      long edge) with the coarse metric depth bilinearly resampled onto that
//      grid (`guidedDepthPrepareStatsKernel`),
//   2. runs a separable box filter of radius 8..12 working px (spanning many
//      coarse depth texels) horizontally then vertically
//      (`guidedDepthBoxHKernel` / `guidedDepthBoxVKernel`),
//   3. turns the box moments into the linear coefficients
//        a = cov(I, p) / (var(I) + eps),  b = mean(p) - a * mean(I)
//      (`guidedDepthCoefficientsKernel`, written to a separate coefficient texture),
//   4. bilinearly upsamples (a, b) to the full target resolution and evaluates
//        depth_hi = clamp(a * luma_hi + b, minDepth, maxDepth)
//      in one lightweight full-resolution pass (`guidedDepthUpsampleKernel`).
//
// I is the tone-encoded Rec.709 luma `l / (1 + l)` of the scene-linear guide,
// so HDR highlights can never dominate the edge variance. Flat interiors have
// cov(I, p) ≈ 0 → a ≈ 0, b ≈ mean(p), preserving flat metric depth exactly;
// sharp RGB edges drive a to the local depth contrast so the output snaps to
// the guide with pixel-exact edges.
//
// Uniform mapping (`GuidedDepthUniforms`, 64 B unchanged):
//   image   = (fullWidth, fullHeight, coarseWidth, coarseHeight)
//   params  = (boxRadius(working px), flags(bit0 enabled), workingWidth, workingHeight)
//   options = (eps, sigmaRange(legacy), strength, reserved)
//
// Kernel list:
//   guidedDepthPrepareStatsKernel — working-res (I, p, I², Ip) stats from full-res guide + coarse depth.
//   guidedDepthBoxHKernel         — separable horizontal box mean of the 4 stats.
//   guidedDepthBoxVKernel         — separable vertical box mean of the 4 stats.
//   guidedDepthCoefficientsKernel — box moments → linear guided-filter (a, b) texture.
//   guidedDepthUpsampleKernel     — bilinear (a, b) + full-res luma → refined metric depth (m).
// ===========================================================================

#define GUIDED_MIN_DEPTH_M 0.05f
#define GUIDED_MAX_DEPTH_M 100.0f

inline float guidedLumaFromRGB(float3 color) {
    float3 c = color;
    if (!isfinite(c.x) || !isfinite(c.y) || !isfinite(c.z)) {
        c = float3(0.0f);
    }
    c = max(c, float3(0.0f));
    float luma = dot(c, float3(0.2126f, 0.7152f, 0.0722f));
    if (!(luma >= 0.0f) || !isfinite(luma)) {
        luma = 0.0f;
    }
    // Tone-encoded luminance in [0, 1): keeps HDR highlights from dominating variance.
    return luma / (1.0f + luma);
}

inline float guidedSanitizeDepth(float depth) {
    if (!isfinite(depth) || depth <= 0.0f) {
        return 4.0f;
    }
    return clamp(depth, GUIDED_MIN_DEPTH_M, GUIDED_MAX_DEPTH_M);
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
    return guidedSanitizeDepth(mix(top, bottom, fy));
}

inline float4 guidedBilinearStatsRead(
    texture2d<float, access::read> stats,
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
    float4 v00 = stats.read(uint2(uint(x0), uint(y0)));
    float4 v10 = stats.read(uint2(uint(x1), uint(y0)));
    float4 v01 = stats.read(uint2(uint(x0), uint(y1)));
    float4 v11 = stats.read(uint2(uint(x1), uint(y1)));
    float4 top = mix(v00, v10, fx);
    float4 bottom = mix(v01, v11, fx);
    return mix(top, bottom, fy);
}

// ---------------------------------------------------------------------------
// 1. Working-resolution guide + coarse depth stats: (I, p, I², Ip)
// ---------------------------------------------------------------------------

kernel void guidedDepthPrepareStatsKernel(
    texture2d<float, access::read> guide [[texture(0)]],
    texture2d<float, access::read> coarseDepth [[texture(1)]],
    texture2d<float, access::write> statsOut [[texture(2)]],
    constant GuidedDepthUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint fullW = u.image.x;
    uint fullH = u.image.y;
    uint coarseW = u.image.z;
    uint coarseH = u.image.w;
    uint workW = u.params.z;
    uint workH = u.params.w;
    if (fullW == 0u || fullH == 0u || coarseW == 0u || coarseH == 0u ||
        workW == 0u || workH == 0u || gid.x >= workW || gid.y >= workH) {
        return;
    }
    float fx = (float(gid.x) + 0.5f) * float(fullW) / float(workW) - 0.5f;
    float fy = (float(gid.y) + 0.5f) * float(fullH) / float(workH) - 0.5f;
    float3 color = guidedBilinearGuideRead(guide, fx, fy, fullW, fullH);
    float lum = guidedLumaFromRGB(color);

    float du = (float(gid.x) + 0.5f) * float(coarseW) / float(workW) - 0.5f;
    float dv = (float(gid.y) + 0.5f) * float(coarseH) / float(workH) - 0.5f;
    float depth = guidedBilinearDepthRead(coarseDepth, du, dv, coarseW, coarseH);
    depth = guidedSanitizeDepth(depth);

    statsOut.write(float4(lum, depth, lum * lum, lum * depth), gid);
}

// ---------------------------------------------------------------------------
// 2. Separable box filter — horizontal mean (radius in working pixels)
// ---------------------------------------------------------------------------

kernel void guidedDepthBoxHKernel(
    texture2d<float, access::read> src [[texture(0)]],
    constant GuidedDepthUniforms& u [[buffer(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.params.z;
    uint height = u.params.w;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int radius = max(int(u.params.x), 1);
    int w = int(max(width, 1u));
    int cx = int(gid.x);
    float4 acc = float4(0.0f);
    for (int k = -radius; k <= radius; ++k) {
        int sx = clamp(cx + k, 0, w - 1);
        acc += src.read(uint2(uint(sx), gid.y));
    }
    float inv = 1.0f / float(2 * radius + 1);
    dst.write(acc * inv, gid);
}

// ---------------------------------------------------------------------------
// 3. Separable box filter — vertical mean
// ---------------------------------------------------------------------------

kernel void guidedDepthBoxVKernel(
    texture2d<float, access::read> src [[texture(0)]],
    constant GuidedDepthUniforms& u [[buffer(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.params.z;
    uint height = u.params.w;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int radius = max(int(u.params.x), 1);
    int h = int(max(height, 1u));
    int cy = int(gid.y);
    float4 acc = float4(0.0f);
    for (int k = -radius; k <= radius; ++k) {
        int sy = clamp(cy + k, 0, h - 1);
        acc += src.read(uint2(gid.x, uint(sy)));
    }
    float inv = 1.0f / float(2 * radius + 1);
    dst.write(acc * inv, gid);
}

// ---------------------------------------------------------------------------
// 4. Linear guided-filter coefficients (a, b) — separate texture per working texel
// ---------------------------------------------------------------------------

kernel void guidedDepthCoefficientsKernel(
    texture2d<float, access::read> stats [[texture(0)]],
    constant GuidedDepthUniforms& u [[buffer(0)]],
    texture2d<float, access::write> coefficientsOut [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.params.z;
    uint height = u.params.w;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float4 s = stats.read(gid);
    float meanI = s.x;
    float meanP = s.y;
    float corrI = s.z;
    float corrIp = s.w;
    float varI = max(corrI - meanI * meanI, 0.0f);
    float covIp = corrIp - meanI * meanP;
    float eps = max(u.options.x, 1e-9f);
    float a = covIp / (varI + eps);
    float b = meanP - a * meanI;
    if (!isfinite(a) || !isfinite(b)) {
        a = 0.0f;
        b = guidedSanitizeDepth(meanP);
    }
    coefficientsOut.write(float4(a, b, 0.0f, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// 5. Full-resolution evaluation: depth = clamp(a * luma_hi + b) blended with
//    the plain bilinear coarse baseline by `strength`.
// ---------------------------------------------------------------------------

kernel void guidedDepthUpsampleKernel(
    texture2d<float, access::read> guide [[texture(0)]],
    texture2d<float, access::read> coarseDepth [[texture(1)]],
    texture2d<float, access::read> coefficients [[texture(2)]],
    texture2d<float, access::write> outDepth [[texture(3)]],
    constant GuidedDepthUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint fullW = u.image.x;
    uint fullH = u.image.y;
    uint coarseW = u.image.z;
    uint coarseH = u.image.w;
    uint workW = u.params.z;
    uint workH = u.params.w;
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
    bool enabled = ((u.params.y & 1u) != 0u) && strength > 1e-4f && workW > 0u && workH > 0u;
    if (!enabled) {
        outDepth.write(float4(baseline, 0.0f, 0.0f, 1.0f), gid);
        return;
    }

    float wx = min((float(gid.x) + 0.5f) * float(workW) / float(fullW) - 0.5f, float(max(int(workW) - 1, 0)));
    float wy = min((float(gid.y) + 0.5f) * float(workH) / float(fullH) - 0.5f, float(max(int(workH) - 1, 0)));
    float4 ab = guidedBilinearStatsRead(coefficients, wx, wy, workW, workH);
    float lumaHi = guidedLumaFromRGB(guide.read(gid).rgb);
    float guided = ab.x * lumaHi + ab.y;
    if (!isfinite(guided)) {
        guided = baseline;
    }
    guided = clamp(guided, GUIDED_MIN_DEPTH_M, GUIDED_MAX_DEPTH_M);
    float result = mix(baseline, guided, strength);
    if (!isfinite(result) || result <= 0.0f) {
        result = baseline;
    }
    outDepth.write(float4(result, 0.0f, 0.0f, 1.0f), gid);
}
