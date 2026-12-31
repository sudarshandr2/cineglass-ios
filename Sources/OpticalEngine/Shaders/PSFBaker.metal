#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Stage 7 — Dual-sign chromatic RGB PSF atlas baker.
//
// Mirrors Tests/PythonReference/render_psf_chart.py (_evaluate_pupil, bake_psf,
// bake_psf_atlas) in float32 with fixed-point atomic accumulation + GPU glow /
// normalization / RGBA16Float packing / post-quantization energy correction.
//
// 13 x 8 atlas of 49 x 49 texels per cell (637 x 392 rgba16Float).
// Sequential kernels:
//   1. psfMaxRadiusKernel       — per-cell max active weight + strong-sample max radius.
//   2. psfAccumulateKernel      — pupil-sample bilinear splat into fixed-point RGB bins.
//   3. psfNormalizeAtlasKernel  — optional Gaussian glow + downward shift + per-channel norm.
//   4. psfPackAtlasKernel       — normalized RGB -> rgba16Float atlas + peak-density alpha.
//   5. psfEnergyCorrectKernel   — post-quantization GPU per-cell energy guarantee.
// ===========================================================================

#define PSF_PI 3.14159265358979323846f
#define PSF_SQRT2 1.4142135623730951f
#define PSF_LOCA_RADIUS_GAIN 0.125f
#define PSF_LATERAL_CA_GAIN 0.030f
#define PSF_FIXED_SCALE 262144.0f
#define PSF_THREADGROUP_SIZE 256u
#define PSF_CELL_SIZE 49u
#define PSF_CELL_PIXELS (PSF_CELL_SIZE * PSF_CELL_SIZE)

// ---------------------------------------------------------------------------
// Shared inline math (mirrors render_psf_chart._smoothstep / _soft_indicator)
// ---------------------------------------------------------------------------

inline float psfSmoothstep(float edge0, float edge1, float x) {
    if (edge1 <= edge0 + 1e-12f) {
        return x >= edge1 ? 1.0f : 0.0f;
    }
    float t = clamp((x - edge0) / (edge1 - edge0), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

inline float psfSoftIndicator(float margin, float softness) {
    float s = max(softness, 1e-4f);
    float t = clamp((margin + s) / (2.0f * s), 0.0f, 1.0f);
    return t * t * (3.0f - 2.0f * t);
}

inline float psfGlowEnvelope(float h, float start, float peak, float end) {
    if (peak <= start + 1e-6f) {
        return 0.0f;
    }
    float rise = psfSmoothstep(start, peak, h);
    if (end <= peak + 1e-6f) {
        return rise;
    }
    float fall = 1.0f - psfSmoothstep(peak, end, h);
    return rise * fall;
}

inline float psfAtlasFieldForCell(uint row, uint col, uint rows, uint cols) {
    float fcols = float(max(cols, 1u));
    float frows = float(max(rows, 1u));
    float dx = (float(col) + 0.5f - fcols * 0.5f) / (fcols * 0.5f);
    float dy = (float(row) + 0.5f - frows * 0.5f) / (frows * 0.5f);
    float raw = sqrt(dx * dx + dy * dy) / PSF_SQRT2;
    float dxc = (fcols - 0.5f - fcols * 0.5f) / (fcols * 0.5f);
    float dyc = (frows - 0.5f - frows * 0.5f) / (frows * 0.5f);
    float corner = sqrt(dxc * dxc + dyc * dyc) / PSF_SQRT2;
    if (corner <= 1e-9f) {
        return 0.0f;
    }
    return clamp(raw / corner, 0.0f, 1.0f);
}

// ---------------------------------------------------------------------------
// Per-cell shape geometry (computed once per cell/thread, reused per sample)
// ---------------------------------------------------------------------------

struct PSFCellContext {
    float h;
    float a;
    float signNum;
    float rx;
    float ry;
    float du;
    float dv;
    float bv;
    float bu;
    float extent;
    float invRx;
    float invRy;
    float invA;
    float invA2;
    float softness;
    float baffleHalf;
    float roundness;
    int facets;
    float facetWedge;
    float carve;
    float carveGate;
    float crescentOffsetU;
    float crescentOffsetV;
    float crescentRadius;
    float sphGain;
    float kappa;
    float uLoca;
    float3 locaScale;
    float3 shiftU;
    float3 shiftV;
    float lateralR;
    float lateralB;
    float squeeze;
    float invSqueeze;
    float catsEye;
    float swirl;
    float stopDown;
};

inline PSFCellContext psfMakeCellContext(constant PSFBakerUniforms& u, uint cellIndex) {
    PSFCellContext ctx;
    uint cols = max(u.dimensions.y, 1u);
    uint rows = max(u.dimensions.z, 1u);
    uint row = cellIndex / cols;
    uint col = cellIndex % cols;
    float h = u.cell.w >= 0.0f
        ? clamp(u.cell.w, 0.0f, 1.0f)
        : psfAtlasFieldForCell(row, col, rows, cols);
    float a = u.cell.x;
    float signNum = u.cell.y;
    float clipStrength = clamp(u.cell.z, 0.0f, 1.0f);

    float shiftGain = u.shapeA.x;
    float clipAngleDeg = u.shapeA.y;
    float fieldPower = u.shapeA.z;
    float irisElongation = u.shapeA.w;
    float astigmatism = u.lens2.x;

    float hSafe = max(h, 0.0f);
    float aSafe = max(a, 1e-6f);
    float mag = clipStrength * shiftGain * pow(hSafe, fieldPower);
    float angle = clipAngleDeg * (PSF_PI / 180.0f);
    ctx.h = h;
    ctx.a = a;
    ctx.signNum = signNum;
    ctx.dv = mag * sin(angle);
    ctx.du = mag * cos(angle);

    float squeezeRaw = u.lens2.y;
    ctx.squeeze = (squeezeRaw > 1.0001f) ? min(squeezeRaw, 2.0f) : 1.0f;
    ctx.invSqueeze = 1.0f / ctx.squeeze;
    ctx.catsEye = clamp(u.lens2.z, 0.0f, 1.0f);
    ctx.swirl = clamp(u.lens2.w, 0.0f, 1.0f);
    // Physical stop-down coupling: apertureFactor = openStop / currentStop (1 at open, 0.25 at
    // f/8 on an f/2 lens); squared so cat's-eye and swirl clean up smoothly by f/5.6-f/8.
    ctx.stopDown = clamp(a * a, 0.0f, 1.0f);

    float aspect = 1.0f + irisElongation * h + signNum * 0.55f * (astigmatism - 1.0f) * h;
    if (ctx.swirl > 0.0f) {
        // Concentric tangential swirl: quadratic field ramp starting outside the central sweet spot.
        float sweetSpot = psfSmoothstep(0.16f, 0.55f, hSafe);
        float swirlRamp = ctx.swirl * sweetSpot * hSafe * hSafe * ctx.stopDown;
        aspect += swirlRamp * 1.15f;
    }
    aspect = clamp(aspect, 0.5f, 2.0f);
    ctx.rx = a * sqrt(aspect);
    ctx.ry = a / sqrt(aspect);
    ctx.invRx = 1.0f / max(ctx.rx, 1e-9f);
    ctx.invRy = 1.0f / max(ctx.ry, 1e-9f);

    float bScale = max(u.shapeB.x, 0.5f);
    float bAspect = max(u.shapeB.y, 0.4f);
    ctx.bv = bScale * sqrt(bAspect);
    ctx.bu = bScale / sqrt(bAspect);
    ctx.baffleHalf = 0.5f * (ctx.bv + ctx.bu);
    ctx.roundness = max(u.shapeB.z, 1.0f);
    ctx.facets = int(u.shapeB.w);
    ctx.facetWedge = ctx.facets >= 3 ? (2.0f * PSF_PI) / float(ctx.facets) : 0.0f;

    ctx.extent = max(1.32f, fabs(ctx.du) + fabs(ctx.dv) + 1.22f * max(ctx.rx, ctx.ry) + 0.18f);
    ctx.invA = 1.0f / aSafe;
    ctx.invA2 = 1.0f / max(a * a, 1e-9f);
    ctx.softness = u.shapeG.w;

    // Crescent carve gate (apodization / aperture stop-down coupling).
    float carve = clamp(u.shapeC.x, 0.0f, 1.0f);
    float cStart = u.shapeD.x;
    float cEnd = u.shapeD.y;
    float carveGate = (cEnd > cStart + 1e-6f)
        ? psfSmoothstep(cStart, cEnd, ctx.h)
        : 1.0f;
    carveGate *= psfSmoothstep(0.25f, 0.85f, ctx.a);
    ctx.carve = carve;
    ctx.carveGate = carveGate;
    ctx.crescentOffsetU = u.shapeC.y;
    ctx.crescentOffsetV = u.shapeC.z;
    ctx.crescentRadius = u.shapeC.w;

    // Seidel / LoCA / lateral CA gains (uniform per cell).
    float a125 = pow(aSafe, 1.25f);
    ctx.sphGain = u.lens.z * u.shapeD.z * a125;
    float comaField = psfSmoothstep(u.shapeE.x, u.shapeE.y, ctx.h);
    ctx.kappa = u.lens.w * u.shapeD.w * comaField * a125;
    ctx.uLoca = PSF_LOCA_RADIUS_GAIN
        * u.lens.x
        * u.shapeH.x
        * (0.55f + 0.45f * ctx.h)
        * aSafe;
    ctx.locaScale = u.locaScaleRGB.xyz * ctx.uLoca;
    ctx.shiftU = u.chromaShiftU.xyz * ctx.uLoca;
    ctx.shiftV = u.chromaShiftV.xyz * ctx.uLoca;
    float lateral = PSF_LATERAL_CA_GAIN
        * u.lens.y
        * pow(hSafe, 1.8f)
        * pow(aSafe, 0.25f);
    ctx.lateralR = lateral;
    ctx.lateralB = -lateral;
    return ctx;
}

struct PSFSampleResult {
    float weight;
    float3 coordsV;
    float3 coordsU;
};

// Evaluates one pupil-grid sample exactly like render_psf_chart._evaluate_pupil.
inline PSFSampleResult psfEvaluateSample(
    constant PSFBakerUniforms& u,
    PSFCellContext ctx,
    float v,
    float uCoord
) {
    PSFSampleResult out;
    out.weight = 0.0f;
    out.coordsV = float3(0.0f);
    out.coordsU = float3(0.0f);

    float pv = v - ctx.dv;
    float pu = uCoord - ctx.du;
    float pvRx = pv * ctx.invRx;
    float puRy = pu * ctx.invRy;
    float qIris = sqrt(pvRx * pvRx + puRy * puRy);
    float marginIris = (1.0f - qIris) * min(ctx.rx, ctx.ry);
    float wIris = psfSoftIndicator(marginIris, ctx.softness);
    if (wIris <= 0.0f) {
        return out;
    }

    float vs = v / max(ctx.bv, 1e-9f);
    float us = uCoord / max(ctx.bu, 1e-9f);
    float rS = sqrt(vs * vs + us * us);
    float theta = atan2(us, vs);
    float rLim;
    if (ctx.facets >= 3) {
        float m = theta + 0.5f * ctx.facetWedge;
        m = m - ctx.facetWedge * floor(m / ctx.facetWedge);
        float local = m - 0.5f * ctx.facetWedge;
        rLim = 1.0f / max(cos(local), 1e-3f);
    } else {
        float ct = fabs(cos(theta));
        float st = fabs(sin(theta));
        float denom = pow(ct, ctx.roundness) + pow(st, ctx.roundness);
        rLim = pow(max(denom, 1e-9f), -1.0f / ctx.roundness);
    }
    float marginBaffle = (rLim - rS) * ctx.baffleHalf;
    float wBaffle = psfSoftIndicator(marginBaffle, ctx.softness);
    if (wBaffle <= 0.0f) {
        return out;
    }

    // Optional concave crescent carve from the +u (outward/top) side.
    if (ctx.carve > 0.0f && ctx.carveGate > 1e-4f) {
        float carveV = v - ctx.crescentOffsetV;
        float carveU = uCoord - ctx.crescentOffsetU;
        float dCarve = sqrt(carveV * carveV + carveU * carveU);
        float inside = psfSoftIndicator(ctx.crescentRadius - dCarve, ctx.softness);
        wBaffle *= 1.0f - ctx.carve * ctx.carveGate * inside;
    }

    // Stage 11B physical two-circle cat's-eye mechanical vignetting: intersect the iris disc
    // with an off-axis shifted barrel pupil. Offset scales with normalized field radius h and
    // fades smoothly with stopDownFactor (a^2); center (h=0) stays an unclipped disc.
    if (ctx.catsEye > 0.0f && ctx.stopDown > 0.0f) {
        float fieldGate = psfSmoothstep(0.12f, 0.90f, ctx.h) * ctx.h;
        float offset = ctx.catsEye * ctx.stopDown * fieldGate * 0.85f * ctx.a;
        if (offset > 1e-5f) {
            float catU = pu - offset;
            float dCat = sqrt(pv * pv + catU * catU);
            float catRadius = ctx.a * 1.04f;
            wBaffle *= psfSoftIndicator(catRadius - dCat, ctx.softness);
            if (wBaffle <= 0.0f) {
                return out;
            }
        }
    }

    // Pupil apodization (rim bias + linear brightness gradients).
    float rhoN = sqrt(pv * pv + pu * pu) * ctx.invA;
    float apod = 1.0f
        + u.shapeG.x * rhoN * rhoN
        + u.shapeG.y * (pu * ctx.invA)
        + u.shapeG.z * (pv * ctx.invA);
    apod = clamp(apod, 0.04f, 3.0f);

    float w = wIris * wBaffle * apod;
    if (w <= 1e-5f) {
        return out;
    }
    out.weight = w;

    // Seidel spherical aberration W040 (signed gain per front/rear).
    float rho2N = (pv * pv + pu * pu) * ctx.invA2;
    float mSph = 1.0f + ctx.sphGain * (rho2N - 0.45f);

    // Primary coma W131 radial comet mapping.
    float comaV = 2.0f * ctx.kappa * pu * pv;
    float comaU = ctx.kappa * (3.0f * pu * pu + pv * pv - ctx.a * ctx.a);

    // Longitudinal chromatic aberration radial scaling + chromatic shift.
    float cvR = pv * (1.0f + ctx.locaScale.x) + ctx.shiftV.x;
    float cuR = pu * (1.0f + ctx.locaScale.x) + ctx.shiftU.x;
    cvR = cvR * mSph + comaV;
    cuR = cuR * mSph + comaU + ctx.lateralR;

    float cvG = pv * (1.0f + ctx.locaScale.y) + ctx.shiftV.y;
    float cuG = pu * (1.0f + ctx.locaScale.y) + ctx.shiftU.y;
    cvG = cvG * mSph + comaV;
    cuG = cuG * mSph + comaU;

    float cvB = pv * (1.0f + ctx.locaScale.z) + ctx.shiftV.z;
    float cuB = pu * (1.0f + ctx.locaScale.z) + ctx.shiftU.z;
    cvB = cvB * mSph + comaV;
    cuB = cuB * mSph + comaU + ctx.lateralB;

    if (ctx.squeeze > 1.0001f) {
        // Anamorphic horizontal squeeze: compress the horizontal PSF coordinate so out-of-focus
        // bokeh stands as a tall vertical oval (height / width ≈ squeeze); energy normalizes to 1.
        out.coordsV = float3(cvR, cvG, cvB);
        out.coordsU = float3(cuR * ctx.invSqueeze, cuG * ctx.invSqueeze, cuB * ctx.invSqueeze);
    } else {
        out.coordsV = float3(cvR, cvG, cvB);
        out.coordsU = float3(cuR, cuG, cuB);
    }
    return out;
}

// ---------------------------------------------------------------------------
// Kernel 1: per-cell max active weight + strong-sample max radius
// ---------------------------------------------------------------------------

kernel void psfMaxRadiusKernel(
    constant PSFBakerUniforms& u [[buffer(0)]],
    device float* maxRadiusOut [[buffer(1)]],
    uint groupId [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]])
{
    threadgroup float sharedReduce[PSF_THREADGROUP_SIZE];
    uint cols = max(u.dimensions.y, 1u);
    uint rows = max(u.dimensions.z, 1u);
    uint cellIndex = groupId;
    if (cellIndex >= cols * rows) {
        return;
    }
    uint n = max(u.dimensions.w, 2u);
    uint totalSamples = n * n;
    PSFCellContext ctx = psfMakeCellContext(u, cellIndex);
    float invNMinus1 = 1.0f / float(n - 1u);

    // Phase A: maximum active pupil weight for this cell.
    float localMaxWeight = 0.0f;
    for (uint s = tid; s < totalSamples; s += PSF_THREADGROUP_SIZE) {
        uint i = s / n;
        uint j = s % n;
        float v = -ctx.extent + 2.0f * ctx.extent * float(j) * invNMinus1;
        float uCoord = -(-ctx.extent + 2.0f * ctx.extent * float(i) * invNMinus1);
        PSFSampleResult sample = psfEvaluateSample(u, ctx, v, uCoord);
        if (sample.weight > 1e-5f) {
            localMaxWeight = max(localMaxWeight, sample.weight);
        }
    }
    sharedReduce[tid] = localMaxWeight;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = PSF_THREADGROUP_SIZE / 2u; stride > 0u; stride >>= 1u) {
        if (tid < stride) {
            sharedReduce[tid] = max(sharedReduce[tid], sharedReduce[tid + stride]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    float maxWeight = sharedReduce[0];
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Phase B: max coordinate radius across strong samples (`w > 0.01 * max(w)`).
    float localMaxRadius = 0.0f;
    if (maxWeight > 1e-5f) {
        float strongThreshold = 0.01f * maxWeight;
        for (uint s = tid; s < totalSamples; s += PSF_THREADGROUP_SIZE) {
            uint i = s / n;
            uint j = s % n;
            float v = -ctx.extent + 2.0f * ctx.extent * float(j) * invNMinus1;
            float uCoord = -(-ctx.extent + 2.0f * ctx.extent * float(i) * invNMinus1);
            PSFSampleResult sample = psfEvaluateSample(u, ctx, v, uCoord);
            if (sample.weight > strongThreshold) {
                float radiusR = sqrt(sample.coordsV.x * sample.coordsV.x + sample.coordsU.x * sample.coordsU.x);
                float radiusG = sqrt(sample.coordsV.y * sample.coordsV.y + sample.coordsU.y * sample.coordsU.y);
                float radiusB = sqrt(sample.coordsV.z * sample.coordsV.z + sample.coordsU.z * sample.coordsU.z);
                localMaxRadius = max(localMaxRadius, max(radiusR, max(radiusG, radiusB)));
            }
        }
    }
    sharedReduce[tid] = localMaxRadius;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = PSF_THREADGROUP_SIZE / 2u; stride > 0u; stride >>= 1u) {
        if (tid < stride) {
            sharedReduce[tid] = max(sharedReduce[tid], sharedReduce[tid + stride]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    if (tid == 0u) {
        float result = sharedReduce[0];
        if (!(result > 0.0f) || !isfinite(result)) {
            result = 1.0f;
        }
        maxRadiusOut[cellIndex] = max(result, 1e-6f);
    }
}

// ---------------------------------------------------------------------------
// Kernel 2: fixed-point atomic bilinear splat of active pupil samples
// ---------------------------------------------------------------------------

inline void psfSplatChannel(
    device atomic_uint* accumBuffer,
    uint cellIndex,
    uint cellSize,
    float maxRadius,
    float radiusPx,
    float center,
    uint channel,
    float cv,
    float cu,
    float weight)
{
    float col = center + (cv / maxRadius) * radiusPx;
    float row = center - (cu / maxRadius) * radiusPx;
    int c0 = int(floor(col));
    int r0 = int(floor(row));
    float fx = col - float(c0);
    float fy = row - float(r0);
    int sizeI = int(cellSize);
    for (int dr = 0; dr <= 1; ++dr) {
        float wy = (dr == 0) ? (1.0f - fy) : fy;
        int rr = r0 + dr;
        if (rr < 0 || rr >= sizeI) {
            continue;
        }
        for (int dc = 0; dc <= 1; ++dc) {
            float wx = (dc == 0) ? (1.0f - fx) : fx;
            int cc = c0 + dc;
            if (cc < 0 || cc >= sizeI) {
                continue;
            }
            float contribution = weight * wy * wx;
            if (!(contribution > 0.0f)) {
                continue;
            }
            uint add = uint(contribution * PSF_FIXED_SCALE + 0.5f);
            if (add == 0u) {
                continue;
            }
            uint pixelIndex = cellIndex * cellSize * cellSize + uint(rr) * cellSize + uint(cc);
            uint index = pixelIndex * 3u + channel;
            atomic_fetch_add_explicit(accumBuffer + index, add, memory_order_relaxed);
        }
    }
}

kernel void psfAccumulateKernel(
    constant PSFBakerUniforms& u [[buffer(0)]],
    device const float* maxRadiusBuffer [[buffer(1)]],
    device atomic_uint* accumBuffer [[buffer(2)]],
    uint groupId [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]])
{
    uint cols = max(u.dimensions.y, 1u);
    uint rows = max(u.dimensions.z, 1u);
    uint cellIndex = groupId;
    if (cellIndex >= cols * rows) {
        return;
    }
    uint cellSize = u.dimensions.x;
    uint n = max(u.dimensions.w, 2u);
    uint totalSamples = n * n;
    float maxRadius = max(maxRadiusBuffer[cellIndex], 1e-6f);
    float center = 0.5f * float(cellSize - 1u);
    float radiusPx = 0.5f * float(cellSize) - 1.0f;
    float invNMinus1 = 1.0f / float(n - 1u);
    PSFCellContext ctx = psfMakeCellContext(u, cellIndex);

    for (uint s = tid; s < totalSamples; s += PSF_THREADGROUP_SIZE) {
        uint i = s / n;
        uint j = s % n;
        float v = -ctx.extent + 2.0f * ctx.extent * float(j) * invNMinus1;
        float uCoord = -(-ctx.extent + 2.0f * ctx.extent * float(i) * invNMinus1);
        PSFSampleResult sample = psfEvaluateSample(u, ctx, v, uCoord);
        if (sample.weight <= 1e-5f) {
            continue;
        }
        psfSplatChannel(
            accumBuffer, cellIndex, cellSize, maxRadius, radiusPx, center,
            0u, sample.coordsV.x, sample.coordsU.x, sample.weight
        );
        psfSplatChannel(
            accumBuffer, cellIndex, cellSize, maxRadius, radiusPx, center,
            1u, sample.coordsV.y, sample.coordsU.y, sample.weight
        );
        psfSplatChannel(
            accumBuffer, cellIndex, cellSize, maxRadius, radiusPx, center,
            2u, sample.coordsV.z, sample.coordsU.z, sample.weight
        );
    }
}

// ---------------------------------------------------------------------------
// Kernel 3: optional Gaussian glow + downward shift + per-channel normalization
// ---------------------------------------------------------------------------

kernel void psfNormalizeAtlasKernel(
    constant PSFBakerUniforms& u [[buffer(0)]],
    device const uint* accumBuffer [[buffer(1)]],
    device float* normalizedBuffer [[buffer(2)]],
    uint groupId [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]])
{
    // Shared 49x49 ping-pong tiles (19.2 KB) + Gaussian weights + reduction scratch.
    threadgroup float tileA[PSF_CELL_PIXELS];
    threadgroup float tileB[PSF_CELL_PIXELS];
    threadgroup float reduceScratch[PSF_THREADGROUP_SIZE];
    threadgroup float gaussWeights[96];
    threadgroup int gaussRadius;
    uint cols = max(u.dimensions.y, 1u);
    uint rows = max(u.dimensions.z, 1u);
    uint cellIndex = groupId;
    if (cellIndex >= cols * rows) {
        return;
    }
    uint cellSize = u.dimensions.x;
    if (cellSize != PSF_CELL_SIZE) {
        return;
    }
    uint row = cellIndex / cols;
    uint col = cellIndex % cols;
    float h = u.cell.w >= 0.0f
        ? clamp(u.cell.w, 0.0f, 1.0f)
        : psfAtlasFieldForCell(row, col, rows, cols);
    float a = u.cell.x;
    float radiusPx = 0.5f * float(PSF_CELL_SIZE) - 1.0f;
    float glowEnvelope = psfGlowEnvelope(h, u.shapeE.w, u.shapeF.x, u.shapeF.y);
    float gEffRaw = u.shapeE.z * glowEnvelope * pow(max(a, 1e-6f), 0.70f);
    float gEff = clamp(gEffRaw, 0.0f, 0.9f);

    for (uint channel = 0u; channel < 3u; ++channel) {
        for (uint idx = tid; idx < PSF_CELL_PIXELS; idx += PSF_THREADGROUP_SIZE) {
            uint raw = accumBuffer[(cellIndex * PSF_CELL_PIXELS + idx) * 3u + channel];
            tileA[idx] = float(raw) / PSF_FIXED_SCALE;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        float total = 0.0f;
        if (gEffRaw > 1e-4f) {
            if (tid == 0u) {
                float sigmaPx = max(u.shapeF.z * radiusPx, 0.4f);
                int radius = int(floor(4.0f * sigmaPx + 0.5f));
                if (radius > 47) {
                    radius = 47;
                }
                gaussRadius = radius;
                float weightSum = 0.0f;
                for (int k = -radius; k <= radius; ++k) {
                    float kf = float(k);
                    float weight = exp(-0.5f * (kf * kf) / (sigmaPx * sigmaPx));
                    gaussWeights[k + radius] = weight;
                    weightSum += weight;
                }
                float invWeightSum = 1.0f / max(weightSum, 1e-12f);
                for (int index = 0; index <= 2 * radius; ++index) {
                    gaussWeights[index] *= invWeightSum;
                }
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            int radius = gaussRadius;

            // Horizontal Gaussian pass: tileA -> tileB (constant-zero outside cell).
            for (uint idx = tid; idx < PSF_CELL_PIXELS; idx += PSF_THREADGROUP_SIZE) {
                uint r = idx / PSF_CELL_SIZE;
                uint c = idx % PSF_CELL_SIZE;
                float sum = 0.0f;
                for (int k = -radius; k <= radius; ++k) {
                    int cc = int(c) + k;
                    if (cc >= 0 && cc < int(PSF_CELL_SIZE)) {
                        sum += gaussWeights[k + radius] * tileA[r * PSF_CELL_SIZE + uint(cc)];
                    }
                }
                tileB[idx] = sum;
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);

            // Vertical Gaussian pass: tileB -> tileA.
            for (uint idx = tid; idx < PSF_CELL_PIXELS; idx += PSF_THREADGROUP_SIZE) {
                uint r = idx / PSF_CELL_SIZE;
                uint c = idx % PSF_CELL_SIZE;
                float sum = 0.0f;
                for (int k = -radius; k <= radius; ++k) {
                    int rr = int(r) + k;
                    if (rr >= 0 && rr < int(PSF_CELL_SIZE)) {
                        sum += gaussWeights[k + radius] * tileB[uint(rr) * PSF_CELL_SIZE + c];
                    }
                }
                tileA[idx] = sum;
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);

            // Downward bilinear shift: output(r, c) = blurred(r - downPx, c).
            float downPx = u.shapeF.w * radiusPx;
            for (uint idx = tid; idx < PSF_CELL_PIXELS; idx += PSF_THREADGROUP_SIZE) {
                uint r = idx / PSF_CELL_SIZE;
                uint c = idx % PSF_CELL_SIZE;
                float sourceRow = float(r) - downPx;
                int r0 = int(floor(sourceRow));
                float fy = sourceRow - float(r0);
                float value = 0.0f;
                int row0 = r0;
                int row1 = r0 + 1;
                if (row0 >= 0 && row0 < int(PSF_CELL_SIZE)) {
                    value += (1.0f - fy) * tileA[uint(row0) * PSF_CELL_SIZE + c];
                }
                if (row1 >= 0 && row1 < int(PSF_CELL_SIZE)) {
                    value += fy * tileA[uint(row1) * PSF_CELL_SIZE + c];
                }
                tileB[idx] = value;
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);

            // Sum shifted glow.
            float localShiftedSum = 0.0f;
            for (uint idx = tid; idx < PSF_CELL_PIXELS; idx += PSF_THREADGROUP_SIZE) {
                localShiftedSum += tileB[idx];
            }
            reduceScratch[tid] = localShiftedSum;
            threadgroup_barrier(mem_flags::mem_threadgroup);
            for (uint stride = PSF_THREADGROUP_SIZE / 2u; stride > 0u; stride >>= 1u) {
                if (tid < stride) {
                    reduceScratch[tid] += reduceScratch[tid + stride];
                }
                threadgroup_barrier(mem_flags::mem_threadgroup);
            }
            float shiftedSum = reduceScratch[0];
            threadgroup_barrier(mem_flags::mem_threadgroup);

            // Blend base with normalized shifted glow and sum blended channel.
            float localTotal = 0.0f;
            for (uint idx = tid; idx < PSF_CELL_PIXELS; idx += PSF_THREADGROUP_SIZE) {
                uint raw = accumBuffer[(cellIndex * PSF_CELL_PIXELS + idx) * 3u + channel];
                float base = float(raw) / PSF_FIXED_SCALE;
                float shifted = shiftedSum > 1e-12f ? (tileB[idx] / shiftedSum) : tileB[idx];
                float blended = (1.0f - gEff) * base + gEff * shifted;
                tileA[idx] = blended;
                localTotal += blended;
            }
            reduceScratch[tid] = localTotal;
            threadgroup_barrier(mem_flags::mem_threadgroup);
            for (uint stride = PSF_THREADGROUP_SIZE / 2u; stride > 0u; stride >>= 1u) {
                if (tid < stride) {
                    reduceScratch[tid] += reduceScratch[tid + stride];
                }
                threadgroup_barrier(mem_flags::mem_threadgroup);
            }
            total = reduceScratch[0];
            threadgroup_barrier(mem_flags::mem_threadgroup);
        } else {
            float localTotal = 0.0f;
            for (uint idx = tid; idx < PSF_CELL_PIXELS; idx += PSF_THREADGROUP_SIZE) {
                localTotal += tileA[idx];
            }
            reduceScratch[tid] = localTotal;
            threadgroup_barrier(mem_flags::mem_threadgroup);
            for (uint stride = PSF_THREADGROUP_SIZE / 2u; stride > 0u; stride >>= 1u) {
                if (tid < stride) {
                    reduceScratch[tid] += reduceScratch[tid + stride];
                }
                threadgroup_barrier(mem_flags::mem_threadgroup);
            }
            total = reduceScratch[0];
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }

        // Normalize channel; degenerate zero-energy fallback is a unit center impulse.
        float invTotal = total > 1e-12f ? (1.0f / total) : 0.0f;
        for (uint idx = tid; idx < PSF_CELL_PIXELS; idx += PSF_THREADGROUP_SIZE) {
            float value = total > 1e-12f
                ? tileA[idx] * invTotal
                : (idx == (PSF_CELL_PIXELS / 2u) ? 1.0f : 0.0f);
            if (!isfinite(value)) {
                value = 0.0f;
            }
            normalizedBuffer[(cellIndex * PSF_CELL_PIXELS + idx) * 3u + channel] = value;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
}

// ---------------------------------------------------------------------------
// Kernel 4: pack normalized RGB into RGBA16Float atlas + peak-density alpha
// ---------------------------------------------------------------------------

kernel void psfPackAtlasKernel(
    constant PSFBakerUniforms& u [[buffer(0)]],
    device const float* normalizedBuffer [[buffer(1)]],
    texture2d<float, access::write> rawAtlas [[texture(0)]],
    uint groupId [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]])
{
    threadgroup float reduceScratch[PSF_THREADGROUP_SIZE];
    uint cols = max(u.dimensions.y, 1u);
    uint rows = max(u.dimensions.z, 1u);
    uint cellIndex = groupId;
    if (cellIndex >= cols * rows) {
        return;
    }
    if (u.dimensions.x != PSF_CELL_SIZE) {
        return;
    }
    float localMax = 0.0f;
    for (uint idx = tid; idx < PSF_CELL_PIXELS; idx += PSF_THREADGROUP_SIZE) {
        uint base = (cellIndex * PSF_CELL_PIXELS + idx) * 3u;
        float r = normalizedBuffer[base];
        float g = normalizedBuffer[base + 1u];
        float b = normalizedBuffer[base + 2u];
        localMax = max(localMax, max(r, max(g, b)));
    }
    reduceScratch[tid] = localMax;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = PSF_THREADGROUP_SIZE / 2u; stride > 0u; stride >>= 1u) {
        if (tid < stride) {
            reduceScratch[tid] = max(reduceScratch[tid], reduceScratch[tid + stride]);
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    float peak = max(reduceScratch[0], 0.0f);
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float radiusPx = 0.5f * float(PSF_CELL_SIZE) - 1.0f;
    float alpha = peak * radiusPx * radiusPx / PSF_PI;
    if (!isfinite(alpha)) {
        alpha = 0.0f;
    }
    uint row = cellIndex / cols;
    uint col = cellIndex % cols;
    uint atlasWidth = rawAtlas.get_width();
    uint atlasHeight = rawAtlas.get_height();
    for (uint idx = tid; idx < PSF_CELL_PIXELS; idx += PSF_THREADGROUP_SIZE) {
        uint py = idx / PSF_CELL_SIZE;
        uint px = idx % PSF_CELL_SIZE;
        uint gx = col * PSF_CELL_SIZE + px;
        uint gy = row * PSF_CELL_SIZE + py;
        if (gx >= atlasWidth || gy >= atlasHeight) {
            continue;
        }
        uint base = (cellIndex * PSF_CELL_PIXELS + idx) * 3u;
        float4 pixel = float4(
            normalizedBuffer[base],
            normalizedBuffer[base + 1u],
            normalizedBuffer[base + 2u],
            alpha
        );
        rawAtlas.write(pixel, uint2(gx, gy));
    }
}

// ---------------------------------------------------------------------------
// Kernel 5: post-RGBA16 quantization GPU energy correction (strict 1.0 ± 1e-4)
// ---------------------------------------------------------------------------

kernel void psfEnergyCorrectKernel(
    constant PSFBakerUniforms& u [[buffer(0)]],
    texture2d<float, access::read> rawAtlas [[texture(0)]],
    texture2d<float, access::write> finalAtlas [[texture(1)]],
    uint groupId [[threadgroup_position_in_grid]],
    uint tid [[thread_index_in_threadgroup]])
{
    threadgroup float reduceR[PSF_THREADGROUP_SIZE];
    threadgroup float reduceG[PSF_THREADGROUP_SIZE];
    threadgroup float reduceB[PSF_THREADGROUP_SIZE];
    uint cols = max(u.dimensions.y, 1u);
    uint rows = max(u.dimensions.z, 1u);
    uint cellIndex = groupId;
    if (cellIndex >= cols * rows) {
        return;
    }
    if (u.dimensions.x != PSF_CELL_SIZE) {
        return;
    }
    uint row = cellIndex / cols;
    uint col = cellIndex % cols;
    uint originX = col * PSF_CELL_SIZE;
    uint originY = row * PSF_CELL_SIZE;
    uint rawWidth = rawAtlas.get_width();
    uint rawHeight = rawAtlas.get_height();
    uint finalWidth = finalAtlas.get_width();
    uint finalHeight = finalAtlas.get_height();

    float sumR = 0.0f;
    float sumG = 0.0f;
    float sumB = 0.0f;
    for (uint idx = tid; idx < PSF_CELL_PIXELS; idx += PSF_THREADGROUP_SIZE) {
        uint px = idx % PSF_CELL_SIZE;
        uint py = idx / PSF_CELL_SIZE;
        uint gx = originX + px;
        uint gy = originY + py;
        if (gx >= rawWidth || gy >= rawHeight) {
            continue;
        }
        float4 p = rawAtlas.read(uint2(gx, gy));
        sumR += p.r;
        sumG += p.g;
        sumB += p.b;
    }

    reduceR[tid] = sumR;
    reduceG[tid] = sumG;
    reduceB[tid] = sumB;
    threadgroup_barrier(mem_flags::mem_threadgroup);
    for (uint stride = PSF_THREADGROUP_SIZE / 2u; stride > 0u; stride >>= 1u) {
        if (tid < stride) {
            reduceR[tid] += reduceR[tid + stride];
            reduceG[tid] += reduceG[tid + stride];
            reduceB[tid] += reduceB[tid + stride];
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    float totalR = reduceR[0];
    float totalG = reduceG[0];
    float totalB = reduceB[0];
    threadgroup_barrier(mem_flags::mem_threadgroup);

    float deltaR = 1.0f - totalR;
    float deltaG = 1.0f - totalG;
    float deltaB = 1.0f - totalB;
    bool finiteDeltas = isfinite(deltaR) && isfinite(deltaG) && isfinite(deltaB);

    // Absorb the tiny quantization residual into the center texel (peak or near-peak).
    uint centerIndex = (PSF_CELL_SIZE / 2u) * PSF_CELL_SIZE + (PSF_CELL_SIZE / 2u);
    for (uint idx = tid; idx < PSF_CELL_PIXELS; idx += PSF_THREADGROUP_SIZE) {
        uint px = idx % PSF_CELL_SIZE;
        uint py = idx / PSF_CELL_SIZE;
        uint rawX = originX + px;
        uint rawY = originY + py;
        if (rawX >= rawWidth || rawY >= rawHeight) {
            continue;
        }
        float4 p = rawAtlas.read(uint2(rawX, rawY));
        if (finiteDeltas && idx == centerIndex) {
            p.r = max(p.r + deltaR, 0.0f);
            p.g = max(p.g + deltaG, 0.0f);
            p.b = max(p.b + deltaB, 0.0f);
        }
        if (!isfinite(p.r) || !isfinite(p.g) || !isfinite(p.b)) {
            p = float4(0.0f, 0.0f, 0.0f, isfinite(p.a) ? p.a : 0.0f);
        }
        if (rawX < finalWidth && rawY < finalHeight) {
            finalAtlas.write(p, uint2(rawX, rawY));
        }
    }
}
