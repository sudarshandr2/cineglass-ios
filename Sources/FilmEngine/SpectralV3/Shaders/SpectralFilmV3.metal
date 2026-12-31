#include <metal_stdlib>
#include "SpectralFilmV3Common.h"
using namespace metal;

// ===========================================================================
// CineGlass Spectral Film Engine V3 (Stage 10A) — physically grounded
// multi-stage film model. Mirrors Tests/PythonReference/test_spectral_v3.py
// and the uniform ABI in Sources/FilmEngine/SpectralV3/SpectralFilmV3Types.swift.
//
// Point transform (spectralV3PointKernel, Stage 10E 4-stage 3D color science):
//   A. Deep-shadow chroma damping + row-normalized 3x3 spectral sensitization
//      matrix (mono: explicit channel weights -> scalar luma) + log exposure.
//   B. Four process-specific H&D curves (ECN-2 print, C-41 negative, E-6 slide,
//      B&W silver-gelatin).
//   C. Analytical OKLab 6-sector hue shift/saturation + saturation-by-tone +
//      luminance-gated split-toning + gamut-safe chroma compression.
//   D. Explicit hand-calibrated profiles for all 23 catalog stocks.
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

// Uniform ABIs (SpectralV3Uniforms / SpectralV3BlurUniforms) and shared inline
// helpers live in SpectralFilmV3Common.h.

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

// Positive C-41 negative/scan curve: same logistic core with a long, smooth toe/shoulder
// blend (mix sigmoid with smoothstep) for wide open midtone latitude and soft highlight roll-off.
inline float3 v3PrintDensityC41(float3 densityDelta, constant SpectralV3Uniforms& u) {
    float dMin = u.printRange.x;
    float dMax = max(u.printRange.y, dMin + 1e-4f);
    float delta = dMax - dMin;
    float gamma = max(u.printTone.z, 0.1f);
    float frac = clamp(u.printTone.w, 0.01f, 0.99f);
    float midLogit = log(frac / (1.0f - frac));
    float k = 4.0f * gamma / delta;
    float3 arg = clamp(float3(midLogit) - float3(k) * densityDelta, float3(-60.0f), float3(60.0f));
    float3 sig = float3(1.0f) / (float3(1.0f) + exp(-arg));
    float3 soft = sig * sig * (float3(3.0f) - 2.0f * sig);
    sig = mix(sig, soft, 0.35f);
    return float3(dMin) + float3(delta) * sig;
}

// Positive E-6 reversal curve: highlight-weighted reversal shaping with a tighter clean shoulder.
inline float3 v3PrintDensityE6(float3 densityDelta, constant SpectralV3Uniforms& u) {
    float dMin = u.printRange.x;
    float dMax = max(u.printRange.y, dMin + 1e-4f);
    float delta = dMax - dMin;
    float gamma = max(u.printTone.z, 0.1f);
    float frac = clamp(u.printTone.w, 0.01f, 0.99f);
    float midLogit = log(frac / (1.0f - frac));
    float k = 4.0f * gamma / delta;
    float3 arg = clamp(float3(midLogit) - float3(k) * densityDelta, float3(-60.0f), float3(60.0f));
    float3 sig = float3(1.0f) / (float3(1.0f) + exp(-arg));
    sig = pow(max(sig, float3(0.0f)), float3(1.12f));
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

// --- Pass 4: 4-stage 3D color point transform (scene-linear -> linear sRGB) --
// Stage A: deep-shadow chroma stabilization + row-normalized 3x3 spectral sensitization matrix
//          (mono: explicit channel weights project to scalar luminance).
// Stage B: 4 process-specific H&D curves (ECN-2 print, C-41 negative, E-6 slide, B&W silver).
// Stage C: analytical OKLab 6-sector hue shift/saturation + saturation-by-tone envelope +
//          luminance-gated split-toning + gamut-safe chroma compression.
// Stage D: stock profiles live in SpectralFilmV3Stocks.swift (all 23 explicit).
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
    uint process = u.process.x;
    float3 rgb = max(v3Sanitize3(scene.read(gid).rgb), float3(0.0f));

    // 0. Optional film balance gain (identity for all calibrated stocks; neutral preparation).
    float3 balanceGain = clamp(v3Sanitize3(u.printLook.yzw), float3(0.05f), float3(8.0f));
    rgb *= balanceGain;

    // Stage A.1: smooth deep-shadow chroma damping (C1 smoothstep 0.0005..0.015 luma) so noisy
    // dark pixels never explode into neon blue/cyan/magenta before log/matrix transforms.
    float y0 = v3Luma(rgb);
    float shadowDamp = v3Smoothstep(0.0005f, 0.015f, y0);
    rgb = mix(float3(y0), rgb, shadowDamp);

    // Stage A.2: row-normalized spectral sensitization matrix (rows sum to 1 => neutral grey
    // stays neutral); monochrome stocks project through explicit channel weights to scalar luma.
    float3 spec;
    if (mono) {
        float yMono = dot(u.specMatrixRow0.xyz, rgb);
        spec = float3(max(yMono, 0.0f));
    } else {
        spec = float3(
            dot(u.specMatrixRow0.xyz, rgb),
            dot(u.specMatrixRow1.xyz, rgb),
            dot(u.specMatrixRow2.xyz, rgb)
        );
        spec = max(spec, float3(0.0f));
    }

    // Stage A.3: virtual exposure + log exposure.
    float ev = clamp(u.exposure.x, -8.0f, 8.0f);
    float3 exposed = spec * exp2(ev);
    if (!mono) {
        float crosstalk = clamp(u.exposure.y, 0.0f, 1.0f);
        exposed = mix(exposed, float3(v3Luma(exposed)), crosstalk);
    }
    float3 logE = log10(clamp(exposed, float3(1e-6f), float3(1e6f)));
    float3 x = logE - float3(u.exposure.z) - float3(u.exposure.w);

    // Stage B: process-specific H&D tone curves.
    if (mono) {
        // Pure monochrome silver-gelatin curve: zero DIR crosstalk, strictly R == G == B.
        float d = v3NegDensity(x, u).r;
        float dRef = v3NegDensity(float3(0.0f), u).r;
        float dPrint = v3PrintDensity(float3(d - dRef), u).r;
        float fade = max(u.printRange.w, 0.0f);
        float paperFloor = u.printRange.x + max(u.printRange.z, 0.0f);
        dPrint = max(dPrint - fade, paperFloor);
        float trans = clamp(pow(10.0f, -(dPrint - u.printRange.x)), 0.0f, 1.0f);
        float3 linear = float3(trans);
        linear = float3(
            1.22494018f * linear.r - 0.22494018f * linear.g,
            -0.04205695f * linear.r + 1.04205695f * linear.g,
            -0.01963755f * linear.r - 0.07863605f * linear.g + 1.09827360f * linear.b
        );
        linear = max(linear, float3(0.0f));
        linear = linear * max(u.display.z, 0.0f);
        linear = float3(v3Luma(linear));
        linearOut.write(float4(v3ClampFinite01(linear), 1.0f), gid);
        return;
    }

    float3 density = v3NegDensity(x, u);
    float strength = max(u.couplerRow0.w, 0.0f);
    if (strength > 0.0f) {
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

    float dRef = v3NegDensity(float3(0.0f), u).r;
    float3 densityDelta = density - float3(dRef);
    float3 filter = float3(0.0f, -u.printTone.y, -u.printTone.x);
    densityDelta -= filter;

    float3 printDensity;
    if (process == 1u) {
        printDensity = v3PrintDensityC41(densityDelta, u);
    } else if (process == 2u) {
        printDensity = v3PrintDensityE6(densityDelta, u);
    } else {
        printDensity = v3PrintDensity(densityDelta, u);
    }
    float fade = max(u.printRange.w, 0.0f);
    float paperFloor = u.printRange.x + max(u.printRange.z, 0.0f);
    printDensity = max(printDensity - float3(fade), float3(paperFloor));

    float3 transmittance = clamp(
        pow(float3(10.0f), -(printDensity - float3(u.printRange.x))),
        float3(0.0f),
        float3(1.0f)
    );

    // Display P3 primaries -> linear sRGB (D65).
    float3 linear = float3(
        1.22494018f * transmittance.r - 0.22494018f * transmittance.g,
        -0.04205695f * transmittance.r + 1.04205695f * transmittance.g,
        -0.01963755f * transmittance.r - 0.07863605f * transmittance.g + 1.09827360f * transmittance.b
    );
    linear = max(linear, float3(0.0f));

    // Stage C: analytical OKLab 3D color shaping.
    float3 lab = v3LinearSRGBToOKLab(linear);
    float L = clamp(lab.x, 0.0f, 1.0f);
    float a = lab.y;
    float b = lab.z;
    float chroma = sqrt(a * a + b * b);
    float globalSat = max(u.printLook.x, 0.0f);
    if (chroma > 1e-7f) {
        float h = atan2(b, a);
        if (h < 0.0f) {
            h += 6.283185307179586f;
        }
        float2 hue = v3HueShiftAndSat(h, u.hueShiftA, u.hueShiftB, u.hueSatA, u.hueSatB);
        float wShadow = 1.0f - v3Smoothstep(0.0f, 0.5f, L);
        float wHigh = v3Smoothstep(0.5f, 1.0f, L);
        float wMid = max(0.0f, 1.0f - wShadow - wHigh);
        float env = wShadow * u.satTone.x + wMid * u.satTone.y + wHigh * u.satTone.z;
        float shapedChroma = chroma * hue.y * globalSat * env;
        float shapedHue = h + hue.x;
        a = shapedChroma * cos(shapedHue);
        b = shapedChroma * sin(shapedHue);
    }
    // Luminance-gated split-toning: bands taper strictly to 0 at L -> 0 and L -> 1.
    float wS = v3Smoothstep(0.0f, 0.12f, L) * (1.0f - v3Smoothstep(0.28f, 0.52f, L));
    float wM = v3Smoothstep(0.25f, 0.45f, L) * (1.0f - v3Smoothstep(0.55f, 0.78f, L));
    float wH = v3Smoothstep(0.48f, 0.72f, L) * (1.0f - v3Smoothstep(0.88f, 1.0f, L));
    a += wS * u.shadowTintAB.x + wM * u.midTintAB.x + wH * u.highTintAB.x;
    b += wS * u.shadowTintAB.y + wM * u.midTintAB.y + wH * u.highTintAB.y;
    linear = v3GamutSafeOKLabToLinear(float3(L, a, b));

    // Existing display highlight roll-off + white point.
    float y = max(v3Luma(linear), 0.0f);
    float roll = v3Smoothstep(clamp(u.display.x, 0.0f, 0.999f), 1.0f, y);
    float desat = roll * clamp(u.display.y, 0.0f, 1.0f);
    linear = linear + (float3(y) - linear) * desat;
    linear = linear * max(u.display.z, 0.0f);
    linearOut.write(float4(v3ClampFinite01(linear), 1.0f), gid);
}

// --- V3 dye-cloud grain channel (fine + clump value-noise octaves) ---------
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
