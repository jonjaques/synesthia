// Medusa: jellyfish in the deep, with the light of the surface far above them.
//
//  1. medusaDeepFragment: the water with its shafts of light, at a quarter of the size. The far
//     jellyfish are drawn into it, and a blur puts them out of focus. One that is too close gets a
//     picture of its own, which is blurred more.
//  2. The world, in one pass with four samples per pixel and no depth buffer, because all of it is
//     clear: the water, the snow behind them, the jellyfish from the farthest to the closest, and the
//     snow in front. Each of them is drawn from its back to its front: the tentacles behind it, the far
//     side of both skins, what is inside, its arms, the near side, and the tentacles in front.
//  3. HDRFinish: glow, film curve, canvas.
//
// Nothing that hangs from a bell is simulated. Every point of a tentacle is where the edge of the
// bell was a moment ago, so it follows as a rope does that is towed. What each bell did in the last
// seconds is in the knots, and MedusaSmack.swift writes them down.
//
// Everything is light with an alpha that takes a part of what is behind it. That is glass.

#include "Shared.h"

// The three below are mirrored by MedusaSmack.Knot, .Body and .Frame, which say what is in them.
struct MedusaKnot {
    int x, y, z;
    float squeeze;
    float upX, upY, upZ;
    float low, middle, high;
    float pulse, slack;
};
static_assert(sizeof(MedusaKnot) == 48, "MedusaKnot must stay like MedusaSmack.Knot");

struct MedusaBody {
    float4 place, life, core, glass, shape, more, haze;
};
static_assert(sizeof(MedusaBody) == 112, "MedusaBody must stay like MedusaSmack.Body");

struct MedusaFrame {
    float4 across, up, along, way;
    float4 top, middle, deep, sun, source;
    float4 shade0, shade1, shade2;
    float newest, ahead, lens, light;
    float reach, flood, dark, drift;
    float sway, sparkle;
};
static_assert(sizeof(MedusaFrame) == 240, "MedusaFrame must stay like MedusaSmack.Frame");

// These three are those of MedusaSmack.
constant int kMedusaRoom = 1024;
constant float kMedusaRate = 60.0;
constant float kMedusaOldest = 12.0;  // a second less, so that there is room for a delay
constant float kMedusaEnd = 1.78;  // how far around the bell goes from its top to its edge, in radians
constant float kMedusaLate = 0.022;  // seconds that the edge is behind the top
constant float kMedusaRoot = 0.935;  // where on the way down the bell the tentacles begin

constexpr sampler medusaSmooth(filter::linear, address::clamp_to_edge);
constexpr sampler medusaTiled(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(8));

// ---- The past

// What a jellyfish was doing `age` seconds ago, and how far it has come since.
struct MedusaPast {
    float3 moved, up, levels;
    float squeeze, pulse, slack;
};

template <typename Knots>
static MedusaPast medusaPast(Knots knots, Knots nows, float newestKnot, float ahead, int who, float age) {
    Knots mine = knots + who * kMedusaRoom;
    float back = max(age, 0.0) * kMedusaRate - ahead;
    int newest = int(newestKnot);
    int i = int(max(back, 0.0));
    float t = back > 0.0 ? fract(back) : 1.0 + back / max(ahead, 1e-3);
    const MedusaKnot now = nows[who];
    const MedusaKnot a = back > 0.0 ? mine[(newest - i) & (kMedusaRoom - 1)] : now;
    const MedusaKnot b = mine[(back > 0.0 ? newest - i - 1 : newest) & (kMedusaRoom - 1)];
    float3 from = float3(int3(a.x - now.x, a.y - now.y, a.z - now.z)) / 65536.0;
    float3 to = float3(int3(b.x - now.x, b.y - now.y, b.z - now.z)) / 65536.0;
    MedusaPast p;
    p.moved = mix(from, to, t);
    p.up = mix(float3(a.upX, a.upY, a.upZ), float3(b.upX, b.upY, b.upZ), t);
    p.levels = mix(float3(a.low, a.middle, a.high), float3(b.low, b.middle, b.high), t);
    p.squeeze = mix(a.squeeze, b.squeeze, t);
    p.pulse = mix(a.pulse, b.pulse, t);
    p.slack = mix(a.slack, b.slack, t);
    return p;
}

static MedusaPast medusaPast(const device MedusaKnot* knots, const device MedusaKnot* nows,
                             constant MedusaFrame& f, int who, float age) {
    return medusaPast(knots, nows, f.newest, f.ahead, who, age);
}

// ---- From the water to the picture

static float3 medusaSeen(constant MedusaFrame& f, float3 v) {
    return v.x * f.across.xyz + v.y * f.up.xyz + v.z * f.along.xyz;
}

static float3 medusaWater(constant MedusaFrame& f, float3 p) {
    return float3(dot(p, f.across.xyz), dot(p, f.up.xyz), dot(p, f.along.xyz));
}

static float4 medusaProject(constant VizUniforms& u, constant MedusaFrame& f, float3 p) {
    return float4(p.x * f.lens * u.resolution.y / u.resolution.x, p.y * f.lens, 0.15, p.z);
}

// From the middle of a jellyfish to a place on it, as the camera sees it. The small ones lean, each in its
// own way.
static float3 medusaPart(constant MedusaFrame& f, const device MedusaBody& b, float3 v) {
    float c;
    float s = sincos(b.haze.w, c);
    float t;
    float3 axis = float3(sincos(b.life.w * 6.2831853, t), 0.0, t);
    return medusaSeen(f, v * c + cross(axis, v) * s + axis * dot(axis, v) * (1.0 - c));
}

// Turns what stands upright so that it points along `up`, by the shortest way.
static float3 medusaStance(float3 up, float turn, float3 p) {
    float c;
    float s = sincos(turn, c);
    p = float3(c * p.x - s * p.z, p.y, s * p.x + c * p.z);
    float k = 1.0 / max(1.0 + up.y, 0.05);
    return p.x * float3(1.0 - up.x * up.x * k, -up.x, -up.x * up.z * k) + p.y * up +
           p.z * float3(-up.x * up.z * k, -up.z, 1.0 - up.z * up.z * k);
}

// ---- Light in the water

// Two layers of ripples that go past each other, one in `xy` and one in `zw`.
static float4 medusaLayers(constant MedusaFrame& f, float2 one, float2 other) {
    return float4(one, other) + f.drift * float4(1.0, 0.4, -0.3, -1.0);
}

// Where in them the light has come through that gets to a place in the water.
static float4 medusaRoof(constant MedusaFrame& f, float3 p) {
    float2 at = p.xz + f.way.xz - p.y * f.source.xz;
    return medusaLayers(f, at / 16.0, at * (7.0 / 64.0));
}

// The shafts of light at a place in the water, 0 to 1. `p` is where it is from the camera, along the axes of
// the water.
static float medusaShaft(constant MedusaFrame& f, texture2d<float> ripples, float3 p) {
    float4 at = medusaRoof(f, p);
    float a = ripples.sample(medusaTiled, at.xy, level(0.0)).r;
    float b = ripples.sample(medusaTiled, at.zw, level(0.0)).g;
    return smoothstep(0.42, 0.86, 0.55 * a + 0.55 * b);
}

// How much light there is at a height. After a Drop it comes back from above, and for a second it is still
// dark below.
static float medusaLight(constant MedusaFrame& f, float up) {
    float past = up - f.reach;
    float front = 1.1 * f.flood * exp(-0.6 * past * past);
    return f.light * (mix(f.dark, 1.0, smoothstep(-1.1, 0.6, past)) + front);
}

// How much of it falls on what is there. Less and less further down, but the light of a Drop gets deeper.
static float medusaReach(constant MedusaFrame& f, float up) {
    float flood = f.flood * smoothstep(-1.1, 0.6, up - f.reach);
    return medusaLight(f, up) * (1.0 + 0.9 * flood) * exp(mix(0.42, 0.20, flood) * min(up, 4.0));
}

// What a bell leaves of the light below it. It gets wider and paler further down.
static float medusaShade(constant MedusaFrame& f, float4 bell, float3 at) {
    float3 c = medusaWater(f, bell.xyz);
    float below = c.y - at.y, far = max(below, 0.0);
    float2 off = at.xz - c.xz + below * f.source.xz;
    float r = bell.w * (1.0 + 0.10 * far);
    float dark = smoothstep(1.15 * r, 0.6 * r, length(off)) * smoothstep(-0.1, 0.3, below);
    return 1.0 - 0.75 * dark * exp(-0.25 * far);
}

// The water: dark below, lighter above, with shafts of light. It is smooth, so a quarter of the size is
// enough.
fragment float4 medusaDeepFragment(FSQuadOut in [[stage_in]],
                                   constant VizUniforms& u [[buffer(0)]],
                                   constant MedusaFrame& f [[buffer(3)]],
                                   texture2d<float> ripples [[texture(0)]]) {
    float2 p = (in.uv * 2.0 - 1.0) * float2(u.resolution.x / u.resolution.y, 1.0);
    float3 ray = normalize(float3(p, f.lens));
    float3 way = medusaWater(f, ray);
    // The water by itself. It is lightest where the light comes from and gets darker the further one looks
    // away from there.
    float toward = dot(way, normalize(f.source.xyz));
    float3 light = mix(f.deep.rgb, f.middle.rgb, smoothstep(-0.40, 0.45, toward));
    light = mix(light, f.top.rgb, smoothstep(0.42, 1.0, toward));
    light *= 0.25 + 0.75 * medusaLight(f, 5.0 * way.y);
    // The shafts, step by step. What is left between the steps goes away in the blur.
    float jitter = fract(52.9829189 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715))));
    float sum = 0.0;
    constexpr int steps = 10;
    for (int i = 0; i < steps; i++) {
        float far = 1.4 + (float(i) + jitter) * 1.25;
        float3 at = way * far;
        float beam = medusaShaft(f, ripples, at) * medusaReach(f, at.y) * exp(-0.13 * far);
        beam *= medusaShade(f, f.shade0, at) * medusaShade(f, f.shade1, at) * medusaShade(f, f.shade2, at);
        sum += beam;
    }
    light += f.sun.rgb * sum * 0.030;
    // From below nearly all one sees is light water. So all around it gets as dark as in the other views, and
    // they swim in front of a light and not in front of a wall.
    light *= mix(1.0, smoothstep(0.52, 0.97, toward), 0.8 * smoothstep(0.35, 0.75, f.up.z));
    // The surface, broken up by its waves, right where the light falls in
    float2 surface = way.xz / max(way.y, 0.3) * 0.32;
    float4 waves = medusaLayers(f, surface, 1.7 * surface);
    float broken = ripples.sample(medusaTiled, waves.xy, level(0.0)).r *
                   ripples.sample(medusaTiled, waves.zw, level(0.0)).g;
    float near = max(toward, 0.0);
    float window = pow(near, 60.0) * (0.35 + 5.0 * broken * broken) + 0.10 * pow(near, 9.0);
    light += f.sun.rgb * window * medusaLight(f, 4.0);
    return float4(light, 1.0);
}

// Nine texels wide, in one direction.
fragment float4 medusaBlurFragment(FSQuadOut in [[stage_in]],
                                   constant float2& step [[buffer(0)]],
                                   texture2d<float> from [[texture(0)]]) {
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 texel = step / float2(from.get_width(), from.get_height());
    float4 sum = from.sample(medusaSmooth, uv) * 0.2270270;
    sum += (from.sample(medusaSmooth, uv + texel * 1.3846154) +
            from.sample(medusaSmooth, uv - texel * 1.3846154)) * 0.3162162;
    sum += (from.sample(medusaSmooth, uv + texel * 3.2307692) +
            from.sample(medusaSmooth, uv - texel * 3.2307692)) * 0.0702703;
    return sum;
}

fragment float4 medusaCopyFragment(FSQuadOut in [[stage_in]], texture2d<float> from [[texture(0)]]) {
    return from.sample(medusaSmooth, float2(in.uv.x, 1.0 - in.uv.y));
}

// ---- The bell

// A point of the bell with a radius of 1, upright. `v` runs from its top to its edge. `inside` is 0 for the
// outer skin and 1 for the inner one.
static float3 medusaBell(const device MedusaBody& b, float v, float phi, float squeeze, float inside) {
    float height = b.shape.x, lappets = b.shape.y;
    float notch = 1.0 - fabs(cos(0.5 * lappets * phi));
    float theta = v * kMedusaEnd * (1.0 - 0.085 * notch * notch * smoothstep(0.72, 1.0, v));
    float q = smoothstep(0.08, 1.0, v);
    float c;
    float s = sincos(theta, c);
    float r = pow(max(s, 0.0), 0.92);
    float y = height * c;
    r *= 1.0 - (0.08 + 0.32 * q) * squeeze;
    y = y * (1.0 + 0.24 * squeeze) - 0.16 * squeeze * q * height;
    // Folds, deeper while it closes
    r *= 1.0 + cos(lappets * phi) * q * q * (0.012 + 0.045 * max(squeeze, 0.0));
    float thin = 1.0 - v * v;
    r *= 1.0 - inside * 0.075 * thin;
    y -= inside * (0.20 * height * thin + 0.01);
    return float3(cos(phi) * r, y, sin(phi) * r);
}

// All of it is taken where a sample is and not in the middle of the pixel. The frills of the arms have
// triangles that are thinner than one, and past their edges the light was less than nothing: black dots.
struct MedusaSkinOut {
    float4 position [[position]];
    float3 seen [[centroid_perspective]];
    float3 normal [[centroid_perspective]];
    float2 place [[centroid_perspective]];  // around in quarter turns, and from the top to the edge
    float3 core [[centroid_perspective]];
    float3 glass [[centroid_perspective]];
    float glow [[centroid_perspective]];
    float light [[centroid_perspective]];   // of its own
    float sun [[centroid_perspective]];     // from above, as much as gets here
    float pulse [[centroid_perspective]];
    float haze [[centroid_perspective]];
    float speckles [[centroid_perspective]];
};

vertex MedusaSkinOut medusaBellVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      constant MedusaFrame& f [[buffer(3)]],
                                      const device MedusaBody* bodies [[buffer(4)]],
                                      const device MedusaKnot* knots [[buffer(5)]],
                                      const device MedusaKnot* nows [[buffer(6)]],
                                      // Columns, rows, which skin, and the first body
                                      constant float4& grid [[buffer(7)]],
                                      texture2d<float> ripples [[texture(0)]]) {
    const device MedusaBody& b = bodies[instance + uint(grid.w)];
    uint columns = uint(grid.x);
    float phi = float(id % (columns + 1)) / grid.x * 6.2831853;
    float v = float(id / (columns + 1)) / grid.y;
    float inside = grid.z;
    int who = int(b.life.x);
    float delay = b.life.y;
    MedusaPast now = medusaPast(knots, nows, f, who, delay);
    // The edge is a little behind the rest.
    MedusaPast late = medusaPast(knots, nows, f, who, delay + kMedusaLate * v * v);
    float e = 0.012;
    float side = v < 0.5 ? 1.0 : -1.0;
    float3 p = medusaBell(b, v, phi, late.squeeze, inside);
    float3 down = (medusaBell(b, v + side * e, phi, late.squeeze, inside) - p) * side;
    float3 around = v < 0.002 ? float3(-sin(phi), 0.0, cos(phi)) * 0.01
                              : medusaBell(b, v, phi + e, late.squeeze, inside) - p;
    float3 normal = v < 0.002 ? float3(0.0, 1.0, 0.0) : normalize(cross(around, down));

    MedusaSkinOut out;
    float3 up = normalize(now.up);
    float3 at = medusaStance(up, b.life.z, p) * b.place.w;
    out.seen = b.place.xyz + medusaPart(f, b, at);
    out.normal = medusaPart(f, b, medusaStance(up, b.life.z, normal));
    out.position = medusaProject(u, f, out.seen);
    out.place = float2(phi / 1.5707963, v);
    out.core = b.core.rgb;
    out.glass = b.glass.rgb;
    out.glow = b.glass.a;
    out.light = b.core.a;
    float3 water = medusaWater(f, out.seen);
    out.sun = medusaReach(f, water.y) * (0.45 + 1.1 * medusaShaft(f, ripples, water));
    out.pulse = medusaPast(knots, nows, f, who, delay + 0.14 * v).pulse;
    out.haze = b.haze.x;
    out.speckles = b.more.y;
    return out;
}

// What both skins have in common: how much jelly the eye looks through, and what falls on it.
struct MedusaLook {
    float facing, through, wrap, shine, against;
    float3 mirror;
};

static MedusaLook medusaLook(constant MedusaFrame& f, float3 seen, float3 normal) {
    float3 n = normalize(normal), eye = -normalize(seen);
    float side = dot(n, eye);
    MedusaLook l;
    l.facing = fabs(side);
    l.through = 1.0 / (l.facing + 0.09);
    float upness = dot(n, f.up.xyz);
    l.wrap = 0.35 + 0.65 * saturate(0.5 + 0.5 * upness);
    float3 turned = side < 0.0 ? -n : n;
    float3 back = reflect(-eye, turned);
    float above = dot(back, f.up.xyz);
    l.mirror = mix(f.middle.rgb, f.top.rgb * 2.5, smoothstep(-0.2, 0.9, above));
    float3 source = normalize(medusaSeen(f, f.source.xyz));
    l.shine = pow(saturate(dot(back, source)), 60.0);
    // Whatever stands before the light has a bright edge.
    l.against = pow(saturate(dot(-eye, source)), 12.0);
    return l;
}

// The outer skin: clear, with a bright rim, a wet shine and speckles.
fragment float4 medusaGlassFragment(MedusaSkinOut in [[stage_in]],
                                    constant MedusaFrame& f [[buffer(3)]],
                                    texture2d<float> skin [[texture(1)]]) {
    MedusaLook l = medusaLook(f, in.seen, in.normal);
    float4 marks = skin.sample(medusaTiled, float2(in.place.x, in.place.y));
    float speck = marks.g * in.speckles;
    float rim = pow(1.0 - l.facing, 3.0);
    float solid = 1.0 - exp(-(0.014 + 0.05 * speck) * l.through);
    float lit = in.light * (0.02 + 1.35 * in.glow + 0.35 * in.pulse);
    float3 color = in.glass * solid * (1.6 * lit + 0.40 * in.sun * l.wrap);
    color += in.glass * rim * (0.55 * lit + (0.14 + 0.8 * l.against) * in.sun);
    float glimmer = 0.35 * lit + 0.12 * in.sun + 0.55 * f.sparkle * in.light;
    color += mix(in.glass, in.core, 0.6) * speck * glimmer * l.wrap;
    float mirror = 0.02 + 0.98 * pow(1.0 - l.facing, 5.0);
    color += l.mirror * mirror * 0.8 * min(in.sun, 1.0) + f.sun.rgb * l.shine * 0.30 * in.sun;
    float keep = 1.0 - in.haze;
    return float4(color, solid * 0.55) * keep;
}

// The inner one: canals that run from the middle to the edge, rings of muscle, and the light of the organs.
fragment float4 medusaMuscleFragment(MedusaSkinOut in [[stage_in]],
                                     constant MedusaFrame& f [[buffer(3)]],
                                     texture2d<float> skin [[texture(1)]]) {
    MedusaLook l = medusaLook(f, in.seen, in.normal);
    float v = in.place.y;
    float4 marks = skin.sample(medusaTiled, float2(in.place.x, v));
    float edge = smoothstep(0.90, 0.985, v);
    float canal = marks.r;
    float muscle = marks.b * smoothstep(0.35, 0.8, v);
    float thick = 0.012 + 0.085 * canal + 0.022 * muscle + 0.11 * edge + 0.020 * marks.a;
    float solid = 1.0 - exp(-thick * l.through);
    float inner = exp(-3.0 * v * v);
    float lit = in.light * (0.02 + 1.4 * in.glow + 0.5 * in.pulse);
    float3 color = mix(in.glass, in.core, 0.55 * inner + 0.45 * canal + 0.35 * edge);
    color *= solid * (lit * (1.0 + 1.6 * canal + 1.3 * edge + 0.9 * inner) + 0.28 * in.sun * l.wrap);
    float keep = 1.0 - in.haze;
    return float4(color, solid * 0.65) * keep;
}

// ---- What is inside: loops of tissue around the stomach, which hang down from the dome like petals

constant int kMedusaLoops = 6;  // room for this many

vertex MedusaSkinOut medusaOrganVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                       constant VizUniforms& u [[buffer(0)]],
                                       constant MedusaFrame& f [[buffer(3)]],
                                       const device MedusaBody* bodies [[buffer(4)]],
                                       const device MedusaKnot* knots [[buffer(5)]],
                                       const device MedusaKnot* nows [[buffer(6)]],
                                       constant float4& grid [[buffer(7)]]) {
    const device MedusaBody& b = bodies[instance / kMedusaLoops + uint(grid.w)];
    uint columns = uint(grid.x);
    float across = float(id % (columns + 1)) / grid.x * 6.2831853;
    float along = float(id / (columns + 1)) / grid.y;
    int who = int(b.life.x);
    float delay = b.life.y;
    MedusaPast now = medusaPast(knots, nows, f, who, delay);
    float size = b.more.z, loops = b.haze.y;
    float number = float(instance % kMedusaLoops);
    // A horseshoe that is open toward the middle. It is a band that is longer than its place, so it goes up
    // and down.
    float a = mix(-2.6, 2.6, along);
    float loop = 0.155 * size, wide = min(1.15, 1.10 * tan(M_PI_F / loops));
    float wave = 5.0 * a + 2.0 * number;
    float3 middle = float3(loop * cos(a), 0.24 * loop * sin(wave), wide * loop * sin(a));
    float3 along3 = normalize(float3(-sin(a), 1.2 * cos(wave), wide * cos(a)));
    float3 side = normalize(cross(along3, float3(0.0, 1.0, 0.0))), other = cross(side, along3);
    float3 normal = side * cos(across) + other * sin(across);
    float tube = 0.028 * size * (1.0 + 0.16 * sin(a * 5.0 + 1.0 + number));
    tube *= sqrt(smoothstep(0.0, 0.07, along) * smoothstep(1.0, 0.93, along));
    float3 p = middle + normal * tube;
    float hangs = b.haze.z + 0.25 * now.squeeze;
    float lean;
    float drop = sincos(hangs, lean);
    p = float3(lean * p.x + drop * p.y, lean * p.y - drop * p.x, p.z);
    normal = float3(lean * normal.x + drop * normal.y, lean * normal.y - drop * normal.x, normal.z);
    p.x += 0.225 * size;
    p.xz *= 1.0 - 0.16 * now.squeeze;
    p.y += b.shape.x * (0.56 + 0.10 * now.squeeze);
    float c;
    float s = sincos((number + 0.5) * 6.2831853 / loops, c);
    p = float3(c * p.x - s * p.z, p.y, s * p.x + c * p.z);
    normal = float3(c * normal.x - s * normal.z, normal.y, s * normal.x + c * normal.z);

    MedusaSkinOut out;
    float3 up = normalize(now.up);
    out.seen = b.place.xyz + medusaPart(f, b, medusaStance(up, b.life.z, p) * b.place.w);
    out.normal = medusaPart(f, b, medusaStance(up, b.life.z, normal));
    out.position = medusaProject(u, f, out.seen);
    if (number >= loops) { out.position = float4(0.0, 0.0, -1.0, 1.0); }
    out.place = float2(along * 3.0, across / 6.2831853);
    out.core = b.core.rgb;
    out.glass = b.glass.rgb;
    out.glow = b.glass.a;
    out.light = b.core.a;
    out.sun = medusaReach(f, medusaWater(f, out.seen).y);
    out.pulse = now.levels.x;
    out.haze = b.haze.x;
    out.speckles = 0.0;
    return out;
}

// Soft tissue that glows from within, so it is brightest in the middle and has no hard edge.
fragment float4 medusaOrganFragment(MedusaSkinOut in [[stage_in]],
                                    constant MedusaFrame& f [[buffer(3)]],
                                    texture2d<float> skin [[texture(1)]]) {
    MedusaLook l = medusaLook(f, in.seen, in.normal);
    float grain = skin.sample(medusaTiled, in.place).a;
    float solid = (0.16 + 0.30 * grain) * smoothstep(0.0, 0.75, l.facing);
    float lit = in.light * (0.04 + 0.45 * in.glow + 1.3 * in.pulse * in.pulse);
    float3 color = in.core * solid * (1.4 * lit * (0.6 + 0.8 * grain) + 0.20 * in.sun * l.wrap);
    return float4(color, solid * 0.6) * (1.0 - in.haze);
}

// ---- What hangs from it

// Where something is that left the bell at `root` some time ago: the bell has moved on since, and it hasn't.
struct MedusaTrail {
    float3 at;        // in the water, seen from the middle of the bell as it is now
    MedusaPast past;
};

// Slow waves that stand in the water, so whatever is drawn through it passes through them.
static float3 medusaSway(constant MedusaFrame& f, float down, float seed, float own) {
    float a = 1.9 * down + seed, b = 3.7 * down + 2.3 * own, slow = 0.35 * f.sway, fast = 0.6 * f.sway;
    return float3(sin(a + slow) + 0.45 * sin(b + own - fast), 0.0,
                  cos(0.83 * a + 1.3 * seed + slow) + 0.45 * cos(1.1 * b + 2.0 * own - fast));
}

struct MedusaThreadOut {
    float4 position [[position]];
    float3 color;
    float alpha;
    float across [[center_no_perspective]];
    float width;      // in pixels
};

vertex MedusaThreadOut medusaThreadVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                          constant VizUniforms& u [[buffer(0)]],
                                          constant MedusaFrame& f [[buffer(3)]],
                                          const device MedusaBody* bodies [[buffer(4)]],
                                          const device MedusaKnot* knots [[buffer(5)]],
                                          const device MedusaKnot* nows [[buffer(6)]],
                                          constant float4& grid [[buffer(7)]]) {
    // There are `grid.x` to a jellyfish, with `grid.y` pieces each. `grid.z` picks those in front of the bell
    // (1) or behind it (0), and `grid.w` is the first body.
    uint count = uint(grid.x);
    const device MedusaBody& b = bodies[instance / count + uint(grid.w)];
    uint number = instance % count;
    // More pieces where it leaves the bell, because it bends most there.
    float s = pow(float(id / 2) / grid.y, 1.7), side = float(id % 2) * 2.0 - 1.0;
    int who = int(b.life.x);
    float delay = b.life.y;
    float phi = (float(number) + 0.5) / grid.x * 6.2831853 + 0.10 * sin(float(number) * 2.4);
    float own = scatter(number * 7919u + uint(b.life.w * 65536.0)) * 6.2831853;
    float length3 = b.more.x * (0.50 + 0.50 * scatter(number * 104729u + uint(b.life.w * 65536.0)));
    float radius = b.place.w;

    float3 points[2];
    MedusaPast now = medusaPast(knots, nows, f, who, delay);
    float light = 0.0, pulse = 0.0;
    float3 root = 0.0;
    for (int k = 0; k < 2; k++) {
        float t = s + float(k) * 0.006;
        float down = t * length3;                       // in radii of the bell
        float age = min(down * radius / b.more.w, kMedusaOldest);
        MedusaPast past = medusaPast(knots, nows, f, who, delay + age);
        // A stroke runs down it as a wave, much faster than the water goes by. Otherwise it would have a kink
        // wherever the edge has moved in faster than the bell has got on. It begins exactly as late as the
        // skin is there. Two thousandths of a second more put its end into the water beside the bell.
        float root2 = kMedusaRoot * kMedusaRoot;
        MedusaPast wave = medusaPast(knots, nows, f, who, delay + kMedusaLate * root2 + 0.08 * down);
        float squeeze = mix(wave.squeeze, wave.slack, smoothstep(0.0, 0.60, down));
        squeeze = mix(squeeze, 0.30, 1.0 - exp(-0.45 * down));
        float3 local = medusaBell(b, kMedusaRoot, phi, squeeze, 0.5);
        local.xz *= 1.0 - 0.45 * smoothstep(0.0, 1.0, t);
        float3 at = medusaStance(normalize(past.up), b.life.z, local) * radius + (past.moved - now.moved);
        float loose = 0.16 * radius * smoothstep(0.0, 1.6, down) * (0.5 + 0.30 * down);
        float gone = (past.moved.y - now.moved.y) / radius;
        at += loose * medusaSway(f, gone, 0.9 * sin(phi) + b.life.w * 6.0, own);
        points[k] = b.place.xyz + medusaPart(f, b, at);
        if (k == 0) {
            MedusaPast shone = medusaPast(knots, nows, f, who, delay + 0.10 + down * 0.16);
            light = shone.levels.z;
            pulse = shone.pulse;
            root = local;
        }
    }
    float4 a = medusaProject(u, f, points[0]), c = medusaProject(u, f, points[1]);
    float2 aspect = float2(u.resolution.x / u.resolution.y, 1.0);
    float2 way = (c.xy / max(c.w, 0.2) - a.xy / max(a.w, 0.2)) * aspect;
    way = way / max(length(way), 1e-5);
    float thick = 0.0052 * radius * (1.0 - 0.6 * s) * (0.35 + 0.65 * smoothstep(0.0, 0.12, s * length3));
    float wide = thick * f.lens / max(a.w, 0.3) * 0.5 * u.resolution.y;
    float shown = max(wide, 0.75);
    float2 off = float2(-way.y, way.x) * side * (shown + 0.75) / (0.5 * u.resolution.y);
    MedusaThreadOut out;
    out.position = a;
    out.position.xy += off / aspect * a.w;
    out.across = side * (shown + 0.75);
    out.width = shown;
    float beads = 0.75 + 0.45 * sin(s * length3 * 26.0 + own);
    float tip = (1.0 - smoothstep(0.55, 1.0, s)) * smoothstep(0.35, 1.2, a.w);
    float sun = medusaReach(f, medusaWater(f, points[0]).y);
    float keep = (1.0 - b.haze.x) * tip * min(wide / shown, 1.0);
    // Those behind the bell are drawn before it, and all others after.
    float3 outward = medusaStance(normalize(now.up), b.life.z, float3(root.x, 0.0, root.z));
    float3 toward = medusaPart(f, b, outward);
    bool isBehind = dot(toward, normalize(b.place.xyz)) > 0.0;
    keep *= isBehind == (grid.z < 0.5) ? 1.0 : 0.0;
    if (keep <= 0.0) { out.position = float4(0.0, 0.0, -1.0, 1.0); }
    // What was loud a moment ago is a band of light on its way down.
    float band = 2.2 * light * light;
    float lit = b.core.a * (0.03 + 0.35 * b.glass.a + band * beads + 0.35 * pulse) * (1.15 - 0.75 * s);
    out.color = mix(b.core.rgb, b.glass.rgb, 0.25) * (0.55 * lit + 0.09 * sun) * keep;
    out.alpha = keep * 0.35;
    return out;
}

fragment float4 medusaThreadFragment(MedusaThreadOut in [[stage_in]]) {
    float cover = saturate(in.width + 0.5 - fabs(in.across));
    // Clear like the bell, so its edges are brighter as soon as it is wide enough to have any.
    float x = saturate(fabs(in.across) / in.width);
    float tube = mix(1.0, 0.55 + 0.75 * x * x, saturate(in.width - 1.5));
    return float4(in.color * tube, in.alpha) * cover;
}

// The arms: two frilled sheets each, crossed, that wind around each other.
vertex MedusaSkinOut medusaArmVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                     constant VizUniforms& u [[buffer(0)]],
                                     constant MedusaFrame& f [[buffer(3)]],
                                     const device MedusaBody* bodies [[buffer(4)]],
                                     const device MedusaKnot* knots [[buffer(5)]],
                                     const device MedusaKnot* nows [[buffer(6)]],
                                     constant float4& grid [[buffer(7)]]) {
    const device MedusaBody& b = bodies[instance / 8 + uint(grid.w)];
    uint arm = (instance % 8) / 2, sheet = instance % 2;
    uint columns = uint(grid.x);
    float q0 = float(id % (columns + 1)) / grid.x * 2.0 - 1.0;
    float s0 = float(id / (columns + 1)) / grid.y;
    int who = int(b.life.x);
    float delay = b.life.y, radius = b.place.w;
    float own = scatter(arm * 7919u + uint(b.life.w * 65536.0) + 31u);
    float phi = (float(arm) + 0.5) * 1.5707963;
    float reach = b.shape.z * (0.75 + 0.35 * own);
    MedusaPast now = medusaPast(knots, nows, f, who, delay);

    // Three places on its way. What is drawn is a line that is smooth through them.
    float3 middles[3];
    float down0 = s0 * reach, step = min(0.05 + 0.5 * down0, 0.16);
    for (int k = 0; k < 3; k++) {
        float down = max(down0 + float(k - 1) * step, 0.0);
        float age = min(down * radius / b.more.w, kMedusaOldest);
        MedusaPast past = medusaPast(knots, nows, f, who, delay + age);
        float turn = phi + 0.55 * down + 0.5 * sin(0.8 * down + own * 6.0);
        float away = 0.10 + 0.13 * smoothstep(0.0, 0.8, down) + 0.05 * down * (1.0 - 0.3 * down / reach);
        float3 local = float3(cos(turn) * away, b.shape.x * 0.36 * exp(-6.0 * down), sin(turn) * away);
        float3 at = medusaStance(normalize(past.up), b.life.z, local) * radius + (past.moved - now.moved);
        float loose = 0.11 * radius * smoothstep(0.0, 1.5, down) * (0.4 + 0.35 * down);
        at += loose * medusaSway(f, (past.moved.y - now.moved.y) / radius, b.life.w * 6.0, own * 6.0);
        middles[k] = at / radius;
    }
    MedusaPast shone = medusaPast(knots, nows, f, who, delay + down0 * 0.14);
    float3 middle = 0.25 * middles[0] + 0.5 * middles[1] + 0.25 * middles[2];
    float3 way = middles[2] - middles[0];
    float stretch = length(way) / (2.0 * step);
    float3 along = way / max(length(way), 1e-5);
    float3 bend = (middles[0] - 2.0 * middles[1] + middles[2]) / (step * step);
    float curve = length(bend - along * dot(bend, along)) / max(stretch * stretch, 0.04);
    // Its sides come along by the shortest way from hanging straight down, so nothing turns over where it
    // bends.
    float3 side = medusaStance(-along, 0.0, float3(1.0, 0.0, 0.0));
    float3 other = medusaStance(-along, 0.0, float3(0.0, 0.0, 1.0));
    float wind = 1.6 * s0 * reach + phi + (sheet == 1 ? 1.5707963 : 0.0);
    float3 one = side * cos(wind) + other * sin(wind), two = other * cos(wind) - side * sin(wind);
    float wide = b.shape.w * smoothstep(-0.02, 0.10, s0) * pow(max(1.0 - s0, 0.0), 0.65);
    // A sheet that is wider than the bend it goes around folds over itself, and that looks like shards.
    float tight = wide * 1.2 * curve / 0.6;
    float tame = 1.0 / sqrt(sqrt(1.0 + tight * tight * tight * tight));
    wide *= tame;
    float much3 = tame * min(stretch, 1.0);
    float3 p[3];
    for (int k = 0; k < 3; k++) {
        float q = q0 + (k == 1 ? 0.03 : 0.0), s = s0 + (k == 2 ? 0.0015 : 0.0);
        float d = s * reach;
        float edge = pow(fabs(q), 1.7);
        float sign2 = q < 0.0 ? 1.9 : 0.0;
        // The edge is much longer than the middle, so it lies in folds, and those in smaller ones. They are
        // uneven and soft. As steep as they are wide, they looked like a row of thorns from the side.
        float warp = d + 0.055 * sin(4.1 * d + own * 11.0) + 0.012 * sin(9.7 * d + sign2);
        float much = 0.55 + 0.45 * sin(2.3 * d + own * 17.0 + 2.0 * sign2);
        float frill = sin(11.0 * warp + own * 9.0 + sign2 + 1.2 * q) * much;
        float small = sin(25.0 * warp + own * 5.0 + 2.0 * sign2 + 2.0 * q) * smoothstep(0.35, 1.0, fabs(q));
        float fold = 0.35 * sin(4.3 * d + own * 20.0 + float(sheet)) * (1.0 - q * q);
        float width2 = 0.78 + 0.22 * sin(3.1 * d + sign2 + own * 7.0) +
                       0.02 * cos(25.0 * warp + own * 5.0 + 2.0 * sign2);
        float gather = 0.022 * edge * cos(11.0 * warp + own * 9.0 + sign2);
        p[k] = (middle + along * ((s - s0) * reach * stretch + gather * much3) + one * q * wide * width2 +
                two * wide * much3 * (0.30 * edge * frill + 0.045 * edge * small + fold)) * radius;
    }
    MedusaSkinOut out;
    out.seen = b.place.xyz + medusaPart(f, b, p[0]);
    float3 n = cross(p[1] - p[0], p[2] - p[0]);
    // At its tip the sheet has no width and no side.
    out.normal = medusaPart(f, b, length(n) > 1e-9 ? normalize(n) : two);
    out.position = medusaProject(u, f, out.seen);
    out.place = float2(q0, s0 * reach);
    out.core = b.core.rgb;
    out.glass = b.glass.rgb;
    out.glow = 0.25 * b.glass.a + 1.9 * shone.levels.y * shone.levels.y;
    out.light = b.core.a * (1.0 - 0.45 * s0);
    out.sun = medusaReach(f, medusaWater(f, out.seen).y);
    out.pulse = shone.pulse;
    out.haze = 1.0 - (1.0 - b.haze.x) * smoothstep(1.0, 0.80, s0) * smoothstep(0.35, 1.2, out.position.w);
    out.speckles = s0;
    return out;
}

fragment float4 medusaArmFragment(MedusaSkinOut in [[stage_in]],
                                  constant MedusaFrame& f [[buffer(3)]],
                                  texture2d<float> skin [[texture(1)]]) {
    MedusaLook l = medusaLook(f, in.seen, in.normal);
    float grain = skin.sample(medusaTiled, float2(in.place.x * 0.35, in.place.y * 0.6)).a;
    // Thicker toward its edge, and thin again at the very end of it, so that no fold ends in a hard line.
    float edge = smoothstep(0.60, 0.88, fabs(in.place.x)), end = smoothstep(1.0, 0.90, fabs(in.place.x));
    float solid = 1.0 - exp(-(0.018 + 0.030 * grain + 0.07 * edge * edge) * end *
                                min(l.through, mix(6.5, 3.0, smoothstep(0.35, 0.9, in.speckles))));
    float lit = in.light * (0.03 + 1.0 * in.glow + 0.35 * in.pulse);
    float3 color = mix(in.core, in.glass, 0.25 * edge);
    color *= solid * (0.85 * lit + 0.12 * in.sun * l.wrap);
    return float4(color, solid * 0.6) * (1.0 - in.haze);
}

// ---- Snow

struct MedusaSnowOut {
    float4 position [[position]];
    float2 corner;
    float3 color;
};

// How far one of them floats to and fro, and how much it glimmers, if it is alive.
static float4 medusaFloat(constant MedusaFrame& f, float seed) {
    float3 way = float3(sin(0.5 * f.sway + seed * 40.0), sin(0.4 * f.sway + seed * 70.0),
                        cos(0.45 * f.sway + seed * 90.0));
    float glimmer = pow(0.5 + 0.5 * sin(1.5 * f.sway + seed * 300.0), 2.0);
    return float4(0.10 * way, step(0.55, fract(seed * 7.31)) * glimmer);
}

vertex MedusaSnowOut medusaSnowVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      constant MedusaFrame& f [[buffer(3)]],
                                      constant float2& range [[buffer(7)]],  // from this far away to that
                                      texture2d<float> ripples [[texture(0)]]) {
    float3 box = float3(16.0, 16.0, 16.0);
    uint first = instance * 3u + 11u;
    float3 home = float3(scatter(first), scatter(first + 1u), scatter(first + 2u)) * box;
    // The box has the camera at one side of it, not in the middle.
    float3 center = medusaWater(f, float3(0.0, 0.0, 7.0));
    float3 p = home - f.way.xyz - center;
    p -= box * floor(p / box + 0.5);
    float3 rim = 1.0 - smoothstep(0.42, 0.5, fabs(p) / box);
    p += center;
    float seed = scatter(instance + 77777u);
    float4 floats = medusaFloat(f, seed);
    p += floats.xyz;
    float3 seen = medusaSeen(f, p);
    float2 corner = float2(id & 1, id >> 1) * 2.0 - 1.0;
    MedusaSnowOut out;
    out.position = medusaProject(u, f, seen);
    float pixels = 0.5 * u.resolution.y * f.lens / max(seen.z, 0.3);
    float size = (0.0035 + 0.0065 * seed * seed) * pixels;
    // Out of focus, it is larger and paler.
    float blur = fabs(1.0 / max(seen.z, 0.3) - 1.0 / 4.0) * 0.016 * u.resolution.y;
    float shown = sqrt(size * size + blur * blur + 0.7);
    out.position.xy += corner * shown * 1.6 / (0.5 * u.resolution) * out.position.w;
    out.corner = corner * 1.6;
    float bright = min(size * size / (shown * shown), 1.0) * rim.x * rim.y * rim.z;
    bright *= smoothstep(range.x, range.x + 0.4, seen.z) * smoothstep(range.y, range.y - 0.6, seen.z);
    bright *= exp(-0.13 * seen.z);
    float sun = medusaReach(f, p.y) * (0.25 + 1.2 * medusaShaft(f, ripples, p));
    // Some of it is alive and glimmers with the treble.
    out.color = f.sun.rgb * (1.1 * sun + 0.05 + 5.0 * f.sparkle * floats.w) * bright;
    if (bright <= 0.0005) { out.position = float4(0.0, 0.0, -1.0, 1.0); }
    return out;
}

fragment float4 medusaSnowFragment(MedusaSnowOut in [[stage_in]]) {
    return float4(in.color * exp(-1.8 * dot(in.corner, in.corner)), 0.0);
}

// ---- What is made once

// The skin of a bell for a quarter turn. Red are the canals, green the speckles, blue the rings of muscle,
// and alpha a mottled grain.
static float medusaTile(float2 p, int2 size, uint salt) {
    int2 i = int2(floor(p));
    float2 t = fract(p);
    t = t * t * (3.0 - 2.0 * t);
    auto at = [&](int x, int y) {
        int2 q = int2(((i.x + x) % size.x + size.x) % size.x, ((i.y + y) % size.y + size.y) % size.y);
        return scatter(uint(q.x) * 1597334677u ^ uint(q.y) * 3812015801u ^ salt * 2798796415u);
    };
    return mix(mix(at(0, 0), at(1, 0), t.x), mix(at(0, 1), at(1, 1), t.x), t.y);
}

static float medusaTiles(float2 uv, int2 size, uint salt, int octaves) {
    float sum = 0.0, weight = 0.5, all = 0.0;
    for (int i = 0; i < octaves; i++) {
        sum += weight * medusaTile(uv * float2(size), size, salt + uint(i));
        all += weight;
        weight *= 0.5;
        size *= 2;
    }
    return sum / all;
}

kernel void medusaSkinKernel(texture2d<float, access::write> skin [[texture(0)]],
                             uint2 id [[thread_position_in_grid]]) {
    float2 uv = (float2(id) + 0.5) / float2(skin.get_width(), skin.get_height());
    float v = uv.y;
    // As far around as it is really, so that a line is as wide everywhere.
    float around = max(sin(v * kMedusaEnd), 0.02) * 1.5707963;
    float wiggle = (medusaTiles(uv, int2(8, 10), 5u, 3) - 0.5) * 0.030;
    // Four canals to a quarter turn. Each of them branches on its way to the edge.
    float x = uv.x * 4.0 + wiggle * 4.0 * smoothstep(0.15, 0.5, v);
    float near = fract(x) - 0.5;
    float odd = fmod(floor(x) + 4.0, 2.0);
    float line = fabs(near);
    float start = odd < 0.5 ? 0.42 : 0.55;
    float open = smoothstep(start, start + 0.22, v);
    if (v > start) { line = min(line, fabs(fabs(near) - 0.17 * open)); }
    if (v > start + 0.24) {
        float more = smoothstep(start + 0.24, start + 0.40, v);
        line = min(line, fabs(fabs(fabs(near) - 0.17) - 0.085 * more));
        line = min(line, fabs(fabs(near) - 0.17 - 0.17 * more));
    }
    float far = line / 4.0 * around;
    float width = mix(0.0085, 0.0045, smoothstep(0.3, 0.9, v));
    float canal = smoothstep(width * 1.5, width * 0.4, far) * smoothstep(0.10, 0.2, v);
    canal += 0.35 * exp(-far * far / (width * width * 14.0)) * smoothstep(0.10, 0.2, v);
    // The canal that runs around the edge
    canal = max(canal, smoothstep(0.012, 0.004, fabs(v - 0.945)));

    // Speckles, thick at the top and thin toward the edge
    float specks = 0.0;
    for (int layer = 0; layer < 2; layer++) {
        int2 cells = layer == 0 ? int2(26, 28) : int2(47, 50);
        float2 p = uv * float2(cells);
        for (int y = -1; y <= 1; y++) {
            for (int cx = -1; cx <= 1; cx++) {
                int2 cell = int2(floor(p)) + int2(cx, y);
                int2 q = int2((cell.x + cells.x) % cells.x, cell.y);
                uint seed = uint(q.x) * 1597334677u ^ uint(q.y) * 3812015801u ^ uint(layer + 9) * 2798796415u;
                float2 at = float2(cell) + 0.5 + 0.7 * (float2(scatter(seed), scatter(seed + 1u)) - 0.5);
                float2 off = (p - at) / float2(cells) * float2(around, 1.8);
                float size = 0.0035 + 0.0085 * pow(scatter(seed + 2u), 3.0);
                float speck = smoothstep(size, size * 0.35, length(off));
                specks = max(specks, speck * step(0.35, scatter(seed + 3u)));
            }
        }
    }
    specks *= 1.0 - 0.6 * smoothstep(0.55, 0.95, v);

    float rings = 0.5 + 0.5 * sin(v * 230.0 + 5.0 * medusaTiles(uv, int2(6, 5), 21u, 3));
    rings *= 0.55 + 0.45 * medusaTiles(uv, int2(24, 40), 23u, 2);
    float grain = medusaTiles(uv, int2(12, 14), 40u, 5);
    skin.write(float4(saturate(canal), specks, rings, smoothstep(0.25, 0.75, grain)), id);
}

// Two fields of smooth noise that repeat, for the shafts of light.
kernel void medusaRippleKernel(texture2d<float, access::write> ripples [[texture(0)]],
                               uint2 id [[thread_position_in_grid]]) {
    float2 uv = (float2(id) + 0.5) / float2(ripples.get_width(), ripples.get_height());
    float2 noise = float2(medusaTiles(uv, int2(9, 9), 60u, 3), medusaTiles(uv, int2(7, 7), 70u, 3));
    ripples.write(float4(noise, 0.0, 1.0), id);
}
