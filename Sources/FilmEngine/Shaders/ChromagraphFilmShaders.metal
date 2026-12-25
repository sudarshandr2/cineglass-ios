#include <metal_stdlib>
using namespace metal;

// ===========================================================================
// CineGlass Stage 9B - Chromagraph Scene-Linear Film Pipeline kernels.
//
// Mirrors Sources/FilmEngine/FilmEditSidecar.swift (FilmEditSidecar /
// ChromagraphUniforms, 128-byte 16-byte-aligned ABI) and
// Sources/FilmEngine/FilmPipelineEngine.swift.
//
// Graph (scene-linear ACEScg input -> display-encoded Display P3 output):
//   1. chromagraphPrimaryGradeKernel  - EV, Kelvin/Tint WB, log contrast
//                                       around the 18% pivot, shadow/highlight
//                                       crossover + subtractive filmic density.
//   2. halationExtractKernel          - quarter-res highlight excess + tint.
//   3. dualKawaseDownsampleKernel     - dual-Kawase downsample chain.
//   4. dualKawaseUpsampleKernel       - dual-Kawase upsample chain.
//   5. chromagraphFinalFilmP3Kernel   - ACEScg -> Display P3, filmic shoulder,
//                                       facial screen-blended halation, toe
//                                       lift, exact 6-tetrahedra 3D LUT,
//                                       pixel-locked organic grain, Display P3
//                                       OETF.
// ===========================================================================

struct ChromagraphUniforms {
    float exposureMultiplier;
    float temperatureShift;
    float tintShift;
    float logContrast;
    float contrastPivot;
    float subtractiveDensity;
    float saturation;
    float lutIntensity;
    float4 shadowTint;
    float4 highlightTint;
    float4 halationTint;
    float halationThreshold;
    float halationStrength;
    float filmToeLift;
    float highlightRolloff;
    float grainAmplitude;
    float grainSizePx;
    float grainChromaMix;
    float sourceScaleFactor;
    uint has3DLUT;
    uint lutDimension;
    uint seed;
    uint pad0;
};

// ACEScg -> Linear Display P3 (D60 -> D65 Bradford adapted, matches Stage 4 Film V2).
constant float3x3 kACEScgToLinearP3 = float3x3(
    float3( 1.2249401f, -0.0420569f, -0.0196376f),
    float3(-0.2246988f,  1.0419968f, -0.0786361f),
    float3(-0.0002413f,  0.0000601f,  1.0982737f)
);

inline float lumaACEScg(float3 c) {
    return dot(c, float3(0.2722287f, 0.6740818f, 0.0536895f));
}

inline float3 sanitizeFinite(float3 v) {
    float3 clean = select(v, float3(0.0f), isnan(v) || isinf(v));
    return clamp(clean, float3(0.0f), float3(64.0f));
}

inline float3 encodeDisplayP3OETF(float3 x) {
    x = clamp(x, float3(0.0f), float3(1.0f));
    float3 lo = x * 12.92f;
    float3 hi = 1.055f * pow(max(x, float3(1e-6f)), float3(1.0f / 2.4f)) - 0.055f;
    return select(hi, lo, x <= float3(0.0031308f));
}

// ===========================================================================
// 1. PRIMARY LINEAR GRADE + COLOUR CROSSOVER + SUBTRACTIVE FILMIC DENSITY
// ===========================================================================
kernel void chromagraphPrimaryGradeKernel(
    texture2d<float, access::read>  inTex   [[texture(0)]],
    texture2d<float, access::write> outTex  [[texture(1)]],
    constant ChromagraphUniforms&   u       [[buffer(0)]],
    uint2                           gid     [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
        return;
    }
    float3 rgb = sanitizeFinite(inTex.read(gid).rgb);
    rgb *= u.exposureMultiplier;

    // Kelvin / tint white-balance gain in scene-linear light.
    float3 wbGain = float3(
        exp2( u.temperatureShift * 0.45f + u.tintShift * 0.15f),
        exp2(-u.tintShift * 0.25f),
        exp2(-u.temperatureShift * 0.45f + u.tintShift * 0.15f)
    );
    rgb *= wbGain;

    // Log-space contrast around the 18% scene-linear pivot.
    float pivot = max(u.contrastPivot, 1e-4f);
    float3 logRGB = log2(max(rgb, float3(1e-5f)) / pivot) * u.logContrast;
    rgb = pivot * exp2(logRGB);

    // Shadow / highlight chromatic crossover.
    float y = lumaACEScg(rgb);
    float hiW = smoothstep(0.08f, 0.65f, y);
    float shW = 1.0f - hiW;
    rgb *= max(float3(0.25f), float3(1.0f) + shW * u.shadowTint.rgb + hiW * u.highlightTint.rgb);

    // Subtractive filmic dye density: chroma-rich pixels darken smoothly.
    float y2 = max(lumaACEScg(rgb), 1e-5f);
    float3 chromaVec = rgb - float3(y2);
    float chromaMag = length(chromaVec) / (y2 + 0.15f);
    float3 satRGB = max(float3(0.0f), float3(y2) + chromaVec * u.saturation);
    float densityAtten = exp(-u.subtractiveDensity * clamp(chromaMag, 0.0f, 1.5f) * 0.65f);
    rgb = sanitizeFinite(satRGB * densityAtten);
    outTex.write(float4(rgb, 1.0f), gid);
}

// ===========================================================================
// 2. DUAL-KAWASE HALATION PYRAMID (extract -> downsample -> upsample)
// ===========================================================================
kernel void halationExtractKernel(
    texture2d<float, access::sample> inTex  [[texture(0)]],
    texture2d<float, access::write>  outTex [[texture(1)]],
    constant ChromagraphUniforms&    u      [[buffer(0)]],
    uint2                            gid    [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
        return;
    }
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(outTex.get_width(), outTex.get_height());
    float3 rgb = sanitizeFinite(inTex.sample(s, uv).rgb);
    float excess = max(lumaACEScg(rgb) - u.halationThreshold, 0.0f);
    float glow = excess / (1.0f + excess * 0.35f);
    outTex.write(float4(glow * u.halationTint.rgb, 1.0f), gid);
}

kernel void dualKawaseDownsampleKernel(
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

kernel void dualKawaseUpsampleKernel(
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

// ===========================================================================
// 3. EXACT 6-TETRAHEDRA TETRAHEDRAL 3D .CUBE LUT INTERPOLATION
// ===========================================================================
inline float3 sampleTetrahedral3DLUT(texture3d<float, access::read> lut, uint dim, float3 rgb) {
    float3 scaled = clamp(rgb, float3(0.0f), float3(1.0f)) * float(dim - 1);
    uint3 i0 = min(uint3(floor(scaled)), uint3(dim - 2));
    uint3 i1 = i0 + uint3(1);
    float3 f = scaled - float3(i0);
    float3 c000 = lut.read(uint3(i0.x, i0.y, i0.z)).rgb;
    float3 c111 = lut.read(uint3(i1.x, i1.y, i1.z)).rgb;
    if (f.x >= f.y) {
        if (f.y >= f.z) {
            float3 c100 = lut.read(uint3(i1.x, i0.y, i0.z)).rgb;
            float3 c110 = lut.read(uint3(i1.x, i1.y, i0.z)).rgb;
            return c000 + f.x * (c100 - c000) + f.y * (c110 - c100) + f.z * (c111 - c110);
        } else if (f.x >= f.z) {
            float3 c100 = lut.read(uint3(i1.x, i0.y, i0.z)).rgb;
            float3 c101 = lut.read(uint3(i1.x, i0.y, i1.z)).rgb;
            return c000 + f.x * (c100 - c000) + f.z * (c101 - c100) + f.y * (c111 - c101);
        } else {
            float3 c001 = lut.read(uint3(i0.x, i0.y, i1.z)).rgb;
            float3 c101 = lut.read(uint3(i1.x, i0.y, i1.z)).rgb;
            return c000 + f.z * (c001 - c000) + f.x * (c101 - c001) + f.y * (c111 - c101);
        }
    } else {
        if (f.z >= f.y) {
            float3 c001 = lut.read(uint3(i0.x, i0.y, i1.z)).rgb;
            float3 c011 = lut.read(uint3(i0.x, i1.y, i1.z)).rgb;
            return c000 + f.z * (c001 - c000) + f.y * (c011 - c001) + f.x * (c111 - c011);
        } else if (f.z >= f.x) {
            float3 c010 = lut.read(uint3(i0.x, i1.y, i0.z)).rgb;
            float3 c011 = lut.read(uint3(i0.x, i1.y, i1.z)).rgb;
            return c000 + f.y * (c010 - c000) + f.z * (c011 - c010) + f.x * (c111 - c011);
        } else {
            float3 c010 = lut.read(uint3(i0.x, i1.y, i0.z)).rgb;
            float3 c110 = lut.read(uint3(i1.x, i1.y, i0.z)).rgb;
            return c000 + f.y * (c010 - c000) + f.x * (c110 - c010) + f.z * (c111 - c110);
        }
    }
}

// ===========================================================================
// 4. PIXEL-LOCKED MIDTONE-WEIGHTED GRAIN + FILMIC PRINT -> DISPLAY P3
// ===========================================================================
inline float cgHash12(float2 p, uint seed) {
    int2 ip = int2(floor(p));
    uint2 q = uint2(uint(ip.x), uint(ip.y)) ^ uint2(seed * 1664525u, seed * 1013904223u);
    uint n = q.x * 374761393u + q.y * 668265263u;
    n = (n ^ (n >> 13)) * 1274126177u;
    return float(n ^ (n >> 16)) * (1.0f / 4294967296.0f);
}

inline float cgGaussianGrain(float2 coord, uint seed) {
    float u1 = max(cgHash12(coord, seed), 1e-5f);
    float u2 = cgHash12(coord + float2(17.3f, 31.7f), seed + 7u);
    return sqrt(-2.0f * log(u1)) * cos(6.2831853f * u2) * 0.35f;
}

kernel void chromagraphFinalFilmP3Kernel(
    texture2d<float, access::read>   gradedTex   [[texture(0)]],
    texture2d<float, access::sample> halationTex [[texture(1)]],
    texture3d<float, access::read>   lutTex      [[texture(2)]],
    texture2d<float, access::write>  outTex      [[texture(3)]],
    constant ChromagraphUniforms&    u           [[buffer(0)]],
    uint2                            gid         [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
        return;
    }
    constexpr sampler s(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(outTex.get_width(), outTex.get_height());
    float3 linP3 = max(kACEScgToLinearP3 * sanitizeFinite(gradedTex.read(gid).rgb), float3(0.0f));
    float3 haloP3 = max(kACEScgToLinearP3 * sanitizeFinite(halationTex.sample(s, uv).rgb), float3(0.0f))
        * u.halationStrength;

    // Filmic highlight roll-off above the knee (smooth tanh compression to 1.0).
    float knee = max(u.highlightRolloff, 0.35f);
    float head = max(1.0f - knee, 0.05f);
    float3 over = knee + head * tanh((linP3 - knee) / head);
    float3 compressed = select(over, linP3, linP3 <= float3(knee));

    // Screen-blend the red-orange halation glow prior to display encoding.
    float3 haloComp = haloP3 / (1.0f + haloP3);
    float3 clampedCompressed = clamp(compressed, float3(0.0f), float3(1.0f));
    float3 blended = float3(1.0f) - (float3(1.0f) - clampedCompressed) * (float3(1.0f) - clamp(haloComp, float3(0.0f), float3(1.0f)));
    blended = mix(float3(u.filmToeLift), float3(1.0f), blended);

    // Display P3 OETF (gamma 2.4 / sRGB-like piecewise curve).
    float3 p3 = encodeDisplayP3OETF(blended);

    // Optional 3D .cube LUT blended in display-referred P3.
    if (u.has3DLUT != 0u && u.lutIntensity > 0.0f && u.lutDimension >= 2u) {
        float3 lutRGB = sampleTetrahedral3DLUT(lutTex, u.lutDimension, p3);
        p3 = mix(p3, lutRGB, clamp(u.lutIntensity, 0.0f, 1.0f));
    }

    // Pixel-locked organic grain: divide the output pixel coordinate by sourceScaleFactor so
    // the physical grain cell size is identical on the <=1280px proxy and the full-resolution export.
    if (u.grainAmplitude > 0.0f) {
        float2 sensorCoord = (float2(gid) / max(u.sourceScaleFactor, 0.05f)) / max(u.grainSizePx, 0.5f);
        float y = dot(p3, float3(0.22897f, 0.69174f, 0.07929f));
        float midtoneWeight = pow(clamp(4.0f * y * (1.0f - y), 0.0f, 1.0f), 1.35f);
        float gMono = cgGaussianGrain(sensorCoord, u.seed);
        float3 gRGB = float3(
            cgGaussianGrain(sensorCoord, u.seed + 11u),
            cgGaussianGrain(sensorCoord, u.seed + 23u),
            cgGaussianGrain(sensorCoord, u.seed + 37u)
        );
        p3 = clamp(p3 + mix(float3(gMono), gRGB, clamp(u.grainChromaMix, 0.0f, 1.0f)) * u.grainAmplitude * midtoneWeight,
                   float3(0.0f), float3(1.0f));
    }
    outTex.write(float4(p3, 1.0f), gid);
}
