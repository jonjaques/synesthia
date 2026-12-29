// Event Horizon: a black hole with a thin, blazing disk around it, and light bent the way it really is.
//
//   1. horizonPaths   follows a thousand rays around the hole, for where the camera is in this frame
//   2. horizonRadii   and horizonOrbits work out what is the same all around the disk
//   3. horizonSky     draws the clouds behind it all, once, in the first six frames
//   4. horizonFragment looks up where its ray went, and what it met there
//
// Every ray stays in one plane with the hole, so a table is enough. That is from E. Bruneton's "Real-time
// High-Quality Rendering of Non-Rotating Black Holes" (2020). HorizonFlight.swift has the camera and the
// beat.

#include "Shared.h"

// Option slots, mirroring EventHorizonVisualizer.Opt.
constant int kHorizonTilt = 0;
constant int kHorizonDisk = 1;
constant int kHorizonStars = 2;
constant int kHorizonRings = 3;

// Mirrored by HorizonFlight.Frame, which says what is in it.
struct HorizonFrame {
    float4 away, right, above;
    float4 ringAt, ringWide, ringLight;
    float turn, turnRest;
    float aimX, aimY;
    float dark;
    float waveAt, waveLight, blaze;
    float fallAt, fallLight;
    float mood, moodBefore, moodAt;
    float glow, swell, now, pace;
    float comets, calm;
    float arch;
};
static_assert(sizeof(HorizonFrame) == 176, "HorizonFrame must stay like HorizonFlight.Frame");

constant float kHorizonCritical = 2.5980762;  // a ray that would pass closer than this is caught
constant float kHorizonInner = 3.0;           // the disk ends where nothing can stay in orbit any more
constant float kHorizonDeep = 11.5;           // and out there, at Disk Size 1
constant float kHorizonTurn = 6.2831853;
constant float kHorizonReach = 6.6;           // the table has every ray this far around the hole

// ---- The table

// The columns crowd where a little makes all the difference: next to the rays that go around and around.
// `b` is how far from the hole a ray would pass if it went straight.
constant float kHorizonFine = 1e-3, kHorizonMost = 20.0;
static float horizonColumn(float b) {
    float off = b / kHorizonCritical - 1.0;
    float place = log(1.0 + abs(off) / kHorizonFine) / log(1.0 + kHorizonMost / kHorizonFine);
    return 0.5 + 0.5 * sign(off) * place;
}
static float horizonImpact(float x) {
    float off = kHorizonFine * (exp(abs(x - 0.5) * 2.0 * log(1.0 + kHorizonMost / kHorizonFine)) - 1.0);
    return kHorizonCritical * max(1.0 + sign(x - 0.5) * off, 0.004);
}

// One over the distance from the hole goes from here to there in the texture's 0 to 1. A ray that passes far
// from the hole never gets to the upper end of that, so it is stored larger, or its 16 bits are too few: next
// to the camera thin lines had teeth.
constant float kHorizonLow = -0.25, kHorizonSpan = 1.5;
static float horizonScale(float b) { return 1.0 + max(b - kHorizonCritical, 0.0); }

kernel void horizonPaths(constant HorizonFrame& f [[buffer(3)]],
                         texture2d<float, access::write> paths [[texture(0)]],
                         texture2d<float, access::write> ends [[texture(1)]],
                         uint column [[thread_position_in_grid]]) {
    int rows = paths.get_height();
    float step = kHorizonReach / float(rows - 1);
    float b = horizonImpact(float(column) / float(paths.get_width() - 1));
    // Schwarzschild: with v = 1 / r, v'' = 3/2 v² - v, for a hole of radius 1.
    float v = 1.0 / f.away.w;
    float speed = sqrt(max(1.0 / (b * b) - v * v * (1.0 - v), 0.0));
    float end = kHorizonReach * 2.0, scale = horizonScale(b);
    for (int row = 0; row < rows; row++) {
        paths.write(float4(saturate((v * scale - kHorizonLow) / kHorizonSpan)), uint2(column, row));
        if (v > 1.2 || v < -0.2) continue;
        float k1 = 1.5 * v * v - v;
        float a = v + 0.5 * step * speed, k2 = 1.5 * a * a - a;
        float c = v + 0.5 * step * speed + 0.25 * step * step * k1, k3 = 1.5 * c * c - c;
        float d = v + step * speed + 0.5 * step * step * k2, k4 = 1.5 * d * d - d;
        float next = v + step * speed + step * step * (k1 + k2 + k3) / 6.0;
        speed += step * (k1 + 2.0 * k2 + 2.0 * k3 + k4) / 6.0;
        if (next <= 0.0 && v > 0.0) end = (float(row) + v / (v - next)) * step;
        v = next;
    }
    ends.write(float4(saturate(end / kHorizonReach)), uint2(column, 0));
}

// Where a ray is after two angles around the hole, as one over the distance. Between two rows it does its own
// arithmetic: a texture has 256 steps there, and a ray right at the hole goes a long way in one.
static float2 horizonPath(constant HorizonFrame& f, texture2d<float> paths, float column, float b,
                          float2 angle) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float rows = float(paths.get_height());
    float2 at = angle / kHorizonReach * (rows - 1.0), row = floor(at);
    float4 place = (float4(row, row + 1.0) + 0.5) / rows;
    float2 before = float2(paths.sample(smooth, float2(column, place.x), level(0.0)).x,
                           paths.sample(smooth, float2(column, place.y), level(0.0)).x);
    float2 after = float2(paths.sample(smooth, float2(column, place.z), level(0.0)).x,
                          paths.sample(smooth, float2(column, place.w), level(0.0)).x);
    float2 v = (mix(before, after, at - row) * kHorizonSpan + kHorizonLow) / horizonScale(b);
    // One that goes nearly straight at the hole is through the disk before the second row, and nothing has
    // bent it by then. In the middle of the picture the edge of the disk had a notch.
    return mix(min(1.0 / f.away.w + angle / b, 1.25), v, smoothstep(0.15, 0.30, b));
}

// ---- The sky

static float horizonLattice(int3 p) {
    return scatter(uint(p.x) * 1597334677u ^ uint(p.y) * 3812015801u ^ uint(p.z) * 2798796415u);
}
static float horizonNoise(float3 p) {
    int3 i = int3(floor(p));
    float3 t = fract(p);
    t = t * t * (3.0 - 2.0 * t);
    float4 low = float4(horizonLattice(i), horizonLattice(i + int3(1, 0, 0)),
                        horizonLattice(i + int3(0, 1, 0)), horizonLattice(i + int3(1, 1, 0)));
    float4 high = float4(horizonLattice(i + int3(0, 0, 1)), horizonLattice(i + int3(1, 0, 1)),
                         horizonLattice(i + int3(0, 1, 1)), horizonLattice(i + int3(1, 1, 1)));
    float4 z = mix(low, high, t.z);
    float2 y = mix(z.xy, z.zw, t.y);
    return mix(y.x, y.y, t.x);
}
static float horizonClouds(float3 p, int octaves) {
    float sum = 0.0, share = 0.5;
    for (int i = 0; i < octaves; i++) {
        sum += share * horizonNoise(p);
        // Turned, or the lattices of all of them would lie on top of each other.
        p = float3(0.8 * p.y + 0.6 * p.z, -0.8 * p.x + 0.36 * p.y - 0.48 * p.z,
                   -0.6 * p.x - 0.48 * p.y + 0.64 * p.z) * 2.03 + 11.3;
        share *= 0.52;
    }
    return sum;
}

constant float3 kHorizonBand = float3(0.745, 0.553, 0.373);
// A fainter one, for the other side of a wide window.
constant float3 kHorizonArm = float3(-0.430, 0.310, 0.848);

// Clouds and dust of the galaxy that this happens in, once and for all: one side of the cube.
kernel void horizonSky(texturecube<float, access::write> sky [[texture(0)]],
                       constant uint& side [[buffer(0)]],
                       uint2 at [[thread_position_in_grid]]) {
    float2 p = (float2(at) + 0.5) / float(sky.get_width()) * 2.0 - 1.0;
    float3 d = side == 0 ? float3(1.0, -p.y, -p.x) : side == 1 ? float3(-1.0, -p.y, p.x)
             : side == 2 ? float3(p.x, 1.0, p.y) : side == 3 ? float3(p.x, -1.0, -p.y)
             : side == 4 ? float3(p.x, -p.y, 1.0) : float3(-p.x, -p.y, -1.0);
    d = normalize(d);
    float3 bend = float3(horizonClouds(d * 1.7 + 5.0, 6), horizonClouds(d * 1.7 + 25.0, 6),
                         horizonClouds(d * 1.7 + 45.0, 6)) - 0.5;
    float off = dot(d + 0.40 * bend, kHorizonBand), offArm = dot(d + 0.50 * bend, kHorizonArm);
    float band = max(exp(-off * off * 16.0), 0.6 * exp(-offArm * offArm * 22.0));
    // Mostly dark, with a few bright places.
    float gas = horizonClouds(d * 3.1 + 1.6 * bend, 9);
    float light = pow(saturate(gas * 2.0 - 0.72), 2.4) * (0.10 + 0.90 * band);
    // Dust in front of it, in lanes along the band, and threads of light in there.
    float lane = horizonClouds(d * 5.0 - 3.2 * dot(d, kHorizonBand) * kHorizonBand + 2.6 * bend + 9.0, 9);
    light *= 1.0 - 0.94 * smoothstep(0.44, 0.58, lane) * smoothstep(0.02, 0.5, band);
    float strand = 1.0 - abs(horizonClouds(d * 7.0 + 3.0 * bend + 60.0, 8) - 0.5) * 7.0;
    light += 0.16 * pow(saturate(strand), 3.0) * smoothstep(0.35, 0.65, gas) * band;
    float tone = horizonClouds(d * 1.5 + 1.0 * bend + 31.0, 5);
    sky.write(float4(sqrt(saturate(light)), saturate(tone * 2.2 - 0.6), 0.0, 1.0), at, side);
}

// The stars of one lattice. Light that is bent keeps its brightness for every bit of the sky it comes
// from, so a star that is magnified gets longer and not fainter, and what is squeezed together next to
// the ring is dimmed to its average. `reach` is how far apart the sky of two pixels is, in the two
// directions of `frame`.
static float3 horizonStars(float3 d, float3 e1, float3 e2, float3 blur, float cells, int salt, float most,
                           float own = 0.0) {
    blur.xy += own;
    int3 cell = int3(floor(d * cells));
    uint seed = scramble(uint(cell.x) * 1597334677u ^ uint(cell.y) * 3812015801u ^ uint(cell.z) * 2798796415u
                         ^ uint(salt));
    float3 place = float3(uint3(seed, seed >> 10, seed >> 20) & 1023u) / 1023.0;
    place = (float3(cell) + 0.2 + 0.6 * place) / cells;
    float far = length(place);
    if (abs(far - 1.0) * cells > 0.35) return 0.0;
    float3 off = place / far - d;
    float2 q = float2(dot(off, e1), dot(off, e2));
    // One over the matrix [x z; z y].
    float det = blur.x * blur.y - blur.z * blur.z;
    float away = (q.x * q.x * blur.y + q.y * q.y * blur.x - 2.0 * q.x * q.y * blur.z) / det;
    if (away > 16.0) return 0.0;
    seed = scramble(seed);
    float size = float(seed & 65535u) / 65535.0, tone = float(seed >> 16) / 65535.0;
    float light = min(0.010 / (size + 0.002), most);
    float3 color = mix(float3(0.58, 0.74, 1.0), float3(1.0, 0.72, 0.46), smoothstep(0.25, 0.95, tone));
    return color * light * exp(-0.5 * away) * min(2.2e-7 / sqrt(det), 2.5);
}

// ---- Colors

// What a Palette has for something this cold, from 0 to 1. None of them goes from dark to bright, so each
// lends the stretch that looks most like something that cools down.
static float3 horizonLent(constant VizUniforms& u, float cold) {
    int p = int(u.palette + 0.5);
    float2 stretch = p == 0 ? float2(0.10, 0.50) : p == 1 ? float2(-0.08, 0.38)
                   : p == 2 ? float2(-0.06, -0.31) : p == 3 ? float2(0.20, 0.33) : float2(0.16, 0.42);
    float3 c = max(cosPalette(stretch.x + stretch.y * cold, u), 0.0);
    return c * c;
}

// The color of what glows at this heat, from an ember over gold and white to the blue of what is hotter
// still.
static float3 horizonFire(constant VizUniforms& u, float heat) {
    float3 own = mix(float3(0.10, 0.028, 0.004), float3(0.55, 0.125, 0.018), smoothstep(-0.10, 0.22, heat));
    own = mix(own, float3(1.00, 0.17, 0.045), smoothstep(0.18, 0.46, heat));
    own = mix(own, float3(1.00, 0.46, 0.130), smoothstep(0.42, 0.74, heat));
    own = mix(own, float3(1.00, 0.86, 0.700), smoothstep(0.72, 1.02, heat));
    own = mix(own, float3(0.56, 0.78, 1.150), smoothstep(1.04, 1.40, heat));
    own = mix(own, float3(0.16, 0.42, 1.150), smoothstep(1.40, 2.10, heat));
    if (isOwn(u)) return own;
    // Any other Palette lends its colors, and the heat still says how bright they are.
    float3 c = horizonLent(u, 1.0 - clamp(heat, 0.0, 1.1));
    c /= max(max3(c.x, c.y, c.z), 0.12);
    c = mix(c, float3(1.0), 0.8 * smoothstep(0.65, 1.35, heat));
    return c * mix(0.10, 1.0, smoothstep(-0.10, 0.40, heat));
}

// ---- The disk

// What the last beats have sent out, at a distance from the hole: a steep front, and what glows on behind it.
static float horizonRings(constant VizUniforms& u, constant HorizonFrame& f, float r) {
    float4 off = (r - f.ringAt) / f.ringWide;
    float4 shape = exp(-off * off * select(float4(1.0), float4(7.0), off > 0.0));
    return dot(shape, f.ringLight) * u.p[kHorizonRings];
}
// A Drop sends out a wide one, and before it, if somebody knows that it comes, one falls in.
static float horizonWave(constant HorizonFrame& f, float r) {
    float out = (r - f.waveAt) / 1.3, in = (r - f.fallAt) / (0.30 + 0.06 * f.fallAt);
    return f.waveLight * exp(-out * out * (out > 0.0 ? 4.0 : 0.6))
         + 0.7 * f.fallLight * exp(-in * in * (in < 0.0 ? 7.0 : 0.7));
}

// What the Section adds to the heat. A new one comes out of the hole as a front.
static float horizonMood(constant HorizonFrame& f, float r) {
    return mix(f.mood, f.moodBefore, smoothstep(f.moodAt - 0.8, f.moodAt + 0.8, r));
}

// All that goes by the distance alone, worked out once for each: how bright the gas is, how hot, what the
// Section adds to that, and how far it is lifted out of the plane.
constant float kHorizonFrom = 2.0, kHorizonTo = 20.0;
kernel void horizonRadii(constant VizUniforms& u [[buffer(0)]],
                         constant float* bands [[buffer(1)]],
                         constant HorizonFrame& f [[buffer(3)]],
                         texture2d<float, access::write> radii [[texture(0)]],
                         uint i [[thread_position_in_grid]]) {
    float r = mix(kHorizonFrom, kHorizonTo, (float(i) + 0.5) / float(radii.get_width()));
    float outer = kHorizonDeep * u.p[kHorizonDisk], hot = kHorizonInner / r;
    // The inner third is the bass, and the further out from there, the higher the note, up to the end of the
    // middle.
    float where = max((r - kHorizonInner) / (outer - kHorizonInner), 0.0);
    float loud = heard(u, bandAt(bands, where < 0.35 ? 0.06 + 0.77 * where : 0.33 + 0.52 * (where - 0.35)));
    float inside = 1.0 - smoothstep(0.25, 0.45, where);
    // With nothing to hear it still glows, and more than under the first quiet notes.
    float glow = mix(0.14, mix(0.07, 0.03, inside), saturate(4.0 * f.glow))
               + mix(0.60, 0.95, inside) * loud * loud;
    glow *= (0.20 + 1.15 * f.glow) * (1.0 - 0.92 * f.dark) * (1.0 + f.blaze * mix(-0.35, 0.8, inside));
    float ring = horizonRings(u, f, r), wave = horizonWave(f, r);
    float light = glow * pow(hot, 1.2) + (2.4 * ring + 1.3 * wave) * pow(hot, 0.7);
    float heat = hot * (0.80 + 0.22 * loud + 0.15 * f.blaze) + 0.30 * ring;
    float mood = horizonMood(f, r);
    // The bass blows the inner gas up as well, and with it the arch over the hole.
    float lift = 0.10 * (1.0 - 0.6 * f.calm) * (ring + 2.0 * wave) * smoothstep(2.0, 3.2, r)
               + 0.24 * f.swell * smoothstep(8.0, 5.0, r) * smoothstep(2.2, 4.8, r);
    radii.write(float4(light, heat, mood * (0.35 + hot), lift), uint2(i, 0));
}
// `blur` is how much of the disk a pixel sees, which can be all of it where the disk is seen from the side.
static float4 horizonRadius(texture2d<float> radii, float r, float blur) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float texels = blur * float(radii.get_width()) / (kHorizonTo - kHorizonFrom);
    float x = (r - kHorizonFrom) / (kHorizonTo - kHorizonFrom);
    return radii.sample(smooth, float2(x, 0.5), level(log2(max(texels, 1.0))));
}

// The gas goes around in circles that lie side by side, each at its own pace, so its streaks shear as
// they do in a real disk and never wind up. There are six kinds of them, from clouds to hairs: how wide,
// how many times the pattern goes around, and where their rows begin in the table.
constant float kHorizonWide[6] = {1.10, 0.37, 0.45, 0.17, 0.071, 0.029};
constant float kHorizonLaps[6] = {1.0, 2.0, 1.0, 1.0, 2.0, 3.0};
constant int kHorizonRows[7] = {0, 32, 96, 160, 288, 576, 1280};
constant float kHorizonPace = 4.4;  // an orbit's angle in a beat, at a distance of 1

// How far everything at this distance has gone around, in turns: a whole number of times in the circle
// that `turn` goes in, so it can go on for ever.
static float horizonGone(constant HorizonFrame& f, float r) {
    uint laps = uint(round(kHorizonPace * 4096.0 / kHorizonTurn / (r * sqrt(r))));
    return float((laps * uint(f.turn)) & 4095u) / 4096.0 + float(laps) * f.turnRest / 4096.0;
}

// For each of the circles how far the grain is turned there, and which row of it that circle has.
kernel void horizonOrbits(constant HorizonFrame& f [[buffer(3)]],
                          device float2* rows [[buffer(4)]],
                          uint i [[thread_position_in_grid]]) {
    int kind = 0;
    while (int(i) >= kHorizonRows[kind + 1]) kind++;
    int n = int(i) - kHorizonRows[kind];
    float which = scatter(int2(n, kind + 1));
    float gone = horizonGone(f, max(float(n) * kHorizonWide[kind], 1.5));
    rows[i] = float2(fract(which - gone * kHorizonLaps[kind]), (floor(which * 255.9) + 0.5) / 256.0);
}

// One kind of the gas, around 0. Where a pixel sees too much of the disk, there is only the average.
static float horizonGas(const device float2* rows, texture2d<float> grain, int kind, float r, float around,
                        float blur) {
    constexpr sampler ring(filter::linear, s_address::repeat, t_address::clamp_to_edge);
    float sharp = 1.0 - smoothstep(0.25, 0.75, blur / kHorizonWide[kind]);
    if (sharp <= 0.0) return 0.0;
    float place = clamp(r / kHorizonWide[kind], 0.0, float(kHorizonRows[kind + 1] - kHorizonRows[kind] - 2));
    int row = int(place);
    float t = place - float(row);
    t = t * t * (3.0 - 2.0 * t);
    float2 one = rows[kHorizonRows[kind] + row], other = rows[kHorizonRows[kind] + row + 1];
    around *= kHorizonLaps[kind];
    return (mix(grain.sample(ring, float2(around + one.x, one.y), level(0.0)).x,
                grain.sample(ring, float2(around + other.x, other.y), level(0.0)).x, t) - 0.5) * sharp;
}

// Treble: comets, which go around twice as fast as the gas. A head lights the gas that it comes through with
// what one high band has at that moment, and the gas carries that along while it goes out. So a tail has the
// last beats in it, and every hi-hat is a bead.
static float horizonComets(constant VizUniforms& u, constant HorizonFrame& f, texture2d<float> past, float r,
                           float a, float blur) {
    float row = floor(r / f.comets), crowd = 1.0 - smoothstep(0.25, 0.55, blur / f.comets);
    int n = int(row);
    float middle = (row + 0.35 + 0.30 * scatter(int2(n, 71))) * f.comets;
    if (middle < kHorizonInner + 0.2 || middle > 12.0 || crowd <= 0.0) return 0.0;
    // As thick near the camera as far away from it, or nearly, and never thinner than a pixel.
    float pixel = 0.8 * blur, thick = clamp(0.034, pixel, 3.0 * pixel * max(u.resolution.y / 1200.0, 0.5));
    if (abs(r - middle) > 2.3 * thick) return 0.0;
    // `behind` is 0 at a head and grows down its tail, as an angle.
    int many = 2 + int(scatter(int2(n, 74)) * 1.99);
    float span = kHorizonTurn / float(many);
    float at = fract(a / kHorizonTurn + scatter(int2(n, 72)) - 2.0 * horizonGone(f, middle)) * float(many);
    int which = n * 7 + min(int(at), many - 1);
    float behind = (1.0 - fract(at)) * span - (0.04 + 0.30 * scatter(int2(which, 75))) * span;
    // Its nose is round, and a little of that is ahead of 0.
    float nose = min(behind * middle / 0.10, 0.0);
    float gone = max(behind, 0.0) / (kHorizonPace * f.pace) * middle * sqrt(middle);
    float wide = max(thick * (0.35 + 0.65 * exp(-0.8 * gone)), pixel), off = (r - middle) / wide;
    float line = exp(-off * off - nose * nose) * min(thick * (0.35 + 0.65 * exp(-0.8 * gone)) / pixel, 1.0);
    line *= exp(-0.65 * gone) * smoothstep(0.66 * span, 0.45 * span, behind) * smoothstep(12.0, 8.0, middle);
    // Where a pixel sees so much that its line gets as wide as the circle, it still has to end within it.
    line *= smoothstep(0.0, 0.25, 0.5 - abs(r / f.comets - row - 0.5));
    if (line * crowd < 0.004) return 0.0;
    float band = 0.70 + 0.27 * scatter(int2(which, 73));
    float loud = heard(u, 0.5 * (bandAgo(past, f.now, band, gone) + bandAgo(past, f.now, band, gone + 0.05)));
    return line * crowd * loud;
}

// Light that goes around the hole itself: the hairline that is its edge. In truth it is one more picture
// of the disk after another, each thinner than a pixel. And more of the treble, which races around
// on it both ways.
static float horizonRim(constant VizUniforms& u, constant HorizonFrame& f, texture2d<float> past, float b,
                        float2 p, float pixel) {
    if (abs(b / kHorizonCritical - 1.007) > 0.02 + 2.0 * pixel) return 0.0;
    float around = fract(atan2(p.y, p.x) / kHorizonTurn + 0.25), sum = 0.0;
    for (int i = 0; i < 2; i++) {
        float thin = 0.011, wide = max(thin, 0.7 * pixel);
        float off = (b - kHorizonCritical * (1.003 + 0.008 * float(i))) / wide;
        float gone = 2.0 * (i == 1 ? 1.0 - around : around) / f.pace;
        float loud = heard(u, bandAgo(past, f.now, 0.74 + 0.14 * float(i), gone)) * exp(-0.9 * gone);
        // It ends where it began, and neither may show.
        loud *= smoothstep(0.0, 0.12, around) * smoothstep(1.0, 0.88, around);
        sum += exp(-off * off) * thin / wide * (loud + (i == 0 ? 0.05 : 0.0));
    }
    return sum;
}

struct HorizonGas {
    float3 light;
    float cover;
};

// The disk at one place, for a ray that came from there. `g` is how much bluer that looks, or redder. `plane`
// is the distance and the blur for the comets, which no ring lifts: it drew them out into bands.
static HorizonGas horizonDisk(constant VizUniforms& u, constant HorizonFrame& f, const device float2* rows,
                              texture2d<float> radii, texture2d<float> grain, texture2d<float> past, float r,
                              float a, float blur, float g, float2 plane) {
    float outer = kHorizonDeep * u.p[kHorizonDisk], around = a / kHorizonTurn;
    // Large clouds push the finer ones about, or it would look like a record.
    float wide = horizonGas(rows, grain, 0, r, around, blur);
    float push = r + 0.16 * wide + 0.05 * horizonGas(rows, grain, 1, r, around, blur);
    float large = 1.3 * wide + 1.5 * horizonGas(rows, grain, 2, push, around, blur)
                + 1.7 * horizonGas(rows, grain, 3, push, around, blur);
    float fine = 1.5 * horizonGas(rows, grain, 4, push, around, blur)
               + 1.3 * horizonGas(rows, grain, 5, push, around, blur);
    // A Drop melts the large streaks together. The camera is so close then that they would flash going by.
    // The fine ones do so only at more than this, or with a lot of Tilt, when the disk fills the window. At a
    // high Speed all of them smear a little.
    float gas = large + fine, open = saturate(u.p[kHorizonTilt] - 1.0), fast = 0.30 * saturate(f.pace - 1.5);
    float body = exp((1.25 - max(0.70 * f.blaze, fast)) * large
                     + (1.25 - fast + (0.4 - 1.2 * open) * f.blaze) * fine - 0.35 * f.blaze);
    float close = kHorizonInner - 0.55 * f.swell;
    float inside = smoothstep(close - 0.10 - 0.5 * blur, close + 0.50 + 0.5 * blur, r + 0.25 * wide);
    float end = r + 1.6 * wide;
    // Light and cover end together. Gas that glows over the violet of the sky is crimson.
    float edge = inside * smoothstep(outer * (1.0 - 0.10 * f.arch), outer * 0.45, end);
    float4 here = horizonRadius(radii, r, blur);
    // It is no hotter than it is bright: up to amber anywhere, and white or blue only where there is light
    // enough. White that is dim is gray, and the gas looked like ash.
    float shine = 1.2 * body * here.x * g * g;
    float heat = min((here.y + 0.15 * gas) * g + here.z, 0.50 + 0.50 * shine);
    HorizonGas out;
    // Thick nearly to its end. The thin pictures of the hole and of the disk's other side cross all of its
    // streaks, and where they shone through they looked like scratches. It is thinner where the arch under
    // the hole comes out below it.
    float2 thick = mix(float2(0.82, 0.98), float2(0.62, 0.92), f.arch) * outer;
    out.cover = 1.0 - exp(-(7.0 + 7.0 * body) * inside * smoothstep(thick.y, thick.x, end));
    // Next to none in a Build, and none right after a Drop, which has enough light of its own to flash with.
    float comets = 11.0 * (1.0 - exp(-4.0 * g * horizonComets(u, f, past, plane.x, a, plane.y)))
                 * (1.0 - f.blaze) * (1.0 - 0.90 * f.dark) * (1.0 - 0.90 * f.dark);
    out.light = edge * (horizonFire(u, heat) * body * here.x * g * g * 1.7
                      + horizonFire(u, heat + 0.45 * saturate(0.25 * comets)) * comets);
    return out;
}

// How much bluer and brighter the gas looks that comes toward us, `v` being one over its distance. All of it
// climbs out of the hole.
static float horizonBluer(float v, float spin) {
    return sqrt(max(1.0 - 1.5 * v, 0.0)) / (1.0 - sqrt(0.5 * v * v * v) * spin);
}

// ---- The front of the disk, from the side

// Where the camera goes through the plane, the front of the disk gets thinner than a pixel, and it was torn
// into dots or gone. Light is hardly bent between there and the camera, so where it is can be worked out, and
// it is never thinner than a line.
struct HorizonFront {
    // Where a pixel meets it, as a distance and an angle, and how much of the disk that pixel sees.
    float r, a, blur;
    float cover, bright;
};

// 1 where that is needed, because the front is only a few pixels high.
static float horizonThin(constant VizUniforms& u, constant HorizonFrame& f, float outer) {
    float high = abs(f.away.y) * f.away.w * 0.5 * u.resolution.y * f.right.w;
    high *= 1.0 / max(f.away.w - 0.9 * outer, 1.5) - 1.0 / (f.away.w - kHorizonInner);
    // The end of a smaller disk is further away and holds together longer. With the same limit for all of them the
    // smallest had a black cut at both ends in a small window.
    float size = min(u.p[kHorizonDisk], 1.0), few = 16.0 * size * size;
    return 1.0 - smoothstep(few, 2.0 * few, high);
}

static HorizonFront horizonFront(constant VizUniforms& u, constant HorizonFrame& f, float3 look,
                                 float outer) {
    HorizonFront front = {0.0, 0.0, 0.0, 0.0, 1.0};
    float pixel = length(float2(dfdx(look.y), dfdy(look.y)));
    // Seen from above: how far to the side of the hole the ray goes by, and after how long.
    float2 from = f.away.xz * f.away.w, way = normalize(look.xz);
    float side = from.x * way.y - from.y * way.x, middle = -dot(from, way);
    if (abs(side) > outer - 0.1 || middle < 0.0) return front;
    float near = 1.0 / max(middle - sqrt(outer * outer - side * side), 1.0);
    // Beside the hole, the front ends where the ray is a quarter of the way around it.
    float most = kHorizonInner * kHorizonInner, wide = side * side;
    float ends = middle + wide / middle * saturate(wide / most) - sqrt(max(most - wide, 0.0));
    float inner = 1.0 / max(ends, 1.0);
    // In pixels under the horizon, or over it if the camera is under the plane.
    float high = abs(f.away.y) * f.away.w / pixel;
    float below = (f.away.y < 0.0 ? look.y : -look.y) / pixel;
    float tall = 0.5 * high * (near - inner), thick = max(tall, 0.8 * max(u.resolution.y / 1200.0, 1.0));
    float at = (below - 0.5 * high * (near + inner)) / thick;
    front.cover = saturate(thick * (1.0 - abs(at)) + 0.5);
    front.bright = 1.0 + 2.0 * smoothstep(3.0, 0.5, tall);
    // A line has the light of what is close to the hole, not of the disk's dark end.
    float along = 1.0 / mix(inner, near, mix(0.15, saturate(0.5 + 0.5 * at), smoothstep(0.0, 1.6, tall)));
    float2 there = from + way * along;
    front.r = length(there);
    front.a = atan2(there.y, there.x);
    front.blur = 0.5 * (outer - max(abs(side), kHorizonInner)) / thick;
    return front;
}

// ---- The picture

fragment float4 horizonFragment(FSQuadOut in [[stage_in]],
                                constant VizUniforms& u [[buffer(0)]],
                                constant HorizonFrame& f [[buffer(3)]],
                                const device float2* rows [[buffer(4)]],
                                texture2d<float> paths [[texture(0)]],
                                texture2d<float> ends [[texture(1)]],
                                texture2d<float> grain [[texture(2)]],
                                texture2d<float> past [[texture(3)]],
                                texturecube<float> sky [[texture(4)]],
                                texture2d<float> radii [[texture(5)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 p = (in.uv * 2.0 - 1.0) * float2(u.resolution.x / u.resolution.y, 1.0) - float2(f.aimX, f.aimY);
    float3 away = f.away.xyz;
    float3 look = normalize(f.right.xyz * p.x + f.above.xyz * p.y - away * f.right.w);
    // The whole way of a ray lies in one plane, with the hole in it. `aside` is the other direction in there.
    float3 aside = look - dot(look, away) * away;
    float slant = max(length(aside), 1e-5);
    aside /= slant;
    float b = slant * f.above.w;

    // Where that plane cuts the plane of the disk, as an angle around the hole from the camera on. Behind
    // the hole the same ray can cut it once more, half a turn later.
    float over = away.y < 0.0 ? -1.0 : 1.0;
    float first = atan2(aside.y * over, away.y * over) + 0.5 * M_PI_F;
    float columns = float(paths.get_width());
    float column = (horizonColumn(b) * (columns - 1.0) + 0.5) / columns;
    float2 angle = float2(first, first + M_PI_F);
    float steep = length(float2(away.y, aside.y));
    float2 v = horizonPath(f, paths, column, b, angle);
    // Where the gas is higher than the plane, the ray meets it sooner.
    float2 flat = 1.0 / clamp(v, 0.05, 0.6), rough = abs(dfdx(flat)) + abs(dfdy(flat));
    // From near the plane the front of the disk is a few pixels high, and in the last one neighbors say too
    // little.
    float turned = 2.0 / (u.resolution.y * f.right.w * slant) * abs(away.y)
                 / max(away.y * away.y + aside.y * aside.y, 1e-6);
    float2 next = horizonPath(f, paths, column, b, angle + turned);
    rough.x = max(rough.x, abs(1.0 / clamp(next.x, 0.05, 0.6) - flat.x));
    float2 high = float2(horizonRadius(radii, flat.x, rough.x).w, horizonRadius(radii, flat.y, rough.y).w);
    // A ray that goes along the plane could meet it anywhere. The rings around the hole had notches there.
    high *= smoothstep(0.0, 0.30, steep);
    float2 sooner = asin(clamp(high / (flat * max(steep, 0.02)), 0.0, 0.9));
    // From within the plane a ray would have to go through the hill for that. So it never gets more than a
    // part of the way back to the camera. The front of the disk had a gap in it.
    float hill = sooner.x / (0.6 * first + 1e-4);
    sooner.x /= pow(1.0 + hill * hill * hill, 1.0 / 3.0);
    v = horizonPath(f, paths, column, b, angle + float2(-sooner.x, sooner.y) * over);
    float2 r = 1.0 / clamp(v, 0.02, 0.7);
    float2 rX = dfdx(r), rY = dfdy(r);

    // Where a ray goes that passes the hole.
    float end = ends.sample(smooth, float2(column, 0.5), level(0.0)).x * kHorizonReach;
    float3 far = cos(end) * away + sin(end) * aside;
    float3 farX = dfdx(far), farY = dfdy(far);

    float3 color = 0.0;
    float through = 1.0;
    float spin = b * (away.z * aside.x - away.x * aside.z);
    float3 place = cos(first) * away + sin(first) * aside;
    float a = atan2(place.z, place.x);
    float outer = kHorizonDeep * u.p[kHorizonDisk];
    float thin = horizonThin(u, f, outer), lined = 0.0;
    if (thin > 0.0) {
        HorizonFront front = horizonFront(u, f, look, outer);
        lined = thin * (1.0 - smoothstep(0.0, 0.3, front.cover));
        if (front.cover > 0.0) {
            HorizonGas gas = horizonDisk(u, f, rows, radii, grain, past, front.r, front.a, front.blur,
                                         horizonBluer(1.0 / front.r, spin), float2(front.r, front.blur));
            color += thin * front.cover * front.bright * gas.light;
            through *= 1.0 - thin * front.cover * gas.cover;
        }
    }
    for (int k = 0; k < 2; k++) {
        // Where a ring lifts the gas, neighbors can meet it at the same distance. Then `r` alone looks as if
        // nothing had to be filtered, and there were dotted lines.
        float level = 0.72 * rough[k], blur = max(length(float2(rX[k], rY[k])), level);
        // The table goes on after a ray has left for the sky, and comes back to distances that look like the
        // disk.
        if (angle[k] > end || r[k] > outer + 1.0 || r[k] < kHorizonInner - 0.9 - blur) continue;
        HorizonGas gas = horizonDisk(u, f, rows, radii, grain, past, r[k], a + float(k) * M_PI_F, blur,
                                     horizonBluer(v[k], spin), float2(flat[k], level));
        // Next to the hole a pixel sees half of the disk at once. Any one place of it would be a dot, and the
        // second image isn't drawn there at all: beside the hairline it was a few loose ticks.
        float off = b / kHorizonCritical, clear = smoothstep(1.08, 1.20, off);
        if (k == 0) clear = mix(1.0 - smoothstep(1.0, 4.0, rough.x), 1.0, clear);
        else if (flat.x < kHorizonInner) clear = smoothstep(1.17, 1.27, off);
        // The front of the disk is there already, as a line.
        if (k == 0 && first < 0.5 * M_PI_F) clear *= 1.0 - lined;
        color += through * clear * gas.light;
        through *= 1.0 - clear * gas.cover;
    }
    // It is brighter on the side where the light goes around toward us.
    float toward = 1.0 + 0.19 * spin;
    float rim = horizonRim(u, f, past, b, p, fwidth(b)) * toward * toward * 105.0;
    if (rim > 0.0) color += through * rim * horizonFire(u, max(0.72 * toward + horizonMood(f, 2.6), 0.55));
    if (b > kHorizonCritical && through > 0.01) {
        constexpr sampler finer(filter::linear, mip_filter::linear, address::clamp_to_edge);
        // A texel of the cube is so large in its middle.
        float texel = 2.0 / float(sky.get_width());
        float shrunk = max(length(farX), length(farY)) / texel;
        float2 clouds = sky.sample(finer, far, level(log2(max(shrunk, 1.0)))).xy;
        // All of the sky is there once more between the disk and the hole. That is the darkest place in the
        // picture, so only its stars are left there.
        float bright = clouds.x * clouds.x * smoothstep(1.1, 2.1, b / kHorizonCritical);
        // Blue where it is faint, and a little rose where it isn't.
        float3 tone = mix(mix(float3(0.02, 0.07, 0.26), float3(0.07, 0.06, 0.30), clouds.y),
                          float3(0.40, 0.19, 0.38), smoothstep(0.05, 0.80, bright));
        if (!isOwn(u)) tone = 0.40 * horizonLent(u, mix(0.75, 0.35, smoothstep(0.0, 0.7, bright)));
        float3 light = bright * tone * (0.45 + 0.55 * f.glow);
        float3 e1 = abs(far.y) < 0.9 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0);
        e1 = normalize(cross(far, e1));
        float3 e2 = cross(far, e1);
        float2 x = float2(dot(farX, e1), dot(farX, e2)), y = float2(dot(farY, e1), dot(farY, e2));
        const float own = 0.3e-7, pixel = 0.30;
        float3 spread = float3(own + pixel * (x.x * x.x + y.x * y.x), own + pixel * (x.y * x.y + y.y * y.y),
                               pixel * (x.x * x.y + y.x * y.y));
        float3 stars = horizonStars(far, e1, e2, spread, 97.0, 1, 1.0)
                     + horizonStars(far, e1, e2, spread, 83.0, 2, 1.0)
                     + horizonStars(far, e1, e2, spread, 31.0, 3, 12.0, 1.0e-7);
        light += stars * u.p[kHorizonStars] * (1.5 + 3.75 * bright)
               * smoothstep(1.005, 1.03, b / kHorizonCritical);
        color += through * light;
    }
    // The brightest places are white anyway. All they would do is to fill the hole with their glow.
    float most = max3(color.x, color.y, color.z);
    if (most > 1.5) color *= (1.5 + (most - 1.5) / (1.0 + (most - 1.5) / 3.5)) / most;
    return float4(color, 1.0);
}
