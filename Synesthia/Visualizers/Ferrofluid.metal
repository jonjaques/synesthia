// Ferrofluid: a pool of black liquid over a magnet that the music feeds. It stands up in spikes, and all
// one sees of them is what they mirror.
//
// `ferroCells` works out how high every spike of the lattice is. `ferroSurface` makes a surface of those:
// a sum of one curve for each spike nearby, so that its slope is exact at any place and there is no
// texture of heights. Both stages ask it, the vertex stage for where a point is and the fragment stage
// for what it mirrors. The lamps are worked out along the mirrored ray. Then come a depth of field and
// `HDRFinish`.

#include "Shared.h"

// Option slots, mirroring FerrofluidVisualizer.Opt.
constant int kFerroSpikes = 0;

// Mirrored by FerroPool.Frame, which says what is in it.
struct FerroFrame {
    float4 waveAge, waveStrength;
    float4 lampColor[6], lampPlace[6];
    float4 lampShape;
    float lampRound, lampFade, lampGlow, wall;
    float wide, deep, near, far, reach;
    float turn, lean;
    float eyeHeight, eyeBack, lookHeight, lens;
    float drawn, tower, crown, figure;
    float dropAge, dropStrength, dropX, dropY;
    float lift, swell, idle, mound, waves;
    float drift, film, filmStrength;
    float behind;
    float room, mirrors, shine, lonely;
};

static_assert(sizeof(FerroFrame) == 384, "FerroPool.Frame has to have the same fields");

// ---- The lattice

constant float kFerroRow = 0.8660254;
constant float kFerroSupport = 0.82;     // how far a spike reaches, in lattice units

// How many rings of the lattice lie within a radius, and how close together they are there.
static float2 ferroRings(float r, constant FerroFrame& f) {
    float fade = exp(-r / f.reach), more = 1.0 / f.far - 1.0 / f.near;
    return float2(r / f.far - more * f.reach * (1.0 - fade), 1.0 / f.far - more * fade);
}

static float ferroRadius(float rings, constant FerroFrame& f) {
    float r = rings * f.near;
    for (int i = 0; i < 5; i++) {
        float2 here = ferroRings(r, f);
        r -= (here.x - rings) / here.y;
    }
    return max(r, 0.0);
}

static float2 ferroCenter(int2 cell) {
    return float2(float(cell.x) + 0.5 * float(cell.y), kFerroRow * float(cell.y));
}

// Where a place of the lattice is in the pool.
static float2 ferroPlace(float2 q, constant FerroFrame& f) {
    float rings = length(q);
    return rings < 1e-4 ? float2(0.0) : rot2(q, f.turn) / rings * ferroRadius(rings, f);
}

// 0 in the middle of the pool, 1 where the last spikes stand.
static float ferroOut(float2 p, constant FerroFrame& f) { return length(p / float2(f.wide, f.deep)); }

// Which place of the spectrum it is that lifts a spike: the bass in the middle, and the treble at the rim.
static float ferroTone(float out) { return 0.03 + 0.95 * pow(min(out, 1.0), 1.1); }

static float3 ferroEye(constant FerroFrame& f) { return float3(0.0, f.eyeHeight, f.eyeBack); }

// The three axes of the camera: right, up, forward.
static float3x3 ferroCamera(constant FerroFrame& f) {
    float3 forward = normalize(float3(0.0, f.lookHeight, 0.1) - ferroEye(f));
    float3 right = normalize(cross(forward, float3(0.0, 1.0, 0.0)));
    return float3x3(right, cross(right, forward), forward);
}

// Spikes lean outward, as the lines of the field do.
static float2 ferroLean(float2 p, constant FerroFrame& f) {
    return p / float2(f.wide, f.deep) * f.lean;
}

// How high a spike in this place may stand, or the upper edge of the picture would cut off its tip.
static float ferroCeiling(float2 p, constant FerroFrame& f) {
    float3x3 camera = ferroCamera(f);
    float2 lean = ferroLean(p, f);
    float3 foot = (float3(p.x, 0.0, p.y) - ferroEye(f)) * camera, up = float3(lean.x, 1.0, lean.y) * camera;
    return (0.95 * foot.z - f.lens * foot.y) / max(f.lens * up.y - 0.95 * up.z, 0.1);
}

// How far a place is behind the front of a Drop's wave, which is over the pool within a second wherever it
// comes from. Below 0 the front has been there.
static float ferroFront(float2 p, constant FerroFrame& f) {
    float2 from = float2(f.dropX, f.dropY);
    return length(p / float2(f.wide, f.deep) - from) - (1.35 + length(from)) * sqrt(f.dropAge / 0.8);
}

// How high a spike is, how sharp, and how far from its place in the lattice.
static float4 ferroSpike(int2 cell, constant VizUniforms& u, constant float* bands, constant FerroFrame& f) {
    float2 p = ferroPlace(ferroCenter(cell), f);
    float out = ferroOut(p, f);
    float chance = scatter(cell), other = scatter(cell + 1009);
    float edge = 1.0 - smoothstep(0.86, 1.12, out);
    float x = ferroTone(out) + (chance - 0.5) * 0.03;
    float band = max(bandAt(bands, x), bandAt(bands, x + 0.03));
    float tall = mix(1.2, 0.42, smoothstep(0.0, 0.9, out));
    float height = band * tall * (0.8 + 0.4 * other) * f.lift;
    // The magnet lets go of the rim first.
    float stays = 1.0 - smoothstep(0.0, 1.0, f.drawn * 1.9 - (1.0 - out) * 0.9);
    height *= stays;
    // What the beats send out. All of it jumps a little at once, and a ring of it runs to the rim, fast
    // at first.
    float push = 0.0;
    for (int i = 0; i < 4; i++) {
        float age = f.waveAge[i];
        float away = (out - 1.3 * pow(age / 0.5, 0.7)) * 4.5;
        push += f.waveStrength[i] * (exp(-1.5 * age - away * away) + 0.35 * exp(-9.0 * age));
    }
    height += push * mix(1.2, 0.8, min(out, 1.0)) * (0.14 + 0.5 * band) * stays;
    height += f.swell * (0.6 + 0.4 * sin(f.drift * 1.7 + 6.28 * chance)) * tall;
    // Where a loud part has no beats that anybody could tell, slow waves run through it.
    height += f.lonely * tall * (0.5 + 0.5 * sin(f.drift * 2.6 - 7.0 * out)) * band;

    // A Build: what stands in the middle, and what comes up around it at the end.
    float rings = length(ferroCenter(cell));
    float middle = exp(-6.0 * rings * rings), around = exp(-20.0 * (rings - 1.0) * (rings - 1.0));
    float beyond = exp(-8.0 * (rings - 1.87) * (rings - 1.87));
    float third = (cell.x - cell.y + 300) % 3 == 1 ? around : 0.0;
    float2 figure = f.figure < 0.5 ? float2(1.9 * middle + 0.3 * around, 0.5 * around)
                  : f.figure < 1.5 ? float2(1.5 * third, 1.9 * middle)
                                   : float2(1.75 * middle + 0.7 * around, 0.45 * beyond);
    height += dot(figure, float2(f.tower, f.crown));
    // The rest of the pool runs toward that in low swells, and breaks the images of the lamps.
    float runs = 0.5 + 0.5 * sin(f.drift * 2.2 + 5.0 * length(p) + 1.5 * chance);
    height += f.drawn * smoothstep(1.8, 3.2, rings) * (0.05 + 0.13 * runs) * tall;
    // Where nothing plays, the pool breathes.
    height += f.idle * tall * (0.5 + 0.3 * sin(f.drift * 1.1 - 4.5 * out + 1.5 * chance)) * (1.2 - 0.7 * out);

    // A Drop.
    float front = ferroFront(p, f) * 3.2;
    height += f.dropStrength * tall * 1.1 * exp(-front * front);

    height *= edge * u.p[kFerroSpikes];
    // What would be too high for the picture grows less and less.
    float most = max(ferroCeiling(p, f) - f.mound * exp(-dot(p, p) / 1.1), 0.2), knee = 0.75 * most;
    if (height > knee) { height = knee + (most - knee) * (1.0 - exp((knee - height) / (most - knee))); }
    float sharp = 0.9 + 1.5 * smoothstep(0.1, 0.9, height);
    return float4(max(height, 0.0), sharp, (chance - 0.5) * 0.08, (other - 0.5) * 0.08);
}

kernel void ferroCells(texture2d<float, access::write> cells [[texture(0)]],
                       constant VizUniforms& u [[buffer(0)]],
                       constant float* bands [[buffer(1)]],
                       constant FerroFrame& f [[buffer(3)]],
                       uint2 at [[thread_position_in_grid]]) {
    cells.write(ferroSpike(int2(at) - int(cells.get_width()) / 2, u, bands, f), at);
}

// ---- The surface

struct FerroSurface {
    float height;
    float spike;   // how much of that is a spike, and not the liquid they stand in
    float2 slope;
    float bend;    // how much it curves, per unit
    float canopy;  // how high the spikes around here are
};

// Under all of it the liquid stands in a mound, where the magnet holds most of it.
static void ferroMound(thread FerroSurface& s, float2 p, constant FerroFrame& f) {
    float mound = f.mound * exp(-dot(p, p) / 1.1);
    s.height += mound;
    s.slope -= mound * 2.0 / 1.1 * p;
}

static FerroSurface ferroSurface(float2 p, constant FerroFrame& f, texture2d<float> cells) {
    float r = length(p);
    float2 out = r > 1e-4 ? p / r : float2(1.0, 0.0);
    float2 rings = ferroRings(r, f);
    float around = r > 1e-3 ? rings.x / r : 1.0 / f.near;
    float2 q = rot2(out * rings.x, -f.turn);
    float2 axial = float2(q.x - 0.5 * q.y / kFerroRow, q.y / kFerroRow);
    float2 base = floor(axial), part = axial - base;
    int2 cell = int2(base);
    int2 first = part.x + part.y < 1.0 ? cell : cell + 1;
    int size = cells.get_width();
    FerroSurface s = {0.0, 0.0, float2(0.0), 0.0, 0.0};
    float2 slope = 0.0;
    float bend = 0.0, weight = 1e-3;
    for (int k = 0; k < 3; k++) {
        int2 c = k == 0 ? first : k == 1 ? cell + int2(1, 0) : cell + int2(0, 1);
        float4 spike = cells.read(uint2(clamp(c + size / 2, 0, size - 1)));
        float2 away = q - ferroCenter(c) - spike.zw;
        float d2 = dot(away, away);
        float w = 1.0 - d2 / (kFerroSupport * kFerroSupport);
        if (w <= 0.0) { continue; }
        const float tip = 0.075;
        float s1 = sqrt(d2 + tip * tip);
        float fall = exp(-spike.y * (s1 - tip));
        float window = w * w * w;
        float shape = fall * window;
        float falling = -fall * (spike.y / s1 * window + 6.0 * w * w / (kFerroSupport * kFerroSupport));
        s.height += spike.x * shape;
        slope += spike.x * falling * away;
        bend += spike.x * abs(falling);
        s.canopy += spike.x * window;
        weight += window;
    }
    s.canopy /= weight;
    s.spike = s.height;
    slope = rot2(slope, f.turn);
    float along = dot(slope, out);
    s.slope = rings.y * along * out + around * (slope - along * out);
    s.bend = bend * around * around;
    ferroMound(s, p, f);
    return s;
}

static float4 ferroProject(constant VizUniforms& u, constant FerroFrame& f, float3 at) {
    float3 seen = (at - ferroEye(f)) * ferroCamera(f);
    float aspect = u.resolution.x / u.resolution.y;
    // Depth runs from 1 at half a unit to 0 far away.
    return float4(seen.x * f.lens / aspect, seen.y * f.lens, 0.5, seen.z);
}

// ---- The studio

constant float kFerroSeen = 0.06;        // how bright a lamp is that one looks at

struct FerroRay { float3 from, way; float blur; };

// `shape` is half its width, its lower and its upper end, and how thick its rim is where it is a frame.
static float3 ferroLamp(FerroRay ray, float3 color, float2 stands, constant FerroFrame& f) {
    float3 out = float3(stands.x, 0.0, stands.y);
    float toward = dot(ray.way, out);
    float apart = f.room - dot(ray.from, out);
    if (toward < 0.2 || apart < 0.0) { return 0.0; }
    float reach = apart / toward;
    float3 there = ray.from + ray.way * reach;
    float4 shape = f.lampShape;
    float2 at = float2(dot(there, float3(stands.y, 0.0, -stands.x)), there.y - 0.5 * (shape.y + shape.z));
    float2 half_ = float2(shape.x, 0.5 * (shape.z - shape.y));
    float soft = 0.05 + ray.blur * reach;
    float d = sdRoundBox(at, half_, f.lampRound);
    float size = shape.x;
    if (shape.w < size) {
        d = abs(d + shape.w) - shape.w;
        size = shape.w;
    }
    float inside = smoothstep(soft, -soft, d) * size / (size + 0.5 * soft);
    inside *= (1.0 - 0.45 * min(at.x * at.x / (shape.x * shape.x), 1.0)) *
              (1.0 - f.lampFade * smoothstep(0.15, 1.0, (there.y - shape.y) / (shape.z - shape.y)));
    float glow = f.lampGlow * exp(-0.9 * max(d, 0.0)) * smoothstep(-1.0, 0.4, there.y);
    return color * (inside + glow) * smoothstep(0.2, 0.4, toward) * smoothstep(0.0, 0.5, apart);
}

// The one above: a wide cloth with the light in its middle, so that it has no edge. Its ends have the colors
// of the lamps, because a pale light this dim is gray, and it lies over half of the near pool.
static float3 ferroTop(FerroRay ray, constant FerroFrame& f) {
    float rise = max(ray.way.y, 1e-3);
    float2 stands = f.lampPlace[5].xy, at = (ray.from + ray.way * (6.0 - ray.from.y) / rise).xz;
    at = float2(stands.y * at.x - stands.x * at.y, stands.x * at.x + stands.y * at.y) / float2(3.4, 1.5);
    float3 ends = mix(f.lampColor[0].rgb, f.lampColor[1].rgb, smoothstep(-0.7, 0.7, at.x));
    float3 color = f.lampColor[5].rgb + 0.16 * f.lampPlace[5].z * ends;
    return color * exp(-dot(at, at)) * smoothstep(0.0, 0.2, ray.way.y);
}

// Behind the camera is a pale wall, with one of the two lights on either side of it. It is what gives a
// spike a body between the edges of the lamps.
static float3 ferroWall(FerroRay ray, constant FerroFrame& f) {
    float left = (ray.way.x + 0.38) * 6.0, right = (ray.way.x - 0.38) * 6.0;
    float3 color = f.lampColor[0].rgb * exp(-left * left) + f.lampColor[1].rgb * exp(-right * right);
    float up = saturate(0.85 + 0.6 * ray.way.y);
    return color * f.wall * up * up * smoothstep(-0.5, 0.7, ray.way.z);
}

static float3 ferroRound(FerroRay ray, constant FerroFrame& f) {
    float3 light = ferroLamp(ray, f.lampColor[0].rgb, f.lampPlace[0].xy, f);
    light += ferroLamp(ray, f.lampColor[1].rgb, f.lampPlace[1].xy, f);
    light += ferroLamp(ray, f.lampColor[2].rgb, f.lampPlace[2].xy, f);
    light += ferroLamp(ray, f.lampColor[3].rgb, f.lampPlace[3].xy, f);
    light += ferroLamp(ray, f.lampColor[4].rgb, f.lampPlace[4].xy, f);
    return light;
}

// `cloth` is how much there is of the one above.
static float3 ferroStudio(FerroRay ray, float cloth, constant FerroFrame& f) {
    float3 light = float3(0.05, 0.055, 0.07) * (0.4 + 0.6 * saturate(ray.way.y));
    light += ferroTop(ray, f) * cloth;
    return light + ferroRound(ray, f) + ferroWall(ray, f);
}

// All of it at a glance, for light that has been mirrored twice.
static float3 ferroGlance(float3 way, constant FerroFrame& f) {
    float4 a = float4(dot(way.xz, f.lampPlace[0].xy), dot(way.xz, f.lampPlace[1].xy),
                      dot(way.xz, f.lampPlace[2].xy), dot(way.xz, f.lampPlace[3].xy));
    a = saturate(a);
    a *= a;
    a *= a;
    float b = saturate(dot(way.xz, f.lampPlace[4].xy));
    b *= b;
    float3 light = f.lampColor[0].rgb * a.x + f.lampColor[1].rgb * a.y + f.lampColor[2].rgb * a.z;
    light += f.lampColor[3].rgb * a.w + f.lampColor[4].rgb * b * b;
    return light * 0.24 + f.lampColor[5].rgb * 0.3 * way.y * way.y * way.y;
}

// ---- What a pixel of it looks like

// `mirrored` is what stands on the pool, upside down, and how much of the pixel that covers.
static float4 ferroLiquid(float2 p, FerroSurface s, float3 eye, float4 mirrored, constant VizUniforms& u,
                          constant FerroFrame& f) {
    float2 lean = ferroLean(p, f);
    float3 at = float3(p.x + lean.x * s.height, s.height, p.y + lean.y * s.height);
    float3 toEye = eye - at;
    float t = length(toEye);
    toEye /= t;

    // Small waves on what is flat.
    float calm = 1.0 / (1.0 + 4.0 * dot(s.slope, s.slope));
    float2 wave = 0.0;
    wave += float2(0.8, 0.6) * cos(dot(p, float2(0.8, 0.6)) * 2.3 + f.drift * 1.1);
    wave += float2(-0.5, 0.87) * cos(dot(p, float2(-0.5, 0.87)) * 3.1 - f.drift * 1.3);
    wave += float2(0.97, -0.26) * cos(dot(p, float2(0.97, -0.26)) * 1.7 + f.drift * 0.9);
    float2 slope = s.slope + wave * f.waves * calm;
    float r = max(length(p), 1e-3);
    // The image of a lamp that hardly moves on would blink in high ones.
    float ripple = min(1.2 * f.waves, 0.025) * (0.4 + 0.6 * min(u.speed, 1.0));
    for (int i = 0; i < 4 && calm > 0.2; i++) {
        float age = f.waveAge[i];
        float front = r - 4.2 * age - 0.3;
        slope += p / r * calm * calm * ripple * f.waveStrength[i] * exp(-1.6 * age) * sin(front * 9.0) *
                 exp(-front * front * 3.0);
    }

    float3 n = normalize(float3(-slope.x, 1.0 + dot(lean, s.slope), -slope.y));
    float facing = dot(n, toEye);
    if (facing < 0.02) {
        n = normalize(n + (0.02 - facing) * toEye);
        facing = 0.02;
    }
    // How far apart the rays of a pixel go. Along the edge of a spike it covers more of the surface.
    float pixel = 2.0 * t / (f.lens * u.resolution.y) / max(facing, 0.2);
    float blur = 2.0 * s.bend * pixel * rsqrt(1.0 + dot(s.slope, s.slope));
    FerroRay ray = {at, reflect(-toEye, n), min(blur, 1.0)};

    // How much of what it would mirror is behind the spikes around it.
    float rise = ray.way.y / max(length(ray.way.xz), 0.05);
    float spacing = 1.0 / ferroRings(r, f).y;
    float above = s.spike + rise * spacing * 0.8 - 0.42 * s.canopy;
    float clear = smoothstep(-0.15, 0.45, above / (s.canopy + 0.05));
    // A steep one that faces the camera mirrors what is behind it, over the heads of all others.
    clear = max(clear, 0.75 * smoothstep(0.15, 0.6, s.spike) * smoothstep(0.0, 0.5, ray.way.z));
    float fresnel = 0.055 + mix(0.35, 0.14, calm * calm) * pow(1.0 - facing, 5.0);
    // Along its very edge a spike mirrors what stands right behind it, and it may not be brighter there than
    // that is, or a sample or two of it would make a dotted line.
    fresnel = mix(fresnel, kFerroSeen * f.behind, (1.0 - smoothstep(0.1, 0.5, facing)) * (1.0 - calm * calm));
    // The cloth is there for the spikes. On open water its image would be the largest and brightest thing in
    // the picture, with nothing on it, and the liquid is black there.
    float3 light = ferroStudio(ray, mix(0.08, 1.0, smoothstep(0.0, 0.25, s.canopy)), f) * clear;
    // Into a neighbor and up again.
    float3 second = normalize(float3(-ray.way.x * 0.6, abs(ray.way.y) + 0.35, -ray.way.z * 0.6));
    light += ferroGlance(second, f) * (1.0 - clear) * 0.25;
    light *= fresnel;
    float flat = calm * calm * (1.0 - smoothstep(0.03, 0.2, s.spike));
    light = mix(light, mirrored.rgb, mirrored.a * flat * f.mirrors);
    light *= mix(1.0, f.behind, smoothstep(0.85, 1.25, ferroOut(p, f)));

    // The colors of a film of oil, which go by the angle one looks at it and take over from those of the
    // lamps. At a flat angle there is none, so that a lamp has the color of its image in the pool.
    float3 film = 0.5 + 0.5 * cos(6.2831853 * (facing * 1.5 + float3(0.0, 0.33, 0.67) + f.film));
    light = mix(light, max3(light.r, light.g, light.b) * (0.05 + 1.3 * film * film),
                f.filmStrength * smoothstep(0.15, 0.5, facing));

    // The wave of a Drop has light in it.
    if (f.shine > 0.004) {
        float front = ferroFront(p, f) * 2.2;
        light *= 1.0 + f.shine * (1.6 * exp(-front * front) + 0.9 * saturate(-front));
    }

    float focus = length(eye - float3(0.0, 0.3, 0.3));
    light *= exp(-0.12 * max(t - focus, 0.0));
    light /= 1.0 + 0.2 * max3(light.r, light.g, light.b);
    // The two large spikes in front of the one in the middle belong to it, and are as sharp.
    float unsharp = saturate(abs(t - focus) / t - (t < focus ? 0.17 : 0.05));
    return float4(light, unsharp);
}

// ---- The passes

struct FerroPoint {
    float4 position [[position]];
    float2 place [[centroid_perspective]];
};

// One spike with the valley around it: rings of triangles that are closer together toward the tip. With
// `side` at -1 it hangs under the pool, as the pool mirrors it.
vertex FerroPoint ferroSpikeVertex(uint id [[vertex_id]], uint which [[instance_id]],
                                   constant VizUniforms& u [[buffer(0)]],
                                   constant float2* corners [[buffer(1)]],
                                   constant FerroFrame& f [[buffer(3)]],
                                   constant int2* order [[buffer(4)]],
                                   constant float& side [[buffer(5)]],
                                   texture2d<float> cells [[texture(0)]]) {
    float2 center = ferroCenter(order[which]);
    FerroPoint point;
    point.position = float4(2.0, 2.0, 2.0, 1.0);
    point.place = 0.0;
    // The last spikes reach as far as the next ones would stand.
    float2 stands = ferroPlace(center, f);
    float spacing = 1.0 / ferroRings(length(stands), f).y;
    if (ferroOut(stands, f) > 1.12 + spacing / min(f.wide, f.deep)) { return point; }
    float2 p = ferroPlace(center + corners[id], f);
    FerroSurface s = ferroSurface(p, f, cells);
    float2 lean = ferroLean(p, f);
    // The mirror is the mound that they stand on.
    float height = s.height - (side < 0.0 ? 2.0 * s.spike : 0.0);
    float3 at = float3(p.x + lean.x * s.height, height, p.y + lean.y * s.height);
    point.position = ferroProject(u, f, at);
    point.place = p;
    return point;
}

fragment float4 ferroMirrorFragment(FerroPoint in [[stage_in]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant FerroFrame& f [[buffer(3)]],
                                    texture2d<float> cells [[texture(0)]]) {
    FerroSurface s = ferroSurface(in.place, f, cells);
    // What is flat is the pool itself, and one looks through that here.
    if (s.spike < 0.03) { discard_fragment(); }
    float4 light = ferroLiquid(in.place, s, ferroEye(f) * float3(1.0, -1.0, 1.0), 0.0, u, f);
    return float4(light.rgb * 0.7 * exp(-1.3 * s.height), 1.0) * smoothstep(0.03, 0.4, s.spike);
}

static float4 ferroMirrored(float2 position, float2 slope, constant VizUniforms& u, constant FerroFrame& f,
                            texture2d<float> mirror) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    // Without a Build nobody has drawn into it.
    if (f.mirrors <= 0.0) { return 0.0; }
    return mirror.sample(smooth, position / u.resolution + slope * float2(0.12, 0.25));
}

fragment float4 ferroSpikeFragment(FerroPoint in [[stage_in]],
                                   constant VizUniforms& u [[buffer(0)]],
                                   constant FerroFrame& f [[buffer(3)]],
                                   texture2d<float> cells [[texture(0)]],
                                   texture2d<float> mirror [[texture(1)]]) {
    FerroSurface s = ferroSurface(in.place, f, cells);
    return ferroLiquid(in.place, s, ferroEye(f), ferroMirrored(in.position.xy, s.slope, u, f, mirror), u, f);
}

// The rest of the pool, as far as one can see.
fragment float4 ferroPoolFragment(FSQuadOut in [[stage_in]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant FerroFrame& f [[buffer(3)]],
                                  texture2d<float> mirror [[texture(1)]]) {
    float2 q = (in.uv * 2.0 - 1.0) * float2(u.resolution.x / u.resolution.y, 1.0);
    float3 way = ferroCamera(f) * float3(q, f.lens);
    float3 eye = ferroEye(f);
    float4 light = float4(0.0, 0.0, 0.0, 0.95);
    if (way.y < -0.01) {
        float2 p = eye.xz - way.xz * eye.y / way.y;
        FerroSurface s = {0.0, 0.0, float2(0.0), 0.0, 0.0};
        ferroMound(s, p, f);
        light = ferroLiquid(p, s, eye, ferroMirrored(in.position.xy, 0.0, u, f, mirror), u, f);
    }
    // The lamps themselves, which stand at the edge of it, as far down as they glow.
    if (way.y > -(eye.y + 1.0) / f.room * length(way.xz)) {
        light.rgb += ferroRound({eye, way, 0.0}, f) * kFerroSeen * f.behind;
    }
    return light;
}

// ---- What is out of focus

// A third of the size. What is sharp keeps out of it, or it would bleed into what isn't. So `a` is how
// unsharp the rest is.
fragment float4 ferroShrinkFragment(FSQuadOut in [[stage_in]], texture2d<float> scene [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 texel = 1.0 / float2(scene.get_width(), scene.get_height());
    float4 sum = 0.0;
    float weight = 0.0;
    for (int i = 0; i < 4; i++) {
        float4 here = scene.sample(smooth, uv + 1.5 * texel * (float2(i & 1, i >> 1) - 0.5));
        float w = here.a + 0.01;
        sum += float4(min(here.rgb, 30.0), here.a) * w;
        weight += w;
    }
    return sum / weight;
}

constant float kFerroAperture = 0.028;   // the largest circle of light, as a part of the picture's height

// What is in front and out of focus spreads over what is behind it, however sharp that is. It is always
// lower in the picture. `most` is the largest circle.
static float ferroInFront(texture2d<float> small, float2 uv, float2 most) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    return 0.85 * small.sample(smooth, uv + float2(0.0, 0.7 * most.y)).a;
}

// Every point of light as a disk: up to 24 looks around, as far away as this place is out of focus.
fragment float4 ferroLensFragment(FSQuadOut in [[stage_in]], texture2d<float> small [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 size = float2(small.get_width(), small.get_height());
    float2 most = kFerroAperture * float2(size.y / size.x, 1.0);
    float4 middle = small.sample(smooth, uv);
    float spread = max(middle.a, ferroInFront(small, uv, most));
    if (spread < 0.02) { return middle; }
    float3 sum = middle.rgb;
    float weight = 1.0;
    int count = int(8.0 + 16.0 * smoothstep(0.1, 0.5, spread));
    for (int i = 0; i < count; i++) {
        float away = sqrt((float(i) + 1.0) / float(count)) * spread;
        float c, s = sincos(float(i) * 2.3999632, c);
        float4 here = small.sample(smooth, uv + most * away * float2(c, s));
        float w = smoothstep(away - 0.1, away + 0.05, here.a);
        sum += here.rgb * w;
        weight += w;
    }
    return float4(sum / weight, middle.a);
}

// The holes between those looks.
fragment float4 ferroFillFragment(FSQuadOut in [[stage_in]], texture2d<float> small [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 size = float2(small.get_width(), small.get_height());
    float2 most = kFerroAperture * float2(size.y / size.x, 1.0);
    float4 middle = small.sample(smooth, uv);
    float spread = max(middle.a, ferroInFront(small, uv, most));
    if (spread < 0.02) { return middle; }
    float3 sum = middle.rgb;
    for (int i = 0; i < 8; i++) {
        float c, s = sincos(float(i) * 2.3999632 + 0.4, c);
        float away = 0.3 * spread * sqrt((float(i) + 1.0) / 8.0);
        sum += small.sample(smooth, uv + most * away * float2(c, s)).rgb;
    }
    return float4(sum / 9.0, middle.a);
}

fragment float4 ferroFocusFragment(FSQuadOut in [[stage_in]], float4 scene [[color(0)]],
                                   texture2d<float> soft [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 size = float2(soft.get_width(), soft.get_height());
    float4 blurred = soft.sample(smooth, uv);
    // A circle of a pixel or two is still sharp.
    float largest = kFerroAperture * size.y * 3.0;
    float isBlurred = smoothstep(1.0, 4.0, max(scene.a, blurred.a) * largest);
    // At the edge of something sharp a pixel is partly that, and it stays as it is, or the edge would be
    // a saw.
    isBlurred *= smoothstep(0.5, 1.0, scene.a / max(blurred.a, 0.001));
    float inFront = ferroInFront(soft, uv, kFerroAperture * float2(size.y / size.x, 1.0));
    isBlurred = max(isBlurred, smoothstep(1.0, 4.0, inFront * largest));
    return float4(mix(scene.rgb, blurred.rgb, isBlurred), 1.0);
}
