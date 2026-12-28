#include "Shared.h"

// A flock of starlings over a pond in winter. The birds are on the GPU, and all that leads them comes from
// StarlingFlight, the light from WinterDusk, and what stands on the shores from WinterShore.
//
// Lengths are heights of the picture: x is 0 in the middle, y is 0 on the horizon, and z runs away from the
// camera.

// Of the options, StarlingFlight reads Falcon and WinterDusk Hour. This is how many birds there are.
constant int kBirds = 0;

struct Starling {
    float4 place;  // and where along its half of the flock it belongs, 0 to 1
    float4 way;    // heights a second, and which half that is, plus up to 0.9 for how crowded it is there
    float4 up;     // out of its back, and a number of its own
};
static_assert(sizeof(Starling) == 48, "MurmurationVisualizer.Flock counts on 48 bytes for a Starling");

// Mirrored by StarlingFlight.Step, StarlingFlight.Anchor and StarlingFlight.Frame.
struct StarlingStep {
    float4 falcon, strike;
    float4 parting;
    float4 spin, eye;
    float4 walls;
    float time, pull, heart, ruffle;
    float crowd, fastest, slowest, count;
    float burst, blows, gust, air;
};
static_assert(sizeof(StarlingStep) == 144, "StarlingStep must stay like StarlingFlight.Step");
struct StarlingAnchor { float4 at, across; };
struct StarlingFrame {
    float4 waves[3];
    float4 strengths;
    float4 falcon;
    float4 falconWay;
    float heart, ruffle, clock, bank;
};
static_assert(sizeof(StarlingFrame) == 112, "StarlingFrame must stay like StarlingFlight.Frame");

// Mirrored by WinterDusk.Light.
struct StarlingLight {
    float4 glow, horizon, low, middle, zenith, lit, shade, ink;
    float sun, depth, drift, waves, flushAt, flush, stars, glitter;
};
static_assert(sizeof(StarlingLight) == 160, "StarlingLight must stay like WinterDusk.Light");

constant int3 kCells = int3(80, 44, 40);
constant float kCell = 0.023;
constant int kAnchors = 8;
constant float kDistance = 1.3;
constant float kHorizon = 0.22;
constant float kFixed = 65536.0;

// The grid goes on forever: a bird that leaves it on one side comes in again on the other. So there is no
// bird without neighbors, wherever the flock is, and two parts of it only meet if they are a whole grid
// apart.
static int3 starlingCell(float3 p) {
    int3 c = int3(floor(p / kCell)) % kCells;
    return select(c, c + kCells, c < 0);
}
static int starlingIndex(int3 c) { return (c.z * kCells.y + c.y) * kCells.x + c.x; }

// Three noises at once, -1 to 1. It repeats after 64 along y.
static float3 starlingWind(float3 p) {
    int3 i = int3(floor(p));
    float3 f = p - float3(i);
    f = f * f * (3.0 - 2.0 * f);
    float3 v = 0.0;
    for (int k = 0; k < 8; k++) {
        int3 o = int3(k & 1, (k >> 1) & 1, k >> 2);
        int3 q = i + o;
        uint h = scramble(uint(q.x) * 1597334677u ^ uint(q.y & 63) * 3812015801u ^ uint(q.z) * 2798796415u);
        float3 w = select(1.0 - f, f, bool3(o));
        v += float3(h & 1023u, (h >> 10) & 1023u, (h >> 20) & 1023u) * (w.x * w.y * w.z);
    }
    return v / 511.5 - 1.0;
}

// What the whole flock is carried by: five long waves that cross. None of them presses it together or tears
// it apart, because the air in each moves along its crests.
static float3 starlingAir(float3 p, float t) {
    float3 v = 0.0;
    v += float3(0.62, -0.48, 0.62) * sin(dot(p, float3(3.1, 6.4, 1.9)) + t * 1.0);
    v += float3(-0.35, 0.88, 0.32) * sin(dot(p, float3(7.2, 1.7, 3.2)) - t * 1.3 + 1.7);
    v += float3(0.30, 0.42, -0.86) * sin(dot(p, float3(-5.1, 9.3, 2.8)) + t * 0.8 + 4.1);
    v += float3(0.80, 0.55, -0.22) * sin(dot(p, float3(5.6, -9.9, -4.4)) - t * 1.1 + 2.9);
    v += float3(-0.52, 0.30, 0.80) * sin(dot(p, float3(12.1, 4.2, 6.3)) + t * 1.7 + 0.6);
    return v * 0.45;
}

// Where in the body of the flock it belongs, as seen from ahead: most are in the middle, and few at the rim.
static float2 starlingShare(uint id) {
    float far = 0.46 * sqrt(-2.0 * log(max(scatter(id * 5u + 1u), 0.035)));
    float turn = 6.2831853 * scatter(id * 5u + 2u);
    return far * float2(cos(turn), sin(turn));
}

static float3 starlingHome(float2 share, float along, int half_, constant StarlingAnchor* rope) {
    float at = clamp(along * float(kAnchors) - 0.5, 0.0, float(kAnchors) - 1.001);
    int first = int(at) + half_ * kAnchors;
    float t = at - floor(at);
    float4 a = rope[first].at, b = rope[first + 1].at;
    float3 across = mix(rope[first].across.xyz, rope[first + 1].across.xyz, t);
    float3 off = cross(a.xyz - b.xyz, across);
    return mix(a.xyz, b.xyz, t) + across * share.x + off / (length(off) + 1e-6) * mix(a.w, b.w, t) * share.y;
}

static Starling starlingNew(uint id, float3 at, float along, float half_) {
    Starling b;
    b.place = float4(at, along);
    b.way = float4(0.0, 0.0, 0.0, half_);
    b.up = float4(0.0, 1.0, 0.0, scatter(id * 5u + 4u));
    return b;
}

kernel void starlingSeed(device Starling* birds [[buffer(0)]],
                         constant StarlingAnchor* rope [[buffer(3)]],
                         uint id [[thread_position_in_grid]]) {
    float along = scatter(id * 5u + 3u);
    float3 home = starlingHome(starlingShare(id), along, int(id & 1u), rope);
    birds[id] = starlingNew(id, home, along, float(id & 1u));
    birds[id].way.xyz = normalize(rope[2].at.xyz - rope[6].at.xyz + 1e-4) * 0.2;
}

// More birds than before: each of the new ones comes out from behind one that is there already.
kernel void starlingJoin(device Starling* birds [[buffer(0)]],
                         constant uint& before [[buffer(1)]],
                         uint id [[thread_position_in_grid]]) {
    Starling one = birds[scramble(id) % before];
    float3 off = float3(scatter(id * 5u), scatter(id * 5u + 2u), scatter(id * 7u + 3u)) - 0.5;
    birds[before + id] = starlingNew(before + id, one.place.xyz + off * 0.012, one.place.w, one.way.w);
    birds[before + id].way.xyz = one.way.xyz;
}

kernel void starlingClear(device uint4* cells [[buffer(1)]], uint id [[thread_position_in_grid]]) {
    cells[id] = 0;
}

kernel void starlingGather(device const Starling* birds [[buffer(0)]],
                           device atomic_int* cells [[buffer(1)]],
                           uint id [[thread_position_in_grid]]) {
    float3 p = birds[id].place.xyz;
    int at = 4 * starlingIndex(starlingCell(p));
    int3 v = int3(birds[id].way.xyz * kFixed);
    atomic_fetch_add_explicit(&cells[at], v.x, memory_order_relaxed);
    atomic_fetch_add_explicit(&cells[at + 1], v.y, memory_order_relaxed);
    atomic_fetch_add_explicit(&cells[at + 2], v.z, memory_order_relaxed);
    atomic_fetch_add_explicit(&cells[at + 3], 1, memory_order_relaxed);
    // Where the flock is as a whole, after the last cell: a few of them are enough to tell.
    if ((id & 31u) == 0u) {
        int3 place = int3(p * kFixed);
        at = 4 * kCells.x * kCells.y * kCells.z;
        atomic_fetch_add_explicit(&cells[at], place.x, memory_order_relaxed);
        atomic_fetch_add_explicit(&cells[at + 1], place.y, memory_order_relaxed);
        atomic_fetch_add_explicit(&cells[at + 2], place.z, memory_order_relaxed);
        atomic_fetch_add_explicit(&cells[at + 3], 1, memory_order_relaxed);
    }
}

kernel void starlingField(device const int4* cells [[buffer(1)]],
                          constant StarlingStep& s [[buffer(2)]],
                          texture3d<float, access::write> field [[texture(0)]],
                          uint3 id [[thread_position_in_grid]]) {
    float4 sum = 0.0;
    for (int z = -1; z <= 1; z++) {
        for (int y = -1; y <= 1; y++) {
            for (int x = -1; x <= 1; x++) {
                int3 c = (int3(id) + int3(x, y, z) + kCells) % kCells;
                sum += float4(cells[starlingIndex(c)]) * float((2 - abs(x)) * (2 - abs(y)) * (2 - abs(z)));
            }
        }
    }
    // How many birds there would be of 130,000.
    field.write(float4(sum.xyz / max(sum.w, 0.01) / kFixed, sum.w / 64.0 * 130000.0 / s.count), id);
}

// Which way a bird goes in the picture, and how fast.
static float2 starlingSeenWay(float3 p, float3 v) {
    float from = max(kDistance + p.z, 0.3);
    return (v.xy - p.xy * (v.z / from)) * (kDistance / from);
}

// Which way it is out of the picture from there, and in z how far it is past the edge. It is all as round
// as it can be, or a flock that is thrown into a corner becomes a box.
static float3 starlingEdge(float2 seen, float4 walls) {
    float2 most = float2(walls.x, 0.5 * (walls.z - walls.y));
    float2 at = seen - float2(0.0, 0.5 * (walls.y + walls.z));
    float round = min(most.x, most.y);
    float2 q = abs(at) - most + round, corner = max(q, 0.0);
    float past = length(corner);
    float2 way = past > 0.0 ? corner / past : (q.x > q.y ? float2(1.0, 0.0) : float2(0.0, 1.0));
    return float3(way * select(float2(1.0), float2(-1.0), at < 0.0), past + min(max(q.x, q.y), 0.0) - round);
}

kernel void starlingStep(device Starling* birds [[buffer(0)]],
                         device const int4* cells [[buffer(1)]],
                         constant StarlingStep& s [[buffer(2)]],
                         constant StarlingAnchor* rope [[buffer(3)]],
                         texture3d<float> field [[texture(0)]],
                         uint id [[thread_position_in_grid]]) {
    constexpr sampler near(filter::linear, address::repeat);
    Starling b = birds[id];
    float3 p = b.place.xyz, v = b.way.xyz;
    int4 all = cells[kCells.x * kCells.y * kCells.z];
    float3 out = p - float3(all.xyz) / max(float(all.w), 1.0) / kFixed;
    if (s.parting.w > 0.0) {
        // Which half it is in from now on is a matter of where it is.
        float side = dot(out, s.parting.xyz) + 0.02 * (b.up.w - 0.5) > 0.0 ? 1.0 : -1.0;
        b.way.w = side > 0.0 ? 0.0 : 1.0;
        v += (s.parting.xyz * side * 1.0 + out / (length(out) + 0.03) * 0.4) * s.parting.w;
    }
    float3 e = 1.0 / float3(kCells), uvw = p / kCell * e;
    float4 here = field.sample(near, uvw);
    float3 slope = float3(
        field.sample(near, uvw + float3(e.x, 0, 0)).w - field.sample(near, uvw - float3(e.x, 0, 0)).w,
        field.sample(near, uvw + float3(0, e.y, 0)).w - field.sample(near, uvw - float3(0, e.y, 0)).w,
        field.sample(near, uvw + float3(0, 0, e.z)).w - field.sample(near, uvw - float3(0, 0, e.z)).w);
    slope /= length(slope) + 1.0;

    // Those that belong to the heart of the flock fly close together, and the farther out one belongs the
    // more room it wants. With the same room for all of them they gathered at the surface, and the flock was
    // a bag with a dark seam.
    float2 share = starlingShare(id);
    float own = smoothstep(0.15, 1.15, length(share));
    float room = 40.0 * s.crowd * mix(1.6, 0.16, own);
    float crowded = 2.15 * min(here.w / room - 1.0, 1.0) * (1.0 + 1.6 * s.burst);
    float3 push = slope * (here.w < room ? 0.45 * (1.0 - 0.8 * own) : -crowded);
    float3 home = starlingHome(share, b.place.w, int(b.way.w), rope);
    float3 toHome = home - p;
    push += toHome * float3(1.0, 1.7, 1.2) * s.pull * (0.6 + b.up.w);
    push += starlingAir(p, s.blows) * s.air;
    // At its edge the flock is thin, and there the wind can get at single birds, and the treble even more.
    float thin = saturate(1.0 - here.w / 26.0);
    push += starlingWind(p * 31.0 + float3(0.0, s.gust, 0.0)) * (2.2 + 5.5 * s.ruffle) * thin;
    float far = length(out);
    // The bass has all of it swell. A push that is strongest in the very middle would leave a hole there.
    push += out * exp(-far * far / 0.05) * s.heart * 12.0;
    push += (cross(s.spin.xyz, p - s.eye.xyz) * s.spin.w - v) * min(s.spin.w, 4.0);

    // The falcon, and the way that it is about to come.
    float3 away = p - s.falcon.xyz;
    away -= s.strike.xyz * saturate(dot(away, s.strike.xyz) / (dot(s.strike.xyz, s.strike.xyz) + 1e-6));
    float gap = length(away);
    float fear = s.falcon.w * exp(-gap * gap / 0.007);
    push += away / (gap + 0.01) * fear * 9.0;

    // The edge of the picture. A straight one would press the flock flat, so this one has waves and is a
    // little different for every bird. They turn back from where they are about to be.
    float scale = kDistance / max(kDistance + p.z, 0.3);
    float2 seen = p.xy * scale;
    float wavy = sin(dot(p, float3(9.0, 11.0, 7.0)) + s.blows)
               + sin(dot(p, float3(-6.0, 19.0, 12.0)) - s.blows);
    float soft = 0.045 * (2.0 + wavy) + 0.16 * b.up.w * b.up.w;
    float3 next = starlingEdge(seen + starlingSeenWay(p, v) * 0.30, s.walls);
    float over = clamp(next.z + 0.10 + soft, 0.0, 0.25);
    push.xy -= next.xy * (over * over * 220.0);
    push.z += (max(-0.45 - p.z, 0.0) - max(p.z - 0.62, 0.0)) * 60.0;

    v += push * s.time;
    v += (here.xyz - v) * (1.0 - exp(-9.6 * s.time / (1.0 + 2.0 * fear)));
    float fast = length(v);
    // Whoever is far behind hurries, or a flock that crosses a wide picture would come apart on the way.
    float hurry = 1.4 * smoothstep(0.12, 0.45, length(toHome));
    v *= clamp(fast, s.slowest, s.fastest * (1.0 + 1.5 * fear + hurry)) / max(fast, 1e-5);
    // Whatever pushes it, none gets out: the nearer to the edge, the slower they fly toward it.
    float3 edge = starlingEdge(seen, s.walls);
    float most = max(-edge.z - soft, -0.05) * 3.5;
    v.xy -= edge.xy * max(dot(starlingSeenWay(p, v), edge.xy) - most, 0.0) / scale;
    p += v * s.time;
    // It leans into its turns, like everything that flies.
    float3 f = normalize(v + 1e-5);
    float3 up = float3(0.0, 1.0, 0.0) + push * 0.30;
    up -= f * dot(up, f);
    b.up.xyz = normalize(mix(b.up.xyz, up / (length(up) + 1e-3), 1.0 - exp(-7.0 * s.time)) + 1e-5);
    b.place.xyz = p;
    b.way.xyz = v;
    b.way.w = floor(b.way.w) + 0.9 * max(smoothstep(50.0, 160.0, here.w), s.eye.w);
    birds[id] = b;
}

struct BirdOut {
    float4 position [[position]];
    float edge [[center_no_perspective]];
    float thick [[center_no_perspective]];
    float dark [[center_no_perspective]];
};

// Where a bird is in this frame. Not every frame has a step, so it hasn't come all of the last one yet.
static float3 starlingPlace(Starling b, constant StarlingFrame& f) {
    return b.place.xyz - b.way.xyz * f.strengths.w;
}

// What the waves do to a bird, 0 to 1: x is how far it banks, and shows its whole wings, and y how far it
// turns edge-on.
//
// Where the flock is thin a wave is dark. Where so many birds are behind one another that it is black
// already, nobody would see that, and so a wave there is a band in which the sky shines through. It has to be
// a band as it is seen, so that all birds behind each other turn at the same time.
static float2 starlingBanks(float3 p, float crowded, constant StarlingFrame& f) {
    float2 seen = p.xy * (kDistance / max(kDistance + p.z, 0.1));
    float dark = 0.0, light = 0.0;
    for (int i = 0; i < 3; i++) {
        float d = length(seen - f.waves[i].xy) - f.waves[i].w;
        // Steep where it comes, and it wears off more slowly.
        float a = d / (d > 0.0 ? 0.092 : 0.134), b = d / (d > 0.0 ? 0.05 : 0.15);
        float k = saturate(1.0 - a * a);
        dark += f.strengths[i] * k * k * k;
        light += min(1.2 * sqrt(f.strengths[i]), 1.0) * smoothstep(0.0, 0.8, 1.0 - b * b);
    }
    return float2(saturate(dark + 0.45 * f.bank) * (1.0 - crowded), saturate(light + 0.5 * f.bank) * crowded);
}

vertex BirdOut starlingBirdVertex(uint corner [[vertex_id]], uint id [[instance_id]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  device const Starling* birds [[buffer(1)]],
                                  constant StarlingFrame& f [[buffer(2)]]) {
    Starling b = birds[id];
    float3 p = starlingPlace(b, f);
    // The treble has each of them rock on its own.
    float rocking = sin(f.clock * (34.0 + 20.0 * b.up.w) + 900.0 * b.up.w);
    p += cross(b.way.xyz, b.up.xyz) * (0.010 * f.ruffle * rocking);
    float scale = kDistance / max(kDistance + p.z, 0.1);
    float pixels = u.resolution.y * scale;
    float2 turns = starlingBanks(p, fract(b.way.w) / 0.9, f);
    float banks = turns.x;
    float3 to = normalize(float3(-p.xy, -kDistance - p.z));
    float3 ahead = normalize(b.way.xyz);
    float3 back = normalize(mix(b.up.xyz, dot(to, b.up.xyz) < 0.0 ? -to : to, 0.92 * banks) + 1e-4);
    float3 r = normalize(cross(ahead, back) + 1e-4), up = cross(r, ahead);
    float beat = f.clock * (52.0 + 16.0 * b.up.w) + b.up.w * 700.0;
    float flap = (0.62 + 0.38 * min(1.4 * f.ruffle, 1.0)) * sin(beat) * (1.0 - 0.7 * banks) + 0.12;
    // Half of its span. Where there are few of them they are larger, or the flock would be a breath of smoke.
    // With a lot of bass as well, because they fill more of the sky then.
    float large = (0.86 + 0.40 * f.heart) * pow(max(u.p[kBirds], 0.1), -0.22);
    float span = 0.00215 * pixels * (1.0 + 0.30 * banks) * large;
    int section = int(corner) / 2 - 1;                      // -1 left tip, 0 body, 1 right tip
    float side = corner & 1 ? 1.0 : -1.0;
    float3 wing = r * float(section == 0 ? 1 : section) * cos(flap) + up * sin(flap);
    // What is seen of a direction, off the axis of the picture too.
    float2 tilt = p.xy / (kDistance + p.z);
    float2 tip = (wing.xy - tilt * wing.z) * span;
    float2 chord = (ahead.xy - tilt * ahead.z) * span * 0.46;
    float2 along = tip / (length(tip) + 1e-4);
    float2 across = float2(-along.y, along.x);
    // A body is as thick as it is, whatever way the wings are turned.
    float t = max(abs(dot(chord, across)), 0.17 * span) * (1.0 - 0.86 * turns.y);
    float taper = section == 0 ? 1.0 : 0.22;
    float2 at = section == 0 ? 0.0 : tip - chord * 0.75;
    float s = dot(chord, across) < 0.0 ? -side : side;
    float drawn = max(t * taper, 0.45);
    float2 offset = side * chord * taper * 0.8 + across * s * (max(drawn - t * taper * 0.8, 0.0) + 0.6);
    float2 place = p.xy * scale * u.resolution.y + at + offset;
    BirdOut out;
    out.position = float4(place.x / u.resolution.x * 2.0,
                          (place.y / u.resolution.y + kHorizon) * 2.0 - 1.0, 0.0, 1.0);
    // `side` and not `s`, which changes from one wing to the other when they point the other way.
    out.edge = side * (drawn + 0.6);
    out.thick = drawn;
    // No thinner than about a pixel, but fainter. Far away the haze takes some of it.
    out.dark = min(t * taper / drawn, 1.0) * min(span / 1.1, 1.0) * (0.93 - 0.28 * saturate(p.z + 0.1));
    return out;
}

fragment half4 starlingBirdFragment(BirdOut in [[stage_in]], constant StarlingLight& l [[buffer(3)]]) {
    half a = half(saturate(in.thick - abs(in.edge) + 0.5) * in.dark);
    return half4(half3(l.ink.rgb) * a, a);
}

// ---- The falcon

struct FalconOut {
    float4 position [[position]];
    float2 at [[center_no_perspective]];  // in halves of its span: x along the right wing, y ahead
    float pixel [[center_no_perspective]];
};

vertex FalconOut starlingFalconVertex(uint corner [[vertex_id]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      constant StarlingFrame& f [[buffer(2)]]) {
    float3 p = f.falcon.xyz;
    float scale = kDistance / max(kDistance + p.z, 0.3);
    float2 way = f.falconWay.xy + float2(1e-3, 0.0);
    way = normalize(way);
    float size = f.falcon.w * scale;
    float2 q = float2(corner & 1 ? 1.25 : -1.25, corner & 2 ? 1.0 : -1.0);
    float2 at = p.xy * scale + (float2(way.y, -way.x) * q.x * 0.8 + way * q.y) * size;
    FalconOut out;
    out.position = float4(at.x * u.resolution.y / u.resolution.x * 2.0,
                          (at.y + kHorizon) * 2.0 - 1.0, 0.0, 1.0);
    out.at = q;
    out.pixel = 1.0 / max(size * u.resolution.y, 1.0);
    return out;
}

// Wings that are broad at the shoulder and come to a point, a heavy body with a head, and a short tail. In
// its dive it draws the wings in.
fragment half4 starlingFalconFragment(FalconOut in [[stage_in]],
                                      constant StarlingFrame& f [[buffer(2)]],
                                      constant StarlingLight& l [[buffer(3)]]) {
    float dives = f.falconWay.w;
    float y = in.at.y, x = abs(in.at.x), wide = mix(0.90 + 0.10 * sin(f.clock * 21.0), 0.42, dives);
    float out = x / wide, back = y + 0.55 * dives * out;
    float front = 0.20 + 0.45 * out - 0.93 * out * out, rear = -0.21 + 0.30 * out - 0.37 * out * out;
    float wing = max(max(back - front, rear - back) * 0.85, x - wide);
    float body = (length(float2(x / 0.125, (y + 0.02) / 0.46)) - 1.0) * 0.12;
    float head = length(float2(x, y - 0.36)) - 0.085;
    float tail = max(x - 0.075 - 0.05 * saturate(-0.3 - y), max(-0.68 - y, y + 0.2));
    float d = min(min(wing, head), min(body, tail));
    half a = half(saturate(0.5 - d / in.pixel) * 0.96);
    return half4(half3(l.ink.rgb) * a, a);
}

// ---- The flock in the pond

struct ShadeOut {
    float4 position [[position]];
    float2 at [[center_no_perspective]];
    float dark [[center_no_perspective]];
};

// How much of the light the flock takes, for the pond. Every eighth bird, which stands for all eight.
vertex ShadeOut starlingShadeVertex(uint corner [[vertex_id]], uint id [[instance_id]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    device const Starling* birds [[buffer(1)]],
                                    constant StarlingFrame& f [[buffer(2)]]) {
    Starling b = birds[id * 8u];
    float3 p = starlingPlace(b, f);
    float scale = kDistance / max(kDistance + p.z, 0.1);
    float2 q = float2(corner & 1 ? 1.0 : -1.0, corner & 2 ? 1.0 : -1.0);
    float size = 0.010 * scale;
    float2 at = p.xy * scale + q * size;
    ShadeOut out;
    out.position = float4(at.x * u.resolution.y / u.resolution.x * 2.0,
                          at.y / (1.0 - kHorizon) * 2.0 - 1.0, 0.0, 1.0);
    out.at = q;
    float2 turns = starlingBanks(p, fract(b.way.w) / 0.9, f);
    out.dark = 0.11 * (1.0 + 0.8 * turns.x) * (1.0 - 0.9 * turns.y);
    return out;
}

fragment half4 starlingShadeFragment(ShadeOut in [[stage_in]]) {
    float r = saturate(1.0 - dot(in.at, in.at));
    return half4(half(in.dark * r * r));
}

// ---- The evening

constant float kTurn = 6.2831853;

// Two kinds of clouds, and how steep the ripples of the pond are both ways.
kernel void starlingTile(texture2d<float, access::write> tile [[texture(0)]],
                         uint2 at [[thread_position_in_grid]]) {
    float size = float(tile.get_width());
    float2 uv = (float2(at) + 0.5) / size;
    float a = tileClouds(uv, 4, 3, 0.5), b = tileClouds(uv, 4, 17, 0.55);
    float e = 1.0 / size;
    float2 right = float2(e, 0.0), up = float2(0.0, e);
    float2 ahead = float2(tileClouds(uv + right, 8, 31, 0.5), tileClouds(uv + up, 8, 31, 0.5));
    float2 behind = float2(tileClouds(uv - right, 8, 31, 0.5), tileClouds(uv - up, 8, 31, 0.5));
    float2 slope = ahead - behind;
    tile.write(float4(a, b, slope / (2.0 * e * 24.0)), at);
}

// How high the far shore is, and the hills behind it.
static float starlingBank(float x, texture2d<float> tile, float lod) {
    constexpr sampler tiled(filter::linear, mip_filter::linear, address::repeat);
    float bushes = tile.sample(tiled, float2(x * 0.60, 0.31), level(lod)).r;
    float fine = tile.sample(tiled, float2(x * 3.1, 0.77), level(lod)).g;
    return 0.0065 + 0.011 * max(bushes + 0.05, 0.0) + 0.006 * abs(fine);
}
static float starlingHills(float x, texture2d<float> tile, float row) {
    constexpr sampler tiled(filter::linear, mip_filter::linear, address::repeat);
    float n = tile.sample(tiled, float2(x * 0.075 + 0.37 * row, 0.13 + 0.4 * row), level(0.0)).r;
    float fine = tile.sample(tiled, float2(x * 0.9, 0.5 + 0.2 * row), level(1.0)).r;
    return 0.024 + 0.016 * row + 0.085 * n + 0.004 * fine;
}

// The sky from the horizon up, at half the width and height of the picture: there is nothing sharp in it, and
// the pond needs it as well. In w is how much of a star gets through.
fragment float4 starlingEveningFragment(FSQuadOut in [[stage_in]],
                                        constant VizUniforms& u [[buffer(0)]],
                                        constant StarlingLight& l [[buffer(3)]],
                                        texture2d<float> tile [[texture(0)]]) {
    constexpr sampler tiled(filter::linear, mip_filter::linear, address::repeat);
    float x = (in.uv.x - 0.5) * u.resolution.x / u.resolution.y, e = in.uv.y * (1.0 - kHorizon);
    float side = x - l.sun;
    // The warm part stands highest over the sun.
    float high = e + 0.09 * side * side;
    float3 c = mix(l.horizon.rgb, l.low.rgb, smoothstep(0.0, 0.17, high));
    c = mix(c, l.middle.rgb, smoothstep(0.08, 0.46, high));
    c = mix(c, l.zenith.rgb, smoothstep(0.30, 0.92, high));
    float2 d = float2(side * 0.7, e + l.depth);
    float r2 = dot(d, d);
    float near = exp(-r2 * 11.0), nearest = exp(-r2 * 120.0);
    c += l.glow.rgb * (0.30 * near * (1.0 + 0.8 * l.glow.w) + 1.3 * nearest * (1.0 + 0.5 * l.glow.w));

    // Cirrus, on a ceiling that runs to the horizon. It is drawn out along the wind up there.
    float2 q = rot2(float2(x, 1.0) / (e + 0.17), 0.20);
    float lod = clamp(log2(0.22 / (e + 0.02)), 0.0, 5.0);
    float2 bend = tile.sample(tiled, q * float2(0.030, 0.045) + float2(l.drift * 0.08, 0.0), level(0.0)).rg;
    float2 at = q * float2(0.11, 0.33) + float2(l.drift * 0.17, 0.0) + bend * float2(0.08, 0.30);
    float sheet = tile.sample(tiled, at, level(lod)).g;
    float2 along = q * float2(0.16, 1.05) + float2(l.drift * 0.25, 0.0) + bend * float2(0.25, 0.9);
    float fibers = tile.sample(tiled, along, level(lod)).r
                 + 0.6 * tile.sample(tiled, along * float2(2.1, 2.7), level(lod)).g;
    // Where the flock flies they are thin and have no edges, or one would see them through it as bands. They
    // are strong high up and to the sides.
    float across = abs(x) * 2.0 * u.resolution.y / u.resolution.x;
    float calm = smoothstep(1.05, 0.55, across) * smoothstep(0.78, 0.46, e);
    float cover = smoothstep(0.03 - 0.16 * calm, 0.46 + 0.20 * calm, 0.75 * sheet + 0.60 * fibers + 0.12);
    cover *= smoothstep(0.015, 0.16, e) * (1.0 - 0.50 * calm);
    float away = length(float2(side * 0.70, e * 0.95));
    float reach = exp(-1.9 * away);
    float3 cloud = mix(l.shade.rgb, mix(l.lit.rgb, l.horizon.rgb, 0.7 * exp(-4.0 * away)),
                       saturate(reach * 1.35 + 0.45 * fibers));
    float taken = cover * (0.30 + 0.52 * reach);
    c = mix(c, cloud, taken);
    // The light that a Drop sends up them.
    float up = (away - l.flushAt) / (l.flushAt < away ? 0.10 : 0.34);
    c += l.lit.rgb * l.flush * exp(-up * up) * (0.10 + 0.75 * cover);

    // Bars of cloud far away, seen from the side, with the light behind them.
    float bars = tile.sample(tiled, float2(x * 0.10 + 0.3 + l.drift * 0.03, e * 2.1 + 0.1), level(0.0)).r
               + 0.35 * tile.sample(tiled, float2(x * 0.52, e * 5.0 + 0.6), level(0.0)).g;
    float bar = smoothstep(0.02, 0.17, bars) * smoothstep(0.020, 0.06, e) * smoothstep(0.23, 0.09, e);
    float rim = smoothstep(0.02, 0.07, bars) * smoothstep(0.17, 0.08, bars) * near;
    c = mix(c, l.shade.rgb * 0.95, 0.42 * bar);
    c += l.glow.rgb * 0.30 * rim * smoothstep(0.23, 0.09, e) * smoothstep(0.020, 0.06, e);
    return float4(c, (1.0 - cover) * (1.0 - taken));
}

// The evening at a place `x` from the middle and `e` above the horizon, and the hills before it.
static float4 starlingSky(float x, float e, constant VizUniforms& u, constant StarlingLight& l,
                          texture2d<float> tile, texture2d<float> evening, float pixel) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 there = float2(x * u.resolution.y / u.resolution.x + 0.5, 1.0 - e / (1.0 - kHorizon));
    float4 c = evening.sample(smooth, there);
    // No hill is higher than this.
    if (e > 0.12) { return c; }
    // The farther row is lost in the haze.
    float back = saturate((starlingHills(x, tile, 1.0) - e) / pixel + 0.5);
    c.rgb = mix(c.rgb, mix(c.rgb, l.shade.rgb * 0.8, 0.45), back);
    float front = saturate((starlingHills(x, tile, 0.0) - e) / pixel + 0.5);
    c.rgb = mix(c.rgb, mix(c.rgb, l.shade.rgb * 0.45, 0.75), front);
    return c;
}

static float3 starlingStars(float x, float e, constant StarlingLight& l, float pixel) {
    float2 grid = float2(x, e) * 34.0;
    int2 cell = int2(floor(grid));
    float star = scatter(cell + 71);
    if (star < 0.72) { return 0.0; }
    float2 off = float2(scatter(cell + 13), scatter(cell + 29)) * 0.7 + 0.15 - fract(grid);
    float size = max(pixel * 34.0 * 0.7, 0.012 + 0.016 * pow((star - 0.72) / 0.28, 4.0));
    float far = dot(off, off) / (size * size);
    float bright = l.stars * smoothstep(0.30, 0.62, e) * (0.15 + 0.85 * pow(scatter(cell + 47), 3.0));
    return bright * exp(-far) * 0.8 * min(0.018 / size, 1.0);
}

fragment float4 starlingSkyFragment(FSQuadOut in [[stage_in]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant StarlingLight& l [[buffer(3)]],
                                    texture2d<float> tile [[texture(0)]],
                                    texture2d<float> flock [[texture(1)]],
                                    texture2d<float> evening [[texture(2)]]) {
    constexpr sampler tiled(filter::linear, mip_filter::linear, max_anisotropy(4), address::repeat);
    constexpr sampler smooth(filter::linear, address::clamp_to_zero);
    float pixel = 1.0 / u.resolution.y;
    float y = in.uv.y - kHorizon;
    float x = (in.uv.x - 0.5) * u.resolution.x / u.resolution.y;
    float lod = max(log2(3.1 * 512.0 * pixel), 0.0);
    if (y >= 0.0) {
        float4 sky = starlingSky(x, y, u, l, tile, evening, pixel);
        float3 c = sky.rgb;
        if (l.stars > 0.0 && y > 0.30) { c += starlingStars(x, y, l, pixel) * sky.a; }
        if (y < 0.03) { c = mix(c, l.ink.rgb, saturate((starlingBank(x, tile, lod) - y) / pixel + 0.5)); }
        return float4(c, 1.0);
    }
    // The pond.
    float away = 0.05 / (0.004 - y);
    float2 q = float2(x * away, away) * 0.55;
    float2 slope = tile.sample(tiled, q + float2(0.0, l.waves * 0.02)).ba
                 + tile.sample(tiled, q * 2.7 + float2(l.waves * 0.03, 0.0)).ba * 0.5;
    // The treble ruffles it, and what stands on its head there comes apart.
    float2 thrown = slope * float2(0.05, 0.16) * (0.6 + 1.2 * l.glitter) * smoothstep(0.0, 0.12, -y);
    float e = max(-y + thrown.y, 0.0);
    float3 c = starlingSky(x + thrown.x, e, u, l, tile, evening, 2.0 * pixel).rgb;
    float soft = pixel * 2.0 - 0.03 * y;
    if (e < 0.03) {
        c = mix(c, l.ink.rgb * 1.4, saturate((starlingBank(x + thrown.x, tile, lod + 1.0) - e) / soft + 0.5));
    }
    // The flock is higher than the pond is deep. It is seen there all the same, drawn together.
    float2 mirrored = float2((x + thrown.x * 1.6) / (u.resolution.x * pixel) + 0.5,
                             1.0 - e * 2.3 / (1.0 - kHorizon));
    c = mix(c, l.ink.rgb * 1.2, 1.0 - exp(-flock.sample(smooth, mirrored).r));
    float depth = saturate(-y / kHorizon);
    c = mix(c, l.zenith.rgb * 0.6, 0.10 + 0.45 * depth);
    // Slivers of light where a ripple turns the sun this way, in rows. Toward the horizon they get lower like
    // everything on the water. Toward the viewer there are more of them and no larger ones.
    float down = max(-y, 1e-3);
    float turns = 0.07;
    float row = floor(down < turns ? log(down / turns) * 17.0 : (down - turns) * 17.0 / turns);
    float middle = row < 0.0 ? turns * exp((row + 0.5) / 17.0) : turns * (1.0 + (row + 0.5) / 17.0);
    float high = min(middle, turns) / 17.0, wide = high * 13.0;
    float2 at = float2(x / wide + 0.37 * row, (down - middle) / high);
    int2 cell = int2(int(floor(at.x)), int(row));
    float pace = 0.01 * floor(32.0 + 80.0 * scatter(cell + 91));
    float spark = scatter(cell + 5) + 0.5 * sin(l.waves * kTurn * pace + kTurn * scatter(cell + 17));
    float column = exp(-pow((x - l.sun) / ((0.07 + 0.85 * down) * (0.9 + 0.7 * l.glitter)), 2.0));
    float2 off = float2(fract(at.x) - 0.5 - 0.2 * (scatter(cell + 29) - 0.5),
                        at.y - 0.4 * (scatter(cell + 43) - 0.5));
    // A lens, that a slope of the water bends and breaks up.
    off.y += (slope.x + slope.y) * 0.35;
    float reach = off.x / (0.16 + 0.24 * scatter(cell + 61));
    float thick = 0.17 * saturate(1.0 - reach * reach), sharp = pixel / high;
    float glints = smoothstep(1.30 - 0.85 * l.glitter, 1.45 - 0.85 * l.glitter, spark)
                 * saturate((thick - abs(off.y)) / sharp + 0.5) * saturate(thick / (0.5 * sharp))
                 * column * smoothstep(0.012, 0.03, down);
    c += l.glow.rgb * glints * (1.4 + 3.2 * l.glitter);
    // And the light on the crests of the small waves: the more treble there is, the more of them have some.
    float crest = tile.sample(tiled, q * float2(5.1, 6.3) + float2(-l.waves * 0.02, l.waves * 0.03)).b
                + tile.sample(tiled, q * float2(13.3, 17.7) + float2(l.waves * 0.05, -l.waves * 0.04)).a;
    float sheen = smoothstep(0.62 - 0.9 * l.glitter, 0.86 - 0.9 * l.glitter, crest);
    c += l.glow.rgb * sheen * column * 1.2 * smoothstep(0.004, 0.03, down);
    // The near shore.
    float shore = -0.212 + 0.02 * tile.sample(tiled, float2(x * 0.5, 0.9), level(1.0)).r
                + 0.035 * pow(abs(x) / (0.5 * u.resolution.x * pixel), 3.0);
    c = mix(c, l.ink.rgb, saturate((shore - y) / (3.0 * pixel) + 0.5));
    return float4(c, 1.0);
}

// ---- What stands against the light

// Mirrored by WinterShore.Stroke.
struct StarlingStroke {
    float2 from, to;
    float2 widths, sways;
    float side, phase, dark;
};
static_assert(sizeof(StarlingStroke) == 48, "StarlingStroke must stay like WinterShore.Stroke");

struct StrokeOut {
    float4 position [[position]];
    float edge [[center_no_perspective]];
    float thick [[center_no_perspective]];
    float dark [[center_no_perspective]];
};

vertex StrokeOut starlingStrokeVertex(uint corner [[vertex_id]], uint id [[instance_id]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      device const StarlingStroke* strokes [[buffer(1)]],
                                      constant StarlingLight& l [[buffer(3)]],
                                      constant float& mirrored [[buffer(4)]]) {
    StarlingStroke s = strokes[id];
    float wide = 0.5 * u.resolution.x / u.resolution.y;
    float wind = 0.10 * sin(l.waves * kTurn * 0.30 - s.phase)
               + 0.05 * sin(l.waves * kTurn * 0.59 - 1.7 * s.phase);
    float2 a = float2(s.from.x + s.side * wide + wind * s.sways.x, s.from.y);
    float2 b = float2(s.to.x + s.side * wide + wind * s.sways.y, s.to.y);
    if (mirrored > 0.5) { a.y = -a.y; b.y = -b.y; }
    float2 along = normalize(b - a + 1e-7), across = float2(-along.y, along.x);
    bool isEnd = corner & 2;
    float side = corner & 1 ? 1.0 : -1.0;
    float half_ = 0.5 * (isEnd ? s.widths.y : s.widths.x) * u.resolution.y;
    // No thinner than a pixel, but fainter.
    float drawn = max(half_, 0.5);
    // A little longer than it is, or the light comes through where two of them meet.
    float2 at = (isEnd ? b : a) * u.resolution.y + across * side * (drawn + 0.7)
              + along * (isEnd ? 1.0 : -1.0) * (0.5 + 0.3 * half_);
    StrokeOut out;
    out.position = float4(at.x / u.resolution.x * 2.0,
                          (at.y / u.resolution.y + kHorizon) * 2.0 - 1.0, 0.0, 1.0);
    out.edge = side * (drawn + 0.7);
    out.thick = drawn;
    out.dark = s.dark * min(half_ / 0.5, 1.0);
    return out;
}

fragment half4 starlingStrokeFragment(StrokeOut in [[stage_in]], constant StarlingLight& l [[buffer(3)]]) {
    half a = half(saturate(in.thick - abs(in.edge) + 0.5) * in.dark);
    return half4(half3(l.ink.rgb) * a, a);
}
