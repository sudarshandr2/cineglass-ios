#include "FilmCommon.h"

// ===========================================================================
// Film V2 — Steps 11, 12, 13:
//  11. Positive-working Kodak 2383 / Fuji 3513 print curve + printer lights
//      D_print = dMin + (dMax - dMin) * sigmoid(k * u)
//      u = D_neg - midDensity - (lights - 25) * printerLightStepLogE
//      T = 10 ^ (-D_print)
//  12. Optional print dye fade (differential cyan-first attenuation)
//  13. Viewing conditions: surround gamma, optical projection flare using the
//      scene mean transmittance, and black-point tightening.
// ===========================================================================

kernel void printDensityKernel(
    texture2d<float, access::read> negDensity [[texture(0)]],
    texture2d<float, access::write> densityOut [[texture(1)]],
    constant PrintCurveParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= densityOut.get_width() || gid.y >= densityOut.get_height()) {
        return;
    }
    float3 d = negDensity.read(gid).rgb;
    float3 mid = params.midDensity.xyz;
    float3 lights = params.lights.xyz;
    float neutral = params.lights.w;
    float stepLogE = params.options.x;
    float contrast = params.options.y;

    float3 u = d - mid - (lights - float3(neutral)) * stepLogE;
    float3 deltaD = max(params.dMax.xyz - params.dMin.xyz, float3(1e-9f));
    float3 k = 4.0f * params.gamma.xyz * contrast / deltaD;
    float3 z = clamp(k * u, float3(-60.0f), float3(60.0f));
    float3 sig = 1.0f / (1.0f + exp(z));
    float3 dPrint = params.dMin.xyz + deltaD * sig;
    densityOut.write(float4(dPrint, 1.0f), gid);
}

kernel void printFadeKernel(
    texture2d<float, access::read> printDensity [[texture(0)]],
    texture2d<float, access::write> densityOut [[texture(1)]],
    constant PrintFadeParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= densityOut.get_width() || gid.y >= densityOut.get_height()) {
        return;
    }
    float3 d = printDensity.read(gid).rgb;
    float3 out = d;
    if (params.lift.w > 0.5f) {
        float3 atten = params.attenuation.xyz;
        float3 lift = params.lift.rgb;
        float3 stain = lift * clamp(d / 0.6f, float3(0.0f), float3(1.0f));
        out = d * (1.0f - atten) + stain;
        out = max(out, float3(0.0f));
    }
    densityOut.write(float4(out, 1.0f), gid);
}

kernel void printTransmittanceKernel(
    texture2d<float, access::read> printDensity [[texture(0)]],
    texture2d<float, access::write> transmittanceOut [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= transmittanceOut.get_width() || gid.y >= transmittanceOut.get_height()) {
        return;
    }
    const float kLog2Of10 = 3.321928094887362f;
    float3 d = printDensity.read(gid).rgb;
    float3 t = exp2(-d * kLog2Of10);
    transmittanceOut.write(float4(t, 1.0f), gid);
}

kernel void viewingMeanPartialsKernel(
    texture2d<float, access::read> transmittance [[texture(0)]],
    device float4* partials [[buffer(0)]],
    constant ViewingParams& params [[buffer(1)]],
    constant ReductionParams& rp [[buffer(2)]],
    uint gid [[thread_position_in_grid]])
{
    uint totalThreads = rp.info.x;
    uint pixelCount = rp.info.y;
    if (gid >= totalThreads) {
        return;
    }
    uint width = transmittance.get_width();
    float gamma = params.config.x;
    float3 sum = float3(0.0f);
    for (uint idx = gid; idx < pixelCount; idx += totalThreads) {
        uint x = idx % width;
        uint y = idx / width;
        float3 t = transmittance.read(uint2(x, y)).rgb;
        float3 g = float3(
            filmApplyGamma(t.r, gamma),
            filmApplyGamma(t.g, gamma),
            filmApplyGamma(t.b, gamma)
        );
        sum += g;
    }
    partials[gid] = float4(sum, 0.0f);
}

kernel void viewingMeanFinalizeKernel(
    device const float4* partials [[buffer(0)]],
    device float4* meanOut [[buffer(1)]],
    constant ReductionParams& rp [[buffer(2)]])
{
    uint totalThreads = rp.info.x;
    float pixelCount = max(float(rp.info.y), 1.0f);
    float3 sum = float3(0.0f);
    for (uint i = 0; i < totalThreads; ++i) {
        sum += partials[i].xyz;
    }
    meanOut[0] = float4(sum / pixelCount, 0.0f);
}

kernel void viewingBlurHKernel(
    texture2d<float, access::read> transmittance [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    device const float* weights [[buffer(0)]],
    constant GaussianBlurParams& blurParams [[buffer(1)]],
    constant ViewingParams& viewingParams [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = blurParams.geometry.x;
    uint height = blurParams.geometry.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int radius = int(blurParams.geometry.z);
    int w = int(width);
    int mode = int(blurParams.geometry.w);
    float gamma = viewingParams.config.x;
    float3 sum = float3(0.0f);
    for (int k = -radius; k <= radius; ++k) {
        int sx = filmGaussianSampleIndex(int(gid.x) + k, w, mode);
        float weight = weights[k + radius];
        float3 t = transmittance.read(uint2(uint(sx), gid.y)).rgb;
        float3 g = float3(
            filmApplyGamma(t.r, gamma),
            filmApplyGamma(t.g, gamma),
            filmApplyGamma(t.b, gamma)
        );
        sum += g * weight;
    }
    output.write(float4(sum, 1.0f), gid);
}

kernel void viewingCompositeKernel(
    texture2d<float, access::read> transmittance [[texture(0)]],
    texture2d<float, access::read> blurTexture [[texture(1)]],
    device const float4* meanIn [[buffer(0)]],
    constant ViewingParams& params [[buffer(1)]],
    texture2d<float, access::write> output [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
        return;
    }
    float3 t = max(transmittance.read(gid).rgb, float3(0.0f));
    float gamma = params.config.x;
    float3 g = float3(
        filmApplyGamma(t.r, gamma),
        filmApplyGamma(t.g, gamma),
        filmApplyGamma(t.b, gamma)
    );

    float flare = params.config.y;
    float3 out = g;
    if (flare > 0.0f) {
        float4 mean = meanIn[0];
        float3 blur = max(blurTexture.read(gid).rgb, float3(0.0f));
        float3 veil = 0.6f * mean.rgb + 0.4f * blur;
        out = (1.0f - flare) * g + flare * veil;
    }

    float tighten = params.config.w;
    if (tighten > 0.0f) {
        out = max(out - float3(tighten), float3(0.0f)) / (1.0f - tighten);
    } else {
        out = max(out, float3(0.0f));
    }
    output.write(float4(out, 1.0f), gid);
}
