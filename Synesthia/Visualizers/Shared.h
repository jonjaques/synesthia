// What the shaders of every visualizer have in common: the uniforms, the palettes,
// the noise and what reads the music, which are there for any of them, and whatever
// else more than one of them uses. Each visualizer has a .metal file of its own that
// includes this one. All of them are compiled at build time into the app's default
// Metal library (device.makeDefaultLibrary()).
//
// Functions in here are `static inline`, so that every file has its own copy.
// Without that the linker finds them once per file and gives up. A vertex,
// fragment or kernel function can't be in a header for the same reason. One that
// several visualizers use goes into Shared.metal.
//
// A primer for readers new to shaders: a *vertex* function runs once per
// vertex and decides where geometry lands on screen; a *fragment* function
// runs once per covered pixel and decides its color; a *kernel* draws nothing
// and runs once per cell of a grid, to fill a texture or a buffer.
//
// The simplest visualizer is one fragment function over the whole window,
// which works out every pixel from its coordinates, the clock and the audio
// uniforms (the style popularized by Shadertoy). But there are millions of
// pixels, so the built-in ones do as little there as they can: they draw what
// never moves once, work out what is smooth on a small grid or at the corners
// of triangles, and leave the pixels to put it together. Each file starts by
// saying how.
//
// External visualizer plugins (a roadmap item) wouldn't compile into this
// library; they can ship MSL source and compile it at load time with
// MTLDevice.makeLibrary(source:), which is how all of this used to work.

#pragma once

#include <metal_stdlib>
using namespace metal;

// Layout must match VizUniforms in VisualizerCore.swift exactly (42 floats /
// 168 bytes). The CPU fills that Swift struct each frame and copies its raw
// bytes here; see VisualizerCore.swift for what each field means.
//
// `p` is the visualizer's own options, each in the slot its descriptor names —
// an array rather than p0…p15 fields so it can be indexed: each visualizer names
// its slots with `constant int k…` in its own file, and a future generic host for
// data-only plugins can map declared options onto slots it knows nothing about.
struct VizUniforms {
    float2 resolution;
    float time;
    float dt;
    float bass;
    float mid;
    float treble;
    float level;
    float beat;
    float sensitivity;
    float speed;
    float palette;
    float p[16];
    float subBass;
    float lowMid;
    float highMid;
    float presence;
    float air;
    float trebleBeat;
    float flux;
    float centroid;
    float beatHit;        // 1 on the frame a kick was detected, else 0
    float trebleHit;      // 1 on the frame a hi-hat/snare transient landed
    float beatCount;      // kicks counted since launch
    float frame;          // frames rendered since launch
    float reduceMotion;   // 1 when the system Reduce Motion setting is on
    float intro;          // 0 → 1 ramp of the first visualizer; 1 for one that arrives in a crossfade
};

// The one invariant that used to be uncheckable: both structs are 42 floats,
// and the Swift side is pinned by VizUniformsTests. Editing one without the
// other now fails the build here or the test suite there, instead of silently
// reading every field one slot over.
static_assert(sizeof(VizUniforms) == 168,
              "VizUniforms must stay byte-identical to the Swift struct in VisualizerCore.swift");

struct FSQuadOut {
    float4 position [[position]];
    float2 uv;
};

// Cosine palette (Íñigo Quílez): a + b*cos(2π(c*t + d)) per channel maps any
// scalar t to a smooth cyclic gradient. c is 1 in every palette, so it is left
// out here. The others must stay in sync with the CPU mirror in
// VisualizerCore.swift (Palettes.color).
//
// `which` is always a uniform, so the choice of coefficients can happen once
// per draw. Written as an if chain it stays in every pixel, and a table turns
// into memory reads; as selects the compiler moves it out of the shader.
static inline float3 paletteRow(int p, float3 prism, float3 ember, float3 ocean, float3 violet, float3 mono) {
    return select(select(select(select(prism, ember, p == 1), ocean, p == 2), violet, p == 3), mono, p == 4);
}

static inline float3 cosPalette(float t, float which) {
    int p = int(which + 0.5);
    //                       Prism   Ember                     Ocean                     Violet                    Mono
    float3 a = paletteRow(p, 0.50,   float3(0.55, 0.25, 0.12), float3(0.10, 0.35, 0.45), float3(0.40, 0.20, 0.50), 0.60);
    float3 b = paletteRow(p, 0.50,   float3(0.45, 0.35, 0.20), float3(0.25, 0.35, 0.45), float3(0.50, 0.30, 0.50), 0.40);
    float3 d = paletteRow(p, float3(0.00, 0.33, 0.67),
                                     float3(0.00, 0.12, 0.25), float3(0.00, 0.10, 0.20), float3(0.80, 0.90, 0.30), 0.00);
    return a + b * cos(6.28318 * (t + d));
}

// Samples the 64-band spectrum at a continuous position x in 0...1, linearly
// interpolating between neighboring bands so sweeps look smooth.
static inline float bandAt(constant float* bands, float x) {
    float f = clamp(x, 0.0, 0.9999) * 63.0;
    int i = int(f);
    return mix(bands[i], bands[min(i + 1, 63)], fract(f));
}

// Samples the 256-point waveform at x in 0...1, averaged with its neighbors
// to soften single-sample spikes. It snaps to whole samples, which shows as
// steps in anything drawn along x; `waveLerp` in Bars.metal doesn't.
static inline float waveAt(constant float* wave, float x) {
    int i = int(clamp(x, 0.0, 0.9999) * 255.0);
    int a = max(i - 1, 0), b = min(i + 1, 255);
    return (wave[a] + wave[i] + wave[b]) / 3.0;
}

// Cheap 2D → pseudo-random hash in 0...1. Not statistically great, but fast
// and stable per input — used to scatter stars/particles deterministically.
static inline float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

// Value noise: random values at integer grid points, smoothly interpolated
// between them. Gives soft, organic variation rather than white noise.
static inline float vnoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// Fractal Brownian motion: several octaves of noise, each at double the
// frequency and half the amplitude of the last. The classic recipe for
// clouds, smoke, and haze.
static inline float fbm(float2 p) {
    float v = 0.0, amp = 0.5;
    for (int i = 0; i < 4; i++) {
        v += amp * vnoise(p);
        p *= 2.03;
        amp *= 0.5;
    }
    return v;
}

// 2D rotation by angle a.
static inline float2 rot2(float2 p, float a) {
    float c = cos(a), s = sin(a);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

// Distance to the edge of a box: negative inside, positive outside.
static inline float sdBox(float2 p, float2 b) {
    float2 d = fabs(p) - b;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

// Same, with rounded corners of radius r (shrink the box, then inflate the
// field — the standard SDF rounding trick).
static inline float sdRoundBox(float2 p, float2 b, float r) {
    r = min(r, min(b.x, b.y));
    return sdBox(p, b - r) - r;
}

// Coverage of a shape at distance `d` from its edge: 1 inside, 0 outside, and a
// ramp `aa` to either side of the edge. A pixel or so of it is what keeps an edge
// from crawling when it moves.
static inline float aaFill(float d, float aa) {
    return smoothstep(aa, -aa, d);
}
