#include <metal_stdlib>
using namespace metal;

// ===========================================================================
// CineGlass Stage 9B - Expose -> Orange-Masked Negative -> Virtual Scanner.
//
// Additive photochemical engine consumed by PhotochemicalEngine.swift and
// mirrored in PhotochemicalUniforms (160 bytes, 16-byte aligned):
//   photochemicalStructuralMTFKernel - pre-grain exposure-formed optical
//                                      diffusion scaled by ISO.
//   photochemicalDevelopKernel       - logistic H&D exposure curve, sqrt(D)
//                                      grain, integral C-41 orange coupler mask
//                                      D_mask = D_mask0 * (1 - kappa * D/Dmax),
//                                      T_neg = 10^-(D_base + D_img + D_mask).
//   photochemicalScannerKernel       - rebate-referenced log-density inversion
//                                      D_scan = -log10(T_neg / T_rebate) with
//                                      Frontier SP3000 / Noritsu HS-1800 /
//                                      Optical RA-4 / Kodak 2383 / Fuji 3513
//                                      profiles, E-6 direct positive, B&W
//                                      silver + paper tone, and negative /
//                                      original inspection views.
// ===========================================================================

struct PhotochemicalUniforms {
    float4 exposure;   // x = exposureEV, y = contrast, z = structuralSigmaPx, w = iso
    float4 curve;      // xyz = gamma RGB, w = processType (0 colorNeg, 1 e6Slide, 2 blackAndWhite)
    float4 dMin;       // xyz = dMin RGB, w = grainScale
    float4 dMax;       // xyz = dMax RGB, w = paperTone
    float4 maskD0;     // xyz = D_mask0 RGB, w = kappa (0 -> zero mask)
    float4 baseFog;    // xyz = D_base RGB, w = exposureSeedBits (unused float slot)
    float4 grain;      // x = grain amplitude, y = clump radius, z = seed, w = isoGain
    float4 scanner;    // x = scanner id, y = inspection mode (0 pos, 1 neg, 2 original), z = logE0, w = viewGamma
    uint4 dims;        // x = width, y = height, z = reserved, w = reserved
};

inline float phHash12(float2 p, uint seed) {
    int2 ip = int2(floor(p));
    uint2 q = uint2(uint(ip.x), uint(ip.y)) ^ uint2(seed * 1664525u, seed * 1013904223u);
    uint n = q.x * 374761393u + q.y * 668265263u;
    n = (n ^ (n >> 13)) * 1274126177u;
    return float(n ^ (n >> 16)) * (1.0f / 4294967296.0f);
}

inline float3 phSanitize(float3 v) {
    float3 clean = select(v, float3(0.0f), isnan(v) || isinf(v));
    return clamp(clean, float3(0.0f), float3(64.0f));
}

inline float3 phEncodeOETF(float3 x) {
    x = clamp(x, float3(0.0f), float3(1.0f));
    float3 lo = x * 12.92f;
    float3 hi = 1.055f * pow(max(x, float3(1e-6f)), float3(1.0f / 2.4f)) - 0.055f;
    return select(hi, lo, x <= float3(0.0031308f));
}

// ---------------------------------------------------------------------------
// 1. Exposure-formed structural MTF diffusion (9-tap Gaussian, H or V)
// ---------------------------------------------------------------------------
kernel void photochemicalStructuralMTFKernel(
    texture2d<float, access::read>  inTex    [[texture(0)]],
    texture2d<float, access::write> outTex   [[texture(1)]],
    constant PhotochemicalUniforms& u        [[buffer(0)]],
    constant int2&                  axis     [[buffer(1)]],
    uint2                           tid      [[thread_position_in_grid]]
) {
    uint width = inTex.get_width();
    uint height = inTex.get_height();
    if (tid.x >= width || tid.y >= height) {
        return;
    }
    float sigma = max(u.exposure.z, 0.35f);
    float invTwoSigmaSq = 1.0f / (2.0f * sigma * sigma);
    float3 sum = float3(0.0f);
    float weightSum = 0.0f;
    int2 origin = int2(tid);
    int2 stepDir = (axis.x != 0) ? int2(1, 0) : int2(0, 1);
    for (int k = -3; k <= 3; ++k) {
        int2 p = origin + stepDir * k;
        int cx = clamp(p.x, 0, int(width) - 1);
        int cy = clamp(p.y, 0, int(height) - 1);
        float w = exp(-float(k * k) * invTwoSigmaSq);
        sum += phSanitize(inTex.read(uint2(uint(cx), uint(cy))).rgb) * w;
        weightSum += w;
    }
    outTex.write(float4(sum / max(weightSum, 1e-6f), 1.0f), tid);
}

// ---------------------------------------------------------------------------
// 2. Exposure curve + sqrt(D) grain + integral C-41 orange coupler mask
// ---------------------------------------------------------------------------
kernel void photochemicalDevelopKernel(
    texture2d<float, access::read>  inTex  [[texture(0)]],
    texture2d<float, access::write> outTex [[texture(1)]],
    constant PhotochemicalUniforms& u      [[buffer(0)]],
    uint2                           gid    [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
        return;
    }
    float3 linearRGB = phSanitize(inTex.read(gid).rgb);
    int processType = int(round(u.curve.w));

    // Panchromatic silver-gelatin luminance (orthopanchromatic weighting is applied when
    // the B&W flag w is set through the paper tone channel in the scanner stage).
    float bwLuma = dot(linearRGB, float3(0.30f, 0.59f, 0.11f));
    if (processType == 2) {
        linearRGB = float3(bwLuma);
    }

    // Virtual exposure trim (stops) and log exposure around the 18% scene pivot.
    float evGain = exp2(u.exposure.x);
    float3 scene = max(linearRGB * evGain, float3(1e-6f));
    float3 logE = (log2(scene / 0.18f) * 0.5f) + u.scanner.z;

    // Logistic H&D characteristic curve: D_img = dMin + (dMax - dMin) * sigmoid(gamma * logE).
    // Colour negative and E-6 share the rising sensitometric curve; the negative is then
    // orange-masked and inverted by the scanner, the E-6 slide is a direct positive with no mask.
    float3 x = clamp(logE * u.curve.rgb, float3(-24.0f), float3(24.0f));
    float3 sig = 1.0f / (1.0f + exp(-x));
    float3 dImg = u.dMin.rgb + (u.dMax.rgb - u.dMin.rgb) * sig;

    // Exposure-formed structural grain: sigma ~ sqrt(D) (clumped, ISO-scaled, deterministic).
    float grainAmp = u.grain.x * max(u.dMin.w, 0.0f);
    if (grainAmp > 0.0f) {
        uint seed = uint(u.grain.z);
        float clump = max(u.grain.y, 0.5f);
        float2 gp = float2(gid) / clump;
        float n0 = phHash12(floor(gp), seed) - 0.5f;
        float n1 = phHash12(floor(gp) + float2(13.0f, 29.0f), seed + 17u) - 0.5f;
        float n2 = phHash12(floor(gp) + float2(41.0f, 7.0f), seed + 31u) - 0.5f;
        float3 noise = float3(n0, mix(n0, n1, 0.65f), mix(n0, n2, 0.65f));
        float densityNorm = clamp(dot(dImg, float3(1.0f / 3.0f)) / max(dot(u.dMax.rgb, float3(1.0f / 3.0f)), 0.05f), 0.0f, 1.0f);
        float exposureShape = 0.35f + 0.65f * sig.x; // exposure-formed: stronger where image formed
        float3 grain = noise * sqrt(densityNorm) * grainAmp * exposureShape * (1.0f + 0.6f * u.grain.w);
        dImg = clamp(dImg + grain, float3(0.0f), u.dMax.rgb * 1.35f);
    }

    // Integral C-41 orange coupler mask (zero when kappa == 0: E-6 / B&W):
    //   D_mask = D_mask0 * (1 - kappa * clamp(D_img / D_max, 0, 1))
    float3 ratio = clamp(dImg / max(u.dMax.rgb, float3(0.05f)), float3(0.0f), float3(1.0f));
    float kappa = max(u.maskD0.w, 0.0f);
    float3 dMask = max(u.maskD0.rgb, float3(0.0f)) * (float3(1.0f) - kappa * ratio);

    // T_neg = 10^-(D_base + D_img + D_mask)
    float3 totalDensity = max(u.baseFog.rgb, float3(0.0f)) + dImg + dMask;
    float3 tNeg = pow(float3(10.0f), -totalDensity);
    outTex.write(float4(tNeg, dot(tNeg, float3(0.2126f, 0.7152f, 0.0722f))), gid);
}

// ---------------------------------------------------------------------------
// 3. Virtual scanner: rebate-referenced log-density inversion + profiles
// ---------------------------------------------------------------------------
inline float3 phScannerResponse(float3 dNeg, constant PhotochemicalUniforms& u, int scannerId) {
    // Scanner profile contrast / colour matrix / shadow lift / print gamma.
    float contrast = 1.0f;
    float3x3 matrix = float3x3(
        float3(1.0f, 0.0f, 0.0f),
        float3(0.0f, 1.0f, 0.0f),
        float3(0.0f, 0.0f, 1.0f)
    );
    float3 lift = float3(0.0f);
    float printGamma = 2.2f;
    switch (scannerId) {
        case 1: { // Frontier SP3000: crisp contrast, slightly cool/clean shadows
            contrast = 1.10f;
            matrix = float3x3(
                float3( 1.02f, -0.015f,  0.0f),
                float3(-0.01f,  1.015f,  0.0f),
                float3( 0.0f,  -0.01f,   1.035f)
            );
            lift = float3(0.004f, 0.006f, 0.010f);
            printGamma = 2.24f;
            break;
        }
        case 2: { // Noritsu HS-1800: softer contrast, warm highlights, lifted shadows
            contrast = 0.90f;
            matrix = float3x3(
                float3( 1.02f,  0.008f,  0.0f),
                float3( 0.0f,   1.0f,    0.004f),
                float3( 0.0f,  -0.006f,  0.985f)
            );
            lift = float3(0.026f, 0.022f, 0.018f);
            printGamma = 2.12f;
            break;
        }
        case 3: { // Optical RA-4 paper: dense punchy print, warm paper base
            contrast = 1.24f;
            matrix = float3x3(
                float3( 1.03f, -0.02f,   0.0f),
                float3( 0.0f,   1.02f,  -0.01f),
                float3( 0.0f,  -0.015f,  0.98f)
            );
            lift = float3(0.012f, 0.010f, 0.006f);
            printGamma = 2.42f;
            break;
        }
        case 4: { // Kodak 2383 motion-picture print: high contrast, rich warm highlights
            contrast = 1.32f;
            matrix = float3x3(
                float3( 1.04f, -0.025f,  0.0f),
                float3( 0.0f,   1.02f,  -0.012f),
                float3( 0.0f,  -0.020f,  0.97f)
            );
            lift = float3(0.016f, 0.013f, 0.008f);
            printGamma = 2.36f;
            break;
        }
        case 5: { // Fuji 3513 motion-picture print: emerald shadows, velvety highlights
            contrast = 1.16f;
            matrix = float3x3(
                float3( 0.965f, 0.0f,   0.0f),
                float3(-0.018f, 1.04f,  0.0f),
                float3( 0.0f,  -0.015f, 1.02f)
            );
            lift = float3(0.008f, 0.016f, 0.012f);
            printGamma = 2.28f;
            break;
        }
        default: {
            contrast = 1.0f;
            break;
        }
    }
    // Negative density -> positive-working print density: denser negative regions receive less
    // printer light and therefore print brighter. Contrast pivots around the mid print density.
    float3 printDensityRaw = max(float3(2.25f) - max(dNeg, float3(0.0f)), float3(0.0f)) * 0.9f;
    float3 centered = float3(0.75f) + (printDensityRaw - float3(0.75f)) * contrast;
    float3 printD = matrix * max(centered, float3(0.02f));
    float3 transmittance = pow(float3(10.0f), -printD);
    float3 displayLin = pow(clamp(transmittance, float3(0.0f), float3(1.0f)), float3(printGamma / 2.2f));
    return clamp(displayLin + lift, float3(0.0f), float3(1.0f));
}

kernel void photochemicalScannerKernel(
    texture2d<float, access::read>  tNegTex [[texture(0)]],
    texture2d<float, access::write> outTex  [[texture(1)]],
    constant PhotochemicalUniforms& u       [[buffer(0)]],
    uint2                           gid     [[thread_position_in_grid]]
) {
    if (gid.x >= outTex.get_width() || gid.y >= outTex.get_height()) {
        return;
    }
    float4 tSample = tNegTex.read(gid);
    float3 tNeg = max(tSample.rgb, float3(1e-6f));
    int processType = int(round(u.curve.w));
    int scannerId = int(round(u.scanner.x));
    int inspectionMode = int(round(u.scanner.y));
    float viewGamma = max(u.scanner.w, 0.5f);

    // Rebate-referenced log-density inversion: D_scan = -log10(T_neg / T_rebate),
    // where T_rebate = 10^-D_base is the unexposed base+fog transmittance.
    float3 tRebate = pow(float3(10.0f), -max(u.baseFog.rgb, float3(0.0f)));
    float3 dScan = -log10(tNeg / tRebate);

    // Inspection mode 1: un-inverted negative view (backlit film on a light box).
    if (inspectionMode == 1) {
        float3 negativeView = pow(clamp(tNeg / max(tRebate, float3(1e-5f)), float3(0.0f), float3(1.0f)),
                                   float3(1.0f / viewGamma));
        if (processType == 1) {
            // E-6 reversal: ZERO orange mask -> un-inverted slide view is neutral dye density.
            negativeView = clamp(negativeView, float3(0.0f), float3(1.0f));
        } else if (processType == 2) {
            // Silver gelatin B&W: neutral monochrome negative.
            float grey = dot(negativeView, float3(0.2126f, 0.7152f, 0.0722f));
            negativeView = clamp(float3(grey) * 0.92f + float3(0.04f), float3(0.0f), float3(1.0f));
        } else {
            // C-41 colour negative: luminous orange integral coupler mask base.
            negativeView = clamp(float3(0.94f, 0.82f, 0.66f) * (0.35f + 0.65f * negativeView), float3(0.0f), float3(1.0f));
        }
        outTex.write(float4(phEncodeOETF(negativeView), 1.0f), gid);
        return;
    }

    // Inspection mode 2: original scene-linear negative frame (neutral sRGB display).
    if (inspectionMode == 2) {
        // Reconstruct relative scene exposure from the developed density (inverse logistic-lite).
        float3 density = max(dScan, float3(0.0f)) / max(u.dMax.rgb, float3(0.05f));
        float3 original = pow(clamp(density, float3(0.0f), float3(1.0f)), float3(1.0f / 2.2f) * float3(1.0f / max(u.curve.rgb, float3(0.2f))));
        outTex.write(float4(phEncodeOETF(original * 1.05f), 1.0f), gid);
        return;
    }

    float3 displayLin;
    if (processType == 1) {
        // E-6 colour reversal: direct positive working image (zero orange mask). Normalised
        // exposure tone rises with scene exposure -> bright slide highlights, dense blacks.
        float3 span = max(u.dMax.rgb - u.dMin.rgb, float3(0.1f));
        float3 tone = clamp((dScan - u.dMin.rgb) / span, float3(0.0f), float3(1.0f));
        float e6Contrast = 1.0f;
        if (scannerId == 1) { e6Contrast = 1.08f; }
        else if (scannerId == 2) { e6Contrast = 0.95f; }
        else if (scannerId == 4) { e6Contrast = 1.18f; }
        else if (scannerId == 5) { e6Contrast = 1.08f; }
        tone = clamp((tone - float3(0.5f)) * e6Contrast + float3(0.5f), float3(0.0f), float3(1.0f));
        float3 e6Lift = (scannerId == 2) ? float3(0.012f, 0.010f, 0.008f) : float3(0.0f);
        displayLin = clamp(pow(tone, float3(1.05f)) * 0.94f + e6Lift, float3(0.0f), float3(1.0f));
    } else if (processType == 2) {
        // Silver gelatin B&W: monochrome density + warm/cool silver paper tone.
        float3 paper = phScannerResponse(float3(dScan.x), u, scannerId);
        float grey = clamp(paper.x, 0.0f, 1.0f);
        float tone = clamp(u.dMax.w, -1.0f, 1.0f);
        float3 toneTint = float3(1.0f + 0.035f * tone, 1.0f + 0.008f * tone, 1.0f - 0.045f * tone);
        displayLin = clamp(float3(grey) * toneTint, float3(0.0f), float3(1.0f));
    } else {
        // C-41 colour negative: remove orange mask cast in log-density space, then print.
        float3 maskRef = max(u.maskD0.rgb, float3(0.0f)) * (1.0f - max(u.maskD0.w, 0.0f) * 0.45f);
        // Scanner white-balance removes ~82% of the integral mask; residual warms the print.
        float3 corrected = max(dScan - maskRef * 0.82f, float3(0.0f));
        displayLin = phScannerResponse(corrected, u, scannerId);
    }

    // Scene-referred negative film curve contrast trim (user/auto timing).
    float3 toned = clamp(displayLin * max(u.exposure.y, 0.2f), float3(0.0f), float3(1.0f));
    outTex.write(float4(phEncodeOETF(toned), 1.0f), gid);
}
