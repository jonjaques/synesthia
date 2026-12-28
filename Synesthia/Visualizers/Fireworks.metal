// Fireworks: shells that open on the beat over a city by the water, and everything that they light.
//
// FireworkShow.swift says which shells there are. Nothing here has a memory: where a star is, how bright it
// burns and how its smoke has spread follow from how long ago its shell opened. So every moment can be drawn
// by itself, at any size and any frame rate.
//
// Before the first frame, and when the window or City changes:
//
//  1. fireworksNoiseKernel: a tile of noise, for the smoke and the waves.
//  2. fireworksCityFragment: the skyline with its windows, a texel to a pixel.
//
// And in every frame:
//
//  3. fireworksPuffFragment: how much smoke is where, at a quarter of the size.
//  4. fireworksAirFragment: the sky and the smoke in it, lit by the brightest shells, at the same size, and
//     how much of that light falls on the city.
//  5. The scene above the horizon: that sky with its stars, the city in front of it, and then all that burns,
//     added on top. A star is a strip of triangles along the way it has come.
//  6. fireworksMirrorFragment: all of that at half the size, for the water. fireworksQuarterFragment makes that
//     a quarter as large, and then once more.
//  7. fireworksWaterFragment: the scene below the horizon. Every wave shows another piece of 6.
//  8. HDRFinish: glow, film curve, canvas.
//
// Lengths are in heights of the picture, x is 0 in the middle, and y is 0 on the horizon.

#include "Shared.h"

// Mirrored by FireworkShow.Air, which says what is in it.
struct FireworksAir {
    float clock, drift, wind;
    float dark, glow, chop, hat;
    float dusk, night, haze;
    float fit, lights;
    float now, beatsPerSecond;
    float smoke;
};

// Mirrored by FireworksVisualizer.Frame.
struct FireworksFrame {
    float4 zenith, horizon;  // of the sky
    float4 lamp, cool;       // the windows of the city, and a few of them
    float4 spark;            // gold, of all that is only charcoal
    float4 first, second;    // the colors that most of the shells have at the moment
    FireworksAir air;
    float room;              // to a multiple of 16 bytes
};
static_assert(sizeof(FireworksFrame) == 176, "FireworksFrame must stay like FireworksVisualizer.Frame");

// Mirrored by FireworksVisualizer.Shell.
struct FireworksShell {
    float2 at;       // where it has opened, or where its rocket is going to
    float2 from;     // where that left the water
    float age;       // since it opened, or -1 on the way up and -2 if it has to wait there for the Drop
    float rise;      // the way up, 0 to 1 …
    float pace;      // … and how much of it goes by in a second
    float seed;
    float size, kind, life, stars;
    float burst;     // how hot its first moment is, 0 to 1 …
    float swell;     // … and if it isn't, how much of its light it has by now
    float flare;     // how much it burns as one that hangs there, 0 to 1
    float4 first;    // its color, and how much it crackles
    float4 second;   // the color it burns out in, and its light
};
static_assert(sizeof(FireworksShell) == 96, "FireworksShell must stay like FireworksVisualizer.Shell");

// Mirrored by FireworksVisualizer.Puff.
struct FireworksPuff {
    float2 at;
    float2 foot;     // of a column, or `at`
    float size;
    float amount;    // that can still be seen
    float seed, age;
};
static_assert(sizeof(FireworksPuff) == 32, "FireworksPuff must stay like FireworksVisualizer.Puff");

// Mirrored by FireworksVisualizer.Light.
struct FireworksLight {
    float4 color;    // times its strength
    float2 at;
    float reach;
    float room;
};
static_assert(sizeof(FireworksLight) == 32, "FireworksLight must stay like FireworksVisualizer.Light");

// Mirrored by FireworksVisualizer.Fountain.
struct FireworksFountain {
    float x, high, band, seed;
};
static_assert(sizeof(FireworksFountain) == 16,
              "FireworksFountain must stay like FireworksVisualizer.Fountain");

// The kinds, as FireworkShow.Kind counts them.
constant int kPeony = 0;
constant int kChrysanthemum = 1;
constant int kRing = 2;
constant int kCrossette = 3;
constant int kCrackle = 4;
constant int kPalm = 5;
constant int kWillow = 6;
constant int kMine = 7;

constant float kFireworksHorizon = 0.27;  // from the bottom of the picture
constant float kFireworksCity = 0.36;     // how high the city can get
constant float kTurn = 6.2831853;

// How far the waves have to throw the picture, in pixels, for one pixel more of blur. By eye.
constant float kFireworksThrown = 40.0;
constexpr sampler smooth(filter::linear, address::clamp_to_edge);
constexpr sampler tiled(filter::linear, mip_filter::linear, address::repeat);
constexpr sampler tiledFar(filter::linear, mip_filter::linear, max_anisotropy(4), address::repeat);

// ---- The way from the scene to the picture and back

static float4 fireworksProject(constant VizUniforms& u, float2 p) {
    float x = p.x * 2.0 * u.resolution.y / u.resolution.x, y = (p.y + kFireworksHorizon) * 2.0 - 1.0;
    return float4(x, y, 0.0, 1.0);
}

// `uv` is from the top left, as textures have it.
static float2 fireworksPlace(constant VizUniforms& u, float2 uv) {
    return float2((uv.x - 0.5) * u.resolution.x / u.resolution.y, 1.0 - uv.y - kFireworksHorizon);
}
static float2 fireworksTexture(constant VizUniforms& u, float2 p) {
    return float2(p.x * u.resolution.y / u.resolution.x + 0.5, 1.0 - p.y - kFireworksHorizon);
}

struct FireworksQuad {
    float4 position [[position]];
    float2 place;
};

// What lies between two heights over the whole width: the sky, the city or the water.
vertex FireworksQuad fireworksBandVertex(uint vid [[vertex_id]],
                                         constant VizUniforms& u [[buffer(0)]],
                                         constant float2& heights [[buffer(4)]]) {
    float wide = 0.5 * u.resolution.x / u.resolution.y;
    FireworksQuad out;
    out.place = float2(vid & 1 ? wide : -wide, vid & 2 ? heights.y : heights.x);
    out.position = fireworksProject(u, out.place);
    return out;
}

// ---- A tile of noise

// Gradient noise that repeats after `period` cells (K. Perlin, 2002), about -0.7 to 0.7.
static float fireworksNoise(float2 p, int period, int seed) {
    int2 i = int2(floor(p));
    float2 f = p - floor(p);
    float corner[4];
    for (int k = 0; k < 4; k++) {
        int2 o = int2(k & 1, k >> 1);
        int2 c = (i + o) % period;
        float a = kTurn * scatter(c + int2(seed * 131, seed * 57));
        corner[k] = dot(float2(cos(a), sin(a)), f - float2(o));
    }
    float2 s = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    return mix(mix(corner[0], corner[1], s.x), mix(corner[2], corner[3], s.x), s.y);
}

static float fireworksClouds(float2 uv, int cells, int seed) {
    float sum = 0.0, share = 0.5;
    for (int i = 0; i < 6; i++) {
        sum += share * fireworksNoise(uv * float(cells), cells, seed + i);
        cells *= 2;
        share *= 0.52;
    }
    return sum;
}

// Two kinds of clouds, and how steep a rough sea is in both directions.
kernel void fireworksNoiseKernel(texture2d<float, access::write> clouds [[texture(0)]],
                                 texture2d<float, access::write> waves [[texture(1)]],
                                 uint2 at [[thread_position_in_grid]]) {
    float size = float(clouds.get_width());
    float2 uv = (float2(at) + 0.5) / size;
    float a = fireworksClouds(uv, 4, 3), b = fireworksClouds(uv, 4, 17);
    float e = 1.0 / size;
    float2 slope;
    slope.x = fireworksClouds(uv + float2(e, 0.0), 6, 31) - fireworksClouds(uv - float2(e, 0.0), 6, 31);
    slope.y = fireworksClouds(uv + float2(0.0, e), 6, 31) - fireworksClouds(uv - float2(0.0, e), 6, 31);
    clouds.write(float4(saturate(0.5 + a * 1.15), saturate(0.5 + b * 1.15), 0.0, 0.0), at);
    waves.write(float4(clamp(slope * 0.5 / (e * 24.0), -1.0, 1.0), 0.0, 0.0), at);
}

// ---- The city

// How much of a pixel lies inside an edge that is `d` away.
static float covered(float d, float pixel) { return saturate(d / pixel + 0.5); }

// How high the buildings are at a place: the towers of downtown left of the middle, a second group right of
// it, and low houses toward the bridge.
static float fireworksSkyline(float x) {
    float left = (x + 0.36) / 0.17, right = (x - 0.10) / 0.09;
    float towers = 0.120 * exp(-left * left) + 0.062 * exp(-right * right);
    // Outside of what a usual window shows there are more of them.
    float beyond = abs(x + 0.1) - 1.35;
    return 0.026 + towers + 0.075 * exp(-beyond * beyond / 0.03) - 0.012 * smoothstep(0.24, 0.36, x);
}

struct FireworksHouse {
    float wall;      // how much of the pixel it covers
    float light;     // of a window
    float order;     // when that is switched on, 0 first
    float name;      // of the building
    float shine;     // how much of the light of the sky its wall gives back
};

// Something dark in front of what is there already.
static void fireworksCover(thread FireworksHouse& city, float wall, float shine) {
    city.wall = max(city.wall, wall);
    city.light *= 1.0 - wall;
    city.shine = mix(city.shine, shine, wall);
}

// A lamp that is always on. `order` close to 0 stands for that.
static void fireworksLamp(thread FireworksHouse& city, float2 off, float radius, float pixel, float strong) {
    float lamp = covered(max(radius, 0.6 * pixel) - length(off), pixel);
    lamp *= min(1.0, 2.0 * radius / pixel) * strong;
    if (lamp <= city.light) return;
    city.wall = max(city.wall, lamp);
    (city.light = lamp, city.order = 0.0);
}

// One building over whatever is there already. `row` is 0 for the farthest.
static void fireworksBuild(thread FireworksHouse& city, float2 p, float pixel, int id, float middle,
                           float half_, float top, float row) {
    float x = p.x - middle;
    if (abs(x) > half_ + 0.004 + pixel || p.y > top * 1.5 + 0.01) return;
    int2 key = int2(id, 77);
    float style = scatter(key), detail = scatter(key + int2(0, 5));
    bool isTower = top > 0.070;
    float body = covered(half_ - abs(x), pixel) * covered(top - p.y, pixel), wall = body;
    if (style < 0.34) {
        // Two steps back.
        wall = max(wall, covered(0.68 * half_ - abs(x), pixel) * covered(1.07 * top - p.y, pixel));
        wall = max(wall, covered(0.34 * half_ - abs(x), pixel) * covered(1.12 * top - p.y, pixel));
    } else if (style < 0.46 && isTower) {
        // A steep roof with a point.
        float roof = top + 2.4 * (half_ - abs(x)) - p.y;
        wall = max(wall, covered(half_ - abs(x), pixel) * covered(roof * 0.38, pixel));
    } else if (style < 0.60) {
        // A slanted one.
        float roof = top + 0.35 * (detail > 0.5 ? x : -x) - p.y;
        wall = covered(half_ - abs(x), pixel) * covered(roof, pixel);
    } else {
        // Whatever stands on roofs.
        float hut = (detail - 0.5) * half_;
        wall = max(wall, covered(0.22 * half_ - abs(x - hut), pixel) * covered(top + 0.0035 - p.y, pixel));
    }
    bool hasMast = isTower && style < 0.52 && detail > 0.35;
    if (hasMast) {
        float thin = max(0.0008, 0.5 * pixel), tip = 1.12 * top + 0.028;
        float mast = covered(thin - abs(x), pixel) * covered(tip - p.y, pixel);
        wall = max(wall, mast * min(1.0, 0.0016 / (2.0 * thin)));
    }
    if (wall <= 0.0) return;

    // It has two sides, and one of them is turned toward the show in the middle.
    float corner = (0.35 + 0.3 * detail) * half_ * (middle < 0.0 ? 1.0 : -1.0);
    float side = (x > corner) == (middle < 0.0) ? 0.75 : 0.36;
    fireworksCover(city, wall, side * (0.75 + 0.25 * scatter(key + int2(0, 23))) + 0.14 * (1.0 - row));

    // Its windows. In a small window of the app they are finer than a pixel, and then this is their average.
    float2 cell = float2(0.0027, 0.0043)
        + float2(0.0012, 0.0014) * float2(scatter(key + int2(0, 9)), scatter(key + int2(0, 11)));
    float2 q = float2(x + half_ - 0.0010, p.y - 0.003) / cell;
    int2 window = int2(floor(q));
    float2 in = (fract(q) - 0.5) * cell;
    float2 size = 0.5 * cell * float2(detail > 0.7 ? 1.02 : 0.58, 0.52);
    float pane = covered(size.x - abs(in.x), pixel) * covered(size.y - abs(in.y), pixel);
    bool isInside = all(q > 0.0) && float(window.x + 1) * cell.x < 2.0 * half_ - 0.0010 && p.y < top - 0.0035;
    // Offices are switched on floor by floor, and homes one by one.
    float one = scatter(int2(id * 64 + window.x, window.y)), floor_ = scatter(int2(id, 1000 + window.y));
    float order = detail > 0.62 ? mix(one, floor_, 0.75) : one;
    float strong = scatter(int2(window.y * 64 + window.x, id));
    if (isInside && wall > 0.5) {
        city.light = pane * body * (0.16 + 0.60 * strong * strong) * (0.62 + 0.38 * row);
        city.order = 0.04 + 0.96 * order;
    }
    if (wall > 0.5) city.name = scatter(key + int2(0, 21));
    // Two or three of the towers are lit from below their roofs. With a bright edge on every one of them the
    // city was a chart.
    float crown = isTower && detail < 0.08 ? 0.50 * exp(-max(top - p.y, 0.0) / 0.0045) : 0.0;
    if (body > 0.5 && crown > 0.05) (city.light = max(crown, 0.6 * city.light), city.order = 0.0);
    if (hasMast) fireworksLamp(city, float2(x, p.y - 1.12 * top - 0.028), 0.0011, pixel, 1.0);
}

// A bridge from the houses to the right, with lamps along its cables.
static void fireworksBridge(thread FireworksHouse& city, float2 p, float pixel, float grown) {
    const float first = 0.440, last = 0.735, deck = 0.0215, high = 0.108;
    if (p.x < 0.25 || grown < 0.05) return;
    float y = p.y / grown;
    float thin = max(0.0007, 0.5 * pixel);
    // Between the towers the cable hangs, and outside of them it runs down to the road.
    float middle = 0.5 * (first + last), half_ = 0.5 * (last - first);
    float along = (p.x - middle) / half_;
    float outside = 1.0 - (abs(along) - 1.0) * half_ / 0.17;
    float cable = abs(along) < 1.0 ? mix(deck + 0.006, high, along * along)
                                   : mix(deck, high, outside * outside);
    bool isHung = abs(along) < 1.0 || outside > 0.0;
    float steel = covered(0.0016 - abs(y - deck), pixel);
    float legs = min(abs(p.x - first), abs(p.x - last));
    steel = max(steel, covered(0.0034 - 0.010 * y - legs, pixel) * covered(high + 0.004 - y, pixel));
    if (isHung) {
        float slope = abs(along) < 1.0 ? 2.0 * along * (high - deck) / half_ : 1.1 * outside;
        float off = abs(y - cable) / sqrt(1.0 + slope * slope);
        steel = max(steel, covered(thin - off, pixel) * min(1.0, 0.0014 / (2.0 * thin)));
        float hanger = abs(fract(p.x / 0.0118) - 0.5) * 0.0118;
        steel = max(steel, 0.42 * covered(thin - hanger, pixel) * step(deck, y) * step(y, cable));
    }
    fireworksCover(city, steel, 0.8);
    float2 lamp = float2((fract(p.x / 0.0118) - 0.5) * 0.0118, y - cable);
    if (isHung) fireworksLamp(city, lamp, 0.00075, pixel, 0.62);
    fireworksLamp(city, float2((fract(p.x / 0.0236) - 0.5) * 0.0236, y - deck - 0.004), 0.0009, pixel, 0.85);
    fireworksLamp(city, float2(legs, y - high - 0.006), 0.0013, pixel, 1.0);
    if (city.order == 0.0) city.name = 0.5;
}

struct FireworksCityOut {
    float4 near [[color(0)]];  // wall, light, order and name, as in FireworksHouse
    float4 far [[color(1)]];   // the hills and houses behind, and `shine`
};

fragment FireworksCityOut fireworksCityFragment(FSQuadOut in [[stage_in]],
                                                constant VizUniforms& u [[buffer(0)]],
                                                constant FireworksFrame& f [[buffer(3)]],
                                                constant float2& size [[buffer(4)]]) {
    // The texture stands on the horizon, and a texel of it is a pixel of the picture. In a narrow window
    // everything is smaller.
    float pixel = 1.0 / u.resolution.y / f.air.fit;
    float2 p = float2((in.uv.x - 0.5) * u.resolution.x, in.uv.y * size.y) * pixel;
    float grown = size.x;

    FireworksHouse city = {0.0, 0.0, 1.0, 0.0, 0.0};
    const float widths[3] = {0.046, 0.033, 0.024}, heights[3] = {1.0, 0.74, 0.42};
    for (int row = 0; row < 3; row++) {
        float wide = widths[row];
        int first = int(floor(p.x / wide + 0.37 * float(row)));
        for (int k = -1; k <= 1; k++) {
            int id = (first + k) * 3 + row + 3000;
            float off = 0.5 + 0.45 * (scatter(int2(id, 1)) - 0.5) - 0.37 * float(row);
            float middle = (float(first + k) + off) * wide;
            float half_ = wide * (0.22 + 0.26 * scatter(int2(id, 2)));
            // Few of them are really high.
            float one = scatter(int2(id, 3));
            float tall = fireworksSkyline(middle) * heights[row] * grown;
            tall *= 0.42 + 0.35 * one + 0.48 * one * one * one;
            fireworksBuild(city, p, pixel, id, middle, half_, tall, 0.5 * float(row));
        }
        if (row == 1) fireworksBridge(city, p, pixel, grown);
    }

    // The quay in front of it all, with a lamp every few steps.
    fireworksCover(city, covered(0.0042 - p.y, pixel), 0.25);
    if (grown > 0.02) {
        fireworksLamp(city, float2((fract(p.x / 0.027) - 0.5) * 0.027, p.y - 0.0072), 0.0011, pixel, 1.0);
    }

    // Hills behind it, and a row of towers in the haze.
    float hill = 0.026 + 0.026 * sin(p.x * 3.1 + 0.8) + 0.014 * sin(p.x * 7.3 + 2.0) + 0.006 * sin(p.x * 17.0)
        + 0.002 * sin(p.x * 53.0);
    float back = 0.0;
    for (int k = -1; k <= 1; k++) {
        int id = int(floor(p.x / 0.024)) + k + 9000;
        float middle = (float(id - 9000) + 0.5 + 0.5 * (scatter(int2(id, 1)) - 0.5)) * 0.024;
        float one = scatter(int2(id, 3));
        float tall = (0.52 * fireworksSkyline(middle * 0.72 - 0.05) + 0.006) * (0.5 + 0.7 * one) * grown;
        float off = abs(p.x - middle), half_ = 0.024 * (0.16 + 0.20 * scatter(int2(id, 2)));
        float style = scatter(int2(id, 4));
        // With roofs, as the ones in front, and only half there.
        float roof = style < 0.40 ? 0.0 : style < 0.65 ? 1.9 * (half_ - off) : 0.4 * (half_ + p.x - middle);
        float top = (tall + roof - p.y) * (roof > 0.0 ? 0.6 : 1.0);
        float tower = covered(half_ - off, pixel) * covered(top, pixel);
        if (style < 0.40) {
            tower = max(tower, covered(0.62 * half_ - off, pixel) * covered(1.10 * tall - p.y, pixel));
            tower = max(tower, covered(0.26 * half_ - off, pixel) * covered(1.20 * tall - p.y, pixel));
        }
        back = max(back, 0.55 * tower);
    }
    back = max(back, covered(hill - p.y, pixel));
    return {float4(city.wall, city.light, city.order, city.name), float4(back, city.shine, 0.0, 0.0)};
}

// ---- Smoke

struct FireworksPuffOut {
    float4 position [[position]];
    float2 q;                 // in radii of the cloud, or along and across a column
    float amount [[flat]];
    float seed [[flat]];
    float age [[flat]];
    float isColumn [[flat]];
};

vertex FireworksPuffOut fireworksPuffVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                            constant VizUniforms& u [[buffer(0)]],
                                            constant FireworksFrame& f [[buffer(3)]],
                                            constant FireworksPuff* puffs [[buffer(5)]]) {
    FireworksPuff puff = puffs[iid];
    float2 corner = float2(vid & 1 ? 1.0 : -1.0, vid & 2 ? 1.0 : -1.0);
    FireworksPuffOut out;
    bool isColumn = any(puff.foot != puff.at);
    float2 p;
    float thins = 1.0;
    if (isColumn) {
        float2 way = puff.at - puff.foot, side = normalize(float2(way.y, -way.x));
        float wide = puff.size * (1.0 + 2.2 * pow(puff.age, 0.7));
        // Smoke is drawn at a quarter of the size, and a column of less than a few texels has steps.
        float least = 14.0 / u.resolution.y;
        thins = min(wide / least, 1.0);
        p = mix(puff.foot, puff.at, 0.5 + 0.5 * corner.y) + side * corner.x * max(wide, least);
        out.q = corner;
    } else {
        float radius = puff.size * (0.80 + 0.45 * (1.0 - exp(-1.3 * puff.age)) + 0.045 * puff.age);
        out.q = corner * 1.45;
        p = puff.at + out.q * radius * float2(1.0 + 0.02 * puff.age, 1.0);
    }
    out.position = fireworksProject(u, p);
    out.amount = puff.amount * thins;
    out.seed = puff.seed;
    out.age = puff.age;
    out.isColumn = isColumn ? 1.0 : 0.0;
    return out;
}

fragment float4 fireworksPuffFragment(FireworksPuffOut in [[stage_in]],
                                      texture2d<float> noise [[texture(0)]]) {
    float2 q = in.q, seed = float2(in.seed * 0.137, in.seed * 0.071);
    if (in.isColumn > 0.5) {
        // The wind breaks it up and carries it off, here more and there less.
        float n = noise.sample(tiled, float2(q.x * 0.03, q.y * 0.30) + seed, level(1.0)).r;
        float across = (q.x + (n - 0.5) * (0.6 + 1.3 * saturate(0.5 * in.age))) * 1.9;
        float edges = smoothstep(1.0, 0.6, abs(q.y)) * smoothstep(1.0, 0.8, abs(q.x));
        return in.amount * exp(-3.0 * across * across) * edges * smoothstep(0.30, 0.75, n) * 1.4;
    }
    float r = length(q);
    if (r > 1.44) return 0.0;
    // The stars have pulled it outward, so at first it has fingers. Later it is only a cloud.
    float turn = atan2(q.y, q.x) / kTurn;
    float fingers = noise.sample(tiled, float2(turn * 2.0, r * 0.16 - in.age * 0.006) + seed, level(0.0)).r;
    float cloud = noise.sample(tiled, q * 0.20 + seed + float2(0.0, -0.008 * in.age), level(0.0)).g;
    float young = exp(-0.45 * in.age);
    float n = mix(cloud, fingers, 0.62 * young);
    float body = smoothstep(1.05, 0.10, r + (n - 0.5) * 1.5);
    // Billows with gaps between them, or a shell would light a fog.
    float fine = noise.sample(tiled, q * 0.55 - seed + float2(0.0, 0.012 * in.age), level(0.0)).r;
    n = saturate(n + 0.45 * (fine - 0.5));
    // It gets thin toward an edge that is torn and never round, or the next shell would light a plate.
    return in.amount * body * (0.04 + 5.6 * n * n * n * n) * smoothstep(1.25, 0.25, r + 0.9 * (fine - 0.5))
        * smoothstep(1.44, 1.2, r);
}

// How much of the light of a shell arrives at a place.
static float3 fireworksLit(FireworksLight light, float2 way, float reach) {
    float far = dot(way, way) / (reach * reach);
    return light.color.rgb / (1.0 + 2.4 * far + 2.6 * far * far);
}

struct FireworksAirOut {
    float4 sky [[color(0)]];    // with the smoke in it, and how much of what is behind it still gets through
    float4 shine [[color(1)]];  // what falls on a wall there, for the city. It has sixteen times the pixels
};

fragment FireworksAirOut fireworksAirFragment(FSQuadOut in [[stage_in]],
                                              constant VizUniforms& u [[buffer(0)]],
                                              constant FireworksFrame& f [[buffer(3)]],
                                              constant FireworksLight* lights [[buffer(5)]],
                                              texture2d<float> noise [[texture(0)]],
                                              texture2d<float> smoke [[texture(1)]]) {
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 p = fireworksPlace(u, uv);
    float up = max(p.y, 0.0);
    float3 c = mix(f.horizon.rgb, f.zenith.rgb, 1.0 - exp(-4.2 * up));
    // The city lights up the air over it.
    c += f.lamp.rgb * 0.045 * exp(-11.0 * up) * (0.6 + 0.5 * f.air.glow) * exp(-0.8 * p.x * p.x);
    // At dusk there is still a little of the day behind the hills.
    c += f.lamp.rgb * float3(0.070, 0.060, 0.085) * f.air.dusk * exp(-15.0 * up) * (1.0 + 0.4 * p.x);
    c *= 1.0 - 0.45 * f.air.dark;

    float2 step_ = 2.5 / float2(smoke.get_width(), smoke.get_height());
    float2 aside = float2(step_.x, 0.0), above = float2(0.0, -step_.y);
    float here = smoke.sample(smooth, uv).r;
    float4 round_ = float4(smoke.sample(smooth, uv + aside).r, smoke.sample(smooth, uv - aside).r,
                           smoke.sample(smooth, uv + above).r, smoke.sample(smooth, uv - above).r);
    // It bulges by how much one sees of it. Where it is dense already, more of it changes nothing, and with
    // the slope of that every cloud had a bright rim that belonged to nothing.
    round_ = 1.0 - exp(-1.7 * round_);
    float2 slope = float2(round_.x - round_.y, round_.z - round_.w) * 1.5;
    // What is left of earlier shows lies over the water in long banks.
    float2 banks = float2(p.x * 0.18 - f.air.drift * 8.0 / 1024.0, p.y * 0.55);
    float bank = noise.sample(tiled, banks, level(0.0)).r;
    float haze = (0.05 + 0.30 * smoothstep(0.40, 0.75, bank)) * exp(-4.5 * up);
    float thick = (here + haze) * f.air.smoke;
    float hides = 1.0 - exp(-1.7 * thick);

    float3 lit = 0.0, shine = 0.0;
    float2 normal = -slope / (0.26 + length(slope));
    for (int i = 0; i < int(f.air.lights); i++) {
        FireworksLight light = lights[i];
        float2 way = light.at - p;
        float faces = 0.62 + 0.80 * dot(normal, way / (length(way) + 0.03));
        lit += fireworksLit(light, way, light.reach) * max(faces, 0.12);
        shine += fireworksLit(light, way, light.reach + 0.12);
    }
    // After a Drop there are many of them at once, and the smoke turned into a bright fog that swallowed the
    // shells. What makes fireworks sparkle is the dark between them. It must not flatten the light of one
    // shell alone, or that is a plate again. And the houses keep their windows.
    const float3 luma = float3(0.2126, 0.7152, 0.0722);
    lit *= 0.45 / (1.0 + 1.6 * dot(lit, luma));
    shine /= 1.0 + 1.2 * dot(shine, luma);
    float3 ambient = f.horizon.rgb * 0.55 + f.lamp.rgb * 0.012 * exp(-5.0 * up);
    c = c * (1.0 - hides) + (ambient * (1.0 - 0.5 * f.air.dark) + lit * (0.55 + 0.35 * f.air.smoke)) * hides;
    // Clear air catches a little of it, too.
    c += lit * 0.020;
    return {float4(c, 1.0 - hides), float4(shine, 0.0)};
}

// ---- The sky and the city

// A texture that is much smaller than the picture, without its grid (a cubic B-spline). It takes four reads
// instead of sixteen (C. Sigg and M. Hadwiger, "Fast Third-Order Texture Filtering", 2005). Read once, every
// edge in the smoke is a staircase.
static float4 fireworksSmoothly(texture2d<float> from, float2 uv) {
    float2 size = float2(from.get_width(), from.get_height()), q = uv * size - 0.5, f = fract(q);
    float2 a = (1.0 - f) * (1.0 - f) * (1.0 - f) / 6.0, d = f * f * f / 6.0;
    float2 b = 2.0 / 3.0 - 0.5 * f * f * (2.0 - f);
    float2 low = a + b, high = 1.0 - low;
    float2 one = (floor(q) - 0.5 + b / low) / size, two = (floor(q) + 1.5 + d / high) / size;
    return mix(mix(from.sample(smooth, two), from.sample(smooth, float2(one.x, two.y)), low.x),
               mix(from.sample(smooth, float2(two.x, one.y)), from.sample(smooth, one), low.x), low.y);
}

fragment float4 fireworksSkyFragment(FireworksQuad in [[stage_in]],
                                     constant VizUniforms& u [[buffer(0)]],
                                     constant FireworksFrame& f [[buffer(3)]],
                                     texture2d<float> air [[texture(1)]]) {
    float2 uv = in.position.xy / u.resolution;
    float4 sky = fireworksSmoothly(air, uv);
    float3 c = sky.rgb;
    float pixel = 1.0 / u.resolution.y;
    float2 q = in.place * 30.0;
    int2 cell = int2(floor(q));
    float seed = scatter(cell);
    if (seed > 0.62) {
        float2 at = 0.15 + 0.7 * float2(scatter(cell + int2(71, 13)), scatter(cell + int2(5, 97)));
        float size = max(0.022, 0.8 * pixel * 30.0);
        float2 d = (fract(q) - at) / size;
        float strong = pow((seed - 0.62) / 0.38, 6.0);
        // A whole number of times in the 1,024 seconds after which the clock begins again.
        float times = float(200 + int(900.0 * fract(seed * 97.0)));
        float twinkle = 0.8 + 0.2 * sin(f.air.clock * kTurn / 1024.0 * times + seed * 900.0);
        float3 kind = mix(float3(1.0, 0.86, 0.74), float3(0.72, 0.84, 1.0), fract(seed * 57.0));
        float light = (0.03 + 0.7 * strong) * min(1.0, 0.00055 / (size * size)) * twinkle;
        float shows = smoothstep(0.10, 0.50, in.place.y) * sky.a * sky.a;
        c += kind * exp(-dot(d, d)) * light * shows * (0.4 + 0.6 * f.air.night + 0.5 * f.air.dark);
    }
    return float4(c, 1.0);
}

// The skyline in front of that, over what is there (`one`, `oneMinusSourceAlpha`).
fragment float4 fireworksHousesFragment(FireworksQuad in [[stage_in]],
                                        constant VizUniforms& u [[buffer(0)]],
                                        constant float* bands [[buffer(1)]],
                                        constant FireworksFrame& f [[buffer(3)]],
                                        texture2d<float> air [[texture(1)]],
                                        texture2d<float> near [[texture(2)]],
                                        texture2d<float> far [[texture(3)]],
                                        texture2d<float> shine [[texture(4)]]) {
    float2 uv = in.position.xy / u.resolution;
    float rows = float(near.get_height());
    float horizon = (1.0 - kFireworksHorizon) * u.resolution.y;
    uint2 texel = uint2(uint(in.position.x), uint(clamp(rows - (horizon - in.position.y), 0.0, rows - 1.0)));
    float4 city = near.read(texel);
    float2 hill = far.read(texel).rg;
    float back = hill.r;
    if (city.r + back <= 0.0) return 0.0;

    // The sky over the houses is what lights them.
    float3 above = air.sample(smooth, uv - float2(0.0, 0.10)).rgb, behind = air.sample(smooth, uv).rgb;
    float3 glow = air.sample(smooth, uv + float2((city.a - 0.5) * 0.10, -0.15)).rgb;
    float3 hills = behind * 0.60 + above * 0.10;
    // And so does every shell that has just opened, all over the city.
    float3 flash = shine.sample(smooth, uv).rgb;
    float3 wall = (glow * 0.36 + flash * 0.50) * hill.g * (0.50 + 1.8 * in.place.y / kFireworksCity);
    wall += f.zenith.rgb * 0.30 + f.lamp.rgb * 0.016 * exp(-70.0 * in.place.y);

    // Every house listens to a part of the middle of its own, and switches on as many windows as there is of
    // that.
    float heard_ = heard(u, bandAt(bands, 0.36 + 0.30 * city.a));
    float level = 0.24 + 0.76 * smoothstep(0.05, 0.62, heard_);
    bool isLamp = city.b < 0.03;
    float on = isLamp ? 1.0 : smoothstep(level + 0.05, level - 0.05, city.b);
    float3 color = !isLamp && fract(city.b * 37.0) > 0.78 ? f.cool.rgb : f.lamp.rgb;
    float3 light = color * city.g * on * 1.25 * (1.0 - 0.35 * f.air.dark);

    float hides = 1.0 - (1.0 - 0.88 * back) * (1.0 - city.r);
    return float4(hills * 0.88 * back * (1.0 - city.r) + wall * city.r + light, hides);
}

// ---- What burns

struct FireworksSpark {
    float4 position [[position]];
    float3 light;
    float2 across;   // from the middle of the strip, 1 at its edge, and beyond either end of it
    // For the tail of a golden star: when that was here, how long ago that is, and how large a grain of
    // charcoal is, across the strip and along it.
    float2 since;
    float2 grain;
    uint name [[flat]];
};

// Round at the ends, and with an edge that is soft enough not to crawl.
fragment float4 fireworksSparkFragment(FireworksSpark in [[stage_in]]) {
    float inside = saturate(1.0 - dot(in.across, in.across));
    return float4(in.light * inside * inside, 0.0);
}

// How many grains of charcoal come off a golden star in a second. In a small window they are fewer, because
// grains of less than three pixels would crawl.
static float fireworksGrains(constant VizUniforms& u) { return clamp(u.resolution.y / 45.0, 10.0, 48.0); }

// A golden star with its tail. Each grain stays where it came off and burns for as long as it likes, so
// there are many of them close to the star, and far behind it a few. As one even ribbon the tail looked
// like a noodle.
fragment float4 fireworksEmberFragment(FireworksSpark in [[stage_in]], constant VizUniforms& u [[buffer(0)]]) {
    float inside = saturate(1.0 - dot(in.across, in.across));
    float star = inside * inside * exp(-14.0 * in.since.y);
    float place = max(in.since.x, 0.0) * fireworksGrains(u);
    uint key = (in.name * 256u + uint(place)) * 4u;
    float one = scatter(key), aside = 2.0 * scatter(key + 1u) - 1.0, at = 0.35 + 0.30 * scatter(key + 2u);
    float2 off = float2(in.across.x - aside * (1.0 - min(in.grain.x, 1.0)), fract(place) - at) / in.grain;
    float burns = exp(-3.0 * dot(off, off)) * (0.4 + 2.8 * one * one * one)
        * saturate(3.0 - in.since.y / (0.08 + 0.60 * one));
    return float4(in.light * (1.3 * star + burns * smoothstep(0.0, 0.06, in.since.y)), 0.0);
}

static FireworksSpark fireworksNothing() {
    FireworksSpark out;
    out.position = float4(4.0, 4.0, 0.0, 1.0);
    (out.light = 0.0, out.across = 0.0);
    (out.since = 0.0, out.grain = 1.0, out.name = 0u);
    return out;
}

// One of the two corners of a strip at a place on it: `way` is where it goes, `end` 1 at its head, -1 at its
// foot and 0 between. Nothing is ever thinner than a pixel. It gets dimmer instead.
static FireworksSpark fireworksEdge(constant VizUniforms& u, float2 p, float2 way, float half_, float side,
                                    float end, float3 light) {
    float thin = 0.95 / u.resolution.y, wide = max(half_, thin);
    float2 ahead = way / max(length(way), 1e-6);
    FireworksSpark out;
    out.position = fireworksProject(u, p + (float2(-ahead.y, ahead.x) * side + ahead * end) * wide);
    out.light = light * half_ / wide;
    out.across = float2(side, end);
    (out.since = 0.0, out.grain = 1.0, out.name = 0u);
    return out;
}

// What a star of a shell is like for as long as it burns.
struct FireworksStar {
    float3 way;       // where it goes, and how far, in sizes of the shell
    float life;
    float tail;       // seconds
    float drag;       // the more, the sooner it is slowed down
    float late;       // 1, or more for one that is slower to get going and gets as far
    float sinks;      // heights a second
    float half_;      // of its strip
    float light;
    float splits;     // when a crossette breaks, in seconds, or 100
    float2 cross_;    // and where this part of it goes then
};

static FireworksStar fireworksStar(FireworksShell s, uint i) {
    uint key = uint(s.seed) * 4096u + i;
    float a = scatter(key * 8u + 1u), b = scatter(key * 8u + 2u), c = scatter(key * 8u + 3u);
    float d = scatter(key * 8u + 4u);
    float n = s.stars;
    int kind = int(s.kind);
    // Evenly over a ball, as a shell is packed, and never quite (a Fibonacci lattice).
    float z = 1.0 - 2.0 * (float(i) + 0.5) / n;
    float turn = float(i) * 2.3999632 + 0.35 * (a - 0.5);
    float q = sqrt(max(1.0 - z * z, 0.0));
    float3 ball = float3(q * cos(turn), z + 0.10 * (b - 0.5), q * sin(turn));
    // Every shell is packed another way round.
    float lie = kTurn * scatter(uint(s.seed) + 7u), tip = 1.2 * (scatter(uint(s.seed) + 11u) - 0.5);
    ball.xy = rot2(ball.xy, tip);
    ball.yz = rot2(ball.yz, lie);

    FireworksStar star;
    star.way = ball * (0.95 + 0.10 * c);
    star.life = s.life * (0.80 + 0.20 * d);
    star.tail = 0.17;
    star.drag = 15.0;
    // Side by side they would be a white disk for the first frames, with an edge like that of the moon.
    star.late = 1.0 + 0.8 * scatter(key * 8u + 5u);
    star.sinks = 0.030;
    star.half_ = 0.0022;
    star.light = 1.0;
    star.splits = 100.0;
    star.cross_ = 0.0;
    if (kind == kPeony) {
        // A ball in the ball.
        if (s.size > 0.23 && i % 4u == 3u) star.way *= 0.46;
    } else if (kind == kChrysanthemum) {
        star.tail = 0.62;
        star.sinks = 0.036;
        star.half_ = 0.0019;
    } else if (kind == kRing) {
        if (i % 5u != 4u) {
            float round = kTurn * (float(i) + 0.8 * a) / n;
            float tilt = 0.30 + 0.9 * scatter(uint(s.seed) + 13u);
            float3 ring = float3(cos(round), sin(round) * cos(tilt), sin(round) * sin(tilt));
            ring.xy = rot2(ring.xy, 2.0 * (scatter(uint(s.seed) + 17u) - 0.5));
            star.way = ring * (0.96 + 0.06 * c);
        } else {
            star.way *= 0.34;
        }
        star.half_ = 0.0023;
    } else if (kind == kCrossette) {
        uint one = i / 4u, part = i % 4u;
        uint shared = uint(s.seed) * 4096u + one * 4u + 2048u;
        float m = n / 4.0, y = 1.0 - 2.0 * (float(one) + 0.5) / m, r = sqrt(max(1.0 - y * y, 0.0));
        float t = float(one) * 2.3999632 + lie;
        star.way = float3(r * cos(t), y, r * sin(t)) * 0.86;
        star.late = 1.0 + 0.8 * scatter(shared * 8u + 5u);
        star.splits = 0.30 * s.life + 0.05 * scatter(shared * 8u + 1u);
        float angle = kTurn * (0.25 * float(part) + 0.10 * scatter(shared * 8u + 2u)) + 0.4;
        star.cross_ = float2(cos(angle), sin(angle)) * 0.34;
        star.life = s.life * (0.92 + 0.08 * scatter(shared * 8u + 3u));
        star.tail = 0.30;
        star.half_ = 0.0024;
    } else if (kind == kCrackle) {
        star.life = s.life * (0.44 + 0.24 * d);
        star.tail = 0.24;
        star.light = 0.50;
        star.half_ = 0.0018;
    } else if (kind == kPalm) {
        // Fourteen of them, and each is a few stars that stay close to one another. Their embers hang in the
        // air for as long as they burn. With shorter tails only the ends of the fronds were left, like a torn
        // wing. Eleven fan out as one sees them from the side, because spread over a ball they left a gap in
        // the middle. The other three come toward us.
        uint one = i % 14u;
        uint shared = uint(s.seed) * 64u + one;
        float place = scatter(shared * 8u + 1u) - 0.5, longer = scatter(shared * 8u + 2u);
        bool isFan = one < 11u;
        float t = isFan ? (0.5 + 1.12 * ((float(one) + 0.5 + 0.7 * place) / 11.0 - 0.5)) * 0.5 * kTurn
                        : (1.5 + 0.40 * (float(one) - 12.0) + 0.5 * place) * 0.5 * kTurn;
        float r = isFan ? 0.76 + 0.24 * longer : 0.16 + 0.24 * longer;
        float reach = 0.70 + 0.30 * float(i / 14u) / max(n / 14.0, 1.0);
        float toward = sqrt(max(1.0 - r * r, 0.0)) * (isFan ? 2.0 * a - 1.0 : 0.6);
        float3 frond = float3(r * cos(t), r * sin(t), toward);
        star.way = (frond + 0.13 * reach * (float3(a, b, c) - 0.5)) * reach;
        star.tail = 1.7;
        star.late = 1.0;
        star.drag = 7.0;
        star.sinks = 0.105;
        star.half_ = 0.0026;
        star.light = 0.62;
    } else if (kind == kWillow) {
        star.way = ball * (0.70 + 0.30 * c) * float3(1.0, 0.86, 1.0) + float3(0.0, 0.10, 0.0);
        star.tail = 1.55;
        star.drag = 7.0;
        star.sinks = 0.092;
        star.half_ = 0.0016;
        star.light = 0.60;
    } else if (kind == kMine) {
        float lean = 0.42 * sqrt(a), t = kTurn * b;
        star.way = float3(sin(lean) * cos(t), cos(lean), sin(lean) * sin(t)) * (0.35 + 0.65 * c);
        star.tail = 0.30;
        star.drag = 5.0;
        star.sinks = 0.16;
        star.half_ = 0.0022;
        star.life = s.life * (0.55 + 0.45 * d);
    }
    return star;
}

// Where it is `t` seconds after its shell opened. Air slows a thing down with the square of its speed, so it
// gets half of its way in the first moment and creeps along the rest.
static float2 fireworksWay(FireworksShell s, FireworksStar star, float wind, float t) {
    float far = pow(log(1.0 + star.drag * t) / log(1.0 + star.drag * s.life), star.late);
    float3 p = star.way * far * s.size;
    // Whoever flies toward us gets larger.
    p.xy *= 1.0 + 0.35 * p.z;
    float parted = t - star.splits;
    if (parted > 0.0) {
        p.xy += star.cross_ * s.size * log(1.0 + 12.0 * parted) / log(1.0 + 12.0 * (s.life - star.splits));
    }
    float sunk = star.sinks * (t - (1.0 - exp(-1.5 * t)) / 1.5);
    float height = max(s.at.y + p.y, 0.0);
    return s.at + p.xy + float2(wind * (0.02 + 0.13 * height) * t * 0.8, -sunk);
}

// One star of a shell: a strip along the way that it has come, from its head to where its tail is out. The
// head is at 0.
vertex FireworksSpark fireworksStarVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                          constant VizUniforms& u [[buffer(0)]],
                                          constant FireworksFrame& f [[buffer(3)]],
                                          constant FireworksShell& s [[buffer(5)]],
                                          constant uint& steps [[buffer(6)]]) {
    FireworksStar star = fireworksStar(s, iid);
    float side = vid & 1u ? 1.0 : -1.0;
    // The first and the last pair of corners are the round ends.
    int k = int(vid / 2u) - 1, last = int(steps) - 1;
    float end = k < 0 ? 1.0 : k > last ? -1.0 : 0.0;
    float along = float(clamp(k, 0, last)) / float(last);
    float ago = star.tail * along * mix(along, 1.0, 0.45);
    if (s.age - star.tail > star.life) return fireworksNothing();
    float t = max(s.age - ago, 0.0);

    float2 p = fireworksWay(s, star, f.air.wind, t);
    float2 way = fireworksWay(s, star, f.air.wind, t + 0.004) - p;
    // What has come off a star stays where it is, and falls a little.
    float old = s.age - t;
    p += float2(f.air.wind * 0.02 * old, -0.030 * old * old);

    // No two are alike. And how far out this is, with its head at 1: toward the middle the rays get thin and
    // dark. They all meet there, and when they were as bright everywhere, a young shell was a disk and not a
    // burst.
    float mine = scatter(uint(s.seed) * 4096u + iid + 40961u);
    float out_ = log(1.0 + star.drag * t) / log(1.0 + star.drag * max(s.age, 0.002));

    // How far it has burnt, and how it does that.
    float burnt = t / star.life;
    int kind = int(s.kind);
    float light = burnt >= 1.0 ? 0.0 : 1.0;
    float3 color = mix(s.first.rgb, s.second.rgb, smoothstep(0.40, 0.56, burnt));
    bool isGolden = kind == kPalm || kind == kWillow;
    if (isGolden) {
        // What has come off it cools down.
        light *= 1.0 - smoothstep(0.60, 1.0, burnt);
        if (kind == kWillow) light *= 0.55 + 0.45 * exp(-2.0 * t);
        color = mix(s.first.rgb, s.second.rgb, saturate(smoothstep(0.5, 0.9, burnt) + 0.8 * along));
    } else {
        light *= 0.42 + 0.90 * exp(-3.2 * burnt);
        light *= 1.0 - smoothstep(0.66, 1.0, burnt);
    }
    // White hot for a tenth of a second and only in the middle, or three of them at once would be a flash.
    color = mix(color, float3(1.0, 0.90, 0.76) * 1.25, exp(-20.0 * t - 16.0 * s.age) * s.second.a);
    float tail = exp((isGolden ? -1.2 : -3.0) * along) * (1.0 - along);
    tail *= isGolden ? 0.4 + 0.6 * out_ : out_ * sqrt(out_);
    // The star itself is far brighter than the embers that it leaves behind.
    if (!isGolden) tail = tail * 0.62 + 1.5 * exp(-28.0 * along);
    tail *= 0.55 + 0.9 * mine;
    // A tail is only embers, so it is less of a color than its star.
    light *= tail * star.light * mix(0.6, 1.0, s.second.a);
    // It is hottest when it bursts, because that is the beat, and small then, so that this is no flash. But
    // sixteen at once out of a dark sky are one, and then they swell.
    float hot = (1.0 + 0.9 * exp(-9.0 * s.age)) * mix(0.5, 1.0, smoothstep(0.0, 0.05, s.age));
    light *= mix(0.25 + 0.75 * s.swell, hot, s.burst);
    // Embers spread, and any other tail runs to a point.
    float half_ = star.half_ * (isGolden ? 1.0 + 1.1 * min(old, 1.0) : mix(1.0, 0.45, along));
    half_ *= mix(1.0, f.air.fit, 0.7) * (0.85 + 0.3 * mine);
    half_ *= mix(0.6, 1.0, smoothstep(0.0, 0.45, s.age)) * mix(isGolden ? 0.7 : 0.4, 1.0, out_);
    FireworksSpark out = fireworksEdge(u, p, way, half_, side, end, color * light * 2.3);
    if (isGolden) {
        float grain = max(0.0011 * f.air.fit, 0.8 / u.resolution.y);
        float apart = length(way) / 0.004 / fireworksGrains(u);
        out.since = float2(t, old);
        out.grain = float2(grain / max(half_, 0.95 / u.resolution.y), max(grain / max(apart, 1e-5), 0.30));
        out.name = uint(s.seed) * 512u + iid;
    }
    return out;
}

// The bangs at the end of a crackle, and the glitter that hi-hats set off in whatever burns. Each is there
// for a moment only.
vertex FireworksSpark fireworksBangVertex(uint vid [[vertex_id]], uint j [[instance_id]],
                                          constant VizUniforms& u [[buffer(0)]],
                                          constant FireworksFrame& f [[buffer(3)]],
                                          constant FireworksShell& s [[buffer(5)]]) {
    uint key = uint(s.seed) * 4096u + j + 1777u;
    uint i = uint(scatter(key * 4u) * s.stars);
    FireworksStar star = fireworksStar(s, i);
    float when = scatter(key * 4u + 1u);
    bool isCrackle = int(s.kind) == kCrackle;
    float light, t;
    if (isCrackle || j % 2u == 0u) {
        // Once, when its star is nearly out.
        t = isCrackle ? s.life * (0.40 + 0.55 * when) : star.life * (0.72 + 0.34 * when);
        float since = s.age - t;
        if (since < 0.0 || since > 0.16) return fireworksNothing();
        light = exp(-26.0 * since) * (isCrackle ? 0.3 + 1.1 * s.first.a : 1.1 * s.first.a);
    } else {
        // Again and again, a tenth of a second long, for as long as there is a hi-hat.
        float place = s.age * 9.0 + when;
        uint turn = uint(place);
        t = s.age - 0.4 * star.tail * scatter(key * 4u + 2u + turn * 977u);
        if (t < 0.12 || t > star.life * 0.95) return fireworksNothing();
        light = f.air.hat * step(0.45, scatter(key + turn * 7919u)) * (1.0 - fract(place)) * 1.8;
    }
    if (light < 0.01) return fireworksNothing();
    float2 off = (float2(scatter(key * 4u + 3u), scatter(key * 4u + 5u)) - 0.5) * (isCrackle ? 0.050 : 0.008);
    float2 p = fireworksWay(s, star, f.air.wind, min(t, star.life)) + off;
    float2 corner = float2(vid & 1u ? 1.0 : -1.0, vid & 2u ? 1.0 : -1.0);
    float3 color = mix(float3(1.0, 0.93, 0.82), s.second.rgb, 0.25);
    // A few are large and most are not, or they would look like snow.
    float one = scatter(key * 4u + 7u);
    float half_ = (0.0014 + 0.0019 * one * one * one) * mix(1.0, f.air.fit, 0.7);
    return fireworksEdge(u, p, float2(0.0, 1.0), half_, corner.x, corner.y, color * light * 6.0);
}

// The number of a spark that comes again and again. `lasts` has to fit into the 1,024 seconds after which the
// clock begins again a whole number of times, and then nothing jumps there.
static uint fireworksTurn(float place, float lasts) { return uint(place) % uint(1024.0 / lasts + 0.5); }

// Where a rocket is that has come this much of its way. FireworkShow.Shell.risen is the same.
static float2 fireworksClimb(FireworksShell s, float rise) {
    float2 way = s.at - s.from;
    return s.from + float2(way.x * rise, way.y * (1.0 - (1.0 - rise) * (1.0 - rise)));
}

// A rocket on its way: the bright head with its tail, and the embers that rain from it. One that has to wait
// for the Drop hangs from its parachute, burns and drips. All of those swell with the Pulse, which is all
// that is left of the beat in a Build. When its shell has opened it shrinks and burns out, or there would be a
// white bead in the middle of the stars.
vertex FireworksSpark fireworksRocketVertex(uint vid [[vertex_id]], uint i [[instance_id]],
                                            constant VizUniforms& u [[buffer(0)]],
                                            constant FireworksFrame& f [[buffer(3)]],
                                            constant FireworksShell& s [[buffer(5)]]) {
    float2 way = s.at - s.from;
    float side = vid & 1u ? 1.0 : -1.0;
    int k = int(vid / 2u) - 1;
    float end = k < 0 ? 1.0 : k > 6 ? -1.0 : 0.0, along = float(clamp(k, 0, 6)) / 6.0;
    float size = mix(1.0, f.air.fit, 0.6);
    float faint = 0.35 + 0.65 * smoothstep(0.0, 0.12, s.rise);
    // One that has opened is here only if it has hung there.
    bool isOpen = s.age >= 0.0;
    float waits = isOpen || s.age < -1.5 ? 1.0 : 0.0, flare = isOpen ? 1.0 : s.flare;
    if (isOpen) faint *= s.flare;
    if (i == 0u) {
        float trail = 0.30 * (1.0 - 0.8 * flare), ago = trail * along;
        float there = max(s.rise - s.pace * ago, 0.0);
        float2 p = fireworksClimb(s, there);
        float2 ahead = float2(way.x, way.y * 2.0 * (1.02 - there));
        float head = mix(0.0021, 0.0050 + 0.0030 * u.beat, flare) * size;
        if (isOpen) head *= mix(0.3, 1.0, s.flare);
        // One that all but stands has no tail, and all places of the strip are the same. With the light of a
        // tail only the half of it that is ahead was there, like a small moon.
        float2 foot = fireworksClimb(s, max(s.rise - s.pace * trail, 0.0));
        float moves = distance(fireworksClimb(s, s.rise), foot);
        float tail = smoothstep(head, 6.0 * head, moves);
        float light = mix(1.0, exp(-2.6 * along) * (1.0 - along), tail) * faint;
        float3 hot = mix(f.spark.rgb, float3(1.0, 0.9, 0.75), 0.45 * (1.0 - along) + 0.3 * flare);
        float swells = 1.0 + flare * (2.6 + 5.0 * u.beat);
        return fireworksEdge(u, p, ahead, head * mix(1.0, 0.5, along * tail), side, end,
                             hot * light * swells * 2.6);
    }
    uint key = uint(s.seed) * 4096u + i;
    float lasts = 0.8 + 0.8 * waits;
    float place = f.air.clock / lasts + scatter(key);
    uint turn = fireworksTurn(place, lasts);
    float old = fract(place) * lasts;
    key = key * 977u + turn;
    float there = s.rise - s.pace * old;
    if (there <= 0.0) return fireworksNothing();
    float2 p = fireworksClimb(s, there);
    float2 push = (float2(scatter(key + 1u), scatter(key + 2u)) - 0.5) * float2(0.050, 0.035);
    push *= 1.0 - 0.45 * flare;
    float falls = mix(0.10, 0.045, flare);
    p += push * old + float2(f.air.wind * 0.03 * old, -falls * old * old);
    float2 ahead = push + float2(0.0, -2.0 * falls * old);
    float light = (1.0 - old / lasts) * (0.4 + 0.6 * scatter(key + 3u)) * faint;
    p -= ahead * 0.030 * (1.0 + flare) * along;
    return fireworksEdge(u, p, ahead, 0.0012 * size, side, end,
                         f.spark.rgb * light * (1.5 + 2.0 * flare) * (1.0 - 0.7 * along));
}

// Fountains along the quay. Every spark flies as high as there was treble when it left, so the hi-hats can be
// seen on their way up. A Build takes them down, because then there is only one thing to look at, and the
// Drop lets them shoot up.
vertex FireworksSpark fireworksFountainVertex(uint vid [[vertex_id]], uint i [[instance_id]],
                                              constant VizUniforms& u [[buffer(0)]],
                                              constant FireworksFrame& f [[buffer(3)]],
                                              constant FireworksFountain& fountain [[buffer(6)]],
                                              texture2d<float> past [[texture(0)]]) {
    const float lasts = 1.0;
    uint key = uint(fountain.seed) * 1024u + i;
    float round = f.air.clock / lasts + scatter(key);
    float old = fract(round) * lasts;
    key = key * 733u + fireworksTurn(round, lasts);
    float ago = old * f.air.beatsPerSecond;
    float2 bands = float2(bandAgo(past, f.air.now, fountain.band, ago),
                          bandAgo(past, f.air.now, fountain.band + 0.05, ago));
    float loud = heard(u, max(bands.x, bands.y));
    float strong = pow(smoothstep(0.02, 0.33, loud), 0.7) * (1.0 - 0.8 * f.air.dark);
    float since = u.sinceDrop / f.air.beatsPerSecond - old;
    if (since > 0.0 && since < 6.0) strong = max(strong, 1.25 * exp(-1.1 * since));
    if (strong < 0.02) return fireworksNothing();
    // Up, and down again by the time it is out.
    float speed = 0.62 * sqrt(strong * fountain.high) * (0.60 + 0.40 * scatter(key + 1u));
    float lean = (scatter(key + 2u) + scatter(key + 3u) - 1.0) * 0.34;
    const float pull = 0.86;
    float2 start = float2(sin(lean), cos(lean)) * speed;
    float2 p = float2(fountain.x, 0.004) + (start * old - float2(0.0, 0.5 * pull * old * old)) * f.air.fit;
    if (p.y < 0.0) return fireworksNothing();
    p.x += f.air.wind * 0.03 * old * old;
    float2 way = start - float2(0.0, pull * old);
    float side = vid & 1u ? 1.0 : -1.0, end = vid < 2u ? 1.0 : -1.0;
    float light = (1.0 - old / lasts) * strong * (0.35 + 0.65 * scatter(key + 4u));
    // As long as it flies in a thirtieth of a second.
    p += way * 0.020 * end * f.air.fit;
    // Silver, and a few of them in the colors of the shells.
    float one = scatter(key + 5u);
    float3 color = mix(f.spark.rgb, float3(1.0, 0.96, 0.92), 0.55);
    color = one < 0.45 ? mix(color, one < 0.25 ? f.first.rgb : f.second.rgb, 0.8) : color;
    FireworksSpark out = fireworksEdge(u, p, way, 0.0013 * f.air.fit, side, 0.0, color * light * 2.6);
    out.across.y = end * 0.9;
    return out;
}

// ---- The water

// Half as large, for whoever reads it all over the place.
fragment float4 fireworksMirrorFragment(FSQuadOut in [[stage_in]], texture2d<float> scene [[texture(0)]]) {
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    if (uv.y > 1.0 - kFireworksHorizon) return 0.0;
    float2 texel = 0.5 / float2(scene.get_width(), scene.get_height());
    float3 c = 0.0;
    for (int i = 0; i < 4; i++) {
        c += min(scene.sample(smooth, uv + texel * float2(i & 1 ? 1.5 : -1.5, i & 2 ? 1.5 : -1.5)).rgb, 12.0);
    }
    return float4(c * 0.25, 1.0);
}

// Anything a quarter as large.
fragment float4 fireworksQuarterFragment(FSQuadOut in [[stage_in]], texture2d<float> whole [[texture(0)]]) {
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 texel = 1.0 / float2(whole.get_width(), whole.get_height());
    float3 c = 0.0;
    for (int i = 0; i < 4; i++) {
        c += whole.sample(smooth, uv + texel * float2(i & 1 ? 1.0 : -1.0, i & 2 ? 1.0 : -1.0)).rgb;
    }
    return float4(c * 0.25, 1.0);
}

fragment float4 fireworksWaterFragment(FireworksQuad in [[stage_in]],
                                       constant VizUniforms& u [[buffer(0)]],
                                       constant FireworksFrame& f [[buffer(3)]],
                                       texture2d<float> waves [[texture(0)]],
                                       texture2d<float> mirror [[texture(1)]],
                                       texture2d<float> soft [[texture(2)]],
                                       texture2d<float> softest [[texture(3)]]) {
    float deep = max(-in.place.y, 0.0);
    // Where on the water that is. It is flat and runs off to the horizon.
    float away = 1.0 / (deep + 0.012);
    float2 on = float2(in.place.x * away, away);
    float clock = f.air.clock / 1024.0;
    // Close by only the long waves count. The finest ones are lines of single pixels there.
    bias calm(2.8 * smoothstep(0.03, kFireworksHorizon, deep));
    float2 long_ = waves.sample(tiledFar, on * float2(0.030, 0.062) + float2(9.0, 38.0) * clock, calm).rg;
    float2 short_ = waves.sample(tiledFar, on * float2(0.085, 0.21) + float2(-21.0, 74.0) * clock, calm).rg;
    float2 one = waves.sample(tiledFar, on * float2(0.12, 0.34) + float2(13.0, 111.0) * clock, calm).rg;
    float2 two =
        waves.sample(tiledFar, on * float2(0.14, 0.29) + float2(-17.0, 93.0) * clock + 0.37, calm).rg;
    float rough = 0.75 + 0.65 * f.air.chop;
    float2 slope = (long_ * 0.9 + short_ * 0.7) * rough;

    // A calm sea would show what is above the horizon as far as it goes below it. Waves lean toward us, more
    // so close by, and show what is higher up. So all of the sky fits in here.
    float up = deep + 5.4 * deep * deep;
    float2 stretch = float2(0.006 + 0.09 * deep, 0.016 + 3.2 * deep);
    // Two pixels side by side can show places that are far apart, and then every pixel had a color of its own
    // and the water boiled. So the farther the waves throw what they show, the softer it has to be.
    float level = log2(max(u.resolution.y * stretch.y / kFireworksThrown, 2.0));
    // A pixel has more than one wave in it. These are six, made of two.
    float2 waves_[6] = {one, two, -one, -two, float2(two.y, one.x), float2(-one.y, -two.x)};
    float3 c = 0.0;
    for (int i = 0; i < 6; i++) {
        float2 p = float2(in.place.x, up) + (slope + 0.55 * rough * waves_[i]) * stretch;
        p.y = abs(p.y) + 0.002;
        float2 at = fireworksTexture(u, p);
        c += level < 3.0
            ? mix(mirror.sample(smooth, at).rgb, soft.sample(smooth, at).rgb, saturate(0.5 * level - 0.5))
            : mix(soft.sample(smooth, at).rgb, softest.sample(smooth, at).rgb, saturate(0.5 * level - 1.5));
    }
    c /= 6.0;
    // Looked at from above, water mirrors less.
    float shows = 0.34 + 0.52 * exp(-9.0 * deep);
    c = c * shows * float3(0.86, 0.94, 1.0) + f.zenith.rgb * 0.25;
    return float4(c, 1.0);
}
