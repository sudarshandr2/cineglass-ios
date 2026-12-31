#include <metal_stdlib>
#include "SpectralFilmV3Common.h"
using namespace metal;

// ===========================================================================
// CineGlass Spectral Film Engine V4 (Stage 10D, opt-in "Spectral V4 (Beta)")
//
// Photochemical-physics upgrade layered on the calibrated V3 point transform
// (reuses spectralV3PointKernel / spectralV3BlurKernel from SpectralFilmV3.metal):
//
// 1. Halation V4 (scene-linear, threshold-gated):
//    * soft-knee highlight boost: slope 28x at the threshold, saturating with a
//      protectEV = 3 stop ceiling (threshold * (2^3 - 1));
//    * multi-bounce back-reflection: B_k = Gauss(sigma_1)^k * excess, so
//      sigma_k = sqrt(k) * sigma_1; weights rho^(k-1) renormalized (rho = 0.5);
//    * in-emulsion scatter: whole-scene mix with a 2 um core + 9 um tail PSF.
// 2. Dye-cloud grain V4 (per-channel, physical um scale):
//    * fine cloud sigma um (R,G,B) + 3.3x clump octave (variance preserving);
//    * density-dependent binomial variance p(1-p) + r p^2 (r = 0.245);
//    * per-pixel std scaled by the square-pixel Parseval transfer vs the 12 MP
//      gauge (8.9286 um/px), keeping the 48 um aperture RMS invariant;
//    * toe / specular gates preserved from V3.
// 3. Spatial DIR coupler inhibition on the grain residual:
//    delta_out = delta - alpha(DeltaD) * (K_L * delta)
//    alpha = gamma*DeltaD / (1 + gamma*DeltaD), DeltaD = -log10(luma)
//    K_L = (1 - w) * Gauss(sigma_L) + w * Exp(lambda_L)
//    (Gaussian + exponential tail filters run as separable 3-channel passes).
//
// Large-canvas half-resolution pyramid (Stage 10D-Fix, > 16 MP exports):
//   The smooth low-frequency V4 passes — the halation excess + multi-bounce blur chain,
//   in-emulsion scatter and the spatial-DIR Gaussian/exponential tail — run on a
//   half-resolution copy (box 2x2 downsample, blur with sigma/2 and lambda/2, then
//   bilinear upsample via normalized `sample` in the composite/encode kernels). The
//   point transform, full-res dye-cloud grain field and sRGB encode stay at full
//   resolution. At <= 16 MP every pass runs at full resolution (scale = 1), bit-exact
//   with the 12 MP Python reference; the scale-2 path is mirrored by the Python
//   reference's `scale=2` branch and preserves halo energy and DIR inhibition physics.
//
// Mirrored 1:1 by Tests/PythonReference/test_spectral_v3.py (V4 section) and the
// uniform ABI in Sources/FilmEngine/SpectralV3/SpectralFilmV3Types.swift.
// ===========================================================================

// --- Uniform ABIs (16-byte aligned; mirror in Swift) ------------------------
// SpectralV3Uniforms (416 B) is shared via SpectralFilmV3Common.h.

// 128 bytes — Stage 10D V4 parameters (8 x float4/uint4).
struct SpectralV4Uniforms {
    uint4 dimensions;   // x=width, y=height, z=seed, w=flags (bit0 mono, bit1 grain, bit2 dir, bit3 dirTail)
    float4 grain;       // x=sigma, y=binomialResidual, z=clumpRatio, w=reserved
    float4 grainCloudUM;// xyz=cloud sigma um (R,G,B), w=pixelSizeUM
    float4 grainStdScale;// xyz=per-channel std scale vs 12 MP gauge, w=reserved
    float4 spatialDir;  // x=gamma, y=sigmaPx, z=tailWeight, w=tailLambdaPx
    float4 dirMoments;  // x=c0, y=c1, z/w=reserved (variance-factor reference)
    float4 halation;    // x=scatterAmount, y=bounce1, z=bounce2, w=bounce3
    float4 halationLook;// x=strength, yzw=tint RGB
};

// 32 bytes — separable 3-channel filter (Gaussian or exponential tail).
struct SpectralV4DirFilterUniforms {
    uint4 geometry;     // x=width, y=height, z=radius(px), w=axis (0=H, 1=V)
    float4 params;      // x=sigma/lambda(px), y=mode (0=Gaussian, 1=exponential)
};

// Highlight-boost constants (mirrored by V4_BOOST_GAIN / V4_PROTECT_EV in Python).
constant float V4_BOOST_GAIN = 28.0f;
constant float V4_PROTECT_EV = 3.0f;
// Bilinear value-noise lattice spacing vs Gaussian cloud sigma (matches integrated correlation).
constant float V4_CLOUD_CELL_FACTOR = 1.75f;

// --- Pass 1: halation excess with soft-knee highlight boost -----------------
// boosted = raw + protect * (1 - exp(-raw / knee)), slope 28 at raw = 0,
// protect = threshold * (2^protectEV - 1), knee = protect / (28 - 1).
// When `excessOut` is half the scene resolution (pyramid scale 2) each output texel
// averages the boosted excess of its 2x2 full-res block (halo energy preserved).
kernel void spectralV4HalationExcessKernel(
    texture2d<float, access::read> scene [[texture(0)]],
    texture2d<float, access::write> excessOut [[texture(1)]],
    constant SpectralV3Uniforms& v3 [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint outWidth = excessOut.get_width();
    uint outHeight = excessOut.get_height();
    if (gid.x >= outWidth || gid.y >= outHeight) {
        return;
    }
    int sceneW = int(scene.get_width());
    int sceneH = int(scene.get_height());
    // Ceil division matches `SpectralV4Math.downsampledSize` (odd canvases such as 24 MP 16:9
    // 5712x3213 or 48 MP 1.85:1 8064x4359 must still sample 2x2 blocks, never degenerate to 1).
    int outWInt = int(max(outWidth, 1u));
    int outHInt = int(max(outHeight, 1u));
    int scaleX = max(1, (sceneW + outWInt - 1) / outWInt);
    int scaleY = max(1, (sceneH + outHInt - 1) / outHInt);
    float threshold = max(v3.halation.x, 1e-4f);
    float protect = threshold * (exp2(V4_PROTECT_EV) - 1.0f);
    float knee = max(protect / (V4_BOOST_GAIN - 1.0f), 1e-6f);
    float sum = 0.0f;
    int count = 0;
    for (int dy = 0; dy < scaleY; ++dy) {
        for (int dx = 0; dx < scaleX; ++dx) {
            uint2 coord = uint2(
                min(int(gid.x) * scaleX + dx, max(sceneW - 1, 0)),
                min(int(gid.y) * scaleY + dy, max(sceneH - 1, 0))
            );
            float3 rgb = max(v3Sanitize3(scene.read(coord).rgb), float3(0.0f));
            float raw = max(v3Luma(rgb) - threshold, 0.0f);
            float boosted = raw + protect * (1.0f - exp(-raw / knee));
            sum += boosted;
            count += 1;
        }
    }
    // (scaleX/scaleY are ceil-divided; edge clamp handles the odd tail block like the Python mirror.)
    excessOut.write(float4(v3Sanitize(sum / float(max(count, 1))), 0.0f, 0.0f, 1.0f), gid);
}

// --- Box 2x2 RGB downsample for the half-resolution pyramid ------------------
// `flags` bit0 = clampNegative: set for the non-negative scene/scatter source (matches the
// Python mirror's `max(sanitize(scene), 0)`), clear for the signed zero-mean spatial-DIR noise
// field (clamping there would half-wave rectify the inhibition map).
kernel void spectralV4DownsampleRGBKernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant uint& flags [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint outWidth = output.get_width();
    uint outHeight = output.get_height();
    if (gid.x >= outWidth || gid.y >= outHeight) {
        return;
    }
    int inW = int(input.get_width());
    int inH = int(input.get_height());
    int outWInt = int(max(outWidth, 1u));
    int outHInt = int(max(outHeight, 1u));
    int scaleX = max(1, (inW + outWInt - 1) / outWInt);
    int scaleY = max(1, (inH + outHInt - 1) / outHInt);
    bool clampNegative = (flags & 1u) != 0u;
    float3 sum = float3(0.0f);
    int count = 0;
    for (int dy = 0; dy < scaleY; ++dy) {
        for (int dx = 0; dx < scaleX; ++dx) {
            uint2 coord = uint2(
                min(int(gid.x) * scaleX + dx, max(inW - 1, 0)),
                min(int(gid.y) * scaleY + dy, max(inH - 1, 0))
            );
            float3 sample = v3Sanitize3(input.read(coord).rgb);
            if (clampNegative) {
                sample = max(sample, float3(0.0f));
            }
            sum += sample;
            count += 1;
        }
    }
    output.write(float4(v3Sanitize3(sum / float(max(count, 1))), 1.0f), gid);
}

// --- Separable 3-channel filter: Gaussian (mode 0) or exponential (mode 1) --
kernel void spectralV4DirFilterKernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant SpectralV4DirFilterUniforms& f [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = f.geometry.x;
    uint height = f.geometry.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int radius = int(f.geometry.z);
    bool horizontal = f.geometry.w == 0u;
    float param = max(f.params.x, 0.1f);
    bool exponential = f.params.y > 0.5f;
    float decay = exponential ? exp(-1.0f / max(param, 0.25f)) : 0.0f;
    int center = horizontal ? int(gid.x) : int(gid.y);
    int limit = horizontal ? int(width) : int(height);
    float3 sum = float3(0.0f);
    float weightSum = 0.0f;
    for (int k = -radius; k <= radius; ++k) {
        int s = clamp(center + k, 0, limit - 1);
        uint2 coord = horizontal ? uint2(uint(s), gid.y) : uint2(gid.x, uint(s));
        float weight;
        if (exponential) {
            weight = pow(decay, float(abs(k)));
        } else {
            float kf = float(k) / param;
            weight = exp(-0.5f * kf * kf);
        }
        sum += weight * input.read(coord).rgb;
        weightSum += weight;
    }
    float3 filtered = sum / max(weightSum, 1e-6f);
    output.write(float4(v3Sanitize3(filtered), 1.0f), gid);
}

// --- Pass 3: halation composite (scatter + multi-bounce halo) ---------------
// The halo/scatter maps are sampled at normalized coordinates so full-resolution (scale 1)
// and half-resolution pyramid (scale 2) maps both composite correctly (linear filtering
// returns the exact texel at pixel centers for full-res maps).
kernel void spectralV4HalationCompositeKernel(
    texture2d<float, access::read> scene [[texture(0)]],
    texture2d<float, access::sample> scatterCore [[texture(1)]],
    texture2d<float, access::sample> scatterTail [[texture(2)]],
    texture2d<float, access::sample> wide1 [[texture(3)]],
    texture2d<float, access::sample> wide2 [[texture(4)]],
    texture2d<float, access::sample> wide3 [[texture(5)]],
    texture2d<float, access::sample> core1 [[texture(6)]],
    texture2d<float, access::write> output [[texture(7)]],
    constant SpectralV4Uniforms& v4 [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint outW = output.get_width();
    uint outH = output.get_height();
    if (gid.x >= outW || gid.y >= outH) {
        return;
    }
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(outW), float(outH));
    float3 rgb = max(v3Sanitize3(scene.read(gid).rgb), float3(0.0f));
    float scatterAmount = clamp(v4.halation.x, 0.0f, 1.0f);
    float3 scatterBlur = 0.5f * v3Sanitize3(scatterCore.sample(linearSampler, uv).rgb)
        + 0.5f * v3Sanitize3(scatterTail.sample(linearSampler, uv).rgb);
    float3 veiled = mix(rgb, scatterBlur, scatterAmount);
    float w1 = max(v4.halation.y, 0.0f);
    float w2 = max(v4.halation.z, 0.0f);
    float w3 = max(v4.halation.w, 0.0f);
    float wide = w1 * v3Sanitize(wide1.sample(linearSampler, uv).r)
        + w2 * v3Sanitize(wide2.sample(linearSampler, uv).r)
        + w3 * v3Sanitize(wide3.sample(linearSampler, uv).r);
    float core = v3Sanitize(core1.sample(linearSampler, uv).r);
    float halo = 0.70f * wide + 0.30f * core;
    float strength = max(v4.halationLook.x, 0.0f);
    float3 tint = max(v4.halationLook.yzw, float3(0.0f));
    float3 out = veiled + (strength * max(halo, 0.0f)) * tint;
    output.write(float4(clamp(v3Sanitize3(out), float3(0.0f), float3(65504.0f)), 1.0f), gid);
}

// --- Pass 4: dye-cloud grain field (unit variance, um-scaled) ---------------
kernel void spectralV4GrainFieldKernel(
    texture2d<float, access::write> noiseOut [[texture(0)]],
    constant SpectralV4Uniforms& v4 [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = v4.dimensions.x;
    uint height = v4.dimensions.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    uint seed = v4.dimensions.z;
    bool mono = (v4.dimensions.w & 1u) != 0u;
    float pixelUM = max(v4.grainCloudUM.w, 1e-3f);
    float clumpRatio = max(v4.grain.z, 1.0f);
    float px = float(gid.x);
    float py = float(gid.y);
    // Variance-preserving fine (weight 1) + clump (weight 0.5) mix: 1 / sqrt(1.25).
    float norm = 0.89442719f;
    float3 noise;
    for (uint channel = 0u; channel < 3u; ++channel) {
        if (mono && channel > 0u) {
            break;
        }
        float sigmaUM = max(v4.grainCloudUM[channel], 1e-3f);
        float cellPx = max(sigmaUM / pixelUM * V4_CLOUD_CELL_FACTOR, 0.05f);
        float fine = v3CloudNoise(seed, px / cellPx, py / cellPx, channel);
        float clumpCell = cellPx * clumpRatio;
        float clump = v3CloudNoise(seed, px / clumpCell, py / clumpCell, channel + 3u);
        float value = (fine + 0.5f * clump) * norm;
        if (channel == 0u) {
            noise = float3(value);
        } else {
            noise[channel] = value;
        }
    }
    noiseOut.write(float4(noise, 1.0f), gid);
}

// --- Pass 5: spatial DIR inhibition + grain + sRGB encode -------------------
// `dirGaussIn`/`dirExpIn` are sampled at normalized coordinates so full-resolution and
// half-resolution pyramid DIR maps both work (exact texel at pixel centers for full-res).
kernel void spectralV4GrainEncodeKernel(
    texture2d<float, access::read> linearIn [[texture(0)]],
    texture2d<float, access::read> noiseIn [[texture(1)]],
    texture2d<float, access::sample> dirGaussIn [[texture(2)]],
    texture2d<float, access::sample> dirExpIn [[texture(3)]],
    texture2d<float, access::write> displayOut [[texture(4)]],
    constant SpectralV4Uniforms& v4 [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint outW = displayOut.get_width();
    uint outH = displayOut.get_height();
    if (gid.x >= outW || gid.y >= outH) {
        return;
    }
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 uv = (float2(gid) + 0.5f) / float2(float(outW), float(outH));
    uint flags = v4.dimensions.w;
    bool mono = (flags & 1u) != 0u;
    bool grainOn = (flags & 2u) != 0u;
    bool spatialDir = (flags & 4u) != 0u;
    bool dirTail = (flags & 8u) != 0u;
    float3 linear = v3ClampFinite01(linearIn.read(gid).rgb);

    if (grainOn && v4.grain.x > 0.0f) {
        float luma = v3Luma(linear);
        float toeGate = v3Smoothstep(0.0015f, 0.035f, luma);
        float specGate = 1.0f - v3Smoothstep(0.82f, 1.0f, luma);
        float p = clamp(luma, 0.0f, 1.0f);
        float r = clamp(v4.grain.y, 0.0f, 1.0f);
        float variance = p * (1.0f - p) + r * p * p;
        float varianceMid = 0.18f * 0.82f + r * 0.18f * 0.18f;
        float densityFactor = sqrt(max(variance, 0.0f) / max(varianceMid, 1e-6f));
        float gate = toeGate * specGate * densityFactor;

        float3 delta = v3Sanitize3(noiseIn.read(gid).rgb);
        if (mono) {
            delta = float3(delta.r);
        }
        if (spatialDir) {
            float3 gauss = v3Sanitize3(dirGaussIn.sample(linearSampler, uv).rgb);
            float3 dirKernel = gauss;
            if (dirTail) {
                float tailWeight = clamp(v4.spatialDir.z, 0.0f, 1.0f);
                float3 tail = v3Sanitize3(dirExpIn.sample(linearSampler, uv).rgb);
                dirKernel = (1.0f - tailWeight) * gauss + tailWeight * tail;
            }
            float deltaD = max(-log10(clamp(luma, 1e-4f, 1.0f)), 0.0f);
            float gamma = max(v4.spatialDir.x, 0.0f);
            float alpha = (gamma * deltaD) / (1.0f + gamma * deltaD);
            delta = delta - alpha * dirKernel;
        }
        float3 stdScale = mono ? float3(v4.grainStdScale.x) : max(v4.grainStdScale.xyz, float3(0.0f));
        float3 sigma = max(v4.grain.x, 0.0f) * gate * stdScale;
        linear = clamp(linear + delta * sigma, float3(0.0f), float3(1.0f));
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
