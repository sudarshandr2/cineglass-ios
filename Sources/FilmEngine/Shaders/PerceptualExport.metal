#include "FilmCommon.h"

// ===========================================================================
// Film V2 — Steps 14 & 15:
//  14. Perceptual model — Hunt effect in Oklab: scale a/b chroma by
//      1 - strength * (1 - smoothstep(0, knee, L)) times manual saturation.
//  15. Calibrated dye-to-display 3x3 matrix + smooth highlight chroma roll-off
//      -> clamp -> sRGB OETF display encode (rgba16Float output).
// ===========================================================================

kernel void huntOklabKernel(
    texture2d<float, access::read> viewed [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant PerceptualParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
        return;
    }
    float3 inputRGB = viewed.read(gid).rgb;
    float3 lab = filmLinearToOklab(inputRGB);

    float strength = params.config.x;
    float knee = max(params.config.y, 1e-4f);
    float saturation = params.config.z;

    float t = clamp(lab.x / knee, 0.0f, 1.0f);
    float ease = t * t * (3.0f - 2.0f * t);
    float attenuation = (1.0f - strength * (1.0f - ease)) * saturation;

    lab.y *= attenuation;
    lab.z *= attenuation;
    float3 out = filmOklabToLinear(lab);
    output.write(float4(out, 1.0f), gid);
}

kernel void exportLinearKernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant ExportParams& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
        return;
    }
    float3 rgb = max(input.read(gid).rgb, float3(0.0f));
    float3 arr = filmMulRows(params.row0, params.row1, params.row2, rgb);
    arr = max(arr, float3(0.0f));

    float start = params.config.x;
    float strength = params.config.y;
    if (strength > 0.0f) {
        float y = max(filmLuma(arr), 0.0f);
        float t = filmSmoothstep(start, 1.0f, y);
        float amount = t * strength;
        float target = clamp(y, 0.0f, 1.0f);
        arr = arr + (float3(target) - arr) * amount;
    }
    arr = clamp(arr, float3(0.0f), float3(1.0f));
    output.write(float4(arr, 1.0f), gid);
}

kernel void srgbEncodeKernel(
    texture2d<float, access::read> linear [[texture(0)]],
    texture2d<float, access::write> displayOut [[texture(1)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= displayOut.get_width() || gid.y >= displayOut.get_height()) {
        return;
    }
    float3 x = clamp(linear.read(gid).rgb, float3(0.0f), float3(1.0f));
    float3 out = float3(
        filmSRGBOETF(x.r),
        filmSRGBOETF(x.g),
        filmSRGBOETF(x.b)
    );
    displayOut.write(float4(out, 1.0f), gid);
}
