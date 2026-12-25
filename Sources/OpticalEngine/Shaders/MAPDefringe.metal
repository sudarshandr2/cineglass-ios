#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Optical Stage 17 — MAP silhouette color decomposition & soft-alpha
// defringing.
//
// Mirrors Tests/PythonReference/ref_optical_23.py (map_defringe):
//   1. definite foreground = layer mask eroded by bandRadius (fallback: the
//      full layer mask when the eroded core is empty).
//   2. local foreground color prior F_hat via normalized Gaussian convolution
//      (sigma = statsSigma) over definite pixels; far pixels fall back to the
//      global foreground mean.
//   3. band = dilated mask minus eroded mask; alpha projects (C_obs - B) onto
//      (F_hat - B), clamped to [0, 1]. Defringe is applied ONLY inside the narrow
//      silhouette transition band with 0.05 < alpha < 0.95.
//   4. Regularized, color-bounded MAP solve inside that band:
//      F* = (alpha (C - (1 - alpha) B) + lambda F_hat) / (alpha^2 + lambda),
//      hard-clamped per channel to the color hull spanned by the observation and
//      the pure-foreground prior [0.85 min(C, F_hat), 1.15 max(C, F_hat)].
//      The bound makes it impossible for MAP defringe to synthesize out-of-gamut
//      neon red / magenta (negative channels clamped to 0 while others stay > 0)
//      from a bright backlit background. Pure-foreground interior pixels ALWAYS
//      keep their exact observed scene-linear color C_obs untouched, and
//      near-pure band pixels (alpha >= 0.95) also pass C_obs through unchanged.
//
// Kernel list:
//   mapDefringeMorphKernel        — Chebyshev dilation/erosion, flags, packed (C*def, def).
//   mapDefringeMeanPartialsKernel — threadgroup reduction of packed foreground stats.
//   mapDefringeMeanFinalizeKernel — global foreground mean buffer.
//   mapDefringeGaussianH / V      — separable Gaussian blur (real weights buffer).
//   mapDefringeSolveKernel        — alpha projection + MAP F solve (rgb=F, a=alpha).
//   mapDefringePremulKernel       — premultiplied layer RGBA = (F * alpha, alpha).
// ===========================================================================

kernel void mapDefringeMorphKernel(
    texture2d<float, access::read> obsTexture [[texture(0)]],
    texture2d<uint, access::read> layerTexture [[texture(1)]],
    constant MAPDefringeUniforms& u [[buffer(0)]],
    texture2d<float, access::write> flagsTexture [[texture(2)]],
    texture2d<float, access::write> packedTexture [[texture(3)]],
    device atomic_uint* definiteCount [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int w = int(width);
    int h = int(height);
    int x = int(gid.x);
    int y = int(gid.y);
    int radius = max(int(u.image.z), 1);
    uint activeLayer = u.layer.x;
    bool useMaskAsDefinite = (u.layer.y & 1u) != 0u;

    bool inMask = layerTexture.read(gid).r == activeLayer;
    bool dilated = false;
    bool eroded = true;
    for (int dy = -radius; dy <= radius; ++dy) {
        int sy = min(max(y + dy, 0), h - 1);
        for (int dx = -radius; dx <= radius; ++dx) {
            int sx = min(max(x + dx, 0), w - 1);
            bool neighbor = layerTexture.read(uint2(uint(sx), uint(sy))).r == activeLayer;
            if (neighbor) {
                dilated = true;
            } else {
                eroded = false;
            }
        }
    }
    bool definite = useMaskAsDefinite ? inMask : eroded;
    bool band = dilated && !eroded;

    flagsTexture.write(float4(
        dilated ? 1.0f : 0.0f,
        eroded ? 1.0f : 0.0f,
        band ? 1.0f : 0.0f,
        definite ? 1.0f : 0.0f
    ), gid);
    float3 obs = max(obsTexture.read(gid).rgb, float3(0.0f));
    float definiteWeight = definite ? 1.0f : 0.0f;
    packedTexture.write(float4(obs * definiteWeight, definiteWeight), gid);
    if (definite) {
        atomic_fetch_add_explicit(definiteCount, 1u, memory_order_relaxed);
    }
}

kernel void mapDefringeMeanPartialsKernel(
    texture2d<float, access::read> packedTexture [[texture(0)]],
    constant MAPDefringeUniforms& u [[buffer(0)]],
    device float4* partials [[buffer(1)]],
    uint groupId [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]])
{
    const uint groupSize = 256u;
    uint width = u.image.x;
    uint height = u.image.y;
    uint total = width * height;
    uint index = groupId * groupSize + tid;
    float4 value = float4(0.0f, 0.0f, 0.0f, 0.0f);
    if (index < total) {
        uint x = index % max(width, 1u);
        uint y = index / max(width, 1u);
        value = packedTexture.read(uint2(x, y));
    }
    threadgroup float sharedR[256];
    threadgroup float sharedG[256];
    threadgroup float sharedB[256];
    threadgroup float sharedA[256];
    sharedR[tid] = value.x;
    sharedG[tid] = value.y;
    sharedB[tid] = value.z;
    sharedA[tid] = value.w;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 128u; stride > 0u; stride >>= 1u) {
        if (tid < stride) {
            sharedR[tid] += sharedR[tid + stride];
            sharedG[tid] += sharedG[tid + stride];
            sharedB[tid] += sharedB[tid + stride];
            sharedA[tid] += sharedA[tid + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0u) {
        partials[groupId] = float4(sharedR[0], sharedG[0], sharedB[0], sharedA[0]);
    }
}

kernel void mapDefringeMeanFinalizeKernel(
    device const float4* partials [[buffer(0)]],
    constant uint& groupCount [[buffer(1)]],
    device float4* meanOut [[buffer(2)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid != 0u) {
        return;
    }
    float4 sum = float4(0.0f, 0.0f, 0.0f, 0.0f);
    for (uint i = 0; i < groupCount; ++i) {
        sum += partials[i];
    }
    meanOut[0] = sum;
}

kernel void mapDefringeGaussianH(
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

kernel void mapDefringeGaussianV(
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

kernel void mapDefringeSolveKernel(
    texture2d<float, access::read> obsTexture [[texture(0)]],
    texture2d<float, access::read> backgroundTexture [[texture(1)]],
    texture2d<float, access::read> flagsTexture [[texture(2)]],
    texture2d<float, access::read> blurredPackedTexture [[texture(3)]],
    device const float4* meanBuffer [[buffer(0)]],
    constant MAPDefringeUniforms& u [[buffer(1)]],
    texture2d<float, access::write> outputTexture [[texture(4)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    float4 flags = flagsTexture.read(gid);
    bool definite = flags.a > 0.5f;
    bool band = flags.b > 0.5f;

    float4 blurred = blurredPackedTexture.read(gid);
    float wBlur = blurred.a;
    float4 meanRec = meanBuffer[0];
    float3 fallback = meanRec.rgb / max(meanRec.a, 1e-6f);
    float3 fHat;
    if (wBlur >= 1e-3f) {
        fHat = blurred.rgb / max(wBlur, 1e-6f);
    } else {
        fHat = fallback;
    }
    fHat = max(fHat, float3(0.0f));

    float3 obs = max(obsTexture.read(gid).rgb, float3(0.0f));
    float3 bg = max(backgroundTexture.read(gid).rgb, float3(0.0f));
    float3 diff = fHat - bg;
    float denom = dot(diff, diff) + 1e-8f;
    float alphaRaw = clamp(dot(obs - bg, diff) / denom, 0.0f, 1.0f);

    // Regularized, color-bounded MAP unmixing (Stage 17 fix):
    //  * Definite foreground interior keeps the exact source linear color C_obs.
    //  * Only the narrow silhouette transition band (0.05 < alpha < 0.95) is unmixed.
    //  * The Tikhonov solve is weighted toward the pure-foreground prior F_hat and
    //    hard-clamped per channel to the color hull of the observation and the prior
    //    (15% headroom). A bright backlit background can therefore never push a channel
    //    far negative (clamped to 0 while R/B spike, inventing neon magenta / red that
    //    does not exist in the source image).
    float3 fgOut = fHat;
    float alphaOut = 0.0f;
    if (definite) {
        fgOut = obs;
        alphaOut = 1.0f;
    } else if (band) {
        alphaOut = alphaRaw;
        if (alphaRaw >= 0.95f) {
            // Nearly pure foreground: pass the observed linear color through untouched.
            fgOut = obs;
        } else if (alphaRaw <= 0.05f) {
            // Pure background transition: zero coverage, keep the foreground prior color.
            fgOut = fHat;
            alphaOut = 0.0f;
        } else {
            float lambda = max(u.params.x, 1e-4f);
            float3 cMinus = obs - (1.0f - alphaRaw) * bg;
            float3 fMap = (alphaRaw * cMinus + lambda * fHat) / (alphaRaw * alphaRaw + lambda);
            float3 lo = max(min(obs, fHat) * 0.85f, float3(0.0f));
            float3 hi = max(max(obs, fHat) * 1.15f, float3(0.0f));
            fgOut = clamp(fMap, lo, hi);
            if (!isfinite(fgOut.x) || !isfinite(fgOut.y) || !isfinite(fgOut.z)) {
                fgOut = clamp(fHat, lo, hi);
            }
        }
    }
    outputTexture.write(float4(max(fgOut, float3(0.0f)), clamp(alphaOut, 0.0f, 1.0f)), gid);
}

kernel void mapDefringePremulKernel(
    texture2d<float, access::read> filledTexture [[texture(0)]],
    texture2d<float, access::read> cleanAlphaTexture [[texture(1)]],
    constant MAPDefringeUniforms& u [[buffer(0)]],
    texture2d<float, access::write> premulTexture [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    float3 rgb = max(filledTexture.read(gid).rgb, float3(0.0f));
    float alpha = clamp(cleanAlphaTexture.read(gid).a, 0.0f, 1.0f);
    premulTexture.write(float4(rgb * alpha, alpha), gid);
}
