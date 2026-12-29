#include "OpticalCommon.h"

// ===========================================================================
// CineGlass Optical Guided Depth Upsampler (pre-Stage 6, before Signed CoC)
//
// Stage 9D-Fix depth hardening: strictly convex Joint Bilateral Upsampler
// (JBU) in disparity (1 / z) space with a foreground/background colour-affinity
// snap at steep cliffs.
//
//   1. `guidedDepthPrepareCoarseKernel` samples the full-resolution guide at
//      every coarse depth texel centre and stores its tone-encoded RGB
//      `c / (1 + c)` (HDR highlights can never dominate the range weight).
//   2. `guidedDepthUpsampleKernel` evaluates a 2x2 tent in **disparity**
//      space around each full-resolution pixel. Every candidate is weighted by
//      spatial tent x RGB colour affinity against the coarse texel's guide
//      colour. Weights are strictly non-negative and normalised, so the
//      output is a convex combination of local coarse disparities and can
//      NEVER overshoot the local coarse [min, max] bounds (no bright spikes or
//      luminance texture-copying). At steep cliffs (local disparity spread >
//      GUIDED_CLIFF_DISPARITY) the candidate closest in colour wins outright,
//      snapping the edge to the RGB boundary with zero intermediate "flying
//      pixel" ring depths.
//   3. The result is converted back to metric depth (`1 / disparity`) for
//      Stage 6. Disabled / zero strength keeps a plain bilinear disparity
//      baseline (still convex, never metric-depth blended).
//
// Uniform mapping (`GuidedDepthUniforms`, 64 B unchanged):
//   image   = (fullWidth, fullHeight, coarseWidth, coarseHeight)
//   params  = (radius(working px legacy), flags(bit0 enabled), workingWidth, workingHeight)
//   options = (eps legacy, sigmaRange(encoded RGB), strength, reserved)
//   extra   = (matteWidth, matteHeight, hasMatte(>0.5), reserved)   // Vision person alpha matte
// Texture bindings: guide(0), coarseDepth(1), coarseGuide(2), outDepth(3), personMatte(4).
// ===========================================================================

#define GUIDED_MIN_DEPTH_M 0.05f
#define GUIDED_MAX_DEPTH_M 100.0f
#define GUIDED_MIN_DISPARITY (1.0f / GUIDED_MAX_DEPTH_M)
#define GUIDED_MAX_DISPARITY (1.0f / GUIDED_MIN_DEPTH_M)
#define GUIDED_CLIFF_DISPARITY 0.35f

inline float guidedSanitizeDepth(float depth) {
    if (!isfinite(depth) || depth <= 0.0f) {
        return 4.0f;
    }
    return clamp(depth, GUIDED_MIN_DEPTH_M, GUIDED_MAX_DEPTH_M);
}

inline float guidedDepthToDisparity(float depth) {
    float safe = guidedSanitizeDepth(depth);
    return clamp(1.0f / safe, GUIDED_MIN_DISPARITY, GUIDED_MAX_DISPARITY);
}

inline float guidedDisparityToDepth(float disparity) {
    if (!isfinite(disparity) || disparity <= 0.0f) {
        return 4.0f;
    }
    float safe = clamp(disparity, GUIDED_MIN_DISPARITY, GUIDED_MAX_DISPARITY);
    return 1.0f / safe;
}

inline float3 guidedToneRGB(float3 color) {
    float3 c = color;
    if (!isfinite(c.x) || !isfinite(c.y) || !isfinite(c.z)) {
        c = float3(0.0f);
    }
    c = max(c, float3(0.0f));
    return c / (1.0f + c);
}

inline float3 guidedBilinearGuideRead(
    texture2d<float, access::read> guide,
    float x,
    float y,
    uint width,
    uint height
) {
    float cx = clamp(x, 0.0f, float(max(int(width) - 1, 0)));
    float cy = clamp(y, 0.0f, float(max(int(height) - 1, 0)));
    int x0 = int(floor(cx));
    int y0 = int(floor(cy));
    int x1 = min(x0 + 1, int(width) - 1);
    int y1 = min(y0 + 1, int(height) - 1);
    float fx = cx - float(x0);
    float fy = cy - float(y0);
    float3 v00 = guide.read(uint2(uint(x0), uint(y0))).rgb;
    float3 v10 = guide.read(uint2(uint(x1), uint(y0))).rgb;
    float3 v01 = guide.read(uint2(uint(x0), uint(y1))).rgb;
    float3 v11 = guide.read(uint2(uint(x1), uint(y1))).rgb;
    float3 top = mix(v00, v10, fx);
    float3 bottom = mix(v01, v11, fx);
    return mix(top, bottom, fy);
}

// ---------------------------------------------------------------------------
// 1. Coarse guide colour: tone-encoded RGB sampled at every coarse depth texel
// ---------------------------------------------------------------------------

kernel void guidedDepthPrepareCoarseKernel(
    texture2d<float, access::read> guide [[texture(0)]],
    constant GuidedDepthUniforms& u [[buffer(0)]],
    texture2d<float, access::write> coarseGuide [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint fullW = u.image.x;
    uint fullH = u.image.y;
    uint coarseW = u.image.z;
    uint coarseH = u.image.w;
    if (fullW == 0u || fullH == 0u || coarseW == 0u || coarseH == 0u ||
        gid.x >= coarseW || gid.y >= coarseH) {
        return;
    }
    float fx = (float(gid.x) + 0.5f) * float(fullW) / float(coarseW) - 0.5f;
    float fy = (float(gid.y) + 0.5f) * float(fullH) / float(coarseH) - 0.5f;
    float3 color = guidedBilinearGuideRead(guide, fx, fy, fullW, fullH);
    float3 tone = guidedToneRGB(color);
    coarseGuide.write(float4(tone, 1.0f), gid);
}

// ---------------------------------------------------------------------------
// 2. Full-resolution strictly convex JBU in disparity space + cliff snap
// ---------------------------------------------------------------------------

struct GuidedCandidate {
    float disparity;
    float spatialWeight;
    float3 coarseTone;
    bool valid;
};

inline GuidedCandidate guidedReadCandidate(
    texture2d<float, access::read> coarseDepth,
    texture2d<float, access::read> coarseGuide,
    int cx,
    int cy,
    uint coarseW,
    uint coarseH,
    float spatialWeight,
    bool useCoarseGuide
) {
    uint x = uint(clamp(cx, 0, int(coarseW) - 1));
    uint y = uint(clamp(cy, 0, int(coarseH) - 1));
    float depth = coarseDepth.read(uint2(x, y)).r;
    GuidedCandidate candidate;
    candidate.disparity = guidedDepthToDisparity(depth);
    candidate.spatialWeight = spatialWeight;
    candidate.coarseTone = useCoarseGuide ? coarseGuide.read(uint2(x, y)).rgb : float3(0.0f);
    candidate.valid = spatialWeight > 1e-6f && isfinite(candidate.disparity);
    return candidate;
}

inline float guidedReadMatte(
    texture2d<float, access::read> matte,
    float x,
    float y,
    uint width,
    uint height
) {
    float cx = clamp(x, 0.0f, float(max(int(width) - 1, 0)));
    float cy = clamp(y, 0.0f, float(max(int(height) - 1, 0)));
    int x0 = int(floor(cx));
    int y0 = int(floor(cy));
    int x1 = min(x0 + 1, int(width) - 1);
    int y1 = min(y0 + 1, int(height) - 1);
    float fx = cx - float(x0);
    float fy = cy - float(y0);
    float v00 = matte.read(uint2(uint(x0), uint(y0))).r;
    float v10 = matte.read(uint2(uint(x1), uint(y0))).r;
    float v01 = matte.read(uint2(uint(x0), uint(y1))).r;
    float v11 = matte.read(uint2(uint(x1), uint(y1))).r;
    float top = mix(v00, v10, fx);
    float bottom = mix(v01, v11, fx);
    return clamp(mix(top, bottom, fy), 0.0f, 1.0f);
}

inline bool guidedFaceCliff(float a, bool aValid, float b, bool bValid) {
    return aValid && bValid && fabs(a - b) > GUIDED_CLIFF_DISPARITY;
}

kernel void guidedDepthUpsampleKernel(
    texture2d<float, access::read> guide [[texture(0)]],
    texture2d<float, access::read> coarseDepth [[texture(1)]],
    texture2d<float, access::read> coarseGuide [[texture(2)]],
    texture2d<float, access::write> outDepth [[texture(3)]],
    texture2d<float, access::read> personMatte [[texture(4)]],
    constant GuidedDepthUniforms& u [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    uint fullW = u.image.x;
    uint fullH = u.image.y;
    uint coarseW = u.image.z;
    uint coarseH = u.image.w;
    if (fullW == 0u || fullH == 0u || gid.x >= fullW || gid.y >= fullH) {
        return;
    }
    if (coarseW == 0u || coarseH == 0u) {
        outDepth.write(float4(4.0f, 0.0f, 0.0f, 1.0f), gid);
        return;
    }

    float uCoord = (float(gid.x) + 0.5f) * float(coarseW) / float(fullW) - 0.5f;
    float vCoord = (float(gid.y) + 0.5f) * float(coarseH) / float(fullH) - 0.5f;
    float clampedU = clamp(uCoord, 0.0f, float(max(int(coarseW) - 1, 0)));
    float clampedV = clamp(vCoord, 0.0f, float(max(int(coarseH) - 1, 0)));
    int ix0 = int(floor(clampedU));
    int iy0 = int(floor(clampedV));
    int ix1 = min(ix0 + 1, int(coarseW) - 1);
    int iy1 = min(iy0 + 1, int(coarseH) - 1);
    float fx = clampedU - float(ix0);
    float fy = clampedV - float(iy0);

    float strength = clamp(u.options.z, 0.0f, 1.0f);
    bool enabled = ((u.params.y & 1u) != 0u) && strength > 1e-4f;
    float sigma = max(u.options.y, 0.02f);
    float invTwoSigma2 = 1.0f / max(2.0f * sigma * sigma, 1e-8f);

    uint matteW = uint(max(u.extra.x, 1.0f));
    uint matteH = uint(max(u.extra.y, 1.0f));
    bool hasMatte = u.extra.z > 0.5f;
    float matteAlpha = 0.5f;
    if (hasMatte) {
        float mx = (float(gid.x) + 0.5f) * float(matteW) / float(fullW) - 0.5f;
        float my = (float(gid.y) + 0.5f) * float(matteH) / float(fullH) - 0.5f;
        matteAlpha = guidedReadMatte(personMatte, mx, my, matteW, matteH);
    }

    float3 centerTone = guidedToneRGB(guide.read(gid).rgb);
    GuidedCandidate candidates[4];
    candidates[0] = guidedReadCandidate(coarseDepth, coarseGuide, ix0, iy0, coarseW, coarseH, (1.0f - fx) * (1.0f - fy), enabled);
    candidates[1] = guidedReadCandidate(coarseDepth, coarseGuide, ix1, iy0, coarseW, coarseH, fx * (1.0f - fy), enabled);
    candidates[2] = guidedReadCandidate(coarseDepth, coarseGuide, ix0, iy1, coarseW, coarseH, (1.0f - fx) * fy, enabled);
    candidates[3] = guidedReadCandidate(coarseDepth, coarseGuide, ix1, iy1, coarseW, coarseH, fx * fy, enabled);

    float localMin = GUIDED_MAX_DISPARITY;
    float localMax = GUIDED_MIN_DISPARITY;
    float baselineSum = 0.0f;
    float baselineWeight = 0.0f;
    float colorWeights[4] = {0.0f, 0.0f, 0.0f, 0.0f};
    for (int i = 0; i < 4; ++i) {
        GuidedCandidate c = candidates[i];
        if (!c.valid) {
            continue;
        }
        localMin = min(localMin, c.disparity);
        localMax = max(localMax, c.disparity);
        baselineSum += c.disparity * c.spatialWeight;
        baselineWeight += c.spatialWeight;
        if (enabled) {
            float3 diff = centerTone - c.coarseTone;
            colorWeights[i] = exp(-dot(diff, diff) * invTwoSigma2);
        }
    }

    if (baselineWeight <= 1e-8f) {
        outDepth.write(float4(guidedDisparityToDepth(guidedDepthToDisparity(coarseDepth.read(uint2(uint(clamp(ix0, 0, int(coarseW) - 1)), uint(clamp(iy0, 0, int(coarseH) - 1)))).r)), 0.0f, 0.0f, 1.0f), gid);
        return;
    }
    float baselineDisparity = clamp(baselineSum / baselineWeight, localMin, localMax);
    if (!enabled) {
        outDepth.write(float4(guidedDisparityToDepth(baselineDisparity), 0.0f, 0.0f, 1.0f), gid);
        return;
    }

    // Cliff analysis (Stage 9D-Fix-2): a cliff only exists when an *adjacent face* of the 2x2
    // coarse stencil jumps in disparity (pure diagonal spread never triggers a snap). The 2x2
    // tent stencil spans exactly one coarse texel on either side (+/-0.5 texels) of that face, so
    // gating snapping on a stencil face cliff confines it to the 1-coarse-texel boundary band.
    bool xCliff = guidedFaceCliff(candidates[0].disparity, candidates[0].valid, candidates[1].disparity, candidates[1].valid)
        || guidedFaceCliff(candidates[2].disparity, candidates[2].valid, candidates[3].disparity, candidates[3].valid);
    bool yCliff = guidedFaceCliff(candidates[0].disparity, candidates[0].valid, candidates[2].disparity, candidates[2].valid)
        || guidedFaceCliff(candidates[1].disparity, candidates[1].valid, candidates[3].disparity, candidates[3].valid);
    bool inBoundaryBand = xCliff || yCliff;
    bool steepCliff = inBoundaryBand && ((localMax - localMin) > GUIDED_CLIFF_DISPARITY);

    // Geometric side: the coarse texel whose centre is nearest this full-resolution pixel. This
    // is the ownership anchor inside the cliff band: colour affinity may only override it when the
    // evidence is decisive (geometric coarse tone mismatched AND best coarse tone matched), so
    // dark hair with matching coarse hair tone never collapses onto an adjacent dark background.
    int geometricIndex = (fy < 0.5f ? 0 : 2) + (fx < 0.5f ? 0 : 1);
    if (!candidates[geometricIndex].valid) {
        int dominantIndex = 0;
        float dominantSpatial = -1.0f;
        for (int i = 0; i < 4; ++i) {
            if (candidates[i].valid && candidates[i].spatialWeight > dominantSpatial) {
                dominantSpatial = candidates[i].spatialWeight;
                dominantIndex = i;
            }
        }
        geometricIndex = dominantIndex;
    }
    float geometricDisparity = candidates[geometricIndex].disparity;
    float geometricColorWeight = colorWeights[geometricIndex];

    float weightedSum = 0.0f;
    float weightedWeight = 0.0f;
    float bestAffinity = -1.0f;
    float bestDisparity = geometricDisparity;
    float bestColorWeight = 0.0f;
    int bestIndex = geometricIndex;
    float fgAffinity = -1.0f;
    float fgDisparity = geometricDisparity;
    int fgIndex = -1;
    float bgAffinity = -1.0f;
    float bgDisparity = geometricDisparity;
    int bgIndex = -1;
    float midpoint = 0.5f * (localMin + localMax);
    for (int i = 0; i < 4; ++i) {
        GuidedCandidate c = candidates[i];
        if (!c.valid) {
            continue;
        }
        float affinity = c.spatialWeight * colorWeights[i];
        weightedSum += c.disparity * affinity;
        weightedWeight += affinity;
        if (affinity > bestAffinity) {
            bestAffinity = affinity;
            bestDisparity = c.disparity;
            bestColorWeight = colorWeights[i];
            bestIndex = i;
        }
        if (c.disparity >= midpoint) {
            if (affinity > fgAffinity) {
                fgAffinity = affinity;
                fgDisparity = c.disparity;
                fgIndex = i;
            }
        } else if (affinity > bgAffinity) {
            bgAffinity = affinity;
            bgDisparity = c.disparity;
            bgIndex = i;
        }
    }

    float guidedDisparity = baselineDisparity;
    if (steepCliff) {
        // Continuous Vision person alpha matte along the outer hairline perimeter: the matte
        // directly owns the foreground/background side decision (alpha > 0.55 -> nearest side,
        // alpha < 0.45 -> farthest side), then colour affinity picks the best candidate *within*
        // that side. It can never select the far wall for a high-alpha hair pixel regardless of
        // coarse-guide colour pollution.
        bool matteForeground = hasMatte && matteAlpha > 0.55f && fgIndex >= 0;
        bool matteBackground = hasMatte && matteAlpha < 0.45f && bgIndex >= 0;
        if (matteForeground) {
            guidedDisparity = fgDisparity;
        } else if (matteBackground) {
            guidedDisparity = bgDisparity;
        } else {
            // No decisive matte: colour affinity may relocate the edge toward the RGB boundary,
            // but a DARK pixel may never be pulled FARTHER (foreground hair -> dark background
            // wall): dark-on-dark tone encoding saturates, so colour evidence is ambiguous and
            // the geometric side owns it.
            float centerToneLuma = dot(centerTone, float3(0.2126f, 0.7152f, 0.0722f));
            bool movesFarther = bestDisparity < geometricDisparity - 1e-5f;
            bool darkAmbiguity = centerToneLuma < 0.12f && movesFarther;
            bool colourDecisive = (geometricColorWeight < 0.25f) && (bestColorWeight > 0.50f) && !darkAmbiguity;
            if (bestIndex == geometricIndex || colourDecisive) {
                guidedDisparity = bestDisparity;
            } else {
                guidedDisparity = geometricDisparity;
            }
        }
    } else if (weightedWeight > 1e-8f) {
        guidedDisparity = weightedSum / weightedWeight;
    }
    guidedDisparity = clamp(guidedDisparity, localMin, localMax);
    float finalDisparity = clamp(
        mix(baselineDisparity, guidedDisparity, strength),
        localMin,
        localMax
    );
    float depth = guidedDisparityToDepth(finalDisparity);
    if (!isfinite(depth) || depth <= 0.0f) {
        depth = guidedDisparityToDepth(baselineDisparity);
    }
    outDepth.write(float4(depth, 0.0f, 0.0f, 1.0f), gid);
}
