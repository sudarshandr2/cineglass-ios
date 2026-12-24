#include "FilmCommon.h"

// ===========================================================================
// Film V2 — Steps 4 & 5: CAT16 chromatic adaptation + sensor clip
// neutralization, then virtual exposure + smooth rational clip extension.
//
//   Step 4a: out = M_cat16 * rgb            (rows computed in Swift in fp64
//                                            from the same constants/math as
//                                            ref_film_v2.cat16_matrix)
//   Step 4b: neutralize_sensor_clip()
//   Step 5 : E = neutralized * 2^dEV, then extend_sensor_clip() rational
//            highlight shoulder.
// ===========================================================================

kernel void cat16Kernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant CAT16Params& params [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
        return;
    }
    float3 rgb = input.read(gid).rgb;
    float3 adapted = filmMulRows(params.row0, params.row1, params.row2, rgb);
    output.write(float4(adapted, 1.0f), gid);
}

kernel void sensorNeutralizeKernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant FilmUniforms& uniforms [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
        return;
    }
    float3 rgb = input.read(gid).rgb;
    float clipLevel = uniforms.sensor.x;
    float strength = uniforms.sensor.y;

    float m = filmMax3(rgb);
    float excess = max(m - clipLevel, 0.0f);
    float amount = clamp(excess / max(clipLevel, 1e-6f), 0.0f, 1.0f) * strength;
    float3 neutralized = rgb + (float3(m) - rgb) * amount;
    output.write(float4(neutralized, 1.0f), gid);
}

kernel void virtualExposureKernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant FilmUniforms& uniforms [[buffer(0)]],
    uint2 gid [[thread_position_in_grid]])
{
    if (gid.x >= output.get_width() || gid.y >= output.get_height()) {
        return;
    }
    float3 rgb = max(input.read(gid).rgb, float3(0.0f));
    float scale = exp2(uniforms.sensor.w);
    float clipLevel = uniforms.sensor.x;
    float headroom = max(uniforms.sensor.z, 1e-6f);

    float3 exposed = rgb * scale;
    float3 x = max(exposed, float3(0.0f));
    float3 extended = float3(
        filmExtendSensorClip(x.r, clipLevel, headroom),
        filmExtendSensorClip(x.g, clipLevel, headroom),
        filmExtendSensorClip(x.b, clipLevel, headroom)
    );
    output.write(float4(extended, 1.0f), gid);
}
