// Silk: a cloth of light, folded by the four numbers of a Clifford attractor. A sheet of threads
// goes through the attractor's map two to four times, more often the louder the music is, and every
// point of it carries how far the sheet is stretched there. Where it is stretched the threads lie
// apart and it is dim. Where it is folded or squeezed they lie close, and it is bright. So the light
// is worked out and not collected from points, and there is no noise in it.
//
//  1. silkDye looks up once what all pixels ask for: the Palette, the middle and the treble.
//     silkWeave folds the sheet, one thread of the kernel for each corner of the mesh.
//  2. The same cloth, larger, turned and coarse, at an eighth of the size, and that once more far out
//     of focus (silkHazeFragment). It stands in the distance.
//  3. The picture: what is behind the cloth (silkAirFragment), and the cloth, 524,288 triangles that
//     cover each other a little. There is one sample per pixel and nothing smooths its edges, so every
//     fold and every thread has to be as soft as a pixel by itself.
//  4. silkTrailFragment: the light that it leaves behind, at a quarter of the size, for the next
//     frame. It spreads like smoke.
//  5. HDRFinish: glow, film curve, canvas.
//
// Beats run along the threads as light, and pull the cloth out of shape. The bass runs through it
// as a swell, the middle lights the threads in bundles, and the treble shoots along single ones.
// A Build wrings it into a rope, and then beats and colors go from one end of that to the other.
// SilkCloth.swift knows how it is folded and where the camera is.

#include "Shared.h"

// Slots of the Options that shaders need. Spin is for SilkCloth, and so is some of Afterglow.
constant int kSilkThreads = 0;
constant int kSilkAfterglow = 1;

// Half the side of the sheet, and how far the camera is. SilkCloth.swift has them too.
constant float kSilkSheet = 1.5;
constant float kSilkAway = 4.2;
// How much wider the bass makes the sheet, and how far it lifts it.
constant float kSilkWiden = 0.16;
constant float3 kSilkLift = float3(0.0175, 0.14, 0.12);
// How wide the light of a beat is, for the length of the sheet.
constant float kSilkBeat = 0.07;
// Threads that the treble lights, and how many of those make a bundle, which the middle does. Where
// along it `silkDye` works that out.
constant int kSilkLaces = 64;
constant int kSilkBundle = 4;
constant int kSilkPlaces = 128;
// How wide one of those is, for half the height of the picture.
constant float kSilkLine = 0.0020;
// How fast the light that it leaves behind spreads: a variance per second, in heights of the picture.
constant float kSilkSpread = 0.0008;

// Mirrored by `SilkCloth.Frame`.
struct SilkFrame {
    float4 knobs, middle, bow;
    float2 wave, waveLight;
    float folds, angle, turn, tilt;
    float stretch, thin, twist, roll;
    float2 pan;
    float zoom, glow;
    float past, flow, linger, haze;
    float hue, rope, length;
    float bass[20];
};
static_assert(sizeof(SilkFrame) == 224, "SilkCloth.Frame has to be the same");

// Mirrored by `SilkVisualizer.Mesh`.
struct SilkMesh {
    uint quads, patches;
    float turn;     // from the cloth in front, around its upright axis
    float hues;     // how much of the Palette it goes through
    float2 size;
};
static_assert(sizeof(SilkMesh) == 24, "SilkVisualizer.Mesh has to be the same");

// All of it goes in a straight line from corner to corner, in the picture as well. A triangle is so small
// that the perspective doesn't matter.
struct SilkOut {
    float4 position [[position]];
    float2 uv [[center_no_perspective]];
    float way [[center_no_perspective]];     // where along the threads or the rope it is
    float beat [[center_no_perspective]];    // the light of the last two
    float2 sides [[center_no_perspective]];  // of a piece of the sheet, in the picture
    // The square of the area that it covers there. Toward a fold that goes to 0 in a straight line, as `area`
    // itself doesn't. A triangle with a fold in it had pixels of any brightness, and they made a row of dots.
    float area2 [[center_no_perspective]];
    float least [[center_no_perspective]];   // the same one pixel away from the next fold
    half4 lit [[center_no_perspective]];     // see `silkLit`
    half side [[center_no_perspective]];     // 1 from the front, -1 from behind, and anything else at a fold
};

// A point of the cloth, and which way it goes from there along the threads and across them.
struct SilkPoint {
    float3 p, du, dv;
};

static inline SilkPoint silkFold(SilkPoint s, float4 k, float share) {
    float cay, cax, cbx, cby, cx, cn;
    float say = sincos(k.x * s.p.y, cay), sax = sincos(k.x * s.p.x, cax);
    float sbx = sincos(k.y * s.p.x, cbx), sby = sincos(k.y * s.p.y, cby);
    float3 n = float3(say + k.z * cax, sbx + k.w * cby, 0.0);
    float sx = sincos(1.4 * s.p.x, cx), sn = sincos(1.1 * n.y, cn);
    n.z = 0.2 * s.p.z + 0.8 * sx * cn;
    float2 fx = float2(-k.z * k.x * sax, k.x * cay), fy = float2(k.y * cbx, -k.w * k.y * sby);
    float3 du = float3(dot(fx, s.du.xy), dot(fy, s.du.xy), 0.0);
    float3 dv = float3(dot(fx, s.dv.xy), dot(fy, s.dv.xy), 0.0);
    du.z = 0.2 * s.du.z + 0.8 * (1.4 * cx * cn * s.du.x - 1.1 * sx * sn * du.y);
    dv.z = 0.2 * s.dv.z + 0.8 * (1.4 * cx * cn * s.dv.x - 1.1 * sx * sn * dv.y);
    return {mix(s.p, n, share), mix(s.du, du, share), mix(s.dv, dv, share)};
}

// Turns it by an angle in the plane of two of its axes.
static inline void silkTurn(thread SilkPoint& s, int a, int b, float angle) {
    float c, sine = sincos(angle, c);
    float3 one = float3(s.p[a], s.du[a], s.dv[a]), two = float3(s.p[b], s.du[b], s.dv[b]);
    float3 x = c * one - sine * two, y = sine * one + c * two;
    s.p[a] = x.x; s.du[a] = x.y; s.dv[a] = x.z;
    s.p[b] = y.x; s.du[b] = y.y; s.dv[b] = y.z;
}

// The bass that has got this far along the threads, and how fast it changes there: a spline through
// the 20 knots.
static inline float2 silkBass(constant SilkFrame& f, float along) {
    float x = saturate(along) * 17.99, t = fract(x), s = 1.0 - t;
    int i = int(x);
    float a = f.bass[i], b = f.bass[i + 1], c = f.bass[i + 2];
    float here = 0.5 * (a * s * s + b * (1.0 + 2.0 * s * t) + c * t * t);
    return float2(here, 18.0 * (b - a + t * (a - 2.0 * b + c)));
}

// Where a point of the sheet is in front of the camera, `more` turned around its upright axis.
static inline SilkPoint silkPlace(constant SilkFrame& f, float2 uv, float more) {
    float2 bass = silkBass(f, uv.x), wide = float2(1.0, 0.0) + kSilkWiden * bass, at = uv * 2.0 - 1.0;
    SilkPoint s;
    s.p = float3(at * float2(1.0, wide.x), 0.0) * kSilkSheet;
    s.du = float3(2.0, at.y * wide.y, 0.0) * kSilkSheet;
    s.dv = float3(0.0, 2.0 * wide.x, 0.0) * kSilkSheet;
    for (float left = f.folds; left > 0.0; left -= 1.0) { s = silkFold(s, f.knobs, min(left, 1.0)); }
    s.p = (s.p - f.middle.xyz) * f.middle.w;
    s.du *= f.middle.w;
    s.dv *= f.middle.w;
    silkTurn(s, 0, 1, f.angle);
    s.p += kSilkLift * bass.x;
    s.du += kSilkLift * bass.y;
    silkTurn(s, 0, 2, f.turn + more);
    silkTurn(s, 1, 2, f.tilt);
    // Wrung like a rope
    float3 thin = float3(f.stretch, f.thin, f.thin);
    s.p *= thin;
    s.du *= thin;
    s.dv *= thin;
    silkTurn(s, 1, 2, f.twist * s.p.x);
    float2 twisted = f.twist * float2(-s.p.z, s.p.y);
    s.du.yz += twisted * s.du.x;
    s.dv.yz += twisted * s.dv.x;
    // It lies in a curve, and a beat lifts it where it runs along.
    float c, rise = f.bow.x * sincos(f.bow.y * s.p.x + f.bow.z, c), slope = f.bow.x * f.bow.y * c;
    for (int i = 0; i < 2; i++) {
        float scale = 0.5 / (f.length * kSilkBeat), off = s.p.x * scale + (0.5 - f.wave[i]) / kSilkBeat;
        float hump = (i == 0 ? f.bow.w : -f.bow.w) * f.waveLight[i] * exp(-off * off);
        rise += hump;
        slope -= 2.0 * off * scale * hump;
    }
    s.p.y += rise;
    s.du.y += slope * s.du.x;
    s.dv.y += slope * s.dv.x;
    silkTurn(s, 0, 1, f.roll);
    return s;
}

// A corner of the mesh.
struct SilkKnot {
    packed_float3 p, along, normal;
    packed_float2 du, dv;  // in the picture, in half its height
    float area;            // of the picture that a piece of the sheet covers, and less than 0 from behind
    float way;             // see `SilkOut`
};
static_assert(sizeof(SilkKnot) == 60, "The buffers in SilkVisualizer.knots have to be as large");

// Folds the sheet, all of it at once, because a corner has to know its neighbors.
kernel void silkWeave(constant SilkFrame& f [[buffer(3)]], constant SilkMesh& mesh [[buffer(4)]],
                      device SilkKnot* knots [[buffer(5)]], uint2 at [[thread_position_in_grid]]) {
    uint side = mesh.quads * mesh.patches;
    float2 uv = float2(at) / float(side);
    SilkPoint s = silkPlace(f, uv, mesh.turn);
    float along = dot(s.p.xy, float2(cos(f.roll), sin(f.roll)));
    float lens = 1.0 / (kSilkAway + s.p.z), zoom = kSilkAway * lens * f.zoom;
    float2 du = (s.du.xy - s.p.xy * lens * s.du.z) * zoom, dv = (s.dv.xy - s.p.xy * lens * s.dv.z) * zoom;
    knots[at.y * (side + 1) + at.x] = {s.p, s.du, cross(s.du, s.dv), du, dv, du.x * dv.y - du.y * dv.x,
                                       mix(uv.x, 0.5 + 0.5 * along / f.length, f.rope)};
}

// Its direction. Where the sheet has none, in the point of a cusp, `normalize` would make something of it
// that stays in the trail for good.
static inline float3 silkUnit(float3 v) { return v * rsqrt(dot(v, v) + 1e-12); }

// How much of a thread's direction lies halfway between a lamp and the eye. A thread is as bright as can
// be where that is nothing. Kajiya and Kay's hair, "Rendering fur with three dimensional textures", 1989.
static inline float silkSheen(float3 along, float3 lamp, float3 view) {
    return dot(along, normalize(normalize(lamp) + view));
}

// What the light at a corner depends on: the two lamps, the square of how much the cloth faces the camera,
// and how near it is.
static inline half4 silkLit(SilkKnot s) {
    float3 along = silkUnit(s.along), normal = silkUnit(s.normal);
    float3 view = normalize(float3(0.0, 0.0, -kSilkAway) - float3(s.p));
    float face = dot(normal, view);
    return half4(silkSheen(along, float3(-0.5, 0.8, -0.6), view),
                 silkSheen(along, float3(0.9, -0.2, -0.4), view), face * face,
                 0.8 - 0.55 * clamp(float(s.p[2]), -1.0, 1.0));
}

// The sheet in patches, each drawn as an instance, because 16 bits don't count far enough for all
// of it.
vertex SilkOut silkVertex(uint index [[vertex_id]], uint patch [[instance_id]],
                          constant VizUniforms& u [[buffer(0)]], constant SilkFrame& f [[buffer(3)]],
                          constant SilkMesh& mesh [[buffer(4)]],
                          const device SilkKnot* knots [[buffer(5)]]) {
    uint side = mesh.quads * mesh.patches, row = side + 1, corners = mesh.quads + 1;
    uint2 at = uint2(patch % mesh.patches, patch / mesh.patches) * mesh.quads
               + uint2(index % corners, index / corners);
    SilkKnot s = knots[at.y * row + at.x];
    float3 p = s.p;

    // At a fold `area` goes through 0, and it does so along one direction of the sheet, the one that is
    // squeezed most. In the picture the way from there is as the square of `area`, and by what factor is
    // smooth all over the sheet. The derivatives in the picture aren't, right at a fold. They made it a row
    // of dots. Two folds can also be so close to each other that there is less than a pixel in between.
    // There the second derivative counts.
    float along = dot(float2(s.du), float2(s.du)), across = dot(float2(s.dv), float2(s.dv));
    float both = 2.0 * dot(float2(s.du), float2(s.dv)), apart = length(float2(along - across, both));
    float c, sine = sincos(0.5 * atan2(both, along - across), c), a[9];
    uint2 middle = clamp(at, 1u, side - 1);
    for (uint i = 0; i < 9; i++) { a[i] = knots[(middle.y + i / 3 - 1) * row + middle.x + i % 3 - 1].area; }
    float slope = 0.5 * (c * (a[7] - a[1]) - sine * (a[5] - a[3])) * float(side);
    float curve = (sine * sine * (a[5] + a[3] - 2.0 * a[4]) + c * c * (a[7] + a[1] - 2.0 * a[4])
                   - 0.5 * sine * c * (a[8] - a[6] - a[2] + a[0])) * float(side * side);
    float pixel = 2.0 / u.resolution.y, longest2 = 0.5 * (along + across + apart);
    float near = pow(longest2 * abs(curve) * pixel * pixel, 2.0 / 3.0);

    SilkOut out;
    float2 place = (p.xy * kSilkAway / (kSilkAway + p.z) - f.pan) * f.zoom * mesh.size;
    out.position = float4(place.x * u.resolution.y / u.resolution.x, place.y, 0.5, 1.0);
    out.uv = float2(at) / float(side);
    out.way = s.way;
    float2 off = (s.way - f.wave) / kSilkBeat;
    out.beat = dot(f.waveLight, exp(-off * off));
    out.sides = sqrt(float2(along, across));
    out.area2 = s.area * s.area;
    out.least = 2.0 * sqrt(longest2) * abs(slope) * pixel + 1.5 * near;
    out.lit = silkLit(s);
    out.side = s.area < 0.0 ? -1.0h : 1.0h;
    return out;
}

// From ink to champagne. `ownColors` in SilkVisualizer.swift has the same five.
static inline float3 silkOwn(float t) {
    const float3 c[5] = {float3(0.02, 0.22, 1.00), float3(0.30, 0.05, 0.95), float3(1.00, 0.07, 0.50),
                         float3(1.00, 0.24, 0.08), float3(1.00, 0.50, 0.10)};
    t = saturate(t) * 4.0;
    int i = min(int(t), 3);
    return mix(c[i], c[i + 1], smoothstep(0.0, 1.0, t - float(i)));
}

// Not all the way around, or both ends of a palette would be the same color. Every other Palette gets
// the brightness of the visualizer's own at the same place, or a beat would flash in those that have
// a cyan or a white where this one has a red. Between its colors a palette can go below 0, and next to
// black the factor has no end, so there is something in every color and a limit.
static inline float3 silkColor(constant VizUniforms& u, float t) {
    const float3 light = float3(0.2126, 0.7152, 0.0722);
    float3 own = silkOwn(t);
    if (isOwn(u)) { return own; }
    float3 color = max(cosPalette(0.05 + 0.75 * saturate(t), u), 0.0) + 0.02;
    return color * min(dot(own, light) / dot(color, light), 4.0);
}

// What a pixel would otherwise work out again and again. `dyes` is the Palette from one end to the other.
// `lights` has a row for every lace: the light of its bundle at 128 places along it, its own, where in the
// lace the thread lies, and how far the lights that run along it have got.
kernel void silkDye(constant VizUniforms& u [[buffer(0)]], constant SilkFrame& f [[buffer(3)]],
                    texture2d<float, access::write> dyes [[texture(0)]], texture2d<float> past [[texture(1)]],
                    texture2d<float, access::write> lights [[texture(2)]],
                    uint2 at [[thread_position_in_grid]]) {
    float along = float(at.x) / float(kSilkPlaces - 1), middle = 0.0, treble = 0.0;
    if (at.y == 0) { dyes.write(float4(silkColor(u, along), 1.0), at); }
    // Every bundle has a band of the middle of its own. It arrives here later the further along it is, and
    // three samples of it are enough of an Afterglow for something this large, up to a Sensitivity of 1.75.
    float band = 0.36 + 0.28 * scatter(at.y / kSilkBundle);
    for (int i = 0; i < 3; i++) { middle += bandAgo(past, f.past, band, 4.0 * along + 0.2 * float(i)) / 3.0; }
    middle = heard(u, middle, 1.75);
    // And every lace one of the treble.
    band = 0.68 + 0.30 * scatter(at.y + 77u);
    for (int i = 0; i < 3; i++) { treble += bandAgo(past, f.past, band, 0.3 * float(i)) / 3.0; }
    treble = heard(u, treble);
    lights.write(float4(0.8 * middle * middle / (middle + 0.4), treble / (treble + 0.15),
                        0.2 + 0.6 * scatter(at.y + 991u),
                        fract(scatter(at.y + 313u) - f.flow * float(3 + at.y % 4) / 8.0)), at);
}

constexpr sampler silkSmooth(filter::linear, address::clamp_to_edge);

// Where along a row of those two something is.
static inline float silkAlong(float x) {
    return mix(0.5, float(kSilkPlaces) - 0.5, saturate(x)) / float(kSilkPlaces);
}

static inline half3 silkDyed(texture2d<half> dyes, float t) {
    return dyes.sample(silkSmooth, float2(silkAlong(t), 0.5)).rgb;
}

fragment half4 silkFragment(SilkOut in [[stage_in]], bool isFront [[front_facing]],
                            constant VizUniforms& u [[buffer(0)]],
                            constant SilkFrame& f [[buffer(3)]], constant SilkMesh& mesh [[buffer(4)]],
                            texture2d<half> dyes [[texture(0)]], texture2d<half> threads [[texture(1)]],
                            texture2d<half> lights [[texture(2)]]) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::repeat);
    float pixel = 2.0 / u.resolution.y;
    // How close the threads lie. Wrung, they are as bright as they were. At a fold it would go up
    // without an end, so it stops at what a pixel has on average.
    float whole = f.thin * f.zoom * f.zoom;
    float over = rsqrt(in.area2 + 0.3 * in.least + 1e-12);
    half density = half(rsqrt(1.0 / (over * over * whole * whole) + 0.012));
    // The part of the sheet's length and width that a pixel covers
    float wide = in.sides.x * over * pixel, tall = in.sides.y * over * pixel;
    // Next to a fold that is less and less of an average. `edge` is about 1 over how many pixels away it is.
    float edge = in.least * over * over, reach = 1.3 + 0.6 * edge;
    float coarse = log2(max(wide * reach * 4096.0, 1e-3));
    half2 both = threads.sample(smooth, float2(in.uv.y, 0.5), level(coarse)).rg;
    half amount = half(u.p[kSilkThreads]), some = 0.6h * min(amount, 1.0h);
    half woven = mix(both.x, both.y, saturate(amount - 1.0h));
    half strand = max(mix(1.0h, woven, 0.55h * some), 0.0h);
    half fine = max(mix(1.0h, woven, min(0.8h * some, 1.2h)), 0.0h);
    // Both ends of it come apart into threads, and its sides fade.
    float2 border = min(in.uv, 1.0 - in.uv);
    half fringe = half(smoothstep(0.0, max(0.03 + 0.05 * float(woven), 1.5 * tall), border.x));
    fringe *= half(smoothstep(0.0, max(0.03, 1.5 * wide), border.y));
    // It is brightest right at a fold, so its edge has to be soft: over the last three pixels.
    fringe *= half(smoothstep(0.0, 3.0, in.area2 / max(in.least, 1e-12)));

    half key = exp(-70.0h * in.lit.x * in.lit.x), rim = exp(-20.0h * in.lit.y * in.lit.y);
    half face = 0.25h * rsqrt(max(in.lit.z, 0.0h) + 0.03h), beat = half(in.beat);

    float lace = in.uv.y * float(kSilkLaces), row = (floor(lace) + 0.5) / float(kSilkLaces);
    half4 own = lights.sample(silkSmooth, float2(silkAlong(in.uv.x), row));
    // The middle, in bundles
    half inside = half(fract(lace / float(kSilkBundle)));
    half middle = own.x * smoothstep(0.0h, 0.3h, inside) * smoothstep(1.0h, 0.7h, inside);
    // The treble: one thread in each lace, and never wider than a line. Where they are too close
    // for that, it is all of them.
    float line = max(kSilkLine, 0.85 * pixel), apart = float(kSilkLaces) * wide / pixel;
    float covered = apart * kSilkLine, aside = (fract(lace) - float(own.z)) / (apart * line);
    half single = half(mix(min(1.7 * covered, 1.0), exp(-aside * aside) * kSilkLine / line,
                           smoothstep(0.5, 0.2, reach * apart * line + 0.4 * edge)));
    // A light that shoots along it. If the band itself did, it would flash, the hats are that fast.
    half shot = half(fract(in.uv.x + float(own.w)));
    half treble = own.y * (0.3h + 1.7h * shot * shot * smoothstep(1.0h, 0.97h, shot));

    half glow = half(f.glow);
    float hue = f.hue + 0.04 * log2(float(density)) + mesh.hues * in.way;
    half3 warm = silkDyed(dyes, hue + 0.14);
    half3 light = silkDyed(dyes, hue) * density * strand * (0.064h + 0.144h * glow);
    // What is hot has another color the more of it there is, because a dim gold is a brown.
    half hot = fine * (key * face * 0.55h * (0.4h + glow) + beat * (0.2h * density + 0.45h * face));
    light += silkDyed(dyes, mix(0.51, 0.96, saturate(0.62 * log2(1.0 + 2.0 * float(hot))))) * hot;
    light += warm * fine * (rim * face * 0.12h * (0.4h + glow)
                            + middle * fine * (0.36h * density + 0.95h * face));
    light += mix(warm, 0.8h, 0.06h) * treble * single * (0.85h + 0.6h * some)
             * (0.4h * density + 1.5h * face);
    half4 color = half4(light * in.lit.w * fringe, 0.35h * fringe);
    // Where threads are closer to each other than a curve is to the edges of the mesh in its place, some
    // triangles lie the wrong way around on top of their neighbors. There would be three layers in place of
    // one, at every other pixel, so these take one away: this undoes the blending of `color`.
    bool isWrong = abs(in.side) > 0.99h && (in.side > 0.0h) == isFront;
    return isWrong ? -color / (1.0h - color.a) : color;
}

// The cloth in the distance, far out of focus.
fragment float4 silkHazeFragment(FSQuadOut in [[stage_in]], texture2d<float> far [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y), texel = 1.0 / float2(far.get_width(), far.get_height());
    float4 light = 0.0;
    for (int y = -6; y <= 6; y++) {
        for (int x = -6; x <= 6; x++) {
            float w = exp(-0.075 * float(x * x + y * y));
            light += w * float4(far.sample(smooth, uv + texel * float2(x, y)).rgb, 1.0);
        }
    }
    return float4(light.rgb / light.a, 1.0);
}

// What is behind the cloth: the one in the distance, and the light that this one has left.
fragment float4 silkAirFragment(FSQuadOut in [[stage_in]], constant SilkFrame& f [[buffer(3)]],
                                texture2d<float> haze [[texture(0)]], texture2d<float> trail [[texture(1)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y), texel = 0.75 / float2(trail.get_width(), trail.get_height());
    float3 left = 0.0;
    for (int i = 0; i < 4; i++) {
        left += trail.sample(smooth, uv + texel * float2(i & 1 ? 1.0 : -1.0, i & 2 ? 1.0 : -1.0)).rgb;
    }
    return float4(haze.sample(smooth, uv).rgb * f.haze + left / 4.0 * f.linger, 1.0);
}

// Takes something of the scene into the trail and spreads what was there, or a cloth that moves fast
// would leave a row of edges behind and not a cloud. `spread` is the variance that a frame adds, in
// pixels of the trail. Four linear samples that are d of them off the middle add d up to the next
// pixel, 3d - 2 up to the one after it and then 5d - 6, so it comes to the same at any frame rate.
fragment float4 silkTrailFragment(FSQuadOut in [[stage_in]], constant VizUniforms& u [[buffer(0)]],
                                  texture2d<float> scene [[texture(0)]],
                                  texture2d<float> trail [[texture(1)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y), texel = 1.0 / float2(scene.get_width(), scene.get_height());
    float3 light = 0.0, left = 0.0;
    for (int y = 0; y < 4; y++) {
        for (int x = 0; x < 4; x++) {
            light += min(scene.sample(smooth, uv + texel * (2.0 * float2(x, y) - 3.0)).rgb, 6.0);
        }
    }
    float dt = clamp(u.dt, 0.0, 0.1), tall = float(trail.get_height());
    float spread = kSilkSpread * dt * tall * tall;
    spread = min3(spread, (spread + 2.0) / 3.0, (spread + 6.0) / 5.0);
    texel = spread / float2(trail.get_width(), tall);
    for (int i = 0; i < 4; i++) {
        left += trail.sample(smooth, uv + texel * float2(i & 1 ? 1.0 : -1.0, i & 2 ? 1.0 : -1.0)).rgb;
    }
    float fresh = 1.0 - exp(-dt / (0.03 + 0.15 * u.p[kSilkAfterglow]));
    return float4(mix(left / 4.0, light / 16.0, fresh), 1.0);
}
