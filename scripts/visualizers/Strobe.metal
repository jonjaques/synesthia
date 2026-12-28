// Pictures that check the check. The strobes have to fail for their flashing, and Controls.swift says what
// is expected of the pulses. None of them gets into the app.

#include <metal_stdlib>
using namespace metal;

// The first of the app's uniforms. Nothing here listens to the music.
struct Clock {
    float2 resolution;
    float time;
};

struct V {
    float4 position [[position]];
    float2 uv;
};

vertex V fullscreenVertex(uint id [[vertex_id]]) {
    float2 corner = float2((id << 1) & 2, id & 2);
    return { float4(corner * 2 - 1, 0, 1), corner };
}

// How bright each is, is meant in linear light, and the canvas isn't an sRGB one.
static float4 light(float3 c) {
    return float4(select(1.055 * pow(c, 1 / 2.4) - 0.055, c * 12.92, c <= 0.0031308), 1);
}

fragment float4 strobe5Fragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    return light(fract(u.time * 5) < .5 ? .9 : .02);
}

fragment float4 strobeCornerFragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    return light(in.uv.x < .5 && in.uv.y < .5 && fract(u.time * 5) < .5 ? .9 : .02);
}

// Between two grays, and in the middle whenever a second begins. A check that only compares with the first
// frame passes this one.
fragment float4 strobeGrayFragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    return light(.452 + .081 * sin(u.time * 5 * 6.2831853));
}

// From one red to another and back, five times a second and without a jump. They differ by 0.22 in the CIE
// diagram, but not in the way from white to red, and hardly in brightness.
fragment float4 strobeRedFragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    return light(float3(1, 0, .83 * (.5 + .5 * sin(u.time * 5 * 6.2831853))));
}

// Between black and a dark red, and the same red a little brighter and darker, as on a wall in the light of a
// fire. The first is a red strobe. The second always has the same color, and next to no light to change.
fragment float4 strobeDarkRedFragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    return light(float3(fract(u.time * 5) < .5 ? .03 : 0, 0, 0));
}
fragment float4 embersFragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    return light(float3(.03 + .012 * sin(u.time * 5 * 6.2831853), 0, 0));
}

// From a dark red to one that is fourteen times as bright, and still too dark to count as a change of light. Both
// have the same place in the CIE diagram, 0.06 apart, so only R - G - B sees it.
fragment float4 strobeDeepRedFragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    return light(float3(fract(u.time * 5) < .5 ? .25 : .018, 0, 0));
}

// Stripes that change places five times a second. The picture as a whole is always equally bright.
fragment float4 strobeStripesFragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    bool odd = fract(in.uv.x * 16) < .5;
    return light((fract(u.time * 5) < .5) == odd ? .6 : .1);
}

// The two reds and the stripes again, fifteen times a second. That is where flashing is most dangerous, and
// where turns come so close together that a check easily takes them for one.
fragment float4 strobeRed15Fragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    return light(float3(1, 0, fract(u.time * 15) < .5 ? .83 : 0));
}
fragment float4 strobeStripes15Fragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    bool odd = fract(in.uv.x * 16) < .5;
    return light((fract(u.time * 15) < .5) == odd ? .6 : .1);
}

// Patches of 1.25° that each flash five times a second, and next to each other at different moments. Only the
// count in patches finds this one. A period is twelve frames, and the half a frame keeps the turns off the
// moments that are drawn.
fragment float4 strobePatchesFragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    uint2 patch = uint2(in.position.xy / u.resolution * float2(40, 25));
    float late = ((patch.x + 2 * patch.y) % 6 + .5) / 12;
    return light(fract(u.time * 5 + late) < .5 ? .9 : .02);
}

// A soft pulse, like the ones of a visualizer. All that differs between the three is when it comes.
static float4 pulse(float beats) { return light(.12 + .12 * exp(-3.5 * fract(beats))); }

// Twice a second, which fits no song here.
fragment float4 pulseFragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    return pulse(u.time * 2);
}

// On every beat of the house, and half a beat late. It keeps 128 BPM and begins at 0.4 s, so the clock is
// enough to know the beat by.
static float beats(float time) { return (time - .4) * 128 / 60; }
fragment float4 pulseOnBeatFragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    return pulse(beats(u.time));
}
fragment float4 pulseLateFragment(V in [[stage_in]], constant Clock& u [[buffer(0)]]) {
    return pulse(beats(u.time) + .5);
}
