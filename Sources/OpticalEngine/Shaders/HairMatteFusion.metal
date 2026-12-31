#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Stage 13A — Vision hair-sharp bokeh matte depth fusion.
//
// Operates at the compact Depth Pro 2 depth-map resolution (e.g. 768×512, <1.5 MB)
// so ZERO full-resolution 48 MP textures are allocated. Around the foreground
// matte boundary band (0.05 < alpha < 0.95 and a thin 7×7 neighborhood):
//   * alpha < 0.1  -> true background depth, untouched;
//   * alpha > 0.5  -> if Depth Pro 2 leaked far-background depth (farther than
//                     the local foreground median * leakRatio), smoothly pull
//                     depth toward that local foreground plane weighted by alpha;
//   * no foreground neighbors -> untouched.
// ===========================================================================

#define HAIR_MATTE_MAX_SAMPLES 49

inline float hairMatteMedian(float values[HAIR_MATTE_MAX_SAMPLES], int count) {
    if (count <= 0) {
        return 0.0f;
    }
    for (int i = 1; i < count; ++i) {
        float key = values[i];
        int j = i - 1;
        while (j >= 0 && values[j] > key) {
            values[j + 1] = values[j];
            j -= 1;
        }
        values[j + 1] = key;
    }
    if ((count % 2) == 1) {
        return values[count / 2];
    }
    return 0.5f * (values[count / 2 - 1] + values[count / 2]);
}

kernel void hairMatteFusionKernel(
    texture2d<float, access::read> depthIn [[texture(0)]],
    texture2d<float, access::read> matteIn [[texture(1)]],
    constant HairMatteFusionUniforms& u [[buffer(0)]],
    texture2d<float, access::write> depthOut [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float depth = depthIn.read(gid).r;
    if (!isfinite(depth) || depth <= 0.0f) {
        depthOut.write(float4(depth, 0.0f, 0.0f, 1.0f), gid);
        return;
    }
    float alpha = matteIn.read(gid).r;
    if (!isfinite(alpha)) {
        alpha = 0.0f;
    }
    alpha = clamp(alpha, 0.0f, 1.0f);
    float minAlpha = u.params.y;
    if (alpha < minAlpha) {
        // Preserve true background depth untouched.
        depthOut.write(float4(depth, 0.0f, 0.0f, 1.0f), gid);
        return;
    }
    int radius = int(min(max(u.image.z, 1u), 3u));
    int iw = int(width);
    int ih = int(height);
    int px = int(gid.x);
    int py = int(gid.y);
    float samples[HAIR_MATTE_MAX_SAMPLES];
    int count = 0;
    for (int dy = -radius; dy <= radius; ++dy) {
        int sy = clamp(py + dy, 0, ih - 1);
        for (int dx = -radius; dx <= radius; ++dx) {
            int sx = clamp(px + dx, 0, iw - 1);
            uint2 p = uint2(uint(sx), uint(sy));
            float a = matteIn.read(p).r;
            if (!isfinite(a) || a <= 0.5f) {
                continue;
            }
            float d = depthIn.read(p).r;
            if (!isfinite(d) || d <= 0.0f) {
                continue;
            }
            if (count < HAIR_MATTE_MAX_SAMPLES) {
                samples[count] = d;
                count += 1;
            }
        }
    }
    if (count == 0) {
        depthOut.write(float4(depth, 0.0f, 0.0f, 1.0f), gid);
        return;
    }
    float fgMedian = hairMatteMedian(samples, count);
    float leakRatio = max(u.params.x, 1.0f);
    float newDepth = depth;
    if (fgMedian > 0.0f && depth > fgMedian * leakRatio) {
        float conf = u.params.z;
        float full = max(u.params.w, conf + 1e-4f);
        float t = clamp((alpha - conf) / (full - conf), 0.0f, 1.0f);
        float weight = t * t * (3.0f - 2.0f * t);
        newDepth = mix(depth, fgMedian, weight);
    }
    if (!isfinite(newDepth) || newDepth <= 0.0f) {
        newDepth = depth;
    }
    depthOut.write(float4(newDepth, 0.0f, 0.0f, 1.0f), gid);
}
