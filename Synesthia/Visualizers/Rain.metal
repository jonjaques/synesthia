// Rain: a street at night, seen through a wet window.
//
// The eye is focused on the glass, so every light out there is a disk, and the smaller the further away it
// is. The street is the spectrum: bass is in the lamps next to the window and treble in the windows of the
// towers behind it.
//
//  1. The street itself, its walls, its road and the sky, never moves. `rainStreetFragment` draws it once, as
//     three kinds of light: what the lamps throw on it, what falls out of the shops and what the sky leaves
//     on it. After that it is a picture with mipmaps, and out of focus is one of the smaller ones.
//  2. The lights are strips of two triangles, `rainLightVertex`. A light has a shape and a circle of
//     confusion, and what one sees is the one spread by the other: a rectangle with round corners. With a
//     circle of 0 it is a window, a sign or a lamp, and in between the eye is on its way. So the street comes
//     into focus without a blur.
//  3. The same once more, small and always sharp. That is what the drops show.
//  4. What has wiped the mist goes into one texture, and the height of the water into another, as a sum of
//     bumps (`rainDropFragment`). Where the sum is above `kRainEdge` there is water, so two drops that touch
//     have a neck.
//  5. The glass over all of it: mist, which is the street from small mipmaps (`rainVeilFragment`), and drops,
//     each a lens that shows the street upside down.
//  6. HDRFinish.
//
// Lengths are in heights of the picture, from its middle, y up. `at` of a light is a slope, seen from the
// window.

#include "Shared.h"

// Mirrored by RainVisualizer.Opt. Mist is 1, which only RainNight reads.
constant int kRainRain = 0;
constant int kRainLights = 2;
constant int kRainWind = 3;

// Mirrored by RainStreet, in meters.
constant float kRainEye = 4.6;
constant float kRainWall = 10.5;
constant float kRainCurb = 6.6;
constant float kRainLampStep = 17.0;
constant float2 kRainLampStart = float2(14.0, 6.5);
constant float2 kRainLampAt = float2(5.9, 7.4);
constant float kRainCrossing = 36.0;
constant int kRainWires = 4;
// How long the light of a car is on the road.
constant float kRainBeam = 15.0;

constant int kRainKindLamp = 0;
constant int kRainKindWindow = 1;
constant int kRainKindShop = 2;
constant int kRainKindSign = 3;
constant int kRainKindBulb = 4;
constant int kRainKindSignal = 5;
constant int kRainKindFar = 6;
constant int kRainKindFront = 7;
constant int kRainKindBack = 8;
constant int kRainKindCar = 9;
constant int kRainKindPerson = 10;
constant int kRainKindBoard = 11;
constant int kRainKindPost = 12;
constant int kRainKindBeam = 13;
constant int kRainKindAhead = 14;

// The slopes that the picture of the street covers. To the sides it is drawn closer together, or a wide
// window would need twice as much of it. The widest one sees 2.35 of them from the third chair.
constant float kRainReach = 2.5;
constant float2 kRainRise = float2(-0.66, 0.76);
constant float kRainBend = 1.5;

// Where water begins in the sum of the bumps.
constant float kRainEdge = 0.1667;
// A bump reaches this far, for a drop with a radius of 1.
constant float kRainBump = 1.3;

// Mirrored by RainNight.Frame.
struct RainFrame {
    float4 pulseAge, pulseLight, pulseSide;
    float4 hour;
    float4 gust;
    float2 look;
    float lens, blur;
    float mist, mistBefore, beads, beadsBefore;
    float signal, glow, shake, clock;
    float scale, grain, hush, fall, gusts;
};
static_assert(sizeof(RainFrame) == 160, "RainFrame must match RainNight.Frame");

// Mirrored by RainStreet.House, Tower and Light.
struct RainHouse {
    float side, start, end, height, bays, tone, shop, seed;
};
struct RainTower {
    float middle, reach, top, depth;
};
struct RainWire {
    float z, left, right, sag;
};
struct RainLight {
    float2 at, size;
    float depth, kind, skew, seed;
    float red, green, blue, place;
    float band, power, mirror, streak;
};
static_assert(sizeof(RainLight) == 64, "RainLight must match RainStreet.Light");

// Mirrored by RainPane.Shape.
struct RainDrop {
    float2 at, tail;
    float radius, stretch, seed, spare;
};
static_assert(sizeof(RainDrop) == 32, "RainDrop must match RainPane.Shape");

// Mirrored by RainVisualizer.View: what a pass draws the street for.
struct RainView {
    float aspect;
    float pixel;   // the height of one, in heights of the picture
    float blur;    // that of the frame, or 0 for the street in the drops
    float isSmall; // 1 for that
};

// ---------------------------------------------------------------- The street, once

static float2 rainStreetUV(float2 slope) {
    float x = asinh(clamp(slope.x, -kRainReach, kRainReach) * kRainBend) / asinh(kRainReach * kRainBend);
    return float2(0.5 + 0.5 * x, 1.0 - (slope.y - kRainRise.x) / (kRainRise.y - kRainRise.x));
}

static float2 rainStreetSlope(float2 uv) {
    float x = sinh((2.0 * uv.x - 1.0) * asinh(kRainReach * kRainBend)) / kRainBend;
    return float2(x, mix(kRainRise.x, kRainRise.y, 1.0 - uv.y));
}

// How much light the lamps throw on a place. 1 is on the road right below one.
static float rainLampLight(float3 at, float3 normal) {
    float sum = 0.0;
    for (int side = 0; side < 2; side++) {
        float first = kRainLampStart[side];
        float near = max(round((at.z - first) / kRainLampStep), 0.0);
        for (int k = -1; k <= 1; k++) {
            float z = first + (near + float(k)) * kRainLampStep;
            if (z < first - 0.1) { continue; }
            float3 way = float3(side == 0 ? -kRainLampAt.x : kRainLampAt.x, kRainLampAt.y, z) - at;
            float apart = dot(way, way);
            float3 ray = way / sqrt(apart);
            float cone = smoothstep(0.30, 0.92, ray.y);
            sum += max(dot(ray, normal), 0.0) * cone * kRainLampAt.y * kRainLampAt.y / apart;
        }
    }
    return sum;
}

// What falls out of the shops onto a place on the ground.
static float rainShopLight(float3 at, constant RainHouse* houses, int count) {
    float sum = 0.0;
    for (int i = 0; i < count; i++) {
        RainHouse house = houses[i];
        if (house.shop < 0.5) { continue; }
        float away = fabs(at.x - house.side * kRainWall);
        float soft = 0.4 + 0.6 * away;
        float along = smoothstep(-soft, soft, at.z - house.start - 1.2)
                    * smoothstep(-soft, soft, house.end - 1.2 - at.z);
        sum += along / (1.0 + 0.16 * away * away);
    }
    return sum;
}

struct RainHit {
    float3 at;
    float3 normal;
    int house;     // -1 for none
    float reach;   // along the wall, from the start of the house, 0...1
};

// The first house that the way to a slope meets. The same as RainStreet.isHidden.
static RainHit rainHit(float2 slope, constant RainHouse* houses, int count) {
    RainHit hit = { float3(0.0), float3(0.0), -1, 0.0 };
    float side = slope.x < 0.0 ? -1.0 : 1.0;
    float reached = kRainWall / max(fabs(slope.x), 1e-4);
    float nearest = 1e6;
    for (int i = 0; i < count; i++) {
        RainHouse house = houses[i];
        if (house.side != side || house.end <= reached) { continue; }
        float z = max(house.start, reached);
        float y = kRainEye + slope.y * z;
        if (y < house.height && z < nearest) {
            nearest = z;
            hit.at = float3(slope.x * z, y, z);
            // The wall along the street, or the one that looks at the window over the roof of the house
            // before.
            hit.normal = house.start < reached ? float3(-side, 0.0, 0.0) : float3(0.0, 0.0, -1.0);
            hit.house = i;
            hit.reach = (z - house.start) / (house.end - house.start);
        }
    }
    return hit;
}

// (by the lamps, by the shops, by the sky, how well it mirrors)
static float4 rainStreetAt(float2 slope, constant RainHouse* houses, int houseCount,
                           constant RainTower* towers, int towerCount) {
    float up = max(slope.y, 0.0);
    float cloud = fbm(float2(slope.x * 1.7 + 3.0, slope.y * 4.6));
    float sky = 0.105 + 0.40 * exp(-5.0 * up) + 0.17 * smoothstep(0.30, 0.75, cloud) * exp(-1.2 * up);
    for (int i = 0; i < towerCount; i++) {
        RainTower tower = towers[i];
        float in = (slope.x - tower.middle) / tower.reach;
        // Some have a step near the top, and some a mast.
        float step = scatter(uint(i) * 7u + 3u);
        float top = tower.top - (step < 0.5 && fabs(in) > 0.62 ? 0.022 : 0.0);
        bool isMast = step > 0.66 && fabs(slope.x - tower.middle) < 0.0011 && slope.y < tower.top + 0.05;
        if ((fabs(in) > 1.0 || slope.y > top) && !isMast) { continue; }
        float ribs = 0.86 + 0.14 * smoothstep(0.3, 0.5, fabs(fract((slope.x - tower.middle) / 0.0165) - 0.5));
        sky = mix(0.075, 0.20, tower.depth) * ribs + 0.26 * exp(-7.5 * up);
    }
    float4 light = float4(0.0, 0.0, sky, 0.0);

    if (slope.y < 0.0) {
        float z = -kRainEye / slope.y;
        float3 at = float3(slope.x * z, 0.0, z);
        if (fabs(at.x) < kRainWall) {
            float grain = vnoise(at.xz * float2(9.0, 3.0)) * 0.6 + vnoise(at.xz * float2(31.0, 11.0)) * 0.4;
            float puddle = smoothstep(0.46, 0.66, fbm(at.xz * float2(0.42, 0.17) + 11.0));
            float albedo = 0.030 + 0.020 * grain;
            bool isRoad = fabs(at.x) < kRainCurb;
            if (isRoad) {
                float paint = 0.0;
                // Dashes in the middle, a crossing for those on foot, and where the cars wait.
                bool isCrossing = at.z > kRainCrossing - 4.2 && at.z < kRainCrossing - 0.6;
                if (fabs(at.x) < 0.075 && fract(at.z / 7.5) < 0.42 && !isCrossing) { paint = 1.0; }
                if (isCrossing && fract(at.x / 1.15 + 0.5) < 0.52 && fabs(at.x) < 6.2) { paint = 1.0; }
                if (at.x > 0.2 && fabs(at.z - kRainCrossing + 5.4) < 0.22) { paint = 1.0; }
                albedo += paint * (0.30 + 0.22 * grain) * (1.0 - 0.6 * puddle);
            } else {
                float2 slab = fabs(fract(at.xz / float2(0.65, 1.3)) - 0.5);
                albedo = 0.115 + 0.06 * grain - 0.06 * step(0.475, max(slab.x, slab.y));
                albedo += 0.12 * smoothstep(0.24, 0.16, fabs(at.x) - kRainCurb);
            }
            float far = exp(-z / 170.0);
            light.r = rainLampLight(at, float3(0.0, 1.0, 0.0)) * albedo * 1.25 * far;
            light.g = rainShopLight(at, houses, houseCount) * albedo * 1.7 * far;
            float graze = smoothstep(8.0, 120.0, z);
            light.b = mix(0.04 + 0.10 * puddle, 0.40, graze) * (0.8 + 0.3 * grain);
            light.a = isRoad ? mix(0.40 + 0.35 * grain, 1.0, puddle) : 0.45 + 0.3 * grain;
            return light;
        }
    }

    RainHit hit = rainHit(slope, houses, houseCount);
    if (hit.house < 0) { return light; }
    RainHouse house = houses[hit.house];
    float far = exp(-hit.at.z / 200.0);
    float haze = 0.30 * (1.0 - exp(-hit.at.z / 130.0));
    float albedo = 0.15 + 0.22 * house.tone;
    float glass = 0.0, own = 1.0;
    float y = hit.at.y;
    bool isEnd = hit.normal.z != 0.0;
    float along = isEnd ? (fabs(hit.at.x) - kRainWall) / 3.2 : hit.reach * house.bays;
    float2 brick = float2(isEnd ? hit.at.x : hit.at.z, y);
    albedo *= 0.86 + 0.28 * vnoise(brick * float2(1.3, 0.6) + house.seed * 9.0);
    if (y > house.height - 0.45) {
        albedo *= 1.35;                               // the ledge under the roof
    } else if (y > 4.2) {
        float floor_ = (y - 4.2) / 3.2;
        float2 cell = float2(fract(along) - 0.5, fract(floor_) * 3.2 - 1.65);
        float bay = isEnd ? 3.2 : (house.end - house.start) / house.bays;
        cell.x *= bay;
        uint window = uint(house.seed) * 31u + uint(floor(along) + 4.0) + uint(floor_) * 7u;
        bool hasWindow = !isEnd || scatter(window) < 0.35;
        if (hasWindow) {
            float frame = sdBox(cell, float2(0.70, 0.93));
            if (frame < 0.0) {
                bool isBar = sdBox(cell, float2(0.58, 0.80)) > 0.0 || fabs(cell.x) < 0.035
                          || fabs(cell.y - 0.25) < 0.03;
                albedo = isBar ? 0.42 : 0.02;
                uint pane = uint(house.seed) * 57u + uint(floor(along)) * 13u + uint(floor_);
                glass = isBar ? 0.0 : 0.07 + 0.10 * scatter(pane);
                own = isBar ? 1.0 : 0.2;
            } else if (cell.y < -0.93 && cell.y > -1.10 && fabs(cell.x) < 0.84) {
                albedo = 0.50;                        // the sill
            }
        }
        albedo *= fract(floor_) * 3.2 < 0.14 ? 1.4 : 1.0;
    } else if (!isEnd) {
        // The ground floor: a front with panes, or a shutter.
        float side = min(hit.reach, 1.0 - hit.reach) * (house.end - house.start);
        if (y > 3.15 && y < 3.95 && side > 0.8) {
            albedo = 0.10;
        } else if (side > 1.1 && y > 0.4 && y < 3.05) {
            albedo = house.shop > 0.5 ? 0.03 : 0.20 + 0.14 * step(0.5, fract(y / 0.16));
            glass = house.shop > 0.5 ? 0.03 : 0.0;
        } else {
            // Large stones, laid like bricks.
            float row = floor(y / 0.45), stone = (hit.at.z - house.start) / 1.1 + 0.5 * fmod(row, 2.0);
            float joint = min(fract(y / 0.45) * 0.45, fract(stone) * 1.1);
            uint which = uint(row) * 97u + uint(stone) * 7u + uint(house.seed);
            albedo *= (0.72 + 0.12 * scatter(which)) * (joint < 0.035 ? 0.55 : 1.0);
        }
    }
    light.r = rainLampLight(hit.at, hit.normal) * albedo * 1.05 * far * own;
    light.b = (0.035 * albedo + glass) * far + haze * 0.62;
    // Light from the shops comes up from the pavement.
    light.g = isEnd ? 0.0 : house.shop * albedo * 0.35 * exp(-0.55 * max(y - 3.0, 0.0)) * far;
    return light;
}

// The wires that hang in front of all that.
static float4 rainWires(float4 light, float2 slope, constant RainWire* wires) {
    for (int i = 0; i < kRainWires; i++) {
        RainWire wire = wires[i];
        float way = 0.5 + 0.5 * slope.x * wire.z / kRainWall;
        if (way < 0.0 || way > 1.0) { continue; }
        float y = mix(wire.left, wire.right, way) - 4.0 * way * (1.0 - way) * wire.sag;
        float there = smoothstep(0.034, 0.012, fabs(kRainEye + slope.y * wire.z - y));
        light = mix(light, float4(0.004, 0.004, 0.012, 0.0), 0.8 * there);
    }
    return light;
}

fragment float4 rainStreetFragment(FSQuadOut in [[stage_in]],
                                   constant RainHouse* houses [[buffer(0)]],
                                   constant RainTower* towers [[buffer(1)]],
                                   constant int2& counts [[buffer(2)]],
                                   constant float2& texel [[buffer(3)]],
                                   constant RainWire* wires [[buffer(4)]]) {
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float4 light = 0.0;
    for (int y = 0; y < 3; y++) {
        for (int x = 0; x < 3; x++) {
            float2 slope = rainStreetSlope(uv + texel * (float2(x, y) - 1.0) / 3.0);
            light += rainWires(rainStreetAt(slope, houses, counts.x, towers, counts.y), slope, wires);
        }
    }
    // Eight bits are enough for a square root, and the noise hides the steps.
    return sqrt(max(light / 9.0, 0.0)) + 1.5 * dithered(in.position.xy);
}

// ---------------------------------------------------------------- Colors

static float rainLuma(float3 color) { return dot(color, float3(0.2126, 0.7152, 0.0722)); }

// A place in the Palette as a lamp of that color. Another hour takes another part of it. Pale colors are held
// back, because every light would be a white one in a light Palette. Deep blue and violet are dark however
// strong they are, so a lamp of that color gets some white, or it would be darker than what it lights up.
static float3 rainPaint(constant VizUniforms& u, constant RainFrame& f, float place) {
    float3 color = max(cosPalette(place + dot(f.hour.xyz, float3(0.0, 0.31, 0.64)), u), 0.0);
    color /= max(max3(color.r, color.g, color.b), 0.08);
    color = mix(color, float3(rainLuma(color)), -0.12);
    color = max(color, 0.0) * min(0.62 / max(rainLuma(color), 0.05), 1.0);
    float luma = rainLuma(color);
    return mix(color, float3(1.0), saturate((0.26 - luma) / (1.0 - luma)));
}

// A light of the street. In Own the signs trade their colors with the hour.
static float3 rainLightColor(constant VizUniforms& u, constant RainFrame& f, RainLight light, int kind) {
    if (kind == kRainKindSignal) {
        float3 own = f.signal > 1.5 ? float3(0.08, 1.00, 0.55)
                   : f.signal > 0.5 ? float3(1.00, 0.55, 0.06) : float3(1.00, 0.09, 0.05);
        return isOwn(u) ? own : rainPaint(u, f, 0.30 * f.signal);
    }
    if (!isOwn(u)) { return rainPaint(u, f, light.place); }
    float3 color = float3(light.red, light.green, light.blue);
    bool isNeon = kind == kRainKindSign || kind == kRainKindBoard;
    return isNeon ? color * f.hour.x + color.gbr * f.hour.y + color.brg * f.hour.z : color;
}

// The lamps along the street, by the hour: sodium, white ones, and what the signs leave of either.
static float3 rainLampColor(constant VizUniforms& u, constant RainFrame& f) {
    float3 own = f.hour.x * float3(1.00, 0.47, 0.12) + f.hour.y * float3(0.62, 0.82, 1.00)
               + f.hour.z * float3(0.80, 0.50, 0.32);
    return isOwn(u) ? own : rainPaint(u, f, 0.02);
}

static float3 rainShopColor(constant VizUniforms& u, constant RainFrame& f) {
    return isOwn(u) ? float3(1.00, 0.56, 0.22) : rainPaint(u, f, 0.07);
}

// The sky: how it is over the roofs, and in the haze where the street ends.
struct RainSky { float3 high, low; };

static RainSky rainSky(constant VizUniforms& u, constant RainFrame& f) {
    if (isOwn(u)) {
        return { f.hour.x * float3(0.045, 0.10, 0.23) + f.hour.y * float3(0.025, 0.11, 0.23)
                     + f.hour.z * float3(0.085, 0.065, 0.25),
                 f.hour.x * float3(0.28, 0.21, 0.26) + f.hour.y * float3(0.11, 0.24, 0.36)
                     + f.hour.z * float3(0.30, 0.14, 0.33) };
    }
    // It stays a night in every Palette: what is coolest in it, and pale, so that the lights have the color.
    float3 cool = 0.0;
    for (int i = 0; i < 6; i++) {
        float3 color = max(cosPalette(float(i) / 6.0, u), 0.0);
        color /= max(rainLuma(color), 0.05);
        float blue = saturate(0.35 + color.b - max(color.r, color.g)) + 0.02;
        cool += color * blue * blue;
    }
    cool /= max(rainLuma(cool), 1e-4);
    float3 now = rainPaint(u, f, 0.60);
    cool = mix(cool, now / max(rainLuma(now), 1e-4), 0.25);
    float3 night = float3(0.62, 0.95, 1.75);
    float3 low = rainPaint(u, f, 0.82);
    return { mix(cool, night, 0.45) * 0.088, mix(low / max(rainLuma(low), 1e-4), night, 0.45) * 0.20 };
}

// How far something is spread, in heights of the picture. When the street is in focus the eye rests on the
// crossing, and what is next to the window stays soft. In the drops all of it is sharp.
static float rainCircle(constant VizUniforms& u, constant RainView& view, float depth) {
    if (view.isSmall > 0.5) { return 0.0; }
    return u.p[kRainLights] * (view.blur * 0.062 * sqrt(13.0 / max(depth, 7.0))
                             + 0.20 * max(1.0 / max(depth, 4.0) - 1.0 / 20.0, 0.0));
}

// ---------------------------------------------------------------- What falls out there

struct RainFallOut {
    float4 position [[position]];
    float2 at;
    float3 color [[center_no_perspective]];
};

// Rain in the light of the lamps, each drop drawn out as far as it falls while the eye looks. Only a street
// in focus has any: out of focus it is thinner than air.
vertex RainFallOut rainFallVertex(uint vid [[vertex_id]], uint id [[instance_id]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant RainFrame& f [[buffer(3)]],
                                  constant RainView& view [[buffer(4)]]) {
    float a = scatter(id * 4u + 11u), b = scatter(id * 4u + 12u);
    float c = scatter(id * 4u + 13u), e = scatter(id * 4u + 14u);
    // Down 14 m, a whole number of times in the circle of the clock.
    float turn = fract(f.clock * (560.0 + floor(120.0 * a)) / 1024.0 + b);
    float z = 3.5 * pow(12.0, c);
    float reach = min(0.55 * view.aspect / f.lens * z, 11.0);
    float3 at = float3((2.0 * e - 1.0) * reach, 14.0 * (1.0 - turn), z);
    float2 fall = float2(u.p[kRainWind] * 2.0 + 5.0 * f.gust.w * f.gust.x, -8.0) * 0.024;
    float2 edge = float2(vid & 1 ? 1.0 : -1.0, vid & 2 ? 1.0 : 0.0);
    float wide = max(0.0035 / z * f.lens, 0.55 * view.pixel);
    float2 along = normalize(fall);
    float2 slope = float2(at.x, at.y - kRainEye) / z + fall * edge.y / z;
    float2 place = f.look + f.lens * slope + float2(-along.y, along.x) * edge.x * wide;
    RainFallOut out;
    out.at = edge;
    out.position = float4(place * float2(2.0 / view.aspect, 2.0), 0.0, 1.0);
    float light = rainLampLight(at, float3(0.0, 1.0, 0.0)) + 0.10;
    out.color = rainLampColor(u, f) * min(light, 3.0) * 0.30 * smoothstep(0.5, 0.0, view.blur)
              * min(4.0 / sqrt(z), 1.0);
    if (at.y < 0.0) { out.position = float4(0.0, 0.0, 0.0, -1.0); }
    return out;
}

fragment float4 rainFallFragment(RainFallOut in [[stage_in]]) {
    float along = smoothstep(0.0, 0.3, in.at.y) * smoothstep(1.0, 0.5, in.at.y);
    return float4(in.color * along * (1.0 - in.at.x * in.at.x), 0.0);
}

// ---------------------------------------------------------------- What the street looks like now

struct RainStreetOut {
    float4 position [[position]];
    float2 slope;
    float3 high [[center_no_perspective]];
    float3 low [[center_no_perspective]];
};

vertex RainStreetOut rainSceneVertex(uint vid [[vertex_id]], constant VizUniforms& u [[buffer(0)]],
                                     constant RainFrame& f [[buffer(3)]],
                                     constant RainView& view [[buffer(4)]]) {
    float2 corner = float2(vid == 1 ? 3.0 : -1.0, vid == 2 ? 3.0 : -1.0);
    RainStreetOut out;
    out.position = float4(corner, 0.0, 1.0);
    out.slope = (0.5 * corner * float2(view.aspect, 1.0) - f.look) / f.lens;
    RainSky sky = rainSky(u, f);
    out.high = sky.high;
    out.low = sky.low;
    return out;
}

// How strong a light is that listens to the bands around a place of the spectrum.
static float rainHeard(constant VizUniforms& u, constant float* bands, float band) {
    float v = saturate(bandAt(bands, band));
    // Music has less and less the higher up one listens, so what is quiet there counts for more.
    float gain = 10.0 * band * band * band;
    v = v * (1.0 + gain) / (1.0 + v * gain) * u.sensitivity;
    return v * v * (3.0 - 2.0 * v);
}

// How far the light of a beat has come down the street, and what it does to a light at that depth. `side` is
// -1 on the left, 1 on the right, and in between in the middle of the road.
static float rainPulse(constant RainFrame& f, float side, float depth) {
    float delay = 0.075 * max(log(depth / 14.0), 0.0);
    float light = 0.0;
    for (int i = 0; i < 4; i++) {
        float age = f.pulseAge[i] - delay;
        if (age <= 0.0) { continue; }
        float share = 1.0 - 0.88 * saturate(-f.pulseSide[i] * side);
        light += f.pulseLight[i] * share * (1.0 - exp(-age * 70.0)) * exp(-age * 6.5);
    }
    return min(light, 1.2);
}

fragment float4 rainSceneFragment(RainStreetOut in [[stage_in]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant float* bands [[buffer(1)]],
                                  constant RainFrame& f [[buffer(3)]],
                                  constant RainView& view [[buffer(4)]],
                                  texture2d<float> street [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float2 uv = rainStreetUV(in.slope);
    float depth = 1.0 / max3(-in.slope.y / kRainEye, fabs(in.slope.x) / kRainWall, 1.0 / 300.0);
    float texels = rainCircle(u, view, depth) * 1000.0 / f.lens;
    // Not left to the sampler, which goes by the pixels next to it, and those may be in the other branch.
    float2 size = float2(street.get_width(), street.get_height());
    float2 across = dfdx(uv) * size, down = dfdy(uv) * size;
    float lod = max(0.5 * log2(max(dot(across, across), dot(down, down))), 0.0)
              + (view.isSmall > 0.5 ? 1.5 : log2(1.0 + texels));
    float4 light;
    if (texels < 2.0) {
        light = street.sample(smooth, uv, level(lod));
    } else {
        // One of the small copies alone would show its texels where an edge is at an angle.
        float2 far = 0.36 * texels / size;
        light = 0.0;
        for (int i = 0; i < 5; i++) {
            float a = 1.2566 * float(i) + 0.4;
            light += street.sample(smooth, uv + far * float2(cos(a), sin(a)), level(max(lod - 0.7, 0.0)));
        }
        light *= 0.2;
    }
    light *= light;
    float near = rainHeard(u, bands, 0.10);
    // The haze at the end of the street glows with the windows of the towers.
    float far = rainHeard(u, bands, 0.90) * exp(-6.5 * fabs(in.slope.y));
    // With the street in focus the light of a beat also runs along its walls and the pavement.
    float beat = view.blur < 1.0 && view.isSmall < 0.5
               ? rainPulse(f, clamp(0.25 * in.slope.x * depth, -1.0, 1.0), depth) * (1.0 - view.blur) : 0.0;
    float3 color = rainLampColor(u, f) * light.r * (0.20 + 0.75 * near) * (1.0 + 0.9 * beat)
                 + rainShopColor(u, f) * light.g * (0.40 + 0.5 * rainHeard(u, bands, 0.25))
                 + mix(in.high, in.low, exp(-4.5 * max(in.slope.y, 0.0))) * light.b
                       * (0.62 + 0.45 * f.glow + 0.80 * far);
    // Out of focus and in the drops the lights are what one looks at.
    return float4(color * (1.0 - 0.35 * f.hush) * (1.0 - 0.5 * max(min(view.blur, 1.0), view.isSmall)), 1.0);
}

// ---------------------------------------------------------------- Lights

static bool rainIsLamp(int kind) {
    return kind == kRainKindLamp || kind == kRainKindBulb || kind == kRainKindSignal || kind == kRainKindFront
        || kind == kRainKindBack;
}

// A lamp in focus is a small and very bright thing. It rests below white, or no beat could be seen in it. The
// bulbs on the wires hardly have a beat, and would look switched off.
static float rainAtRest(int kind, float sharp) {
    return kind == kRainKindBulb ? mix(1.0, 0.70, sharp) : rainIsLamp(kind) ? mix(1.0, 0.14, sharp) : 1.0;
}

// How bright a light is: by its part of the spectrum in x, and what the beat adds in y. The small ones follow
// the bands of this moment, and everybody else the slow ones.
static float2 rainLevel(constant VizUniforms& u, constant float* bands, constant float* quick,
                        constant RainFrame& f, RainLight light, int kind, float blur) {
    float side = light.at.x < 0.0 ? -1.0 : 1.0;
    bool isWindow = kind == kRainKindShop || kind == kRainKindWindow;
    bool isNeon = kind == kRainKindSign || kind == kRainKindBoard;
    bool isSmall = kind == kRainKindFar || kind == kRainKindBulb;
    float sharp = 1.0 - min(blur, 1.0);
    float rest = isSmall ? 0.12 + 0.95 * rainHeard(u, quick, light.band)
                         : 0.07 + 0.68 * rainHeard(u, bands, light.band);
    // Signs and windows are large, and with all of the beat they would flash.
    rest *= rainAtRest(kind, sharp);
    // The small ones leave it to the others, so that one can tell the hats in the towers from the kick.
    float beat = 0.95 * rainPulse(f, side, light.depth) * (isSmall ? 0.35 : 1.0)
               * mix(1.0, isWindow ? 0.25 : isNeon ? 0.50 : 1.0, sharp);
    return float2(rest, beat) * (1.0 - 0.45 * f.hush);
}

struct RainLightOut {
    float4 position [[position]];
    float2 off;                      // from the middle of the light
    float2 place;                    // in the picture
    float2 size [[center_no_perspective]];   // half of the light itself …
    float2 spread [[center_no_perspective]]; // … and of what one sees of it, to where it is half as bright
    // For what hangs on a wall: how much further up it is toward the right, and how much higher.
    float2 lean [[center_no_perspective]];
    float circle [[center_no_perspective]];
    float soft [[center_no_perspective]];
    float3 color [[center_no_perspective]];
    float kind [[center_no_perspective]];
    float seed [[center_no_perspective]];
    float sharp [[center_no_perspective]];
    float depth [[center_no_perspective]];
};

vertex RainLightOut rainLightVertex(uint vid [[vertex_id]], uint id [[instance_id]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant float* bands [[buffer(1)]],
                                    constant RainFrame& f [[buffer(3)]],
                                    constant RainView& view [[buffer(4)]],
                                    constant RainLight* lights [[buffer(5)]],
                                    constant float* quick [[buffer(7)]]) {
    RainLight light = lights[id];
    int kind = int(light.kind + 0.5);
    bool isBody = kind == kRainKindCar || kind == kRainKindPerson || kind == kRainKindPost;
    float circle = rainCircle(u, view, light.depth) * (isBody ? mix(1.2, 0.4, min(view.blur, 1.0)) : 1.0);
    RainLightOut out;
    out.depth = light.depth;
    out.circle = circle;
    out.size = light.size * f.lens;
    // Nothing is smaller than a pixel. It gets dimmer instead.
    float2 seen = max(out.size, 0.75 * view.pixel);
    out.soft = 0.8 * view.pixel + min(circle, min(seen.x, seen.y)) * 0.6 + 0.05 * circle;
    out.spread = max(seen, circle);
    float2 edge = float2(vid & 1 ? 1.0 : -1.0, vid & 2 ? 1.0 : -1.0);
    // Lamps have a halo of their own, from the rain in front of them.
    float2 reach = out.spread + 1.5 * out.soft;
    // The rows of a wall meet where the street ends, so everything on it is as high as it is far to the side.
    // The larger the circle, the less of that is left.
    bool isOnWall = light.skew != 0.0;
    float left = out.size.x / (out.size.x + circle);
    out.lean = isOnWall ? left * float2(light.skew, 1.0 / (light.at.x * f.lens)) : 0.0;
    float2 at = edge * reach;
    out.off = float2(at.x, at.y * max(1.0 + out.lean.y * at.x, 0.0) + out.lean.x * at.x);
    float2 place = f.look + f.lens * light.at + out.off;
    out.place = place;
    out.kind = light.kind;
    out.seed = light.seed;
    // A post is thin, so it is the first to go.
    out.sharp = kind == kRainKindPost ? 1.0 - smoothstep(0.04, 0.30, view.blur)
                                      : 1.0 - smoothstep(0.15, 1.1, circle / min(seen.x, seen.y));
    if (isBody) { out.sharp *= light.power; }
    out.position = float4(place * float2(2.0 / view.aspect, 2.0), 0.0, 1.0);

    float3 color = kind == kRainKindLamp ? rainLampColor(u, f) : rainLightColor(u, f, light, kind);
    // Spread over more ground a light is weaker, though not by as much as it should be.
    float share = (light.size.x * light.size.y * f.lens * f.lens) / (out.spread.x * out.spread.y);
    if (kind == kRainKindBeam || kind == kRainKindAhead) {
        // Its shape is on the road, and what is around that is empty.
        color *= light.power * mix(0.7 + 0.9 * rainPulse(f, light.at.x < 0.0 ? -1.0 : 1.0, light.depth), 0.6,
                                   min(view.blur, 1.0));
    } else if (!isBody) {
        float2 level = rainLevel(u, bands, quick, f, light, kind, view.blur);
        color *= light.power * pow(min(share, 1.0), 0.80) * (level.x + level.y);
    }
    out.color = color;
    return out;
}

// A neon tube at the distance d from its middle. `wide` is half of it, and it lights what is behind it.
static float rainTube(float d, float wide, float edge) {
    return 2.6 * smoothstep(wide + edge, wide - edge, d) * min(wide / max(edge, 1e-5), 1.0)
         + 0.55 * exp(-max(d - wide, 0.0) / (2.6 * wide + edge));
}

// What is written on a sign: strokes in a few cells, and nothing that anybody could read. How far away the
// next one is, in widths of a cell.
static float rainGlyphs(float2 at, float2 size, float seed) {
    float rows = max(floor(size.y / (0.85 * size.x)), 1.0);
    float row = (at.y + size.y) / (2.0 * size.y) * rows;
    float2 in = float2(at.x / size.x, 2.0 * fract(row) - 1.0) * float2(1.0, 1.12);
    uint n = uint(seed * 91.0) + uint(max(row, 0.0)) * 17u;
    float near = 9.0;
    for (uint i = 0; i < 4; i++) {
        float a = scatter(n + i * 5u), b = scatter(n + i * 5u + 1u), c = scatter(n + i * 5u + 2u);
        float2 middle = float2(0.9 * a - 0.45, 1.3 * b - 0.65);
        float2 length = c < 0.55 ? float2(0.30 + 0.32 * a, 0.0) : float2(0.0, 0.25 + 0.4 * b);
        near = min(near, fabs(sdBox(in - middle, length)));
    }
    return near + 2.0 * max(fabs(at.y) / size.y - 0.98, 0.0);
}

static float rainJoin(float a, float b, float round) {
    float h = saturate(0.5 + 0.5 * (b - a) / round);
    return mix(b, a, h) - round * h * (1.0 - h);
}

// An arm or a leg.
static float rainLimb(float2 p, float2 from, float2 to, float wide) {
    float2 way = to - from;
    return length(p - from - way * saturate(dot(p - from, way) / dot(way, way))) - wide;
}

// Somebody at a table, in meters from its middle and from the floor: how far away. They lean toward it with
// an arm on it, or back in their chair, or they stand next to it.
static float rainGuest(float2 at, uint n) {
    float a = scatter(n), b = scatter(n + 1u);
    bool isUp = b > 0.85, isBack = a > 0.62;
    float lean = isUp ? 0.02 : isBack ? -0.16 : 0.24, high = isUp ? 0.62 : 0.36;
    float2 q = at - float2(isUp ? 0.74 : isBack ? 0.66 : 0.50 + 0.06 * a, isUp ? 1.60 : 1.20 + 0.10 * b);
    float chair = isUp ? 9.0 : sdBox(at - float2(0.84, 0.50), float2(0.018, 0.46));
    // From the middle of the head, with the back straight.
    float2 p = float2(q.x + lean * (q.y + 0.10), q.y);
    float head = length(p * float2(1.10, 0.92)) - 0.110;
    float neck = sdBox(p + float2(-0.02, 0.14), float2(0.045, 0.08));
    float wide = 0.150 - 0.03 * (p.y + 0.17 + high) / high;
    float body = sdRoundBox(p + float2(-0.03, 0.17 + high), float2(wide, high), 0.115);
    float arm = isUp || isBack ? 9.0 : rainLimb(q, float2(0.0, -0.36), float2(-0.27, -0.42), 0.05);
    return min(rainJoin(rainJoin(min(head, neck), body, 0.06), arm, 0.06), chair);
}

// A shop through its panes: a room of 2.6 m behind the wall, with lamps in it, and goods on the wall or
// people at tables. Meters, along the street and up. `soft` is how far one place is spread, which also takes
// away what is smaller than that.
static float rainRoom(float2 slope, float seed, float spread) {
    uint house = uint(seed);
    float2 at = float2(kRainWall / fabs(slope.x), 0.0);
    at.y = kRainEye + slope.y * at.x;
    // What a meter into the room moves it by.
    float2 inward = float2(at.x, at.y - kRainEye) / kRainWall;
    float soft = 0.012 + spread * max(at.x, at.x * at.x / kRainWall);
    float toFloor = max(at.y, 0.0) / max(-inward.y, 1e-3);
    float2 back = at + inward * min(toFloor, 2.6), middle = at + inward * 0.8;
    float floor_ = smoothstep(soft, -soft, at.y + inward.y * 2.6);

    // Every lamp has its pool on the wall, and the floor shows a little of it.
    float kind = scatter(house * 3u + 1u), step = kind < 0.45 ? 1.6 : 2.4;
    float along = 0.55 - 0.45 * cos(6.2832 * back.x / step);
    float pool = along * exp(-0.55 * (back.y - 2.0) * (back.y - 2.0));
    float light = mix(0.22 + 0.95 * pool, 0.16 + 0.20 * pool, floor_);
    if (kind < 0.45) {
        // Goods on shelves, a few of them to a meter.
        float shelf = (back.y - 0.10) / 0.62, item = back.x / 0.30, high = fract(shelf);
        float n = scatter(house * 977u + uint(max(shelf, 0.0)) * 131u + uint(item));
        float2 edge = soft / float2(0.30, 0.62);
        float2 off = float2(fabs(fract(item) - 0.5) - 0.30 - 0.12 * fract(n * 13.0), high - 0.38 - 0.34 * n);
        float goods = smoothstep(edge.x, -edge.x, off.x) * smoothstep(edge.y, -edge.y, off.y);
        float board = smoothstep(0.035 + edge.y, 0.035 - edge.y, min(high, 1.0 - high));
        float there = (1.0 - floor_) * smoothstep(0.9, 0.3, edge.x);
        light *= 1.0 - there * max(goods * (0.20 + 0.45 * fract(n * 7.0)), 0.65 * board);
        // They are lit from above.
        light *= 1.0 + 0.45 * there * (high - 0.4);
    } else if (kind < 0.8) {
        // Tables with a lamp over each. Most have two people, some only one, and at a few somebody stands.
        float table = floor(middle.x / step);
        float2 p = float2(middle.x - (table + 0.5) * step, middle.y);
        uint n = house * 389u + uint(table) * 7u;
        float side = p.x < 0.0 ? 0.0 : 1.0, taken = scatter(n);
        float top = min(sdBox(p - float2(0.0, 0.76), float2(0.36, 0.025)),
                        sdBox(p - float2(0.0, 0.4), float2(0.03, 0.4)));
        bool isThere = taken < 0.55 || (taken < 0.88 && (taken < 0.72) == (side > 0.5));
        float who = isThere ? rainGuest(float2(fabs(p.x), p.y), n + 1u + uint(side) * 3u) : 9.0;
        float dark = smoothstep(soft, -soft, min(who, top));
        light *= 1.0 - 0.80 * dark * smoothstep(0.6, 0.2, soft);
        float lamp = length((p - float2(0.0, 1.98)) * float2(1.0, 1.35)) - 0.17;
        light += 2.0 * smoothstep(soft, -soft, lamp) * min(0.16 / soft, 1.0)
               + 0.80 * exp(-2.8 * max(lamp, 0.0));
    } else {
        // Only lamps, each at a height of its own.
        float item = floor(middle.x / 0.62), n = scatter(house * 577u + uint(item));
        float2 p = float2(middle.x - (item + 0.5) * 0.62, middle.y - 1.35 - 1.05 * n);
        float lamp = length(p) - 0.05 - 0.05 * fract(n * 9.0);
        light = light * 0.55 + 3.0 * smoothstep(soft, -soft, lamp) * min(0.08 / soft, 1.0)
              + 0.60 * exp(-5.0 * max(lamp, 0.0));
    }
    return light;
}

// How the light of a car falls on the road at a slope: from `depth` on, away from the window or toward it
// (`to` is 1 or -1), in the lane that is `lane` meters to the right of the middle. `spread` is how far out of
// focus it is.
static float rainBeam(float2 slope, float lane, float depth, float to, float spread) {
    float z = kRainEye / max(-slope.y, 0.004), soft = z * spread;
    float way = to * (z - depth) / kRainBeam, edge = soft * z / kRainEye / kRainBeam;
    float wide = 0.62 + 0.9 * saturate(way) + soft, x = slope.x * z - lane;
    return exp(-x * x / (wide * wide)) * smoothstep(-edge, 0.10 + edge, way) * smoothstep(1.0, 0.4, way)
         * exp(-2.4 * max(way, 0.0)) * 0.62 / wide * smoothstep(-0.004, -0.02, slope.y);
}

fragment float4 rainLightFragment(RainLightOut in [[stage_in]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant RainFrame& f [[buffer(3)]],
                                  constant RainView& view [[buffer(4)]],
                                  texture2d<float> street [[texture(0)]]) {
    int kind = int(in.kind + 0.5);
    float2 at = float2(in.off.x, (in.off.y - in.lean.x * in.off.x) / max(1.0 + in.lean.y * in.off.x, 1e-3));
    float2 size = in.size;
    float2 unit = at / size;
    float2 slope = (in.place - f.look) / f.lens;
    if (kind == kRainKindBeam || kind == kRainKindAhead) {
        constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
        float wet = street.sample(smooth, rainStreetUV(slope), bias(8.0 * in.circle / in.size.y)).a;
        float to = kind == kRainKindAhead ? 1.0 : -1.0;
        float beam = rainBeam(slope, in.seed, in.depth, to, in.circle / f.lens);
        return float4(in.color * beam * (0.20 + 1.1 * wet * wet), 0.0);
    }
    if (kind == kRainKindCar) {
        // Dark, with a pane that shows a little of the sky, and the lamps of the street on its roof.
        float2 q = at / size.y;
        float wide = size.x / size.y, edge = in.soft / size.y;
        // Low, high, or a van: how wide the cabin is, how it narrows, its corners, and how high its pane is.
        float4 cabin = in.seed < 1.0 ? float4(0.80, 0.16, 0.26, 0.34)
                     : in.seed < 2.0 ? float4(0.86, 0.10, 0.22, 0.33) : float4(0.95, 0.03, 0.12, 0.26);
        float cover[2];
        for (int i = 0; i < 2; i++) {
            float2 p = q + float2(0.0, 0.07 * float(i));
            float body = sdRoundBox(p - float2(0.0, -0.34), float2(wide, 0.50), 0.22);
            float above = wide * (cabin.x - cabin.y * saturate(p.y));
            float top = sdRoundBox(p - float2(0.0, 0.42), float2(above, 0.52), cabin.z);
            float2 wheel = float2(fabs(p.x) - wide * 0.74, p.y + 0.82);
            float tire = sdRoundBox(wheel, float2(0.16, 0.18), 0.05);
            cover[i] = smoothstep(edge, -edge, min(min(body, top), tire));
        }
        float2 pane = float2(wide * (cabin.x - 0.12 - cabin.y * saturate(q.y)), cabin.w);
        float glass = sdRoundBox(q - float2(0.0, 0.76 - cabin.w), pane, 0.14);
        float rim = saturate(cover[0] - cover[1]);
        float3 lamp = rainLampColor(u, f);
        float3 paint = float3(0.010, 0.012, 0.018) + lamp * (0.20 * rim + 0.014 * smoothstep(-0.4, 0.1, q.y));
        paint = mix(paint, rainSky(u, f).high * (0.07 + 0.20 * saturate(q.y)) + lamp * 0.05 * rim,
                    smoothstep(edge, -edge, glass));
        float there = cover[0] * in.sharp;
        return float4(paint * there, there);
    }
    if (kind == kRainKindPerson) {
        // From above one sees the umbrella and a coat, and of the head only the chin. Some are left-handed.
        float2 q = at / size.y * float2(in.seed < 0.5 ? -1.0 : 1.0, 1.0);
        float edge = in.soft / size.y;
        float2 p = q - float2(0.0, 0.34);
        float dome = max(length(p) - 0.58, 0.15 - p.y - 0.035 * cos(q.x * 17.0));
        float pace = sin(f.clock * 6.2832 * 1.5 + in.seed * 40.0);
        float2 c = q - float2(0.012 * pace, 0.0);
        float head = length((c - float2(0.0, 0.40)) * float2(1.05, 0.88)) - 0.105;
        // Broad at the shoulders, narrow at the waist, and wider again at the hem.
        float half_ = 0.150 + 0.17 * (c.y + 0.10) * (c.y + 0.10) + 0.03 * smoothstep(0.0, -0.5, c.y);
        float coat = rainJoin(head, sdRoundBox(c - float2(0.0, -0.12), float2(half_, 0.39), 0.11), 0.05);
        // One arm holds it up, and the other one swings.
        float2 hand = float2(0.13, 0.17), elbow = float2(0.24, -0.03);
        float arms = min(min(rainLimb(c, float2(0.14, 0.19), elbow, 0.052), rainLimb(c, elbow, hand, 0.042)),
                         rainLimb(c, float2(-0.15, 0.19), float2(-0.20 - 0.03 * pace, -0.26), 0.048));
        float legs = min(rainLimb(q, float2(0.06, -0.45), float2(0.06 + 0.10 * pace, -0.95), 0.045),
                         rainLimb(q, float2(-0.06, -0.45), float2(-0.06 - 0.10 * pace, -0.95), 0.045));
        float shaft = sdBox(q - float2(0.12, 0.40), float2(0.009, 0.28));
        float umbrella = smoothstep(edge, -edge, dome);
        float body = min(min(coat, arms), min(legs, shaft));
        float cover = max(umbrella, smoothstep(edge, -edge, body));
        float3 lamp = rainLampColor(u, f);
        // Cloth lets light through, and it is wet.
        float shine = smoothstep(-0.12, 0.0, dome) * smoothstep(0.25, 0.60, p.y);
        float ribs = 0.80 + 0.20 * cos(17.0 * asin(clamp(q.x / 0.58, -1.0, 1.0)));
        float3 cloth = in.color * (0.04 + 0.12 * saturate(1.6 * (p.y - 0.12))) * ribs + lamp * 0.18 * shine;
        float3 coated = float3(0.010, 0.011, 0.016) + lamp * 0.022 * smoothstep(-0.05, 0.0, body);
        float3 paint = mix(coated, cloth, umbrella);
        float there = cover * in.sharp;
        return float4(paint * there, there);
    }
    if (kind == kRainKindPost) {
        // In meters, with the road to the left of it. `seed` is its side of the street.
        float2 q = unit * float2(1.30 * in.seed, 3.90) + float2(6.45, 3.90);
        float edge = 3.90 * in.soft / size.y;
        float post = sdBox(q - float2(7.35, 3.75), float2(q.y < 1.1 ? 0.13 : 0.065, 3.75));
        float arm = sdBox(q - float2(6.6, 7.50 + 0.10 * (q.x - 5.9)), float2(0.80, 0.045));
        float head = sdRoundBox(q - float2(5.9, 7.62), float2(0.42, 0.10), 0.08);
        float there = smoothstep(edge, -edge, min(post, min(arm, head))) * in.sharp;
        float rim = smoothstep(7.36, 7.29, q.x) * smoothstep(8.0, 5.0, q.y);
        float3 paint = float3(0.006, 0.007, 0.011) + rainLampColor(u, f) * 0.028 * rim;
        return float4(paint * there, there);
    }
    float d = sdRoundBox(at, in.spread, min(in.circle, min(in.spread.x, in.spread.y)));
    float cover = smoothstep(in.soft, -in.soft, d);
    if (cover <= 0.0) { return 0.0; }
    // A lens leaves a little more light at the rim, and its barrel cuts off what comes in from the side.
    float round = 1.0 - in.sharp;
    // The larger the light itself is, the wider and weaker its rim, or there would be a line in the disk.
    float thin = 0.085 * in.circle + 1e-5, wide = thin + 0.75 * max(in.soft - 0.05 * in.circle, 0.0);
    float rim = exp(-pow((d + 0.10 * in.circle + in.soft) / wide, 2.0)) * thin / wide;
    float light = 1.0 + round * (0.42 * rim * smoothstep(3.0, 22.0, in.circle / view.pixel) - 0.10);
    float2 cut = at + 0.42 * in.circle * in.place;
    float open = smoothstep(0.06, -0.06, length(cut) / max(in.circle, 1e-5) - 1.10);
    light *= mix(1.0, open, round * step(in.size.x, in.circle));
    float3 color = in.color * mix(float3(1.0), float3(0.92, 0.97, 1.12), round * rim);

    float detail = 1.0;
    if (in.sharp > 0.0 && view.isSmall < 0.5) {
        // What is painted on it is as soft as the rest.
        float spread = max(0.7 * view.pixel, 0.7 * in.circle), edge = spread / size.x;
        if (kind == kRainKindWindow) {
            // A cross of wood, a lamp somewhere in the room, and a curtain in some.
            float2 bar = fabs(unit - float2(0.0, 0.28)) * size;
            float bars = smoothstep(0.045 * size.x - spread, 0.045 * size.x + spread, min(bar.x, bar.y));
            float curtain = in.seed < 0.45 ? smoothstep(0.30 - edge, 0.52 + edge, fabs(unit.x)) : 1.0;
            float2 lamp = unit - float2(1.2 * in.seed - 0.6, 0.35);
            detail = (0.25 + 0.75 * bars) * (0.42 + 0.58 * curtain)
                   * (0.45 + 0.95 * exp(-1.1 * dot(lamp, lamp)));
        } else if (kind == kRainKindShop) {
            detail = rainRoom(slope, in.seed, spread / f.lens) * smoothstep(1.0, 0.95, fabs(unit.x));
        } else if (kind == kRainKindSign) {
            float frame = fabs(sdRoundBox(at, size * 0.88, 0.16 * size.x)) / size.x;
            float glyphs = 0.74 * rainGlyphs(at, size * float2(0.74, 0.82), in.seed);
            detail = 0.07 + rainTube(min(frame, glyphs), 0.045, edge);
        } else if (kind == kRainKindBoard) {
            float high = spread / size.y;
            float glyphs = 0.7 * rainGlyphs(at.yx, size.yx * float2(0.62, 0.92), in.seed + 3.0);
            detail = 0.08 + rainTube(glyphs, 0.07, high);
        } else if (rainIsLamp(kind)) {
            detail = smoothstep(1.05 + edge, 0.80 - edge, length(unit));
        }
    }
    return float4(color * light * cover * mix(1.0, detail, in.sharp), 0.0);
}

// ---------------------------------------------------------------- What the wet road shows of them

struct RainMirrorOut {
    float4 position [[position]];
    float2 at;
    float2 slope;
    float2 size [[center_no_perspective]];
    float circle [[center_no_perspective]];
    float3 color [[center_no_perspective]];
    // Of the last two beats: how far their light has run down the road, and how strong it is.
    float4 run [[center_no_perspective]];
};

vertex RainMirrorOut rainMirrorVertex(uint vid [[vertex_id]], uint id [[instance_id]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      constant float* bands [[buffer(1)]],
                                      constant RainFrame& f [[buffer(3)]],
                                      constant RainView& view [[buffer(4)]],
                                      constant RainLight* lights [[buffer(5)]],
                                      constant float* quick [[buffer(7)]]) {
    RainLight light = lights[id];
    int kind = int(light.kind + 0.5);
    RainMirrorOut out;
    bool isDark = kind == kRainKindFar || kind == kRainKindCar || kind == kRainKindPerson
               || kind == kRainKindPost || kind == kRainKindBeam || kind == kRainKindAhead;
    if (isDark) {
        out.position = float4(0.0, 0.0, 0.0, -1.0);
        out.at = out.slope = out.size = 0.0;
        out.circle = 0.0;
        out.color = 0.0;
        out.run = 0.0;
        return out;
    }
    out.circle = rainCircle(u, view, light.depth);
    out.size = max(float2(light.size.x * 1.15 + 0.10 / light.depth, light.streak) * f.lens, view.pixel);
    float2 edge = float2(vid & 1 ? 1.0 : -1.0, vid & 2 ? 1.0 : -1.0);
    out.at = edge * (out.size + 1.3 * out.circle);
    float2 place = f.look + f.lens * float2(light.at.x, light.mirror) + out.at;
    out.slope = (place - f.look) / f.lens;
    out.position = float4(place * float2(2.0 / view.aspect, 2.0), 0.0, 1.0);
    float3 color = kind == kRainKindLamp ? rainLampColor(u, f) : rainLightColor(u, f, light, kind);
    float2 lit = light.size * f.lens;
    float share = lit.x * lit.y / ((out.size.x + out.circle) * (out.size.y + out.circle));
    float2 level = rainLevel(u, bands, quick, f, light, kind, view.blur);
    float mirrored = kind == kRainKindBulb ? 0.10 : 0.40, sharp = 1.0 - min(view.blur, 1.0);
    // The lamps themselves rest low when they are in focus. The road stays nearly as bright.
    level.x *= rainIsLamp(kind) ? mix(1.0, 0.70, sharp) / rainAtRest(kind, sharp) : 1.0;
    out.color = color * light.power * pow(min(share, 1.0), 0.74) * (level.x + level.y) * mirrored;
    float side = light.at.x < 0.0 ? -1.0 : 1.0;
    for (int i = 0; i < 2; i++) {
        float age = f.pulseAge[i] - 0.075 * max(log(light.depth / 14.0), 0.0);
        out.run[i] = 1.3 - 9.0 * age;
        float here = f.pulseSide[i] * side < -0.01 ? 0.12 : 1.0;
        out.run[i + 2] = f.pulseLight[i] * here * sharp * step(0.0, age);
    }
    return out;
}

fragment float4 rainMirrorFragment(RainMirrorOut in [[stage_in]],
                                   constant RainFrame& f [[buffer(3)]],
                                   constant RainView& view [[buffer(4)]],
                                   texture2d<float> street [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
    // Behind the end of the road there is nothing to mirror.
    if (in.slope.y > -0.004) { return 0.0; }
    float2 wide = in.size + in.circle;
    // Out of focus it is as wide as the circle, and as bright as that is high there.
    float x = fabs(in.at.x) / wide.x;
    float across = mix(smoothstep(1.0, 0.25, x), 1.1 * sqrt(max(1.0 - x * x, 0.0)),
                       saturate(1.4 * in.circle / wide.x));
    float down = in.at.y / wide.y;
    float along = smoothstep(1.0, 0.35, down) * smoothstep(-1.0, -0.45, down);
    float light = across * along;
    // The light of a beat runs along it, toward the eye.
    float2 off = (down - in.run.xy) * 1.7;
    light *= 1.0 + 4.0 * dot(in.run.zw, exp(-off * off));
    if (view.isSmall < 0.5 && view.blur < 0.9) {
        // How the road is made: puddles show a light whole, and asphalt tears it to pieces.
        float mirror = street.sample(smooth, rainStreetUV(in.slope)).a;
        float z = -kRainEye / in.slope.y;
        float2 road = float2(in.slope.x * z, z);
        float torn = vnoise(road * float2(5.0, 2.3) + float2(0.0, f.clock * 0.8)) * 0.65
                   + vnoise(road * float2(13.0, 5.1) - float2(0.0, f.clock * 1.1)) * 0.35;
        float sharp = mirror * mirror * (0.45 + 1.5 * smoothstep(0.30, 0.75, torn));
        light *= mix(sharp, 0.40, smoothstep(0.0, 0.9, view.blur));
    } else {
        light *= mix(0.62, 0.40, view.blur);
    }
    return float4(in.color * light, 0.0);
}

// ---------------------------------------------------------------- The glass

// How far the gust has got at a place: 0 before it comes, 1 behind it.
static float rainSwept(constant RainFrame& f, float2 at) {
    float ragged = 0.10 * (vnoise(at * 9.0) - 0.5) + 0.05 * (vnoise(at * 27.0) - 0.5);
    return smoothstep(0.05, -0.09, dot(at, f.gust.xy) - f.gust.z + ragged);
}

struct RainTrackOut {
    float4 position [[position]];
    float across;
    float fresh;
};

// A track as a strip of triangles along its points: x, y, half of the width, and how fresh it is.
vertex RainTrackOut rainTrackVertex(uint vid [[vertex_id]],
                                    constant RainView& view [[buffer(4)]],
                                    constant float4* points [[buffer(5)]],
                                    constant int& count [[buffer(6)]]) {
    int i = int(vid / 2);
    float4 at = points[i];
    float2 way = points[min(i + 1, count - 1)].xy - points[max(i - 1, 0)].xy;
    way = length(way) > 1e-5 ? normalize(way) : float2(0.0, -1.0);
    RainTrackOut out;
    out.across = vid & 1 ? 1.0 : -1.0;
    float wide = max(at.z, 1.2 * view.pixel);
    float2 place = at.xy + float2(-way.y, way.x) * out.across * wide * 1.25;
    out.position = float4(place * float2(2.0 / view.aspect, 2.0), 0.0, 1.0);
    // It begins and ends round.
    out.fresh = at.w * smoothstep(-0.5, 2.0, float(i));
    return out;
}

fragment float4 rainTrackFragment(RainTrackOut in [[stage_in]]) {
    return float4(in.fresh * smoothstep(1.0, 0.62, fabs(in.across)), 0.0, 0.0, 0.0);
}

struct RainDropOut {
    float4 position [[position]];
    float2 at;                    // in radii
    float seed [[center_no_perspective]];
    float stretch [[center_no_perspective]];
    float radius [[center_no_perspective]];
};

vertex RainDropOut rainDropVertex(uint vid [[vertex_id]], uint id [[instance_id]],
                                  constant RainView& view [[buffer(4)]],
                                  constant RainDrop* drops [[buffer(5)]]) {
    RainDrop drop = drops[id];
    float2 edge = float2(vid & 1 ? 1.0 : -1.0, vid & 2 ? 1.0 : -1.0);
    // The tail end reaches further.
    float2 at = edge * kRainBump * 1.12;
    at.y *= vid & 2 ? 1.0 + drop.stretch : 1.0;
    RainDropOut out;
    out.at = at;
    out.seed = drop.seed;
    out.stretch = drop.stretch;
    out.radius = drop.radius;
    float2 up = drop.tail, right = float2(up.y, -up.x);
    float2 place = drop.at + (right * at.x + up * at.y) * drop.radius;
    out.position = float4(place * float2(2.0 / view.aspect, 2.0), 0.0, 1.0);
    if (drop.radius < 0.6 * view.pixel) { out.position = float4(0.0, 0.0, 0.0, -1.0); }
    return out;
}

// Where a drop lies, with a margin, in the other half of the same texture. No bead grows there.
fragment float4 rainUnderFragment(RainDropOut in [[stage_in]]) {
    float2 q = in.at * float2(1.0, in.at.y > 0.0 ? 1.0 / (1.0 + in.stretch) : 1.0);
    return float4(0.0, smoothstep(1.45, 1.25, length(q)), 0.0, 0.0);
}

// The small beads all over the glass, which nobody keeps a list of. Each has its own place and its own time:
// it grows, sits there, and is gone. Where something has wiped the glass lately it isn't there.
vertex RainDropOut rainBeadVertex(uint vid [[vertex_id]], uint id [[instance_id]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant RainFrame& f [[buffer(3)]],
                                  constant RainView& view [[buffer(4)]],
                                  constant float4& grid [[buffer(5)]],
                                  texture2d<float> wiped [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    int2 count = int2(grid.xy);
    int2 cell = int2(int(id) % count.x, int(id) / count.x) - count / 2;
    float2 middle = float2(cell) * grid.z;
    // The gust takes the old ones along, and the next that come are others.
    float swept = rainSwept(f, middle);
    float many = swept < 0.5 ? mix(f.beadsBefore, 0.0, 2.0 * swept) : mix(0.0, f.beads, 2.0 * swept - 1.0);
    uint night = uint(f.gusts) - (swept < 0.5 && f.gusts > 0.5 ? 1u : 0u);
    uint n = scramble(uint(cell.x) * 1597334677u ^ uint(cell.y) * 3812015801u);
    // From 14 to 30 seconds each, a whole number of times in the circle of the clock. Then another one grows
    // somewhere near.
    float laps = 34.0 + floor(39.0 * scatter(n));
    float time = f.clock * laps / 1024.0 + scatter(n + 1u);
    float turn = fract(time);
    n = scramble(n ^ (uint(time) % uint(laps) * 6151u + night * 24593u));
    float a = scatter(n + 2u), b = scatter(n + 3u), c = scatter(n + 4u), e = scatter(n + 5u);
    float2 at = middle + 1.1 * grid.z * (float2(b, c) - 0.5);
    float2 uv = float2(at.x / view.aspect + 0.5, 0.5 - at.y);
    float2 taken = wiped.sample(smooth, uv, level(0.0)).xy;
    float fresh = max(taken.x, taken.y);
    // Fewer over the dark sky, where nothing lights them.
    many *= min(0.36 + 0.44 * u.p[kRainRain], 1.0) * (1.0 - 0.5 * smoothstep(0.02, 0.38, at.y));
    // Most are tiny. They come in patches, as on every window that somebody has touched.
    float size = e * e * e * e;
    float2 aside = 40.0 * float2(scatter(night + 91u), scatter(night + 191u));
    float patch = 0.65 * vnoise(at * 3.1 / f.grain + aside) + 0.35 * vnoise(at * 9.0 / f.grain + aside.yx);
    float radius = grid.w * (0.30 + 0.25 * e + 1.35 * size);
    radius *= smoothstep(0.0, 0.35, turn) * smoothstep(1.0, 0.96, turn);
    radius *= smoothstep(0.45, 0.12, fresh) * smoothstep(0.9 * c, 0.9 * c + 0.1, many);
    radius *= smoothstep(-0.06, 0.06, patch + 0.55 * size - mix(0.28, 0.76, a));
    float2 edge = float2(vid & 1 ? 1.0 : -1.0, vid & 2 ? 1.0 : -1.0);
    RainDropOut out;
    out.at = edge * kRainBump * 1.12;
    out.seed = c;
    out.stretch = 0.0;
    out.radius = radius;
    float2 place = at + out.at * radius;
    out.position = float4(place * float2(2.0 / view.aspect, 2.0), 0.0, 1.0);
    if (radius < 0.75 * view.pixel) { out.position = float4(0.0, 0.0, 0.0, -1.0); }
    return out;
}

// One bump of the height, and the same times the radius of its drop: how large the drop is that somebody
// looks at is the second for the first. The edge of a drop on its own is where the height is at `kRainEdge`.
// Where two of them touch, what is missing from 1 is multiplied: a neck between them, and no crease.
fragment float4 rainDropFragment(RainDropOut in [[stage_in]], constant RainFrame& f [[buffer(3)]]) {
    float2 q = in.at;
    // Drawn out at the tail, which is narrower.
    if (q.y > 0.0) {
        q.y /= 1.0 + in.stretch;
        q.x *= 1.0 + 0.55 * in.stretch * smoothstep(0.0, 1.3, q.y);
    }
    float a = in.seed * 6.2832, b = in.seed * 41.0;
    float r2 = dot(q, q) + 1e-5;
    // No two are the same. The small ones are round, because nothing pulls at them.
    float two = (q.x * q.x - q.y * q.y) / r2, twice = 2.0 * q.x * q.y / r2;
    float three = q.x * (q.x * q.x - 3.0 * q.y * q.y) / (r2 * sqrt(r2));
    float large = smoothstep(0.006, 0.020, in.radius / f.scale);
    q *= 1.0 + large * (0.10 * (two * cos(a) + twice * sin(a)) + 0.05 * three * cos(b));
    float x = min(dot(q, q) / (kRainBump * kRainBump), 1.0);
    float height = (1.0 - x) * (1.0 - x);
    return float4(height, height * in.radius, 0.0, height);
}

// Half as large. In the middle of four texels a linear sample is their average.
fragment float4 rainCopyFragment(FSQuadOut in [[stage_in]], texture2d<float> scene [[texture(0)]]) {
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    return float4(min(scene.sample(smooth, float2(in.uv.x, 1.0 - in.uv.y)).rgb, 24.0), 1.0);
}

// One of the softer copies of the street. Between its texels it is a cubic B-spline (after C. Sigg and M.
// Hadwiger), because the smallest are only a few texels wide. A whole level, never one in between: that has
// no texels that this could go by, and shows them as a grid.
static float3 rainSoft(texture2d<float> soft, float2 uv, uint lod) {
    constexpr sampler smooth(filter::linear, mip_filter::nearest, address::clamp_to_edge);
    float2 size = float2(soft.get_width(lod), soft.get_height(lod));
    float2 at = uv * size - 0.5, i = floor(at), t = at - i;
    float2 w0 = (1.0 - t) * (1.0 - t) * (1.0 - t) / 6.0, w1 = (4.0 - 6.0 * t * t + 3.0 * t * t * t) / 6.0;
    float2 w3 = t * t * t / 6.0, w2 = 1.0 - w0 - w1 - w3;
    float2 g0 = w0 + w1, g1 = w2 + w3;
    float2 h0 = (i - 0.5 + w1 / g0) / size, h1 = (i + 1.5 + w3 / g1) / size;
    return g0.y * (g0.x * soft.sample(smooth, float2(h0.x, h0.y), level(float(lod))).rgb
                 + g1.x * soft.sample(smooth, float2(h1.x, h0.y), level(float(lod))).rgb)
         + g1.y * (g0.x * soft.sample(smooth, float2(h0.x, h1.y), level(float(lod))).rgb
                 + g1.x * soft.sample(smooth, float2(h1.x, h1.y), level(float(lod))).rgb);
}

// The level of `soft` that is about 38 pixels high, whatever the size of the canvas. The mist is as thick on
// a large one, and by a fixed level its lights would keep their edges there.
static uint rainSoftest(texture2d<float> soft) {
    return min(uint(max(rint(log2(float(soft.get_height()) / 37.5)), 0.0)), soft.get_num_mip_levels() - 1);
}

// The mist where nothing has wiped it, in a small texture, because all of it is soft: the light in it, and in
// the alpha how thick it is.
fragment float4 rainVeilFragment(FSQuadOut in [[stage_in]],
                                 constant VizUniforms& u [[buffer(0)]],
                                 constant RainFrame& f [[buffer(3)]],
                                 constant RainView& view [[buffer(4)]],
                                 texture2d<float> soft [[texture(0)]]) {
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 at = (in.uv - 0.5) * float2(view.aspect, 1.0);
    float mist = mix(f.mistBefore, f.mist, rainSwept(f, at));
    uint lod = rainSoftest(soft);
    float3 light = mix(rainSoft(soft, uv, lod),
                       rainSoft(soft, uv, min(lod + 2, soft.get_num_mip_levels() - 1)), 0.70 * mist);
    // In patches, and where it is thin the lights still have their rims.
    float patch = fbm(at * 2.3 + 4.0);
    float low = 0.35 * smoothstep(0.1, -0.5, at.y);
    return float4(light, saturate(mist * (0.35 + low) + 1.5 * mist * smoothstep(0.30, 0.68, patch)));
}

// Goes over the street: what it returns is added, and its alpha is how much of the street it takes away.
fragment float4 rainGlassFragment(FSQuadOut in [[stage_in]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant float* bands [[buffer(1)]],
                                  constant RainFrame& f [[buffer(3)]],
                                  constant RainView& view [[buffer(4)]],
                                  texture2d<float> water [[texture(0)]],
                                  texture2d<float> wiped [[texture(1)]],
                                  texture2d<float> soft [[texture(2)]],
                                  texture2d<float> little [[texture(3)]],
                                  texture2d<float> veiled [[texture(4)]]) {
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
    constexpr sampler mirror(filter::linear, mip_filter::linear, address::mirrored_repeat);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 at = (in.uv - 0.5) * float2(view.aspect, 1.0);

    // Mist. It creeps back in from the sides of a track, and not evenly.
    float4 veil = veiled.sample(smooth, uv);
    float fresh = wiped.sample(smooth, uv).x * (0.72 + 0.56 * vnoise(at * 46.0 / f.grain));
    float mist = veil.a * (1.0 - smoothstep(0.05, 0.55, fresh));
    float grain = vnoise(at * 420.0 / f.grain) * 0.5 + vnoise(at * 190.0 / f.grain) * 0.5;
    veil.rgb = veil.rgb * (0.93 + 0.14 * grain) + float3(0.0010, 0.0013, 0.0020);
    float4 out = float4(veil.rgb * mist, mist);

    // Water.
    float2 texel = 1.0 / float2(water.get_width(), water.get_height());
    float2 a = water.sample(smooth, uv + texel * float2(-0.75, 0.0)).xy;
    float2 b = water.sample(smooth, uv + texel * float2(0.75, 0.0)).xy;
    float2 c = water.sample(smooth, uv + texel * float2(0.0, 0.75)).xy;
    float2 d = water.sample(smooth, uv + texel * float2(0.0, -0.75)).xy;
    float sum = 0.25 * (a.x + b.x + c.x + d.x);
    // Up the slope, per pixel of the canvas.
    float2 slope = float2(b.x - a.x, d.x - c.x) / (1.5 * texel * float2(view.aspect, 1.0)) * view.pixel;
    float steep = length(slope) + 1e-6;
    float2 way = -slope / steep;
    float radius = 0.25 * (a.y + b.y + c.y + d.y) / max(sum, 1e-3);
    // The steeper the water, the further it bends the light. So a drop shows all of the street, upside down.
    // In a drop on its own `tilt` goes from 0 in the middle to 1 at the edge, and where several have run
    // together it still has no edges. Next to a large one the radius of a small one comes out too large.
    float tilt = min(0.4225 * steep * radius / (view.pixel * sqrt(max(sum, 1e-3))), 1.0);
    tilt /= sqrt(1.0 + 0.4 * tilt * tilt);
    float bend = 0.32 * tilt + 0.80 * tilt * tilt * tilt;
    float2 seen = at * float2(0.85, 0.75) - way * bend * float2(1.25, 1.0);
    float2 place = float2(seen.x / view.aspect + 0.5, 0.5 - seen.y);
    // In a neck between two drops the next pixel can show another end of the street. This has to come before
    // anything returns, or there is no next pixel.
    float2 apart = fwidth(place) * float2(little.get_width(), little.get_height());
    if (sum < 0.004) { return out; }
    float cover = saturate((sum - kRainEdge) / steep + 0.5);
    // A dark line around every drop, and the light that it keeps from the mist.
    float ring = smoothstep(0.02, kRainEdge, sum) * (1.0 - cover);
    out.rgb *= 1.0 - 0.45 * ring;
    out.a = mix(out.a, 1.0, 0.30 * ring);

    if (cover > 0.0) {
        // How far out in its drop this place is, 0 in the middle and 1 at the edge.
        float x = 1.0 - sqrt(min(sum, 1.0));
        float s = sqrt(saturate(x * kRainBump * kRainBump));
        // How much of the street fits into a pixel.
        float texels = 1.4 * view.pixel / radius * (0.32 + 2.0 * tilt * tilt) * float(little.get_height());
        float lod = log2(max(max(texels, 0.7 * max(apart.x, apart.y)), 1.0));
        float3 street = little.sample(mirror, place, level(clamp(lod, 0.0, 6.0))).rgb;
        float edge = smoothstep(1.02, 0.70, s);
        float3 lens = street * 1.7 * (0.10 + 0.90 * edge);
        // What is right behind it, bent around the lower side.
        float2 aside = float2(-way.x / view.aspect, way.y) * 0.05 * s;
        float3 behind = soft.sample(mirror, uv + aside, level(float(rainSoftest(soft)))).rgb;
        lens += behind * (0.10 + 0.55 * smoothstep(0.25, 0.85, s) * saturate(-way.y * 0.8 + 0.2) * edge);
        // The drops sparkle with the treble, each part of the window with a few bands of its own.
        float sparkle = rainHeard(u, bands, 0.72 + 0.27 * vnoise(at * 6.0 + 17.0));
        lens *= 0.76 + 0.52 * sparkle;
        // A glint of the room behind the eye.
        float glint = saturate(dot(way * tilt, normalize(float2(-0.5, 0.85))) - 0.42);
        lens += veil.rgb * (0.9 + 2.2 * sparkle) * glint * glint * edge;
        out = mix(out, float4(lens, 1.0), cover);
    }
    return out;
}
