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

// Layout must match VizUniforms in VisualizerCore.swift exactly (78 floats /
// 312 bytes). The CPU fills that Swift struct each frame and copies its raw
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
    float beatHit;        // 1 on the frame in which a Pulse starts, else 0
    float trebleHit;      // 1 on the frame a hi-hat/snare transient landed
    float beatCount;      // Pulses since launch
    float frame;          // frames rendered since launch
    float reduceMotion;   // 1 when the system Reduce Motion setting is on
    float intro;          // 0 → 1 ramp of the first visualizer; 1 for one that takes over from another
    // where the music is
    float beats;          // the Count, with the way to the next beat behind the point
    float beatPhase;      // … that way alone, exact however long the music has played
    float beatStrength;   // how strong anything may be that a beat sets off; 0 without one
    float beatInBar;      // which one of its bar this beat is, from 0
    float beatsPerBar;
    float bar;
    float barPhase;
    float bpm;
    float clockConfidence;
    // what the song is doing; all but `section` are at rest while nobody knows
    float energy;
    float build;          // 0 → 1 before a Drop; on a first play the Drop comes at about 0.5
    float drop;           // 1 on a Drop, a third 1.2 s later
    float sinceDrop;      // in beats, like the next; 1000 while nobody knows of one
    float toDrop;
    float section;        // Sections so far; by Hits, half minutes
    float sectionPhase;   // the way through this one, 0 → 1
    float vocal;          // how much each of them is playing, some seconds late
    float drum;
    float bassLine;
    float other;
    float kick;           // the bass itself: the Analyzer's Envelope …
    float kickHit;        // … and 1 on the frame of every Hit
    float cover[12];      // four colors, see `coverColor`
    float riseHit;        // 1 on the frame in which the bass comes back, where nobody knows of a Drop
    float sinceRise;      // … and the seconds since then
};

// The one invariant that used to be uncheckable: both structs are 78 floats,
// and the Swift side is pinned by VizUniformsTests. Editing one without the
// other now fails the build here or the test suite there, instead of silently
// reading every field one slot over.
static_assert(sizeof(VizUniforms) == 312,
              "VizUniforms must stay byte-identical to the Swift struct in VisualizerCore.swift");

struct FSQuadOut {
    float4 position [[position]];
    float2 uv;
};

// ---- Colors
//
// One of the four colors of the cover. They are there while the palette is Cover, which
// the host never picks without one. While it is Own, they are four of the visualizer's.
static inline float3 coverColor(constant VizUniforms& u, int i) {
    return float3(u.cover[3 * i], u.cover[3 * i + 1], u.cover[3 * i + 2]);
}

// A palette is a smooth cyclic gradient, a color for any scalar t:
//
//     middle + cosine·cos(2πt) + sine·sin(2πt) + twice·cos(4πt)
//
// The five fixed ones are cosine palettes (Íñigo Quílez), a + b·cos(2π(t + d)) per
// channel, and need no more than the first three. The fourth is what it takes to go
// through any four colors a quarter turn apart, which is how a cover becomes a palette
// like the others, and so do the visualizer's own colors. `PaletteWave` in Palettes.swift
// is the same for the CPU, and a test compares the two.
//
// Everything in here is the same for the whole draw, so the compiler can work it out
// once and not per pixel. Written as an if chain the choice stays in every pixel, and a
// table turns into memory reads; as selects it moves out of the shader.
struct PaletteWave {
    float3 middle, cosine, sine, twice;
};

static inline float3 paletteRow(int p, float3 prism, float3 ember, float3 ocean, float3 violet, float3 mono) {
    return select(select(select(select(prism, ember, p == 1), ocean, p == 2), violet, p == 3), mono, p == 4);
}

static inline PaletteWave paletteWave(constant VizUniforms& u) {
    int p = int(u.palette + 0.5);
    // Prism, Ember, Ocean, Violet and Mono
    float3 a = paletteRow(p, float3(0.50), float3(0.55, 0.25, 0.12), float3(0.10, 0.35, 0.45),
                          float3(0.40, 0.20, 0.50), float3(0.60));
    float3 b = paletteRow(p, float3(0.50), float3(0.45, 0.35, 0.20), float3(0.25, 0.35, 0.45),
                          float3(0.50, 0.30, 0.50), float3(0.40));
    float3 d = paletteRow(p, float3(0.00, 0.33, 0.67), float3(0.00, 0.12, 0.25), float3(0.00, 0.10, 0.20),
                          float3(0.80, 0.90, 0.30), float3(0.00));
    float3 c0 = coverColor(u, 0), c1 = coverColor(u, 1), c2 = coverColor(u, 2), c3 = coverColor(u, 3);
    bool hasFour = p >= 5;  // Own and Cover
    PaletteWave w;
    w.middle = select(a, 0.25 * (c0 + c1 + c2 + c3), hasFour);
    w.cosine = select(b * cos(6.2831853 * d), 0.5 * (c0 - c2), hasFour);
    w.sine = select(-b * sin(6.2831853 * d), 0.5 * (c1 - c3), hasFour);
    w.twice = select(float3(0.0), 0.25 * (c0 - c1 + c2 - c3), hasFour);
    return w;
}

static inline float3 paletteColor(PaletteWave w, float t) {
    float c;
    float s = sincos(6.2831853 * t, c);
    return w.middle + w.cosine * c + w.sine * s + w.twice * (2.0 * c * c - 1.0);
}

// The chosen palette at t. Where that is Own, it runs through four colors of the swatch.
static inline float3 cosPalette(float t, constant VizUniforms& u) { return paletteColor(paletteWave(u), t); }

// How bright the chosen palette is at its lightest: 1 in Mono, 0.8 in Prism, 0.6 in the others,
// and whatever a cover has.
static inline float paletteLightness(constant VizUniforms& u) {
    PaletteWave w = paletteWave(u);
    const float3 weights = float3(0.2126, 0.7152, 0.0722);
    return dot(w.middle, weights) + length(float2(dot(w.cosine, weights), dot(w.sine, weights)))
         + fabs(dot(w.twice, weights));
}

// The share that a light palette leaves of something that comes and goes with the beat: all of
// it up to Prism, and half in Mono. There a blue light is as bright as a yellow one, so what
// flashes in one color at a time in another palette does it everywhere at once.
static inline float paletteRoom(constant VizUniforms& u) {
    return pow(0.8 / max(paletteLightness(u), 0.8), 3.0);
}

// Whether the Palette is Own, the colors that the visualizer was designed with.
static inline bool isOwn(constant VizUniforms& u) { return int(u.palette + 0.5) == 5; }

// The chosen palette at t, or `own` where that is set to Own: the color that the
// visualizer was designed with for the same place. `tint(u, t, neon(t))` says it with a
// gradient of its own, and `tint(u, 0.1, float3(1.0, 0.85, 0.6))` with a single color.
// The swatches in its descriptor (`ownColors`) should look like what is passed in here.
static inline float3 tint(constant VizUniforms& u, float t, float3 own) {
    return select(cosPalette(t, u), own, isOwn(u));
}

// Blue, violet, pink, orange and back, the colors that many of the newer visualizers were
// designed with. `Palettes.neon` has the four for their swatches.
static inline float3 neon(float t) {
    t = fract(t) * 4.0;
    float3 blue = float3(0.02, 0.55, 1.00), violet = float3(0.45, 0.12, 1.00);
    float3 pink = float3(1.00, 0.06, 0.55), orange = float3(1.00, 0.42, 0.06);
    float3 from = t < 1.0 ? blue : t < 2.0 ? violet : t < 3.0 ? pink : orange;
    float3 to = t < 1.0 ? violet : t < 2.0 ? pink : t < 3.0 ? orange : blue;
    return mix(from, to, smoothstep(0.0, 1.0, fract(t)));
}

// ---- The beat
//
// The clock says when, the bands say what and how hard. All of this works without the
// Beat Clock too: then the Hits lead the Count, and `clockConfidence` is 0.

// Which one of its bar the beat number `n` of the Count is, from 0, for one that is past
// or to come as well. A beat's own number doesn't say: beat 8 needn't begin a bar, and a
// waltz has three to one. It goes by the bar that is playing, so further away it is a
// guess, because a bar can turn out longer or shorter.
static inline float inBar(constant VizUniforms& u, float n) {
    float k = n - floor(u.beats) + u.beatInBar;
    // The little bit keeps a beat that rounding has put just before a bar inside it.
    return k - u.beatsPerBar * floor((k + 0.01) / u.beatsPerBar);
}

// The Count as something that jumps ahead on every beat and nearly rests until the next.
// For whatever turns, flies or flows: moving on the beat shows it better than anything
// that lights up. It runs evenly in a song whose beat nobody has found yet. But where the
// Hits lead, it waits with the Count for the next one, for up to two seconds, so nothing
// that has to keep moving may go by it alone.
static inline float leaps(constant VizUniforms& u) {
    float rest = 1.0 - pow(1.0 - u.beatPhase, 5.0);
    return floor(u.beats) + mix(u.beatPhase, rest, 0.85 * min(1.0, 1.6 * u.beatStrength));
}

// These three are in seconds, for what takes as long at any tempo: since the last beat,
// until the next, and since the bar began. Where the Hits lead, the Count waits for the
// next one just short of a beat, and so do they. Then something that travels by
// `sinceBeat` would stop on its way and stand there, so fade it with `underway`.
static inline float sinceBeat(constant VizUniforms& u) { return u.beatPhase * 60.0 / u.bpm; }
static inline float toBeat(constant VizUniforms& u) { return (1.0 - u.beatPhase) * 60.0 / u.bpm; }
static inline float sinceBar(constant VizUniforms& u) { return (u.beatInBar + u.beatPhase) * 60.0 / u.bpm; }

// How strong something still is that the last beat has sent off: `beatStrength` for half of
// the way to the next one, and nothing by the time that sends it off again.
static inline float underway(constant VizUniforms& u) {
    return u.beatStrength * (1.0 - smoothstep(0.55, 0.95, u.beatPhase));
}

// ---- The spectrum and the waveform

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

// The spectrum as it was `ago` beats ago, 0 to 32 of them, at x in 0...1 as in `bandAt`.
// `past` and `now` are those of `frame.music`: the texture has a row for every sixteenth of a
// beat, and `now` is where in it this moment is. It is smooth both ways, and 0 is one sixteenth
// of a beat behind `bands`: until then nobody knows what comes after it.
//
// The rows are from before the user's Sensitivity, and no Afterglow has been over them. `heard`
// puts the first one in.
static inline float bandAgo(texture2d<float> past, float now, float x, float ago) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    // `past` has the 64 beats of its circle, and the first row once more at the end.
    float row = (now - clamp(ago, 0.0, 31.9)) * 16.0 - 1.0;
    row += row < 0.0 ? 1024.0 : 0.0;
    return past.sample(smooth, float2((saturate(x) * 63.0 + 0.5) / 64.0, (row + 0.5) / 1025.0), level(0.0)).x;
}

// A band with the user's Sensitivity. Above 1 that lifts what is quiet and leaves what is loud, as
// an `Afterglow` does. As a factor it would make a loud band three times as loud, and three times as
// far to fall, so whatever large follows it would flash. `most` is where it stops, for what flashes
// even so.
static inline float heard(constant VizUniforms& u, float band, float most = 3.0) {
    float gain = min(u.sensitivity, most), v = saturate(band);
    return gain <= 1.0 ? v * gain : 1.0 - pow(1.0 - v, gain);
}

// The newest 1,024 samples at x in 0...1, the newest at 1. `wave` is `frame.music.wave`, four
// times as fine as what `waveAt` reads, and it goes straight from one sample to the next.
static inline float sampleAt(texture2d<float> wave, float x) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    return wave.sample(smooth, float2((saturate(x) * 1023.0 + 0.5) / 1024.0, 0.5), level(0.0)).x;
}

// The left channel in x and the right one in y, -1 to 1 each, at `place` samples before the newest, 0 to
// 4,095 of them. `stereo` is `frame.music.stereo`. How long a sample is depends on the source, see
// `AudioSnapshot.stereoRate`.
static inline float2 stereoAgo(texture2d<float> stereo, float place) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    return stereo.sample(smooth, float2((4095.5 - clamp(place, 0.0, 4095.0)) / 4096.0, 0.5), level(0.0)).xy;
}

// ---- Noise and shapes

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

// A number in 0...1 for a whole one, or for a cell of a grid. Unlike `hash21` it is as good for
// cell 100,000 as for cell 1, so whatever scrolls for hours should use these. M. O'Neill's PCG,
// as M. Jarzynski and M. Olano use it for GPUs (jcgt.org/published/0009/03/02). `scramble` has
// all 32 bits of it, for whoever needs several numbers.
static inline uint scramble(uint v) {
    uint s = v * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}
static inline float scatter(uint v) { return float(scramble(v)) / 4294967295.0; }
static inline float scatter(int2 p) { return scatter(uint(p.x) * 1597334677u ^ uint(p.y) * 3812015801u); }

// Gradient noise that repeats after `period` cells (K. Perlin, 2002), about -0.7 to 0.7. For a texture that is drawn
// once and has no edge where it begins again.
static inline float tileNoise(float2 p, int period, int seed) {
    int2 i = int2(floor(p));
    float2 f = p - floor(p);
    float corner[4];
    for (int k = 0; k < 4; k++) {
        int2 o = int2(k & 1, k >> 1);
        int2 c = (i + o) % period;
        float a = 6.2831853 * scatter(c + int2(seed * 131, seed * 57));
        corner[k] = dot(float2(cos(a), sin(a)), f - float2(o));
    }
    float2 s = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    return mix(mix(corner[0], corner[1], s.x), mix(corner[2], corner[3], s.x), s.y);
}

// Clouds in such a tile, `uv` 0 to 1: six layers of it, each twice as fine as the last and `keeps` times as strong.
static inline float tileClouds(float2 uv, int cells, int seed, float keeps) {
    float sum = 0.0, share = 0.5;
    for (int i = 0; i < 6; i++) {
        sum += share * tileNoise(uv * float(cells), cells, seed + i);
        cells *= 2;
        share *= keeps;
    }
    return sum;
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

// ---- The finish
//
// For visualizers that count in light and not in what a display is sent: `HDRFinish` does all of
// this, and a picture on paper ends with `displayed` alone.

// Light of any strength in 0...1, as film takes it: shadows get a little deeper, and what is far
// too bright turns white and not into a flat patch. K. Narkowicz's fit of the ACES curve. A color
// that should stay one has to stay below 1 or so in every channel.
static inline float3 filmed(float3 light) {
    light = max(light, 0.0);
    return saturate((light * (2.51 * light + 0.03)) / (light * (2.43 * light + 0.59) + 0.14));
}

// Light in 0...1 as the bytes that a canvas wants, which are sRGB.
static inline float3 encoded(float3 light) {
    light = saturate(light);
    return select(1.055 * pow(light, 1.0 / 2.4) - 0.055, light * 12.92, light <= 0.0031308);
}

// Noise of the size of one such step, for the pixel at `position`. Without it a dark sky has
// stairs in it.
static inline float dithered(float2 position) {
    int2 pixel = int2(position);
    return (scatter(pixel) + scatter(pixel + int2(7919, 104729)) - 1.0) / 255.0;
}

// Both, for a picture that needs nothing in between.
static inline float3 displayed(float3 light, float2 position) {
    return encoded(light) + dithered(position);
}
