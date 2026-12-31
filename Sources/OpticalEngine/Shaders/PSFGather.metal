#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Optical Stages 15 & 19 — radial-rotated PSF gather.
//
// Mirrors Tests/PythonReference/ref_optical_23.py (psf_gather, psf_layer over):
//   * Vogel disk samples (k+0.5, sqrt(k/n), golden angle) with per-pixel
//     interleaved-gradient-noise rotation jitter.
//   * Bilinear PSF atlas interpolation across field-height columns and the two
//     center rows, normalized per column/channel so a constant image gathers to
//     itself.
//   * Radial rotation: atlas +u (top) rotates onto the frame radial vector
//     e_r = (x - cx, y - cy) / rho so cat's-eye arcs, rear shields and coma
//     skirts point outward toward every corner.
//   * Adaptive mip selection floor(log2(radius / 1.5)), clamped to available
//     mip levels built by Stage 13.
//   * Stage 15 (background): tile-bounds skip for sharp tiles, depth-aware
//     occlusion rejection (taps from much sharper background surfaces are
//     down-weighted and renormalized so constant images stay energy conserving).
//   * Stage 19 (foreground): per-layer gather of premultiplied RGBA with the
//     front atlas restricted to the dilated alpha support, then far-to-near
//     premultiplied Porter-Duff "over" compositing.
//
// Kernel list:
//   bgCocSeedInitKernel      — JFA seeds for nearest-valid background CoC.
//   jfaStepKernel            — jump-flooding nearest-seed propagation pass.
//   bgCocResolveKernel       — gather nearest background CoC from JFA seeds.
//   psfSupportSeedInitKernel — JFA seeds for foreground layer alpha support.
//   psfSupportResolveKernel  — soft-alpha dilated support mask: full inside the gather
//                              radius, fading to zero over a >= 3 px shoulder.
//   psfWeightRawKernel       — Vogel sample weights from atlas cells (per column).
//   psfWeightNormalizeKernel — per-column/channel weight normalization (energy 1).
//   psfGatherKernel          — 448/384 (or reduced) radial gather (bg + fg).
//   psfLayerCompositeKernel  — premultiplied Porter-Duff over composite.
// ===========================================================================

static inline float psfSmoothstep(float edge0, float edge1, float value) {
    float t = clamp((value - edge0) / max(edge1 - edge0, 1e-6f), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

static inline float4 psfBilinearRead(
    texture2d<float, access::read> tex,
    float2 p
) {
    int w = int(tex.get_width());
    int h = int(tex.get_height());
    float fx = floor(p.x);
    float fy = floor(p.y);
    int x0 = int(fx);
    int y0 = int(fy);
    float tx = p.x - fx;
    float ty = p.y - fy;
    int cx0 = min(max(x0, 0), w - 1);
    int cx1 = min(max(x0 + 1, 0), w - 1);
    int cy0 = min(max(y0, 0), h - 1);
    int cy1 = min(max(y0 + 1, 0), h - 1);
    float4 v00 = tex.read(uint2(uint(cx0), uint(cy0)));
    float4 v10 = tex.read(uint2(uint(cx1), uint(cy0)));
    float4 v01 = tex.read(uint2(uint(cx0), uint(cy1)));
    float4 v11 = tex.read(uint2(uint(cx1), uint(cy1)));
    return mix(mix(v00, v10, tx), mix(v01, v11, tx), ty);
}

// Hardware bilinear read for `access::sample` textures (1 filtered texture fetch instead of 4
// manual reads). Pixel coordinate convention matches `psfBilinearRead`: integer p = texel center,
// clamped to the texture edge.
static inline float4 psfSampleBilinear(
    texture2d<float, access::sample> tex,
    float2 p
) {
    constexpr sampler psfLinearClamp(coord::normalized, address::clamp_to_edge, filter::linear);
    float w = float(max(int(tex.get_width()), 1));
    float h = float(max(int(tex.get_height()), 1));
    float2 uv = (p + 0.5f) / float2(w, h);
    return tex.sample(psfLinearClamp, uv);
}

// Bilinear lookup inside one atlas cell at unit-ball coordinates (v,u).
static inline float3 psfAtlasCellSample(
    texture2d<float, access::read> atlas,
    uint cellRow,
    uint cellCol,
    uint cellSize,
    float v,
    float uCoord
) {
    float center = 0.5f * float(cellSize - 1u);
    float radiusPx = 0.5f * float(cellSize) - 1.0f;
    float col = clamp(center + v * radiusPx, 0.0f, float(cellSize) - 1.0001f);
    float row = clamp(center - uCoord * radiusPx, 0.0f, float(cellSize) - 1.0001f);
    int c0 = int(floor(col));
    int r0 = int(floor(row));
    int c1 = min(c0 + 1, int(cellSize) - 1);
    int r1 = min(r0 + 1, int(cellSize) - 1);
    float fc = col - float(c0);
    float fr = row - float(r0);
    uint baseX = cellCol * cellSize;
    uint baseY = cellRow * cellSize;
    float4 k00 = atlas.read(uint2(baseX + uint(c0), baseY + uint(r0)));
    float4 k01 = atlas.read(uint2(baseX + uint(c1), baseY + uint(r0)));
    float4 k10 = atlas.read(uint2(baseX + uint(c0), baseY + uint(r1)));
    float4 k11 = atlas.read(uint2(baseX + uint(c1), baseY + uint(r1)));
    float4 top = mix(k00, k01, fc);
    float4 bottom = mix(k10, k11, fc);
    float4 value = mix(top, bottom, fr);
    if ((v * v + uCoord * uCoord) > 1.0f) {
        value = float4(0.0f);
    }
    return value.rgb;
}

// ---------------------------------------------------------------------------
// JFA — nearest valid background CoC (packed r32Uint seed: x | y<<16, 0xFFFFFFFF none)
// ---------------------------------------------------------------------------

static inline uint psfPackSeed(int x, int y) {
    return (uint(y) << 16) | (uint(x) & 0xFFFFu);
}

static inline bool psfSeedIsValid(uint packed) {
    return packed != 0xFFFFFFFFu;
}

static inline float2 psfUnpackSeed(uint packed) {
    return float2(float(packed & 0xFFFFu), float(packed >> 16));
}

kernel void bgCocSeedInitKernel(
    texture2d<float, access::read> cocTexture [[texture(0)]],
    constant GatherUniforms& u [[buffer(0)]],
    texture2d<uint, access::write> seedsOut [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    float coc = cocTexture.read(gid).r;
    uint packed = (coc > u.outside.y) ? psfPackSeed(int(gid.x), int(gid.y)) : 0xFFFFFFFFu;
    seedsOut.write(uint4(packed, 0u, 0u, 0u), gid);
}

kernel void jfaStepKernel(
    texture2d<uint, access::read> seedsIn [[texture(0)]],
    constant uint& step [[buffer(0)]],
    texture2d<uint, access::write> seedsOut [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = seedsIn.get_width();
    uint height = seedsIn.get_height();
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    uint best = seedsIn.read(gid).r;
    float bestDist = 3.4e38f;
    if (psfSeedIsValid(best)) {
        float2 seed = psfUnpackSeed(best);
        float2 delta = float2(float(gid.x), float(gid.y)) - seed;
        bestDist = delta.x * delta.x + delta.y * delta.y;
    }
    int stepI = int(step);
    for (int dy = -1; dy <= 1; ++dy) {
        for (int dx = -1; dx <= 1; ++dx) {
            if (dx == 0 && dy == 0) {
                continue;
            }
            int nx = int(gid.x) + dx * stepI;
            int ny = int(gid.y) + dy * stepI;
            if (nx < 0 || ny < 0 || nx >= int(width) || ny >= int(height)) {
                continue;
            }
            uint candidate = seedsIn.read(uint2(uint(nx), uint(ny))).r;
            if (!psfSeedIsValid(candidate)) {
                continue;
            }
            float2 seed = psfUnpackSeed(candidate);
            float2 delta = float2(float(gid.x), float(gid.y)) - seed;
            float d2 = delta.x * delta.x + delta.y * delta.y;
            if (d2 < bestDist) {
                bestDist = d2;
                best = candidate;
            }
        }
    }
    seedsOut.write(uint4(best, 0u, 0u, 0u), gid);
}

kernel void bgCocResolveKernel(
    texture2d<uint, access::read> seeds [[texture(0)]],
    texture2d<float, access::read> cocTexture [[texture(1)]],
    constant GatherUniforms& u [[buffer(0)]],
    texture2d<float, access::write> bgCocOut [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    uint packed = seeds.read(gid).r;
    float value = 0.0f;
    if (psfSeedIsValid(packed)) {
        float2 seed = psfUnpackSeed(packed);
        int w = int(cocTexture.get_width());
        int h = int(cocTexture.get_height());
        uint sx = uint(clamp(int(round(seed.x)), 0, w - 1));
        uint sy = uint(clamp(int(round(seed.y)), 0, h - 1));
        value = max(cocTexture.read(uint2(sx, sy)).r, 0.0f);
    }
    bgCocOut.write(float4(value, 0.0f, 0.0f, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// JFA — foreground layer support mask (dilated alpha > 0.01)
// ---------------------------------------------------------------------------

kernel void psfSupportSeedInitKernel(
    texture2d<float, access::read> alphaTexture [[texture(0)]],
    constant GatherUniforms& u [[buffer(0)]],
    texture2d<uint, access::write> seedsOut [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    float alpha = alphaTexture.read(gid).a;
    uint packed = (alpha > 0.01f) ? psfPackSeed(int(gid.x), int(gid.y)) : 0xFFFFFFFFu;
    seedsOut.write(uint4(packed, 0u, 0u, 0u), gid);
}

kernel void psfSupportResolveKernel(
    texture2d<uint, access::read> seeds [[texture(0)]],
    constant GatherUniforms& u [[buffer(0)]],
    texture2d<float, access::write> supportOut [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= u.image.x || gid.y >= u.image.y) {
        return;
    }
    uint packed = seeds.read(gid).r;
    float radiusPx = min(0.5f * max(u.selector.w, 0.0f), 0.5f * max(u.coc.x, 0.0f));
    // Stage 9B-Fix-3: soft-alpha dilation — full support across the gather radius, then a
    // smooth shoulder (>= 3 px) fading to zero so mip-level alpha bleed is trimmed smoothly
    // instead of a binary 0.5 support cutoff.
    float coreRadius = max(radiusPx, 0.0f);
    float fade = max(3.0f, 0.10f * max(radiusPx, 0.0f));
    float outerRadius = coreRadius + fade;
    float value = 0.0f;
    if (psfSeedIsValid(packed)) {
        float2 seed = psfUnpackSeed(packed);
        float2 delta = float2(float(gid.x), float(gid.y)) - seed;
        float dist = sqrt(delta.x * delta.x + delta.y * delta.y);
        value = clamp((outerRadius - dist) / fade, 0.0f, 1.0f);
    }
    supportOut.write(float4(value, 0.0f, 0.0f, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Weight table: normalized Vogel PSF weights per atlas column
// ---------------------------------------------------------------------------

static inline float2 psfVogelSample(uint sampleIndex, uint samples) {
    const float goldenAngle = 2.3999632297286533f; // pi * (3 - sqrt(5))
    float k = float(sampleIndex) + 0.5f;
    float r = sqrt(k / float(max(samples, 1u)));
    float theta = k * goldenAngle;
    return float2(r * sin(theta), r * cos(theta)); // (v, u)
}

kernel void psfWeightRawKernel(
    texture2d<float, access::read> atlas [[texture(0)]],
    constant GatherUniforms& u [[buffer(0)]],
    device float4* weights [[buffer(1)]],
    uint gid [[thread_position_in_grid]])
{
    uint cols = max(u.kernelParams.z, 1u);
    uint rows = max(u.kernelParams.w, 1u);
    uint samples = max(u.kernelParams.x, 1u);
    uint cellSize = max(u.kernelParams.y, 3u);
    uint total = cols * samples;
    if (gid >= total) {
        return;
    }
    uint col = gid / samples;
    uint s = gid % samples;
    float2 vu = psfVogelSample(s, samples);
    float v = vu.x;
    float uCoord = vu.y;
    uint row0 = (rows > 1u) ? (rows / 2u - 1u) : 0u;
    uint row1 = (rows > 1u) ? min(rows / 2u, rows - 1u) : 0u;
    float wr = (row0 == row1) ? 0.0f : 0.5f;
    float3 k0 = psfAtlasCellSample(atlas, row0, col, cellSize, v, uCoord);
    float3 k1 = psfAtlasCellSample(atlas, row1, col, cellSize, v, uCoord);
    float3 w = mix(k0, k1, wr);
    // Stage 9B-Fix-3: flat-top aperture disc mask in `.w`. The normalizer blends this uniform
    // circular disc with the lens atlas so bright points render as clean, bright, uniform
    // circular bokeh discs instead of center-heavy Gaussian blobs, while the atlas keeps the
    // lens' field/coma and lateral-chromatic rim character.
    // Stage 11B: anamorphic lenses use an elliptical (tall vertical) flat-top disc mask so the
    // gather blur matches the squeezed PSF atlas while conserving energy via per-column norm.
    float squeeze = max(u.outside.z, 1.0f);
    float r;
    if (squeeze > 1.0001f) {
        float us = uCoord * squeeze;
        r = sqrt(v * v + us * us);
    } else {
        r = sqrt(v * v + uCoord * uCoord);
    }
    float disc = 1.0f - psfSmoothstep(0.86f, 1.0f, r);
    weights[gid] = float4(max(w, float3(0.0f)), disc);
}

kernel void psfWeightNormalizeKernel(
    constant GatherUniforms& u [[buffer(0)]],
    device float4* weights [[buffer(1)]],
    uint gid [[thread_position_in_grid]])
{
    uint cols = max(u.kernelParams.z, 1u);
    uint samples = max(u.kernelParams.x, 1u);
    // Stage 9A.2 data-race fix: ONE thread owns an entire column (all three channels).
    // Previously three threads per column each normalized one channel and wrote the whole
    // float4 back — racing on the same entries and dropping two channels' normalization, so
    // the foreground gather multiplied G/B by raw weight sums (~0.03) and crushed foreground
    // colours into neon red/magenta. Each entry is now read-normalized-written exactly once.
    uint col = gid;
    if (col >= cols) {
        return;
    }
    float sumR = 0.0f;
    float sumG = 0.0f;
    float sumB = 0.0f;
    float discSum = 0.0f;
    for (uint s = 0; s < samples; ++s) {
        float4 w = weights[col * samples + s];
        sumR += w.x;
        sumG += w.y;
        sumB += w.z;
        discSum += max(w.w, 0.0f);
    }
    bool degenerateR = sumR <= 1e-12f;
    bool degenerateG = sumG <= 1e-12f;
    bool degenerateB = sumB <= 1e-12f;
    float uniformWeight = 1.0f / float(samples);
    float invR = degenerateR ? 0.0f : (1.0f / sumR);
    float invG = degenerateG ? 0.0f : (1.0f / sumG);
    float invB = degenerateB ? 0.0f : (1.0f / sumB);
    // Uniform aperture-disc distribution: normalized flat-top disc weights. Both the uniform
    // disc and the normalized atlas sum to 1 over the samples, so the 0.55 blend conserves
    // energy exactly (the 1/CoC² flux dilution of a wider disc is automatic through the
    // per-column normalization) while removing the Gaussian center-bias from the gather kernel.
    const float discBlend = 0.55f;
    for (uint s = 0; s < samples; ++s) {
        uint index = col * samples + s;
        float4 w = weights[index];
        float discWeight = discSum > 1e-12f ? (max(w.w, 0.0f) / discSum) : uniformWeight;
        float rawR = degenerateR ? uniformWeight : (w.x * invR);
        float rawG = degenerateG ? uniformWeight : (w.y * invG);
        float rawB = degenerateB ? uniformWeight : (w.z * invB);
        w.x = mix(rawR, discWeight, discBlend);
        w.y = mix(rawG, discWeight, discBlend);
        w.z = mix(rawB, discWeight, discBlend);
        weights[index] = w;
    }
}

// ---------------------------------------------------------------------------
// Stage 15 / 19: radial-rotated stratified PSF gather
// ---------------------------------------------------------------------------

// Bound per-command-buffer work: the host splits the gather into row bands (`band.x` = row
// offset, `band.y` = rows in this band) and precomputes the Vogel sample offsets on the CPU
// (`vogelOffsets`, float2(v, u)), so no single Metal command buffer can approach the iOS GPU
// watchdog budget and no per-sample transcendentals run on the GPU.
kernel void psfGatherKernel(
    texture2d<float, access::sample> mip0 [[texture(0)]],
    texture2d<float, access::sample> mip1 [[texture(1)]],
    texture2d<float, access::sample> mip2 [[texture(2)]],
    texture2d<float, access::sample> mip3 [[texture(3)]],
    texture2d<float, access::sample> mip4 [[texture(4)]],
    texture2d<float, access::sample> mip5 [[texture(5)]],
    texture2d<float, access::read> cocTexture [[texture(6)]],
    texture2d<float, access::read> supportTexture [[texture(7)]],
    constant GatherUniforms& u [[buffer(0)]],
    device const TileBoundsRecord* tileBounds [[buffer(1)]],
    device const float4* weightTable [[buffer(2)]],
    device const float2* vogelOffsets [[buffer(3)]],
    constant uint2& band [[buffer(4)]],
    texture2d<float, access::write> outputTexture [[texture(8)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    uint px = gid.x;
    uint gy = gid.y + band.x;
    if (px >= width || gid.y >= band.y || gy >= height) {
        return;
    }
    uint2 coord = uint2(px, gy);
    uint layerMode = (u.selector.y > 0.5f) ? 1u : 0u;

    // Stage 9B-Fix-3: foreground layers gather inside a soft-alpha support mask. `supportWeight`
    // fades the premultiplied foreground RGBA to zero across the support shoulder beyond the
    // gather radius, trimming mip-level alpha bleed smoothly instead of a binary 0.5 cutoff
    // (MAP defringe supplies the clean soft silhouette alpha).
    float supportWeight = 1.0f;
    if (layerMode == 1u) {
        supportWeight = clamp(supportTexture.read(coord).r, 0.0f, 1.0f);
        if (supportWeight <= 0.002f) {
            outputTexture.write(float4(0.0f, 0.0f, 0.0f, 0.0f), coord);
            return;
        }
    }

    // Stage 9 tile bounds: skip sharp tiles (maxRadius < 0.5 px).
    float tileRadiusCap = 3.4e38f;
    if (u.selector.x > 0.5f) {
        uint tileSize = max(uint(u.selector.x), 1u);
        uint tx = min(px / tileSize, max(u.image.z, 1u) - 1u);
        uint ty = min(gy / tileSize, max(u.image.w, 1u) - 1u);
        TileBoundsRecord bounds = tileBounds[ty * u.image.z + tx];
        tileRadiusCap = (layerMode == 0u) ? bounds.bounds.x : bounds.bounds.y;
        if (!(tileRadiusCap >= 0.5f)) {
            float4 src = psfSampleBilinear(mip0, float2(float(px), float(gy)));
            if (layerMode == 0u) {
                outputTexture.write(float4(src.rgb, 1.0f), coord);
            } else {
                outputTexture.write(src * supportWeight, coord);
            }
            return;
        }
    }

    float diameter;
    if (layerMode == 0u) {
        diameter = cocTexture.read(coord).r;
    } else {
        diameter = max(u.selector.w, 0.0f);
    }
    if (!(diameter >= u.coc.y)) {
        float4 src = psfSampleBilinear(mip0, float2(float(px), float(gy)));
        if (layerMode == 0u) {
            outputTexture.write(float4(src.rgb, 1.0f), coord);
        } else {
            outputTexture.write(src * supportWeight, coord);
        }
        return;
    }
    // `diameter` is the signed-CoC magnitude in square pixels (clamped by Stage 8/9A.2 to
    // <= 12% of the short edge); `radiusPx` is therefore a square-pixel radius <= 6%.
    float radiusPx = min(0.5f * diameter, 0.5f * max(u.coc.x, 0.0f));
    if (tileRadiusCap < 3.4e37f) {
        radiusPx = min(radiusPx, max(tileRadiusCap, 1e-3f));
    }
    if (!(radiusPx >= 0.25f)) {
        float4 src = psfSampleBilinear(mip0, float2(float(px), float(gy)));
        if (layerMode == 0u) {
            outputTexture.write(float4(src.rgb, 1.0f), coord);
        } else {
            outputTexture.write(src * supportWeight, coord);
        }
        return;
    }

    int levels = max(int(u.options.z), 1);
    float lvlF = floor(log2(max(radiusPx, 1e-3f) / 1.5f));
    int level = int(clamp(lvlF, 0.0f, float(levels - 1)));
    float invScale = exp2(-float(level));

    // Atlas column interpolation (field height along the radial frame radius).
    float cols = max(float(u.kernelParams.z), 1.0f);
    float rows = max(float(u.kernelParams.w), 1.0f);
    float halfW = max(float(width) * 0.5f, 1.0f);
    float halfH = max(float(height) * 0.5f, 1.0f);
    float dxF = (float(px) - 0.5f * float(width - 1u)) / halfW;
    float dyF = (float(gy) - 0.5f * float(height - 1u)) / halfH;
    float field = clamp(sqrt(dxF * dxF + dyF * dyF) / 1.4142135623730951f, 0.0f, 1.0f);
    float dxC = (cols - 0.5f - cols * 0.5f) / (cols * 0.5f);
    float dyC = (rows - 0.5f - rows * 0.5f) / (rows * 0.5f);
    float corner = sqrt(dxC * dxC + dyC * dyC) / 1.4142135623730951f;
    float xNorm = field * corner * 1.4142135623730951f;
    float colF = clamp(xNorm * (cols * 0.5f) + cols * 0.5f - 0.5f, 0.0f, cols - 1.0f);
    int c0 = int(clamp(floor(colF), 0.0f, cols - 1.0f));
    int c1 = min(c0 + 1, int(cols) - 1);
    float wc = colF - float(c0);

    // Radial / tangential frame basis (top of atlas points radially outward).
    float cx = 0.5f * float(width - 1u);
    float cy = 0.5f * float(height - 1u);
    float rx = float(px) - cx;
    float ry = float(gy) - cy;
    float rho = sqrt(rx * rx + ry * ry);
    float ex = (rho > 1e-6f) ? (rx / rho) : 1.0f;
    float ey = (rho > 1e-6f) ? (ry / rho) : 0.0f;
    float tx = -ey;
    float ty = ex;
    if (u.options.y == 0u) {
        ex = 1.0f;
        ey = 0.0f;
        tx = 0.0f;
        ty = 1.0f;
    }

    uint samples = max(u.kernelParams.x, 1u);
    float cosJ = 1.0f;
    float sinJ = 0.0f;
    if (u.options.w != 0u) {
        float ign = fract(52.9829189f * fract(0.06711056f * float(px) + 0.00583715f * float(gy)));
        float jitterAngle = ign * 6.283185307179586f * u.jitter.x;
        cosJ = cos(jitterAngle);
        sinJ = sin(jitterAngle);
    }

    float rejectStrength = clamp(u.coc.w, 0.0f, 1.0f);
    float centerCoc = max(diameter, 1e-3f);
    float3 accRgb = float3(0.0f);
    float4 accRGBA = float4(0.0f);
    float3 wsum3 = float3(0.0f);
    int wInt = int(width);
    int hInt = int(height);

    // Stage 19 RGBA foreground gather: `mipSample` is premultiplied (rgb = F * alpha)
    // and `wch` is the per-column, per-channel energy-normalized PSF weight table
    // (sum over samples = 1), so `accRGBA` is a convex, energy-conserving combination
    // of the premultiplied mips. Alpha uses the R weights (also normalized to 1), and
    // the accumulator can never amplify past the source or invent a hollow bright rim
    // when the foreground silhouette hugs the frame border.
    for (uint s = 0; s < samples; ++s) {
        float2 basis = vogelOffsets[s];
        float v = basis.x * cosJ + basis.y * sinJ;
        float uCoord = basis.y * cosJ - basis.x * sinJ;
        float4 w0 = weightTable[c0 * int(samples) + int(s)];
        float4 w1 = weightTable[c1 * int(samples) + int(s)];
        float3 wch = mix(w0.xyz, w1.xyz, wc);

        // Stage 9A.2 isotropic pixel-space tap offsets: (v, u) are unitless PSF
        // disk coordinates and radiusPx is a square pixel radius, so ox/oy are
        // square-pixel offsets on both axes. Offsets are NEVER applied in
        // normalized [0, 1] texture space (which would stretch circles into
        // 3:4 portrait ovals); the final read converts pixels -> mip texels.
        float ox = (v * tx + uCoord * ex) * radiusPx;
        float oy = (v * ty + uCoord * ey) * radiusPx;
        float fullX = float(px) + ox;
        float fullY = float(gy) + oy;
        float mx = (fullX + 0.5f) * invScale - 0.5f;
        float my = (fullY + 0.5f) * invScale - 0.5f;
        float2 samplePoint = float2(mx, my);
        float4 mipSample;
        if (level == 0) {
            mipSample = psfSampleBilinear(mip0, samplePoint);
        } else if (level == 1) {
            mipSample = psfSampleBilinear(mip1, samplePoint);
        } else if (level == 2) {
            mipSample = psfSampleBilinear(mip2, samplePoint);
        } else if (level == 3) {
            mipSample = psfSampleBilinear(mip3, samplePoint);
        } else if (level == 4) {
            mipSample = psfSampleBilinear(mip4, samplePoint);
        } else {
            mipSample = psfSampleBilinear(mip5, samplePoint);
        }

        if (layerMode == 0u) {
            float occ = 1.0f;
            if (rejectStrength > 0.0f) {
                int sx = clamp(int(floor(fullX + 0.5f)), 0, wInt - 1);
                int sy = clamp(int(floor(fullY + 0.5f)), 0, hInt - 1);
                float tapCoc = cocTexture.read(uint2(uint(sx), uint(sy))).r;
                if (tapCoc < centerCoc * u.jitter.z) {
                    occ = 1.0f - rejectStrength;
                }
            }
            accRgb += mipSample.rgb * wch * occ;
            wsum3 += wch * occ;
        } else {
            accRGBA.rgb += mipSample.rgb * wch;
            accRGBA.a += mipSample.a * wch.x;
        }
    }

    if (layerMode == 0u) {
        float3 result = accRgb / max(wsum3, float3(1e-6f));
        if (!isfinite(result.x) || !isfinite(result.y) || !isfinite(result.z)) {
            result = psfSampleBilinear(mip0, float2(float(px), float(gy))).rgb;
        }
        outputTexture.write(float4(max(result, float3(0.0f)), 1.0f), coord);
    } else {
        if (!isfinite(accRGBA.r) || !isfinite(accRGBA.g) || !isfinite(accRGBA.b) || !isfinite(accRGBA.a)) {
            accRGBA = psfSampleBilinear(mip0, float2(float(px), float(gy)));
        }
        accRGBA *= supportWeight;
        outputTexture.write(float4(max(accRGBA.rgb, float3(0.0f)), clamp(accRGBA.a, 0.0f, 1.0f)), coord);
    }
}

// ---------------------------------------------------------------------------
// Stage 19: far-to-near premultiplied Porter-Duff "over" composite
// ---------------------------------------------------------------------------

kernel void psfLayerCompositeKernel(
    texture2d<float, access::read> compositeIn [[texture(0)]],
    texture2d<float, access::read> layerRGBA [[texture(1)]],
    texture2d<float, access::write> compositeOut [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = compositeIn.get_width();
    uint height = compositeIn.get_height();
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float4 comp = compositeIn.read(gid);
    float4 layer = layerRGBA.read(gid);
    float alpha = clamp(layer.a, 0.0f, 1.0f);
    float3 rgb = max(layer.rgb, float3(0.0f)) + (1.0f - alpha) * max(comp.rgb, float3(0.0f));
    compositeOut.write(float4(rgb, 1.0f), gid);
}

// Foreground bokeh spill coverage: max over far-to-near layers of the filtered layer alpha.
// `bokehFieldCompositeKernel` uses this so an in-focus background pixel inside an out-of-focus
// foreground layer's bokeh spill keeps the blurred foreground over it instead of snapping to a
// sharp background rim (focus background, dark foreground edge).
kernel void foregroundCoverageAccumulateKernel(
    texture2d<float, access::read> coverageIn [[texture(0)]],
    texture2d<float, access::read> layerRGBA [[texture(1)]],
    texture2d<float, access::write> coverageOut [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = coverageIn.get_width();
    uint height = coverageIn.get_height();
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float previous = clamp(coverageIn.read(gid).r, 0.0f, 1.0f);
    float alpha = clamp(layerRGBA.read(gid).a, 0.0f, 1.0f);
    coverageOut.write(float4(max(previous, alpha), 0.0f, 0.0f, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// High-resolution bokeh field resolve (4000x6000 / 24 MP export):
//   * bokehFieldCocDownsampleKernel — full-res signed CoC (px) → field-res CoC scaled
//     into field pixels (u.params.x = fieldScale) so Stage 10–20 run at ≤ 2048 px
//     long edge while keeping the exact physical blur radius relative to the frame.
//   * bokehFieldCompositeKernel — full-resolution in-focus pixels composited with the
//     upsampled reduced-resolution bokeh field by a smooth full-res |CoC| weight:
//     |CoC| <= 0.5 px keeps 100% native detail; 0.5 < |CoC| < handoffMax uses a
//     16-tap full-res Vogel micro-disc gather; beyond the handoff band the blurred
//     field is used. Dispatched in bounded row bands (`band.x` = row offset,
//     `band.y` = rows in this band) so the micro-gather can never approach the GPU
//     watchdog budget at 24 MP.
// ---------------------------------------------------------------------------

kernel void bokehFieldCocDownsampleKernel(
    texture2d<float, access::read> cocFull [[texture(0)]],
    constant BlurUniforms& u [[buffer(0)]],
    texture2d<float, access::write> cocField [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint fieldW = u.image.x;
    uint fieldH = u.image.y;
    if (gid.x >= fieldW || gid.y >= fieldH) {
        return;
    }
    float srcW = float(max(int(cocFull.get_width()), 1));
    float srcH = float(max(int(cocFull.get_height()), 1));
    float sx = (float(gid.x) + 0.5f) * srcW / float(max(fieldW, 1u)) - 0.5f;
    float sy = (float(gid.y) + 0.5f) * srcH / float(max(fieldH, 1u)) - 0.5f;
    float value = psfBilinearRead(cocFull, float2(sx, sy)).r * u.params.x;
    if (!isfinite(value)) {
        value = 0.0f;
    }
    cocField.write(float4(value, 0.0f, 0.0f, 1.0f), gid);
}

// 16-tap Vogel micro-disc offsets `(v, u)` (golden angle 2.3999632 rad) used by the
// full-resolution near-focus handoff gather.
constant float2 kBokehMicroVogel[16] = {
    float2(0.164762f, 0.064059f), float2(-0.135479f, -0.274583f),
    float2(-0.110484f, 0.379530f), float2(0.399733f, -0.242824f),
    float2(-0.520203f, -0.103145f), float2(0.347038f, 0.472562f),
    float2(0.068831f, -0.633650f), float2(-0.514290f, 0.451946f),
    float2(0.728713f, 0.015061f), float2(-0.557304f, -0.532130f),
    float2(0.054133f, 0.808282f), float2(0.529621f, -0.662005f),
    float2(-0.873367f, 0.135939f), float2(0.764686f, 0.508926f),
    float2(-0.228087f, -0.924244f), float2(-0.471600f, 0.863912f)
};

// Stage 9B-Fix-3 full-resolution composite with a seamless near-focus handoff:
//   * |CoC| <= params.x (0.5 px): native sharp full-resolution pixel.
//   * params.x < |CoC| <= params.z (3.5 / fieldScale): a fast 16-tap full-resolution Vogel
//     micro-disc gather (radius = |CoC| / 2) with strict depth rejection of closer pixels
//     (`tapCoc < centerCoc - tol` using the monotonic signed CoC as a depth proxy) so the
//     near-focus zone never hard-switches from 0.5 px to a 3×-downsampled field.
//   * params.z < |CoC|: smoothstep into the reduced-resolution field bokeh, whose physical
//     blur radius matches the micro-disc radius across the handoff band params.y..params.z
//     (1.5 / fieldScale .. 3.5 / fieldScale, e.g. 4.4 px .. 10.3 px at the 6000 px cap).
kernel void bokehFieldCompositeKernel(
    texture2d<float, access::read> fullRGBRead [[texture(0)]],
    texture2d<float, access::read> fieldBokeh [[texture(1)]],
    texture2d<float, access::read> fullCoc [[texture(2)]],
    constant BlurUniforms& u [[buffer(0)]],
    texture2d<float, access::write> compositeOut [[texture(3)]],
    texture2d<float, access::sample> fullRGBSample [[texture(4)]],
    texture2d<float, access::read> fieldForegroundCoverage [[texture(5)]],
    constant uint2& band [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint fullW = u.image.x;
    uint fullH = u.image.y;
    uint fieldW = u.image.z;
    uint fieldH = u.image.w;
    uint px = gid.x;
    uint gy = gid.y + band.x;
    if (px >= fullW || gid.y >= band.y || gy >= fullH) {
        return;
    }
    uint2 coord = uint2(px, gy);
    float3 sharp = max(fullRGBRead.read(coord).rgb, float3(0.0f));
    if (!isfinite(sharp.x) || !isfinite(sharp.y) || !isfinite(sharp.z)) {
        sharp = float3(0.0f);
    }
    float sx = (float(px) + 0.5f) * float(max(fieldW, 1u)) / float(max(fullW, 1u)) - 0.5f;
    float sy = (float(gy) + 0.5f) * float(max(fieldH, 1u)) / float(max(fullH, 1u)) - 0.5f;
    float3 blurred = max(psfBilinearRead(fieldBokeh, float2(sx, sy)).rgb, float3(0.0f));
    if (!isfinite(blurred.x) || !isfinite(blurred.y) || !isfinite(blurred.z)) {
        blurred = sharp;
    }
    float foregroundCoverage = clamp(psfBilinearRead(fieldForegroundCoverage, float2(sx, sy)).r, 0.0f, 1.0f);
    if (!isfinite(foregroundCoverage)) {
        foregroundCoverage = 0.0f;
    }
    float centerCoc = fullCoc.read(coord).r;
    if (!isfinite(centerCoc)) {
        centerCoc = 0.0f;
    }
    float cocMag = clamp(fabs(centerCoc), 0.0f, 1.0e6f);
    float low = max(u.params.x, 0.0f);
    float handoffMin = max(u.params.y, low + 1e-4f);
    float handoffMax = max(u.params.z, handoffMin + 1e-4f);

    float tField = psfSmoothstep(handoffMin, handoffMax, cocMag);
    // Background-focused pixels adjacent to an out-of-focus dark foreground have CoC ≈ 0, but
    // the foreground layer's bokeh spill (coverage > 0) must darken them through the field bokeh.
    // Keeping the raw sharp pixel there produced a thin bright white cutout rim around the
    // foreground silhouette. Foreground pixels with a large negative CoC already have tField = 1;
    // focused foreground pixels are not in a foreground layer so coverage stays 0.
    if (centerCoc >= -low) {
        float coverageBlend = psfSmoothstep(0.01f, 0.20f, foregroundCoverage);
        tField = max(tField, coverageBlend);
    }
    float3 nearMixed = sharp;
    if (cocMag > low && tField < 0.999f) {
        float microHigh = max(low * 2.0f, low + 0.25f);
        float tMicro = psfSmoothstep(low, microHigh, cocMag);
        float radiusPx = max(0.5f * cocMag, 0.5f);
        float depthTolerance = max(0.35f, 0.25f * cocMag);
        int wInt = int(max(fullW, 1u));
        int hInt = int(max(fullH, 1u));
        constexpr sampler fullLinear(coord::normalized, address::clamp_to_edge, filter::linear);
        float3 acc = float3(0.0f);
        float accepted = 0.0f;
        for (int k = 0; k < 16; ++k) {
            float ox = kBokehMicroVogel[k].x * radiusPx;
            float oy = kBokehMicroVogel[k].y * radiusPx;
            float fx = float(px) + ox;
            float fy = float(gy) + oy;
            int tapX = clamp(int(floor(fx + 0.5f)), 0, wInt - 1);
            int tapY = clamp(int(floor(fy + 0.5f)), 0, hInt - 1);
            float tapCoc = fullCoc.read(uint2(uint(tapX), uint(tapY))).r;
            if (!isfinite(tapCoc)) {
                tapCoc = 0.0f;
            }
            // Strict depth rejection: the signed CoC is monotonic in disparity around focus, so a
            // tap whose CoC is farther negative is a closer surface occluding this pixel. For a
            // foreground pixel (centerCoc < 0) also reject farther background taps so background
            // radiance can never bleed into a near-focus foreground silhouette.
            if (tapCoc < centerCoc - depthTolerance ||
                (centerCoc < 0.0f && tapCoc > centerCoc + depthTolerance)) {
                continue;
            }
            float2 uv = float2((fx + 0.5f) / float(wInt), (fy + 0.5f) / float(hInt));
            float3 tap = max(fullRGBSample.sample(fullLinear, uv).rgb, float3(0.0f));
            if (!isfinite(tap.x) || !isfinite(tap.y) || !isfinite(tap.z)) {
                continue;
            }
            acc += tap;
            accepted += 1.0f;
        }
        // Near a sharp depth discontinuity most micro-disc taps can be rejected; averaging only
        // a handful of surviving taps stipples the edge, so fall back to the native pixel until
        // at least half the 16 taps (8) are valid.
        float3 micro = accepted >= 8.0f ? (acc / accepted) : sharp;
        nearMixed = mix(sharp, micro, tMicro);
    }
    float3 result = mix(nearMixed, blurred, tField);
    if (!isfinite(result.x) || !isfinite(result.y) || !isfinite(result.z)) {
        result = sharp;
    }
    compositeOut.write(float4(max(result, float3(0.0f)), 1.0f), coord);
}
