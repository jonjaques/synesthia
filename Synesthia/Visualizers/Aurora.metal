// Aurora: curtains of light over a winter night. See AuroraVisualizer.swift for how it is put together,
// AuroraNight.swift for what moves, and AuroraLand.metal for what is drawn only once.

#include "Shared.h"

// ---- What the CPU says

// Mirrored by AuroraNight.Curtain. All of it is on a map of the sky as seen from above: x to the right, y
// away from the camera, and 1 is as far as the lower edge of the light is high up.
struct AuroraCurtain {
    float away, tilt, bow;
    float light, wide, rays, tall;
    float seed, lag, rim, blur;
    float loose;  // how far the two largest folds push it
};
static_assert(sizeof(AuroraCurtain) == 48, "AuroraCurtain must stay like AuroraNight.Curtain");

// Mirrored by AuroraNight.Fold.
struct AuroraFold {
    float2 along;
    float scale, amount;
    float cell, rest;
    float seed, room;
};
static_assert(sizeof(AuroraFold) == 32, "AuroraFold must stay like AuroraNight.Fold");

// What a beat has sent along the curtains. Mirrored by AuroraNight.Front.
struct AuroraFront {
    float age;    // in seconds
    float light;
    float way;    // 1 to the right, -1 to the left, 0 for both
    float from;
};

// Mirrored by AuroraNight.Tree.
struct AuroraTree {
    float2 foot;
    float high, which;
    float flip, room;
};
static_assert(sizeof(AuroraTree) == 24, "AuroraTree must stay like AuroraNight.Tree");

// Mirrored by AuroraNight.Frame.
struct AuroraFrame {
    float4 rim, low, middle, high;  // the colors of the light by height
    AuroraFold folds[6];
    AuroraFront fronts[4];
    float2 magnet;         // where in the picture all rays meet
    float lens, stretch;
    float horizon, turning, now, reach;
    float bundles, bundlesCell, fine, fineCell;
    float bass, stars, ripple, soften;
    float4 milky, milkyNext;  // where, how it lies, and a number for the stars
    float4 bank;              // of the snow in the corners: how high and how wide, left and right
    float aside, mist;        // … how far out of the picture it is, and how much mist there is
    float veer, skies;        // of the way to the next place, and of its sky
    float2 ice;               // of the lake, now and next
    float lightSoften, landWide;
    float patches, patchesCell;
    float flare, flared;   // how strong the light of a Drop is, and how far it has come from the middle
    float pixels;          // how high the canvas is
    float room[3];
};
static_assert(sizeof(AuroraFrame) == 496, "AuroraFrame must stay like AuroraNight.Frame");

struct AuroraPoint {
    float2 at;
    float2 room;
    float4 light;
};

constant int kAuroraPoints = 8192, kAuroraMost = 8;
constant float kPi = 3.14159265;
// The map: a column is an angle around the point where the rays meet, and a row a distance from it, as its
// logarithm.
constant float2 kAuroraMap = float2(6144.0, 1024.0);
constant float kAuroraNearest = -3.0, kAuroraRow = 4.9 / 1024.0;
constant float2 kAuroraPerUnit = float2(6144.0 / (2.0 * kPi), 1024.0 / 4.9);  // texels

// ---- The curtains on the map

static float auroraNoise(float x, float cell, uint seed) {
    float i = floor(x), f = x - i;
    int c = int(i) + int(cell);
    f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    return mix(scatter(uint(c & 4095) + seed * 8191u), scatter(uint((c + 1) & 4095) + seed * 8191u), f);
}

// Each fold pushes the whole map sideways, by something that is the same all along the push. So no two places
// ever come to lie on one another: however often it is folded, a curtain can't cross itself. The two largest
// push it only as far as it is `loose`.
static float2 auroraFold(float2 p, float loose, constant AuroraFrame& f) {
    for (int i = 0; i < 6; i++) {
        constant AuroraFold& fold = f.folds[i];
        float w = dot(p, fold.along) * fold.scale + fold.rest;
        float n = auroraNoise(w, fold.cell, uint(fold.seed)) - 0.5;
        p += float2(-fold.along.y, fold.along.x) * (2.0 * n * fold.amount * (i < 2 ? loose : 1.0));
    }
    return p;
}

// The points lie closer together where one looks.
static float auroraAlong(float s) { return s * (1.6 + 5.4 * s * s); }

static float2 auroraPlan(float x, constant AuroraCurtain& c, constant AuroraFrame& f) {
    return auroraFold(float2(x, c.away + c.tilt * x + c.bow * x * x / (1.0 + 0.25 * x * x)), c.loose, f);
}

// As `AuroraNight.heard`: Sensitivity lifts what is quiet a quarter as much as elsewhere, or the rays flash
// at 3.
static float auroraHeard(constant VizUniforms& u, float band) {
    return heard(u, band, u.sensitivity > 1.0 ? 0.75 + 0.25 * u.sensitivity : 1.0);
}

// How much of a beat's light is at x. It is fast at first, so that the beat is where it sets out. `ahead` is
// how much sooner than its neighbors this ray gets it, and `edge` how gradually it comes.
static float auroraFronts(float x, float lag, float ahead, float edge, constant AuroraFrame& f) {
    float sum = 0.0;
    for (int i = 0; i < 4; i++) {
        constant AuroraFront& front = f.fronts[i];
        float age = front.age - lag;
        if (front.light <= 0.0 || age <= 0.0) { continue; }
        float gone = 0.85 * (1.0 - exp(-age / 0.045)) + 1.6 * age;
        float to = front.way == 0.0 ? fabs(x - front.from) : (x - front.from) * front.way;
        float behind = gone - max(to, -0.35 * to) + ahead;
        sum += front.light * smoothstep(0.0, edge, behind) * exp(-max(behind, 0.0) / 0.45) * exp(-age / 0.7);
    }
    return sum;
}

kernel void auroraCurtains(uint2 id [[thread_position_in_grid]],
                           constant VizUniforms& u [[buffer(0)]],
                           constant AuroraFrame& f [[buffer(3)]],
                           constant AuroraCurtain* curtains [[buffer(4)]],
                           device AuroraPoint* points [[buffer(5)]],
                           texture2d<float> past [[texture(0)]]) {
    constant AuroraCurtain& c = curtains[id.y];
    float s = float(id.x) / float(kAuroraPoints - 1) * 2.0 - 1.0;
    float x = auroraAlong(s);
    uint seed = uint(c.seed);
    AuroraPoint p;
    p.at = auroraPlan(x, c, f);
    p.room = 0.0;
    float patch = smoothstep(0.1, 0.8, auroraNoise(x * 0.8 + f.patches, f.patchesCell, seed + 11u));
    float bundle = auroraNoise(x * 5.0 + f.bundles, f.bundlesCell, seed + 12u);
    float bundle2 = auroraNoise(x * 11.0 - f.bundles, -f.bundlesCell, seed + 15u);
    float fine = 0.6 * auroraNoise(x * 30.0 + f.fine, f.fineCell, seed + 13u)
               + 0.4 * auroraNoise(x * 71.0 + f.fine, f.fineCell, seed + 14u);
    // A middle note lifts the rays at its own place, and what is high in the sound runs along the fine ones.
    // Both are a mean over the beat or half of it, because a ray that comes and goes with every hi-hat
    // flashes.
    float note = 0.30 + 0.34 * auroraNoise(x * 2.3, 0.0, seed + 16u);
    float middle = 0.0;
    for (int i = 0; i < 3; i++) {
        middle += auroraHeard(u, bandAgo(past, f.now, note, 0.05 + 0.333 * float(i))) / 3.0;
    }
    float hiss = 0.66 + 0.33 * auroraNoise(x * 17.0, 0.0, seed + 17u);
    float ago = 0.1 + 1.6 * fabs(2.0 * fract(0.23 * x + 0.31 * float(id.y)) - 1.0);
    float treble = 0.5 * auroraHeard(u, bandAgo(past, f.now, hiss, ago))
                 + 0.5 * auroraHeard(u, bandAgo(past, f.now, hiss, ago + 0.25));
    float ahead = 0.45 * (bundle - 0.5) + 0.30 * (bundle2 - 0.5);
    // Where there are hardly any rays to break it up, the light would have an edge like a ruler.
    float beat = auroraFronts(x, c.lag, ahead, mix(0.70, 0.16, saturate(c.rays)), f);
    // A quiet treble is to be seen as well.
    float quick = 0.6 + 3.2 * (1.0 - exp(-5.0 * treble));
    float ray = 2.2 * (0.25 + 0.75 * bundle) * bundle2 * (0.10 + quick * fine * fine);
    // One that is flung through the sky is a blur, as it would be on film.
    ray = mix(ray, 0.45, c.blur);
    // The light of a Drop gets to every ray by itself. Its lower edge runs ahead, and the ray shoots up
    // behind it. As one straight front it was a trapezoid.
    float front = f.flared - fabs(x) + 1.8 * ahead;
    float rayed = 0.35 + 1.25 * min(ray, 1.4);
    float flare = f.flare * smoothstep(0.0, 0.8, front) * mix(rayed, 1.0, smoothstep(1.0, 4.0, front));
    float shot = f.flare * smoothstep(0.25, 1.5, front) * rayed;
    // A patch wanders so slowly that a dark one can be all that there is for a minute, so it isn't very dark.
    float strong = c.light * (0.28 + 0.66 * mix(patch, 0.5, 0.8 * c.blur));
    float tall = (c.tall + 0.7 * shot) * (0.20 + 2.3 * (1.0 - exp(-1.7 * middle)));
    // The quiet arc before it hardly has any rays.
    float rays = max(c.rays, min(1.4 * shot, 0.9));
    float veil = mix(1.0, 0.4 + 1.2 * bundle, rays);
    p.light = strong * float4(1.6 * (c.rim + 0.4 * flare) * (0.05 + 0.4 * ray + 0.9 * ray * ray)
                                  * (0.16 + 3.2 * beat + 0.6 * flare),
                              (0.24 + 0.34 * f.bass) * mix(1.0, 0.35 + 0.9 * ray, rays)
                                  * (0.82 + 5.4 * beat + 0.9 * flare),
                              0.30 * tall * mix(1.0, ray, rays) * (0.82 + 5.0 * beat + 1.1 * shot),
                              0.045 * tall * tall * veil * (0.9 + 2.4 * beat + 2.0 * shot));
    points[id.y * kAuroraPoints + id.x] = p;
}

// A piece of a curtain on the map: light around a point, as far as the two arms reach.
struct AuroraSpot {
    float2 at, along, beside;  // in texels
    float2 room;
    float4 light;
};

constant int kSpotPoints = 8;
constant float kSpotReach = 2.83;  // Of (1 - x²)², in its standard deviations

static float2 auroraPolar(float2 at) { return float2(atan2(at.x, at.y), log(max(length(at), 1e-3))); }

// How wide the light of a curtain is on the map, as a standard deviation in texels.
static float2 auroraSpread(float r, constant AuroraCurtain& c, constant AuroraFrame& f) {
    // One overhead is as thick as any other, and would be a broad glow there. That is held back.
    float2 wide = c.wide * pow(clamp(r, 0.05, 1.0), 0.45) / r * kAuroraPerUnit;
    // No ray is thinner than a pixel, or it would be a string of beads.
    float t = (sqrt(1.0 + r * r) - 1.0) / r;
    float pixel = kAuroraPerUnit.x / max(t * f.lens / f.stretch * f.pixels, 1.0);
    float2 least = float2(max(0.8, 0.9 * pixel), 0.8);
    return min(sqrt(wide * wide + least * least), float2(260.0, 100.0));
}

// Makes spots of the points. As many points as fit under one spot become one, so there are few of them where
// a curtain is far away or thick, and enough of them where a fold pulls it apart. What a place gets is the
// sum of them, however often the curtain turns back on itself there.
kernel void auroraSpots(uint2 id [[thread_position_in_grid]],
                        constant AuroraFrame& f [[buffer(3)]],
                        constant AuroraCurtain* curtains [[buffer(4)]],
                        const device AuroraPoint* points [[buffer(5)]],
                        device AuroraSpot* spots [[buffer(6)]]) {
    const device AuroraPoint* line = points + id.y * kAuroraPoints;
    int first = int(id.x) * kSpotPoints;
    device AuroraSpot* out = spots + id.y * kAuroraPoints + first;
    float2 corner[kSpotPoints + 1];
    for (int i = 0; i <= kSpotPoints; i++) {
        float2 polar = auroraPolar(line[min(first + i, kAuroraPoints - 1)].at);
        if (i > 0) { polar.x -= round((polar.x - corner[i - 1].x) / (2.0 * kPi)) * 2.0 * kPi; }
        corner[i] = polar;
    }
    float2 middle[kSpotPoints], spread[kSpotPoints];
    float4 light[kSpotPoints];
    for (int i = 0; i < kSpotPoints; i++) {
        AuroraPoint a = line[min(first + i, kAuroraPoints - 1)];
        AuroraPoint b = line[min(first + i + 1, kAuroraPoints - 1)];
        float2 at = 0.5 * (corner[i] + corner[i + 1]);
        float r = max(length(0.5 * (a.at + b.at)), 0.02);
        middle[i] = float2(at.x + kPi, at.y - kAuroraNearest) * kAuroraPerUnit;
        spread[i] = auroraSpread(r, curtains[id.y], f);
        // Seen along the rays there is more of the light behind itself.
        float slant = min(sqrt(1.0 + r * r) / r, 4.0);
        light[i] = 0.5 * (a.light + b.light)
                 * (length(b.at - a.at) / r * kAuroraPerUnit.x * slant * smoothstep(0.03, 0.30, r));
    }
    for (int i = 0; i < kSpotPoints; i++) { out[i].light = 0.0; }
    for (int i = 0; i < kSpotPoints;) {
        int count = kSpotPoints;
        for (; count > 1; count /= 2) {
            if (i % count != 0) { continue; }
            float2 far = 0.0;
            for (int k = i; k < i + count; k++) { far = max(far, fabs(middle[k] - middle[i]) / spread[i]); }
            if (max(far.x, far.y) < 0.8) { break; }
        }
        float2 at = 0.0;
        float4 sum = 0.0;
        for (int k = i; k < i + count; k++) { at += middle[k]; sum += light[k]; }
        at /= float(count);
        // One that is longer than its light is wide reaches as far as the next.
        float2 way = (corner[i + count] - corner[i]) * kAuroraPerUnit / spread[i];
        float length2 = dot(way, way), longer = sqrt(1.0 + 0.25 * length2);
        way = length2 > 1e-6 ? way / sqrt(length2) : float2(1.0, 0.0);
        AuroraSpot spot;
        spot.at = float2(at.x - floor(at.x / kAuroraMap.x) * kAuroraMap.x, at.y);
        spot.along = way * spread[i] * longer * kSpotReach;
        spot.beside = float2(-way.y, way.x) * spread[i] * kSpotReach;
        spot.room = 0.0;
        spot.light = sum * 3.0 / (kPi * kSpotReach * kSpotReach * spread[i].x * spread[i].y * longer);
        float reach = fabs(spot.along.y) + fabs(spot.beside.y);
        if (at.y > -reach && at.y < kAuroraMap.y + reach) { out[i] = spot; }
        i += count;
    }
}

struct AuroraSpotOut {
    float4 position [[position]];
    float2 at;
    float4 light;
};

vertex AuroraSpotOut auroraSpotVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                      const device AuroraSpot* spots [[buffer(6)]]) {
    uint count = uint(kAuroraMost * kAuroraPoints);
    const device AuroraSpot& spot = spots[iid % count];
    AuroraSpotOut out;
    out.position = float4(2.0, 2.0, 0.0, 1.0);
    float4 light = spot.light;
    if (max(max(light.x, light.y), max(light.z, light.w)) < 1e-6) { return out; }
    float2 at = spot.at;
    if (iid >= count) {
        // What reaches over the seam of the map comes in again on its other side.
        float reach = fabs(spot.along.x) + fabs(spot.beside.x);
        if (at.x > reach && at.x < kAuroraMap.x - reach) { return out; }
        at.x += at.x < 0.5 * kAuroraMap.x ? kAuroraMap.x : -kAuroraMap.x;
    }
    out.at = float2(vid & 1 ? 1.0 : -1.0, vid & 2 ? 1.0 : -1.0);
    at += spot.along * out.at.x + spot.beside * out.at.y;
    out.position = float4(at.x / kAuroraMap.x * 2.0 - 1.0, 1.0 - at.y / kAuroraMap.y * 2.0, 0.0, 1.0);
    out.light = light;
    return out;
}

fragment float4 auroraSpotFragment(AuroraSpotOut in [[stage_in]]) {
    float here = max(1.0 - dot(in.at, in.at), 0.0);
    return in.light * (here * here);
}

// Up along the rays: the light of a curtain begins at its lower edge and fades with the height. It asks for
// many rows at once, because there are few threads here and they would do nothing but wait for one after the
// other.
constant int kAuroraRun = 16;
constant int kAuroraRim = 3;  // rows
constant float4 kAuroraFade = float4(30.0, 9.0, 4.4, 3.0);
constant float4 kAuroraRise = float4(200.0, 90.0, 40.0, 3.2);

kernel void auroraRise(uint x [[thread_position_in_grid]],
                       constant AuroraFrame& f [[buffer(3)]],
                       texture2d<float, access::read_write> map [[texture(0)]]) {
    const float4 far = float4(1.0, 0.5 + 0.5 * f.reach, f.reach, f.reach);
    const float4 keep = exp(-kAuroraFade / far * kAuroraRow), take = 1.0 - exp(-kAuroraRise * kAuroraRow);
    float4 light = 0.0, seen = 0.0;
    // The green begins a little higher up than the pink below it.
    float3 later[kAuroraRim] = {};
    for (int first = int(kAuroraMap.y) - kAuroraRun; first >= 0; first -= kAuroraRun) {
        float4 here[kAuroraRun];
        for (int i = 0; i < kAuroraRun; i++) { here[i] = map.read(uint2(x, first + i)); }
        for (int i = kAuroraRun - 1; i >= 0; i--) {
            int slot = (first + i) % kAuroraRim;
            float3 green = later[slot];
            later[slot] = here[i].yzw;
            light = float4(here[i].x, green) + keep * light;
            seen += (light - seen) * take;
            here[i] = seen;
        }
        for (int i = 0; i < kAuroraRun; i++) { map.write(here[i], uint2(x, first + i)); }
    }
}

constexpr sampler mapped(filter::linear, mip_filter::linear, s_address::repeat, t_address::clamp_to_edge);

// A small copy that is a moment behind, for the water and the snow.
kernel void auroraSoften(uint2 id [[thread_position_in_grid]],
                         constant AuroraFrame& f [[buffer(3)]],
                         texture2d<float> map [[texture(0)]],
                         texture2d<float, access::read_write> soft [[texture(1)]]) {
    float2 size = float2(soft.get_width(), soft.get_height()), uv = (float2(id) + 0.5) / size;
    float2 quarter = 0.25 / size;
    float4 sum = map.sample(mapped, uv + quarter, level(0.0)) + map.sample(mapped, uv - quarter, level(0.0))
               + map.sample(mapped, uv + quarter * float2(1.0, -1.0), level(0.0))
               + map.sample(mapped, uv + quarter * float2(-1.0, 1.0), level(0.0));
    float4 before = soft.read(id);
    soft.write(f.soften >= 1.0 ? 0.25 * sum : mix(before, 0.25 * sum, f.soften), id);
}

// Where a lot of it comes together it stays a color, and doesn't burn out.
static float3 auroraColor(float4 light, constant AuroraFrame& f) {
    // The red far up is a veil. Where one looks along a curtain it would be a beam.
    float veil = light.w / (1.0 + 4.0 * light.w);
    float3 color = light.x * f.rim.rgb + light.y * f.low.rgb + light.z * f.middle.rgb + veil * f.high.rgb;
    return color / (1.0 + 0.60 * max(max(color.r, color.g), color.b));
}

struct AuroraLight {
    float4 even;       // from all sides
    float4 x, y, z;    // … and how much more from this one
};

constant int kGatherThreads = 128, kGatherColumns = 384, kGatherRows = 80;

// What all of the sky throws on the snow: as much from all sides, and from where it comes most. x is to the
// right, y up and z away from the camera.
kernel void auroraGather(uint id [[thread_index_in_threadgroup]],
                         constant AuroraFrame& f [[buffer(3)]],
                         device AuroraLight& out [[buffer(4)]],
                         texture2d<float> soft [[texture(0)]],
                         threadgroup float4* parts [[threadgroup(0)]]) {
    // The magnet stands so far above the horizon in front.
    float up = 2.0 * atan((f.magnet.y - f.horizon) / f.lens);
    float3 axis = float3(0.0, sin(up), cos(up)), down = float3(0.0, -cos(up), sin(up));
    float3 even = 0.0, x = 0.0, y = 0.0, z = 0.0;
    for (int i = int(id); i < kGatherColumns * kGatherRows; i += kGatherThreads) {
        float2 uv = float2(float(i % kGatherColumns) + 0.5, float(i / kGatherColumns) + 0.5)
                  / float2(kGatherColumns, kGatherRows);
        float r = exp(kAuroraNearest + uv.y * kAuroraRow * kAuroraMap.y), a = (uv.x - 0.5) * 2.0 * kPi;
        float far = 1.0 / sqrt(1.0 + r * r);
        float3 way = float3(sin(a) * r, 1.0, cos(a) * r) * far;
        way = float3(way.x, 0.0, 0.0) + axis * way.y + down * way.z;
        float share = r * r * far * far * far * smoothstep(0.0, 0.25, way.y);
        float3 light = auroraColor(soft.sample(mapped, uv, level(0.0)), f) * share;
        even += light;
        x += light * way.x;
        y += light * way.y;
        z += light * way.z;
    }
    parts[4 * id] = float4(even, 0.0);
    parts[4 * id + 1] = float4(x, 0.0);
    parts[4 * id + 2] = float4(y, 0.0);
    parts[4 * id + 3] = float4(z, 0.0);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (id != 0) { return; }
    float4 sum[4] = { float4(0.0), float4(0.0), float4(0.0), float4(0.0) };
    for (int i = 0; i < kGatherThreads; i++) {
        for (int k = 0; k < 4; k++) { sum[k] += parts[4 * i + k]; }
    }
    float cell = 2.0 * kPi / float(kGatherColumns) * kAuroraRow * kAuroraMap.y / float(kGatherRows);
    // What the snow gets from a place in the sky goes with the cosine, and that is nearly this much of the
    // two.
    float4 night = float4(0.013, 0.023, 0.048, 0.0);
    // The eye gets used to a bright sky, and the snow under it stays a dark one.
    float bright = 0.25 * cell * dot(sum[0].rgb, float3(0.2126, 0.7152, 0.0722));
    cell /= 1.0 + bright / 0.06;
    AuroraLight now = { 0.25 * cell * sum[0] + 0.6 * night, 0.5 * cell * sum[1],
                        0.5 * cell * sum[2] + 0.4 * night, 0.5 * cell * sum[3] };
    if (f.lightSoften < 1.0) {
        now.even = mix(out.even, now.even, f.lightSoften);
        now.x = mix(out.x, now.x, f.lightSoften);
        now.y = mix(out.y, now.y, f.lightSoften);
        now.z = mix(out.z, now.z, f.lightSoften);
    }
    // In the first frame nobody has written to it yet, and whatever is there would stay in it for good.
    out = now;
}

// ---- The sky

struct AuroraQuad {
    float4 position [[position]];
    float2 place;  // in heights of the picture, from the middle of its lower edge
};

vertex AuroraQuad auroraBandVertex(uint vid [[vertex_id]],
                                   constant VizUniforms& u [[buffer(0)]],
                                   constant float2& heights [[buffer(5)]]) {
    float wide = 0.5 * u.resolution.x / u.resolution.y;
    AuroraQuad out;
    out.place = float2(vid & 1 ? wide : -wide, vid & 2 ? heights.y : heights.x);
    out.position = float4(out.place.x / wide, out.place.y * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

// Where in the map the light is that one sees at a place in the picture.
static float2 auroraWhere(float2 place, constant AuroraFrame& f) {
    float2 q = float2((place.x - f.magnet.x) * f.stretch, f.magnet.y - place.y);
    float t = min(length(q) / f.lens, 0.96);
    float v = log(max(2.0 * t / (1.0 - t * t), 1e-3));
    return float2(atan2(q.x, q.y) / (2.0 * kPi) + 0.5, (v - kAuroraNearest) / kAuroraRow / kAuroraMap.y);
}

static float4 auroraCubic(texture2d<float> map, float2 uv, float2 size) {
    float2 at = uv * size - 0.5, cell = floor(at), f = at - cell;
    float2 w0 = (1.0 - f) * (1.0 - f) * (1.0 - f) / 6.0, w3 = f * f * f / 6.0;
    float2 w1 = 2.0 / 3.0 - 0.5 * f * f * (2.0 - f), w2 = 1.0 - w0 - w1 - w3;
    float2 g0 = w0 + w1, g1 = w2 + w3;
    float2 a = (cell - 0.5 + w1 / g0) / size, b = (cell + 1.5 + w3 / g1) / size;
    return (map.sample(mapped, float2(a.x, a.y), level(0.0)) * g0.x
            + map.sample(mapped, float2(b.x, a.y), level(0.0)) * g1.x) * g0.y
         + (map.sample(mapped, float2(a.x, b.y), level(0.0)) * g0.x
            + map.sample(mapped, float2(b.x, b.y), level(0.0)) * g1.x) * g1.y;
}

// How much of its light a place in the sky has left on its way through the air.
static float auroraAir(float up) { return 1.0 - exp(-max(up, 0.0) * 14.0); }

static float3 auroraBackdrop(float up) {
    return mix(float3(0.0075, 0.0150, 0.0270), float3(0.0018, 0.0036, 0.0100), smoothstep(0.0, 0.65, up));
}

static float2 auroraMilkyPlace(float2 place, float4 milky) {
    return rot2(place - milky.xy, -milky.z) / float2(3.0, 1.0) + 0.5;
}

static float3 auroraMilky(texture2d<float> milky, float2 place, constant AuroraFrame& f) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float2 way = milky.sample(smooth, auroraMilkyPlace(place, f.milky)).rg;
    float2 light = float2(way.r * way.r, way.g) * (1.0 - f.skies);
    if (f.skies > 0.0) {
        way = milky.sample(smooth, auroraMilkyPlace(place, f.milkyNext)).rg;
        light += float2(way.r * way.r, way.g) * f.skies;
    }
    return light.x * mix(float3(0.62, 0.80, 1.0), float3(1.0, 0.92, 0.84), light.y);
}

fragment float4 auroraSkyFragment(AuroraQuad in [[stage_in]],
                                  constant AuroraFrame& f [[buffer(3)]],
                                  texture2d<float> map [[texture(0)]],
                                  texture2d<float> milky [[texture(1)]]) {
    float up = in.place.y - f.horizon;
    float4 light = auroraCubic(map, auroraWhere(in.place, f), kAuroraMap);
    float air = auroraAir(up);
    float3 color = auroraColor(light, f);
    // Behind a curtain that is as bright as this one sees nothing of the Milky Way.
    float clear = 0.20 * f.stars * air / (1.0 + 30.0 * max(color.r, color.g));
    return float4(auroraBackdrop(up) + color * air + auroraMilky(milky, in.place, f) * clear, 1.0);
}

struct AuroraStar {
    float4 position [[position]];
    float2 at;
    float3 light;
};

constant int kAuroraStars = 7000;

vertex AuroraStar auroraStarVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                   constant VizUniforms& u [[buffer(0)]],
                                   constant AuroraFrame& f [[buffer(3)]]) {
    bool isNext = int(iid) >= kAuroraStars;
    uint n = iid % uint(kAuroraStars);
    float4 milky = isNext ? f.milkyNext : f.milky;
    uint seed = n * 8u + uint(milky.w) * 70001u;
    float a = scatter(seed), b = scatter(seed + 1u), c = scatter(seed + 2u), d = scatter(seed + 3u);
    float2 place = float2((a - 0.5) * 4.2, b * 1.1);
    if (n % 5u < 2u) {
        // Along the Milky Way there are more of them.
        float off = (b + c + scatter(seed + 4u) + scatter(seed + 5u) - 2.0) * 0.26;
        place = milky.xy + rot2(float2((a - 0.5) * 3.0, off), milky.z);
    }
    float up = place.y - f.horizon;
    // A tenth as bright, thirty times as many.
    float flux = min(0.0085 * pow(scatter(seed + 6u) + 1e-4, -0.72), 3.0) * f.stars;
    flux *= (isNext ? f.skies : 1.0 - f.skies) * step(0.0, up) * (1.0 - exp(-max(up, 0.0) * 7.0));
    float shimmer = sin(u.time * (3.0 + 5.0 * d) + 40.0 * c);
    flux *= 1.0 + (0.12 + 0.5 * exp(-up * 9.0)) * shimmer;
    // At least as large as it takes not to blink from pixel to pixel.
    // The bright ones are larger, but in a small window not so much that they are balls.
    float larger = 0.22 * min(u.resolution.y / 1000.0, 1.0);
    float sigma = max(0.62, 0.00042 * u.resolution.y) * (1.0 + larger * log2(1.0 + 8.0 * flux));
    float3 warm = d < 0.62 ? mix(float3(0.60, 0.76, 1.0), float3(1.0, 0.98, 0.95), d / 0.62)
                           : mix(float3(1.0, 0.98, 0.95), float3(1.0, 0.66, 0.38), (d - 0.62) / 0.38);
    AuroraStar out;
    out.at = float2(vid & 1 ? 1.0 : -1.0, vid & 2 ? 1.0 : -1.0) * 3.2;
    float2 pixel = float2(place.x + 0.5 * u.resolution.x / u.resolution.y, place.y) * u.resolution.y;
    out.position = float4((pixel + out.at * sigma) / u.resolution * 2.0 - 1.0, 0.0, 1.0);
    if (flux < 0.004) { out.position = float4(2.0, 2.0, 0.0, 1.0); }
    out.light = warm * flux * 1.6 / (sigma * sigma) * max(u.resolution.y / 1200.0, 0.5);
    return out;
}

fragment float4 auroraStarFragment(AuroraStar in [[stage_in]]) {
    float d = dot(in.at, in.at);
    return float4(in.light * (exp(-0.5 * d) + 0.012 * exp(-0.12 * d)), 1.0);
}

// ---- The land and the water

// Under a storm the snow is bright, but it is still night.
static float3 auroraDimmed(float3 lit) { return lit * 0.95 / (1.0 + 1.6 * max(max(lit.r, lit.g), lit.b)); }

// What reaches a place that faces that way: less from all sides than there is, and more from where most of it
// comes, or everything on a field of snow is equally bright.
static float3 auroraReached(float4 facing, constant AuroraLight& light) {
    float3 way = facing.x * light.x.rgb + facing.y * light.y.rgb + facing.z * light.z.rgb;
    return max(0.55 * facing.w * light.even.rgb + 1.35 * way, 0.0);
}

// What a snowy place gives back of the light of the sky. `surface` and `mask` are from AuroraLand.metal.
static float3 auroraLit(float4 surface, float4 mask, constant AuroraLight& light) {
    float3 facing = 2.0 * surface.xyz - mask.x;
    float3 lit = auroraReached(float4(facing, surface.w), light);
    float3 haze = float3(0.0045, 0.0085, 0.0150) + 0.10 * light.even.rgb;
    return auroraDimmed(lit) * (1.0 - mask.y / max(mask.x, 1e-3)) + haze * mask.y;
}

constexpr sampler landed(filter::linear, mip_filter::linear, address::clamp_to_edge);

constant float2 kLandBand = float2(-0.03, 0.235);  // of the picture, from the horizon
constant float kLandShoreline = 0.012;             // the far shore, below it
constant float kLandFoot = -0.005;                 // there is land here in every place and every column

struct AuroraLands {
    texture2d<float> surface [[texture(1)]];
    texture2d<float> mask [[texture(2)]];
    texture2d<float> nextSurface [[texture(3)]];
    texture2d<float> nextMask [[texture(4)]];
};

// The land at a height above the horizon, with how much of the picture it covers in w. `apart` is how far it
// is to the next one that is asked for, in heights of the picture. The level of detail comes from that and
// not from the pixels next to this one: where the band ends those have none, and that was a dark line across
// the sky.
static float4 auroraLand(float x, float up, float apart, constant AuroraFrame& f, constant AuroraLight& light,
                         AuroraLands lands) {
    float2 uv = float2(x / f.landWide + 0.5, 1.0 - (up - kLandBand.x) / (kLandBand.y - kLandBand.x));
    if (uv.y < 0.0) { return 0.0; }
    float rows = float(lands.surface.get_height()) / (kLandBand.y - kLandBand.x);
    level at = level(max(log2(apart * rows), 0.0));
    float4 a = lands.surface.sample(landed, uv, at), b = lands.mask.sample(landed, uv, at);
    float4 here = float4(auroraLit(a, b, light), b.x) * (1.0 - f.turning);
    if (f.turning > 0.0) {
        a = lands.nextSurface.sample(landed, uv, at);
        b = lands.nextMask.sample(landed, uv, at);
        here += float4(auroraLit(a, b, light), b.x) * f.turning;
    }
    return here;
}

fragment float4 auroraLandFragment(AuroraQuad in [[stage_in]],
                                   constant AuroraFrame& f [[buffer(3)]],
                                   constant AuroraLight& light [[buffer(4)]],
                                   AuroraLands lands) {
    return auroraLand(in.place.x, in.place.y - f.horizon, 1.0 / f.pixels, f, light, lands);
}

// Noise that comes round after 256 cells of y, because the waves run along it for hours.
static float auroraWave(float2 p) {
    int2 i = int2(floor(p));
    float2 f = p - floor(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = scatter(int2(i.x, i.y & 255)), b = scatter(int2(i.x + 1, i.y & 255));
    float c = scatter(int2(i.x, (i.y + 1) & 255)), d = scatter(int2(i.x + 1, (i.y + 1) & 255));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// Where the water is calm, and its waves. Each of the three speeds is a whole number of times around when
// `ripple` starts over, after `AuroraNight.tide` seconds.
static float2 auroraWaves(float2 p, float ripple) {
    float calm = auroraWave(p * float2(0.35, 0.22) + float2(100.0, 200.0 + 0.10 * ripple));
    float wave = auroraWave(p * float2(2.0, 1.0) + float2(300.0, 300.0 + 0.45 * ripple))
               + 0.5 * auroraWave(p * float2(5.5, 2.6) + float2(400.0, 400.0 - 0.8 * ripple)) - 0.75;
    return float2(calm, wave);
}

fragment float4 auroraWaterFragment(AuroraQuad in [[stage_in]],
                                    constant AuroraFrame& f [[buffer(3)]],
                                    constant AuroraLight& light [[buffer(4)]],
                                    texture2d<float> soft [[texture(0)]],
                                    AuroraLands lands) {
    float down = max(f.horizon - in.place.y, 1e-3);
    // On the water, as large everywhere as it looks from here.
    float2 p = float2(in.place.x / (down + 0.012), 12.0 * log(down + 0.006));
    float2 waves = auroraWaves(p, f.ripple);
    float rough = 0.10 + 0.90 * smoothstep(0.25, 0.75, waves.x);
    float ice = mix(f.ice.x, f.ice.y, f.turning);
    float bent = waves.y * rough * down * 0.55 * (1.0 - ice);
    // Five looks at what it mirrors, each at a copy so soft that it meets the next.
    float apart = 0.45 * ((0.10 + 0.25 * rough) * down + 0.004 + 0.05 * ice);
    float soften = log2(1.0 + apart / 0.010);
    float3 mirror = 0.0;
    for (int i = -2; i <= 2; i++) {
        float up = max(down + bent + float(i) * apart, 0.002);
        float x = in.place.x + 0.12 * bent;
        // The shore stands on the water, and not on the horizon. Where it is further away than usual, this
        // would look below the land, and there is nothing but the sky.
        float over = max(up - 2.0 * kLandShoreline * exp(-(up - kLandShoreline) / 0.05), kLandFoot);
        float4 land = auroraLand(x, over, 0.6 * apart, f, light, lands);
        float2 place = float2(x, f.horizon + up);
        float4 lit = soft.sample(mapped, auroraWhere(place, f), level(soften));
        float3 sky = auroraBackdrop(up) + auroraColor(lit, f) * auroraAir(up);
        mirror += (sky * (1.0 - land.w) + land.rgb) * (i == 0 ? 0.32 : abs(i) == 1 ? 0.23 : 0.11);
    }
    // Close to the camera one looks into it more than along it.
    float open = 0.03 + 0.97 * pow(1.0 - saturate(sin(down / 1.35)), 5.0);
    float3 color = mirror * open + float3(0.0006, 0.0016, 0.0028) + 0.010 * light.even.rgb;
    if (ice > 0.0) {
        // Snow that the wind has left on the ice, in thin sheets.
        float2 q = float2(in.place.x, 1.0) / down;
        float drift = fbm(q * float2(0.42, 0.55) + 50.0)
                    + 0.30 * (vnoise(q * float2(1.6, 6.0) + 90.0) - 0.5) * smoothstep(0.02, 0.09, down);
        float cover = smoothstep(0.44, 0.74, drift) * ice;
        float3 snow = auroraDimmed(auroraReached(float4(0.0, 0.62, -0.05, 0.62), light))
                    * (0.55 + 0.9 * drift);
        color = mix(color * mix(1.0, 0.8, ice), snow, 0.75 * cover);
    }
    // A thin mist on the far side.
    float thin = (down - 0.010) / 0.016, mist = exp(-thin * thin);
    return float4(color + mist * (0.035 * light.even.rgb + float3(0.0008, 0.0014, 0.0022)), 1.0);
}

static float auroraBanks(float2 p) {
    return 0.5 * vnoise(p) + 0.25 * vnoise(p * 2.03) + 0.19 * vnoise(p * 4.12);
}

// Between one place and the next, mist lies over the far shore and hides the mountains. It is as bright as
// the sky above it, so all one sees of them in the end is that they aren't there any more.
fragment float4 auroraMistFragment(AuroraQuad in [[stage_in]],
                                   constant AuroraFrame& f [[buffer(3)]],
                                   constant AuroraLight& light [[buffer(4)]],
                                   texture2d<float> soft [[texture(0)]]) {
    float up = in.place.y - f.horizon;
    // Banks of it, much longer than they are high, that drift past one another.
    float2 p = float2(1.3 * in.place.x + 0.9 * f.veer, 6.0 * up - 1.2 * f.veer) + 30.0 + 11.0 * f.milkyNext.w;
    float2 bent = p + 0.7 * float2(vnoise(p * 1.1 + 9.0), vnoise(p * 1.1 + 17.0));
    float bank = auroraBanks(bent);
    float2 q = bent * float2(2.6, 2.1) + 7.0 + float2(1.1 * f.veer, 0.0);
    float wisp = 0.60 * vnoise(q) + 0.34 * vnoise(q * 2.03);
    float high = f.mist * (up > 0.0 ? 0.42 : 0.19) * (0.45 + 0.8 * bank + 0.35 * wisp);
    float t = fabs(up) / max(high, 1e-3);
    float cover = exp(-t * t * t) * smoothstep(0.0, 0.3, f.mist);
    if (cover < 0.003) { return 0.0; }
    float3 glow = 0.0;
    for (int i = -1; i <= 1; i++) {
        float2 place = float2(in.place.x + 0.33 * float(i), f.horizon + 0.20 + 0.4 * max(up, 0.0));
        glow += auroraColor(soft.sample(mapped, auroraWhere(place, f), level(5.0)), f) / 3.0;
    }
    float3 color = 0.36 * glow + 0.28 * light.even.rgb + float3(0.0020, 0.0040, 0.0070);
    // Lit from above, so the tops of the banks are bright and what lies below them is dark.
    float above = auroraBanks(bent + float2(0.0, 0.55));
    color *= clamp(0.85 + 2.4 * (bank - above) + 1.0 * (wisp - 0.47), 0.3, 1.8);
    return float4(color, 1.0) * cover;
}

// ---- On this side of the lake

// How high the snow lies in the corners.
static float auroraBankTop(float x, float wide, float4 bank) {
    float a = saturate(1.0 - (wide + x) / max(bank.y, 1e-3));
    float b = saturate(1.0 - (wide - x) / max(bank.w, 1e-3));
    return bank.x * a * a * (3.0 - 2.0 * a) + bank.z * b * b * (3.0 - 2.0 * b) - 0.004;
}

fragment float4 auroraBankFragment(AuroraQuad in [[stage_in]],
                                   constant VizUniforms& u [[buffer(0)]],
                                   constant AuroraFrame& f [[buffer(3)]],
                                   constant AuroraLight& light [[buffer(4)]]) {
    float wide = 0.5 * u.resolution.x / u.resolution.y;
    float4 bank = f.bank;
    // Its snow goes along when it leaves.
    float2 at = in.place + float2(in.place.x < 0.0 ? f.aside : -f.aside, 0.0);
    float top = auroraBankTop(in.place.x, wide + f.aside, bank)
              + 0.010 * (vnoise(at.xx * float2(9.0, 0.0) + 7.0) - 0.5);
    float deep = top - at.y;
    float pixel = 1.5 / u.resolution.y;
    float cover = smoothstep(-pixel, pixel, deep) * smoothstep(0.0, 0.012, top);
    if (cover <= 0.0) { discard_fragment(); }
    // Waves in the snow, flatter the further down one looks.
    float2 p = float2(at.x * 7.0, deep * 16.0) + 20.0;
    const float e = 0.15;
    float here = fbm(p);
    float2 slope = float2(fbm(p + float2(e, 0.0)) - here, fbm(p + float2(0.0, e)) - here) / e;
    float lean = (auroraBankTop(in.place.x + 0.01, wide + f.aside, bank)
                  - auroraBankTop(in.place.x - 0.01, wide + f.aside, bank)) / 0.02;
    float3 normal = normalize(float3(-0.8 * lean - 0.9 * slope.x, 1.0,
                                     -0.12 + 0.9 * slope.y - exp(-deep / 0.012)));
    float glint = pow(scatter(int2(in.position.xy * 1200.0 / u.resolution.y)), 220.0);
    float shade = (0.55 + 0.45 * here * 2.0) * (0.45 + 0.55 * exp(-deep * 7.0));
    float3 lit = auroraReached(float4(normal, 1.0), light);
    return float4(auroraDimmed(lit) * shade * (1.0 + 2.6 * glint), 1.0) * cover;
}

struct AuroraFir {
    float4 position [[position]];
    float2 uv;
    float face;  // which way right is on it
};

vertex AuroraFir auroraFirVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                 constant VizUniforms& u [[buffer(0)]],
                                 constant AuroraTree* trees [[buffer(4)]]) {
    constant AuroraTree& tree = trees[iid];
    float2 corner = float2(vid & 1 ? 0.5 : -0.5, vid & 2 ? 1.0 : 0.0);
    float2 place = tree.foot + corner * float2(0.375, 1.0) * tree.high;
    AuroraFir out;
    out.position = float4(place.x / (0.5 * u.resolution.x / u.resolution.y), place.y * 2.0 - 1.0, 0.0, 1.0);
    out.uv = float2((tree.which + 0.5 + corner.x * tree.flip * 0.995) / 5.0, 1.0 - corner.y);
    out.face = tree.flip;
    return out;
}

fragment float4 auroraFirFragment(AuroraFir in [[stage_in]],
                                  constant AuroraLight& light [[buffer(4)]],
                                  texture2d<float> surface [[texture(0)]],
                                  texture2d<float> mask [[texture(1)]]) {
    float cover = mask.sample(landed, in.uv, bias(-0.5)).x;
    float4 a = surface.sample(landed, in.uv, bias(-0.5));
    a.x = in.face < 0.0 ? cover - a.x : a.x;
    return float4(auroraLit(a, float4(cover, 0.0, 0.0, 0.0), light), cover);
}
