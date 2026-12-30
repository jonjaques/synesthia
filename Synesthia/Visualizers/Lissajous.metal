// Lissajous: an old oscilloscope that draws one note against another.
//
// Three beams, one for each third of the spectrum, each draw the figure of the interval that is played
// there. The figures are sums of waves that Oscilloscope.swift hands over, so they are always closed, and the
// sound itself shakes them (`frame.music.stereo`). A frame is made in three steps:
//
// 1. The phosphor, a texture that stays from one frame to the next. A little of its light goes, and the beams
//    add theirs. It has light and no colors: one channel for each beam.
// 2. The tube: the glass, the grid on it, what the phosphor remembers in the colors of this Section, and on
//    top of that the beams once more, as bright as they are at this moment.
// 3. The end that all pictures made of light have, HDRFinish: glow, film curve, sRGB.
//
// The beams are drawn as light and not as lines. A spot with soft edges runs along the figure at the speed of
// its waves, and every piece of the way gets the light that falls on it. So it is bright where the spot turns
// around and thin where it flies, there are no joints between the pieces, and a figure has the same light
// however long its line is.

#include "Shared.h"

// Option slots — must match LissajousVisualizer.Opt. Slot 1 is Afterglow, which `keeps` has in it.
constant int kScopeTube = 0;
constant int kScopeFocus = 2;
constant int kScopeGrid = 3;

constant int kScopeWaves = 6;  // Oscilloscope.waves
// Where the pieces of the three beams begin, and last those of their twins: LissajousVisualizer.pieces. The
// bass has nothing quick in it and the treble the most.
constant int kScopeFirst[4] = { 0, 300, 850, 1700 };
constant int kScopeRing = 300;

// Mirrored by Oscilloscope.Frame.
struct ScopeFrame {
    float4 size;
    float4 stretch;
    float4 apart;
    float4 light;
    float4 spot;
    float4 tremor;
    float4 start;
    float4 span;
    float4 fine;
    float tube;
    float was;
    float over;
    float keeps;
    float takes;
    float twin;
    float glow;
    float dark;
    float pixel;
    float struck;
};
static_assert(sizeof(ScopeFrame) == 192, "ScopeFrame must stay the same as Oscilloscope.Frame");

// ---- The tube

// The glass is round, so what is drawn on it bends outward. Places are from the middle of the picture, in
// half heights. `bend` is how far, and the corners stay where they are.
static inline float scopeBend(constant VizUniforms& u) { return 0.075 * u.p[kScopeTube]; }

static inline float2 scopeOnto(constant VizUniforms& u, float2 p) {
    float bend = scopeBend(u), aspect = u.resolution.x / u.resolution.y;
    return p * (1.0 + bend) / (1.0 + bend * dot(p, p) / (1.0 + aspect * aspect));
}

// And back: which place of a flat one is seen there. The root is in the denominator, because in the numerator it
// would be the difference of two numbers that are nearly the same, and the middle of the grid was frayed.
static inline float2 scopeOff(constant VizUniforms& u, float2 p) {
    float bend = scopeBend(u), aspect = u.resolution.x / u.resolution.y, b = 1.0 + bend;
    return p * 2.0 / (b + sqrt(max(b * b - 4.0 * bend * dot(p, p) / (1.0 + aspect * aspect), 0.0)));
}

// How far inside of the tube's rim, less than nothing outside of it.
static inline float scopeInside(constant VizUniforms& u, float2 p) {
    return -sdRoundBox(p, float2(u.resolution.x / u.resolution.y, 1.0) - 0.025, 0.17);
}

// How much light the glass lets through there. It dies in the rim, and so does everything that is drawn on it.
static inline float scopeEdge(float inside) { return smoothstep(0.0, 0.09, inside); }

// The color of a beam, 0 to 2 for bass, middle and treble, on tube 0 to 2: green, amber or blue. In another
// Palette than Own a tube is three places in it that lie next to each other.
static inline float3 scopeColor(constant VizUniforms& u, float which, int beam) {
    // All of them are as bright as each other for the eye, or one Section in three would be a dark one.
    const float3 own[9] = {
        { 0.05, 0.90, 0.32 }, { 0.57, 0.90, 0.20 }, { 0.28, 0.86, 0.92 },
        { 1.13, 0.51, 0.06 }, { 1.10, 0.78, 0.18 }, { 1.21, 0.55, 0.50 },
        { 0.24, 0.70, 1.40 }, { 0.18, 0.98, 1.16 }, { 0.84, 0.67, 1.18 } };
    // Where the tubes begin in Prism, Ember, Ocean, Violet, Mono, Own and Cover. Thirds of the way around would be
    // simpler, but every Palette has places in it that are gray or nearly black.
    const float3 first[7] = {
        { 0.40, 0.92, 0.66 }, { 0.98, 0.20, 0.40 }, { 0.62, 0.30, 0.46 }, { 0.44, 0.16, 0.66 },
        { 0.00, 0.33, 0.67 }, { 0.00, 0.33, 0.67 }, { 0.00, 0.33, 0.67 } };
    int tube = clamp(int(which + 0.5), 0, 2);
    if (isOwn(u)) { return own[3 * tube + beam]; }
    float3 color = max(cosPalette(first[clamp(int(u.palette + 0.5), 0, 6)][tube] + 0.12 * float(beam), u), 0.0);
    color /= max(max3(color.r, color.g, color.b), 0.05);
    // By the eye and not by the strongest channel. A pure blue at full strength is still dark, so it gets white.
    const float3 eye = float3(0.2126, 0.7152, 0.0722);
    float bright = dot(color, eye);
    color = mix(color, float3(1.0), max(0.35 - bright, 0.0) / (1.0 - 0.35 + max(0.35 - bright, 0.0)));
    return color * min(0.62 / dot(color, eye), 1.35);
}

// ---- The beams

// Without [[flat]], because in instanced strips the M6 leaves pieces out with it.
struct ScopeBeamOut {
    float4 position [[position]];
    // Along the piece from its beginning and across it, in widths of the spot, and how long it is in those.
    float2 place [[center_no_perspective]];
    float length [[center_no_perspective]];
    // How far away it was a frame ago, across it and in the same widths.
    float swept [[center_no_perspective]];
    float light [[center_no_perspective]];
    float inside [[center_no_perspective]];
    float beam [[center_no_perspective]];
    float3 color [[center_no_perspective]];
};

// How far a piece reaches beyond its line, in widths of the spot.
constant float kScopeReach = 2.8;

// The sound, so many samples ago, along a curve that is smooth between samples that are `wide` apart. Straight
// lines from one to the next make a tangle of spikes out of a cymbal.
static inline float2 scopeSound(texture2d<float> stereo, float ago, float wide) {
    float first = floor(ago / wide), f = ago / wide - first;
    float4 w = float4((1.0 - f) * (1.0 - f) * (1.0 - f), 4.0 - 6.0 * f * f + 3.0 * f * f * f,
                      1.0 + 3.0 * f + 3.0 * f * f - 3.0 * f * f * f, f * f * f) / 6.0;
    return w.x * stereoAgo(stereo, (first - 1.0) * wide) + w.y * stereoAgo(stereo, first * wide)
         + w.z * stereoAgo(stereo, (first + 1.0) * wide) + w.w * stereoAgo(stereo, (first + 2.0) * wide);
}

// How far the sound may take a beam from its figure, as a part of its size. Much more, and there are knots in it
// that nobody can read.
constant float kScopeMost[3] = { 0.0, 0.06, 0.08 };

// Where a beam is after `t` of its way around, 0 to 1, in x and y, and where the same place of it was a frame ago.
static inline float4 scopePoint(constant ScopeFrame& f, constant float4* figures, constant ScopeFrame& before,
                                constant float4* figuresBefore, texture2d<float> stereo, int beam, float t) {
    float2 p = 0.0, was = 0.0, way = 0.0;
    for (int wave = 0; wave < kScopeWaves; wave++) {
        float4 w = figures[beam * kScopeWaves + wave], b = figuresBefore[beam * kScopeWaves + wave];
        float c, turns = float(wave + 1);
        float s = sincos(6.2831853 * t * turns, c);
        p += float2(w.x * c + w.y * s, w.z * c + w.w * s);
        was += float2(b.x * c + b.y * s, b.z * c + b.w * s);
        way += turns * float2(w.y * c - w.x * s, w.w * c - w.z * s);
    }
    float2 wide = float2(f.stretch[beam], 1.0);
    p *= wide;
    was *= float2(before.stretch[beam], 1.0);
    way *= wide;
    if (beam > 0) {
        // The sound shakes it, without what is slower than this beam. Only across its way, or it would run back over
        // itself and make beads. So the left moves it where it goes up and down, and the right where it goes
        // sideways. The slow corners stay clean, and so does the place where the way begins and ends.
        float ago = f.start[beam] - t * f.span[beam], fine = f.fine[beam];
        float2 rough = scopeSound(stereo, ago, fine / 3.0)
                     - 0.5 * (scopeSound(stereo, ago - fine, fine / 3.0) + scopeSound(stereo, ago + fine, fine / 3.0));
        float2 across = float2(-way.y, way.x) / (length(way) + 0.7);
        float far = dot(rough, across) * f.tremor[beam] * smoothstep(0.0, 0.08, min(t, 1.0 - t));
        float2 shaken = across * far / (1.0 + abs(far) / kScopeMost[beam]);
        p += shaken;
        was += shaken;
    }
    return float4(p * f.size[beam] + float2(f.apart[beam], 0.0),
                  was * before.size[beam] + float2(before.apart[beam], 0.0));
}

vertex ScopeBeamOut scopeBeamVertex(uint corner [[vertex_id]], uint piece [[instance_id]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant ScopeFrame& f [[buffer(3)]],
                                    constant float4* figures [[buffer(4)]],
                                    constant ScopeFrame& before [[buffer(5)]],
                                    constant float4* figuresBefore [[buffer(6)]],
                                    texture2d<float> stereo [[texture(0)]]) {
    int all = kScopeFirst[3], side = int(piece) / all, place = int(piece) % all;
    int beam = side > 1 ? 3 : place >= kScopeFirst[2] ? 2 : place >= kScopeFirst[1] ? 1 : 0;
    int count = beam == 3 ? kScopeRing : kScopeFirst[beam + 1] - kScopeFirst[beam];
    if (beam < 3) { place -= kScopeFirst[beam]; }
    float t0 = float(place) / float(count), t1 = float(place + 1) / float(count);
    float4 from, to;
    if (beam == 3) {
        float4 size = float4(f.stretch.w, 1.0, before.stretch.w, 1.0) * float4(float2(f.size.w), float2(before.size.w));
        from = size * float2(cos(6.2831853 * t0), sin(6.2831853 * t0)).xyxy;
        to = size * float2(cos(6.2831853 * t1), sin(6.2831853 * t1)).xyxy;
    } else {
        float4 mirror = float4(side == 1 ? -1.0 : 1.0, 1.0, side == 1 ? -1.0 : 1.0, 1.0);
        from = scopePoint(f, figures, before, figuresBefore, stereo, beam, t0) * mirror;
        to = scopePoint(f, figures, before, figuresBefore, stereo, beam, t1) * mirror;
    }
    float2 a = scopeOnto(u, from.xy), b = scopeOnto(u, to.xy);

    // Never less than a pixel wide, or it would come and go between two of them.
    float spot = max(f.spot[beam] * u.p[kScopeFocus], 0.8 * f.pixel);
    float length = max(distance(a, b), 1e-5);
    float2 along = (b - a) / length, across = float2(-along.y, along.x);
    float reach = kScopeReach * spot;
    float swept = 0.5 * dot(scopeOnto(u, from.zw) - a + scopeOnto(u, to.zw) - b, across);
    float2 way = float2(corner & 1 ? length + reach : -reach,
                        corner & 2 ? reach + max(swept, 0.0) : min(swept, 0.0) - reach);
    float2 p = a + along * way.x + across * way.y;

    ScopeBeamOut out;
    out.position = float4(p.x * u.resolution.y / u.resolution.x, p.y, 0.0, 1.0);
    out.place = way / spot;
    out.length = length / spot;
    out.swept = swept / spot;
    out.inside = scopeInside(u, p);
    out.beam = float(beam);
    out.color = mix(scopeColor(u, f.tube, beam % 3), float3(1.0), 0.05);
    float light = f.light[beam] * (beam == 3 ? 1.0 : mix(1.0, 0.75, f.twin) * (side == 1 ? f.twin : 1.0));
    // The light of one piece, on the area that the spot has. The factor is by eye: with it only the places where
    // the spot turns around get nearly white.
    out.light = light * 0.0045 / float(count) / (spot * spot);
    return out;
}

// Good to a thousandth.
static inline float scopeErf(float x) {
    float a = abs(x), t = 1.0 / (1.0 + 0.47047 * a);
    return sign(x) * (1.0 - t * (0.3480242 + t * (-0.0958798 + t * 0.7478556)) * exp(-a * a));
}

// How much light a pixel got while the spot came past: the sum of all the places it was at, along the line and, where
// the line has moved since the last frame, on the way from there to here as well. Without that the phosphor showed one
// line for every frame while a figure grew.
static inline float scopeLight(ScopeBeamOut in) {
    // Less what would be left at the edge, or one could see it.
    float across = max(exp(-0.5 * in.place.y * in.place.y) - 0.02, 0.0), far = abs(in.swept);
    if (far > 0.2) {
        across = (scopeErf(in.place.y * 0.70710678) - scopeErf((in.place.y - in.swept) * 0.70710678)) / in.swept;
        across = max(across * 1.2533 - 0.02 / (1.0 + far), 0.0);
    }
    float along = scopeErf(in.place.x * 0.70710678) - scopeErf((in.place.x - in.length) * 0.70710678);
    return in.light * across * along * 0.5 * 2.5066 / in.length;
}

// ---- 1. The phosphor

fragment float4 scopeKeepFragment(FSQuadOut in [[stage_in]], constant ScopeFrame& f [[buffer(3)]]) {
    return float4(f.keeps);
}

fragment float4 scopeCopyFragment(FSQuadOut in [[stage_in]], texture2d<float> from [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    return from.sample(smooth, float2(in.uv.x, 1.0 - in.uv.y));
}

fragment float4 scopeBurnFragment(ScopeBeamOut in [[stage_in]], constant ScopeFrame& f [[buffer(3)]]) {
    float light = scopeLight(in) * f.takes;
    int beam = int(in.beam + 0.5) % 3;
    return float4(beam == 0 ? light : 0.0, beam == 1 ? light : 0.0, beam == 2 ? light : 0.0, 0.0);
}

// ---- 2. The tube

fragment float4 scopeTraceFragment(ScopeBeamOut in [[stage_in]]) {
    return float4(scopeLight(in) * scopeEdge(in.inside) * in.color, 1.0);
}

struct ScopeGlassOut {
    float4 position [[position]];
    float2 uv [[center_no_perspective]];
    float3 low [[center_no_perspective]];
    float3 middle [[center_no_perspective]];
    float3 high [[center_no_perspective]];
};

// The colors are the same everywhere, so nobody asks for them again at every pixel.
vertex ScopeGlassOut scopeGlassVertex(uint corner [[vertex_id]], constant VizUniforms& u [[buffer(0)]],
                                      constant ScopeFrame& f [[buffer(3)]]) {
    ScopeGlassOut out;
    out.uv = float2((corner << 1) & 2, corner & 2);
    out.position = float4(out.uv * 2.0 - 1.0, 0.0, 1.0);
    out.low = mix(scopeColor(u, f.was, 0), scopeColor(u, f.tube, 0), f.over);
    out.middle = mix(scopeColor(u, f.was, 1), scopeColor(u, f.tube, 1), f.over);
    out.high = mix(scopeColor(u, f.was, 2), scopeColor(u, f.tube, 2), f.over);
    return out;
}

// What so much light looks like: deep while there is little of it.
static inline float3 scopeGlow(float light, float3 color) {
    return light * mix(color * color * 0.9, color, smoothstep(0.0, 0.6, light));
}

fragment float4 scopeGlassFragment(ScopeGlassOut in [[stage_in]], constant VizUniforms& u [[buffer(0)]],
                                   constant ScopeFrame& f [[buffer(3)]],
                                   texture2d<float> phosphor [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float aspect = u.resolution.x / u.resolution.y;
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 seen = (in.uv * 2.0 - 1.0) * float2(aspect, 1.0);
    float2 p = scopeOff(u, seen);

    float3 burnt = phosphor.sample(smooth, uv).rgb;
    float3 light = scopeGlow(burnt.x, in.low) + scopeGlow(burnt.y, in.middle) + scopeGlow(burnt.z, in.high);
    // The same once more, very faintly, from the back of the thick glass.
    float3 ghost = phosphor.sample(smooth, 0.5 + (uv - 0.5) * 0.9 + float2(0.0, 0.012)).rgb;
    light += 0.05 * u.p[kScopeTube] * (ghost.x * in.low + ghost.y * in.middle + ghost.z * in.high);

    // The glass itself.
    float middle = exp(-1.6 * dot(p, p));
    light += in.low * (0.008 + 0.022 * f.glow) * (0.25 + middle);

    // The grid, eight squares high, and small marks along its axes.
    float2 cells = p * 4.0, wide = fwidth(cells);
    float2 lines = abs(cells - round(cells)) / wide;
    float2 thin = saturate(1.3 - lines);
    float2 axis = step(abs(round(cells)), 0.5) * thin;
    float2 marks = abs(cells * 5.0 - round(cells * 5.0)) / (5.0 * wide);
    float tick = max(saturate(1.3 - marks.x) * step(abs(cells.y), 0.12),
                     saturate(1.3 - marks.y) * step(abs(cells.x), 0.12));
    float grid = max(max(thin.x, thin.y) * 0.45, max(max(axis.x, axis.y), tick) * 0.9);
    light += mix(in.low, float3(0.6), 0.35) * grid * u.p[kScopeGrid] * (0.045 + 0.03 * f.glow)
           * (1.0 - 0.6 * f.dark);

    // Its rim, which catches the light of the tube. The ring of a Drop dies there, and where it gets to it the rim
    // lights up for a tenth of a second.
    float inside = scopeInside(u, seen);
    light *= scopeEdge(inside);
    float since = (f.size.w - length(p)) / 2.2;  // Oscilloscope.burstSpeed
    float struck = f.struck * smoothstep(-0.03, 0.02, since) * exp(-10.0 * max(since, 0.0));
    light += in.low * exp(-pow(abs(inside - 0.004) / 0.007, 2.0))
           * ((0.015 + 0.03 * f.glow) * (0.25 + 0.75 * smoothstep(0.4, 1.0, abs(seen.y))) + 0.9 * struck);
    light += in.low * 0.3 * struck * smoothstep(0.0, 0.01, inside) * exp(-inside / 0.06);
    // And at the top a lamp of the room it stands in: a crescent over the bulge of the glass, sharp at its upper edge
    // and soft at the lower one. In a dark tube it is dimmer, or it would be the brightest thing there.
    float across = p.x / (0.66 * aspect), deep = max(1.0 - across * across, 0.0);
    float under = 0.9 - 0.2 * across * across - p.y;
    float mirror = smoothstep(0.0, 0.012, under) * exp(-under / (0.02 + 0.07 * deep)) * deep * deep;
    light += mirror * u.p[kScopeTube] * mix(0.025, 0.05, saturate(2.0 * f.glow))
           * mix(float3(0.65, 0.8, 1.0), in.low, 0.4) * scopeEdge(inside);
    return float4(light, 1.0);
}
