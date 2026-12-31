#include <metal_stdlib>
using namespace metal;

// ===========================================================================
// CineGlass Stage 13A — compact quarter-resolution ISO 21496-1 HDR gain map.
//
// The SDR base image is NEVER modified: the gain map only encodes how far a
// display-referred SDR pixel can be lifted toward the pre-display scene-linear
// HDR highlight energy:
//   gainLinear = clamp((lumaHDR + eps) / (lumaSDR + eps), 1, 2^headroomStops)
// Only true speculars (lumaHDR > 1.0) are boosted smoothly with a soft knee,
// so midtones and shadows encode exact 0.0 gain (zero lift in skin tones).
// The result is log2(gainLinear) / headroomStops in [0, 1], computed at
// max(w/4, 1) x max(h/4, 1) (~3 MB even at 48 MP) and box-smoothed 3x3.
// ===========================================================================

struct HDRGainMapUniforms {
    uint4 image;    // x=sdrWidth, y=sdrHeight, z=mapWidth, w=mapHeight
    float4 params;  // x=headroomStops, y=maxLinearGain, z=specularThreshold(1.0), w=softKnee(0.25)
};

inline float hdrGainLuma(float3 color) {
    float3 c = max(color, float3(0.0f));
    if (!isfinite(c.x) || !isfinite(c.y) || !isfinite(c.z)) {
        return 0.0f;
    }
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

inline float hdrGainEncoded(
    float lumaHDR,
    float lumaSDR,
    float headroomStops,
    float maxLinearGain,
    float threshold,
    float knee
) {
    if (!(lumaHDR > threshold) || headroomStops <= 0.0f) {
        return 0.0f;
    }
    float eps = 1e-4f;
    float safeHDR = min(max(lumaHDR, 0.0f), maxLinearGain);
    float safeSDR = max(lumaSDR, 0.0f);
    float gainLinear = clamp((safeHDR + eps) / (safeSDR + eps), 1.0f, maxLinearGain);
    float t = clamp((safeHDR - threshold) / max(knee, 1e-4f), 0.0f, 1.0f);
    float specularWeight = t * t * (3.0f - 2.0f * t);
    float shapedGain = mix(1.0f, gainLinear, specularWeight);
    float encoded = clamp(log2(max(shapedGain, 1.0f)) / headroomStops, 0.0f, 1.0f);
    if (!isfinite(encoded) || encoded < 1e-5f) {
        return 0.0f;
    }
    return encoded;
}

kernel void hdrGainMapKernel(
    texture2d<float, access::read> hdrLinear [[texture(0)]],
    texture2d<float, access::read> sdrDisplay [[texture(1)]],
    constant HDRGainMapUniforms& u [[buffer(0)]],
    texture2d<float, access::write> rawGainMap [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint mapW = u.image.z;
    uint mapH = u.image.w;
    if (gid.x >= mapW || gid.y >= mapH) {
        return;
    }
    uint sdrW = max(u.image.x, 1u);
    uint sdrH = max(u.image.y, 1u);
    uint x0 = (gid.x * sdrW) / mapW;
    uint x1 = max(((gid.x + 1u) * sdrW) / mapW, x0 + 1u);
    uint y0 = (gid.y * sdrH) / mapH;
    uint y1 = max(((gid.y + 1u) * sdrH) / mapH, y0 + 1u);
    x0 = min(x0, sdrW - 1u);
    y0 = min(y0, sdrH - 1u);
    x1 = min(max(x1, x0 + 1u), sdrW);
    y1 = min(max(y1, y0 + 1u), sdrH);

    float sumHDR = 0.0f;
    float sumSDR = 0.0f;
    float count = 0.0f;
    for (uint y = y0; y < y1; ++y) {
        for (uint x = x0; x < x1; ++x) {
            uint2 p = uint2(x, y);
            sumHDR += hdrGainLuma(hdrLinear.read(p).rgb);
            sumSDR += hdrGainLuma(sdrDisplay.read(p).rgb);
            count += 1.0f;
        }
    }
    float invCount = 1.0f / max(count, 1.0f);
    float lumaHDR = sumHDR * invCount;
    float lumaSDR = sumSDR * invCount;
    float encoded = hdrGainEncoded(
        lumaHDR,
        lumaSDR,
        u.params.x,
        u.params.y,
        u.params.z,
        u.params.w
    );
    rawGainMap.write(float4(encoded, 0.0f, 0.0f, 1.0f), gid);
}

kernel void hdrGainMapSmoothKernel(
    texture2d<float, access::read> rawGainMap [[texture(0)]],
    constant HDRGainMapUniforms& u [[buffer(0)]],
    texture2d<float, access::write> smoothGainMap [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint mapW = u.image.z;
    uint mapH = u.image.w;
    if (gid.x >= mapW || gid.y >= mapH) {
        return;
    }
    int px = int(gid.x);
    int py = int(gid.y);
    int iw = int(mapW);
    int ih = int(mapH);
    float sum = 0.0f;
    float weight = 0.0f;
    for (int dy = -1; dy <= 1; ++dy) {
        int sy = clamp(py + dy, 0, ih - 1);
        for (int dx = -1; dx <= 1; ++dx) {
            int sx = clamp(px + dx, 0, iw - 1);
            float v = rawGainMap.read(uint2(uint(sx), uint(sy))).r;
            if (!isfinite(v)) {
                v = 0.0f;
            }
            float w = (dx == 0 && dy == 0) ? 2.0f : 1.0f;
            sum += clamp(v, 0.0f, 1.0f) * w;
            weight += w;
        }
    }
    float smoothed = clamp(sum / max(weight, 1.0f), 0.0f, 1.0f);
    if (!isfinite(smoothed) || smoothed < 1e-5f) {
        smoothed = 0.0f;
    }
    smoothGainMap.write(float4(smoothed, 0.0f, 0.0f, 1.0f), gid);
}
