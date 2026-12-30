// The glow, the film curve and the last pass of a picture that is made of light. See
// HDRFinish.swift for when to use it, and "The finish" in Shared.h for the curve.

#include "MildRed.h"
#include "Shared.h"

// Mirrored by HDRFinish.Look.
struct HDRLook {
    float exposure;
    float bloom;     // for one of its sizes
    float vignette;
    float mildness;  // how strict mildRed is
};

// Half the size, through a tent that is wide enough for a bright pixel to glow the same wherever
// it lies between two of these. What is far too bright is cut, or a single pixel of it would
// flicker as a large spot.
fragment float4 hdrShrinkFragment(FSQuadOut in [[stage_in]], texture2d<float> from [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 texel = 1.4 / float2(from.get_width(), from.get_height());
    float3 light = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float3 here = from.sample(smooth, uv + texel * float2(x, y)).rgb;
            light += min(here, 24.0) * float((2 - abs(x)) * (2 - abs(y)));
        }
    }
    return float4(light / 16.0, 1.0);
}

// Twice the size, onto what is there.
fragment float4 hdrWidenFragment(FSQuadOut in [[stage_in]], texture2d<float> from [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 texel = 1.0 / float2(from.get_width(), from.get_height());
    float3 light = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            light += from.sample(smooth, uv + texel * float2(x, y)).rgb * float((2 - abs(x)) * (2 - abs(y)));
        }
    }
    return float4(light / 16.0, 1.0);
}

fragment float4 hdrFinishFragment(FSQuadOut in [[stage_in]],
                                  constant HDRLook& look [[buffer(0)]],
                                  texture2d<float> scene [[texture(0)]],
                                  texture2d<float> glow [[texture(1)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float3 light = scene.sample(smooth, uv).rgb + glow.sample(smooth, uv).rgb * look.bloom;
    float2 fromMiddle = uv - 0.5;
    light *= look.exposure * (1.0 - 2.0 * look.vignette * dot(fromMiddle, fromMiddle));
    float3 film = filmed(light);
    float3 color = encoded(film);
    half3 red = half3(color);
    color += float3(mildRed(red, half3(light), half(look.mildness)) - red);
    return float4(color + dithered(in.position.xy), 1.0);
}
