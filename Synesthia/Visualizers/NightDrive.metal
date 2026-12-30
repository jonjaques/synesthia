// Night Drive: a road that runs one row of its grid per beat, through hills made of the last
// beats of the spectrum, toward a striped sun.
//
// Two passes and the finish:
//
//  1. nightAirFragment: the sky without the stars and the sun, at a quarter of the size. It is
//     smooth, and three things read it: the sky itself, the haze that the land fades into, and the
//     wet road that mirrors it.
//  2. The world, in one pass with a depth buffer and four samples per pixel: the land (a strip of
//     triangles per row of the grid, near to far), the sky behind it, the two light fences beside
//     the road, and before a Drop a gate across it.
//  3. HDRFinish: glow, film curve, canvas.
//
// Every height comes from the spectrum of a moment ago, and how long ago is the distance. So
// whatever sounds now stands next to you and runs off to the horizon, while the road comes toward
// you. NightRide.swift says where the car is.

#include "Shared.h"

// Option slots, mirroring NightDriveVisualizer.Opt.
constant int kNightHills = 0;
constant int kNightSun = 1;
constant int kNightHaze = 2;
constant int kNightGrid = 3;

// Mirrored by NightRide.Frame, which says what is in it.
struct NightFrame {
    float4 litRows, litLight, litFirst;
    float row, along, rowLength, rowsPerBeat;
    float bend, lean, aside, height, lens;
    float sun, stripes, drift, dark, glow;
    float dusk, night, dawn;
    float columns, end;
    float ripple, rippleStrength, calm;
    float beatRow, sure;
    float gate, gateLeft, gateLight;
    float now, voice, shimmer;
    float star, starNumber;
};
static_assert(sizeof(NightFrame) == 176, "NightFrame must stay like NightRide.Frame");

constant float kNightHorizon = -0.10;   // where it lies in the picture, from -1 to 1
constant float kNightRoad = 4.0;        // half the road
constant float kNightFence = kNightRoad + 0.22;  // where the light fences stand
constant float kNightWave = 6.8;        // how far the music runs in a beat: four rows at Speed 1
constant float kNightSunSize = 0.262;

// ---- The way from the world to the picture and back

// The camera looks straight ahead, and the horizon is moved down instead of the camera tilted, so
// whatever stands upright stays upright.
static float4 nightProject(constant VizUniforms& u, constant NightFrame& f, float3 p) {
    float3 q = p - float3(f.aside, f.height, 0.0);
    q.x += f.bend * p.z * p.z;
    float2 flat = rot2(float2(q.x * f.lens, q.y * f.lens + kNightHorizon * q.z), f.lean);
    // Depth runs from 1 in front to 0 at infinity.
    return float4(flat.x * u.resolution.y / u.resolution.x, flat.y, 0.2, q.z);
}

// What a place in the picture looks at, as slopes: sideways, and up from the horizon.
static float2 nightLook(constant VizUniforms& u, constant NightFrame& f, float2 uv) {
    float2 p = (uv * 2.0 - 1.0) * float2(u.resolution.x / u.resolution.y, 1.0);
    p = rot2(p, -f.lean);
    return float2(p.x, p.y - kNightHorizon) / f.lens;
}

// And where in the texture of the air that is.
static float2 nightAirAt(constant VizUniforms& u, constant NightFrame& f, float2 look) {
    float2 p = rot2(float2(look.x, look.y) * f.lens + float2(0.0, kNightHorizon), f.lean);
    float2 uv = p * float2(u.resolution.y / u.resolution.x, 1.0) * 0.5 + 0.5;
    return float2(uv.x, 1.0 - uv.y);
}

// ---- Colors

// For what shines. The lighter Palettes have no color in them that is strong enough for neon, so
// each is brought up to what its strongest channel can do, and then down to as much light as our own
// colors have. White lines would flash where pink ones don't.
static float3 nightNeon(constant VizUniforms& u, float t, float3 own, float most = 0.5) {
    float3 c = tint(u, t, own);
    c /= max(max3(c.r, c.g, c.b), 0.25);
    return isOwn(u) ? c : c * min(1.0, most / dot(c, float3(0.2126, 0.7152, 0.0722)));
}

// And for the sky, which has to be dark enough for all that to shine in front of it.
static float3 nightShade(constant VizUniforms& u, float t, float3 own) {
    float3 c = max(tint(u, t, own), 0.0);
    return isOwn(u) ? c : c * c;
}

// Another Section is another hour: dusk, night, dawn.
struct NightHour {
    float3 horizon, middle, zenith, sunTop, sunFoot;
};

static NightHour nightHour(constant VizUniforms& u, constant NightFrame& f) {
    NightHour h;
    h.horizon = f.dusk * nightShade(u, 0.02, float3(1.00, 0.36, 0.20)) * 0.66
              + f.night * nightShade(u, 0.88, float3(0.06, 0.40, 0.95)) * 0.46
              + f.dawn * nightShade(u, 0.10, float3(1.00, 0.54, 0.22)) * 0.64;
    h.middle = f.dusk * nightShade(u, 0.28, float3(0.58, 0.07, 0.62)) * 0.34
             + f.night * nightShade(u, 0.38, float3(0.14, 0.14, 0.90)) * 0.20
             + f.dawn * nightShade(u, 0.20, float3(0.80, 0.22, 0.50)) * 0.28;
    h.zenith = f.dusk * nightShade(u, 0.40, float3(0.10, 0.04, 0.50)) * 0.075
             + f.night * nightShade(u, 0.45, float3(0.03, 0.05, 0.40)) * 0.045
             + f.dawn * nightShade(u, 0.35, float3(0.14, 0.14, 0.60)) * 0.120;
    h.sunTop = f.dusk * nightNeon(u, 0.02, float3(1.00, 0.48, 0.05), 0.8)
             + f.night * nightNeon(u, 0.90, float3(0.16, 0.66, 1.00), 0.8)
             + f.dawn * nightNeon(u, 0.95, float3(1.00, 0.52, 0.08), 0.8);
    h.sunFoot = f.dusk * nightNeon(u, 0.16, float3(1.00, 0.05, 0.34), 0.8)
              + f.night * nightNeon(u, 0.80, float3(0.26, 0.14, 1.00), 0.8)
              + f.dawn * nightNeon(u, 0.12, float3(1.00, 0.14, 0.28), 0.8);
    return h;
}

// The lines of the land, from the ones on the road to those on the peaks.
static float3 nightLine(constant VizUniforms& u, float t) {
    float3 own = mix(float3(0.03, 0.62, 1.00), float3(1.00, 0.10, 0.72), smoothstep(0.02, 0.42, t));
    own = mix(own, float3(1.00, 0.55, 0.16), smoothstep(0.55, 1.0, t));
    return nightNeon(u, 0.86 + 0.34 * t, own);
}

static float3 nightBar(constant VizUniforms& u) { return nightNeon(u, 0.14, float3(1.00, 0.12, 0.58)); }
static float3 nightBeat(constant VizUniforms& u) { return nightNeon(u, 0.88, float3(0.12, 0.64, 1.00)); }

// ---- The air

// It is the same again after `circle` cells down. What goes by the number of a row needs that, because
// the rows start over after 4,096.
static float nightNoise(float2 p, int circle = 1 << 30) {
    int2 i = int2(floor(p));
    int above = i.y + 1 < circle ? i.y + 1 : i.y + 1 - circle;
    i.y -= i.y < circle ? 0 : circle;
    float2 f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(scatter(i), scatter(i + int2(1, 0)), f.x),
               mix(scatter(int2(i.x, above)), scatter(int2(i.x + 1, above)), f.x), f.y);
}

fragment float4 nightAirFragment(FSQuadOut in [[stage_in]],
                                 constant VizUniforms& u [[buffer(0)]],
                                 constant NightFrame& f [[buffer(3)]]) {
    float2 look = nightLook(u, f, in.uv);
    float up = max(look.y, 0.0);
    NightHour h = nightHour(u, f);
    float loud = 0.62 + 0.55 * f.glow;
    float3 c = mix(h.horizon * loud, h.middle * (0.75 + 0.35 * f.glow), smoothstep(0.0, 0.24, up));
    c = mix(c, h.zenith, smoothstep(0.10, 0.62, up));

    // Thin clouds on a ceiling that runs off to the horizon, lit from below by the sun.
    float2 ceiling = float2(look.x, 1.0) / (up + 0.055);
    float2 q = float2(ceiling.x * 0.34, ceiling.y * 0.62 + f.drift * 9.0);
    float body = 0.0, share = 0.55;
    for (int i = 0; i < 5; i++) {
        body += share * nightNoise(q);
        q = float2(0.8 * q.x + 0.6 * q.y, 0.8 * q.y - 0.6 * q.x) * 2.07 + 13.7;
        share *= 0.5;
    }
    float cover = smoothstep(0.50, 0.86, body) * smoothstep(0.015, 0.10, up) * (1.0 - smoothstep(0.42, 0.80, up));
    float2 fromSun = look - float2(0.0, f.sun);
    float near = exp(-length(fromSun * float2(0.8, 1.0)) * 3.2);
    float3 lit = mix(h.middle * 0.9, h.sunFoot * 0.95 + h.sunTop * 0.25, near) * (0.50 + 0.40 * f.glow + 0.30 * f.voice);
    c = mix(c, lit, cover * (0.50 + 0.25 * f.voice));

    // The light around the sun. It goes with the sun when that sinks.
    float R = kNightSunSize * u.p[kNightSun];
    float d = max(length(fromSun) - R, 0.0);
    float shine = exp(-d * 10.0) * 0.34 + exp(-d * 3.4) * 0.12;
    c += h.sunFoot * shine * (0.80 + 0.30 * u.beat) * smoothstep(-0.42, 0.02, f.sun);
    return float4(c * (1.0 - 0.55 * f.dark * smoothstep(0.0, 0.30, up) - 0.20 * f.dark), 1.0);
}

// The sun by itself: how much of the light behind it it covers, in the fourth.
static float4 nightSun(constant VizUniforms& u, constant NightFrame& f, NightHour h, float2 look, float blur) {
    float R = kNightSunSize * u.p[kNightSun] * (1.0 + 0.018 * u.beat);
    float2 s = look - float2(0.0, f.sun);
    float inside = smoothstep(blur, -blur, length(s) - R);
    float y = (s.y + R) / (2.0 * R);
    // Gaps that get wider toward its foot and wander down.
    float gap = 0.40 * saturate((0.64 - y) * 1.35);
    float stripe = 0.5 - abs(fract(y * 9.0 + f.stripes) - 0.5);
    float edge = blur * 9.0 / (2.0 * R);
    inside *= mix(1.0, smoothstep(gap - edge, gap + edge, stripe), saturate(gap / edge));
    float3 light = mix(h.sunFoot, h.sunTop, smoothstep(0.10, 0.92, y));
    return float4(light * (0.92 + 0.20 * u.beat), inside);
}

// ---- The land

struct NightLand {
    float4 position [[position]];
    float3 world;     // before the road bends
    float2 grid;      // the column, and rows from the camera's
    float tall;       // 0 on the road, 1 on a high peak
    float loud;       // how loud it was here
    float ripple;
};

// The same for the fragments, which have to avoid two kinds of dots.
struct NightLandIn {
    float4 position [[position]];
    // For what changes from one pixel to the next. dfdx() is wrong now and then where two triangles
    // share a pixel, so these are asked for at its sides instead.
    interpolant<float3, interpolation::perspective> world;
    interpolant<float2, interpolation::perspective> grid;
    // Taken where the triangle covers the pixel. Its middle can lie outside, and on a hill that is
    // seen from the side these would be anything there, also far below 0.
    float tall [[centroid_perspective]];
    float loud [[centroid_perspective]];
    float ripple [[centroid_perspective]];
};

// How much a value changes across the pixel and down it. It can be asked for in sixteenths of a pixel.
template <typename T>
static T acrossPixel(thread interpolant<T, interpolation::perspective>& value) {
    return (value.interpolate_at_offset(float2(0.9375, 0.5)) - value.interpolate_at_offset(float2(0.0, 0.5))) / 0.9375;
}
template <typename T>
static T downPixel(thread interpolant<T, interpolation::perspective>& value) {
    return (value.interpolate_at_offset(float2(0.5, 0.9375)) - value.interpolate_at_offset(float2(0.5, 0.0))) / 0.9375;
}

// Where column c is. Next to the road they are 1 apart, and outside of what a usual window shows
// they get wider, so that the land goes on for as far as the widest one can see.
static float columnAt(float c) {
    float a = abs(c);
    return sign(c) * (a <= 36.0 ? a : 36.0 + (pow(1.07, a - 36.0) - 1.0) / 0.07);
}
static float columnWidth(float c) { return abs(c) <= 36.0 ? 1.0 : 0.9666 * pow(1.07, abs(c) - 36.0); }

// How high the land is, and how loud it was there.
static float2 nightHeight(constant VizUniforms& u, constant NightFrame& f, texture2d<float> past,
                          float x, float k, float z) {
    float a = abs(x);
    // Bass stands beside the road, the middle on the slopes behind it and treble on the peaks.
    // Farther out that goes on, down the spectrum and up again.
    float where = a < 11.0 ? mix(0.0, 0.33, saturate((a - 5.0) / 6.0))
                : a < 20.0 ? mix(0.33, 0.67, (a - 11.0) / 9.0)
                : mix(0.67, 0.97, (a - 20.0) / 11.0);
    if (where > 0.97) where = 0.55 + 0.42 * abs(fract((where - 0.97) * 0.6) * 2.0 - 1.0);
    // Whatever is loud for a moment is seen in the row it falls into, wherever in it that is.
    float ago = max(z, 0.0) / kNightWave, near = 0.085;
    float v = heard(u, max3(bandAgo(past, f.now, where, ago - near), bandAgo(past, f.now, where, ago),
                            bandAgo(past, f.now, where, ago + near)));
    int row = (int(f.row) + int(k)) & 4095;
    int column = int(round(x * 8.0));
    float ridge = nightNoise(float2(x * 0.31 + 40.0, float(row) * 0.28125), 1152);
    ridge = mix(ridge, scatter(int2(column, row)), 0.42);
    float rise = 1.9 * smoothstep(4.6, 6.4, a) + 6.4 * smoothstep(8.0, 15.0, a) + 7.5 * smoothstep(17.0, 29.0, a);
    float loud = pow(v, 1.4);
    return float2(rise * u.p[kNightHills] * (0.10 + 0.42 * ridge * ridge + loud * (0.42 + 0.75 * ridge)), v);
}

// The ripple of a Drop at a distance from the camera, 1 at its crest.
static float nightRipple(constant NightFrame& f, float z) {
    return f.rippleStrength * exp(-pow((z - f.ripple) * 0.15, 2.0));
}

vertex NightLand nightLandVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 constant VizUniforms& u [[buffer(0)]],
                                 constant NightFrame& f [[buffer(3)]],
                                 texture2d<float> past [[texture(0)]]) {
    float c = float(int(vid / 2) - int(f.columns));
    float k = float(iid + (vid & 1));
    float x = columnAt(c), z = (k - f.along) * f.rowLength;
    float ripple = nightRipple(f, z);
    float2 land = nightHeight(u, f, past, x, k, z);
    float height = land.x;
    height += ripple * (0.30 + 2.6 * smoothstep(4.5, 20.0, abs(x)));
    NightLand out;
    out.world = float3(x, height, z);
    out.position = nightProject(u, f, out.world);
    out.grid = float2(c, k);
    out.tall = saturate(height / 11.0);
    out.loud = land.y * smoothstep(4.2, 6.0, abs(x));
    out.ripple = ripple;
    return out;
}

// How far the haze has got at a place: more of it lies in the valley than over the peaks.
static float nightHaze(constant VizUniforms& u, constant NightFrame& f, float3 p) {
    float thick = u.p[kNightHaze];
    float low = 0.55 + 0.80 * exp(-max(p.y, 0.0) * 0.22);
    float haze = 1.0 - exp(-pow(p.z * 0.0125 * mix(0.45, 1.0, thick), 2.2) * low * mix(0.7, 1.0, thick));
    return max(haze * saturate(0.35 + thick), smoothstep(0.72 * f.end, 0.96 * f.end, p.z));
}

// How much row n, counted from the camera's, is the first of a bar. It goes by the bar that is
// playing, for the rows to come as well.
static float nightIsBar(constant VizUniforms& u, constant NightFrame& f, float n) {
    float beat = (n - f.beatRow) / f.rowsPerBeat;
    bool falls = abs(beat - round(beat)) < 0.01;
    return falls && inBar(u, floor(u.beats) + round(beat)) < 0.5 ? f.sure : 0.0;
}

// ---- The light fences

// Their posts are stripes side by side. Some people can't bear those over much of a picture, even if
// nothing flashes. So Hills above 1 makes no post higher, and only the first after each row has all
// of its light.
static float nightFenceTall(constant VizUniforms& u) { return min(u.p[kNightHills], 1.0); }

// Posts of light beside the road, a quarter of a row apart. Each is as high as the treble was when
// it passed there, so hi-hats run along the road as they were played.
static float3 nightFence(constant VizUniforms& u, constant NightFrame& f, texture2d<float> past,
                         float z, float y, float wideZ, float wideY) {
    const float gap = 0.25;
    float place = (z / f.rowLength + f.along) / gap;
    float post = floor(place) + 0.5;
    float at = (post * gap - f.along) * f.rowLength;
    float ago = max(at, 0.0) / kNightWave;
    float v = heard(u, max(bandAgo(past, f.now, 0.76, ago), bandAgo(past, f.now, 0.90, ago)), 1.3);
    float top = 0.12 + 2.3 * pow(min(1.1 * v, 1.0), 1.5) * nightFenceTall(u);
    float cell = gap * f.rowLength;
    float off = abs(place - post) * cell;
    float half_ = 0.034, wide = max(half_, 0.6 * wideZ);
    float body = exp(-off * off / (wide * wide)) * half_ / wide;
    float crowd = smoothstep(0.25, 0.7, wideZ / cell);
    body = mix(body, 1.77 * half_ / cell, crowd) * mix((int(floor(place)) & 3) == 0 ? 1.0 : 0.4, 0.55, crowd);
    // It ends before the next post begins, which may be shorter.
    float share = 2.0 * off / cell;
    float halo = 0.13 * exp(-off * 9.0) * (1.0 - share * share) * (1.0 - share * share);
    float inside = smoothstep(top + wideY, top - wideY, y);
    float tip = exp(-pow((y - top) / max(0.05, wideY), 2.0));
    float3 foot = nightNeon(u, 0.80, float3(0.40, 0.16, 1.00)), head = nightNeon(u, 0.05, float3(1.00, 0.45, 0.20));
    float3 color = mix(foot, head, saturate(y / 1.8));
    float3 light = color * (body + halo) * (inside * (0.30 + 1.0 * v) + tip * 2.4 * v);
    // The rail that they stand on glows as long as there is treble at all.
    float thick = max(0.05, 0.7 * wideY);
    return light + foot * f.shimmer * (exp(-y * y / (thick * thick)) * 0.05 / thick * 1.6 + 0.10 * exp(-max(y, 0.0) * 5.0));
}

// Higher than any post.
static float nightFenceHeight(constant VizUniforms& u) { return 2.7 * max(nightFenceTall(u), 0.2); }

struct NightFenceOut {
    float4 position [[position]];
    float3 world;
};

vertex NightFenceOut nightFenceVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      constant NightFrame& f [[buffer(3)]]) {
    float z = 0.5 * pow(2.0 * 0.75 * f.end, float(vid / 2) / 47.0);
    float3 p = float3(iid == 0 ? -kNightFence : kNightFence, float(vid & 1) * nightFenceHeight(u), z);
    NightFenceOut out;
    out.world = p;
    out.position = nightProject(u, f, p + float3(0.0, 0.30 * nightRipple(f, z), 0.0));
    return out;
}

fragment float4 nightFenceFragment(NightFenceOut in [[stage_in]],
                                   constant VizUniforms& u [[buffer(0)]],
                                   constant NightFrame& f [[buffer(3)]],
                                   texture2d<float> past [[texture(0)]]) {
    float3 p = in.world;
    float3 light = nightFence(u, f, past, p.z, p.y, fwidth(p.z), fwidth(p.y));
    // Dimmer where it is close, or hi-hats would flash all along the edge of the picture.
    return float4(light * 0.9 * mix(0.1, 1.0, smoothstep(2.5, 14.0, p.z)) * (1.0 - nightHaze(u, f, p)), 0.0);
}

// ---- The gate of a Drop

// If a Song Map says when a Drop comes, a gate stands across the road. It is seen from far off and
// grows with every beat. Its four outlines light up one after another on the last four beats, like the
// lights at the start of a race. On the Drop it frames the picture, and the car goes through it a few
// beats later.
struct NightGateOut {
    float4 position [[position]];
    float2 place;            // on the gate: sideways, and up
    float z [[flat]];
    float mirrored [[flat]];
};

vertex NightGateOut nightGateVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant NightFrame& f [[buffer(3)]]) {
    NightGateOut out;
    out.mirrored = float(iid);
    out.z = (f.gate - f.along) * f.rowLength;
    out.place = float2(vid & 1 ? 7.0 : -7.0, vid & 2 ? 8.4 : 0.0);
    out.position = nightProject(u, f, float3(out.place.x, iid == 0 ? out.place.y : -out.place.y, max(out.z, 0.0)));
    // Its image lies below the road, so it goes in front of it, and the fragments see to the rest.
    if (iid == 1) out.position.z = 0.99 * out.position.w;
    if (out.z < 0.3 || out.z > f.end) out.position = float4(2.0, 2.0, 2.0, 1.0);
    return out;
}

fragment float4 nightGateFragment(NightGateOut in [[stage_in]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant NightFrame& f [[buffer(3)]]) {
    float2 q = in.place;
    // Two legs and a pointed top.
    float d = max(abs(q.x) - 5.2, dot(float2(abs(q.x), q.y), float2(0.5, 0.866)) - 6.5);
    float wide = max(0.05, 0.7 * fwidth(d));
    float3 light = 0.0;
    // On the Drop the camera bounces, and four lines that sweep over a spot are four flashes. So the
    // inner ones go out then, and the outermost burns down until the car is through.
    float since = max(-f.gateLeft, 0.0);
    float3 waits = nightBeat(u), burns = nightBar(u) * 1.4;
    for (int i = 0; i < 4; i++) {
        float off = d + 0.34 * float(i);
        float line = exp(-off * off / (wide * wide)) * 0.05 / wide + 0.07 * exp(-abs(off) * 4.0);
        // The outermost comes first, and on the Drop itself all of them burn.
        float on = smoothstep(4.0 - float(i), 3.85 - float(i), f.gateLeft);
        line *= i == 0 ? 0.35 + 0.65 * exp(-1.5 * since) : exp(-8.0 * since);
        light += line * mix(waits * (i == 0 ? 0.9 : 0.22), burns, on);
    }
    float seen = f.gateLight * smoothstep(56.0, 36.0, f.gateLeft);
    seen *= mix(0.1, 1.0, smoothstep(2.5, 10.0, in.z));
    if (in.mirrored > 0.5) {
        // Only what the road can mirror, and not what lies below the land.
        float2 uv = in.position.xy / u.resolution;
        float2 look = nightLook(u, f, float2(uv.x, 1.0 - uv.y));
        float z = f.height / max(-look.y, 1e-3), x = f.aside + look.x * z - f.bend * z * z;
        seen *= smoothstep(kNightRoad + 0.1, kNightRoad - 0.1, abs(x)) * step(look.y, -1e-3) * 0.35;
    }
    return float4(light * seen * (1.0 - nightHaze(u, f, float3(q, in.z))), 0.0);
}

// ---- What the land looks like

fragment float4 nightLandFragment(NightLandIn in [[stage_in]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant NightFrame& f [[buffer(3)]],
                                  texture2d<float> past [[texture(0)]],
                                  texture2d<float> air [[texture(1)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float3 p = in.world.interpolate_at_center();
    float2 grid = in.grid.interpolate_at_center();
    float a = abs(p.x);
    float2 uv = in.position.xy / u.resolution;
    float2 look = nightLook(u, f, float2(uv.x, 1.0 - uv.y));
    float onRoad = smoothstep(kNightRoad + 0.35, kNightRoad, a);

    // The lines of the grid, in the world's units, so that they get thinner with the distance. Below
    // a pixel they get dimmer instead, and where they come closer than that they are a glow.
    float2 cell = float2(columnWidth(grid.x), f.rowLength);
    float2 off = abs(fract(grid - 0.5) - 0.5) * cell;
    float2 pixel = (abs(acrossPixel(in.grid)) + abs(downPixel(in.grid))) * cell;
    float2 half_ = float2(0.020, 0.024) * sqrt(cell);
    float n = round(grid.y);
    float4 isLit = float4(abs(f.litRows - n) < 0.5);
    float bar = max(nightIsBar(u, f, n), dot(isLit, f.litFirst));
    half_.y *= 1.0 + 0.6 * bar;
    float2 wide = max(half_, 0.62 * pixel);
    float2 line = exp(-off * off / (wide * wide)) * sqrt(half_ / wide);
    float2 crowd = smoothstep(0.22, 0.60, pixel / cell);
    // A facet that is seen from the side has any number of them in a pixel, and they can't do more than fill it.
    line = mix(line, 1.77 * sqrt(half_ * min(wide, cell)) / cell, crowd);
    line += (1.0 - crowd) * 0.10 * exp(-off * 5.0);
    // Whatever goes past the camera is large there and gone at once, two rows of it a second. At full
    // strength that flashes, next to what the beat does.
    line *= mix(0.15, 1.0, smoothstep(2.5, 12.0, p.z));

    // The ground itself: facets, turned toward the sky or away from it.
    float3 normal = normalize(cross(acrossPixel(in.world), downPixel(in.world)));
    normal *= sign(normal.y + 1e-5);
    float facing = saturate(dot(normal, normalize(float3(-0.75 * sign(p.x), 0.62, -0.35))));
    NightHour h = nightHour(u, f);
    float3 stone = tint(u, 0.28, float3(0.30, 0.10, 0.62));
    float3 c = stone * (0.014 + 0.13 * facing * facing * (0.35 + in.tall));
    c += h.sunFoot * 0.030 * saturate(normal.z * 0.8 + 0.2 * normal.y) * smoothstep(-0.3, 0.1, f.sun);

    // Its lines.
    float3 color = nightLine(u, in.tall);
    // Whatever is loud lights its hill up, so a wave of sound is also one of light.
    float bright = u.p[kNightGrid] * (0.62 + 0.45 * f.glow) * (1.0 - 0.55 * f.dark) * mix(0.45 + 1.10 * in.loud, 1.0, onRoad);
    float3 rows = mix(color, mix(color, nightBar(u), 0.85) * 1.7, bar);
    c += (color * line.x * mix(0.62 + 0.7 * in.tall, 0.42, onRoad) + rows * line.y * mix(0.62 + 0.5 * in.tall, 0.80, onRoad))
        * bright;

    // What a beat and a Drop add. A brighter Grid has less of it to add, or it would flash.
    float adds = min(u.p[kNightGrid], 1.0 / max(u.p[kNightGrid], 1.0));
    // The beat's own light is a flash on the road, and the next row that goes by is another one. At a high Speed
    // both come within the same beat. After a Drop they do as well, because its ripple runs over the same
    // ground a little behind the beat, and any row in it is bright. So the beat has less light in both cases.
    float beats = adds / max(sqrt(u.speed), 1.0) * (1.0 - 0.6 * f.rippleStrength);

    // The rows that beats have lit, from one end of the land to the other, and what they throw onto
    // the ground around them.
    float4 throws = f.litLight * exp(-1.5 * abs(grid.y - f.litRows) * f.rowLength) * mix(0.05, 0.16, onRoad)
                  * mix(0.5, 1.0, smoothstep(2.5, 12.0, p.z));
    float4 light = isLit * f.litLight * line.y * mix(1.6, 3.2, onRoad) + throws;
    c += (nightBar(u) * dot(light, f.litFirst) + nightBeat(u) * dot(light, 1.0 - f.litFirst)) * beats;
    // A beat also runs ahead, along the lines alone.
    float ran = 5.0 + u.beatPhase * 52.0;
    c += color * (line.x + 0.6 * line.y) * underway(u) * exp(-pow((p.z - ran) * 0.13, 2.0)) * 0.9 * beats;
    // A Drop does it with everything there is.
    c += mix(color, float3(1.0), 0.25) * in.ripple * (1.1 * adds * (line.x + line.y) + 0.05);

    // The rails beside the road shine on it and on the first slope.
    float beside = abs(a - kNightFence);
    c += nightNeon(u, 0.80, float3(0.40, 0.16, 1.00)) * f.shimmer * (0.05 + 0.6 * exp(-2.4 * beside)) * exp(-1.1 * beside) * 0.5;

    // The road is wet. It mirrors more of the sky the flatter one looks at it.
    if (a < kNightRoad + 0.35) {
        float3 view = normalize(float3(p.x - f.aside, p.y - f.height, p.z));
        float mirrors = 0.04 + 0.96 * pow(1.0 + view.y, 5.0);
        float2 wet = float2(p.x * 2.6, (p.z / f.rowLength + f.along + f.row) * 2.25);
        float rough = (nightNoise(wet, 9216) - 0.5) * 0.030 * smoothstep(60.0, 4.0, p.z);
        float2 up = float2(look.x, max(-look.y + rough, 0.003));
        float3 sky = air.sample(smooth, nightAirAt(u, f, up)).rgb;
        float4 sun = nightSun(u, f, h, up, 0.012 + abs(rough) * 0.5);
        sky = mix(sky, sun.rgb, sun.a);
        // The fences, upside down.
        float side = view.x < 0.0 ? -1.0 : 1.0, wall = side * kNightFence;
        float t = (wall - p.x) / (side * max(abs(view.x), 1e-4));
        float2 hit = float2(p.z + view.z * t, -view.y * t);
        if (hit.x < 0.7 * f.end && hit.y < nightFenceHeight(u)) {
            sky += nightFence(u, f, past, hit.x, hit.y + rough, max(fwidth(hit.x), 0.02), 0.06) * 1.2;
        }
        c += sky * mirrors * onRoad * 0.85;
    }

    // And all of it fades into the air that is behind it.
    float3 haze = air.sample(smooth, nightAirAt(u, f, float2(look.x, max(look.y, 0.004)))).rgb;
    return float4(mix(c, haze, nightHaze(u, f, p)), 1.0);
}

// ---- The sky behind it

struct NightSkyOut {
    float4 position [[position]];
    float2 uv;
};

// As far away as anything can be, so it is drawn only where there is no land.
vertex NightSkyOut nightSkyVertex(uint vid [[vertex_id]]) {
    float2 corner = float2(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0);
    NightSkyOut out;
    out.position = float4(corner, 0.0, 1.0);
    out.uv = corner * 0.5 + 0.5;
    return out;
}

fragment float4 nightSkyFragment(NightSkyOut in [[stage_in]],
                                 constant VizUniforms& u [[buffer(0)]],
                                 constant NightFrame& f [[buffer(3)]],
                                 texture2d<float> air [[texture(1)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 look = nightLook(u, f, in.uv);
    float3 c = air.sample(smooth, float2(in.uv.x, 1.0 - in.uv.y)).rgb;
    float pixel = 2.0 / (u.resolution.y * f.lens);

    // One star in a cell of the sky, somewhere in it, and most of them faint. They glitter with the
    // highest notes.
    float2 q = look * 34.0;
    int2 cell = int2(floor(q));
    float seed = scatter(cell);
    if (seed > 0.45) {
        float2 at = 0.15 + 0.7 * float2(scatter(cell + int2(71, 13)), scatter(cell + int2(5, 97)));
        float size = max(0.026, 0.75 * pixel * 34.0);
        float2 d = (fract(q) - at) / size;
        float strong = pow((seed - 0.45) / 0.55, 7.0);
        float twinkle = 0.75 + 0.25 * sin(u.time * (1.0 + 3.0 * fract(seed * 97.0)) + seed * 900.0);
        twinkle += 1.6 * u.air * step(0.6, fract(seed * 331.0));
        float seen = smoothstep(0.10, 0.45, look.y) * (0.45 + 0.8 * f.night + 0.5 * f.dark);
        float3 kind = mix(float3(1.0, 0.86, 0.74), float3(0.72, 0.84, 1.0), fract(seed * 57.0));
        c += kind * exp(-dot(d, d)) * (0.06 + 2.2 * strong) * min(1.0, 0.0009 / (size * size)) * twinkle * seen;
    }

    // Now and then one falls.
    int turn = int(f.starNumber);
    float since = f.star, chance = scatter(turn + 5);
    if (f.calm < 0.5 && chance > 0.45 && since < 0.9) {
        float2 way = normalize(float2(chance > 0.72 ? 1.0 : -1.0, -0.30 - 0.3 * scatter(turn + 77)));
        float2 from = float2(-way.x * (0.25 + 0.4 * scatter(turn + 31)), 0.48 + 0.12 * scatter(turn + 43));
        float2 off = look - (from + way * since * 0.75);
        float behind = -dot(off, way), side = abs(dot(off, float2(way.y, -way.x)));
        float tail = smoothstep(0.0, 0.004, behind) * exp(-behind * 14.0);
        float thin = max(0.0011, 0.8 * pixel);
        c += float3(0.80, 0.90, 1.0) * 1.8 * tail * exp(-side * side / (thin * thin)) * (0.0011 / thin)
            * smoothstep(0.0, 0.1, since) * smoothstep(0.9, 0.5, since);
    }

    float4 sun = nightSun(u, f, nightHour(u, f), look, 0.8 * pixel);
    // Low down it shines through the haze.
    float through = 0.10 + 0.90 * smoothstep(0.0, 0.10, look.y);
    c = mix(c, sun.rgb, sun.a * through * smoothstep(0.0, 0.004, look.y));
    return float4(c, 1.0);
}
