#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Optical Stages 21-23 — lens finishing.
//
// Mirrors Tests/PythonReference/ref_optical_23.py:
//   Stage 21: vignetting_map / apply_vignetting_and_tint —
//     cos^4(theta) weighted by vignetteCos4Weight + aperture-coupled mechanical
//     barrel vignetting clip(n_open / n)^1.5 * (k1 r^2 + k2 r^4) + glass tint.
//   Stage 22: apply_veiling_glare — bilinear downsample to ~width/96, real
//     separable Gaussian angular blur + optional horizontal/vertical streak
//     components, bilinear upsample and additive blend (0.42 * strength).
//   Stage 23: distortion LUT warp with Catmull-Rom bicubic resampling and
//     clamped edges (zero black-border artifacts).
//   Plus opticalCopyKernel and opticalSrgbExportKernel (optical-only export).
//
// Kernel list:
//   opticalCopyKernel         — RGBA copy.
//   lensVignetteTintKernel    — Stage 21 cos^4 + mechanical vignette + tint.
//   glareDownsampleKernel     — Stage 22 bilinear downsample to glare grid.
//   glareBlurH / glareBlurV   — separable Gaussian blur (real weights buffer).
//   glareCompositeKernel      — Stage 22 upsample + additive veiling glare blend.
//   distortionWarpKernel      — Stage 23 Catmull-Rom bicubic LUT warp.
//   opticalSrgbExportKernel   — optical-only sRGB OETF export.
// ===========================================================================

static inline float4 finishBilinearRead(
    texture2d<float, access::read> tex,
    float2 p
) {
    int w = int(tex.get_width());
    int h = int(tex.get_height());
    float fx = floor(p.x);
    float fy = floor(p.y);
    int x0 = int(fx);
    int y0 = int(fy);
    float tx = p.x - fx;
    float ty = p.y - fy;
    int cx0 = min(max(x0, 0), w - 1);
    int cx1 = min(max(x0 + 1, 0), w - 1);
    int cy0 = min(max(y0, 0), h - 1);
    int cy1 = min(max(y0 + 1, 0), h - 1);
    float4 v00 = tex.read(uint2(uint(cx0), uint(cy0)));
    float4 v10 = tex.read(uint2(uint(cx1), uint(cy0)));
    float4 v01 = tex.read(uint2(uint(cx0), uint(cy1)));
    float4 v11 = tex.read(uint2(uint(cx1), uint(cy1)));
    return mix(mix(v00, v10, tx), mix(v01, v11, tx), ty);
}

// ---------------------------------------------------------------------------
// Generic RGBA copy (used for composite ping-pong initialization)
// ---------------------------------------------------------------------------

kernel void opticalCopyKernel(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = src.get_width();
    uint height = src.get_height();
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    dst.write(src.read(gid), gid);
}

// ---------------------------------------------------------------------------
// Bilinear resample (interactive preview downscale to 1024 px long edge)
// ---------------------------------------------------------------------------

kernel void opticalResampleKernel(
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
    float fullW = float(src.get_width());
    float fullH = float(src.get_height());
    float sx = (float(gid.x) + 0.5f) * fullW / float(max(dstW, 1u)) - 0.5f;
    float sy = (float(gid.y) + 0.5f) * fullH / float(max(dstH, 1u)) - 0.5f;
    float4 value = finishBilinearRead(src, float2(sx, sy));
    dst.write(float4(max(value.rgb, float3(0.0f)), 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Exact centered crop + optional quarter-turn rotation + resample.
//
// BlurUniforms.image  = (dstWidth, dstHeight, rotationSteps, 0)
// BlurUniforms.params = (cropOriginX, cropOriginY, cropWidth, cropHeight) in the display frame
// ---------------------------------------------------------------------------

inline float2 opticalCropRawUV(float2 displayUV, uint steps) {
    uint k = steps & 3u;
    float2 raw;
    if (k == 1u) {
        raw = float2(displayUV.y, 1.0f - displayUV.x);
    } else if (k == 2u) {
        raw = float2(1.0f - displayUV.x, 1.0f - displayUV.y);
    } else if (k == 3u) {
        raw = float2(1.0f - displayUV.y, displayUV.x);
    } else {
        raw = displayUV;
    }
    return clamp(raw, float2(0.0f), float2(1.0f));
}

kernel void opticalCropResampleKernel(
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
    uint steps = u.image.z & 3u;
    float2 dstUV = (float2(gid) + 0.5f) / float2(max(dstW, 1u), max(dstH, 1u));
    float2 displayUV = u.params.xy + dstUV * u.params.zw;
    float2 rawUV = opticalCropRawUV(displayUV, steps);
    float fullW = float(src.get_width());
    float fullH = float(src.get_height());
    float2 p = rawUV * float2(fullW, fullH) - float2(0.5f);
    float4 value = finishBilinearRead(src, p);
    float3 rgb = max(value.rgb, float3(0.0f));
    if (!isfinite(rgb.x) || !isfinite(rgb.y) || !isfinite(rgb.z)) {
        rgb = float3(0.0f);
    }
    dst.write(float4(rgb, 1.0f), gid);
}

kernel void opticalClearKernel(
    constant uint4& dims [[buffer(0)]],
    texture2d<float, access::write> dst [[texture(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= dims.x || gid.y >= dims.y) {
        return;
    }
    dst.write(float4(0.0f, 0.0f, 0.0f, 0.0f), gid);
}

// ---------------------------------------------------------------------------
// Stage 21: cos^4 + aperture-coupled mechanical vignetting + glass tint
// ---------------------------------------------------------------------------

kernel void lensVignetteTintKernel(
    texture2d<float, access::read> src [[texture(0)]],
    constant LensFinishingUniforms& u [[buffer(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float dx = (float(gid.x) - 0.5f * float(width - 1u)) / max(float(width) * 0.5f, 1.0f);
    float dy = (float(gid.y) - 0.5f * float(height - 1u)) / max(float(height) * 0.5f, 1.0f);
    float r = clamp(sqrt(dx * dx + dy * dy) / 1.4142135623730951f, 0.0f, 1.3f);
    float tanCorner = u.geometry.z;
    float rr = r * tanCorner;
    float cos4 = 1.0f / pow(1.0f + rr * rr, 2.0f);
    float wCos4 = u.vignette.x;
    float vCos4 = (1.0f - wCos4) + wCos4 * cos4;
    float r2 = r * r;
    float r4 = r2 * r2;
    float vMech = 1.0f - u.vignette.w * (u.vignette.y * r2 + u.vignette.z * r4);
    vMech = clamp(vMech, 0.05f, 1.0f);
    float3 factor = vCos4 * vMech * u.tint.rgb;
    float3 linear = max(src.read(gid).rgb, float3(0.0f));
    float3 result = linear * factor;
    if (!isfinite(result.x) || !isfinite(result.y) || !isfinite(result.z)) {
        result = float3(0.0f);
    }
    dst.write(float4(max(result, float3(0.0f)), 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Stage 22: veiling glare — bilinear downsample to the angular glare grid
// ---------------------------------------------------------------------------

kernel void glareDownsampleKernel(
    texture2d<float, access::read> src [[texture(0)]],
    constant LensFinishingUniforms& u [[buffer(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint smallW = uint(max(u.extra.x, 1.0f));
    uint smallH = uint(max(u.extra.y, 1.0f));
    if (gid.x >= smallW || gid.y >= smallH) {
        return;
    }
    float fullW = float(src.get_width());
    float fullH = float(src.get_height());
    float sx = (float(gid.x) + 0.5f) * fullW / float(smallW) - 0.5f;
    float sy = (float(gid.y) + 0.5f) * fullH / float(smallH) - 0.5f;
    float4 value = finishBilinearRead(src, float2(sx, sy));
    dst.write(float4(max(value.rgb, float3(0.0f)), 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Stage 22: real separable Gaussian blur on the glare grid
// ---------------------------------------------------------------------------

kernel void glareBlurH(
    texture2d<float, access::read> src [[texture(0)]],
    device const float* weights [[buffer(0)]],
    constant BlurUniforms& u [[buffer(1)]],
    texture2d<float, access::write> dst [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int radius = int(u.image.z);
    int w = int(width);
    float4 sum = float4(0.0f, 0.0f, 0.0f, 0.0f);
    float wsum = 0.0f;
    for (int k = -radius; k <= radius; ++k) {
        int sx = min(max(int(gid.x) + k, 0), w - 1);
        float weight = weights[uint(k + radius)];
        sum += src.read(uint2(uint(sx), gid.y)) * weight;
        wsum += weight;
    }
    dst.write(sum / max(wsum, 1e-8f), gid);
}

kernel void glareBlurV(
    texture2d<float, access::read> src [[texture(0)]],
    device const float* weights [[buffer(0)]],
    constant BlurUniforms& u [[buffer(1)]],
    texture2d<float, access::write> dst [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int radius = int(u.image.z);
    int h = int(height);
    float4 sum = float4(0.0f, 0.0f, 0.0f, 0.0f);
    float wsum = 0.0f;
    for (int k = -radius; k <= radius; ++k) {
        int sy = min(max(int(gid.y) + k, 0), h - 1);
        float weight = weights[uint(k + radius)];
        sum += src.read(uint2(gid.x, uint(sy))) * weight;
        wsum += weight;
    }
    dst.write(sum / max(wsum, 1e-8f), gid);
}

// ---------------------------------------------------------------------------
// Stage 22: bilinear upsample + additive veiling glare blend
// ---------------------------------------------------------------------------

kernel void glareCompositeKernel(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::read> isoGlare [[texture(1)]],
    texture2d<float, access::read> streakX [[texture(2)]],
    texture2d<float, access::read> streakY [[texture(3)]],
    constant LensFinishingUniforms& u [[buffer(0)]],
    texture2d<float, access::write> dst [[texture(4)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float3 base = max(src.read(gid).rgb, float3(0.0f));
    float strength = u.tint.w;
    if (strength <= 0.0f) {
        dst.write(float4(base, 1.0f), gid);
        return;
    }
    float smallW = max(u.extra.x, 1.0f);
    float smallH = max(u.extra.y, 1.0f);
    float sx = (float(gid.x) + 0.5f) * smallW / float(width) - 0.5f;
    float sy = (float(gid.y) + 0.5f) * smallH / float(height) - 0.5f;
    float2 sp = float2(sx, sy);
    float3 iso = finishBilinearRead(isoGlare, sp).rgb;
    float streak = u.glare.y;
    float3 glare = iso;
    if (streak > 0.0f) {
        float3 gx = finishBilinearRead(streakX, sp).rgb;
        float3 gy = finishBilinearRead(streakY, sp).rgb;
        glare = (1.0f - streak) * iso + streak * 0.5f * (gx + gy);
    }
    float gain = u.glare.z;
    float3 result = base + (gain * strength) * max(glare, float3(0.0f));
    if (!isfinite(result.x) || !isfinite(result.y) || !isfinite(result.z)) {
        result = base;
    }
    dst.write(float4(max(result, float3(0.0f)), 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Stage 11B: HDR-gated anamorphic horizontal streak (compact grid, no full-res intermediate)
// ---------------------------------------------------------------------------

kernel void anamorphicStreakExtractKernel(
    texture2d<float, access::read> source [[texture(0)]],
    constant AnamorphicStreakUniforms& u [[buffer(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint fullW = u.image.x;
    uint fullH = u.image.y;
    uint compactW = u.image.z;
    uint compactH = u.image.w;
    if (gid.x >= compactW || gid.y >= compactH) {
        return;
    }
    float x0f = float(gid.x) * float(fullW) / float(max(compactW, 1u));
    float x1f = float(gid.x + 1u) * float(fullW) / float(max(compactW, 1u));
    float y0f = float(gid.y) * float(fullH) / float(max(compactH, 1u));
    float y1f = float(gid.y + 1u) * float(fullH) / float(max(compactH, 1u));
    float threshold = max(u.params.x, 0.0f);
    int x0 = clamp(int(floor(x0f)), 0, int(fullW) - 1);
    int x1 = clamp(int(ceil(x1f)), x0 + 1, int(fullW));
    int y0 = clamp(int(floor(y0f)), 0, int(fullH) - 1);
    int y1 = clamp(int(ceil(y1f)), y0 + 1, int(fullH));
    float accum = 0.0f;
    int count = 0;
    // True footprint average (compact grid <= 512 long edge keeps footprints <= ~16x16 even at
    // 48 MP) so small 1-3 px HDR glints never fall between sparse samples.
    for (int py = y0; py < y1; ++py) {
        for (int px = x0; px < x1; ++px) {
            float3 rgb = max(source.read(uint2(uint(px), uint(py))).rgb, float3(0.0f));
            float luma = dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
            accum += max(luma - threshold, 0.0f);
            count += 1;
        }
    }
    float excess = count > 0 ? accum / float(count) : 0.0f;
    float3 tint = max(u.tint.rgb, float3(0.0f));
    dst.write(float4(max(tint * excess, float3(0.0f)), 1.0f), gid);
}

kernel void anamorphicStreakCompositeKernel(
    texture2d<float, access::read> base [[texture(0)]],
    texture2d<float, access::read> streak [[texture(1)]],
    constant AnamorphicStreakUniforms& u [[buffer(0)]],
    texture2d<float, access::write> dst [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float3 linear = max(base.read(gid).rgb, float3(0.0f));
    float strength = clamp(u.params.y, 0.0f, 1.0f);
    if (strength > 0.001f) {
        float compactW = max(float(u.image.z), 1.0f);
        float compactH = max(float(u.image.w), 1.0f);
        float sx = (float(gid.x) + 0.5f) * compactW / float(max(width, 1u)) - 0.5f;
        float sy = (float(gid.y) + 0.5f) * compactH / float(max(height, 1u)) - 0.5f;
        float3 glow = finishBilinearRead(streak, float2(sx, sy)).rgb;
        linear += strength * max(glow, float3(0.0f));
    }
    if (!isfinite(linear.x) || !isfinite(linear.y) || !isfinite(linear.z)) {
        linear = max(base.read(gid).rgb, float3(0.0f));
    }
    dst.write(float4(max(linear, float3(0.0f)), 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Stage 23: Brown-Conrady LUT warp with Catmull-Rom bicubic resampling
// ---------------------------------------------------------------------------

static inline float finishCubicWeight(float t, int tap) {
    float t2 = t * t;
    float t3 = t2 * t;
    if (tap == -1) {
        return -0.5f * t3 + t2 - 0.5f * t;
    } else if (tap == 0) {
        return 1.5f * t3 - 2.5f * t2 + 1.0f;
    } else if (tap == 1) {
        return -1.5f * t3 + 2.0f * t2 + 0.5f * t;
    }
    return 0.5f * t3 - 0.5f * t2;
}

kernel void distortionWarpKernel(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::read> lut [[texture(1)]],
    constant LensFinishingUniforms& u [[buffer(0)]],
    texture2d<float, access::write> dst [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float2 srcPos = lut.read(gid).rg;
    float maxX = float(width - 1u);
    float maxY = float(height - 1u);
    float x = clamp(srcPos.x, 0.0f, maxX);
    float y = clamp(srcPos.y, 0.0f, maxY);
    float fx = floor(x);
    float fy = floor(y);
    int x0 = int(fx);
    int y0 = int(fy);
    float tx = x - fx;
    float ty = y - fy;
    float3 sum = float3(0.0f);
    float wsum = 0.0f;
    for (int j = -1; j <= 2; ++j) {
        int sy = clamp(y0 + j, 0, int(height) - 1);
        float wy = finishCubicWeight(ty, j);
        for (int i = -1; i <= 2; ++i) {
            int sx = clamp(x0 + i, 0, int(width) - 1);
            float wx = finishCubicWeight(tx, i);
            float3 sample = max(src.read(uint2(uint(sx), uint(sy))).rgb, float3(0.0f));
            float weight = wx * wy;
            sum += sample * weight;
            wsum += weight;
        }
    }
    float3 result = sum;
    if (fabs(wsum) > 1e-6f) {
        result = sum / wsum;
    }
    if (!isfinite(result.x) || !isfinite(result.y) || !isfinite(result.z)) {
        result = float3(0.0f);
    }
    dst.write(float4(max(result, float3(0.0f)), 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Optical-only export: scene-linear -> soft filmic shoulder -> sRGB OETF.
//
// Stage 9A P0 fix: values inside [0, 0.8] use the exact sRGB OETF (so mid-gray 0.18 maps
// 1:1 to display 0.46), while speculars and HDR spikes above 0.8 roll off through a
// C1-continuous rational shoulder that approaches 1.0 asymptotically. Non-finite samples
// (+Inf -> white, NaN / -Inf -> black) are neutralised before encoding so a stray NaN can
// never wrap around into magenta/yellow bands.
// ---------------------------------------------------------------------------

static inline float finishSrgbOETF(float value) {
    float x = clamp(value, 0.0f, 1.0f);
    if (x <= 0.0031308f) {
        return 12.92f * x;
    }
    return 1.055f * pow(x, 1.0f / 2.4f) - 0.055f;
}

static inline float finishExportShoulder(float value) {
    if (!isfinite(value)) {
        return value > 0.0f ? 1.0f : 0.0f;
    }
    float x = max(value, 0.0f);
    const float shoulderStart = 0.80f;
    if (x <= shoulderStart) {
        return x;
    }
    const float span = 1.0f - shoulderStart;
    float over = x - shoulderStart;
    // Rational shoulder: value & slope match the linear segment at shoulderStart and the
    // curve approaches 1.0 as over -> infinity (1.0 -> 0.90, 2.0 -> 0.97, 8.0 -> 0.996).
    return shoulderStart + span * (over / (over + span));
}

kernel void opticalSrgbExportKernel(
    texture2d<float, access::read> linearTexture [[texture(0)]],
    constant LensFinishingUniforms& u [[buffer(0)]],
    texture2d<float, access::write> displayTexture [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    float3 linear = linearTexture.read(gid).rgb;
    float3 shouldered = float3(
        finishExportShoulder(linear.x),
        finishExportShoulder(linear.y),
        finishExportShoulder(linear.z)
    );
    float3 encoded = float3(
        finishSrgbOETF(shouldered.x),
        finishSrgbOETF(shouldered.y),
        finishSrgbOETF(shouldered.z)
    );
    displayTexture.write(float4(encoded, 1.0f), gid);
}
