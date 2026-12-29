#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Optical Stages 12 & 18 — linear-space specular extraction.
//
// Mirrors Tests/PythonReference/ref_optical_23.py:
//   extract_specular_points: L > max(T_abs, k_rel * G_4(luma)), LoG blob gate
//     (-Laplacian(G_1.1) * 1.1^2 > 0.04 * L), 5x5 local maximum, ring-median
//     background subtraction over a (2*coreRadius+1)^2 patch, atomic append
//     into a sparse buffer capped at 65,536 points.
//   remove_speculars: stamp a disc mask around each point and replace masked
//     pixels with a normalized Gaussian fill (sigma = removeRadius + 2).
//   Background (Stage 12): CoC > +1.5 px. Foreground (Stage 18): CoC < -1.5 px
//     gated by the Stage 14 layer-index texture.
//
// Kernel list:
//   specularLumaKernel        — Rec.709 linear luminance.
//   specularGaussianH / V     — separable Gaussian blur (real weights buffer).
//   specularDetectKernel      — candidate detection + NMS + ring-median energy + atomic append.
//   specularMaskStampKernel   — per-point 7x7 disc stamp into the removal mask.
//   specularMaskPackKernel    — (rgb * valid, valid) for normalized convolution.
//   specularFillCompositeKernel — fill masked specular cores with normalized blurred diffuse.
// ===========================================================================

kernel void specularLumaKernel(
    texture2d<float, access::read> rgbTexture [[texture(0)]],
    constant SpecularExtractUniforms& u [[buffer(0)]],
    texture2d<float, access::write> lumaTexture [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    float3 rgb = max(rgbTexture.read(gid).rgb, float3(0.0f));
    float luma = dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
    if (!isfinite(luma) || luma < 0.0f) {
        luma = 0.0f;
    }
    lumaTexture.write(float4(luma, 0.0f, 0.0f, 1.0f), gid);
}

kernel void specularGaussianH(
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

kernel void specularGaussianV(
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

kernel void specularDetectKernel(
    texture2d<float, access::read> rgbTexture [[texture(0)]],
    texture2d<float, access::read> lumaTexture [[texture(1)]],
    texture2d<float, access::read> localMeanTexture [[texture(2)]],
    texture2d<float, access::read> logBlurTexture [[texture(3)]],
    texture2d<float, access::read> cocTexture [[texture(4)]],
    texture2d<uint, access::read> layerTexture [[texture(5)]],
    constant SpecularExtractUniforms& u [[buffer(0)]],
    device SpecularPointRecord* points [[buffer(1)]],
    device atomic_uint* counter [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int x = int(gid.x);
    int y = int(gid.y);
    int w = int(width);
    int h = int(height);

    // Eligibility gate: sign + optional layer membership.
    float coc = cocTexture.read(gid).r;
    float cocGate = u.options.x;
    if (u.image.w == 0u) {
        if (!(coc > cocGate)) {
            return;
        }
    } else {
        if (!(coc < -cocGate)) {
            return;
        }
    }
    if (u.extra.x > 0.5f) {
        uint layer = layerTexture.read(gid).r;
        if (layer != u.kernelParams.w) {
            return;
        }
    }

    // Stage 9D-Fix-1 foreground discontinuity gate: a foreground specular point may only
    // come from PURE foreground interior. Reject any pixel whose 5x5 neighbourhood touches a
    // background CoC / foreign layer OR a sharp CoC jump, so foreground silhouette edges never
    // grow beaded white dots and bright background light leaking across a depth mask can never
    // be splatted with the foreground PSF.
    if (u.image.w != 0u) {
        float maxCoCJump = max(1.0f, 0.25f * fabs(coc));
        for (int dy = -2; dy <= 2; ++dy) {
            int sy = clamp(y + dy, 0, h - 1);
            for (int dx = -2; dx <= 2; ++dx) {
                int sx = clamp(x + dx, 0, w - 1);
                uint2 neighbor = uint2(uint(sx), uint(sy));
                float neighborCoc = cocTexture.read(neighbor).r;
                if (!(neighborCoc < -cocGate)) {
                    return;
                }
                if (fabs(neighborCoc - coc) > maxCoCJump) {
                    return;
                }
                if (u.extra.x > 0.5f && layerTexture.read(neighbor).r != u.kernelParams.w) {
                    return;
                }
            }
        }
    }

    float luma = lumaTexture.read(gid).r;
    float absThreshold = u.thresholds.x;
    float relThreshold = u.thresholds.y;
    if (!(luma > absThreshold)) {
        return;
    }
    float localMean = localMeanTexture.read(gid).r;
    if (!(luma > relThreshold * localMean)) {
        return;
    }

    // Stage 9D-Fix background discontinuity gate: a background specular point on a bright wall
    // must come from PURE background interior. Reject any candidate whose 11x11 neighbourhood
    // (the full RL patch radius) touches a foreground / opposite-sign CoC or a sharp CoC jump,
    // so removing/RL-refining a bright point near a dark foreground silhouette can never carve
    // dark crusty stippling into the blurred wall.
    if (u.image.w == 0u) {
        float maxBgCoCJump = max(1.0f, 0.25f * fabs(coc));
        const int bgGateRadius = 5;
        for (int dy = -bgGateRadius; dy <= bgGateRadius; ++dy) {
            int sy = clamp(y + dy, 0, h - 1);
            for (int dx = -bgGateRadius; dx <= bgGateRadius; ++dx) {
                int sx = clamp(x + dx, 0, w - 1);
                float neighborCoc = cocTexture.read(uint2(uint(sx), uint(sy))).r;
                if (!(neighborCoc > cocGate)) {
                    return;
                }
                if (fabs(neighborCoc - coc) > maxBgCoCJump) {
                    return;
                }
            }
        }
    }

    // Local peak isolation: reject broad bright plateaus (flat sky, window mesh holes, bright
    // silhouette fringes). A real point highlight has a compact core; extended bright regions
    // saturate the 7x7 neighbourhood and are rejected before LoG/NMS.
    int nearPeak = 0;
    for (int dy = -3; dy <= 3; ++dy) {
        int sy = y + dy;
        if (sy < 0 || sy >= h) {
            continue;
        }
        for (int dx = -3; dx <= 3; ++dx) {
            int sx = x + dx;
            if (sx < 0 || sx >= w || (dx == 0 && dy == 0)) {
                continue;
            }
            float neighborLuma = lumaTexture.read(uint2(uint(sx), uint(sy))).r;
            if (neighborLuma >= 0.6f * luma) {
                nearPeak += 1;
            }
        }
    }
    if (nearPeak > 12) {
        return;
    }

    // LoG blob response rejects straight ridges (neon lines) while keeping dots.
    float logSigma = max(u.thresholds.w, 0.3f);
    int xm = max(x - 1, 0);
    int xp = min(x + 1, w - 1);
    int ym = max(y - 1, 0);
    int yp = min(y + 1, h - 1);
    float lc = logBlurTexture.read(gid).r;
    float lap = logBlurTexture.read(uint2(uint(xm), gid.y)).r
        + logBlurTexture.read(uint2(uint(xp), gid.y)).r
        + logBlurTexture.read(uint2(gid.x, uint(ym))).r
        + logBlurTexture.read(uint2(gid.x, uint(yp))).r
        - 4.0f * lc;
    float blob = -lap * (logSigma * logSigma);
    if (!(blob > u.options.y * max(luma, 1e-6f))) {
        return;
    }

    // Local maximum over (2*nmsRadius+1)^2 with equal-plateau tie-break: only the raster-first
    // pixel of a flat equal-luma plateau survives, so one bright mesh hole / sky patch can
    // never emit hundreds of duplicate points.
    int nmsRadius = int(u.kernelParams.x);
    for (int dy = -nmsRadius; dy <= nmsRadius; ++dy) {
        int sy = min(max(y + dy, 0), h - 1);
        for (int dx = -nmsRadius; dx <= nmsRadius; ++dx) {
            if (dx == 0 && dy == 0) {
                continue;
            }
            int sx = min(max(x + dx, 0), w - 1);
            float neighbor = lumaTexture.read(uint2(uint(sx), uint(sy))).r;
            if (neighbor > luma + 1e-6f) {
                return;
            }
            if (fabs(neighbor - luma) <= 1e-6f && (sy < y || (sy == y && sx < x))) {
                return;
            }
        }
    }

    // Atomic append (capped at 65,536 points via u.image.z).
    uint slot = atomic_fetch_add_explicit(counter, 1u, memory_order_relaxed);
    if (slot >= u.image.z) {
        return;
    }

    // Ring-median background estimate over the core patch.
    int cr = max(int(u.kernelParams.y), 1);
    int ringMax = 4 * (2 * cr + 1);
    if (ringMax > 64) {
        cr = 7;
        ringMax = 64;
    }
    int y0 = max(y - cr, 0);
    int y1 = min(y + cr + 1, h);
    int x0 = max(x - cr, 0);
    int x1 = min(x + cr + 1, w);
    float ringR[64];
    float ringG[64];
    float ringB[64];
    int ringCount = 0;
    for (int px = x0; px < x1; ++px) {
        // top row
        float3 cTop = max(rgbTexture.read(uint2(uint(px), uint(y0))).rgb, float3(0.0f));
        ringR[ringCount] = cTop.x;
        ringG[ringCount] = cTop.y;
        ringB[ringCount] = cTop.z;
        ringCount += 1;
        // bottom row
        float3 cBottom = max(rgbTexture.read(uint2(uint(px), uint(y1 - 1))).rgb, float3(0.0f));
        ringR[ringCount] = cBottom.x;
        ringG[ringCount] = cBottom.y;
        ringB[ringCount] = cBottom.z;
        ringCount += 1;
    }
    for (int py = y0; py < y1; ++py) {
        float3 cLeft = max(rgbTexture.read(uint2(uint(x0), uint(py))).rgb, float3(0.0f));
        ringR[ringCount] = cLeft.x;
        ringG[ringCount] = cLeft.y;
        ringB[ringCount] = cLeft.z;
        ringCount += 1;
        float3 cRight = max(rgbTexture.read(uint2(uint(x1 - 1), uint(py))).rgb, float3(0.0f));
        ringR[ringCount] = cRight.x;
        ringG[ringCount] = cRight.y;
        ringB[ringCount] = cRight.z;
        ringCount += 1;
    }
    for (int i = 1; i < ringCount; ++i) {
        float key = ringR[i];
        int j = i - 1;
        while (j >= 0 && ringR[j] > key) {
            ringR[j + 1] = ringR[j];
            j -= 1;
        }
        ringR[j + 1] = key;
    }
    for (int i = 1; i < ringCount; ++i) {
        float key = ringG[i];
        int j = i - 1;
        while (j >= 0 && ringG[j] > key) {
            ringG[j + 1] = ringG[j];
            j -= 1;
        }
        ringG[j + 1] = key;
    }
    for (int i = 1; i < ringCount; ++i) {
        float key = ringB[i];
        int j = i - 1;
        while (j >= 0 && ringB[j] > key) {
            ringB[j + 1] = ringB[j];
            j -= 1;
        }
        ringB[j + 1] = key;
    }
    float3 bg;
    if (ringCount > 1) {
        bg = float3(
            0.5f * (ringR[ringCount / 2 - 1] + ringR[ringCount / 2]),
            0.5f * (ringG[ringCount / 2 - 1] + ringG[ringCount / 2]),
            0.5f * (ringB[ringCount / 2 - 1] + ringB[ringCount / 2])
        );
    } else {
        bg = float3(ringR[0], ringG[0], ringB[0]);
    }

    float3 excess = float3(0.0f);
    for (int py = y0; py < y1; ++py) {
        for (int px = x0; px < x1; ++px) {
            float3 c = max(rgbTexture.read(uint2(uint(px), uint(py))).rgb, float3(0.0f));
            excess += max(c - bg, float3(0.0f));
        }
    }
    float3 peak = max(rgbTexture.read(gid).rgb, float3(0.0f));

    SpecularPointRecord record;
    record.pos = float2(float(x), float(y));
    record.coc = coc;
    record._pad = 0.0f;
    record.rgb = float4(peak.x, peak.y, peak.z, luma);
    record.energy = float4(excess.x, excess.y, excess.z, 0.0f);
    points[slot] = record;
}

kernel void specularMaskStampKernel(
    texture2d<float, access::read> lumaTexture [[texture(0)]],
    constant SpecularExtractUniforms& u [[buffer(0)]],
    device const SpecularPointRecord* points [[buffer(1)]],
    texture2d<float, access::write> maskTexture [[texture(2)]],
    uint2 pointGroup [[threadgroup_position_in_grid]],
    uint2 tid [[thread_position_in_threadgroup]])
{
    uint pointIndex = pointGroup.x;
    int radius = max(int(u.kernelParams.z), 1);
    uint span = uint(2 * radius + 1);
    if (pointIndex >= u.image.z || tid.x >= span || tid.y >= span) {
        return;
    }
    int ox = int(tid.x) - radius;
    int oy = int(tid.y) - radius;
    float rLimit = float(radius) + 0.25f;
    if (float(ox * ox + oy * oy) > rLimit * rLimit) {
        return;
    }
    SpecularPointRecord point = points[pointIndex];
    int px = int(round(point.pos.x)) + ox;
    int py = int(round(point.pos.y)) + oy;
    int w = int(u.image.x);
    int h = int(u.image.y);
    if (px < 0 || px >= w || py < 0 || py >= h) {
        return;
    }
    float localLuma = lumaTexture.read(uint2(uint(px), uint(py))).r;
    float peakLuma = point.rgb.w;
    if (localLuma > u.options.z * peakLuma * 0.25f) {
        maskTexture.write(float4(1.0f, 0.0f, 0.0f, 1.0f), uint2(uint(px), uint(py)));
    }
}

kernel void specularMaskPackKernel(
    texture2d<float, access::read> rgbTexture [[texture(0)]],
    texture2d<float, access::read> maskTexture [[texture(1)]],
    constant SpecularExtractUniforms& u [[buffer(0)]],
    texture2d<float, access::write> packedTexture [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    float3 rgb = max(rgbTexture.read(gid).rgb, float3(0.0f));
    float mask = maskTexture.read(gid).r;
    float valid = (mask > 0.5f) ? 0.0f : 1.0f;
    packedTexture.write(float4(rgb * valid, valid), gid);
}

kernel void specularFillCompositeKernel(
    texture2d<float, access::read> rgbTexture [[texture(0)]],
    texture2d<float, access::read> maskTexture [[texture(1)]],
    texture2d<float, access::read> blurredTexture [[texture(2)]],
    constant SpecularExtractUniforms& u [[buffer(0)]],
    texture2d<float, access::write> outputTexture [[texture(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    float3 rgb = max(rgbTexture.read(gid).rgb, float3(0.0f));
    float mask = maskTexture.read(gid).r;
    if (mask <= 0.5f) {
        outputTexture.write(float4(rgb, 1.0f), gid);
        return;
    }
    float4 blurred = blurredTexture.read(gid);
    float3 fill = max(blurred.rgb / max(blurred.a, 1e-6f), float3(0.0f));
    if (!isfinite(fill.x) || !isfinite(fill.y) || !isfinite(fill.z)) {
        fill = rgb;
    }
    outputTexture.write(float4(fill, 1.0f), gid);
}
