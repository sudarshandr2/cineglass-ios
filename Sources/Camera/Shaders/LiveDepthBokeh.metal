#include <metal_stdlib>
using namespace metal;

// ===========================================================================
// CineGlass Live View Depth Experiment Lab - fast live bokeh / heatmap.
//
// A single 16-tap Vogel-disc depth-aware gather at half preview resolution.
// This is intentionally a lightweight live-only approximation: it never runs
// Optical23 (no pull-push, multi-layer occlusion, RL deconvolution or specular
// splats). Output is a raw-sensor-oriented display-referred sRGB texture that
// the live composite samples with the same rawUV it uses for Y / CbCr.
//
// Mirrors LiveDepthUniforms (48 bytes: 3 float4) in
// LiveDepthBokehConfiguration.swift.
// ===========================================================================

struct LiveDepthUniforms {
    float4 settings;    // x=focusDistanceMeters, y=apertureFNumber, z=rawPhysicalFocalMm, w=maxCoCPixels
    float4 depthRange;  // x=nearMeters, y=farMeters, z=outputWidth, w=outputHeight
    float4 flags;       // x=visualization (0 bokeh / 1 heatmap), y=enabled, z=fullRange (1 full / 0 video), w reserved
};

inline float3 liveDepthYCbCrToDisplay(float y, float2 cbcr, bool fullRange) {
    float yv = y;
    float cb = cbcr.x - 0.5f;
    float cr = cbcr.y - 0.5f;
    if (!fullRange) {
        yv = (y - 16.0f / 255.0f) * (255.0f / 219.0f);
        cb = (cbcr.x - 128.0f / 255.0f) * (255.0f / 224.0f);
        cr = (cbcr.y - 128.0f / 255.0f) * (255.0f / 224.0f);
    }
    float r = yv + 1.5748f * cr;
    float g = yv - 0.1873f * cb - 0.4681f * cr;
    float b = yv + 1.8556f * cb;
    return clamp(float3(r, g, b), float3(0.0f), float3(1.0f));
}

inline float3 liveDepthInferno(float t) {
    float x = clamp(t, 0.0f, 1.0f);
    float3 c0 = float3(0.02f, 0.01f, 0.14f);
    float3 c1 = float3(0.36f, 0.04f, 0.42f);
    float3 c2 = float3(0.86f, 0.22f, 0.18f);
    float3 c3 = float3(1.00f, 0.62f, 0.06f);
    float3 c4 = float3(1.00f, 0.98f, 0.78f);
    float s0 = smoothstep(0.0f, 0.25f, x);
    float s1 = smoothstep(0.25f, 0.5f, x);
    float s2 = smoothstep(0.5f, 0.75f, x);
    float s3 = smoothstep(0.75f, 1.0f, x);
    float3 result = mix(c0, c1, s0);
    result = mix(result, c2, s1);
    result = mix(result, c3, s2);
    result = mix(result, c4, s3);
    return clamp(result, float3(0.0f), float3(1.0f));
}

inline float liveDepthCoCPixels(float depthZ, constant LiveDepthUniforms& u, float outputWidth) {
    float focus = max(u.settings.x, 0.1f);
    float aperture = max(u.settings.y, 1.2f);
    float focal = max(u.settings.z, 8.0f);
    float maxCoC = max(u.settings.w, 0.0f);
    float z = max(depthZ, 0.05f);
    float relative = abs(z - focus) / z;
    float scale = max(outputWidth, 1.0f) / 640.0f;
    float coc = relative * (focal / aperture) * 0.32f * scale;
    if (!isfinite(coc)) {
        return 0.0f;
    }
    return clamp(coc, 0.0f, maxCoC);
}

kernel void liveDepthBokehKernel(
    texture2d<float, access::sample> yTex    [[texture(0)]],
    texture2d<float, access::sample> cbcrTex [[texture(1)]],
    texture2d<float, access::sample> depthTex[[texture(2)]],
    texture2d<float, access::write>  outTex  [[texture(3)]],
    constant LiveDepthUniforms&    u         [[buffer(0)]],
    uint2                          gid       [[thread_position_in_grid]]
) {
    uint outW = outTex.get_width();
    uint outH = outTex.get_height();
    if (gid.x >= outW || gid.y >= outH) {
        return;
    }
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 rawUV = (float2(gid) + 0.5f) / float2(float(outW), float(outH));
    bool fullRange = u.flags.z > 0.5f;

    float centerZ = depthTex.sample(s, rawUV).r;
    bool centerValid = isfinite(centerZ) && centerZ > 0.05f;
    bool heatmap = u.flags.x > 0.5f;

    if (!centerValid) {
        // No valid depth for this tap: keep the sharp preview (never blur garbage).
        float y = yTex.sample(s, rawUV).r;
        float2 cbcr = cbcrTex.sample(s, rawUV).rg;
        float3 straight = liveDepthYCbCrToDisplay(y, cbcr, fullRange);
        outTex.write(float4(straight, 1.0f), gid);
        return;
    }

    if (heatmap) {
        float nearM = max(u.depthRange.x, 0.05f);
        float farM = max(u.depthRange.y, nearM + 0.01f);
        float z = clamp(centerZ, nearM, farM);
        float t = (log(z) - log(nearM)) / max(log(farM) - log(nearM), 1e-5f);
        float3 heat = liveDepthInferno(t);
        outTex.write(float4(heat, 1.0f), gid);
        return;
    }

    float outWidth = float(max(outW, 1u));
    float cocPx = liveDepthCoCPixels(centerZ, u, outWidth);
    float3 accum = float3(0.0f);
    float weightSum = 0.0f;

    // Center sample keeps the in-focus plane razor sharp.
    {
        float y = yTex.sample(s, rawUV).r;
        float2 cbcr = cbcrTex.sample(s, rawUV).rg;
        float3 c = liveDepthYCbCrToDisplay(y, cbcr, fullRange);
        accum += c * 1.5f;
        weightSum += 1.5f;
    }

    // 16 Vogel-disc taps. Depth-aware weights prevent a far wall from being smeared
    // into a nearby subject while letting foreground bokeh spill naturally.
    constexpr float goldenAngle = 2.39996323f;
    float2 invSize = 1.0f / float2(outWidth, float(max(outH, 1u)));
    for (uint i = 0u; i < 16u; ++i) {
        float r = sqrt((float(i) + 0.5f) / 16.0f) * cocPx;
        float theta = float(i) * goldenAngle;
        float2 offset = float2(cos(theta), sin(theta)) * r * invSize;
        float2 tapUV = clamp(rawUV + offset, float2(0.0f), float2(1.0f));
        float tapZ = depthTex.sample(s, tapUV).r;
        float w = 1.0f;
        if (isfinite(tapZ) && tapZ > 0.05f) {
            float rel = tapZ / max(centerZ, 0.05f);
            if (rel < 0.70f) {
                // Tap is significantly nearer than the center pixel: occlude it heavily.
                w = 0.12f;
            } else if (rel > 1.9f) {
                // Tap is much farther (background): limit background bleed onto foreground.
                w = 0.45f;
            }
        } else {
            w = 0.25f;
        }
        float y = yTex.sample(s, tapUV).r;
        float2 cbcr = cbcrTex.sample(s, tapUV).rg;
        float3 c = liveDepthYCbCrToDisplay(y, cbcr, fullRange);
        accum += c * w;
        weightSum += w;
    }
    float3 display = accum / max(weightSum, 1e-5f);
    outTex.write(float4(clamp(display, float3(0.0f), float3(1.0f)), 1.0f), gid);
}
