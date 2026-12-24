#include "FilmCommon.h"

// ===========================================================================
// Film V2 — Steps 7, 8, 9, 10:
//   7. Per-layer negative H&D logistic characteristic curves (gamma 0.60)
//   8. DIR couplers: edge adjacency (Gaussian difference in density space) +
//      density-dependent 3x3 interlayer coupling
//   9. Physical film grain in negative density space:
//      sigma_c = grainSigma_c * grainScale * sqrt(max(D_c, dMin))
//      with clumped unit-variance noise (scipy-compatible reflect Gaussian)
//  10. Optional negative-stage fade (base+fog lift + shoulder softening)
// plus the GPU reduction that derives automatic R/G/B printer lights from
// the faded negative density.
// ===========================================================================

kernel void negativeCurveKernel(
    texture2d<float, access::read> exposure [[texture(0)]],
    texture2d<float, access::write> densityOut [[texture(1)]],
    constant NegativeCurveParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= densityOut.get_width() || gid.y >= densityOut.get_height()) {
        return;
    }
    float3 e = max(exposure.read(gid).rgb, float3(0.0f));
    float3 logE = float3(log10(max(e.r, 1e-8f)),
                         log10(max(e.g, 1e-8f)),
                         log10(max(e.b, 1e-8f)));
    float3 gamma = params.gamma.xyz;
    float3 dMin = params.dMin.xyz;
    float3 dMax = params.dMax.xyz;
    float3 logERef = params.logERef.xyz;

    float3 deltaD = max(dMax - dMin, float3(1e-9f));
    float3 k = 4.0f * gamma / deltaD;
    float3 x = logE - logERef;
    float3 z = clamp(-k * x, float3(-60.0f), float3(60.0f));
    float3 y = 1.0f / (1.0f + exp(z));
    float3 density = dMin + deltaD * y;
    densityOut.write(float4(density, 1.0f), gid);
}

kernel void gaussianBlurRGBH_Kernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    device const float* weights [[buffer(0)]],
    constant GaussianBlurParams& params [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = params.geometry.x;
    uint height = params.geometry.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int radius = int(params.geometry.z);
    int w = int(width);
    int mode = int(params.geometry.w);
    float3 sum = float3(0.0f);
    for (int k = -radius; k <= radius; ++k) {
        int sx = filmGaussianSampleIndex(int(gid.x) + k, w, mode);
        float weight = weights[k + radius];
        float3 value = input.read(uint2(uint(sx), gid.y)).rgb;
        sum += value * weight;
    }
    output.write(float4(sum, 1.0f), gid);
}

kernel void gaussianBlurRGBV_Kernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    device const float* weights [[buffer(0)]],
    constant GaussianBlurParams& params [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = params.geometry.x;
    uint height = params.geometry.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int radius = int(params.geometry.z);
    int h = int(height);
    int mode = int(params.geometry.w);
    float3 sum = float3(0.0f);
    for (int k = -radius; k <= radius; ++k) {
        int sy = filmGaussianSampleIndex(int(gid.y) + k, h, mode);
        float weight = weights[k + radius];
        float3 value = input.read(uint2(gid.x, uint(sy))).rgb;
        sum += value * weight;
    }
    output.write(float4(sum, 1.0f), gid);
}

kernel void dirInterlayerKernel(
    texture2d<float, access::read> density [[texture(0)]],
    texture2d<float, access::read> blurred [[texture(1)]],
    texture2d<float, access::write> output [[texture(2)]],
    constant DirCouplerParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
        return;
    }
    float3 d = density.read(gid).rgb;
    float3 b = blurred.read(gid).rgb;
    float edgeStrength = params.options.x;
    float modulation = params.options.y;

    float3 edge = d + edgeStrength * (d - b);
    float3 out = edge;
    if (modulation != 0.0f) {
        float meanD = (edge.r + edge.g + edge.b) / 3.0f;
        float meanDMin = params.options.z;
        float meanDeltaD = max(params.options.w, 1e-9f);
        float t = clamp((meanD - meanDMin) / meanDeltaD, 0.0f, 1.0f);
        float3 coupled = filmMulRows(params.row0, params.row1, params.row2, edge);
        out = edge + modulation * t * coupled;
    }
    out = clamp(out, float3(0.02f), float3(4.0f));
    output.write(float4(out, 1.0f), gid);
}

kernel void grainSeedKernel(
    texture2d<float, access::write> noiseOut [[texture(0)]],
    constant GrainParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= noiseOut.get_width() || gid.y >= noiseOut.get_height()) {
        return;
    }
    uint seed = params.source.x;
    float r = filmGaussianFromHash(seed, gid.x, gid.y, 0u);
    float g = filmGaussianFromHash(seed, gid.x, gid.y, 1u);
    float b = filmGaussianFromHash(seed, gid.x, gid.y, 2u);
    noiseOut.write(float4(r, g, b, 1.0f), gid);
}

kernel void grainStatsKernel(
    texture2d<float, access::read> noise [[texture(0)]],
    device GrainStatsPartial* partials [[buffer(0)]],
    constant ReductionParams& rp [[buffer(1)]],
    uint gid [[thread_position_in_grid]])
{
    uint totalThreads = rp.info.x;
    uint pixelCount = rp.info.y;
    if (gid >= totalThreads) {
        return;
    }
    uint width = noise.get_width();
    float4 sum = float4(0.0f);
    float4 sumSq = float4(0.0f);
    for (uint idx = gid; idx < pixelCount; idx += totalThreads) {
        uint x = idx % width;
        uint y = idx / width;
        float4 value = float4(noise.read(uint2(x, y)).rgb, 0.0f);
        sum += value;
        sumSq += value * value;
    }
    partials[gid].sum = sum;
    partials[gid].sumSq = sumSq;
}

kernel void grainStatsFinalizeKernel(
    device const GrainStatsPartial* partials [[buffer(0)]],
    device GrainStatsResult* resultOut [[buffer(1)]],
    constant ReductionParams& rp [[buffer(2)]])
{
    uint totalThreads = rp.info.x;
    float n = max(float(rp.info.y), 1.0f);
    float4 sum = float4(0.0f);
    float4 sumSq = float4(0.0f);
    for (uint i = 0; i < totalThreads; ++i) {
        sum += partials[i].sum;
        sumSq += partials[i].sumSq;
    }
    float4 mean = sum / n;
    float4 variance = max(sumSq / n - mean * mean, float4(0.0f));
    float4 noiseStd = sqrt(variance);
    resultOut[0].mean = mean;
    resultOut[0].std = noiseStd;
}

kernel void grainApplyKernel(
    texture2d<float, access::read> density [[texture(0)]],
    texture2d<float, access::read> noise [[texture(1)]],
    texture2d<float, access::write> output [[texture(2)]],
    constant GrainParams& params [[buffer(0)]],
    device const GrainStatsResult* stats [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
        return;
    }
    float3 d = density.read(gid).rgb;
    float3 n = noise.read(gid).rgb;
    float3 std = stats[0].std.rgb;
    float3 normalized = float3(
        std.r > 1e-9f ? n.r / std.r : n.r,
        std.g > 1e-9f ? n.g / std.g : n.g,
        std.b > 1e-9f ? n.b / std.b : n.b
    );
    float dFloor = params.sigma.w;
    float grainScale = params.options.x;
    float3 amplitude = params.sigma.xyz * grainScale * sqrt(max(d, float3(dFloor)));
    float3 out = d + amplitude * normalized;
    output.write(float4(out, 1.0f), gid);
}

kernel void negativeFadeKernel(
    texture2d<float, access::read> density [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant NegativeFadeParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
        return;
    }
    float3 d = density.read(gid).rgb;
    float3 out = d;
    if (params.options.z > 0.5f) {
        float3 lifted = d + params.fogLift.rgb;
        float shoulder = params.options.x;
        float knee = params.options.y;
        out = float3(
            filmFadeShoulder(lifted.r, knee, shoulder),
            filmFadeShoulder(lifted.g, knee, shoulder),
            filmFadeShoulder(lifted.b, knee, shoulder)
        );
        out = clamp(out, float3(0.0f), float3(4.0f));
    }
    output.write(float4(out, 1.0f), gid);
}

kernel void printerLightStatsKernel(
    texture2d<float, access::read> density [[texture(0)]],
    device PrinterStatsPartial* partials [[buffer(0)]],
    constant ReductionParams& rp [[buffer(1)]],
    uint gid [[thread_position_in_grid]])
{
    uint totalThreads = rp.info.x;
    uint pixelCount = rp.info.y;
    if (gid >= totalThreads) {
        return;
    }
    uint width = density.get_width();
    float4 masked = float4(0.0f);
    float4 all = float4(0.0f);
    for (uint idx = gid; idx < pixelCount; idx += totalThreads) {
        uint x = idx % width;
        uint y = idx / width;
        float3 raw = density.read(uint2(x, y)).rgb;
        float luma = filmLuma(max(raw, float3(0.0f)));
        all.xyz += raw;
        all.w += 1.0f;
        if (luma > 0.6f && luma < 2.4f) {
            masked.xyz += raw;
            masked.w += 1.0f;
        }
    }
    partials[gid].maskedSum = masked;
    partials[gid].allSum = all;
}

kernel void printerLightStatsFinalizeKernel(
    device const PrinterStatsPartial* partials [[buffer(0)]],
    device PrinterStatsResult* resultOut [[buffer(1)]],
    constant ReductionParams& rp [[buffer(2)]])
{
    uint totalThreads = rp.info.x;
    float4 masked = float4(0.0f);
    float4 all = float4(0.0f);
    for (uint i = 0; i < totalThreads; ++i) {
        masked += partials[i].maskedSum;
        all += partials[i].allSum;
    }
    resultOut[0].maskedSum = masked;
    resultOut[0].allSum = all;
}
