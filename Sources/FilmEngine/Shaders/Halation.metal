#include "FilmCommon.h"

// ===========================================================================
// Film V2 — Step 6: Scene-linear, frame-ratio scaled red/orange halation.
//
// Mirrors ref_film_v2.apply_halation():
//   excess = max(max(rgb, 0) - threshold, 0) . LUMA_REC709
//   halo   = 0.70 * G(sigmaWide) * excess + 0.30 * G(sigmaCore) * excess
//   out    = rgb + strength * halo * tintRGB
// with sigmaWide = max(radiusFraction * widthPx, 0.35), sigmaCore = 0.35 *
// sigmaWide and scipy-compatible separable Gaussian kernels (truncate = 4,
// nearest edge clamping). Because sigma scales with the frame width, preview
// and full-resolution exports share the same visual halo radius.
// ===========================================================================

kernel void halationExcessKernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> excessOut [[texture(1)]],
    constant HalationParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= excessOut.get_width() || gid.y >= excessOut.get_height()) {
        return;
    }
    float3 rgb = max(input.read(gid).rgb, float3(0.0f));
    float threshold = params.config.x;
    float3 excessRGB = max(rgb - threshold, float3(0.0f));
    float excessLuma = filmLuma(excessRGB);
    excessOut.write(float4(excessLuma, 0.0f, 0.0f, 1.0f), gid);
}

kernel void gaussianBlurR32H_Kernel(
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
    float sum = 0.0f;
    for (int k = -radius; k <= radius; ++k) {
        int sx = filmGaussianSampleIndex(int(gid.x) + k, w, mode);
        float weight = weights[k + radius];
        float value = input.read(uint2(uint(sx), gid.y)).r;
        sum += value * weight;
    }
    output.write(float4(sum, 0.0f, 0.0f, 1.0f), gid);
}

kernel void gaussianBlurR32V_Kernel(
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
    float sum = 0.0f;
    for (int k = -radius; k <= radius; ++k) {
        int sy = filmGaussianSampleIndex(int(gid.y) + k, h, mode);
        float weight = weights[k + radius];
        float value = input.read(uint2(gid.x, uint(sy))).r;
        sum += value * weight;
    }
    output.write(float4(sum, 0.0f, 0.0f, 1.0f), gid);
}

kernel void halationCompositeKernel(
    texture2d<float, access::read> exposed [[texture(0)]],
    texture2d<float, access::read> haloWide [[texture(1)]],
    texture2d<float, access::read> haloCore [[texture(2)]],
    texture2d<float, access::write> output [[texture(3)]],
    constant HalationParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
        return;
    }
    float3 rgb = exposed.read(gid).rgb;
    float wide = haloWide.read(gid).r;
    float core = haloCore.read(gid).r;
    float halo = 0.70f * wide + 0.30f * core;
    float3 out = rgb + (params.config.y * halo) * params.tint.rgb;
    output.write(float4(out, 1.0f), gid);
}
