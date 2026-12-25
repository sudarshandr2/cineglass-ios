#include <metal_stdlib>
using namespace metal;

// ===========================================================================
// CineGlass Stage 9A — Process Zero (pure linear CCD-like RAW developer).
//
// Mirrors Halide's Process Zero philosophy without any multi-frame fusion,
// Smart HDR, local tone mapping, denoising, sharpening or Apple look:
//   processZeroDevelopKernel : scene-linear white balance -> gentle toe -> soft
//                              photographic shoulder -> scene-linear output.
//   processZeroExportKernel  : exact linear-to-sRGB OETF + honest luminance-
//                              weighted organic grain -> display output.
//
// The two kernels share `ProcessZeroParams` (64 bytes, 16-byte aligned),
// mirrored 1:1 by `ProcessZeroParams` in ProcessZeroPipeline.swift.
// ===========================================================================

struct ProcessZeroParams {
    // xyz = linear white-balance gains, w = exposure gain (mid-gray normalization)
    float4 whiteBalanceGains;
    // x = toeStrength, y = toeKnee, z = shoulderStart, w = shoulderCeiling
    float4 curve;
    // x = grainAmplitude, y = seedA, z = seedB, w = grainEnabled
    float4 grain;
    // x = width, y = height, z = reserved, w = reserved
    float4 geometry;
};

static inline float pzSrgbOETF(float value) {
    float x = clamp(value, 0.0f, 1.0f);
    if (x <= 0.0031308f) {
        return 12.92f * x;
    }
    return 1.055f * pow(x, 1.0f / 2.4f) - 0.055f;
}

static inline float3 pzSanitize(float3 rgb) {
    if (!isfinite(rgb.x) || !isfinite(rgb.y) || !isfinite(rgb.z)) {
        return float3(0.0f);
    }
    return max(rgb, float3(0.0f));
}

static inline float pzHash(uint2 p, uint seed) {
    uint h = p.x * 374761393u + p.y * 668265263u + seed * 2246822519u;
    h = (h ^ (h >> 13u)) * 1274126177u;
    h ^= (h >> 16u);
    return float(h & 0x00FFFFFFu) / float(0x01000000u);
}

static inline float pzGaussian(uint2 p, uint seed) {
    float u1 = max(pzHash(p, seed), 1.0e-6f);
    float u2 = pzHash(p, seed ^ 0x9E3779B9u);
    return sqrt(-2.0f * log(u1)) * cos(6.28318530718f * u2);
}

// ---------------------------------------------------------------------------
// Stats probe: nearest-neighbor downsample of the scene-linear frame to a
// compact shared texture (one pass, no readback of the full-resolution frame)
// so Process Zero can estimate scene key + illuminant on CPU.
// ---------------------------------------------------------------------------

kernel void processZeroProbeKernel(
    texture2d<float, access::read> src [[texture(0)]],
    texture2d<float, access::write> dst [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint dstW = dst.get_width();
    uint dstH = dst.get_height();
    if (gid.x >= dstW || gid.y >= dstH) {
        return;
    }
    uint srcW = max(src.get_width(), 1u);
    uint srcH = max(src.get_height(), 1u);
    uint sx = min((gid.x * srcW) / max(dstW, 1u), srcW - 1u);
    uint sy = min((gid.y * srcH) / max(dstH, 1u), srcH - 1u);
    float3 rgb = pzSanitize(src.read(uint2(sx, sy)).rgb);
    dst.write(float4(rgb, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Develop: linear WB + exposure normalization + gentle toe + soft shoulder.
// ---------------------------------------------------------------------------

kernel void processZeroDevelopKernel(
    texture2d<float, access::read> linearIn [[texture(0)]],
    constant ProcessZeroParams& p [[buffer(0)]],
    texture2d<float, access::write> linearOut [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= uint(p.geometry.x) || gid.y >= uint(p.geometry.y)) {
        return;
    }
    float3 rgb = pzSanitize(linearIn.read(gid).rgb);

    // 1. Pure linear white balance (blend of the scene gray-world gains toward unity)
    //    followed by scene-key exposure normalization (mid-gray -> 0.18).
    rgb *= max(p.whiteBalanceGains.xyz, float3(0.05f)) * max(p.whiteBalanceGains.w, 0.01f);
    rgb = pzSanitize(rgb);

    // 2. Gentle photographic toe: deep shadows are compressed slightly toward black
    //    (slope 0.75 at 0, exactly unity above the toe knee — mid-gray is untouched).
    float toeKnee = max(p.curve.y, 1.0e-4f);
    float toeStrength = clamp(p.curve.x, 0.0f, 0.5f);
    float3 t = clamp(rgb / toeKnee, float3(0.0f), float3(1.0f));
    float3 soft = t * t * (3.0f - 2.0f * t);
    rgb *= (float3(1.0f) - toeStrength * (float3(1.0f) - soft));

    // 3. Soft photographic shoulder: linear up to shoulderStart, then a C1-continuous
    //    rational roll-off that approaches shoulderCeiling (1.0) asymptotically.
    float shoulderStart = clamp(p.curve.z, 0.1f, 0.98f);
    float ceiling = max(p.curve.w, shoulderStart + 0.01f);
    float span = ceiling - shoulderStart;
    float3 over = max(rgb - float3(shoulderStart), float3(0.0f));
    float3 shouldered = min(rgb, float3(shoulderStart))
        + span * (over / (over + span));
    shouldered = pzSanitize(shouldered);

    linearOut.write(float4(shouldered, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Export: exact linear-to-sRGB OETF + honest organic grain (display space).
// ---------------------------------------------------------------------------

kernel void processZeroExportKernel(
    texture2d<float, access::read> linearIn [[texture(0)]],
    constant ProcessZeroParams& p [[buffer(0)]],
    texture2d<float, access::write> displayOut [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= uint(p.geometry.x) || gid.y >= uint(p.geometry.y)) {
        return;
    }
    float3 linear = clamp(pzSanitize(linearIn.read(gid).rgb), float3(0.0f), float3(1.0f));
    float3 srgb = float3(
        pzSrgbOETF(linear.x),
        pzSrgbOETF(linear.y),
        pzSrgbOETF(linear.z)
    );

    float amplitude = p.grain.x;
    if (p.grain.w > 0.5f && amplitude > 0.0f) {
        uint seedA = uint(max(p.grain.y, 0.0f));
        uint seedB = uint(max(p.grain.z, 0.0f));
        float luma = 0.2126f * srgb.r + 0.7152f * srgb.g + 0.0722f * srgb.b;
        // Luminance-weighted grain: strongest in midtones, zero at pure black / pure white.
        float weight = 0.25f + 0.75f * clamp(4.0f * luma * (1.0f - luma), 0.0f, 1.0f);
        float lumaNoise = pzGaussian(gid, seedA);
        float3 chromaNoise = float3(
            pzGaussian(gid, seedB),
            pzGaussian(gid, seedB + 17u),
            pzGaussian(gid, seedB + 43u)
        );
        // 80 % luminance grain + 20 % per-channel dye-cloud variation, ~0.012 amplitude (~3/255).
        float3 grain = (lumaNoise * 0.80f + chromaNoise * 0.20f) * (amplitude * weight);
        srgb = clamp(srgb + grain, float3(0.0f), float3(1.0f));
    }

    if (!isfinite(srgb.x) || !isfinite(srgb.y) || !isfinite(srgb.z)) {
        srgb = float3(0.0f);
    }
    displayOut.write(float4(clamp(srgb, float3(0.0f), float3(1.0f)), 1.0f), gid);
}
