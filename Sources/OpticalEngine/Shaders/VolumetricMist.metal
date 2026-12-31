#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Stage 13A — physical volumetric mist / haze (scene-linear).
//
// Exact Beer-Lambert attenuation in scene-linear space BEFORE film emulation:
//   beta = mistDensity^2 * 0.32
//   dist = max(depthMeters - mistStartMeters, 0)
//   T    = clamp(exp(-beta * dist), 0.08, 1.0)
//   out  = mix(airlightRGB, inRGB, T)
// Depth is read from the compact Depth Pro 2 coarse metric map (bilinearly
// sampled to working coordinates). `mistDensity <= 0.001` is a bit-identical
// identity bypass (zero change to the incoming scene-linear pixels).
// ===========================================================================

inline float volumetricMistLuma(float3 color) {
    float3 c = max(color, float3(0.0f));
    if (!isfinite(c.x) || !isfinite(c.y) || !isfinite(c.z)) {
        return 0.0f;
    }
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

inline float3 volumetricMistTint(float warmth) {
    float w = clamp(isfinite(warmth) ? warmth : 0.0f, -1.0f, 1.0f);
    // Scene-linear scatter tints: cool morning blue-gray -> neutral -> golden-hour warm.
    float3 cool = float3(0.56f, 0.69f, 0.88f);
    float3 neutral = float3(0.78f, 0.80f, 0.83f);
    float3 warm = float3(1.00f, 0.77f, 0.49f);
    if (w >= 0.0f) {
        return mix(neutral, warm, w);
    }
    return mix(neutral, cool, -w);
}

inline float3 volumetricMistComposite(
    float3 inRGB,
    float depthMeters,
    float density,
    float startMeters,
    float warmth
) {
    if (!(density > 0.001f)) {
        return inRGB;
    }
    float safeDensity = clamp(isfinite(density) ? density : 0.0f, 0.0f, 1.0f);
    float start = isfinite(startMeters) ? max(startMeters, 0.0f) : 2.0f;
    float depth = (isfinite(depthMeters) && depthMeters > 0.0f) ? depthMeters : start;
    float beta = safeDensity * safeDensity * 0.32f;
    float dist = max(depth - start, 0.0f);
    float transmittance = clamp(exp(-beta * dist), 0.08f, 1.0f);
    float sceneLuma = volumetricMistLuma(inRGB);
    // Scale the airlight smoothly with local scene luminance (highlights bloom strongly) plus a
    // clean dark-scene atmospheric scatter floor so night fog/headlights never collapse to black.
    float level = clamp(sceneLuma * 0.85f + 0.06f, 0.06f, 2.5f);
    float3 airlight = volumetricMistTint(warmth) * level;
    float3 outRGB = mix(airlight, inRGB, transmittance);
    outRGB = max(outRGB, float3(0.0f));
    if (!isfinite(outRGB.x) || !isfinite(outRGB.y) || !isfinite(outRGB.z)) {
        return inRGB;
    }
    return outRGB;
}

inline float volumetricMistBilinearDepth(
    texture2d<float, access::read> depthTexture,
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
    float v00 = depthTexture.read(uint2(uint(x0), uint(y0))).r;
    float v10 = depthTexture.read(uint2(uint(x1), uint(y0))).r;
    float v01 = depthTexture.read(uint2(uint(x0), uint(y1))).r;
    float v11 = depthTexture.read(uint2(uint(x1), uint(y1))).r;
    float top = mix(v00, v10, fx);
    float bottom = mix(v01, v11, fx);
    return mix(top, bottom, fy);
}

kernel void volumetricMistKernel(
    texture2d<float, access::read> inRGB [[texture(0)]],
    texture2d<float, access::read> depthMeters [[texture(1)]],
    constant VolumetricMistUniforms& u [[buffer(0)]],
    texture2d<float, access::write> outRGB [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float3 inValue = inRGB.read(gid).rgb;
    float density = u.params.x;
    if (!(density > 0.001f)) {
        outRGB.write(float4(inValue, 1.0f), gid);
        return;
    }
    uint depthW = max(u.image.z, 1u);
    uint depthH = max(u.image.w, 1u);
    float sx = (float(gid.x) + 0.5f) * float(depthW) / float(max(width, 1u)) - 0.5f;
    float sy = (float(gid.y) + 0.5f) * float(depthH) / float(max(height, 1u)) - 0.5f;
    float depth = volumetricMistBilinearDepth(depthMeters, sx, sy, depthW, depthH);
    float3 outValue = volumetricMistComposite(inValue, depth, density, u.params.y, u.params.z);
    outRGB.write(float4(outValue, 1.0f), gid);
}
