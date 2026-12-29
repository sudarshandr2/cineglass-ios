#include <metal_stdlib>
using namespace metal;

// ===========================================================================
// CineGlass Stage 9B - 60 fps zero-copy Metal live viewfinder kernels.
//
// Input:  Y  plane  r8Unorm  (full-range Y'CbCr 4:2:0, landscape sensor frame)
//         CbCr plane rg8Unorm (interleaved Cb, Cr)
// Pass 1: quarter-res linear highlight extract + Dual-Kawase blur for live
//         halation / veiling glare.
// Pass 2: full-res composite: centered-pivot UV pipeline (aspect-fit -> focal
//         cropZoomFactor -> sensor aspect -> orientation rotation, ALL around
//         UV center (0.5, 0.5)), subtle radial distortion, live LensProfile
//         vignette / glass tint / glare, active CaptureProcessingMode look,
//         Tungsten Amber focus peaking when MF is active, sRGB display encoding.
//
// Mirrors LivePreviewUniforms (112 bytes: 6 float4 + 1 uint4).
// extra.w carries the selected film stock's saturation (legacy fallback),
// meta.z bit0 = full range / bit1 = 33³ Film V2 3D LUT active / bit2 = live
// depth bokeh or heatmap texture (texture 4) active / bit3 = raw depth heatmap
// (bypasses look/LUT/vignette/glow so the overlay reads as calibrated depth) /
// bit4 = Film: None bypass (skips legacy mode look + stock saturation for neutral
// output), and meta.w carries the live film grain strength as float bits.
// ===========================================================================

struct LivePreviewUniforms {
    float4 viewport;   // x=drawableWidth(px), y=drawableHeight(px), z=rotationSteps, w=focusPeaking (0/1)
    float4 look;       // x=mode (0 processZero,1 nativeFilm,2 appleProRAW,3 appleMaxProcessed), y=vignette, z=tintStrength, w=glareStrength
    float4 tint;       // rgb glass tint, w=distortionK1
    float4 halation;   // x=threshold, y=strength, z=radius, w=peakingThreshold
    float4 extra;      // x=peakingGain, y=contrast, z=glowTintStrength, w=stockSaturation (1.0 neutral)
    float4 crop;       // x=originX, y=originY, z=width, w=height (normalized centered crop incl. focal zoom)
    uint4 meta;        // x=sourceWidth, y=sourceHeight (landscape), z=flags, w=grainStrength float bits
};

inline uint liveHash(uint v) {
    uint state = v * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

inline float3 liveEncodeSRGB(float3 x) {
    x = clamp(x, float3(0.0f), float3(1.0f));
    float3 lo = x * 12.92f;
    float3 hi = 1.055f * pow(max(x, float3(1e-6f)), float3(1.0f / 2.4f)) - 0.055f;
    return select(hi, lo, x <= float3(0.0031308f));
}

inline float3 liveDecodeSRGB(float3 x) {
    float3 c = clamp(x, float3(0.0f), float3(1.0f));
    float3 lo = c / 12.92f;
    float3 hi = pow((c + 0.055f) / 1.055f, float3(2.4f));
    return select(hi, lo, c <= float3(0.04045f));
}

// Convert Y (r8Unorm 0..1) + CbCr (rg8Unorm 0..1) to display-encoded sRGB primaries.
inline float3 liveYCbCrToDisplay(float y, float2 cbcr, bool fullRange) {
    float yv = y;
    float cb = cbcr.x - 0.5f;
    float cr = cbcr.y - 0.5f;
    if (!fullRange) {
        // Video range: Y' 16..235, CbCr 16..240.
        yv = (y - 16.0f / 255.0f) * (255.0f / 219.0f);
        cb = (cbcr.x - 128.0f / 255.0f) * (255.0f / 224.0f);
        cr = (cbcr.y - 128.0f / 255.0f) * (255.0f / 224.0f);
    }
    // BT.709 Y'CbCr -> R'G'B' (encoded).
    float r = yv + 1.5748f * cr;
    float g = yv - 0.1873f * cb - 0.4681f * cr;
    float b = yv + 1.8556f * cb;
    return float3(r, g, b);
}

// Inverse orientation rotation around the CENTERED origin (0, 0): the inverse of the k * 90 deg
// clockwise display rotation. (0, 0) is the exact frame/sensor centre (UV 0.5, 0.5), so every
// rotation pivots strictly on the centre pixel. Single source for the highlight pass and the
// composite pass.
inline float2 liveRotateCentered(float2 p, uint steps) {
    uint k = steps & 3u;
    if (k == 1u) {
        return float2(p.y, -p.x);
    } else if (k == 2u) {
        return float2(-p.x, -p.y);
    } else if (k == 3u) {
        return float2(-p.y, p.x);
    }
    return p;
}

// Raw landscape sensor UV for a centered rotated-frame coordinate (pivot (0,0) = UV centre).
inline float2 liveRawFromCentered(float2 rotatedCentered, uint steps) {
    float2 rawCentered = liveRotateCentered(rotatedCentered, steps);
    return clamp(rawCentered + float2(0.5f), float2(0.0f), float2(1.0f));
}

// ---------------------------------------------------------------------------
// Pass 1a: quarter-res linear highlight extract (halation + veiling glare seed)
// ---------------------------------------------------------------------------
kernel void liveHighlightExtractKernel(
    texture2d<float, access::sample> yTex    [[texture(0)]],
    texture2d<float, access::sample> cbcrTex [[texture(1)]],
    texture2d<float, access::write>  glowTex [[texture(2)]],
    constant LivePreviewUniforms&    u       [[buffer(0)]],
    uint2                            gid     [[thread_position_in_grid]]
) {
    uint gw = glowTex.get_width();
    uint gh = glowTex.get_height();
    if (gid.x >= gw || gid.y >= gh) {
        return;
    }
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    // Rotated-frame UV pivots around the centered origin (0, 0) = UV (0.5, 0.5).
    float2 rotatedCentered = (float2(gid) + 0.5f) / float2(gw, gh) - float2(0.5f);
    uint steps = uint(u.viewport.z + 0.5f) & 3u;
    float2 rawUV = liveRawFromCentered(rotatedCentered, steps);
    bool fullRange = (u.meta.z & 1u) != 0u;
    float y = yTex.sample(s, rawUV).r;
    float2 cbcr = cbcrTex.sample(s, rawUV).rg;
    float3 displayRGB = clamp(liveYCbCrToDisplay(y, cbcr, fullRange), float3(0.0f), float3(1.0f));
    float3 linearRGB = liveDecodeSRGB(displayRGB);
    float luma = dot(linearRGB, float3(0.2126f, 0.7152f, 0.0722f));
    float excess = max(luma - u.halation.x, 0.0f);
    float glow = excess / (1.0f + excess * 0.6f);
    int mode = int(u.look.x + 0.5f);
    float3 glowTint = (mode == 1 || mode == 0) ? float3(1.0f, 0.30f, 0.08f) : float3(1.0f, 0.92f, 0.84f);
    float strength = max(u.look.w, 0.0f) * max(u.extra.z, 0.0f);
    glowTex.write(float4(float3(glow) * glowTint * strength, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Pass 1b: Dual-Kawase blur for the live halation / veiling glare buffer
// ---------------------------------------------------------------------------
kernel void liveKawaseDownKernel(
    texture2d<float, access::sample> inTex  [[texture(0)]],
    texture2d<float, access::write>  outTex [[texture(1)]],
    constant float&                  offset [[buffer(0)]],
    uint2                            gid    [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
        return;
    }
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 halfPx = 0.5f / float2(inTex.get_width(), inTex.get_height());
    float2 uv = (float2(gid) + 0.5f) / float2(outTex.get_width(), outTex.get_height());
    float3 sum = inTex.sample(s, uv).rgb * 4.0f;
    sum += inTex.sample(s, uv - halfPx * offset).rgb;
    sum += inTex.sample(s, uv + halfPx * offset).rgb;
    sum += inTex.sample(s, uv + float2(halfPx.x, -halfPx.y) * offset).rgb;
    sum += inTex.sample(s, uv - float2(halfPx.x, -halfPx.y) * offset).rgb;
    outTex.write(float4(sum * 0.125f, 1.0f), gid);
}

kernel void liveKawaseUpKernel(
    texture2d<float, access::sample> inTex  [[texture(0)]],
    texture2d<float, access::write>  outTex [[texture(1)]],
    constant float&                  offset [[buffer(0)]],
    uint2                            gid    [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
        return;
    }
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 halfPx = 0.5f / float2(inTex.get_width(), inTex.get_height());
    float2 uv = (float2(gid) + 0.5f) / float2(outTex.get_width(), outTex.get_height());
    float3 sum = float3(0.0f);
    sum += inTex.sample(s, uv + float2(-halfPx.x * 2.0f, 0.0f) * offset).rgb;
    sum += inTex.sample(s, uv + float2(-halfPx.x,  halfPx.y) * offset).rgb * 2.0f;
    sum += inTex.sample(s, uv + float2(0.0f,  halfPx.y * 2.0f) * offset).rgb;
    sum += inTex.sample(s, uv + float2( halfPx.x,  halfPx.y) * offset).rgb * 2.0f;
    sum += inTex.sample(s, uv + float2( halfPx.x * 2.0f, 0.0f) * offset).rgb;
    sum += inTex.sample(s, uv + float2( halfPx.x, -halfPx.y) * offset).rgb * 2.0f;
    sum += inTex.sample(s, uv + float2(0.0f, -halfPx.y * 2.0f) * offset).rgb;
    sum += inTex.sample(s, uv + float2(-halfPx.x, -halfPx.y) * offset).rgb * 2.0f;
    outTex.write(float4(sum / 12.0f, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Pass 2 core: full-res composite (shared by fragment pipeline & test kernel)
// ---------------------------------------------------------------------------
inline float4 liveCompositePixel(
    float2 viewUV,
    texture2d<float, access::sample> yTex,
    texture2d<float, access::sample> cbcrTex,
    texture2d<float, access::sample> glowTex,
    texture3d<float, access::sample> lutTex,
    texture2d<float, access::sample> depthBokehTex,
    constant LivePreviewUniforms& u
) {
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    uint steps = uint(u.viewport.z + 0.5f) & 3u;
    bool fullRange = (u.meta.z & 1u) != 0u;
    // Landscape-normalized sensor aspect (immune to a portrait 90° width/height swap).
    float metaW = max(float(u.meta.x), 1.0f);
    float metaH = max(float(u.meta.y), 1.0f);
    float sensorAspect = max(metaW, metaH) / max(min(metaW, metaH), 1.0f);
    float rotatedAspect = (steps % 2u == 1u) ? (1.0f / sensorAspect) : sensorAspect;
    float cropW = max(u.crop.z, 1e-5f);
    float cropH = max(u.crop.w, 1e-5f);
    float workingAspect = rotatedAspect * cropW / cropH;
    float drawableAspect = max(u.viewport.x, 1.0f) / max(u.viewport.y, 1.0f);
    // ------------------------------------------------------------------------------------
    // Canonical centered-pivot UV pipeline (Stage 9B-Fix-1B2). EVERY step pivots strictly on
    // the centered origin (0, 0), i.e. UV (0.5, 0.5):
    //   1. p       = viewUV - 0.5                       (centered viewport coordinates)
    //   2. pFrame  = p / fitFraction                    (inside the centered aspect-fit frame)
    //   3. pCrop   = pFrame / max(1, cropZoomFactor)    (centered focal-length crop)
    //   4. pRot    = pCrop * (baseW, baseH)             (aspect-only base crop = sensor aspect)
    //      rawUV   = liveRotateCentered(pRot, steps) + 0.5   (orientation around center)
    // ------------------------------------------------------------------------------------

    // 1. Centered viewport coordinates: (0, 0) is the exact screen centre.
    float2 p = viewUV - float2(0.5f);

    // 2. Aspect-fit: map p into the centered working-frame rectangle. The fitted frame occupies
    //    `fitFraction` of each drawable axis (identical bars on opposite sides); pixels outside
    //    the frame are Matte Obsidian. Never an extra hidden crop.
    float2 fitFraction = float2(1.0f);
    if (workingAspect > 0.0f && abs(drawableAspect - workingAspect) > 1e-3f) {
        if (drawableAspect > workingAspect) {
            fitFraction.x = max(workingAspect / drawableAspect, 1e-4f);
        } else {
            fitFraction.y = max(drawableAspect / workingAspect, 1e-4f);
        }
    }
    float2 pFrame = p / fitFraction;
    if (abs(pFrame.x) > 0.5f || abs(pFrame.y) > 0.5f) {
        return float4(0.035f, 0.035f, 0.043f, 1.0f);
    }

    // 3. Focal-length crop strictly around the centre: pCrop = pFrame / max(1, cropZoomFactor).
    //    The aspect-only base crop (before the focal zoom) encloses `workingAspect` inside the
    //    rotated sensor; the zoom factor is its ratio to the uniform's centered combined crop
    //    (u.crop = base / zoom), so the crop origin is never applied independently of the centre.
    float baseW = 1.0f;
    float baseH = 1.0f;
    if (workingAspect >= rotatedAspect) {
        baseH = clamp(rotatedAspect / max(workingAspect, 1e-5f), 1e-4f, 1.0f);
    } else {
        baseW = clamp(workingAspect / max(rotatedAspect, 1e-5f), 1e-4f, 1.0f);
    }
    float zoom = max(1.0f, max(baseW / cropW, baseH / cropH));
    float2 pCrop = pFrame / zoom;

    // 4. Sensor aspect + orientation rotation strictly around the centre, then +0.5 to sample.
    float2 pRotated = pCrop * float2(baseW, baseH);
    // Subtle radial distortion around the frame center (pivot (0, 0)).
    float k1 = u.tint.w;
    float r2 = dot(pRotated, pRotated);
    pRotated *= (1.0f + k1 * r2 * 0.9f);
    float2 rotatedUV = clamp(pRotated + float2(0.5f), float2(0.0f), float2(1.0f));
    float2 rawUV = liveRawFromCentered(pRotated, steps);

    // YCbCr -> display-encoded -> scene-linear. When the Live View Depth Experiment Lab is
    // active, the raw-oriented live bokeh / heatmap texture (already display-encoded) replaces
    // the sharp YCbCr colour while every framing / look / LUT / peaking stage stays identical.
    float ySample = yTex.sample(s, rawUV).r;
    bool useDepthBokeh = (u.meta.z & 4u) != 0u;
    float3 displayIn;
    if (useDepthBokeh) {
        displayIn = clamp(depthBokehTex.sample(s, rawUV).rgb, float3(0.0f), float3(1.0f));
        if ((u.meta.z & 8u) != 0u) {
            // Depth heatmap overlay: display the calibrated Inferno ramp directly.
            return float4(displayIn, 1.0f);
        }
    } else {
        float2 cbcrSample = cbcrTex.sample(s, rawUV).rg;
        displayIn = clamp(liveYCbCrToDisplay(ySample, cbcrSample, fullRange), float3(0.0f), float3(1.0f));
    }

    int mode = int(u.look.x + 0.5f);
    float contrast = max(u.extra.y, 0.5f);
    bool useFilmLUT = (u.meta.z & 2u) != 0u;
    float3 linear;

    if (useFilmLUT) {
        // 33³ Film V2 3D LUT baked from CAT16, H&D curves, DIR matrix, print/dye curves,
        // B&W luminance weights and Film Lab printer lights. Hardware trilinear filtering.
        constexpr sampler lutSampler(coord::normalized, address::clamp_to_edge, filter::linear);
        constexpr float lutSize = 33.0f;
        float3 lutCoord = (clamp(displayIn, float3(0.0f), float3(1.0f)) * (lutSize - 1.0f) + 0.5f) / lutSize;
        float3 filmDisplay = clamp(lutTex.sample(lutSampler, lutCoord).rgb, float3(0.0f), float3(1.0f));
        linear = liveDecodeSRGB(filmDisplay);
    } else {
        linear = liveDecodeSRGB(displayIn);
        bool filmBypass = (u.meta.z & 16u) != 0u;

        // Legacy synchronous look when no film stock LUT is bound (modes / unit tests).
        // Film: None (bit 4) bypasses every film-emulsion look stage for clean neutral output.
        if (filmBypass) {
            // neutral: keep decoded linear light untouched
        } else if (mode == 1) {
            linear *= 1.04f;
            float y = dot(linear, float3(0.2126f, 0.7152f, 0.0722f));
            float3 logc = log2(max(linear, float3(1e-5f)) / 0.18f) * contrast;
            linear = max(0.18f * exp2(logc), float3(0.0f));
            linear = mix(float3(y), linear, 0.96f);
            linear *= mix(float3(1.0f), float3(1.025f, 1.0f, 0.975f), smoothstep(0.35f, 0.95f, y));
        } else if (mode == 0) {
            linear *= 1.02f * contrast;
        } else if (mode == 2) {
            linear = pow(max(linear, float3(1e-5f)), float3(1.0f / max(contrast, 0.6f)));
            linear *= 0.97f;
            linear += float3(0.012f);
        } else {
            linear = pow(max(linear, float3(0.0f)), float3(contrast));
        }

        // Film stock saturation from the selected catalog profile (legacy/unstocked paths).
        float stockSaturation = clamp(u.extra.w, 0.0f, 1.5f);
        if (!filmBypass && abs(stockSaturation - 1.0f) > 1e-4f) {
            float luma = dot(linear, float3(0.2126f, 0.7152f, 0.0722f));
            linear = max(float3(luma) + (linear - float3(luma)) * stockSaturation, float3(0.0f));
        }
    }

    // Live LensProfile character: glass tint + cos^4-style vignette.
    float tintStrength = clamp(u.look.z, 0.0f, 1.0f);
    float3 glassTint = mix(float3(1.0f), u.tint.rgb, tintStrength);
    linear *= glassTint;
    float vignette = clamp(u.look.y, 0.0f, 1.5f);
    float2 vc = viewUV - float2(0.5f);
    float corner = clamp(dot(vc, vc) * 2.0f, 0.0f, 1.5f);
    float vig = 1.0f - vignette * (0.26f * corner + 0.20f * corner * corner);
    linear *= max(vig, 0.15f);

    // Add blurred live halation / veiling glare (rotated frame UV).
    float3 glow = glowTex.sample(s, clamp(rotatedUV, float2(0.0f), float2(1.0f))).rgb;
    linear += glow * max(u.halation.y, 0.0f) * 0.55f;

    // Filmic highlight roll-off (shared shoulder) then sRGB OETF.
    linear = max(linear, float3(0.0f));
    float knee = 0.78f;
    float head = 1.0f - knee;
    float3 over = knee + head * tanh((linear - knee) / head);
    float3 compressed = select(over, linear, linear <= float3(knee));
    float3 display = liveEncodeSRGB(clamp(compressed, float3(0.0f), float3(1.0f)));

    // Lightweight live film grain (luminance-weighted, deterministic, zero per-frame CPU cost).
    float grainStrength = as_type<float>(u.meta.w);
    if (grainStrength > 1e-5f && isfinite(grainStrength)) {
        float2 pixelPos = floor(clamp(viewUV, float2(0.0f), float2(1.0f)) * max(u.viewport.xy, float2(1.0f)));
        uint px = uint(pixelPos.x);
        uint py = uint(pixelPos.y);
        uint h1 = liveHash(px * 1973u + py * 9277u + 26699u);
        uint h2 = liveHash(px * 6857u + py * 4139u + 1013u);
        float n1 = float(h1 >> 8u) * (1.0f / 16777216.0f);
        float n2 = float(h2 >> 8u) * (1.0f / 16777216.0f);
        float noise = (n1 + n2) - 1.0f;
        float lumaD = dot(display, float3(0.2126f, 0.7152f, 0.0722f));
        float grainWeight = sqrt(clamp(lumaD * (1.0f - lumaD) * 4.0f, 0.0f, 1.0f));
        display = clamp(display + float3(noise) * grainStrength * grainWeight, float3(0.0f), float3(1.0f));
    }

    // Live focus peaking in Tungsten Amber (#F5A623) while MF is active.
    if (u.viewport.w > 0.5f) {
        float2 texel = 1.5f / float2(max(float(u.meta.x), 1.0f), max(float(u.meta.y), 1.0f));
        float yl = yTex.sample(s, clamp(rawUV - float2(texel.x, 0.0f), float2(0.0f), float2(1.0f))).r;
        float yr = yTex.sample(s, clamp(rawUV + float2(texel.x, 0.0f), float2(0.0f), float2(1.0f))).r;
        float yu = yTex.sample(s, clamp(rawUV - float2(0.0f, texel.y), float2(0.0f), float2(1.0f))).r;
        float yd = yTex.sample(s, clamp(rawUV + float2(0.0f, texel.y), float2(0.0f), float2(1.0f))).r;
        float grad = length(float2(yr - yl, yd - yu));
        float threshold = max(u.halation.w, 0.02f);
        float peak = smoothstep(threshold, threshold + 0.16f, grad) * max(u.extra.x, 0.0f);
        // Suppress peaking on clipped flat whites.
        peak *= (1.0f - smoothstep(0.92f, 0.99f, ySample));
        float3 amber = float3(0.9608f, 0.6510f, 0.1373f);
        display = mix(display, amber, clamp(peak, 0.0f, 0.92f));
    }
    return float4(clamp(display, float3(0.0f), float3(1.0f)), 1.0f);
}

// ---------------------------------------------------------------------------
// Fragment pipeline (MTKView drawable)
// ---------------------------------------------------------------------------
struct LiveVertexOut {
    float4 position [[position]];
    float2 uv;
};

vertex LiveVertexOut liveViewfinderVertex(uint vid [[vertex_id]]) {
    // Fullscreen triangle: the oversize vertices span `pos` 0..2 so the visible clip square
    // (-1..1) maps to `pos` 0..1. The display UV MUST be `pos` itself (1:1 with clip space) —
    // `pos * 0.5` covers only [0, 0.5] and samples the top-left quarter of view space, which
    // pushed the live frame off-centre (Stage 9B-Fix-1B device bug).
    float2 pos = float2(float((vid << 1u) & 2u), float(vid & 2u));
    LiveVertexOut out;
    out.position = float4(pos * 2.0f - 1.0f, 0.0f, 1.0f);
    // Display-oriented UV: (0,0) = top-leading of the screen, (1,1) = bottom-trailing.
    out.uv = float2(pos.x, 1.0f - pos.y);
    return out;
}

fragment float4 liveViewfinderFragment(
    LiveVertexOut in [[stage_in]],
    constant LivePreviewUniforms& u [[buffer(0)]],
    texture2d<float, access::sample> yTex    [[texture(0)]],
    texture2d<float, access::sample> cbcrTex [[texture(1)]],
    texture2d<float, access::sample> glowTex [[texture(2)]],
    texture3d<float, access::sample> lutTex  [[texture(3)]],
    texture2d<float, access::sample> depthBokehTex [[texture(4)]]
) {
    return liveCompositePixel(in.uv, yTex, cbcrTex, glowTex, lutTex, depthBokehTex, u);
}

// ---------------------------------------------------------------------------
// Compute wrapper for real-Metal numerical tests (identical inline math)
// ---------------------------------------------------------------------------
kernel void liveViewfinderTestKernel(
    texture2d<float, access::sample> yTex    [[texture(0)]],
    texture2d<float, access::sample> cbcrTex [[texture(1)]],
    texture2d<float, access::sample> glowTex [[texture(2)]],
    texture2d<float, access::write>  outTex  [[texture(3)]],
    texture3d<float, access::sample> lutTex  [[texture(4)]],
    texture2d<float, access::sample> depthBokehTex [[texture(5)]],
    constant LivePreviewUniforms&    u       [[buffer(0)]],
    uint2                            gid     [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
        return;
    }
    float2 uv = (float2(gid) + 0.5f) / float2(outTex.get_width(), outTex.get_height());
    outTex.write(liveCompositePixel(uv, yTex, cbcrTex, glowTex, lutTex, depthBokehTex, u), gid);
}
