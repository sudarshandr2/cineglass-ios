#include <metal_stdlib>
using namespace metal;

// ===========================================================================
// CineGlass Spectral Film Engine V3 (Stage 10A) — physically grounded
// multi-stage film model. Mirrors Tests/PythonReference/test_spectral_v3.py
// and the uniform ABI in Sources/FilmEngine/SpectralV3/SpectralFilmV3Types.swift.
//
// Point transform (spectralV3PointKernel, CubeLUT-style color parity):
//   1. Scene-linear -> emulsion log-exposure with stock channel crosstalk.
//   2. Negative H&D curves: soft toe, straight-line gamma, tanh shoulder.
//   3. Interlayer DIR coupler matrix (zero row sum => neutral grey invariant).
//   4. Print-film coupling + enlarger Y/M filter balance -> print H&D curve
//      (mono stocks bypass color coupling into a neutral silver curve).
//   5. Dye transmittance -> Display P3 primaries -> linear sRGB + smooth
//      highlight saturation roll-off + neutral D65 white point.
//
// Spatial passes (kept separate so the point transform stays LUT-verifiable):
//   * spectralV3HalationExcessKernel + spectralV3BlurKernel (H/V, wide+core)
//     + spectralV3HalationCompositeKernel: warm red-orange anti-halation
//     scatter triggered only above scene-linear threshold (default 1.0).
//   * spectralV3GrainEncodeKernel: luminance- and negative-format-weighted
//     organic dye-cloud grain (restrained in toe/shadows and speculars,
//     resolution-independent film-gauge scaling from the 4032 px 12 MP long
//     edge) + sRGB display OETF.
//
// Every stage clamps / guards non-finite and half-overflow inputs.
// ===========================================================================

// --- Shared uniform ABI (224 bytes, 16-byte aligned; mirror in Swift) -------
struct SpectralV3Uniforms {
    uint4 dimensions;   // x=width, y=height, z=grain seed, w=flags (bit0 mono, bit1 grain)
    float4 exposure;    // x=evOffset, y=channelCrosstalk, z=log10(midGray), w=layerSpeedLogE
    float4 negCurve;    // x=gamma, y=toeWidth, z=toeKnee, w=shoulderKnee
    float4 negRange;    // x=dMin, y=dMax, z=shoulderSoftness, w=reserved
    float4 couplerRow0; // xyz=row0, w=couplerStrength
    float4 couplerRow1; // xyz=row1
    float4 couplerRow2; // xyz=row2
    float4 printTone;   // x=filterWarmth, y=filterTint, z=printGamma, w=printMidTone fraction
    float4 printRange;  // x=printDMin, y=printDMax, z=paperBlack, w=fadeLift
    float4 printLook;   // x=saturation, y/z/w=inputBalanceRGB film balance gain (1 = identity)
    float4 halation;    // x=threshold, y=strength, z=wideSigmaPx, w=coreSigmaPx
    float4 halationTint;// xyz=tint, w=reserved
    float4 grain;       // x=sigma, y=scale, z=dyeCloudSize, w=reserved
    float4 display;     // x=highlightDesatStart, y=highlightDesatStrength, z=whitePoint
};

// --- Blur uniform ABI (32 bytes, 16-byte aligned) ---------------------------
struct SpectralV3BlurUniforms {
    uint4 geometry;     // x=width, y=height, z=radius(px), w=axis (0=H, 1=V)
    float4 params;      // x=sigma(px), y/z/w=reserved
};

// --- Inline helpers --------------------------------------------------------

inline float v3Sanitize(float x) {
    if (isnan(x)) {
        return 0.0f;
    }
    if (isinf(x)) {
        return x > 0.0f ? 65504.0f : 0.0f;
    }
    return clamp(x, -65504.0f, 65504.0f);
}

inline float3 v3Sanitize3(float3 v) {
    return float3(v3Sanitize(v.r), v3Sanitize(v.g), v3Sanitize(v.b));
}

inline float3 v3ClampFinite01(float3 v) {
    float3 s = v3Sanitize3(v);
    return clamp(s, float3(0.0f), float3(1.0f));
}

inline float v3Luma(float3 rgb) {
    return dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
}

inline float v3Smoothstep(float edge0, float edge1, float x) {
    float t = clamp((x - edge0) / max(edge1 - edge0, 1e-6f), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

inline float v3SRGBOETF(float x) {
    float c = clamp(x, 0.0f, 1.0f);
    if (c <= 0.0031308f) {
        return 12.92f * c;
    }
    return 1.055f * pow(c, 1.0f / 2.4f) - 0.055f;
}

// Stable log10(1 + 10^x): avoids float overflow for large |x|.
inline float v3SoftplusLog10(float x) {
    float t = clamp(x, -60.0f, 60.0f);
    if (t > 12.0f) {
        return t + log10(1.0f + pow(10.0f, -t));
    }
    return log10(1.0f + pow(10.0f, t));
}

// Negative H&D characteristic: soft toe + straight-line gamma + tanh shoulder.
inline float3 v3NegDensity(float3 x, constant SpectralV3Uniforms& u) {
    float gamma = max(u.negCurve.x, 1e-3f);
    float w = max(u.negCurve.y, 0.02f);
    float xToe = u.negCurve.z;
    float xShoulder = u.negCurve.w;
    float dMin = u.negRange.x;
    float dMax = max(u.negRange.y, dMin + 1e-4f);
    float soft = max(u.negRange.z, 0.05f);

    float3 arg = (x - float3(xToe)) / w;
    float3 dToe = float3(dMin) + gamma * w * float3(
        v3SoftplusLog10(arg.x),
        v3SoftplusLog10(arg.y),
        v3SoftplusLog10(arg.z)
    );
    float dShoulderStart = dMin + gamma * w * v3SoftplusLog10((xShoulder - xToe) / w);
    float span = max(dMax - dShoulderStart, 1e-4f);
    float3 over = max(dToe - float3(dShoulderStart), float3(0.0f));
    float3 dShoulder = float3(dShoulderStart) + float3(span) * tanh(over / float3(span * soft));
    return select(dToe, dShoulder, dToe > float3(dShoulderStart));
}

// Positive-working print H&D curve (logistic, slope printGamma at midpoint).
inline float3 v3PrintDensity(float3 densityDelta, constant SpectralV3Uniforms& u) {
    float dMin = u.printRange.x;
    float dMax = max(u.printRange.y, dMin + 1e-4f);
    float delta = dMax - dMin;
    float gamma = max(u.printTone.z, 0.1f);
    float frac = clamp(u.printTone.w, 0.01f, 0.99f);
    float midLogit = log(frac / (1.0f - frac));
    float k = 4.0f * gamma / delta;
    float3 arg = clamp(float3(midLogit) - float3(k) * densityDelta, float3(-60.0f), float3(60.0f));
    float3 sig = float3(1.0f) / (float3(1.0f) + exp(-arg));
    return float3(dMin) + float3(delta) * sig;
}

// --- Pass 1: Halation excess (scene-linear highlights above threshold) ------
kernel void spectralV3HalationExcessKernel(
    texture2d<float, access::read> scene [[texture(0)]],
    texture2d<float, access::write> excessOut [[texture(1)]],
    constant SpectralV3Uniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= excessOut.get_width() || gid.y >= excessOut.get_height()) {
        return;
    }
    float3 rgb = max(v3Sanitize3(scene.read(gid).rgb), float3(0.0f));
    float excess = max(v3Luma(rgb) - u.halation.x, 0.0f);
    excessOut.write(float4(excess, 0.0f, 0.0f, 1.0f), gid);
}

// --- Pass 2: Separable truncated Gaussian (normalized, clamped edges) -------
kernel void spectralV3BlurKernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant SpectralV3BlurUniforms& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = params.geometry.x;
    uint height = params.geometry.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int radius = int(params.geometry.z);
    bool horizontal = params.geometry.w == 0u;
    float sigma = max(params.params.x, 0.1f);
    int center = horizontal ? int(gid.x) : int(gid.y);
    int limit = horizontal ? int(width) : int(height);
    float sum = 0.0f;
    float weightSum = 0.0f;
    for (int k = -radius; k <= radius; ++k) {
        int s = clamp(center + k, 0, limit - 1);
        uint2 coord = horizontal ? uint2(uint(s), gid.y) : uint2(gid.x, uint(s));
        float kf = float(k) / sigma;
        float weight = exp(-0.5f * kf * kf);
        sum += weight * input.read(coord).r;
        weightSum += weight;
    }
    output.write(float4(sum / max(weightSum, 1e-6f), 0.0f, 0.0f, 1.0f), gid);
}

// --- Pass 3: Halation composite (warm red-orange additive scatter) ----------
kernel void spectralV3HalationCompositeKernel(
    texture2d<float, access::read> scene [[texture(0)]],
    texture2d<float, access::read> wide [[texture(1)]],
    texture2d<float, access::read> core [[texture(2)]],
    texture2d<float, access::write> output [[texture(3)]],
    constant SpectralV3Uniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
        return;
    }
    float3 rgb = max(v3Sanitize3(scene.read(gid).rgb), float3(0.0f));
    float halo = 0.70f * v3Sanitize(wide.read(gid).r) + 0.30f * v3Sanitize(core.read(gid).r);
    float strength = max(u.halation.y, 0.0f);
    float3 tint = max(u.halationTint.xyz, float3(0.0f));
    float3 out = rgb + (strength * max(halo, 0.0f)) * tint;
    out = clamp(v3Sanitize3(out), float3(0.0f), float3(65504.0f));
    output.write(float4(out, 1.0f), gid);
}

// --- Pass 4: Pure point transform (scene-linear -> linear display RGB) ------
kernel void spectralV3PointKernel(
    texture2d<float, access::read> scene [[texture(0)]],
    texture2d<float, access::write> linearOut [[texture(1)]],
    constant SpectralV3Uniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= linearOut.get_width() || gid.y >= linearOut.get_height()) {
        return;
    }
    bool mono = (u.dimensions.w & 1u) != 0u;
    float3 rgb = max(v3Sanitize3(scene.read(gid).rgb), float3(0.0f));

    // 0. Film balance gain (tungsten-balance compensation): cancels the CAT16 warm bias of the
    //    shared V2 prepare step for tungsten-balanced stocks so 500T prints balanced vs 250D.
    float3 balanceGain = clamp(v3Sanitize3(u.printLook.yzw), float3(0.05f), float3(8.0f));
    rgb *= balanceGain;

    // 1. Scene-linear -> emulsion log-exposure (+EV offset, channel crosstalk).
    float ev = clamp(u.exposure.x, -8.0f, 8.0f);
    float3 exposedLinear = rgb * exp2(ev);
    float3 exposed;
    if (mono) {
        exposed = float3(v3Luma(exposedLinear));
    } else {
        float crosstalk = clamp(u.exposure.y, 0.0f, 1.0f);
        exposed = mix(exposedLinear, float3(v3Luma(exposedLinear)), crosstalk);
    }
    float3 logE = log10(clamp(exposed, float3(1e-6f), float3(1e6f)));
    float3 x = logE - float3(u.exposure.z) - float3(u.exposure.w);

    // 2. Negative H&D characteristic curves.
    float3 density = v3NegDensity(x, u);

    // 3. Interlayer DIR coupler matrix (zero row sum keeps neutral grey exact).
    float strength = max(u.couplerRow0.w, 0.0f);
    if (!mono && strength > 0.0f) {
        float3 rel = max(density - float3(u.negRange.x), float3(0.0f));
        float3 inhibition = float3(
            dot(u.couplerRow0.xyz, rel),
            dot(u.couplerRow1.xyz, rel),
            dot(u.couplerRow2.xyz, rel)
        );
        density = clamp(
            density - strength * inhibition,
            float3(u.negRange.x),
            float3(u.negRange.y)
        );
    }

    // 4. Print-film coupling: negative density + Y/M enlarger filter balance.
    float dRef = v3NegDensity(float3(0.0f), u).r;
    float3 densityDelta = density - float3(dRef);
    if (!mono) {
        float3 filter = float3(0.0f, -u.printTone.y, -u.printTone.x);
        densityDelta -= filter;
    }
    float3 printDensity = v3PrintDensity(densityDelta, u);
    float fadeLift = max(u.printRange.w, 0.0f);
    float paperFloor = u.printRange.x + max(u.printRange.z, 0.0f);
    printDensity = max(printDensity - float3(fadeLift), float3(paperFloor));

    float3 transmittance = clamp(
        pow(float3(10.0f), -(printDensity - float3(u.printRange.x))),
        float3(0.0f),
        float3(1.0f)
    );
    if (mono) {
        transmittance = float3(transmittance.r);
    } else {
        float saturation = max(u.printLook.x, 0.0f);
        float yT = v3Luma(transmittance);
        transmittance = mix(float3(yT), transmittance, saturation);
        transmittance = clamp(transmittance, float3(0.0f), float3(1.0f));
    }

    // 5. Display P3 primaries -> linear sRGB (D65) + smooth highlight roll-off.
    float3 linear = float3(
        1.22494018f * transmittance.r - 0.22494018f * transmittance.g,
        -0.04205695f * transmittance.r + 1.04205695f * transmittance.g,
        -0.01963755f * transmittance.r - 0.07863605f * transmittance.g + 1.09827360f * transmittance.b
    );
    linear = max(linear, float3(0.0f));
    float y = max(v3Luma(linear), 0.0f);
    float roll = v3Smoothstep(clamp(u.display.x, 0.0f, 0.999f), 1.0f, y);
    float desat = roll * clamp(u.display.y, 0.0f, 1.0f);
    linear = linear + (float3(y) - linear) * desat;
    linear = linear * max(u.display.z, 0.0f);
    if (mono) {
        linear = float3(v3Luma(linear));
    }
    linearOut.write(float4(v3ClampFinite01(linear), 1.0f), gid);
}

// --- Deterministic PCG / Box-Muller / value-noise grain helpers -------------
inline uint v3PCGHash(uint value) {
    uint state = value * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

inline float v3UnitFromHash(uint h) {
    return (float(h >> 8u) + 0.5f) * (1.0f / 16777216.0f);
}

inline float v3Gaussian(uint seed, uint x, uint y, uint channel) {
    uint base = seed ^ (x * 0x9E3779B9u) ^ (y * 0x85EBCA6Bu) ^ (channel * 0xC2B2AE35u);
    uint h1 = v3PCGHash(base ^ 0xA511E9B3u);
    uint h2 = v3PCGHash(base ^ 0x63D83595u);
    float u1 = v3UnitFromHash(h1);
    float u2 = v3UnitFromHash(h2);
    float r = sqrt(-2.0f * log(max(u1, 1e-7f)));
    return r * cos(6.283185307179586f * u2);
}

inline float v3CloudNoise(uint seed, float fx, float fy, uint channel) {
    float ix = floor(fx);
    float iy = floor(fy);
    float tx = fx - ix;
    float ty = fy - iy;
    float sx = tx * tx * (3.0f - 2.0f * tx);
    float sy = ty * ty * (3.0f - 2.0f * ty);
    uint x0 = uint(max(ix, 0.0f));
    uint y0 = uint(max(iy, 0.0f));
    float n00 = v3Gaussian(seed, x0, y0, channel);
    float n10 = v3Gaussian(seed, x0 + 1u, y0, channel);
    float n01 = v3Gaussian(seed, x0, y0 + 1u, channel);
    float n11 = v3Gaussian(seed, x0 + 1u, y0 + 1u, channel);
    float wx0 = 1.0f - sx;
    float wx1 = sx;
    float wy0 = 1.0f - sy;
    float wy1 = sy;
    float nx0 = n00 * wx0 + n10 * wx1;
    float nx1 = n01 * wx0 + n11 * wx1;
    float value = nx0 * wy0 + nx1 * wy1;
    // Variance-preserving normalization keeps unit-variance grain under bilinear interpolation
    // (12 MP gauge = 1:1; 48 MP gauge = 2 px cells with no contrast washout).
    float norm = sqrt((wx0 * wx0 + wx1 * wx1) * (wy0 * wy0 + wy1 * wy1));
    return value / max(norm, 1e-6f);
}

inline float v3GrainChannel(uint seed, uint x, uint y, uint channel, float cloudSize, float gauge) {
    float px = float(x);
    float py = float(y);
    float fine = v3CloudNoise(seed, px / gauge, py / gauge, channel);
    float cell = max(cloudSize, 1.0f) * gauge;
    float clump = v3CloudNoise(seed, px / cell, py / cell, channel);
    return 0.60f * fine + 0.40f * clump;
}

// --- Pass 5: Organic dye-cloud grain + sRGB display OETF --------------------
kernel void spectralV3GrainEncodeKernel(
    texture2d<float, access::read> linearIn [[texture(0)]],
    texture2d<float, access::write> displayOut [[texture(1)]],
    constant SpectralV3Uniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= displayOut.get_width() || gid.y >= displayOut.get_height()) {
        return;
    }
    bool mono = (u.dimensions.w & 1u) != 0u;
    bool grainOn = (u.dimensions.w & 2u) != 0u;
    float3 linear = v3ClampFinite01(linearIn.read(gid).rgb);

    if (grainOn && u.grain.x > 0.0f && u.grain.y > 0.0f) {
        float luma = v3Luma(linear);
        float toeGate = v3Smoothstep(0.0015f, 0.035f, luma);
        float specGate = 1.0f - v3Smoothstep(0.82f, 1.0f, luma);
        float sigma = max(u.grain.x, 0.0f) * max(u.grain.y, 0.0f) * toeGate * specGate;
        uint seed = u.dimensions.z;
        float gauge = max(float(max(u.dimensions.x, u.dimensions.y)) / 4032.0f, 1.0f);
        float3 noise;
        if (mono) {
            float n = v3GrainChannel(seed, gid.x, gid.y, 0u, u.grain.z, gauge);
            noise = float3(n);
        } else {
            noise = float3(
                v3GrainChannel(seed, gid.x, gid.y, 0u, u.grain.z, gauge),
                v3GrainChannel(seed, gid.x, gid.y, 1u, u.grain.z, gauge),
                v3GrainChannel(seed, gid.x, gid.y, 2u, u.grain.z, gauge)
            );
        }
        linear = clamp(linear + noise * sigma, float3(0.0f), float3(1.0f));
        if (mono) {
            linear = float3(v3Luma(linear));
        }
    }

    float3 encoded = float3(
        v3SRGBOETF(linear.r),
        v3SRGBOETF(linear.g),
        v3SRGBOETF(linear.b)
    );
    displayOut.write(float4(v3ClampFinite01(encoded), 1.0f), gid);
}
