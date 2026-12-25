#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Optical Stages 10 & 11 — Pull-Push background inpainting with
// structure-tensor line steering.
//
// Mirrors Tests/PythonReference/ref_optical_23.py:
//   Stage 10: foreground mask cutout (CoC < -0.5 px, 2 px safety dilation),
//             confidence-weighted multi-resolution Pull + anisotropic Push.
//   Stage 11: smoothed 2x2 structure tensor (Jxx, Jxy, Jyy) along hole
//             borders, diffused inward across pyramid levels, tangent
//             (cos phi, sin phi) line tracing weighted by coherence.
//
// Kernel list:
//   inpaintMaskKernel          — Stage 10 hole mask from signed CoC (< -0.5, dilated).
//   inpaintAlphaHoleKernel     — Stage 19 localized behind-layer hole mask from alpha.
//   inpaintCoverageKernel      — hole mask -> confidence coverage (1 - hole).
//   inpaintPullLevelKernel     — Pull: 2x2 confidence-weighted premultiplied downsample.
//   inpaintCoarsestFillKernel  — fill remaining coarsest holes with valid mean.
//   inpaintPushLevelKernel     — anisotropic Push: tangent-steered taps + confidence blend.
//   inpaintGaussianH / V       — separable Gaussian blur (real weights buffer).
//   inpaintLumaKernel          — Rec.709 luminance extraction.
//   inpaintRangePartialsKernel / inpaintRangeFinalizeKernel — luma min/max reduction.
//   inpaintTensorRawKernel     — gradient + masked structure tensor (gx^2, gxgy, gy^2, valid).
//   inpaintTensorCombineKernel — normalized convolution blur vs pull-push fill.
//   inpaintOrientationKernel   — eigen decomposition -> tangent, coherence, phi.
//   inpaintTraceKernel         — Stage 11 bidirectional tangent line tracing.
// ===========================================================================

static inline float4 inpSampleBilinear(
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
    int x1 = x0 + 1;
    int y1 = y0 + 1;
    int cx0 = min(max(x0, 0), w - 1);
    int cx1 = min(max(x1, 0), w - 1);
    int cy0 = min(max(y0, 0), h - 1);
    int cy1 = min(max(y1, 0), h - 1);
    float4 v00 = tex.read(uint2(uint(cx0), uint(cy0)));
    float4 v10 = tex.read(uint2(uint(cx1), uint(cy0)));
    float4 v01 = tex.read(uint2(uint(cx0), uint(cy1)));
    float4 v11 = tex.read(uint2(uint(cx1), uint(cy1)));
    return mix(mix(v00, v10, tx), mix(v01, v11, tx), ty);
}

static inline float inpSampleBilinearScalar(
    texture2d<float, access::read> tex,
    float2 p
) {
    return inpSampleBilinear(tex, p).r;
}

// ---------------------------------------------------------------------------
// Stage 10: foreground mask cutout from signed CoC (< -0.5 px, safety dilation)
// ---------------------------------------------------------------------------

kernel void inpaintMaskKernel(
    texture2d<float, access::read> cocTexture [[texture(0)]],
    constant InpaintUniforms& u [[buffer(0)]],
    texture2d<float, access::write> holeMask [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int w = int(width);
    int h = int(height);
    int px = int(gid.x);
    int py = int(gid.y);
    int radius = max(int(u.stage.y), 0);
    float threshold = u.options.x;
    float minCoc = 3.4e38f;
    for (int dy = -radius; dy <= radius; ++dy) {
        int sy = min(max(py + dy, 0), h - 1);
        for (int dx = -radius; dx <= radius; ++dx) {
            int sx = min(max(px + dx, 0), w - 1);
            minCoc = min(minCoc, cocTexture.read(uint2(uint(sx), uint(sy))).r);
        }
    }
    float hole = (minCoc < threshold) ? 1.0f : 0.0f;
    holeMask.write(float4(hole, 0.0f, 0.0f, 1.0f), gid);
}

// Localized behind-layer hole mask from soft alpha:
//   behind_hole = dilate(alpha > 0.01, iterations=2) && (alpha < 0.5)
kernel void inpaintAlphaHoleKernel(
    texture2d<float, access::read> fgAlphaTexture [[texture(0)]],
    constant InpaintUniforms& u [[buffer(0)]],
    texture2d<float, access::write> holeMask [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int w = int(width);
    int h = int(height);
    int px = int(gid.x);
    int py = int(gid.y);
    int radius = max(int(u.stage.y), 0);
    float maxAlpha = 0.0f;
    for (int dy = -radius; dy <= radius; ++dy) {
        int sy = min(max(py + dy, 0), h - 1);
        for (int dx = -radius; dx <= radius; ++dx) {
            int sx = min(max(px + dx, 0), w - 1);
            maxAlpha = max(maxAlpha, fgAlphaTexture.read(uint2(uint(sx), uint(sy))).a);
        }
    }
    float centerAlpha = fgAlphaTexture.read(gid).a;
    float hole = (maxAlpha > 0.01f && centerAlpha < 0.5f) ? 1.0f : 0.0f;
    holeMask.write(float4(hole, 0.0f, 0.0f, 1.0f), gid);
}

kernel void inpaintCoverageKernel(
    texture2d<float, access::read> holeMask [[texture(0)]],
    constant InpaintUniforms& u [[buffer(0)]],
    texture2d<float, access::write> coverage [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    float hole = clamp(holeMask.read(gid).r, 0.0f, 1.0f);
    coverage.write(float4(1.0f - hole, 0.0f, 0.0f, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Stage 10: Pull — confidence-weighted 2x2 box downsample
// ---------------------------------------------------------------------------

kernel void inpaintPullLevelKernel(
    texture2d<float, access::read> srcColor [[texture(0)]],
    texture2d<float, access::read> srcCov [[texture(1)]],
    constant InpaintUniforms& u [[buffer(0)]],
    texture2d<float, access::write> dstColor [[texture(2)]],
    texture2d<float, access::write> dstCov [[texture(3)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint dstW = u.image.z;
    uint dstH = u.image.w;
    if (gid.x >= dstW || gid.y >= dstH) {
        return;
    }
    int srcW = int(srcColor.get_width());
    int srcH = int(srcColor.get_height());
    float4 premul = float4(0.0f, 0.0f, 0.0f, 0.0f);
    float covSum = 0.0f;
    for (int dy = 0; dy < 2; ++dy) {
        int sy = min(int(gid.y) * 2 + dy, srcH - 1);
        for (int dx = 0; dx < 2; ++dx) {
            int sx = min(int(gid.x) * 2 + dx, srcW - 1);
            uint2 sp = uint2(uint(sx), uint(sy));
            float cov = clamp(srcCov.read(sp).r, 0.0f, 1.0f);
            float4 color = srcColor.read(sp);
            premul += color * cov;
            covSum += cov;
        }
    }
    premul *= 0.25f;
    float covD = clamp(covSum * 0.25f, 0.0f, 1.0f);
    float4 avg = (covD > 1e-8f) ? (premul / covD) : float4(0.0f, 0.0f, 0.0f, 0.0f);
    dstColor.write(avg, gid);
    dstCov.write(float4(covD, 0.0f, 0.0f, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Stage 10: coarsest-level hole fill with the valid-pixel mean
// ---------------------------------------------------------------------------

kernel void inpaintCoarsestFillKernel(
    texture2d<float, access::read> colorTexture [[texture(0)]],
    texture2d<float, access::read> covTexture [[texture(1)]],
    constant InpaintUniforms& u [[buffer(0)]],
    texture2d<float, access::write> outputTexture [[texture(2)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid != 0u) {
        return;
    }
    uint w = u.image.x;
    uint h = u.image.y;
    float4 sum = float4(0.0f, 0.0f, 0.0f, 0.0f);
    float count = 0.0f;
    for (uint y = 0; y < h; ++y) {
        for (uint x = 0; x < w; ++x) {
            uint2 p = uint2(x, y);
            float cov = covTexture.read(p).r;
            if (cov > 1e-8f) {
                sum += colorTexture.read(p);
                count += 1.0f;
            }
        }
    }
    float4 mean = (count > 0.0f) ? (sum / count) : float4(0.0f, 0.0f, 0.0f, 0.0f);
    for (uint y = 0; y < h; ++y) {
        for (uint x = 0; x < w; ++x) {
            uint2 p = uint2(x, y);
            float cov = covTexture.read(p).r;
            float4 value = (cov > 1e-8f) ? colorTexture.read(p) : mean;
            outputTexture.write(value, p);
        }
    }
}

// ---------------------------------------------------------------------------
// Stage 10/11: anisotropic Push — upsample coarse fill, steer taps along the
// dominant edge tangent weighted by coherence, blend with known level color.
// ---------------------------------------------------------------------------

kernel void inpaintPushLevelKernel(
    texture2d<float, access::read> coarseColor [[texture(0)]],
    texture2d<float, access::read> levelColor [[texture(1)]],
    texture2d<float, access::read> levelCov [[texture(2)]],
    texture2d<float, access::read> orientation [[texture(3)]],
    constant InpaintUniforms& u [[buffer(0)]],
    texture2d<float, access::write> dstColor [[texture(4)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint dstW = u.image.x;
    uint dstH = u.image.y;
    if (gid.x >= dstW || gid.y >= dstH) {
        return;
    }
    uint coarseW = coarseColor.get_width();
    uint coarseH = coarseColor.get_height();
    float scaleX = float(coarseW) / float(max(dstW, 1u));
    float scaleY = float(coarseH) / float(max(dstH, 1u));
    float2 p = float2(float(gid.x), float(gid.y)) + 0.5f;
    float2 cp = float2(p.x * scaleX - 0.5f, p.y * scaleY - 0.5f);
    float4 up = inpSampleBilinear(coarseColor, cp);
    float cov = clamp(levelCov.read(gid).r, 0.0f, 1.0f);
    float holeW = 1.0f - cov;

    // Anisotropic steering taps along the dominant edge tangent (cos phi, sin phi).
    if ((u.stage.x & 1u) != 0u && holeW > 1e-4f) {
        uint fullW = orientation.get_width();
        uint fullH = orientation.get_height();
        float fullScaleX = float(fullW) / float(max(dstW, 1u));
        float fullScaleY = float(fullH) / float(max(dstH, 1u));
        float2 op = float2(p.x * fullScaleX - 0.5f, p.y * fullScaleY - 0.5f);
        float4 orient = inpSampleBilinear(orientation, op);
        float2 tangent = float2(orient.x, orient.y);
        float coherence = clamp(orient.z, 0.0f, 1.0f);
        float tlen = length(tangent);
        if (tlen > 1e-5f && coherence > 1e-3f) {
            tangent /= tlen;
            float steerPx = max(u.options.y, 0.25f);
            float2 delta = float2(tangent.x * steerPx * scaleX, tangent.y * steerPx * scaleY);
            float4 c1 = inpSampleBilinear(coarseColor, cp + delta);
            float4 c2 = inpSampleBilinear(coarseColor, cp - delta);
            float4 steered = 0.5f * (c1 + c2);
            float wSteer = clamp(coherence * holeW * 0.85f, 0.0f, 1.0f);
            up = mix(up, steered, wSteer);
        }
    }

    float4 known = levelColor.read(gid);
    float4 result = known * cov + up * (1.0f - cov);
    if (isnan(result.x) || isnan(result.y) || isnan(result.z) ||
        isinf(result.x) || isinf(result.y) || isinf(result.z)) {
        result = up;
    }
    dstColor.write(result, gid);
}

// ---------------------------------------------------------------------------
// Real separable Gaussian blur (weights supplied by Swift, normalized)
// ---------------------------------------------------------------------------

kernel void inpaintGaussianH(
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

kernel void inpaintGaussianV(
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
// Stage 11: structure tensor
// ---------------------------------------------------------------------------

kernel void inpaintLumaKernel(
    texture2d<float, access::read> rgbTexture [[texture(0)]],
    constant InpaintUniforms& u [[buffer(0)]],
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

kernel void inpaintRangePartialsKernel(
    texture2d<float, access::read> lumaTexture [[texture(0)]],
    constant InpaintUniforms& u [[buffer(0)]],
    device float2* partials [[buffer(1)]],
    uint groupId [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]])
{
    const uint groupSize = 256u;
    uint total = u.image.x * u.image.y;
    uint index = groupId * groupSize + tid;
    float lo = 3.4e38f;
    float hi = -3.4e38f;
    if (index < total) {
        uint width = max(u.image.x, 1u);
        uint x = index % width;
        uint y = index / width;
        float value = lumaTexture.read(uint2(x, y)).r;
        if (isfinite(value)) {
            lo = value;
            hi = value;
        }
    }
    threadgroup float sharedLo[256];
    threadgroup float sharedHi[256];
    sharedLo[tid] = lo;
    sharedHi[tid] = hi;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 128u; stride > 0u; stride >>= 1u) {
        if (tid < stride) {
            sharedLo[tid] = min(sharedLo[tid], sharedLo[tid + stride]);
            sharedHi[tid] = max(sharedHi[tid], sharedHi[tid + stride]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0u) {
        partials[groupId] = float2(sharedLo[0], sharedHi[0]);
    }
}

kernel void inpaintRangeFinalizeKernel(
    device const float2* partials [[buffer(0)]],
    constant uint& groupCount [[buffer(1)]],
    device float2* rangeOut [[buffer(2)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid != 0u) {
        return;
    }
    float lo = 3.4e38f;
    float hi = -3.4e38f;
    for (uint i = 0; i < groupCount; ++i) {
        float2 p = partials[i];
        lo = min(lo, p.x);
        hi = max(hi, p.y);
    }
    if (!isfinite(lo) || !isfinite(hi) || hi < lo) {
        lo = 0.0f;
        hi = 1.0f;
    }
    rangeOut[0] = float2(lo, hi);
}

kernel void inpaintTensorRawKernel(
    texture2d<float, access::read> lumaTexture [[texture(0)]],
    texture2d<float, access::read> holeTexture [[texture(1)]],
    device const float2* range [[buffer(0)]],
    constant InpaintUniforms& u [[buffer(1)]],
    texture2d<float, access::write> tensorOut [[texture(2)]],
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
    float lo = range[0].x;
    float invRange = 1.0f / max(range[0].y - lo, 1e-6f);
    float center = (lumaTexture.read(gid).r - lo) * invRange;
    int xm = max(x - 1, 0);
    int xp = min(x + 1, w - 1);
    int ym = max(y - 1, 0);
    int yp = min(y + 1, h - 1);
    float lxm = (lumaTexture.read(uint2(uint(xm), gid.y)).r - lo) * invRange;
    float lxp = (lumaTexture.read(uint2(uint(xp), gid.y)).r - lo) * invRange;
    float lym = (lumaTexture.read(uint2(gid.x, uint(ym))).r - lo) * invRange;
    float lyp = (lumaTexture.read(uint2(gid.x, uint(yp))).r - lo) * invRange;

    float gx;
    if (x == 0) {
        gx = lxp - center;
    } else if (x == w - 1) {
        gx = center - lxm;
    } else {
        gx = 0.5f * (lxp - lxm);
    }
    float gy;
    if (y == 0) {
        gy = lyp - center;
    } else if (y == h - 1) {
        gy = center - lym;
    } else {
        gy = 0.5f * (lyp - lym);
    }
    float hole = clamp(holeTexture.read(gid).r, 0.0f, 1.0f);
    float valid = 1.0f - hole;
    tensorOut.write(float4(gx * gx * valid, gx * gy * valid, gy * gy * valid, valid), gid);
}

kernel void inpaintTensorCombineKernel(
    texture2d<float, access::read> blurredTensor [[texture(0)]],
    texture2d<float, access::read> pullPushTensor [[texture(1)]],
    constant InpaintUniforms& u [[buffer(0)]],
    texture2d<float, access::write> combined [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    float4 blurred = blurredTensor.read(gid);
    float wBlur = blurred.a;
    float4 fallback = pullPushTensor.read(gid);
    float3 value;
    if (wBlur >= 1e-4f) {
        value = blurred.rgb / max(wBlur, 1e-6f);
    } else {
        value = fallback.rgb;
    }
    if (!isfinite(value.x) || !isfinite(value.y) || !isfinite(value.z)) {
        value = fallback.rgb;
    }
    combined.write(float4(value, 0.0f), gid);
}

kernel void inpaintOrientationKernel(
    texture2d<float, access::read> tensorTexture [[texture(0)]],
    constant InpaintUniforms& u [[buffer(0)]],
    texture2d<float, access::write> orientationTexture [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    float3 j = tensorTexture.read(gid).rgb;
    float trace = j.x + j.y;
    float diff = j.x - j.y;
    float root = sqrt(diff * diff + 4.0f * j.z * j.z);
    float lam1 = 0.5f * (trace + root);
    float lam2 = 0.5f * (trace - root);
    float phi = 0.5f * atan2(2.0f * j.z, diff);
    float nx = cos(phi);
    float ny = sin(phi);
    float tx = -ny;
    float ty = nx;
    float coherence = (lam1 - lam2) / max(lam1 + lam2 + 1e-9f, 1e-9f);
    if (!isfinite(coherence)) {
        coherence = 0.0f;
    }
    orientationTexture.write(float4(tx, ty, clamp(coherence, 0.0f, 1.0f), phi), gid);
}

// ---------------------------------------------------------------------------
// Stage 11: bidirectional tangent line tracing (anisotropic structure fill)
// ---------------------------------------------------------------------------

kernel void inpaintTraceKernel(
    texture2d<float, access::read> srcTexture [[texture(0)]],
    texture2d<float, access::read> baseTexture [[texture(1)]],
    texture2d<float, access::read> orientTexture [[texture(2)]],
    texture2d<float, access::read> holeTexture [[texture(3)]],
    constant InpaintUniforms& u [[buffer(0)]],
    texture2d<float, access::write> outputTexture [[texture(4)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float hole = holeTexture.read(gid).r;
    float4 source = srcTexture.read(gid);
    if (hole <= 0.5f) {
        outputTexture.write(float4(max(source.rgb, float3(0.0f)), 1.0f), gid);
        return;
    }
    float4 baseSample = baseTexture.read(gid);
    float3 baseRgb = max(baseSample.rgb, float3(0.0f));
    float4 orient = orientTexture.read(gid);
    float2 t0 = float2(orient.x, orient.y);
    float coherence = clamp(orient.z, 0.0f, 1.0f);
    float stepLen = max(u.options.y, 0.1f);
    int maxSteps = max(int(u.tensor.z), 1);
    float W = float(width);
    float H = float(height);
    float2 p = float2(float(gid.x), float(gid.y)) + 0.5f;

    float3 hitColor[2];
    float hitDist[2];
    bool hitFlag[2];
    for (int wi = 0; wi < 2; ++wi) {
        hitColor[wi] = baseRgb;
        hitDist[wi] = 1e9f;
        hitFlag[wi] = false;
        float walkSign = (wi == 0) ? 1.0f : -1.0f;
        float2 dir = t0 * walkSign;
        float dl = length(dir);
        if (dl < 1e-6f) {
            dir = float2(walkSign, 0.0f);
        } else {
            dir /= dl;
        }
        float2 pos = p + dir * stepLen;
        for (int stepIndex = 0; stepIndex < maxSteps; ++stepIndex) {
            if (pos.x < 0.5f || pos.x > W - 0.5f || pos.y < 0.5f || pos.y > H - 0.5f) {
                break;
            }
            float2 tp = pos - 0.5f;
            float4 o = inpSampleBilinear(orientTexture, tp);
            float2 t = float2(o.x, o.y);
            float dotv = t.x * dir.x + t.y * dir.y;
            if (dotv < 0.0f) {
                t = -t;
            }
            float tl = length(t);
            if (tl > 1e-6f) {
                dir = t / tl;
            }
            float holeValue = inpSampleBilinearScalar(holeTexture, tp);
            if (holeValue < 0.5f) {
                float2 hp = clamp(pos + dir - 0.5f, float2(0.0f, 0.0f), float2(W - 1.001f, H - 1.001f));
                float4 c = inpSampleBilinear(srcTexture, hp);
                hitColor[wi] = max(c.rgb, float3(0.0f));
                hitDist[wi] = float(stepIndex + 1) * stepLen;
                hitFlag[wi] = true;
                break;
            }
            pos += dir * stepLen;
        }
    }

    bool fwdHit = hitFlag[0];
    bool bwdHit = hitFlag[1];
    bool anyHit = fwdHit || bwdHit;
    float3 traced = baseRgb;
    if (fwdHit && bwdHit) {
        float wf = hitDist[1] / max(hitDist[0] + hitDist[1], 1e-6f);
        traced = hitColor[0] * wf + hitColor[1] * (1.0f - wf);
    } else if (fwdHit) {
        traced = hitColor[0];
    } else if (bwdHit) {
        traced = hitColor[1];
    }
    float wTrace = clamp(coherence * u.options.z + 0.10f, 0.0f, 1.0f);
    float agree = 0.0f;
    if (fwdHit && bwdHit) {
        float3 delta = hitColor[0] - hitColor[1];
        float rel = length(delta) / (length(hitColor[0]) + length(hitColor[1]) + 0.05f);
        float sigmaA = max(u.options.w, 1e-4f);
        agree = exp(-(rel * rel) / (sigmaA * sigmaA));
    } else if (anyHit) {
        agree = 0.35f;
    }
    wTrace = anyHit ? (wTrace * agree) : 0.0f;
    float3 result = baseRgb * (1.0f - wTrace) + traced * wTrace;
    if (!isfinite(result.x) || !isfinite(result.y) || !isfinite(result.z)) {
        result = baseRgb;
    }
    outputTexture.write(float4(max(result, float3(0.0f)), 1.0f), gid);
}
