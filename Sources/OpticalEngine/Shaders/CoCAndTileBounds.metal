#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Optical Stages 6, 8 & 9 — focus median, contour-aligned signed CoC,
// and 16x16 tile max-PSF bounding/dilation.
//
// Mirrors Tests/PythonReference/ref_optical_23.py:
//   Stage 6: median_focus_distance (5x5 window around tap coordinate)
//   Stage 8: guided_refine_inverse_depth + signed_coc_px
//   Stage 9: tile_max_psf_bounds + neighbor dilation ceil(maxRadius / 16)
//
// Kernel list:
//   focusMedianKernel            — Stage 6 median 5x5 metric focus readout.
//   cocLumaHistogramKernel       — Stage 8 luma extraction + 2048-bin histogram (70th pct).
//   cocGuidedBilateralKernel     — Stage 8 5x5 joint bilateral inverse-depth refinement.
//   cocSignedKernel              — Stage 8 physically scaled clamped signed CoC.
//   cocTileBoundsKernel          — Stage 9 per-16x16-tile raw TileBoundsRecord.
//   cocTileDilateKernel          — Stage 9 neighbor dilation by ceil(maxRadius / 16).
// ===========================================================================

#define COC_LUMA_HISTOGRAM_MAX 16.0f

inline int cocClampInt(int value, int lower, int upper) {
    return min(max(value, lower), upper);
}

inline int cocAbsInt(int value) {
    return value < 0 ? -value : value;
}

// ---------------------------------------------------------------------------
// Stage 6: median 5x5 metric depth at tap-to-focus coordinate
// ---------------------------------------------------------------------------

kernel void focusMedianKernel(
    texture2d<float, access::read> depthTexture [[texture(0)]],
    constant CoCUniforms& u [[buffer(0)]],
    device FocusResult* result [[buffer(1)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid != 0u) {
        return;
    }
    int width = int(u.image.x);
    int height = int(u.image.y);
    if (width <= 0 || height <= 0) {
        result[0].focus = float4(0.0f, 0.0f, 0.0f, 0.0f);
        return;
    }
    int tapX = cocClampInt(int(u.tap.x), 0, width - 1);
    int tapY = cocClampInt(int(u.tap.y), 0, height - 1);
    const int radius = 2;
    float samples[25];
    int count = 0;
    for (int dy = -radius; dy <= radius; ++dy) {
        int sy = cocClampInt(tapY + dy, 0, height - 1);
        for (int dx = -radius; dx <= radius; ++dx) {
            int sx = cocClampInt(tapX + dx, 0, width - 1);
            float value = depthTexture.read(uint2(uint(sx), uint(sy))).r;
            if (!isnan(value) && !isinf(value) && value > 0.0f) {
                samples[count] = value;
                count += 1;
            }
        }
    }
    float median = 0.0f;
    if (count > 0) {
        // Insertion sort the <= 25 valid samples.
        for (int i = 1; i < count; ++i) {
            float key = samples[i];
            int j = i - 1;
            while (j >= 0 && samples[j] > key) {
                samples[j + 1] = samples[j];
                j -= 1;
            }
            samples[j + 1] = key;
        }
        if ((count % 2) == 1) {
            median = samples[count / 2];
        } else {
            median = 0.5f * (samples[count / 2 - 1] + samples[count / 2]);
        }
    }
    result[0].focus = float4(median, float(count), 0.0f, 0.0f);
}

// ---------------------------------------------------------------------------
// Stage 8a: linear luma extraction + P70 proxy histogram for the guide scale
// ---------------------------------------------------------------------------

kernel void cocLumaHistogramKernel(
    texture2d<float, access::read> rgbTexture [[texture(0)]],
    constant CoCUniforms& u [[buffer(0)]],
    device float* lumaBuffer [[buffer(1)]],
    device atomic_uint* histogram [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float3 rgb = max(rgbTexture.read(gid).rgb, float3(0.0f));
    float luma = dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
    uint index = gid.y * width + gid.x;
    lumaBuffer[index] = luma;

    // Stage 9B-Fix-3B: the 70th-percentile guide scale only needs a statistical sample.
    // Accumulate the histogram from a uniform <= 128 x 128 proxy grid (<= 16,384 atomics)
    // instead of every pixel (8M-24M atomics). On flat / dark frames millions of procs
    // collapsing into a handful of bins serialized on the GPU atomic unit and stalled the
    // render for 10+ seconds before `optical:coc` could complete.
    const uint proxyGrid = 128u;
    uint strideX = max((width + proxyGrid - 1u) / proxyGrid, 1u);
    uint strideY = max((height + proxyGrid - 1u) / proxyGrid, 1u);
    if ((gid.x % strideX) != (strideX / 2u) || (gid.y % strideY) != (strideY / 2u)) {
        return;
    }
    uint bins = max(u.extra.y, 1u);
    float normalized = clamp(luma / COC_LUMA_HISTOGRAM_MAX, 0.0f, 0.9999f);
    uint bin = uint(normalized * float(bins));
    if (bin >= bins) {
        bin = bins - 1u;
    }
    atomic_fetch_add_explicit(histogram + bin, 1u, memory_order_relaxed);
}

// ---------------------------------------------------------------------------
// Stage 8b: 5x5 joint bilateral / guided refinement of inverse depth
// ---------------------------------------------------------------------------

kernel void cocGuidedBilateralKernel(
    texture2d<float, access::read> depthTexture [[texture(0)]],
    device const float* lumaBuffer [[buffer(0)]],
    constant CoCUniforms& u [[buffer(1)]],
    texture2d<float, access::write> invRefinedTexture [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    int w = int(width);
    int h = int(height);
    int px = int(gid.x);
    int py = int(gid.y);
    float guideScale = max(u.focus.z, 1e-3f);
    float sigmaS = max(u.options.x, 1e-3f);
    float sigmaR = max(u.options.y, 1e-6f);
    float eps = max(u.options.z, 1e-9f);

    float centerDepth = depthTexture.read(gid).r;
    float centerInv = 1.0f / max(centerDepth, 1e-3f);
    float centerLuma = lumaBuffer[uint(py) * width + uint(px)];
    float guideP = clamp(centerLuma / guideScale, 0.0f, 4.0f);

    float acc = 0.0f;
    float wsum = 0.0f;
    const int radius = 2;
    for (int dy = -radius; dy <= radius; ++dy) {
        int sy = cocClampInt(py + dy, 0, h - 1);
        for (int dx = -radius; dx <= radius; ++dx) {
            int sx = cocClampInt(px + dx, 0, w - 1);
            float ws = exp(-float(dx * dx + dy * dy) / (2.0f * sigmaS * sigmaS));
            float neighborDepth = depthTexture.read(uint2(uint(sx), uint(sy))).r;
            float neighborInv = 1.0f / max(neighborDepth, 1e-3f);
            float neighborLuma = lumaBuffer[uint(sy) * width + uint(sx)];
            float guideQ = clamp(neighborLuma / guideScale, 0.0f, 4.0f);
            float dl = guideQ - guideP;
            float wr = exp(-(dl * dl) / (2.0f * sigmaR * sigmaR));
            float weight = ws * wr;
            acc += weight * neighborInv;
            wsum += weight;
        }
    }
    float invRefined = max(acc / max(wsum, eps), 1e-4f);
    if (isnan(invRefined) || isinf(invRefined)) {
        invRefined = centerInv;
    }
    invRefinedTexture.write(float4(invRefined, 0.0f, 0.0f, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Stage 8c: physically scaled signed Circle of Confusion (pixels, clamped)
// ---------------------------------------------------------------------------

kernel void cocSignedKernel(
    texture2d<float, access::read> invRefinedTexture [[texture(0)]],
    constant CoCUniforms& u [[buffer(0)]],
    texture2d<float, access::write> cocTexture [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.image.x;
    uint height = u.image.y;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    float invDepth = max(invRefinedTexture.read(gid).r, 1e-4f);
    float depthM = 1.0f / invDepth;
    float focusM = u.focus.x;
    float focalMM = u.lens.x;
    float nEq = u.lens.y;
    // Stage 9B-Fix-3: `u.focus.y` is the soft-knee asymptote (`softMaxCoC`, ~4% of the long edge).
    float softMaxCoCPx = max(u.focus.y, 1e-3f);
    float deadzonePx = max(u.options.w, 0.0f);
    float cocPx = 0.0f;
    // Stage 13A: computational Scheimpflug tilt-shift. The reserved CoCUniforms slots carry the
    // tilt parameters with zero ABI change: image.w = bitcast(tiltStrength), lens.w = tiltAxis
    // radians, extra.z/extra.w = bitcast(focus point u0/v0). When tiltStrength <= 0.0001 the
    // branch is skipped entirely, so the flat-plane CoC path is bit-identical to Stage 9B.
    float tiltStrength = as_type<float>(u.image.w);
    if (tiltStrength > 0.0001f) {
        float widthF = float(max(width, 1u));
        float heightF = float(max(height, 1u));
        float uNorm = (float(gid.x) + 0.5f) / widthF;
        float vNorm = (float(gid.y) + 0.5f) / heightF;
        float u0 = as_type<float>(u.extra.z);
        float v0 = as_type<float>(u.extra.w);
        float axisAngle = u.lens.w;
        float2 axis = float2(cos(axisAngle), sin(axisAngle));
        float coord = (uNorm - u0) * axis.x + (vNorm - v0) * axis.y;
        float invZ_pixel = 1.0f / max(depthM, 0.05f);
        float invZ_focus = 1.0f / max(focusM, 0.05f);
        // Real-device fix: unclamped signed diopter space. Negative image-space diopters are
        // valid (focused past infinity) so distant landscapes defocus symmetrically on BOTH sides
        // of the tilted plane while pixels on the plane (invZ_pixel == invZ_plane) stay exact 0.
        float invZ_plane = invZ_focus + tiltStrength * 5.0f * coord;
        float deltaDiopter = invZ_pixel - invZ_plane;
        if (nEq > 1e-6f && focalMM > 1e-6f) {
            float fMeters = focalMM / 1000.0f;
            float denom = 1.0f - fMeters * invZ_focus;
            if (denom > 1e-6f) {
                // Exact thin-lens signed CoC scaling: -(f^2 / (N * (1 - f/Z_focus))) * delta
                // (focalMM in mm, deltaDiopter in 1/m, result in mm), then sensor-to-pixel width.
                float cocMM = -(focalMM * focalMM) / (nEq * 1000.0f * denom) * deltaDiopter;
                float linearPx = cocMM * float(width) / 36.0f;
                if (isfinite(linearPx)) {
                    float magnitude = max(fabs(linearPx) - deadzonePx, 0.0f);
                    float compressed = softMaxCoCPx * tanh(magnitude / softMaxCoCPx);
                    cocPx = (linearPx < 0.0f) ? -compressed : compressed;
                    if (!isfinite(cocPx)) {
                        cocPx = 0.0f;
                    }
                }
            }
        }
        cocTexture.write(float4(cocPx, 0.0f, 0.0f, 1.0f), gid);
        return;
    }
    float zfMM = focusM * 1000.0f;
    float zMM = depthM * 1000.0f;
    if (nEq > 1e-6f && focalMM > 1e-6f && zfMM > focalMM + 1e-6f && zMM > 1e-6f) {
        // Linear in the focus-relative disparity delta = (1/z_f - 1/z):
        //   (z - z_f)/z = z_f * delta,  CoC_mm = f²/(N(z_f - f)) * z_f * delta.
        // Expressed in the same algebra as before so the physical scale is unchanged.
        float ratio = (zMM - zfMM) / zMM;
        float cocMM = (focalMM * focalMM) / (nEq * (zfMM - focalMM)) * ratio;
        float linearPx = cocMM * float(width) / 36.0f;
        if (isfinite(linearPx)) {
            // Gentle focus-plane deadzone followed by soft-knee hyperbolic-tangent compression:
            //   f(m) = softMax * tanh(m / softMax)
            // asymptotically capped at softMax, C1-smooth at the knee, never a hard clamp cliff.
            float magnitude = max(fabs(linearPx) - deadzonePx, 0.0f);
            float compressed = softMaxCoCPx * tanh(magnitude / softMaxCoCPx);
            cocPx = (linearPx < 0.0f) ? -compressed : compressed;
            if (!isfinite(cocPx)) {
                cocPx = 0.0f;
            }
        }
    }
    cocTexture.write(float4(cocPx, 0.0f, 0.0f, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Stage 9a: per-16x16-tile raw max radius / CoC min-max bounds
// ---------------------------------------------------------------------------

kernel void cocTileBoundsKernel(
    texture2d<float, access::read> cocTexture [[texture(0)]],
    constant CoCUniforms& u [[buffer(0)]],
    device TileBoundsRecord* rawBounds [[buffer(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint tileCols = u.tap.z;
    uint tileRows = u.tap.w;
    if (gid.x >= tileCols || gid.y >= tileRows) {
        return;
    }
    uint width = u.image.x;
    uint height = u.image.y;
    uint tileSize = max(u.image.z, 1u);
    uint x0 = gid.x * tileSize;
    uint y0 = gid.y * tileSize;
    uint x1 = min(x0 + tileSize, width);
    uint y1 = min(y0 + tileSize, height);

    float maxBgDiameter = 0.0f;
    float maxFgDiameter = 0.0f;
    float minCoc = 3.4e38f;
    float maxCoc = -3.4e38f;
    bool any = false;
    for (uint y = y0; y < y1; ++y) {
        for (uint x = x0; x < x1; ++x) {
            float coc = cocTexture.read(uint2(x, y)).r;
            maxBgDiameter = max(maxBgDiameter, max(coc, 0.0f));
            maxFgDiameter = max(maxFgDiameter, max(-coc, 0.0f));
            minCoc = min(minCoc, coc);
            maxCoc = max(maxCoc, coc);
            any = true;
        }
    }
    if (!any) {
        minCoc = 0.0f;
        maxCoc = 0.0f;
    }
    TileBoundsRecord record;
    record.bounds = float4(
        maxBgDiameter * 0.5f,
        maxFgDiameter * 0.5f,
        minCoc,
        maxCoc
    );
    rawBounds[gid.y * tileCols + gid.x] = record;
}

// ---------------------------------------------------------------------------
// Stage 9b: parallel tile dilation across neighbor radius ceil(maxRadius / 16)
// ---------------------------------------------------------------------------

kernel void cocTileDilateKernel(
    constant CoCUniforms& u [[buffer(0)]],
    device const TileBoundsRecord* rawBounds [[buffer(1)]],
    device TileBoundsRecord* dilatedBounds [[buffer(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint tileCols = u.tap.z;
    uint tileRows = u.tap.w;
    if (gid.x >= tileCols || gid.y >= tileRows) {
        return;
    }
    uint tileSize = max(u.image.z, 1u);
    int searchRadius = int(u.extra.x);
    if (searchRadius < 0) {
        searchRadius = 0;
    }
    int tx = int(gid.x);
    int ty = int(gid.y);
    TileBoundsRecord own = rawBounds[gid.y * tileCols + gid.x];
    float bgRadius = own.bounds.x;
    float fgRadius = own.bounds.y;
    float minCoc = own.bounds.z;
    float maxCoc = own.bounds.w;

    for (int dy = -searchRadius; dy <= searchRadius; ++dy) {
        int sy = ty + dy;
        if (sy < 0 || sy >= int(tileRows)) {
            continue;
        }
        for (int dx = -searchRadius; dx <= searchRadius; ++dx) {
            if (dx == 0 && dy == 0) {
                continue;
            }
            int sx = tx + dx;
            if (sx < 0 || sx >= int(tileCols)) {
                continue;
            }
            TileBoundsRecord neighbor = rawBounds[uint(sy) * tileCols + uint(sx)];
            float neighborMaxRadius = max(neighbor.bounds.x, neighbor.bounds.y);
            int influence = int(ceil(neighborMaxRadius / float(tileSize)));
            int distance = max(cocAbsInt(dx), cocAbsInt(dy));
            if (distance <= influence) {
                bgRadius = max(bgRadius, neighbor.bounds.x);
                fgRadius = max(fgRadius, neighbor.bounds.y);
                minCoc = min(minCoc, neighbor.bounds.z);
                maxCoc = max(maxCoc, neighbor.bounds.w);
            }
        }
    }
    TileBoundsRecord output;
    output.bounds = float4(bgRadius, fgRadius, minCoc, maxCoc);
    dilatedBounds[gid.y * tileCols + gid.x] = output;
}
