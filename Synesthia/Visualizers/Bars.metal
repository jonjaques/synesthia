// Bars: a machine for measuring sound, photographed at night. `Faceplate` says where everything is, and
// `MeterBridge` what its instruments show, where the light stands and from where one looks at it.
//
// A frame is made in five passes:
//
// 1. `barsMatrixFragment` works out the light of every segment of the display, one pixel each.
// 2. `barsTraceVertex` draws the newest sound onto the phosphor of the scope, which remembers it for a
//    moment.
// 3. `barsLightFragment` puts whatever gives off light on the front of the machine into a small picture of
//    it, with all its smaller sizes. That is where everything else gets that light from: a small size is what
//    a rough surface sees, or one that is far away.
// 4. The machine itself, from the back to the front, with the light of its lamps on the metal around them.
//    Its parts are solids that a vertex function makes from an outline and a profile (`barsSolidVertex`), so
//    that a knob covers what is behind it and an edge has a side. What is behind an opening (the needles, the
//    scope) is a window: the fragment follows the ray on into it.
// 5. `barsLensFragment` puts out of focus what isn't as far away as the middle of the display. How far a
//    pixel is away follows from where it is, because there is a plane for everything here, so it needs no
//    depths.
//
// After that comes `HDRFinish`. The unit is the height of the picture at the front of the machine, which is
// at z = 0. x goes to the right, y up and z to the camera.

#include "Shared.h"

// Must match BarsVisualizer.Opt.
constant int kBarsPeaks = 2;

// Must match Engraving.
constant float kBarsTurn = 1.60;
constant float kBarsPivot = -1.22;
constant float kBarsNeedle = 1.80;

// Mirrored by MeterBridge.Frame, which says what each of them is.
struct BarsFrame {
    float4 eye;
    float4 right;
    float4 up;
    float4 ahead;
    float4 plate;
    float4 display;
    float4 field;
    float3 needles;
    float4 lamps;
    float4 row;
    float4 key;
    float4 matrix;
    float4 act;
    float4 hue;
    float3 knobs;
    float4 desk;
};
static_assert(sizeof(BarsFrame) == 16 * 16, "BarsFrame must stay byte-identical to MeterBridge.Frame");

// One part of the machine. Mirrored by BarsVisualizer.Solid.
struct BarsSolid {
    float4 box;    // the middle of its outline, and half of the width and the height
    float4 shape;  // the radius of its corners, its number, how tall it is, and which profile it has
};

// Mirrored by Engraving.Label.
struct BarsLabel {
    float4 place;
    float4 texels;
    float4 look;
};

constant float3 kBarsWeights = float3(0.2126, 0.7152, 0.0722);

// ---- Solids
//
// A profile goes from the outer edge inward: how far in, and how high above the front.
constant float2 kBarsRings[] = {
    // 0, the case behind the front
    float2(0.006, -0.62), float2(0.006, -0.026),
    // 2, the front, 9 mm thick with a cut edge
    float2(0.0, -0.034), float2(0.0, -0.0042), float2(0.0042, 0.0),
    // 5, the frame of a needle or of the scope
    float2(0.0, 0.0), float2(0.0, 0.0065), float2(0.0028, 0.0100), float2(0.0085, 0.0100),
    float2(0.0120, 0.0065),
    float2(0.0120, 0.0),
    // 11, the slab of glass
    float2(0.0, 0.0), float2(0.0, 0.0095), float2(0.0075, 0.0150),
    // 14, a knob on its skirt
    float2(-0.0070, 0.0), float2(-0.0070, 0.0040), float2(-0.0020, 0.0060), float2(0.0, 0.0065),
    float2(0.0, 0.0500),
    float2(0.0050, 0.0560),
    // 20, a screw
    float2(0.0, 0.0), float2(0.0, 0.0030), float2(0.0014, 0.0042),
    // 23, the frame of a lamp
    float2(0.0, 0.0), float2(0.0, 0.0050), float2(0.0014, 0.0066), float2(0.0034, 0.0066),
    float2(0.0042, 0.0030),
};
constant int kBarsFirstRing[] = {0, 2, 5, 11, 14, 20, 23, 28};
// Points around an outline, a quarter of them in each corner. Mirrored by BarsVisualizer.outline.
constant int kBarsOutline = 96;

struct BarsPoint {
    float4 position [[position]];
    float3 p;
    float3 n;
    float2 inside;  // from the middle of the solid
    float2 reach;   // half the width and the height of its outline, at the outer edge
    float which;
};

static inline float4 barsProject(float3 p, constant BarsFrame& f) {
    float3 d = p - f.eye.xyz;
    float z = dot(d, f.ahead.xyz);
    return float4(dot(d, f.right.xyz) * f.right.w, dot(d, f.up.xyz) * f.up.w, 0.5 * z, z);
}

static inline float3 barsOnOutline(constant BarsSolid& solid, int k, float2 ring, thread float2& outward) {
    int corner = (k % kBarsOutline) / (kBarsOutline / 4);
    float step = float(k % (kBarsOutline / 4)) / float(kBarsOutline / 4 - 1);
    outward = float2(cospi(0.5 * (float(corner) + step)), sinpi(0.5 * (float(corner) + step)));
    float2 reach = solid.box.zw - ring.x;
    float radius = clamp(solid.shape.x - ring.x, 0.0, min(reach.x, reach.y));
    float2 side = float2(corner == 0 || corner == 3 ? 1.0 : -1.0, corner < 2 ? 1.0 : -1.0);
    return float3(solid.box.xy + side * (reach - radius) + radius * outward, ring.y);
}

static inline BarsPoint barsPoint(constant BarsSolid& solid, float3 p, float3 n, constant BarsFrame& f) {
    BarsPoint out;
    out.position = barsProject(p, f);
    out.p = p;
    out.n = n;
    out.inside = p.xy - solid.box.xy;
    out.reach = solid.box.zw;
    out.which = solid.shape.y;
    return out;
}

// The sides: a strip around the outline for each part of the profile, and as many of those for each solid.
vertex BarsPoint barsSolidVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 constant BarsFrame& f [[buffer(3)]],
                                 constant BarsSolid* solids [[buffer(4)]]) {
    int kind = int(solids[0].shape.w);
    int parts = kBarsFirstRing[kind + 1] - kBarsFirstRing[kind] - 1;
    constant BarsSolid& solid = solids[int(iid) / parts];
    int first = kBarsFirstRing[kind] + int(iid) % parts;
    float2 from = kBarsRings[first], to = kBarsRings[first + 1];
    float2 outward;
    float3 p = barsOnOutline(solid, int(vid / 2), vid % 2 == 0 ? from : to, outward);
    float2 rise = to - from;
    return barsPoint(solid, p, normalize(float3(outward * rise.y, rise.x)), f);
}

// The flat top, which is convex: from side to side across the outline.
vertex BarsPoint barsTopVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                               constant BarsFrame& f [[buffer(3)]],
                               constant BarsSolid* solids [[buffer(4)]]) {
    constant BarsSolid& solid = solids[iid];
    int k = int(vid + 1) / 2;
    k = vid % 2 == 1 ? k : kBarsOutline - k;
    float2 outward;
    float3 p = barsOnOutline(solid, k, kBarsRings[kBarsFirstRing[int(solid.shape.w) + 1] - 1], outward);
    return barsPoint(solid, p, float3(0.0, 0.0, 1.0), f);
}

// A rectangle on the front, for a window in it or a lamp on it.
vertex BarsPoint barsQuadVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                constant BarsFrame& f [[buffer(3)]],
                                constant BarsSolid* solids [[buffer(4)]]) {
    constant BarsSolid& solid = solids[iid];
    float2 corner = float2(vid % 2 == 0 ? -1.0 : 1.0, vid < 2 ? -1.0 : 1.0);
    float3 p = float3(solid.box.xy + corner * solid.box.zw, solid.shape.z);
    return barsPoint(solid, p, float3(0.0, 0.0, 1.0), f);
}

// ---- Light

// A box as wide as 2 `w` seen through a blur that reaches `s` to either side.
static inline float barsSoft(float a, float w, float s) {
    return (clamp(a + w, -s, s) - clamp(a - w, -s, s)) / (2.0 * s);
}

constant float3 kBarsKey = float3(1.00, 0.95, 0.88);
constant float3 kBarsWindow = float3(0.50, 0.70, 1.00);
constant float3 kBarsWindowAt = float3(2.3, 0.75, 1.1);
// What is left where none of the lights gets to.
constant float3 kBarsFill = float3(0.026, 0.030, 0.038);

// What a smooth surface at `p` sees in the direction `r`: the studio light, a window far to the right, and a
// dark room. The rougher it is, the larger `blur`.
static inline float3 barsRoom(float3 p, float3 r, float blur, constant BarsFrame& f) {
    float3 light = mix(float3(0.006, 0.007, 0.010), float3(0.030, 0.032, 0.040), smoothstep(-0.4, 1.0, r.y));
    float3 lamps[2] = {f.key.xyz, kBarsWindowAt};
    float2 halves[2] = {float2(0.55, 0.36), float2(0.16, 0.70)};
    float3 colors[2] = {kBarsKey * (5.0 * f.key.w), kBarsWindow * 1.3};
    for (int i = 0; i < 2; i++) {
        float3 way = lamps[i] - p;
        float away = length(way);
        float3 d = way / away;
        float c = dot(r, d);
        if (c <= 0.05) { continue; }
        float3 x = normalize(float3(d.z, 0.0, -d.x)), y = cross(d, x);
        float2 a = float2(dot(r, x), dot(r, y)) / c, w = halves[i] / away;
        light += colors[i] * barsSoft(a.x, w.x, blur) * barsSoft(a.y, w.y, blur);
    }
    return light;
}

// What a brushed metal shows of the same two lights. Along `t`, the way it was brushed, it is nearly a
// mirror, and across it scatters widely, so a light becomes a streak across the scratches. After G. Ward's
// "Measuring and modeling anisotropic reflection" (1992), with a light that has a size.
static inline float3 barsBrushed(float3 p, float3 n, float3 t, float3 v, float2 rough,
                                 constant BarsFrame& f) {
    float3 b = cross(n, t);
    float3 light = 0.0;
    float3 lamps[2] = {f.key.xyz, kBarsWindowAt};
    float2 halves[2] = {float2(0.085, 0.06), float2(0.035, 0.13)};
    float3 colors[2] = {kBarsKey * (5.0 * f.key.w), kBarsWindow * 1.3};
    for (int i = 0; i < 2; i++) {
        float3 h = normalize(normalize(lamps[i] - p) + v);
        float up = max(dot(h, n), 0.02);
        float2 wide = sqrt(rough * rough + halves[i] * halves[i]);
        float2 s = float2(dot(h, t), dot(h, b)) / (up * wide);
        light += colors[i] * exp(-dot(s, s)) * (halves[i].x * halves[i].y / (wide.x * wide.y));
    }
    return light;
}

static inline float2 barsOnMap(float2 p, constant BarsFrame& f) {
    float2 uv = (p - f.plate.xy) / (2.0 * f.plate.zw) + 0.5;
    return float2(uv.x, 1.0 - uv.y);
}

constexpr sampler barsMapSampler(filter::linear, mip_filter::linear, address::clamp_to_edge);

// The light that the front gives off around `p`, over a spot that is about 0.0015 · 2^size wide.
static inline float3 barsShine(texture2d<float> map, float2 p, float size, constant BarsFrame& f) {
    return map.sample(barsMapSampler, barsOnMap(p, f), level(size)).rgb;
}

// The same without the corners that a small size has when it is drawn large.
static inline float3 barsSoftShine(texture2d<float> map, float2 p, float size, constant BarsFrame& f) {
    float2 step = 0.5 * exp2(size) / float2(map.get_width(), map.get_height());
    float2 uv = barsOnMap(p, f);
    float3 light = 0.0;
    for (int i = 0; i < 4; i++) {
        float2 corner = float2(i % 2 == 0 ? -1.0 : 1.0, i < 2 ? -1.0 : 1.0);
        light += map.sample(barsMapSampler, uv + step * corner, level(size)).rgb;
    }
    return 0.25 * light;
}

// ---- Colors

// Where the three sets of colors are in each of the cosine Palettes and in that of a cover: the foot of a
// column, its top, and what is loud. A step of the same length in all of them ended up where a Palette is
// nearly black, or in colors that it doesn't seem to have.
constant float3 kBarsPlaces[7][3] = {
    {float3(0.60, 0.46, 0.13), float3(0.70, 0.83, 0.08), float3(0.30, 0.17, 0.80)},  // Prism
    {float3(0.20, 0.08, 0.27), float3(0.31, 0.23, 0.05), float3(0.47, 0.42, 0.09)},  // Ember
    {float3(0.55, 0.67, 0.93), float3(0.31, 0.70, 0.90), float3(0.47, 0.56, 0.72)},  // Ocean
    {float3(0.54, 0.45, 0.19), float3(0.68, 0.80, 0.43), float3(0.59, 0.51, 0.27)},  // Violet
    {float3(0.42, 0.02, 0.00), float3(0.42, 0.02, 0.00), float3(0.42, 0.02, 0.00)},  // Mono
    {0.0, 0.0, 0.0},  // Own, below
    {float3(0.00, 0.25, 0.50), float3(0.25, 0.50, 0.75), float3(0.50, 0.75, 0.00)},  // Cover
};

// A color with this much light. One that would have to be too strong for that gets half of what is missing
// as white, so that red and blue stay what they are and nobody has to look for them.
static inline float3 barsLit(float3 color, float light) {
    color = max(color, 0.01);
    color *= min(light / dot(color, kBarsWeights), 1.35 / max3(color.r, color.g, color.b));
    return color + 0.5 * (light - dot(color, kBarsWeights));
}

// The colors of the display. There are three sets of them, and a Section takes the next. `t` goes from the
// bottom of a column to its top, and what is loud has a color of its own. All sets have about the same light,
// or the room would get darker when a Drop changes them.
static inline float3 barsInk(constant VizUniforms& u, float set, float t) {
    // The last 10 dB. All of a segment has one color or the other, or the first loud one would be a dirty
    // white.
    float over = step(0.835, t);
    int which = clamp(int(set + 0.5), 0, 2);
    float3 low, high, loud;
    if (isOwn(u)) {
        low = which == 0 ? float3(0.010, 0.40, 0.47) : which == 1 ? float3(0.90, 0.21, 0.012)
            : float3(0.11, 0.29, 1.25);
        high = which == 0 ? float3(0.05, 0.88, 0.69) : which == 1 ? float3(1.06, 0.55, 0.08)
            : float3(0.18, 0.58, 1.42);
        loud = which == 0 ? float3(1.00, 0.19, 0.03) : which == 1 ? float3(0.62, 0.92, 1.00)
            : float3(1.00, 0.20, 0.36);
    } else {
        float3 at = kBarsPlaces[clamp(int(u.palette + 0.5), 0, 6)][which];
        low = barsLit(cosPalette(at.x, u), 0.26);
        high = barsLit(cosPalette(at.y, u), 0.62);
        loud = barsLit(cosPalette(at.z, u), 0.80);
    }
    return mix(mix(low, high, smoothstep(0.0, 0.85, t)), loud, over);
}

// The same in the set that is on, for the lamps and the scope. They change over halfway through.
static inline float3 barsGlow(constant VizUniforms& u, constant BarsFrame& f, float t) {
    return barsInk(u, f.act.z > 0.5 ? f.hue.x : f.hue.y, t);
}

// The paper of the needles, lit from behind by two small bulbs.
static inline float3 barsPaper(constant VizUniforms& u) {
    float3 warm = float3(1.00, 0.52, 0.17);
    if (isOwn(u)) { return warm; }
    float3 color = max(cosPalette(0.12, u), 0.05);
    color /= max(dot(color, kBarsWeights), 0.1);
    float gray = 1.0 - saturate(length(color - dot(color, float3(1.0 / 3.0))));
    return mix(mix(warm, float3(0.80, 0.78, 0.74), gray), 0.62 * color, 0.28);
}

// How much of the light of those bulbs gets to a place on the paper, in halves of its height from its middle.
static inline float barsBehind(float2 m) {
    float2 toBulb = float2(fabs(m.x) - 0.75, m.y + 1.05);
    return 0.17 + 1.55 * exp(-1.30 * dot(toBulb, toBulb)) + 0.30 * exp(-0.8 * dot(m, m));
}

// ---- 1. The light of every segment

// Whether `x`, 0 to 1 along the display, shows the new layout yet. That opens from the middle like a shutter,
// and the scale beside the display goes with the last column. A column has one of the two and never both, or
// it would show two heights at once.
static inline bool barsIsNew(constant BarsFrame& f, float x) {
    return f.act.z >= min(fabs(2.0 * x - 1.0), 1.0);
}

// How much of the segment `row` something covers that is one segment high and has its middle at `at`.
static inline float barsCover(float row, float at) {
    return saturate(0.5 + 4.0 * (0.5 - fabs(row + 0.5 - at)));
}

// The loudest that a column was while the row `row` was the newest, counted from the bottom. `live` is how
// loud it is now. It reads what is written in `past` and nothing between two bands or two moments, because
// this is a column of the display too, and has to show what all the others would have.
static inline float barsHeardIn(constant VizUniforms& u, constant BarsFrame& f, float row, float column,
                                float live, texture2d<float> past) {
    // The bands of a column, as in MeterBridge.bands.
    int count = int(f.matrix.x), first = int(column) * 64 / count;
    int end = max((int(column) + 1) * 64 / count, first + 1);
    // From where this row began to where the next one did, in sixteenths of a beat. For the newest one, to
    // now.
    float now = f.act.w - f.matrix.w;
    int from = int(rint((now - row * f.hue.z) * 16.0));
    int to = row < 0.5 ? int(floor(f.act.w * 16.0)) + 1 : int(rint((now - (row - 1.0) * f.hue.z) * 16.0));
    float v = 0.0;
    for (int at = from; at < min(to, from + 32); at++) {
        // `past` goes in a circle, and ends with its first row once more.
        uint place = uint(at + 2048) % 1024;
        for (int band = first; band < end; band++) { v = max(v, past.read(uint2(band, place)).x); }
    }
    v = heard(u, v);
    return row < 0.5 ? max(v, live) : v;
}

static float3 barsSegment(constant VizUniforms& u, constant BarsFrame& f, float4 column, float2 at,
                          float layout, float set, texture2d<float> past) {
    float rows = f.matrix.y, row = at.y;
    float value = column.x, peak = column.y;
    bool hasPeak = u.p[kBarsPeaks] > 0.01;
    if (layout > 1.5) {
        // The past goes up from the bottom, a row at a time: all of a row is what was loudest in its half
        // beat. If it glided, every row would be a mix of two moments and nothing in it would have an edge.
        float v = barsHeardIn(u, f, row, at.x, column.z, past);
        // What is louder than in the row before it has just been struck, and that is what one looks for. What
        // only goes on is its tail.
        float struck = smoothstep(0.0, 0.10, v - barsHeardIn(u, f, row + 1.0, at.x, 0.0, past));
        float old = row < 0.5 ? 1.4 : mix(1.0, 0.42, row / rows);
        float3 light = barsInk(u, set, v)
            * (1.8 * pow(smoothstep(0.15, 0.95, v), 1.6) * mix(0.07, 1.0, struck) * old);
        // The line of the peaks belongs to a Drop here and says nothing about how loud it was.
        float top = row > rows - 1.5 && hasPeak ? f.row.w : 0.0;
        return max(light, barsInk(u, set, 1.0) * (1.15 * top));
    }
    float from = row, high = rows;
    if (layout > 0.5) {
        high = 0.5 * rows;
        from = fabs(row + 0.5 - high) - 0.5;
    }
    float3 ink = barsInk(u, set, saturate((from + 0.5) / high));
    // With an odd number of rows the middle one belongs to both halves, and half of it is all that each has.
    float first = max(from, 0.0);
    float light = saturate((value * high - first) / (from + 1.0 - first));
    // The top is what one reads, so that is where the light is, and what is below it gets darker. The light
    // takes longer to come down than the column does.
    float below = max(column.w - (from + 1.0) / high, 0.0);
    light *= mix(0.17, 1.25, exp(-8.0 * below));
    if (hasPeak) {
        // The peak is at the upper edge of the segment that it lights. One higher, and every column would
        // read one segment too much for as long as its peak rests on it.
        float cap = barsCover(from, clamp(peak * high - 0.5, 0.5, high - 0.5)) * smoothstep(0.01, 0.04, peak);
        // With a Drop all of them are at the top in the next frame. As a cut to other bars in other colors that
        // was 26 of 100 for macOS's detector at a low Sensitivity, so the line comes up within a tenth of a bar.
        float up = 1.0 - smoothstep(0.8, 1.0, f.hue.w);
        light = max(light, 1.25 * cap * up);
    }
    return ink * light;
}

fragment float4 barsMatrixFragment(FSQuadOut in [[stage_in]], constant VizUniforms& u [[buffer(0)]],
                                   constant BarsFrame& f [[buffer(3)]],
                                   constant float4* columns [[buffer(5)]],
                                   texture2d<float> past [[texture(0)]]) {
    float2 at = floor(in.position.xy);
    if (at.x >= f.matrix.x || at.y >= f.matrix.y) { return 0.0; }
    bool isNew = barsIsNew(f, (at.x + 0.5) / f.matrix.x);
    float2 shows = isNew ? float2(f.act.x, f.hue.x) : float2(f.act.y, f.hue.y);
    return float4(barsSegment(u, f, columns[int(at.x)], at, shows.x, shows.y, past), 1.0);
}

// ---- 2. The scope

struct BarsTrace {
    float4 position [[position]];
    float across;
    float light;
};

// The newest samples, left against right and turned by 45 degrees: a mono sound is an upright line, and the
// wider it is, the wider the figure. `trace` and `points` are those of MeterBridge.Trace.
vertex BarsTrace barsTraceVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 constant float3& trace [[buffer(0)]],
                                 constant half2* points [[buffer(1)]]) {
    float2 ends[2];
    for (uint i = 0; i < 2; i++) {
        float2 s = float2(points[iid + i]) * trace.x;
        float2 p = float2(s.y - s.x, s.x + s.y) * 0.7071;
        // It never leaves the tube, and what is loud goes on getting larger. Where it just ended at the edge,
        // every kick had a flat cap at either end.
        ends[i] = p * 0.94 / (length(p) + 0.47);
    }
    float2 way = ends[1] - ends[0];
    float len = length(way);
    float2 along = len > 1e-5 ? way / len : float2(1.0, 0.0);
    float side = vid % 2 == 0 ? -1.0 : 1.0;
    float wide = trace.y;
    float2 p = ends[vid < 2 ? 0 : 1]
        + wide * (float2(-along.y, along.x) * side + along * (vid < 2 ? -1.0 : 1.0));
    BarsTrace out;
    out.position = float4(p, 0.5, 1.0);
    out.across = side;
    // The faster the beam, the less of its light a place gets.
    out.light = trace.z * wide / (wide + 0.35 * len);
    return out;
}

fragment float4 barsTraceFragment(BarsTrace in [[stage_in]]) {
    float d = 1.0 - in.across * in.across;
    return float4(in.light * d * d, 0.0, 0.0, 0.0);
}

// What is there times this.
fragment float4 barsFadeFragment(FSQuadOut in [[stage_in]], constant float& keep [[buffer(0)]]) {
    return float4(keep);
}

// ---- 3. The light that the front gives off

struct BarsEmitter {
    float4 position [[position]];
    float2 at;  // -1 to 1
    float which;
};

vertex BarsEmitter barsLightVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                   constant BarsFrame& f [[buffer(3)]],
                                   constant BarsSolid* solids [[buffer(4)]]) {
    BarsEmitter out;
    out.at = float2(vid % 2 == 0 ? -1.0 : 1.0, vid < 2 ? -1.0 : 1.0);
    float2 p = solids[iid].box.xy + out.at * solids[iid].box.zw;
    out.position = float4((p - f.plate.xy) / f.plate.zw, 0.5, 1.0);
    out.which = solids[iid].shape.y;
    return out;
}

// The field of the display at `at`, -1 to 1, as a texture coordinate of the matrix.
static inline float2 barsOnMatrix(float2 at, constant BarsFrame& f) {
    return (0.5 * at + 0.5) * f.matrix.xy / 64.0;
}

// How bright a lamp is, by its number: 4 to 7 are those of the bar, and from 8 on those of the row, from its
// ends inward.
static inline float barsLamp(constant BarsFrame& f, float which) {
    int number = int(which + 0.5);
    if (number < 8) { return f.lamps[clamp(number - 4, 0, 3)]; }
    return saturate(f.row.x * f.row.z - (which - 8.0)) * f.row.y;
}

// The first beat of the bar and the row have the color of what is loud.
static inline float3 barsLampInk(constant VizUniforms& u, constant BarsFrame& f, float which) {
    return barsGlow(u, f, which < 4.5 || which > 7.5 ? 1.0 : 0.6);
}

fragment float4 barsLightFragment(BarsEmitter in [[stage_in]], constant VizUniforms& u [[buffer(0)]],
                                  constant BarsFrame& f [[buffer(3)]],
                                  texture2d<float> matrix [[texture(0)]]) {
    constexpr sampler near(filter::nearest, address::clamp_to_edge);
    int which = int(in.which + 0.5);
    if (which == 0) {
        // About as much of the field gives off light as there is between the gaps.
        return float4(matrix.sample(near, barsOnMatrix(in.at, f)).rgb * 0.95, 1.0);
    }
    if (which < 3) {
        // The paper as it is lit, without its edge and with the needle before it.
        float2 m = in.at * float2(1.7, 1.0);
        float angle = kBarsTurn * ((which == 1 ? f.needles.x : f.needles.y) - 0.5);
        float2 from = m - float2(0.0, kBarsPivot);
        float across = fabs(from.x * cos(angle) - from.y * sin(angle));
        float2 edge = smoothstep(1.0, 0.72, fabs(in.at));
        float light = barsBehind(m) * edge.x * edge.y * smoothstep(0.03, 0.09, across);
        return float4(barsPaper(u) * (f.needles.z * 0.42 * light), 1.0);
    }
    if (which == 3) { return float4(barsGlow(u, f, 0.6) * 0.06 * saturate(1.0 - dot(in.at, in.at)), 1.0); }
    float light = barsLamp(f, in.which) * saturate(1.0 - dot(in.at, in.at));
    return float4(barsLampInk(u, f, in.which) * (3.0 * light), 1.0);
}

// ---- 4. The machine

// Lights far behind the machine, one at most in each cell of `p`. The layers 0 and 1 are the large ones.
static inline float3 barsLights(constant VizUniforms& u, constant float* bands, constant BarsFrame& f,
                                float2 p, float2 ndc, int layer) {
    int2 cell = int2(floor(p)) + 131 * layer;
    float chance = scatter(cell + int2(61, 907));
    if (chance < 0.45) { return 0.0; }
    bool isLarge = layer < 2;
    float size = (isLarge ? 0.27 : 0.13) * (0.7 + 0.6 * scatter(cell + int2(19, 23)));
    float2 room = 0.98 - 2.0 * size;
    float2 middle = room * (float2(scatter(cell + int2(3, 41)), scatter(cell + int2(77, 5))) - 0.5);
    float2 q = (fract(p) - 0.5 - middle) / size;
    // Toward the corners the lens cuts a side off, and the rim is the brightest on the other one.
    float away = max(length(q), length(q + 0.30 * ndc));
    float rim = smoothstep(0.55, 0.95, away) * (1.0 - 0.6 * dot(q, ndc));
    float disc = smoothstep(1.0, 0.93, away) * (0.55 + 0.45 * rim);
    float kind = scatter(cell + int2(101, 7));
    float3 ink = kind < 0.40 ? float3(1.0, 0.50, 0.17) : kind < 0.66 ? float3(0.36, 0.56, 1.0)
        : 0.8 * barsGlow(u, f, 0.7);
    float light = 0.010;
    if (!isLarge) { light = 0.050 * (0.35 + bandAt(bands, 0.62 + 0.37 * scatter(cell + int2(8, 88)))); }
    return ink * (disc * light * (0.4 + chance));
}

// The desk and the wall.
fragment float4 barsRoomFragment(FSQuadOut in [[stage_in]], constant VizUniforms& u [[buffer(0)]],
                                 constant float* bands [[buffer(1)]],
                                 constant BarsFrame& f [[buffer(3)]], texture2d<float> map [[texture(0)]],
                                 texture2d<float> wear [[texture(1)]]) {
    float2 ndc = 2.0 * in.uv - 1.0;
    float3 d = f.ahead.xyz + f.right.xyz * (ndc.x / f.right.w) + f.up.xyz * (ndc.y / f.up.w);
    // Most of it is behind the front, where nobody sees it.
    float2 front = f.eye.xy + d.xy * (f.eye.z / max(-d.z, 0.1)) - f.plate.xy;
    if (all(fabs(front) < f.plate.zw - 0.012)) { return float4(0.0, 0.0, 0.0, 1.0); }
    float3 wall;
    {
        // A dark wall two steps behind it, with what is left of the studio light on it.
        float3 p = f.eye.xyz + d * ((f.eye.z + 1.6) / max(-d.z, 0.1));
        float2 q = p.xy - float2(-0.25 * f.key.x - 0.55, 0.62);
        wall = float3(0.0045, 0.0055, 0.0085)
            + float3(0.70, 0.78, 1.0) * (0.022 * f.key.w * exp(-1.3 * dot(q, q)));
        // Far behind it somebody else is still up: lights that are nothing but discs out here. A few large
        // ones that are hardly there, and some small ones, each with a place in the treble that it twinkles
        // with.
        float2 far = f.eye.xy + d.xy * ((f.eye.z + 5.0) / max(-d.z, 0.1));
        wall += (barsLights(u, bands, f, far * 0.85 + 7.3, ndc, 0)
                 + barsLights(u, bands, f, far * 1.05 + 1.9, ndc, 1)
                 + barsLights(u, bands, f, far * 2.6, ndc, 2)) * (f.desk.z * smoothstep(-0.8, 0.2, far.y));
        // And a little of what the machine itself gives off.
        wall += barsShine(map, f.plate.xy, 9.0, f) * 0.05 * exp(-1.2 * p.y * p.y);
    }
    float fall = f.eye.y - f.desk.x;
    float back = -1.15;
    float t = d.y < -1e-3 ? fall / -d.y : 1e3;
    float3 p = f.eye.xyz + d * t;
    float isDesk = f.desk.y * smoothstep(back - 0.10, back + 0.10, p.z) * (d.y < -1e-3 ? 1.0 : 0.0);
    if (isDesk <= 0.0) { return float4(wall, 1.0); }

    constexpr sampler repeat(filter::linear, mip_filter::linear, address::repeat);
    float3 v = -normalize(d);
    float grain = wear.sample(repeat, float2(p.x * 0.55, p.z * 2.4)).b;
    float fine = wear.sample(repeat, float2(p.x * 1.7, p.z * 9.0)).b;
    float wood = 0.55 + 0.9 * grain * (0.7 + 0.6 * fine);
    // What the polish shows: the front of the machine, upside down and blurred by how far away it is.
    float3 r = float3(-v.x, v.y, -v.z);
    float fresnel = 0.04 + 0.96 * pow(1.0 - saturate(v.y), 5.0);
    float3 seen = wall * 0.8;
    float shadow = 1.0;
    if (p.z > 0.0) {
        float way = p.z / max(-r.z, 0.05);
        float2 at = p.xy + r.xy * way;
        at.x += (fine - 0.5) * 0.012 * way;
        // Shorter than it is, by as much as this window needs (MeterBridge).
        float foot = f.plate.y - f.plate.w;
        at.y = foot + f.desk.w * (at.y - foot);
        // Seen this flat, the unevenness of the polish smears it toward the eye much more than to the sides.
        float2 smear = float2(0.010, 0.15) * way;
        float blur = log2(1.0 + 0.030 * way / 0.0014);
        float inside = aaFill(sdBox(at - f.plate.xy, f.plate.zw), 0.004 + 0.12 * way);
        float3 shine = 0.0;
        for (int i = 0; i < 8; i++) {
            float away = (float(i) + 0.5) / 4.0 - 1.0;
            float aside = float((i * 3) % 8) / 3.5 - 1.0;
            float2 place = at + smear * float2(aside, away);
            // The spectrum leads here too, so what stands beside the display is weaker.
            float beside = fabs(place.x - f.display.x) - f.display.z;
            shine += barsShine(map, place, blur, f) * ((1.0 - away * away) * (1.0 - 0.5 * smoothstep(0.0, 0.04, beside)));
        }
        shine *= (1.0 + 0.5 * f.hue.w) / 5.375;
        seen = mix(seen, shine + 0.012 * f.key.w, inside);
        shadow = smoothstep(0.0, 0.10, p.z);
    } else {
        // Behind the front there is the case, and its shadow beside it.
        float beside = fabs(p.x - f.plate.x) - f.plate.z;
        shadow = smoothstep(-0.02, 0.22, beside);
        seen *= shadow;
    }
    // And the light that lies on the wood.
    float reach = max(p.z, 0.0);
    float3 lit = barsSoftShine(map,
        float2(clamp(p.x, f.plate.x - f.plate.z, f.plate.x + f.plate.z), f.display.y), 6.3, f)
               * (0.95 * reach / (reach * reach * 3.0 + 0.055)) * step(0.0, p.z);
    float apart = max(fabs(p.x - f.plate.x) - f.plate.z, 0.0);
    lit *= exp(-7.0 * apart) * (1.0 + 0.5 * f.hue.w);
    float2 fromKey = p.xz - float2(0.55 * f.key.x, 0.35);
    lit += kBarsKey * (0.42 * f.key.w * exp(-0.8 * dot(fromKey, fromKey))) * shadow;
    lit += kBarsWindow * 0.03;
    float3 desk = lit * float3(0.070, 0.034, 0.019) * wood + seen * fresnel * (1.30 + 0.30 * grain);
    return float4(mix(wall, desk, isDesk), 1.0);
}

struct BarsMetal {
    float3 shine;  // what it reflects straight on
    float3 dull;   // what it scatters
};

static inline BarsMetal barsFinish(constant BarsFrame& f) {
    BarsMetal metal;
    float which = f.knobs.z;
    metal.shine = which < 0.5 ? float3(0.060, 0.061, 0.066) : which < 1.5 ? float3(0.52, 0.53, 0.54)
        : float3(0.60, 0.46, 0.29);
    metal.dull = which < 0.5 ? float3(0.012, 0.012, 0.014) : which < 1.5 ? float3(0.16)
        : float3(0.19, 0.145, 0.09);
    return metal;
}

// Knobs, frames and screws are bare metal on the black machine and match the others.
static inline float3 barsBare(constant BarsFrame& f) {
    return f.knobs.z < 1.5 ? float3(0.80, 0.81, 0.83) : float3(0.86, 0.70, 0.47);
}

fragment float4 barsCaseFragment(BarsPoint in [[stage_in]], constant BarsFrame& f [[buffer(3)]]) {
    float3 v = normalize(f.eye.xyz - in.p);
    float3 n = normalize(in.n);
    float3 r = reflect(-v, n);
    float3 light = barsRoom(in.p, r, 0.75, f) * 0.05
        + kBarsKey * (0.012 * f.key.w * saturate(dot(n, normalize(f.key.xyz - in.p))));
    // Slots to let the warmth out.
    float slot = fabs(fract(in.p.y * 34.0) - 0.5);
    float has = smoothstep(-0.50, -0.46, in.p.z) * smoothstep(-0.10, -0.14, in.p.z);
    light *= mix(1.0, 0.25, has * smoothstep(0.30, 0.18, slot));
    return float4(light + kBarsWindow * 0.002, 1.0);
}

// The light of the front, away from what is on it: black or bare aluminum, brushed from left to right. `hair`
// and `hairs` are its scratches, large and small, 0.5 on average. `sun` is how much of the lamp gets here,
// and `open` how much of the room.
static inline float3 barsFront(float3 p, float3 v, float hair, float hairs, float sun, float open,
                               constant BarsFrame& f) {
    BarsMetal metal = barsFinish(f);
    float3 n = float3(0.0, 0.0, 1.0);
    // Each scratch leans a little to one side.
    float3 t = normalize(float3(1.0, 0.0, 0.045 * (hair - 0.5) + 0.03 * (hairs - 0.5)));
    float3 lean = cross(t, normalize(cross(n, t)));
    float3 light = barsBrushed(p, lean, t, v, float2(0.085, 0.38), f) * metal.shine
        * ((0.62 + 0.50 * hair + 0.26 * hairs) * 4.6 * mix(0.25, 1.0, sun) * open);
    float toKey = normalize(f.key.xyz - p).z;
    float3 room = float3(0.020, 0.022, 0.028) * (0.5 + 0.5 * f.desk.z) + kBarsKey * (0.10 * f.key.w * toKey * sun);
    light += metal.dull * room * open * (0.75 + 0.5 * hairs);
    // The room is never all dark, or the far end of the machine would have no outline and its letters no
    // ground. Bright metal shows more of it, and the black letters on that need it more.
    float higher = (p.y - f.plate.y) / f.plate.w;
    light += metal.shine * kBarsFill * (0.6 + 0.8 * hair) * (0.75 + 0.5 * higher) * open
        * (f.knobs.z < 0.5 ? 1.0 : 2.6);
    return light;
}

fragment float4 barsPlateFragment(BarsPoint in [[stage_in]], constant BarsFrame& f [[buffer(3)]],
                                  constant BarsSolid* parts [[buffer(4)]],
                                  constant int& count [[buffer(6)]], texture2d<float> map [[texture(0)]],
                                  texture2d<float> wear [[texture(1)]]) {
    constexpr sampler repeat(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    float3 v = normalize(f.eye.xyz - in.p);
    float3 n = normalize(in.n);
    bool isEdge = n.z < 0.9;
    BarsMetal metal = barsFinish(f);
    float hair = wear.sample(repeat, float2(in.p.x * 0.75, in.p.y * 3.1)).r;
    float hairs = wear.sample(repeat, float2(in.p.x * 0.31 + 0.4, in.p.y * 1.3)).r;
    if (isEdge) {
        // Where the edge was cut, the metal is bare.
        float3 t = fabs(n.y) > fabs(n.x) ? float3(1.0, 0.0, 0.0) : float3(0.0, 1.0, 0.0);
        float3 light = barsBrushed(in.p, n, t, v, float2(0.14, 0.60), f) * 2.2;
        light += barsRoom(in.p, reflect(-v, n), 0.6, f) * 0.55 + kBarsFill * 0.5;
        light *= barsBare(f) * (0.8 + 0.4 * hair);
        return float4(light, 1.0);
    }
    // What stands on the plate takes some light from it: all around, and more on the side away from the lamp.
    float3 toKey = normalize(f.key.xyz - in.p);
    float open = 1.0, sun = 1.0;
    for (int i = 0; i < count; i++) {
        float4 box = parts[i].box;
        float tall = parts[i].shape.z, radius = parts[i].shape.x;
        float2 q = in.p.xy - box.xy;
        float d = sdRoundBox(q, box.zw, radius);
        // Under it nobody sees the plate, and that is more than half of all its pixels.
        if (d < -0.004) { return float4(0.0, 0.0, 0.0, 1.0); }
        open *= 1.0 - 0.55 * exp(-max(d, 0.0) / (0.35 * tall + 0.002));
        float far = sdRoundBox(q + toKey.xy / toKey.z * tall * 0.7, box.zw * 0.97, radius);
        sun *= 1.0 - 0.8 * smoothstep(0.55 * tall + 0.003, -0.2 * tall, far);
    }
    float3 light = barsFront(in.p, v, hair, hairs, sun, open, f);
    // The light of the display that comes out at the edge of its glass and lies on the metal around it. It is
    // asked for a little inside the outermost columns. Right at them half of what one gets is the dark beside
    // them, and that was a step in the light from the top of the plate to its bottom.
    float beside = max(sdRoundBox(in.p.xy - f.display.xy, f.display.zw, 0.012), 0.0);
    float2 within = max(f.field.zw - 0.075, 0.0);
    float3 near = barsSoftShine(map, clamp(in.p.xy, f.field.xy - within, f.field.xy + within), 5.6, f);
    // After a Drop it reaches farther for a second.
    light += near * (metal.shine * 1.1 + metal.dull) * exp(-beside / (0.022 + 0.030 * f.hue.w))
        * (0.55 + 0.9 * hair) * (1.0 + f.hue.w);
    return float4(light, 1.0);
}

// The light of a lamp on the metal around it, drawn over the front. Brushed from left to right, it shows a
// small light as a streak that stands upright.
fragment float4 barsHaloFragment(BarsPoint in [[stage_in]], constant VizUniforms& u [[buffer(0)]],
                                 constant BarsFrame& f [[buffer(3)]], texture2d<float> wear [[texture(1)]]) {
    constexpr sampler repeat(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    float on = barsLamp(f, in.which);
    float2 q = in.inside / in.reach;
    float r = length(q * float2(1.25, 1.0));
    if (on <= 0.0 || r >= 1.0) { discard_fragment(); }
    float hair = wear.sample(repeat, float2(in.p.x * 0.75, in.p.y * 3.1)).r;
    BarsMetal metal = barsFinish(f);
    float fade = (1.0 - r) * (1.0 - r) / (1.0 + 12.0 * r * r);
    return float4(barsLampInk(u, f, in.which) * (metal.shine * 1.5 + metal.dull)
                  * (on * fade * (0.55 + 0.9 * hair)), 0.0);
}

// The frames around the instruments and the lamps.
fragment float4 barsFrameFragment(BarsPoint in [[stage_in]], constant BarsFrame& f [[buffer(3)]],
                                  texture2d<float> map [[texture(0)]]) {
    float3 v = normalize(f.eye.xyz - in.p);
    float3 n = normalize(in.n);
    float3 light = barsRoom(in.p, reflect(-v, n), 0.22, f) * 0.62;
    // What gives off light in it, on the inner side, and the display from farther away.
    float inner = saturate(dot(n.xy, -normalize(in.inside + 1e-5)));
    light += barsShine(map, in.p.xy + n.xy * 0.030, 3.5, f) * (0.10 + 0.55 * inner) * (1.0 - 0.6 * n.z);
    light += barsShine(map, in.p.xy + float2(0.0, -0.10), 6.0, f) * 0.25 * saturate(-n.y);
    return float4(light * barsBare(f) * (n.z > 0.95 ? 0.55 : 0.9), 1.0);
}

// The polished edge of the glass, which is full of the light from inside.
fragment float4 barsRimFragment(BarsPoint in [[stage_in]], constant BarsFrame& f [[buffer(3)]],
                                texture2d<float> map [[texture(0)]]) {
    float3 v = normalize(f.eye.xyz - in.p);
    float3 n = normalize(in.n);
    float3 r = reflect(-v, n);
    float facing = saturate(dot(n, v));
    float fresnel = 0.04 + 0.96 * pow(1.0 - facing, 5.0);
    float3 light = barsRoom(in.p, r, 0.16, f) * (fresnel + 0.03);
    float2 at = in.p.xy - n.xy * 0.030;
    at = clamp(at, f.field.xy - f.field.zw, f.field.xy + f.field.zw);
    float3 inside = barsShine(map, at, 3.4, f);
    light += inside * ((n.z > 0.3 ? 0.34 : 0.16) * (1.0 + 0.9 * f.hue.w)) + float3(0.0015, 0.0025, 0.0025);
    return float4(light, 1.0);
}

// The display: the segments on their board, behind a slab of smoked glass.
fragment float4 barsGlassFragment(BarsPoint in [[stage_in]], constant BarsFrame& f [[buffer(3)]],
                                  texture2d<float> map [[texture(0)]],
                                  texture2d<float> wear [[texture(1)]],
                                  texture2d<float> matrix [[texture(2)]]) {
    constexpr sampler repeat(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float3 v = normalize(f.eye.xyz - in.p);
    // The board is as deep as it is thick, and glass makes that a third less.
    float2 q = in.p.xy - v.xy / v.z * 0.0145;
    float2 pitch = 2.0 * f.field.zw / f.matrix.xy;
    float2 cell = (q - f.field.xy + f.field.zw) / pitch;
    float px = 0.75 * f.eye.w;

    float3 light = float3(0.0016, 0.0020, 0.0023);
    float2 index = floor(cell);
    float2 from = (fract(cell) - 0.5) * pitch;
    bool isIn = all(index >= 0.0) && all(index < f.matrix.xy);
    if (isIn) {
        bool isTube = f.matrix.z > 0.5;
        float2 reach = float2(0.5 * pitch.x - min(0.13 * pitch.x, 0.004),
                              isTube ? pitch.y : 0.5 * pitch.y - max(0.14 * pitch.y, 0.0006));
        float d = isTube ? fabs(from.x) - reach.x : sdRoundBox(from, reach, 0.0016);
        float mask = smoothstep(px, -px, d);
        float3 on = isTube ? matrix.sample(smooth, float2((index.x + 0.5) / 64.0, cell.y / 64.0)).rgb
                           : matrix.read(uint2(index)).rgb;
        // A little brighter in the middle, where the anode is closest to its wire.
        float2 e = from / reach;
        float body = 0.86 + 0.34 * (1.0 - e.x * e.x) * (isTube ? 1.0 : 1.0 - 0.6 * e.y * e.y);
        light += mask * (on * (1.75 * body) + float3(0.0060, 0.0078, 0.0085) * (0.6 + 0.4 * f.key.w));
    }
    // What the glass scatters, near and far.
    light += barsShine(map, q, 2.4, f) * 0.060 + barsShine(map, q, 5.2, f) * 0.045;

    // On the glass: the room, a second picture of what is behind it, fingerprints and dust.
    float3 n = float3(0.0, 0.0, 1.0);
    float3 r = reflect(-v, n);
    float2 grease = wear.sample(repeat, in.p.xy * 0.62 + 0.21).ga;
    light += barsRoom(in.p, r, 0.05 + 0.25 * grease.x, f) * 0.045;
    light += barsShine(map, q + v.xy * 0.022, 1.2, f) * 0.018;
    float3 h = normalize(normalize(f.key.xyz - in.p) + v);
    float graze = exp(-dot(h.xy, h.xy) / 0.10) * f.key.w;
    float3 onIt = kBarsKey * graze * 0.05 + barsShine(map, q, 5.0, f) * 0.10;
    light += onIt * (0.30 * grease.x + 1.4 * grease.y);
    return float4(light, 1.0);
}

// A needle instrument, seen through the opening in its frame.
fragment float4 barsMeterFragment(BarsPoint in [[stage_in]], constant VizUniforms& u [[buffer(0)]],
                                  constant BarsFrame& f [[buffer(3)]],
                                  texture2d<float> dial [[texture(2)]]) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(4));
    float3 v = normalize(f.eye.xyz - in.p);
    float2 slope = v.xy / v.z;
    float2 open = in.reach;
    float high = open.y;
    // The paper lies deep, and the needle above it.
    float2 q = in.inside - slope * 0.020;
    float2 m = q / high;
    float px = 1.2 * f.eye.w / high;
    float inside = -sdRoundBox(q, open, 0.006);
    float3 paper = barsPaper(u);
    float glow = barsBehind(m);
    float2 print = dial.sample(smooth, float2(0.5 + 0.5 * m.x / (open.x / high), 0.5 - 0.5 * m.y)).rg;
    float3 light = paper * mix(1.0, 0.025, print.x);
    light = mix(light, float3(0.95, 0.10, 0.035) * 0.62, print.y * 0.93);
    light *= glow * f.needles.z * 0.38;

    float deflection = in.which < 1.5 ? f.needles.x : f.needles.y;
    float angle = kBarsTurn * (deflection - 0.5);
    float2 a = float2(sin(angle), cos(angle));
    // Its shadow on the paper, from the light in front.
    float2 from = m - float2(0.030, kBarsPivot - 0.050);
    float along = dot(from, a), across = fabs(from.x * a.y - from.y * a.x);
    light *= 1.0 - 0.42 * smoothstep(0.050, 0.0, across)
        * smoothstep(kBarsNeedle + 0.03, kBarsNeedle - 0.03, along);
    from = (in.inside - slope * 0.011) / high - float2(0.0, kBarsPivot);
    along = dot(from, a);
    across = fabs(from.x * a.y - from.y * a.x);
    float wide = mix(0.020, 0.0085, saturate(along / kBarsNeedle));
    float needle = smoothstep(px, -px, across - wide) * smoothstep(px, -px, along - kBarsNeedle);
    float3 metal = float3(0.010, 0.008, 0.007)
        + 0.05 * f.key.w * kBarsKey * smoothstep(wide, 0.0, across + 0.4 * wide);
    light = mix(light, metal, needle);
    // The cover over its joint.
    float cover = length(from) - 0.40;
    float3 lid = float3(0.006)
        + kBarsKey * (0.10 * f.key.w * exp(-pow((cover + 0.030) / 0.022, 2.0))
                      * smoothstep(-0.5, 0.6, -from.x));
    light = mix(light * (1.0 - 0.45 * smoothstep(0.09, 0.0, cover)), lid, smoothstep(px, -px, cover));

    // The walls of the opening, and their shadow.
    light *= smoothstep(-0.0005, 0.016, inside) * 0.80 + 0.20;
    light = mix(paper * f.needles.z * 0.020, light, smoothstep(-px * high, px * high, inside));
    // Glass, with some of the room in it.
    float3 n = float3(0.0, 0.0, 1.0);
    light += barsRoom(in.p, reflect(-v, n), 0.05, f) * 0.045;
    float sheen = smoothstep(0.25, 1.4, m.y - 0.35 * m.x);
    light += kBarsKey * (0.016 * f.key.w * sheen);
    return float4(light, 1.0);
}

fragment float4 barsScopeFragment(BarsPoint in [[stage_in]], constant VizUniforms& u [[buffer(0)]],
                                  constant BarsFrame& f [[buffer(3)]],
                                  texture2d<float> trace [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float3 v = normalize(f.eye.xyz - in.p);
    float2 q = (in.inside - v.xy / v.z * 0.014) / in.reach.y;
    float px = 1.2 * f.eye.w / in.reach.y;
    if (length(in.inside) > in.reach.y) { discard_fragment(); }
    float r = length(q);
    float3 ink = barsGlow(u, f, 0.62);
    float light = trace.sample(smooth, float2(0.5 + 0.5 * q.x, 0.5 - 0.5 * q.y)).x;
    // Lines for left and right, up and across, and a circle at full strength.
    float2 turned = float2(q.x + q.y, q.y - q.x) * 0.7071;
    float line = max(smoothstep(px, 0.0, min(fabs(turned.x), fabs(turned.y)) - 0.004),
                     0.6 * smoothstep(px, 0.0, min(fabs(q.x), fabs(q.y)) - 0.003));
    line = max(line * step(r, 0.86), smoothstep(px, 0.0, fabs(r - 0.86) - 0.004));
    float3 color = ink * (0.013 + 0.040 * line) * smoothstep(1.02, 0.5, r);
    color += ink * light * 1.5 + max(light - 0.8, 0.0) * 0.35;
    color *= smoothstep(1.0, 0.93, r);
    // The tube is a little domed.
    float3 n = normalize(float3(in.inside / in.reach.y * 0.32, 1.0));
    color += barsRoom(in.p, reflect(-v, n), 0.05, f) * 0.028;
    return float4(color, 1.0);
}

// A lamp of the bar: a cut jewel with a bulb behind it.
fragment float4 barsLampFragment(BarsPoint in [[stage_in]], constant VizUniforms& u [[buffer(0)]],
                                 constant BarsFrame& f [[buffer(3)]]) {
    float2 q = in.inside / in.reach.y;
    float r = length(q);
    if (r > 1.0) { discard_fragment(); }
    float on = barsLamp(f, in.which);
    float3 ink = barsLampInk(u, f, in.which);
    // Eight facets around a flat one.
    float turn = atan2(q.y, q.x) / 6.2831853 * 8.0;
    float facet = fabs(fract(turn) - 0.5);
    float table = smoothstep(0.46, 0.42, r * (0.92 + 0.08 * cospi(2.0 * (fract(turn) - 0.5))));
    float a = (floor(turn) + 0.5) / 8.0 * 6.2831853;
    float3 n = normalize(mix(float3(cos(a) * 0.55, sin(a) * 0.55, 1.0), float3(0.0, 0.0, 1.0), table));
    float3 v = normalize(f.eye.xyz - in.p);
    float bulb = exp(-1.6 * r * r) * (0.75 + 0.5 * table) * (0.8 + 0.5 * facet);
    float3 light = ink * (0.016 + 3.4 * on * bulb) + on * on * 0.55 * exp(-5.0 * r * r);
    light += barsRoom(in.p, reflect(-v, n), 0.10, f) * 0.07;
    return float4(light, 1.0);
}

// One of the small ones of the row.
fragment float4 barsRowFragment(BarsPoint in [[stage_in]], constant VizUniforms& u [[buffer(0)]],
                                constant BarsFrame& f [[buffer(3)]]) {
    float2 q = in.inside / in.reach.y;
    float r = length(q);
    float on = barsLamp(f, in.which);
    float3 ink = barsLampInk(u, f, in.which);
    float body = smoothstep(0.78, 0.66, r);
    float3 light = ink * (0.012 + on * 2.6 * exp(-2.2 * r * r)) + on * 0.5 * exp(-7.0 * r * r);
    float2 spot = q - float2(-0.25, 0.30);
    light += kBarsKey * 0.10 * f.key.w * exp(-22.0 * dot(spot, spot));
    // The hole in the plate that it sits in.
    float hole = smoothstep(1.0, 0.85, r);
    return float4(light * body, hole);
}

// The side of a knob, with a grip.
fragment float4 barsKnobFragment(BarsPoint in [[stage_in]], constant BarsFrame& f [[buffer(3)]],
                                 texture2d<float> map [[texture(0)]]) {
    float3 v = normalize(f.eye.xyz - in.p);
    float3 n = normalize(in.n);
    float turn = in.which < 0.5 ? f.knobs.x : f.knobs.y;
    float angle = atan2(in.inside.y, in.inside.x) + turn;
    float ridge = 0.0;
    bool isGrip = in.p.z > 0.0068 && in.p.z < 0.0498 && n.z < 0.3;
    if (isGrip) {
        // Fine enough to turn into a tone where they are too close to be seen one by one.
        float around = angle / 6.2831853 * 72.0;
        float wide = fwidth(in.inside.x) + fwidth(in.inside.y);
        float seen = saturate(1.4 - wide * 72.0 / (6.2831853 * in.reach.x) * 1.2);
        ridge = sinpi(2.0 * around) * 0.75 * seen;
    }
    float2 across = float2(-n.y, n.x);
    n = normalize(n + float3(across * ridge, 0.0));
    float3 light = barsRoom(in.p, reflect(-v, n), 0.30, f) * 0.75;
    light += kBarsKey * (0.05 * f.key.w * saturate(dot(n, normalize(f.key.xyz - in.p))));
    float2 at = in.p.xy + n.xy * 0.085;
    light += barsShine(map, at, 5.0, f) * 0.42 * saturate(0.35 - n.y) + barsShine(map, at, 4.0, f) * 0.10;
    light *= smoothstep(-0.006, 0.030, in.p.z) * 0.75 + 0.25;
    return float4(light * barsBare(f), 1.0);
}

// Its face, turned on a lathe, with a line that says where it stands. The same for a screw, which has a hole
// with six sides in it instead.
fragment float4 barsTurnedFragment(BarsPoint in [[stage_in]], constant BarsFrame& f [[buffer(3)]],
                                   texture2d<float> map [[texture(0)]],
                                   texture2d<float> wear [[texture(1)]]) {
    constexpr sampler repeat(filter::linear, mip_filter::linear, address::repeat);
    float3 v = normalize(f.eye.xyz - in.p);
    float r = length(in.inside);
    float2 out = in.inside / max(r, 1e-4);
    bool isScrew = in.which > 1.5;
    float share = r / in.reach.x;
    float px = f.eye.w;
    float ring = wear.sample(repeat, float2(0.37, (isScrew ? 12.0 : 3.4) * r)).r;
    // It is hollowed a little toward the middle.
    float hollow = isScrew ? 0.0 : 0.10 * smoothstep(0.15, 0.85, share);
    float3 n = normalize(float3(-out * hollow, 1.0));
    float3 t = normalize(float3(-out.y, out.x, 0.030 * (ring - 0.5)));
    float3 light = barsBrushed(in.p, n, t, v, float2(0.17, 0.30), f) * (0.55 + 0.9 * ring) * 2.6;
    light += barsRoom(in.p, reflect(-v, n), 0.9, f) * 0.28;
    light += kBarsKey * 0.006 * f.key.w;
    light += barsShine(map, in.p.xy + float2(0.0, -0.10), 6.0, f) * 0.06;
    if (isScrew) {
        float2 q = fabs(in.inside);
        float hex = max(q.x * 0.866 + q.y * 0.5, q.y) - 0.50 * in.reach.x;
        light *= mix(1.0, 0.06, smoothstep(px, -px, hex));
        return float4(light * barsBare(f), 1.0);
    }
    float turn = in.which < 0.5 ? f.knobs.x : f.knobs.y;
    float2 a = float2(sin(turn), cos(turn));
    float along = dot(in.inside, a) / in.reach.x, across = fabs(in.inside.x * a.y - in.inside.y * a.x);
    float line = smoothstep(px, -px, across - 0.0017) * smoothstep(0.40, 0.44, along)
        * smoothstep(0.90, 0.86, along);
    light *= mix(1.0, 0.10, line);
    // A step between the face and its rim.
    light *= 1.0 - 0.5 * smoothstep(1.6 * px, 0.0, fabs(share - 0.90) * in.reach.x);
    return float4(light * barsBare(f), 1.0);
}

struct BarsLetter {
    float4 position [[position]];
    float2 uv;
    float3 p;
    float3 look;  // like that of the label, and which set of colors it has
};

vertex BarsLetter barsLabelVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  constant BarsFrame& f [[buffer(3)]],
                                  constant BarsLabel* labels [[buffer(4)]]) {
    constant BarsLabel& label = labels[iid];
    float2 at = float2(vid % 2, vid / 2);
    BarsLetter out;
    float3 p = float3(label.place.xy + (2.0 * at - 1.0) * label.place.zw, 0.0);
    if (label.look.x > 0.5) {
        // On the board, which is behind the glass and so a little off.
        float3 v = f.eye.xyz - float3(p.xy, 0.015);
        p.xy += v.xy / v.z * 0.0145;
        p.z = 0.015;
    }
    out.p = p;
    out.position = barsProject(p, f);
    out.uv = float2(mix(label.texels.x, label.texels.z, at.x), mix(label.texels.w, label.texels.y, at.y));
    // It goes over to the new layout with the column that it stands next to.
    bool isNew = barsIsNew(f, 0.5 + 0.5 * (label.place.x - f.field.x) / f.field.z);
    // Every layout has a scale of its own, and only one of them is lit.
    float layout = isNew ? f.act.x : f.act.y;
    float isLit = label.look.w < 0.5 || label.look.w == layout + 1.0 ? 1.0 : 0.0;
    out.look = float3(label.look.x, label.look.y * isLit, isNew ? f.hue.x : f.hue.y);
    return out;
}

fragment float4 barsLabelFragment(BarsLetter in [[stage_in]], constant VizUniforms& u [[buffer(0)]],
                                  constant BarsFrame& f [[buffer(3)]],
                                  texture2d<float> letters [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(4));
    float ink = letters.sample(smooth, in.uv, bias(-0.5)).r;
    // On bright metal the small ones need all of the paint.
    if (in.look.x > 0.5 || f.knobs.z < 0.5) { ink *= in.look.y; }
    if (in.look.x > 0.5) { return float4(barsInk(u, in.look.z, 0.62) * (0.16 * ink), 0.0); }
    // Cut into the metal and filled with paint: white on black, and black on anything else.
    float3 v = normalize(f.eye.xyz - in.p);
    float3 toKey = normalize(f.key.xyz - in.p);
    float3 h = normalize(toKey + v);
    float3 paint = f.knobs.z < 0.5 ? float3(0.62, 0.61, 0.58) : float3(0.012);
    float3 light = paint * (kBarsKey * (0.24 * f.key.w * toKey.z * (0.7 + 0.6 * exp(-dot(h.xy, h.xy) * 6.0)))
        + float3(0.030, 0.032, 0.036));
    // Right under the lamp the black metal is as bright as the paint, and a word went missing there while the
    // one beside it was still to be read. So it is always this much brighter than its ground.
    if (f.knobs.z < 0.5) {
        float ground = dot(barsFront(in.p, v, 0.5, 0.5, 1.0, 1.0, f), kBarsWeights);
        light *= max(1.0, 2.6 * ground / dot(light, kBarsWeights));
    }
    return float4(light * ink, ink);
}

// ---- 5. The lens

// Out of focus a point is a disc. A pixel takes in what lies within the one that belongs to its own distance.
fragment float4 barsLensFragment(FSQuadOut in [[stage_in]], constant BarsFrame& f [[buffer(3)]],
                                 texture2d<float> scene [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 ndc = 2.0 * in.uv - 1.0;
    float3 d = f.ahead.xyz + f.right.xyz * (ndc.x / f.right.w) + f.up.xyz * (ndc.y / f.up.w);
    // How far away along the lens: the front of the machine, or else the desk before it.
    float away = f.eye.z / max(-d.z, 0.1);
    float2 at = f.eye.xy + d.xy * away;
    if (f.desk.y > 0.5 && at.y < f.desk.x) { away = (f.eye.y - f.desk.x) / max(-d.y, 1e-3); }
    float disc = 0.026 * fabs(away - f.ahead.w) / away;
    float radius = min(disc / f.eye.w, 24.0);  // in pixels
    float3 light = scene.sample(smooth, uv).rgb;
    if (radius < 0.6) { return float4(light, 1.0); }
    float2 texel = 1.0 / float2(scene.get_width(), scene.get_height());
    // The golden angle spreads any number of them evenly, and a small disc needs fewer.
    float2 way = float2(1.0, 0.0);
    const float2x2 turn = float2x2(float2(-0.73736888, 0.67549029), float2(-0.67549029, -0.73736888));
    float3 sum = light;
    int count = min(int(6.5 + 1.5 * radius), 20);
    for (int i = 1; i < count; i++) {
        way = turn * way;
        sum += scene.sample(smooth, uv + way * (texel * radius * sqrt((float(i) + 0.5) / float(count)))).rgb;
    }
    return float4(sum / float(count), 1.0);
}

// ---- Once, when it is made
//
// What brushing leaves on metal in red, wood in blue, and on the glass fingerprints in green and dust in
// alpha. Nothing in it has an edge, wherever it is repeated.
static float barsWrapped(float2 p, float2 size) {
    float2 i = floor(p), t = fract(p);
    t = t * t * (3.0 - 2.0 * t);
    int2 a = int2(fmod(i, size)), b = int2(fmod(i + 1.0, size));
    return mix(mix(scatter(a), scatter(int2(b.x, a.y)), t.x),
               mix(scatter(int2(a.x, b.y)), scatter(b), t.x), t.y);
}

kernel void barsWear(texture2d<float, access::write> wear [[texture(0)]],
                     uint2 at [[thread_position_in_grid]]) {
    float2 size = float2(wear.get_width(), wear.get_height());
    float2 uv = (float2(at) + 0.5) / size;
    // Scratches: long along x, one or a few texels high.
    float hair = 0.0;
    hair += 0.40 * barsWrapped(uv * float2(7.0, 1024.0), float2(7.0, 1024.0));
    hair += 0.35 * barsWrapped(uv * float2(5.0, 341.0) + float2(0.0, 7.0), float2(5.0, 341.0));
    hair += 0.25 * barsWrapped(uv * float2(3.0, 97.0) + float2(0.0, 31.0), float2(3.0, 97.0));
    hair = saturate(0.5 + 1.5 * (hair - 0.5));
    // Wood: the same, softer and bent.
    float bend = barsWrapped(uv * float2(4.0, 6.0), float2(4.0, 6.0));
    float wood = 0.0;
    float2 w = float2(uv.x, uv.y + 0.035 * bend);
    wood += 0.55 * barsWrapped(w * float2(3.0, 29.0), float2(3.0, 29.0));
    wood += 0.30 * barsWrapped(w * float2(9.0, 113.0), float2(9.0, 113.0));
    wood += 0.15 * barsWrapped(w * float2(31.0, 431.0), float2(31.0, 431.0));

    // A few fingerprints: an oval of curved ridges each, some of them wiped.
    float grease = 0.16 * smoothstep(0.45, 0.85, barsWrapped(uv * float2(5.0, 4.0) + 3.0, float2(5.0, 4.0)))
                 * barsWrapped(uv * float2(90.0, 14.0), float2(90.0, 14.0));
    for (uint i = 0; i < 7; i++) {
        float2 middle = float2(scatter(40u + 3u * i), scatter(41u + 3u * i));
        float2 q = fract(uv - middle + 0.5) - 0.5;
        q = rot2(q, 6.2831853 * scatter(42u + 3u * i)) / float2(0.021, 0.030);
        float r = length(q);
        if (r > 1.4) { continue; }
        float2 whorl = q - float2(0.15, -0.35);
        float ridges = 0.5 + 0.5 * sin(26.0 * length(whorl * float2(1.0, 0.8))
            + 2.6 * barsWrapped(q * 1.7 + 9.0, float2(64.0)));
        grease = max(grease, smoothstep(1.15, 0.6, r) * (0.25 + 0.75 * ridges)
            * (0.35 + 0.65 * barsWrapped(q * 1.3 + 20.0, float2(64.0))));
    }
    // Dust: one grain at most in a cell, and most have none.
    float dust = 0.0;
    float2 cells = float2(150.0);
    float2 p = uv * cells;
    int2 cell = int2(floor(p));
    float chance = scatter(cell + int2(911, 77));
    if (chance > 0.90) {
        float2 middle = 0.3 + 0.4 * float2(scatter(cell + int2(5, 1301)), scatter(cell + int2(3001, 9)));
        float2 q = rot2(fract(p) - middle, 6.2831853 * scatter(cell + int2(17, 5)));
        q.x *= mix(1.0, 0.30, step(0.994, chance));  // a fiber now and then
        dust = smoothstep(0.17, 0.05, length(q)) * (0.4 + 6.0 * (chance - 0.90));
    }
    wear.write(float4(hair, grease, wood, dust), at);
}
