#include <metal_stdlib>
using namespace metal;

// ===========================================================================
// CineGlass Stage 9B - Surface & Stop patent-lens 3D skew-ray PSF baker.
//
// Real 3D sequential ray tracing through every spherical / conic / aspheric
// surface of a patent prescription (Newton-Raphson intersection + 3D vector
// Snell refraction, Fraunhofer C/d/F dispersion from (nd, vd)), clipping at
// the iris stop AND every surface's mechanical semiDiameterMm, 32x32
// stratified pupil bundles per (field 0..12, defocus 0..7, sign, RGB),
// splatted centered on the green chief ray into 637x392 rgba16Float atlases.
//
// Kernels:
//   patentRayTraceKernel      - one thread per (channel, field, defocus)
//                               bundle; 32x32 skew rays + local 49x49 splat.
//   patentPackKernel          - averages 8 defocus bundles -> atlas cell.
//   patentResidualKernel      - per (cell, channel) half-float energy sum.
//   patentCenterPatchKernel   - adds (1 - sum) residual at the cell center.
//   patentFieldStatsKernel    - relative illumination + radial distortion.
// ===========================================================================

#define PATENT_CELL_SIZE 49u
#define PATENT_CELL_PIXELS 2401u

struct PatentSurfaceGPU {
    float4 geometry;   // x=radiusMM (0 plano), y=thicknessMM, z=semiDiameterMM, w=nd
    float4 shape;      // x=conicK, y=vd, z=isStop(0/1), w=asphereFlag
    float4 asphereA;   // x=a4, y=a6, z=a8, w=a10
    float4 asphereB;   // x=a12, y=a14, z=a16, w=reserved
};

struct PatentRayBakeUniforms {
    float4 camera;      // x=eflMM, y=bfdMM, z=entrancePupilOffsetMM, w=entrancePupilRadiusMM
    float4 field;       // x=formatHalfDiagonalMM, y=stopRadiusMM, z=anamorphicOval, w=defocusMaxMM
    float4 character;   // x=fringingScale, y=vignette, z=character01, w=lastVertexZMM
    float4 grid;        // x=rayGridN, y=fieldCount, z=defocusCount, w=cellSize
    float4 atlas;       // x=atlasCols, y=atlasRows, z=signNum (-1 front, +1 rear), w=mmPerAtlasPixel
    float4 wavelengths; // x=lambdaR(656.3), y=lambdaG(587.6), z=lambdaB(486.1), w=reserved
    uint4 counts;       // x=surfaceCount, y=stopIndex, z=atlasWidth, w=atlasHeight
    uint4 extras;       // x=channelCount(3), y=reserved, z=reserved, w=reserved
};

// ---------------------------------------------------------------------------
// Dispersion: Fraunhofer C/d/F index from (nd, vd) with Abbe-Cauchy model
// ---------------------------------------------------------------------------
inline float patentGlassIndex(float nd, float vd, float wavelengthNm, float fringingScale) {
    if (nd <= 1.0001f) {
        return 1.0f;
    }
    if (vd <= 1.0f) {
        return nd;
    }
    float lambdaUm = wavelengthNm * 0.001f;
    float cInv = 1.0f / (0.6563f * 0.6563f);
    float dInv = 1.0f / (0.5876f * 0.5876f);
    float fInv = 1.0f / (0.4861f * 0.4861f);
    float phi = (1.0f / (lambdaUm * lambdaUm) - dInv) / (fInv - cInv);
    float nFminusC = (nd - 1.0f) / vd;
    return nd + nFminusC * phi * fringingScale;
}

// ---------------------------------------------------------------------------
// Aspheric sag and its radial derivative
// ---------------------------------------------------------------------------
inline float patentSag(float r2, float invR, float K, float4 aspA, float4 aspB) {
    float sag = 0.0f;
    if (abs(invR) > 1e-9f) {
        float c2r2 = invR * invR * r2;
        float q = max(1.0f - (1.0f + K) * c2r2, 1e-8f);
        sag += invR * r2 / max(1.0f + sqrt(q), 1e-6f);
    }
    float r4 = r2 * r2;
    float r6 = r4 * r2;
    float r8 = r4 * r4;
    float r10 = r8 * r2;
    sag += aspA.x * r4 + aspA.y * r6 + aspA.z * r8 + aspA.w * r10;
    sag += aspB.x * r8 * r4 + aspB.y * r10 * r4 + aspB.z * r8 * r8;
    return sag;
}

inline float patentSagDerivative(float r, float invR, float K, float4 aspA, float4 aspB) {
    float ds = 0.0f;
    float r2 = r * r;
    if (abs(invR) > 1e-9f && r > 1e-7f) {
        float q = max(1.0f - (1.0f + K) * invR * invR * r2, 1e-8f);
        ds += invR * r / sqrt(q);
    }
    float r3 = r2 * r;
    float r5 = r3 * r2;
    float r7 = r5 * r2;
    float r9 = r7 * r2;
    ds += 4.0f * aspA.x * r3 + 6.0f * aspA.y * r5 + 8.0f * aspA.z * r7 + 10.0f * aspA.w * r9;
    ds += 12.0f * aspB.x * r9 * r2 + 14.0f * aspB.y * r9 * r2 * r2 + 16.0f * aspB.z * r9 * r2 * r2 * r2;
    return ds;
}

// ---------------------------------------------------------------------------
// Trace one 3D skew ray through the full prescription.
// Returns the exit point, exit direction, final index and success flag by value.
// ---------------------------------------------------------------------------
struct PatentTraceResult {
    float3 origin;
    float3 direction;
    float index;
    bool ok;
};

inline PatentTraceResult patentTraceRay(
    float3 p,
    float3 d,
    device const PatentSurfaceGPU* surfaces,
    uint surfaceCount,
    float wavelengthNm,
    float fringingScale,
    float stopRadius
) {
    float nCur = 1.0f;
    float zVertex = 0.0f;
    float3 dir = normalize(d);
    for (uint s = 0; s < surfaceCount; ++s) {
        PatentSurfaceGPU surf = surfaces[s];
        float radius = surf.geometry.x;
        float invR = abs(radius) > 1e-9f ? 1.0f / radius : 0.0f;
        float K = surf.shape.x;
        bool isStop = surf.shape.z > 0.5f;
        if (dir.z <= 1e-5f) {
            return PatentTraceResult{p, dir, nCur, false};
        }
        // Newton-Raphson intersection with the sag surface (3 refinement steps + guard).
        float t = (zVertex - p.z) / max(dir.z, 1e-5f);
        for (int iter = 0; iter < 4; ++iter) {
            float3 q = p + dir * t;
            float r2 = q.x * q.x + q.y * q.y;
            float r = sqrt(max(r2, 0.0f));
            float sag = patentSag(r2, invR, K, surf.asphereA, surf.asphereB);
            float ds = patentSagDerivative(r, invR, K, surf.asphereA, surf.asphereB);
            float f = q.z - zVertex - sag;
            float df = dir.z - (r > 1e-7f ? ds * (q.x * dir.x + q.y * dir.y) / r : 0.0f);
            if (abs(df) < 1e-8f) {
                break;
            }
            float dt = f / df;
            t -= dt;
            if (abs(dt) < 1e-8f) {
                break;
            }
        }
        float3 hit = p + dir * t;
        float r2h = hit.x * hit.x + hit.y * hit.y;
        float r = sqrt(max(r2h, 0.0f));
        // Mechanical clear-aperture clip.
        if (surf.geometry.z > 1e-4f && r > surf.geometry.z) {
            return PatentTraceResult{p, dir, nCur, false};
        }
        if (isStop) {
            // Iris stop: hard clip at r_stop(apertureN); flat plane in air (no refraction).
            if (r > stopRadius) {
                return PatentTraceResult{p, dir, nCur, false};
            }
            zVertex += surf.geometry.y;
            p = hit;
            continue;
        }
        float nNext = (surf.geometry.w > 1.0001f)
            ? patentGlassIndex(surf.geometry.w, surf.shape.y, wavelengthNm, fringingScale)
            : 1.0f;
        float ds = patentSagDerivative(r, invR, K, surf.asphereA, surf.asphereB);
        float3 normal = float3(0.0f, 0.0f, 1.0f);
        if (r > 1e-7f) {
            normal = normalize(float3(-ds * hit.x / r, -ds * hit.y / r, 1.0f));
        }
        if (dot(normal, dir) > 0.0f) {
            normal = -normal;
        }
        // 3D vector Snell's law.
        float eta = nCur / max(nNext, 1e-6f);
        float cosI = -dot(normal, dir);
        float sin2T = eta * eta * max(1.0f - cosI * cosI, 0.0f);
        if (sin2T > 1.0f) {
            return PatentTraceResult{p, dir, nCur, false};
        }
        float cosT = sqrt(max(1.0f - sin2T, 0.0f));
        dir = normalize(eta * dir + (eta * cosI - cosT) * normal);
        nCur = nNext;
        p = hit;
        zVertex += surf.geometry.y;
    }
    return PatentTraceResult{p, dir, nCur, true};
}

// ---------------------------------------------------------------------------
// Bundle kernel: 32x32 stratified skew rays per (channel, field, defocus)
// ---------------------------------------------------------------------------
kernel void patentRayTraceKernel(
    device const PatentSurfaceGPU* surfaces [[buffer(0)]],
    constant PatentRayBakeUniforms& u       [[buffer(1)]],
    device float* bundleBuffer              [[buffer(2)]],
    device float* validBuffer               [[buffer(3)]],
    device float* chiefBuffer               [[buffer(4)]],
    uint gid                                [[thread_position_in_grid]]
) {
    uint channelCount = 3u;
    uint fieldCount = uint(u.grid.y);
    uint defocusCount = max(uint(u.grid.z), 1u);
    uint gridN = max(uint(u.grid.x), 1u);
    uint total = channelCount * fieldCount * defocusCount;
    if (gid >= total) {
        return;
    }
    uint channel = gid / (fieldCount * defocusCount);
    uint rem = gid % (fieldCount * defocusCount);
    uint fieldIndex = rem / defocusCount;
    uint defocusIndex = rem % defocusCount;

    float lambda = channel == 0u ? u.wavelengths.x : (channel == 1u ? u.wavelengths.y : u.wavelengths.z);
    float fringing = max(u.character.x, 0.05f);
    float fieldFraction = fieldCount > 1u ? float(fieldIndex) / float(fieldCount - 1u) : 0.0f;
    float theta = atan2(fieldFraction * u.field.x, max(u.camera.x, 1e-4f));
    float tanTheta = tan(theta);
    float3 dirField = float3(sin(theta), 0.0f, cos(theta));
    // Entrance pupil plane (z = z_EP, virtual image of the iris): parallel object-space rays
    // are launched at the first-surface plane z = 0 shifted so they pass through their pupil
    // coordinate at z_EP: x(z=0) = x_pupil - tan(theta) * z_EP.
    float zEP = u.camera.z;
    float stopRadius = max(u.field.y, 1e-5f);
    uint surfaceCount = u.counts.x;

    // Green chief ray -> splat center reference (traced by every bundle, no inter-thread race).
    float3 chiefStart = float3(-tanTheta * zEP, 0.0f, 0.0f);
    PatentTraceResult chiefTrace = patentTraceRay(chiefStart, dirField, surfaces, surfaceCount, u.wavelengths.y, fringing, stopRadius);
    float3 chiefP = chiefTrace.ok ? chiefTrace.origin : (chiefStart + dirField * u.character.w);
    float3 chiefD = chiefTrace.ok ? chiefTrace.direction : dirField;
    float sensorZ = u.character.w + u.camera.y
        + u.atlas.z * (float(defocusIndex) + 1.0f) / float(defocusCount) * u.field.w;
    float chiefT = (sensorZ - chiefP.z) / max(chiefD.z, 1e-5f);
    float3 chiefHit = chiefP + chiefD * chiefT;
    if (channel == 1u && defocusIndex == 0u) {
        chiefBuffer[fieldIndex] = chiefHit.x;
    }

    thread float accum[PATENT_CELL_PIXELS];
    for (uint k = 0; k < PATENT_CELL_PIXELS; ++k) {
        accum[k] = 0.0f;
    }

    float invGrid = 1.0f / float(gridN);
    float radius = u.camera.w;
    float oval = max(u.field.z, 1.0f);
    float mmPerPx = max(u.atlas.w, 1e-6f);
    float lastCoord = float(PATENT_CELL_SIZE - 1u);
    float centerCoord = 0.5f * lastCoord;
    uint validCount = 0u;

    for (uint j = 0; j < gridN; ++j) {
        for (uint i = 0; i < gridN; ++i) {
            float sx = ((float(i) + 0.5f) * invGrid) * 2.0f - 1.0f;
            float sy = ((float(j) + 0.5f) * invGrid) * 2.0f - 1.0f;
            // Anamorphic oval: horizontal pupil squeeze -> vertical bokeh ellipse.
            float pupilX = sx * radius / oval;
            float pupilY = sy * radius;
            float3 start = float3(pupilX - tanTheta * zEP, pupilY, 0.0f);
            PatentTraceResult sample = patentTraceRay(start, dirField, surfaces, surfaceCount, lambda, fringing, stopRadius);
            if (!sample.ok) {
                continue;
            }
            float3 o = sample.origin;
            float3 dRay = sample.direction;
            float tSensor = (sensorZ - o.z) / max(dRay.z, 1e-5f);
            if (tSensor <= 0.0f) {
                continue;
            }
            float3 hit = o + dRay * tSensor;
            validCount += 1u;
            float px = centerCoord + (hit.x - chiefHit.x) / mmPerPx;
            float py = centerCoord + (hit.y - chiefHit.y) / mmPerPx;
            if (px < 0.0f || py < 0.0f || px > lastCoord || py > lastCoord) {
                continue;
            }
            uint x0 = uint(floor(px));
            uint y0 = uint(floor(py));
            uint x1 = min(x0 + 1u, PATENT_CELL_SIZE - 1u);
            uint y1 = min(y0 + 1u, PATENT_CELL_SIZE - 1u);
            float fx = px - float(x0);
            float fy = py - float(y0);
            accum[y0 * PATENT_CELL_SIZE + x0] += (1.0f - fx) * (1.0f - fy);
            accum[y0 * PATENT_CELL_SIZE + x1] += fx * (1.0f - fy);
            accum[y1 * PATENT_CELL_SIZE + x0] += (1.0f - fx) * fy;
            accum[y1 * PATENT_CELL_SIZE + x1] += fx * fy;
        }
    }

    validBuffer[gid] = float(validCount) / float(gridN * gridN);
    float sum = 0.0f;
    for (uint k = 0; k < PATENT_CELL_PIXELS; ++k) {
        sum += accum[k];
    }
    uint base = gid * PATENT_CELL_PIXELS;
    if (sum > 1e-12f && isfinite(sum)) {
        float invSum = 1.0f / sum;
        for (uint k = 0; k < PATENT_CELL_PIXELS; ++k) {
            bundleBuffer[base + k] = accum[k] * invSum;
        }
    } else {
        for (uint k = 0; k < PATENT_CELL_PIXELS; ++k) {
            bundleBuffer[base + k] = 0.0f;
        }
        bundleBuffer[base + (PATENT_CELL_SIZE / 2u) * PATENT_CELL_SIZE + (PATENT_CELL_SIZE / 2u)] = 1.0f;
    }
}

// ---------------------------------------------------------------------------
// Pack: average the 8 defocus bundles of each field column into every atlas row
// ---------------------------------------------------------------------------
kernel void patentPackKernel(
    device const float* bundleBuffer     [[buffer(0)]],
    constant PatentRayBakeUniforms& u    [[buffer(1)]],
    texture2d<float, access::write> atlasTex [[texture(0)]],
    uint2 gid                            [[thread_position_in_grid]]
) {
    uint cols = uint(u.atlas.x);
    uint rows = uint(u.atlas.y);
    uint width = cols * PATENT_CELL_SIZE;
    uint height = rows * PATENT_CELL_SIZE;
    if (gid.x >= width || gid.y >= height) {
        return;
    }
    uint col = gid.x / PATENT_CELL_SIZE;
    uint row = gid.y / PATENT_CELL_SIZE;
    uint cx = gid.x % PATENT_CELL_SIZE;
    uint cy = gid.y % PATENT_CELL_SIZE;
    (void)row;
    uint fieldCount = uint(u.grid.y);
    uint defocusCount = max(uint(u.grid.z), 1u);
    uint pix = cy * PATENT_CELL_SIZE + cx;
    float3 result = float3(0.0f);
    for (uint c = 0; c < 3u; ++c) {
        float acc = 0.0f;
        for (uint d = 0; d < defocusCount; ++d) {
            uint bundle = (c * fieldCount + col) * defocusCount + d;
            acc += bundleBuffer[bundle * PATENT_CELL_PIXELS + pix];
        }
        result[c] = acc / float(defocusCount);
    }
    atlasTex.write(float4(max(result, float3(0.0f)), 1.0f), gid);
}

// ---------------------------------------------------------------------------
// Post-quantization energy audit: sum the half-float cell per channel
// ---------------------------------------------------------------------------
kernel void patentResidualKernel(
    texture2d<float, access::read> atlasTex [[texture(0)]],
    constant PatentRayBakeUniforms& u       [[buffer(0)]],
    device float* residualBuffer            [[buffer(1)]],
    uint gid                                [[thread_position_in_grid]]
) {
    uint cols = uint(u.atlas.x);
    uint rows = uint(u.atlas.y);
    uint cellCount = cols * rows;
    if (gid >= cellCount * 3u) {
        return;
    }
    uint cell = gid / 3u;
    uint channel = gid % 3u;
    uint col = cell % cols;
    uint row = cell / cols;
    float sum = 0.0f;
    for (uint y = 0; y < PATENT_CELL_SIZE; ++y) {
        for (uint x = 0; x < PATENT_CELL_SIZE; ++x) {
            float4 raw = atlasTex.read(uint2(col * PATENT_CELL_SIZE + x, row * PATENT_CELL_SIZE + y));
            half4 quantized = half4(raw);
            float value = channel == 0u ? float(quantized.x) : (channel == 1u ? float(quantized.y) : float(quantized.z));
            sum += value;
        }
    }
    residualBuffer[gid] = 1.0f - sum;
}

// ---------------------------------------------------------------------------
// Add the half-float residual to each cell center (one thread per cell)
// ---------------------------------------------------------------------------
kernel void patentCenterPatchKernel(
    texture2d<float, access::read> atlasRead   [[texture(0)]],
    texture2d<float, access::write> atlasWrite [[texture(1)]],
    constant PatentRayBakeUniforms& u          [[buffer(0)]],
    device const float* residualBuffer         [[buffer(1)]],
    uint gid                                   [[thread_position_in_grid]]
) {
    uint cols = uint(u.atlas.x);
    uint rows = uint(u.atlas.y);
    uint cellCount = cols * rows;
    if (gid >= cellCount) {
        return;
    }
    uint col = gid % cols;
    uint row = gid / cols;
    uint2 pos = uint2(col * PATENT_CELL_SIZE + PATENT_CELL_SIZE / 2u,
                      row * PATENT_CELL_SIZE + PATENT_CELL_SIZE / 2u);
    float4 centerVal = atlasRead.read(pos);
    float r = centerVal.x + residualBuffer[gid * 3u + 0u];
    float g = centerVal.y + residualBuffer[gid * 3u + 1u];
    float b = centerVal.z + residualBuffer[gid * 3u + 2u];
    // Never let the correction drive a channel negative; the residual is order 1e-4.
    float3 patched = float3(max(r, 0.0f), max(g, 0.0f), max(b, 0.0f));
    atlasWrite.write(float4(patched, 1.0f), pos);
}

// ---------------------------------------------------------------------------
// Per-field diagnostics: relative illumination + radial distortion (%)
// ---------------------------------------------------------------------------
kernel void patentFieldStatsKernel(
    device const float* validBuffer      [[buffer(0)]],
    device const float* chiefBuffer      [[buffer(1)]],
    constant PatentRayBakeUniforms& u    [[buffer(2)]],
    device float4* fieldStats            [[buffer(3)]],
    uint gid                             [[thread_position_in_grid]]
) {
    uint fieldCount = uint(u.grid.y);
    uint defocusCount = max(uint(u.grid.z), 1u);
    if (gid >= fieldCount) {
        return;
    }
    float sum = 0.0f;
    uint count = 0u;
    for (uint c = 0; c < 3u; ++c) {
        for (uint d = 0; d < defocusCount; ++d) {
            uint idx = (c * fieldCount + gid) * defocusCount + d;
            sum += validBuffer[idx];
            count += 1u;
        }
    }
    float relativeIllumination = sum / float(max(count, 1u));
    float fieldFraction = fieldCount > 1u ? float(gid) / float(fieldCount - 1u) : 0.0f;
    float theta = atan2(fieldFraction * u.field.x, max(u.camera.x, 1e-4f));
    float paraxialH = u.camera.x * tan(theta);
    float chiefH = chiefBuffer[gid];
    float distortion = 0.0f;
    if (gid > 0u && abs(paraxialH) > 1e-6f) {
        distortion = (chiefH - paraxialH) / paraxialH * 100.0f;
    }
    fieldStats[gid] = float4(relativeIllumination, chiefH, paraxialH, distortion);
}
