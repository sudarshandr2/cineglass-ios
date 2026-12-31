#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Optical Stages 16 & 20 — Richardson-Lucy specular refinement and
// full-resolution RGB bokeh ball splatting.
//
// Mirrors Tests/PythonReference/ref_optical_23.py:
//   richardson_lucy / refine_specular_points: per-point (2r+1)^2 patch,
//     per-channel median pedestal removal, 3-5 multiplicative RL iterations
//     against a normalized Gaussian native-lens PSF (sigma ~1.4 px), refined
//     peak chromaticity scaled by max(peak luma, flux luma).
//   splat_bokeh_balls: each point's integrated excess flux is distributed over
//     its CoC disk with the radially-rotated bilinear atlas PSF at the point's
//     field height, weights renormalized over the rendered clipped grid so
//     energy is conserved. Implemented as a tile-bucketed GPU linked list so
//     overlapping bokeh balls accumulate without float atomics.
//
// Kernel list:
//   rlPreparePatchKernel     — extract patch, median pedestal, obs / est init.
//   rlConvolveKernel         — zero-padded 2D separable Gaussian convolution.
//   rlRatioKernel            — obs / max(blurred, eps).
//   rlUpdateKernel           — multiplicative RL update est * correction.
//   rlWritebackKernel        — sharpened peak chromaticity + conserved flux.
//   bokehSplatNormKernel     — per-point per-channel weight sum over clipped grid.
//   bokehSplatLinkKernel     — bin points into tile linked lists (atomics).
//   bokehSplatAccumulateKernel — per-pixel additive splat accumulation.
// ===========================================================================

#define RL_LUMA_R 0.2126f
#define RL_LUMA_G 0.7152f
#define RL_LUMA_B 0.0722f
#define RL_PATCH_MAX_RADIUS 5
#define RL_PATCH_MAX_SIZE 11
#define RL_PATCH_MAX_PIXELS 121
// Hard cap on splat tile-list entries visited per pixel so a dense highlight cluster at
// 24 MP can never balloon a single command buffer into an iOS GPU watchdog timeout.
#define BOKEH_SPLAT_MAX_ENTRIES_PER_PIXEL 256u

static inline float rlLuma(float3 rgb) {
    return rgb.x * RL_LUMA_R + rgb.y * RL_LUMA_G + rgb.z * RL_LUMA_B;
}

// ---------------------------------------------------------------------------
// RL — patch preparation
// ---------------------------------------------------------------------------

kernel void rlPreparePatchKernel(
    texture2d<float, access::read> sourceTexture [[texture(0)]],
    device const SpecularPointRecord* pointsIn [[buffer(0)]],
    device float4* obsBuffer [[buffer(1)]],
    device float4* estBuffer [[buffer(2)]],
    constant RLDeconvUniforms& u [[buffer(3)]],
    uint gid [[thread_position_in_grid]])
{
    uint pointCount = u.info.x;
    if (gid >= pointCount) {
        return;
    }
    int r = min(max(int(u.patchParams.x), 1), RL_PATCH_MAX_RADIUS);
    int size = 2 * r + 1;
    int pixels = size * size;
    SpecularPointRecord point = pointsIn[gid];
    int cx = int(round(point.pos.x));
    int cy = int(round(point.pos.y));
    int w = int(sourceTexture.get_width());
    int h = int(sourceTexture.get_height());
    float eps = max(u.kernelParams.y, 1e-12f);

    float pedestal[3];
    float values[RL_PATCH_MAX_PIXELS];
    for (int c = 0; c < 3; ++c) {
        int n = 0;
        for (int py = -r; py <= r; ++py) {
            int iy = cy + py;
            for (int px = -r; px <= r; ++px) {
                int ix = cx + px;
                float value = 0.0f;
                if (ix >= 0 && ix < w && iy >= 0 && iy < h) {
                    float3 rgb = max(sourceTexture.read(uint2(uint(ix), uint(iy))).rgb, float3(0.0f));
                    value = (c == 0) ? rgb.x : ((c == 1) ? rgb.y : rgb.z);
                }
                values[n] = value;
                n += 1;
            }
        }
        for (int i = 1; i < n; ++i) {
            float key = values[i];
            int j = i - 1;
            while (j >= 0 && values[j] > key) {
                values[j + 1] = values[j];
                j -= 1;
            }
            values[j + 1] = key;
        }
        pedestal[c] = (n % 2 == 1) ? values[n / 2] : (0.5f * (values[n / 2 - 1] + values[n / 2]));
    }

    int index = 0;
    float3 ped = float3(pedestal[0], pedestal[1], pedestal[2]);
    uint base = gid * uint(pixels);
    for (int py = -r; py <= r; ++py) {
        int iy = cy + py;
        for (int px = -r; px <= r; ++px) {
            int ix = cx + px;
            float3 rgb = float3(0.0f);
            if (ix >= 0 && ix < w && iy >= 0 && iy < h) {
                rgb = max(sourceTexture.read(uint2(uint(ix), uint(iy))).rgb, float3(0.0f));
            }
            float3 excess = max(rgb - ped, float3(0.0f));
            obsBuffer[base + uint(index)] = float4(excess, 1.0f);
            estBuffer[base + uint(index)] = float4(max(excess, float3(eps)), 1.0f);
            index += 1;
        }
    }
}

// ---------------------------------------------------------------------------
// RL — zero-padded 2D Gaussian blur (outer product of normalized 1D weights)
// ---------------------------------------------------------------------------

kernel void rlConvolveKernel(
    device const float4* srcBuffer [[buffer(0)]],
    device const float* kernel1D [[buffer(1)]],
    device float4* dstBuffer [[buffer(2)]],
    constant RLDeconvUniforms& u [[buffer(3)]],
    uint gid [[thread_position_in_grid]])
{
    uint pointCount = u.info.x;
    int r = min(max(int(u.patchParams.x), 1), RL_PATCH_MAX_RADIUS);
    int size = 2 * r + 1;
    int pixels = size * size;
    uint total = pointCount * uint(pixels);
    if (gid >= total) {
        return;
    }
    uint point = gid / uint(pixels);
    uint pixel = gid % uint(pixels);
    int px = int(pixel) % size;
    int py = int(pixel) / size;
    uint base = point * uint(pixels);
    float3 sum = float3(0.0f);
    for (int dy = -r; dy <= r; ++dy) {
        int sy = py + dy;
        if (sy < 0 || sy >= size) {
            continue;
        }
        float wy = kernel1D[uint(dy + r)];
        for (int dx = -r; dx <= r; ++dx) {
            int sx = px + dx;
            if (sx < 0 || sx >= size) {
                continue;
            }
            float wx = kernel1D[uint(dx + r)];
            float4 sample = srcBuffer[base + uint(sy * size + sx)];
            sum += sample.rgb * (wy * wx);
        }
    }
    dstBuffer[gid] = float4(sum, 0.0f);
}

kernel void rlRatioKernel(
    device const float4* obsBuffer [[buffer(0)]],
    device const float4* blurredBuffer [[buffer(1)]],
    device float4* ratioBuffer [[buffer(2)]],
    constant RLDeconvUniforms& u [[buffer(3)]],
    uint gid [[thread_position_in_grid]])
{
    uint pointCount = u.info.x;
    int r = min(max(int(u.patchParams.x), 1), RL_PATCH_MAX_RADIUS);
    int pixels = (2 * r + 1) * (2 * r + 1);
    if (gid >= pointCount * uint(pixels)) {
        return;
    }
    float eps = max(u.kernelParams.y, 1e-12f);
    float3 obs = obsBuffer[gid].rgb;
    float3 blur = max(blurredBuffer[gid].rgb, float3(eps));
    ratioBuffer[gid] = float4(obs / blur, 0.0f);
}

kernel void rlUpdateKernel(
    device float4* estBuffer [[buffer(0)]],
    device const float4* correctionBuffer [[buffer(1)]],
    constant RLDeconvUniforms& u [[buffer(2)]],
    uint gid [[thread_position_in_grid]])
{
    uint pointCount = u.info.x;
    int r = min(max(int(u.patchParams.x), 1), RL_PATCH_MAX_RADIUS);
    int pixels = (2 * r + 1) * (2 * r + 1);
    if (gid >= pointCount * uint(pixels)) {
        return;
    }
    float eps = max(u.kernelParams.y, 1e-12f);
    float3 est = max(estBuffer[gid].rgb, float3(0.0f));
    float3 correction = max(correctionBuffer[gid].rgb, float3(0.0f));
    estBuffer[gid] = float4(max(est * correction, float3(eps)), 1.0f);
}

// ---------------------------------------------------------------------------
// RL — write refined point (sharpened peak chromaticity, conserved flux)
// ---------------------------------------------------------------------------

kernel void rlWritebackKernel(
    device const SpecularPointRecord* pointsIn [[buffer(0)]],
    device const float4* estBuffer [[buffer(1)]],
    device SpecularPointRecord* pointsOut [[buffer(2)]],
    constant RLDeconvUniforms& u [[buffer(3)]],
    uint gid [[thread_position_in_grid]])
{
    uint pointCount = u.info.x;
    if (gid >= pointCount) {
        return;
    }
    int r = min(max(int(u.patchParams.x), 1), RL_PATCH_MAX_RADIUS);
    int pixels = (2 * r + 1) * (2 * r + 1);
    uint base = gid * uint(pixels);
    float bestLuma = -1.0f;
    float3 peakRgb = float3(0.0f);
    for (int i = 0; i < pixels; ++i) {
        float3 rgb = max(estBuffer[base + uint(i)].rgb, float3(0.0f));
        float luma = rlLuma(rgb);
        if (luma > bestLuma) {
            bestLuma = luma;
            peakRgb = rgb;
        }
    }
    SpecularPointRecord record = pointsIn[gid];
    float peakL = rlLuma(peakRgb);
    float fluxL = rlLuma(max(record.energy.rgb, float3(0.0f)));
    float3 newRgb = max(record.rgb.rgb, float3(0.0f));
    if (peakL > 1e-9f && fluxL > 0.0f) {
        newRgb = peakRgb / peakL * max(record.rgb.w, fluxL);
    }
    record.rgb = float4(max(newRgb, float3(0.0f)), record.rgb.w);
    record.energy = float4(record.energy.rgb, max(peakL, 0.0f));
    pointsOut[gid] = record;
}

// ---------------------------------------------------------------------------
// Splat helpers
// ---------------------------------------------------------------------------

static inline float3 bokehAtlasCell(
    texture2d<float, access::sample> atlas,
    uint cellRow,
    uint cellCol,
    uint cellSize,
    float v,
    float uCoord
) {
    constexpr sampler bokehAtlasSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    float center = 0.5f * float(cellSize - 1u);
    float radiusPx = 0.5f * float(cellSize) - 1.0f;
    float col = clamp(center + v * radiusPx, 0.0f, float(cellSize) - 1.0001f);
    float row = clamp(center - uCoord * radiusPx, 0.0f, float(cellSize) - 1.0001f);
    float baseX = float(cellCol * cellSize);
    float baseY = float(cellRow * cellSize);
    float2 texel = float2(baseX + col, baseY + row);
    float2 dimensions = float2(float(max(int(atlas.get_width()), 1)), float(max(int(atlas.get_height()), 1)));
    float4 value = atlas.sample(bokehAtlasSampler, (texel + 0.5f) / dimensions);
    if ((v * v + uCoord * uCoord) > 1.0f) {
        value = float4(0.0f);
    }
    return value.rgb;
}

static inline float3 bokehAtlasSample(
    texture2d<float, access::sample> atlas,
    constant RLDeconvUniforms& u,
    float field,
    float v,
    float uCoord
) {
    uint cell = max(u.atlas.x, 3u);
    uint cols = max(u.atlas.y, 1u);
    uint rows = max(u.atlas.z, 1u);
    float colsF = float(cols);
    float rowsF = float(rows);
    float h = clamp(field, 0.0f, 1.0f);
    float dxC = (colsF - 0.5f - colsF * 0.5f) / (colsF * 0.5f);
    float dyC = (rowsF - 0.5f - rowsF * 0.5f) / (rowsF * 0.5f);
    float corner = sqrt(dxC * dxC + dyC * dyC) / 1.4142135623730951f;
    float xNorm = h * corner * 1.4142135623730951f;
    float colF = clamp(xNorm * (colsF * 0.5f) + colsF * 0.5f - 0.5f, 0.0f, colsF - 1.0f);
    float rowF = clamp(rowsF * 0.5f - 0.5f, 0.0f, rowsF - 1.0f);
    int col0 = int(floor(colF));
    int col1 = min(col0 + 1, int(cols) - 1);
    float wc = colF - float(col0);
    int row0 = int(floor(rowF));
    int row1 = min(row0 + 1, int(rows) - 1);
    float wr = rowF - float(row0);
    float3 k00 = bokehAtlasCell(atlas, uint(row0), uint(col0), cell, v, uCoord);
    float3 k01 = bokehAtlasCell(atlas, uint(row0), uint(col1), cell, v, uCoord);
    float3 k10 = bokehAtlasCell(atlas, uint(row1), uint(col0), cell, v, uCoord);
    float3 k11 = bokehAtlasCell(atlas, uint(row1), uint(col1), cell, v, uCoord);
    return mix(mix(k00, k01, wc), mix(k10, k11, wc), wr);
}

static inline float bokehFieldForPoint(float x0, float y0, constant RLDeconvUniforms& u) {
    float fw = max(u.frame.x, 1.0f);
    float fh = max(u.frame.y, 1.0f);
    float dx = (x0 - 0.5f * (fw - 1.0f)) / max(fw * 0.5f, 1.0f);
    float dy = (y0 - 0.5f * (fh - 1.0f)) / max(fh * 0.5f, 1.0f);
    return min(1.0f, sqrt(dx * dx + dy * dy) / 1.4142135623730951f);
}

struct BokehBasis {
    float ex;
    float ey;
    float tx;
    float ty;
};

static inline BokehBasis bokehRadialBasis(float x0, float y0, int w, int h, bool sensorAligned) {
    if (sensorAligned) {
        // Anamorphic lenses keep vertical bokeh ovals sensor-aligned across the whole frame.
        BokehBasis aligned;
        aligned.ex = 1.0f;
        aligned.ey = 0.0f;
        aligned.tx = 0.0f;
        aligned.ty = 1.0f;
        return aligned;
    }
    float rx = x0 - 0.5f * float(w - 1);
    float ry = y0 - 0.5f * float(h - 1);
    float rho = sqrt(rx * rx + ry * ry);
    float ex = (rho > 1e-6f) ? (rx / rho) : 1.0f;
    float ey = (rho > 1e-6f) ? (ry / rho) : 0.0f;
    BokehBasis basis;
    basis.ex = ex;
    basis.ey = ey;
    basis.tx = -ey;
    basis.ty = ex;
    return basis;
}

struct BokehBox {
    int xa;
    int ya;
    int xb;
    int yb;
};

static inline BokehBox bokehBBox(float x0, float y0, float radius, int w, int h) {
    int halfSpan = int(ceil(radius * 1.05f)) + 1;
    BokehBox box;
    box.xa = max(int(floor(x0)) - halfSpan, 0);
    box.xb = min(int(ceil(x0)) + halfSpan + 1, w);
    box.ya = max(int(floor(y0)) - halfSpan, 0);
    box.yb = min(int(ceil(y0)) + halfSpan + 1, h);
    return box;
}

// ---------------------------------------------------------------------------
// Stage 16/20: per-point normalized weight sums (threadgroup per point)
// ---------------------------------------------------------------------------

kernel void bokehSplatNormKernel(
    texture2d<float, access::sample> atlas [[texture(0)]],
    device const SpecularPointRecord* points [[buffer(0)]],
    device float4* normOut [[buffer(1)]],
    constant RLDeconvUniforms& u [[buffer(2)]],
    uint2 pointGroup [[threadgroup_position_in_grid]],
    uint2 tid [[thread_position_in_threadgroup]])
{
    uint pointIndex = pointGroup.x;
    if (pointIndex >= u.info.x) {
        return;
    }
    SpecularPointRecord point = points[pointIndex];
    int w = int(u.info.y);
    int h = int(u.info.z);
    float x0 = point.pos.x;
    float y0 = point.pos.y;
    float rad = min(fabs(point.coc) * 0.5f, max(u.kernelParams.w, 0.0f));
    float sumR = 0.0f;
    float sumG = 0.0f;
    float sumB = 0.0f;
    if (rad >= 1.2f) {
        BokehBox box = bokehBBox(x0, y0, rad, w, h);
        BokehBasis basis = bokehRadialBasis(x0, y0, w, h, (u.atlas.w & 1u) != 0u);
        float field = bokehFieldForPoint(x0, y0, u);
        for (int py = box.ya + int(tid.y); py < box.yb; py += 16) {
            for (int px = box.xa + int(tid.x); px < box.xb; px += 16) {
                float dx = float(px) - x0;
                float dy = float(py) - y0;
                float uu = (dx * basis.ex + dy * basis.ey) / rad;
                float vv = (dx * basis.tx + dy * basis.ty) / rad;
                if (uu * uu + vv * vv > 1.0f) {
                    continue;
                }
                float3 weights = bokehAtlasSample(atlas, u, field, vv, uu);
                sumR += weights.x;
                sumG += weights.y;
                sumB += weights.z;
            }
        }
    } else {
        sumR = 1.0f;
        sumG = 1.0f;
        sumB = 1.0f;
    }

    threadgroup float sharedR[256];
    threadgroup float sharedG[256];
    threadgroup float sharedB[256];
    uint linear = tid.y * 16u + tid.x;
    sharedR[linear] = sumR;
    sharedG[linear] = sumG;
    sharedB[linear] = sumB;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = 128u; stride > 0u; stride >>= 1u) {
        if (linear < stride) {
            sharedR[linear] += sharedR[linear + stride];
            sharedG[linear] += sharedG[linear + stride];
            sharedB[linear] += sharedB[linear + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (linear == 0u) {
        normOut[pointIndex] = float4(sharedR[0], sharedG[0], sharedB[0], 1.0f);
    }
}

// ---------------------------------------------------------------------------
// Stage 16/20: bin points into per-tile linked lists
// ---------------------------------------------------------------------------

kernel void bokehSplatLinkKernel(
    device const SpecularPointRecord* points [[buffer(0)]],
    device atomic_uint* tileHead [[buffer(1)]],
    device SplatTileEntry* entries [[buffer(2)]],
    device atomic_uint* entryCounter [[buffer(3)]],
    constant RLDeconvUniforms& u [[buffer(4)]],
    uint gid [[thread_position_in_grid]])
{
    if (gid >= u.info.x) {
        return;
    }
    int w = int(u.info.y);
    int h = int(u.info.z);
    int tileSize = max(int(u.patchParams.z), 8);
    uint tileCols = uint((w + tileSize - 1) / tileSize);
    uint tileRows = uint((h + tileSize - 1) / tileSize);
    uint capacity = uint(max(u.extra.x, 0.0f));
    if (capacity == 0u) {
        return;
    }
    SpecularPointRecord point = points[gid];
    float rad = min(fabs(point.coc) * 0.5f, max(u.kernelParams.w, 0.0f));
    int xa, xb, ya, yb;
    if (rad < 1.2f) {
        // In-focus delta splat: bin into the single tile containing the rounded pixel.
        int ix = clamp(int(round(point.pos.x)), 0, max(w - 1, 0));
        int iy = clamp(int(round(point.pos.y)), 0, max(h - 1, 0));
        xa = ix;
        xb = ix + 1;
        ya = iy;
        yb = iy + 1;
    } else {
        BokehBox box = bokehBBox(point.pos.x, point.pos.y, rad, w, h);
        xa = box.xa;
        xb = box.xb;
        ya = box.ya;
        yb = box.yb;
    }
    if (xa >= xb || ya >= yb) {
        return;
    }
    int tileX0 = xa / tileSize;
    int tileX1 = (xb - 1) / tileSize;
    int tileY0 = ya / tileSize;
    int tileY1 = (yb - 1) / tileSize;
    for (int ty = tileY0; ty <= tileY1; ++ty) {
        if (ty < 0 || ty >= int(tileRows)) {
            continue;
        }
        for (int tx = tileX0; tx <= tileX1; ++tx) {
            if (tx < 0 || tx >= int(tileCols)) {
                continue;
            }
            uint slot = atomic_fetch_add_explicit(entryCounter, 1u, memory_order_relaxed);
            if (slot >= capacity) {
                continue;
            }
            uint tile = uint(ty) * tileCols + uint(tx);
            entries[slot].pointIndex = gid;
            uint previous = atomic_exchange_explicit(tileHead + tile, slot, memory_order_relaxed);
            entries[slot].next = previous;
        }
    }
}

// ---------------------------------------------------------------------------
// Stage 16/20: additive bokeh splat accumulation
// ---------------------------------------------------------------------------

kernel void bokehSplatAccumulateKernel(
    texture2d<float, access::read> canvasTexture [[texture(0)]],
    texture2d<float, access::sample> atlas [[texture(1)]],
    device const SpecularPointRecord* points [[buffer(0)]],
    device const float4* normBuffer [[buffer(1)]],
    device const SplatTileEntry* entries [[buffer(2)]],
    device const uint* tileHead [[buffer(3)]],
    constant RLDeconvUniforms& u [[buffer(4)]],
    texture2d<float, access::write> outputTexture [[texture(2)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint width = u.info.y;
    uint height = u.info.z;
    uint rowStart = uint(max(u.extra.y, 0.0f));
    uint rowCount = uint(max(u.extra.z, 0.0f));
    uint px = gid.x;
    uint gy = gid.y + rowStart;
    if (px >= width || gid.y >= rowCount || gy >= height) {
        return;
    }
    int w = int(width);
    int h = int(height);
    int tileSize = max(int(u.patchParams.z), 8);
    uint tileCols = uint((w + tileSize - 1) / tileSize);
    uint tile = (gy / uint(tileSize)) * tileCols + (px / uint(tileSize));
    float energyScale = u.kernelParams.z;
    float3 accum = float3(0.0f);

    uint entryIndex = tileHead[tile];
    uint iterations = 0u;
    uint capacity = uint(max(u.extra.x, 0.0f));
    uint maxIterations = min(capacity, BOKEH_SPLAT_MAX_ENTRIES_PER_PIXEL);
    while (entryIndex != 0xFFFFFFFFu && iterations < maxIterations) {
        entryIndex = min(entryIndex, capacity - 1u);
        SplatTileEntry entry = entries[entryIndex];
        iterations += 1u;
        entryIndex = entry.next;
        if (entry.pointIndex >= u.info.x) {
            continue;
        }
        SpecularPointRecord point = points[entry.pointIndex];
        float3 energy = max(point.energy.rgb, float3(0.0f)) * energyScale;
        if (energy.x + energy.y + energy.z <= 0.0f) {
            continue;
        }
        float rad = min(fabs(point.coc) * 0.5f, max(u.kernelParams.w, 0.0f));
        float x0 = point.pos.x;
        float y0 = point.pos.y;
        if (rad < 1.2f) {
            int ix = int(round(x0));
            int iy = int(round(y0));
            if (int(px) == ix && int(gy) == iy) {
                accum += energy;
            }
            continue;
        }
        BokehBox box = bokehBBox(x0, y0, rad, w, h);
        if (int(px) < box.xa || int(px) >= box.xb || int(gy) < box.ya || int(gy) >= box.yb) {
            continue;
        }
        BokehBasis basis = bokehRadialBasis(x0, y0, w, h, (u.atlas.w & 1u) != 0u);
        // Stage 9A.2: isotropic pixel-space splat radius. Both `u` and `v` divide
        // pixel offsets (dx, dy) by the same pixel radius, so the bokeh ball stays
        // circular on any texture aspect ratio.
        float dx = float(px) - x0;
        float dy = float(gy) - y0;
        float uu = (dx * basis.ex + dy * basis.ey) / rad;
        float vv = (dx * basis.tx + dy * basis.ty) / rad;
        if (uu * uu + vv * vv > 1.0f) {
            continue;
        }
        float field = bokehFieldForPoint(x0, y0, u);
        float3 weights = bokehAtlasSample(atlas, u, field, vv, uu);
        float4 norm = normBuffer[entry.pointIndex];
        float3 contribution = float3(0.0f);
        if (norm.x > 1e-12f) {
            contribution.x = energy.x * weights.x / norm.x;
        }
        if (norm.y > 1e-12f) {
            contribution.y = energy.y * weights.y / norm.y;
        }
        if (norm.z > 1e-12f) {
            contribution.z = energy.z * weights.z / norm.z;
        }
        accum += contribution;
    }

    uint2 coord = uint2(px, gy);
    float4 canvas = canvasTexture.read(coord);
    float3 result = max(canvas.rgb, float3(0.0f)) + accum;
    if (!isfinite(result.x) || !isfinite(result.y) || !isfinite(result.z)) {
        result = max(canvas.rgb, float3(0.0f));
    }
    outputTexture.write(float4(max(result, float3(0.0f)), canvas.a), coord);
}
