// Holidays
//
// The Yule log. One fixed shot of a brick fireplace, in which nothing moves but
// the fire and what the fire lights. So the picture is made in three stages:
//
// 1. **Baked**, when the canvas changes size or the decorations are switched:
//    `holidaysRoomBake` paints the room and the firebox, `holidaysWoodBake` the
//    logs, coals and andirons in front of it. What they store is not how a
//    pixel looks but what it does with the light: how much of it comes back,
//    and how much of that is the fire's.
// 2. **Every frame, small**: the `holidaysFlames` kernel works out the three
//    sheets of flame over the opening. They are soft, so a fraction of the
//    pixels do.
// 3. **Every frame, at full size, in one pass over the drawable**: each part of
//    the picture is a mesh with a short shader of its own, which reads the
//    bake, multiplies it by the firelight and lays the flames over it. The
//    light is smooth, so the mesh's vertices work it out. Whatever moves by
//    itself goes on top: stockings, candle flames, bulbs, and the sparks.
//
// Units are screen heights, as in Bars, with x centered: p.y runs 0…1 up the
// frame and p.x runs ±aspect/2. The wall is the plane z = 0, and the firebox
// (z > 0) and the hearth slab (z < 0) are found by intersecting a ray from
// `kHearthEye`, which is what makes their bricks converge.
//
// The fire's behavior over time is simulated in `HearthFire` and arrives in
// `st`. Nothing below reads `u.time`: `st[kHearthClock]` is the fire's clock,
// and it wraps at 1024. **Every scroll rate multiplying it has to be a multiple
// of 0.25** — `hearthNoise` repeats every 256 cells in y, so that keeps the
// wrap invisible. (`u.time` grows without limit, and a fire is the one
// visualizer somebody leaves running all evening.) `hearthLick` repeats every 32
// cells both ways, so for that one a multiple of 1/32 is enough.

#include "MildRed.h"
#include "Shared.h"

// Distance to the line segment ab.
static float sdSegment(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-8), 0.0, 1.0);
    return length(pa - ba * h);
}

// The Holidays option slots, in descriptor order.
constant int kHolidaysColor = 0;
constant int kHolidaysHeight = 1;
constant int kHolidaysFlicker = 2;
constant int kHolidaysSparks = 3;
constant int kHolidaysFirelight = 4;
constant int kHolidaysDecor = 5;

// Layout of `st`, in floats — must match `HearthFire.Slot` exactly.
constant int kHearthLanes = 16;
constant int kHearthSteps = 48;
constant int kHearthFuel = 0;       // 48 rows × 16 strips, newest row first
constant int kHearthBursts = 768;   // 8 × (age, seed, strength, origin x)
constant int kHearthClock = 800;
constant int kHearthPhase = 801;    // ticks since the newest row
constant int kHearthFlare = 802;    // the Pulse, smoothed
constant int kHearthGlow = 803;     // how much light the fire gives off
constant int kHearthEmbers = 804;   // how hot the coals are
constant int kHearthLean = 805;     // which side the fire is burning on, ±1
constant int kHearthPace = 806;     // how fast its clock runs
// How the spark instances divide up — must match `HearthFire`'s counts.
constant int kHearthBurstsPerKind = 4;
constant int kHearthSparksAmbient = 48;
constant int kHearthSparksPerBeat = 36;
constant int kHearthSparksPerCrackle = 10;

// Where things land on this canvas, worked out by `HearthLayout` in Swift. The
// edges are moved to the edges of pixels, so that a baked texel and the
// triangles that read it can never disagree about which side it is on.
struct HearthLayout {
    float2 woodOrigin;      // the canvas pixel at the top left of the wood bake
    float halfWidth;        // of the opening
    float floorY;           // the line between the slab and the wall
    float shelfY;           // where the candles' light begins, on the lip of the mantel
    float columns;          // cells across the room's mesh
    float hookSpacing;      // from one stocking to the next
    float bulbSpacing;      // the same for the string lights, give or take
};
static_assert(sizeof(HearthLayout) == 32,
              "HearthLayout must stay byte-identical to HearthLayout.Shader in HolidaysVisualizer.swift");

// How the meshes are cut into rows — must match `HearthLayout`.
constant int kHearthWallRows = 17;      // brick and mantel
constant int kHearthPlasterRows = 8;
constant int kHearthSlabRows = 16;
constant int kHearthBoxColumns = 32;
constant int kHearthBoxRows = 8;
constant int kHearthWoodColumns = 64;
constant int kHearthWoodRows = 8;
constant int kHearthStockingColumns = 4;
constant int kHearthStockingRows = 8;

// The camera: this far in front of the wall, at this height.
constant float kHearthEye = 2.4;
constant float kHearthEyeY = 0.46;
constant float kHearthFloor = 0.155;    // where the slab meets the wall
constant float kHearthDepth = 0.45;     // how deep the firebox is
constant float kHearthSpring = 0.600;   // where the opening's arch begins
constant float kHearthRise = 0.090;     // and how far it rises
constant float kHearthTop = kHearthSpring + kHearthRise;
constant float kHearthWoodTop = 0.394;  // just above the andirons
constant float kHearthMantelLo = 0.788;
constant float kHearthMantelHi = 0.868;

// The light in the rest of the room, which never changes.
constant float3 kHearthDusk = float3(0.150, 0.128, 0.122);

// What the bakes divide by to fit 0…1.
constant float kHearthRoomRange = 4.0;      // the highlight on a bauble comes close
constant float kHearthSlabRange = 0.5;      // dark stone, whose 8-bit steps would show in the room's range
constant float kHearthWoodRange = 2.0;
constant float kHearthGlossRange = 1.3;
constant float kHearthEmberRange = 1.6;
constant float kHearthAshRange = 0.25;

// Integer-lattice hash, exact at any coordinate (`hash21` multiplies the
// coordinate itself, so it degrades as the coordinate grows).
static uint hearthHashBits(int2 c) {
    uint h = uint(c.x) * 374761393u + uint(c.y) * 668265263u;
    h = (h ^ (h >> 13)) * 1274126177u;
    return h ^ (h >> 16);
}

static float hearthHash(int2 c) {
    return float(hearthHashBits(c) & 0xFFFFFFu) / 16777215.0;
}

static float hearthCorner(int2 c, float2 d) {
    uint h = hearthHashBits(int2(c.x, c.y & 255));
    float2 g = float2(float(h & 0xFFFFu), float(h >> 16)) / 32767.5 - 1.0;
    return dot(g, d);
}

// Gradient noise, about ±0.7, repeating every 256 cells in y. Gradient rather
// than the value noise the other visualizers use, because value noise peaks on
// its own lattice and a flame made of it reads as a column of blobs.
static float hearthNoise(float2 p) {
    float2 fl = floor(p);
    int2 i = int2(fl);
    float2 f = p - fl;
    float2 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    return mix(mix(hearthCorner(i, f),
                   hearthCorner(i + int2(1, 0), f - float2(1.0, 0.0)), w.x),
               mix(hearthCorner(i + int2(0, 1), f - float2(0.0, 1.0)),
                   hearthCorner(i + int2(1, 1), f - float2(1.0, 1.0)), w.x), w.y);
}

// The same noise from a baked tile, for the flames: four unrelated fields to a
// texel, repeating every 32 cells both ways.
constant int kHearthTile = 32;
static half4 hearthLick(texture2d<half> tile, float2 p) {
    constexpr sampler wrap(address::repeat, filter::linear);
    return tile.sample(wrap, p / float(kHearthTile));
}

// What the fire is made of: the cool edge of a flame, its body, and the
// hottest part near the wood.
struct HearthHue {
    float3 edge;
    float3 body;
    float3 core;
};

// The flame colors, in the order of `HolidaysVisualizer.flameColors`. `side`
// (0…1) picks between the two halves of the two-tone fires; `along` walks the
// palette for the one that follows it.
static HearthHue hearthHue(float side, float along, constant VizUniforms& u) {
    int scheme = int(u.p[kHolidaysColor] + 0.5);
    HearthHue h;
    if (scheme == 1) {          // Red & Green: strontium and boron
        HearthHue red = { float3(0.55, 0.00, 0.01), float3(1.00, 0.030, 0.025), float3(1.00, 0.30, 0.22) };
        HearthHue green = { float3(0.00, 0.22, 0.03), float3(0.03, 0.72, 0.09), float3(0.45, 1.00, 0.35) };
        h.edge = mix(red.edge, green.edge, side);
        h.body = mix(red.body, green.body, side);
        h.core = mix(red.core, green.core, side);
    } else if (scheme == 2) {   // Blue & Silver
        h.edge = mix(float3(0.01, 0.05, 0.55), float3(0.16, 0.20, 0.34), side);
        h.body = mix(float3(0.05, 0.26, 1.00), float3(0.66, 0.76, 0.95), side);
        h.core = mix(float3(0.62, 0.84, 1.00), float3(1.00, 1.00, 1.00), side);
    } else if (scheme == 3) {   // Green: copper, which burns blue at the edge
        h.edge = float3(0.00, 0.20, 0.16);
        h.body = float3(0.04, 0.82, 0.20);
        h.core = float3(0.75, 1.00, 0.62);
    } else if (scheme == 4) {   // Violet: potassium
        h.edge = float3(0.20, 0.00, 0.42);
        h.body = float3(0.66, 0.12, 0.95);
        h.core = float3(1.00, 0.74, 0.96);
    } else if (scheme == 5) {   // Match Palette
        float3 c = cosPalette(along + 0.30 * u.centroid, u);
        float luma = dot(c, float3(0.299, 0.587, 0.114));
        h.body = max(mix(float3(luma), c, 1.35), 0.0);
        h.edge = h.body * h.body * 0.5;
        h.core = mix(h.body, float3(1.0), 0.65);
    } else {                    // Natural: hotter (yellower) as the mix brightens
        float warm = 0.06 * (u.centroid - 0.4);
        h.edge = float3(0.55, 0.05, 0.00);
        h.body = float3(1.00, 0.33 + warm, 0.035);
        h.core = float3(1.00, 0.80 + warm, 0.38);
    }
    return h;
}

// Which half of a two-tone fire is burning here: 0 or 1, in tongues that trade
// places slowly. The sine guarantees both colors are always somewhere in the
// fire; the noise keeps it from looking like stripes. Pushed hard to its ends,
// because halfway between red and green is brown.
//
// Takes the undistorted position, so every sheet of flame agrees about which
// color a place is. Red over green adds up to orange.
static float hearthSide(float2 p, float clock) {
    float n = hearthNoise(float2(p.x * 5.5 + 3.7, p.y * 1.3 - clock * 0.25));
    return smoothstep(-0.07, 0.07, 0.20 * sin(p.x * 17.0 + 2.0 + 4.0 * n) + 0.45 * n);
}

// The light the fire throws at x. Averaged over the flame, so the two-tone
// fires light their halves of the room differently without edges.
static float3 hearthLight(float x, float clock, constant VizUniforms& u) {
    float side = 0.5 + 0.45 * sin(x * 4.2 + 0.6 * sin(clock * 0.5 * 6.28318 / 8.0));
    HearthHue h = hearthHue(side, 0.35 + x * 0.5, u);
    return h.body * 0.62 + h.core * 0.46;
}

// Everything fades up together at launch (see VizUniforms.intro).
static float hearthIntro(constant VizUniforms& u) {
    return smoothstep(0.0, 1.0, u.intro);
}

// All the light in the picture is the fire's, so the whole room moves with it:
// a slow swell from `glow`, the beat on top, and a flutter that is there even
// in silence.
static float hearthPower(constant float* st, constant VizUniforms& u) {
    float flutter = 0.10 * u.p[kHolidaysFlicker] * (1.0 - 0.6 * u.reduceMotion)
                  * hearthNoise(float2(2.5, -st[kHearthClock] * 3.5));
    return u.p[kHolidaysFirelight]
         * (0.50 + 0.66 * st[kHearthGlow] + 0.38 * st[kHearthFlare] + flutter)
         * mix(0.75, 1.15, clamp(u.p[kHolidaysHeight] - 0.4, 0.0, 1.0)) * hearthIntro(u);
}

// Fuel burning at x (−1…1 across the fire) `age` seconds ago.
static float hearthFuel(constant float* st, float x, float age) {
    float lane = clamp(x * 0.5 + 0.5, 0.0, 1.0) * float(kHearthLanes - 1);
    int l0 = min(int(lane), kHearthLanes - 2);
    float lf = smoothstep(0.0, 1.0, lane - float(l0));
    float row = clamp(age * 60.0 - st[kHearthPhase], 0.0, float(kHearthSteps) - 1.001);
    int r0 = int(row);
    constant float* a = st + kHearthFuel + r0 * kHearthLanes;
    constant float* b = a + kHearthLanes;
    return mix(mix(a[l0], a[l0 + 1], lf), mix(b[l0], b[l0 + 1], lf), row - float(r0));
}

// Pixel (from the top left) to scene, and scene to clip space.
static float2 hearthPoint(float2 pixel, constant VizUniforms& u) {
    return float2(pixel.x - 0.5 * u.resolution.x, u.resolution.y - pixel.y) / u.resolution.y;
}

static float4 hearthClip(float2 p, constant VizUniforms& u) {
    return float4(p.x * 2.0 * u.resolution.y / u.resolution.x, p.y * 2.0 - 1.0, 0.0, 1.0);
}

// Moves the corner of a mesh's cell right and down to an even pixel. The GPU
// shades pixels in blocks of 2×2, and one that the edge of a cell cuts through
// is shaded again for each side.
static float2 hearthSnap(float2 p, constant VizUniforms& u) {
    float2 pixel = float2(p.x * u.resolution.y + 0.5 * u.resolution.x, (1.0 - p.y) * u.resolution.y);
    return hearthPoint(2.0 * ceil(0.5 * pixel - 0.01), u);
}

// The circle the opening's arch is cut from: height of its center, radius.
static float2 hearthArch(float halfW) {
    float R = (halfW * halfW + kHearthRise * kHearthRise) / (2.0 * kHearthRise);
    return float2(kHearthTop - R, R);
}

// Signed distance to the arch, for a point between the jambs…
static float hearthArchDistance(float2 p, float halfW) {
    float2 circle = hearthArch(halfW);
    return p.y > circle.x ? length(p - float2(0.0, circle.x)) - circle.y : -1.0;
}

// …and to the whole opening: straight sides, a shallow arch.
static float hearthOpening(float2 p, float halfW) {
    return max(max(fabs(p.x) - halfW, kHearthFloor - p.y), hearthArchDistance(p, halfW));
}

// The corners falling away. Everything that adds light multiplies it by this.
static float hearthVignette(float2 p, constant VizUniforms& u) {
    float2 c = float2(p.x / max(0.5 * u.resolution.x / u.resolution.y, 0.1), (p.y - 0.44) * 1.75);
    return 1.0 - 0.52 * smoothstep(0.45, 1.65, dot(c, c));
}

// Lens: a warm veil of the firelight over everything near the fire.
static float hearthVeil(float2 p) {
    float2 v = p - float2(0.0, 0.34);
    return 0.020 * exp(-dot(v, v) * 3.2);
}

// ---- the grade ----

// Vibrance and an exposure curve, like Bars: this is a lit room, and the
// S-curve the glowing visualizers end with would crush the brick to black.
//
// Returns how dark the light leaves a pixel, from 1 (black) down to 0 (white):
// the picture is one minus this. In that form two layers of light multiply, so
// one that was exposed on its own can still be combined exactly. That is how
// the flames survive being drawn small, and why a blend of "one, one minus
// source color" adds light to a finished pixel as if it had been there all
// along.
//
// It passes 1 where the vibrance takes a channel below black. Multiplied on, that
// is still the right answer, and the drawable's 8 bits cut it off at the end, so
// nothing here clamps it.
static half3 hearthDark(half3 light) {
    // 0.12 of vibrance, and an exposure of 1.55 / ln 2 because this is exp2.
    half luma = dot(light, half3(0.299h, 0.587h, 0.114h));
    return exp2(luma * 0.2683h - light * 2.5044h);
}

// ---- what the bakes are made of ----

// What a point sends back: `dusk` under the light of the room, which never
// changes, and `fire` for each unit of firelight that reaches this column of
// the picture.
struct HearthSurface {
    float3 dusk;
    float3 fire;
};

static HearthSurface hearthShade(HearthSurface s, float k) {
    s.dusk *= k;
    s.fire *= k;
    return s;
}

static HearthSurface hearthCover(HearthSurface under, HearthSurface over, float cover) {
    under.dusk = mix(under.dusk, over.dusk, cover);
    under.fire = mix(under.fire, over.fire, cover);
    return under;
}

// Four numbers for six. Nearly everything in the room is one material under two
// lights, so its color is stored once, with the fire's share of the light
// beside it. Where the two disagree (a white highlight on a red bauble) the sum
// comes out right under firelight of about this brightness.
constant float3 kHearthReference = float3(1.05, 0.75, 0.55);
static float3 hearthColor(HearthSurface s, float share) {
    float3 light = mix(kHearthDusk, kHearthReference, share);
    return (s.dusk + s.fire * kHearthReference) / (light * kHearthRoomRange);
}

static float4 hearthPack(HearthSurface s) {
    const float3 weigh = float3(0.299, 0.587, 0.114);
    float byFire = dot(s.fire, weigh), byDusk = dot(s.dusk / kHearthDusk, weigh);
    float share = byFire / max(byFire + byDusk, 1e-5);
    return float4(hearthColor(s, share), sqrt(share));
}

// Above the mantel hardly any firelight arrives, and what does is this share of
// the light everywhere. That leaves the alpha free for the light of the
// candles, which stands still too and only changes in strength.
constant float kHearthPlasterShare = 0.037;
constant float kHearthCandleRange = 0.40;

struct HearthBrick {
    float3 albedo;
    float2 bevel;   // how far the surface leans, for the light to catch
    float mortar;   // 1 in the joints
};

// Running-bond brickwork. `aa` is a pixel, in the same units as q.
static HearthBrick hearthBricks(float2 q, float2 size, int seed, float aa) {
    float2 g = q / size;
    float row = floor(g.y);
    g.x += 0.5 * float(int(row) & 1);
    int2 id = int2(int(floor(g.x)), int(row));
    float2 f = (fract(g) - 0.5) * size;

    float h1 = hearthHash(id + seed);
    float h2 = hearthHash(id + seed + 57);
    float grain = hearthNoise(q * 95.0);
    float broad = hearthNoise(q * 21.0 + float(seed));
    // hand-made bricks: the outline wanders and no two sit quite square
    f += float2(h1 - 0.5, h2 - 0.5) * 0.0024 + broad * 0.0022;
    float d = sdRoundBox(f, size * 0.5 - 0.0042, 0.0045) + grain * 0.0016;

    HearthBrick b;
    b.mortar = smoothstep(-aa, aa + 0.0012, d);
    float3 clay = mix(float3(0.30, 0.105, 0.062), float3(0.42, 0.175, 0.105), h1);
    clay = mix(clay, float3(0.20, 0.085, 0.070), step(0.80, h2) * 0.75);     // over-fired
    clay *= 0.86 + 0.42 * grain + 0.30 * broad;
    float3 joint = float3(0.225, 0.195, 0.170) * (0.80 + 0.5 * grain);
    b.albedo = mix(clay, joint, b.mortar);
    float edge = smoothstep(-0.0075, -0.0005, d) * (1.0 - b.mortar);
    float2 away = f / (size * 0.5);
    b.bevel = away * away * away * edge * 0.9
            + float2(grain, hearthNoise(q * 95.0 + 31.0)) * 0.22 * (1.0 - b.mortar);
    return b;
}

// The andirons' iron, as the room lights it. On the slab, where their feet
// stand, this is left out of the bake's color and marked in its alpha: 0 on the
// iron, and at least `kHearthStoneGloss` on the stone.
constant float3 kHearthIron = float3(0.024, 0.023, 0.025);
constant float kHearthStoneGloss = 2.0 / 255.0;

// The andirons: a wrought-iron post with a brass ball either side of the grate.
// `left` is how much of what is behind them still shows.
static HearthSurface hearthAndiron(float2 p, float at, float aa, thread float& left) {
    HearthSurface s = { float3(0.0), float3(0.0) };
    float2 q = float2(fabs(p.x) - at, p.y);
    left = 1.0;
    if (fabs(q.x) > 0.09 || q.y > 0.40 || q.y < 0.09) { return s; }
    float post = sdRoundBox(q - float2(0.0, 0.243), float2(0.0085, 0.092), 0.003);
    // two feet, bowed like a wishbone, standing on the slab
    float bow = length(q - float2(0.0, 0.112)) - 0.040;
    float feet = max(fabs(bow) - 0.0062, 0.116 - q.y);
    float pads = sdRoundBox(float2(fabs(q.x) - 0.042, q.y - 0.116), float2(0.0125, 0.0048), 0.003);
    float collar = sdRoundBox(q - float2(0.0, 0.330), float2(0.0145, 0.0045), 0.003);
    float iron = min(min(post, feet), pads);
    float ballR = 0.0215;
    float2 b = q - float2(0.0, 0.354);
    float ball = length(b) - ballR;

    // contact shadow, thrown toward us by the fire behind
    float2 sh = (q - float2(0.0, 0.108)) / float2(0.062, 0.011);
    left = 1.0 - 0.55 * exp(-dot(sh, sh) * 1.4) * step(q.y, kHearthFloor);
    // the inner edge faces the fire
    float inward = smoothstep(0.004, -0.0085, q.x);
    float onPost = inward * (0.055 + 0.30 * smoothstep(-0.004, -0.0085, q.x)) * (iron == post ? 1.0 : 0.0);
    float onFeet = 0.16 * smoothstep(0.0, 0.0062, bow) * (iron == feet ? 1.0 : 0.0);
    HearthSurface wrought = { kHearthIron, float3(onPost + onFeet) };
    float byIron = aaFill(iron, aa);
    s = hearthCover(s, wrought, byIron);

    float2 bn = b / ballR;
    float nz = sqrt(max(1.0 - dot(bn, bn), 0.0));
    // Polished: it mirrors the fire along its inner side and the dark room
    // everywhere else.
    float mirror = exp(-pow((dot(bn, normalize(float2(-1.0, 0.25))) - 0.62) * 4.2, 2.0));
    float3 metal = float3(0.85, 0.60, 0.26);
    HearthSurface brass = { metal * 0.030, metal * (0.10 + 0.45 * inward) };
    if (ball <= collar) {
        float2 shine = bn - float2(0.30, 0.42);
        brass.dusk += float3(1.0, 0.9, 0.7) * exp(-dot(shine, shine) * 26.0) * 0.16;
        brass.fire = metal * (0.12 * nz + 1.55 * mirror);
    }
    float byBrass = aaFill(min(collar, ball), aa);
    left *= (1.0 - byIron) * (1.0 - byBrass);
    return hearthCover(s, brass, byBrass);
}

// Height of the garland where it crosses x: swags between pins on the mantel.
constant float kHearthSwag = 0.46;
static float hearthGarlandY(float x) {
    float s = fract(x / kHearthSwag + 0.5);
    return 0.842 - 0.058 * 4.0 * s * (1.0 - s);
}

// The shadow it lies in.
static float hearthGarlandShade(float2 p) {
    return 1.0 - 0.65 * smoothstep(0.055, 0.0, fabs(p.y - hearthGarlandY(p.x) + 0.012));
}

// Where p is on the bauble that hangs from it at x, in radii from the middle.
constant float kHearthBauble = 0.0215;
static float2 hearthBauble(float2 p, float x) {
    return (p - float2(x, hearthGarlandY(x) - 0.030)) / kHearthBauble;
}

// Fir garland and baubles along the mantel. The string lights wound into it are
// drawn live, by `holidaysBulbVertex`.
static HearthSurface hearthGarland(HearthSurface s, float2 p, float aa) {
    float gy = hearthGarlandY(p.x);
    float off = p.y - gy;
    if (fabs(off) > 0.08) { return s; }
    float slope = (hearthGarlandY(p.x + 0.004) - hearthGarlandY(p.x - 0.004)) / 0.008;
    float tangent = atan(clamp(slope, -1.2, 1.2));

    // Four layers of needles, dark at the back, over the shaded heart of the
    // branch. Each grid cell holds the middle of one, splayed off the branch;
    // the outline is made of their tips. The search goes two cells out because
    // half a needle is longer than one cell, and stopping short would chop the
    // tips off along the grid.
    s = hearthShade(s, hearthGarlandShade(p));
    float heart = fabs(off) - 0.017 + 0.012 * hearthNoise(p * 70.0);
    s = hearthCover(s, { float3(0.004, 0.013, 0.008), float3(0.0) }, smoothstep(0.010, -0.004, heart));
    const float reach = 0.0155 + 0.00145 + aa;      // half the longest needle, and its edge
    for (int layer = 0; layer < 4 && fabs(off) < 0.055; layer++) {
        float cell = 0.0128 - 0.0008 * float(layer);
        float2 shift = float2(float(layer) * 7.3, float(layer) * 3.1);
        float2 g = p / cell + shift;
        int2 id = int2(floor(g));
        for (int j = -2; j <= 2; j++) {
            for (int i = -2; i <= 2; i++) {
                int2 c = id + int2(i, j);
                float h1 = hearthHash(c + layer * 131), h2 = hearthHash(c + layer * 131 + 47);
                float2 mid = (float2(c) + float2(h1, h2) - shift) * cell;
                if (length_squared(p - mid) > reach * reach) { continue; }
                float away = mid.y - hearthGarlandY(mid.x);
                if (fabs(away) > 0.031 - 0.0055 * float(layer)) { continue; }
                float splay = (h1 < 0.5 ? 0.55 : -0.55) + (h2 - 0.5) * 1.3 + away * 14.0;
                float a = tangent + splay;
                float2 tip = float2(cos(a), sin(a)) * (0.0095 + 0.006 * h2);
                float needle = aaFill(sdSegment(p, mid - tip, mid + tip) - 0.00145, aa);
                float3 fir = mix(float3(0.012, 0.048, 0.026), float3(0.075, 0.215, 0.085),
                                 (float(layer) + h2) / 4.0);
                // lit by the room, and from underneath by the hearth
                s = hearthCover(s, { fir * 0.60, fir * (0.9 - 11.0 * away) * 0.60 }, needle);
            }
        }
    }

    // Baubles hang where the swags are pinned and at their lowest point.
    float slot = round(p.x / (kHearthSwag * 0.5));
    float2 b = hearthBauble(p, slot * kHearthSwag * 0.5);
    float bd = length(b);
    if (bd < 1.2) {
        int which = int(slot) & 1;
        float3 paint = which == 0 ? float3(0.62, 0.025, 0.030) : float3(0.80, 0.52, 0.16);
        float nz = sqrt(max(1.0 - bd * bd, 0.0));
        HearthSurface ball;
        ball.dusk = paint * (0.045 + 0.20 * nz * (0.5 + 0.5 * b.y))
                  + float3(0.9) * exp(-dot(b - float2(-0.35, 0.42), b - float2(-0.35, 0.42)) * 30.0) * 0.45;
        ball.fire = paint * 0.75 * smoothstep(0.25, -0.95, b.y)                     // hearth below
                  + 0.55 * exp(-dot(b + float2(0.0, 0.68), b + float2(0.0, 0.68)) * 16.0);
        s = hearthCover(s, ball, aaFill((bd - 1.0) * kHearthBauble, aa));
    }
    return s;
}

// The stockings on one side of the opening: as many as the wall has room for,
// the first `first` from the middle.
constant float kHearthHookY = 0.784;
struct HearthHooks {
    float first;
    float last;     // index of the outermost, or −1 for none
};
static HearthHooks hearthHooks(constant HearthLayout& at, constant VizUniforms& u) {
    float side = 0.5 * u.resolution.x / u.resolution.y;
    float room = side - at.halfWidth;
    HearthHooks h;
    h.first = at.halfWidth + min(0.145, room * 0.5);
    h.last = room > 0.19 ? max(floor((side - 0.075 - h.first) / at.hookSpacing), 0.0) : -1.0;
    return h;
}

// Which of the two color schemes stocking i on this side (±1) has.
static int hearthStockingKind(float i, float hand) { return (int(i) + (hand > 0.0 ? 1 : 0)) & 1; }

// Distance to a stocking's leg and foot, hung with its top at the origin and
// its toe to the right.
static float hearthSock(float2 q) {
    float leg = sdRoundBox(q - float2(0.0, -0.090), float2(0.037 - 0.05 * (q.y + 0.09) * 0.2, 0.088), 0.012);
    float foot = sdSegment(q, float2(0.004, -0.176), float2(0.060, -0.198)) - 0.0345;
    // blend the ankle instead of creasing it
    float k = 0.030;
    float m = clamp(0.5 + 0.5 * (foot - leg) / k, 0.0, 1.0);
    return mix(foot, leg, m) - k * m * (1.0 - m);
}

// Distance to the fur cuff at its top.
static float hearthCuff(float2 q) {
    float roll = sdRoundBox(q - float2(0.0, -0.010), float2(0.047, 0.0265), 0.016);
    return roll + 0.0022 * hearthNoise(q * 210.0);
}

// The cuffs belong to the bake, because the garland lies over them and they
// hang from the hook, so they hardly move. `holidaysStockingVertex` swings the
// rest, from here down.
constant float kHearthCuffHem = -0.030;
constant half kHearthSockShadow = 0.45h;    // how much of the wall's light a stocking takes

static HearthSurface hearthCuffs(HearthSurface s, float2 p, float aa,
                                 constant HearthLayout& at, constant VizUniforms& u) {
    HearthHooks hooks = hearthHooks(at, u);
    if (hooks.last < 0.0) { return s; }
    float i = clamp(round((fabs(p.x) - hooks.first) / at.hookSpacing), 0.0, hooks.last);
    float hand = p.x < 0.0 ? -1.0 : 1.0;
    float hx = hand * (hooks.first + i * at.hookSpacing);
    float2 q = p - float2(hx, kHearthHookY);
    if (fabs(q.x) > 0.08 || q.y > 0.03 || q.y < -0.06) { return s; }
    q.x *= -hand;
    // Above the hem the shadow of the leg shows on either side of the cuff.
    // From there on down it comes with the cloth.
    if (q.y > kHearthCuffHem) {
        s = hearthShade(s, 1.0 - float(kHearthSockShadow) * aaFill(hearthSock(q), 0.018));
    }
    float curl = 0.72 + 0.55 * hearthNoise(q * 120.0) + 0.25 * hearthNoise(q * 47.0);
    float3 fur = float3(0.80, 0.76, 0.70) * max(curl, 0.0);
    HearthSurface trim = {
        fur * 0.11,
        fur * exp(-(fabs(hx) - at.halfWidth) * 1.8) * (0.12 + 0.16 * smoothstep(0.015, -0.035, q.y))
    };
    return hearthCover(s, trim, aaFill(hearthCuff(q), aa * 1.6));
}

// The rest of a stocking swings, so its cloth is baked by itself, and in a
// place nothing else needs: behind the wood, side by side in the two color
// schemes. This is the box it takes up, and where in the scene that is kept.
// A canvas too narrow for the wood to hide it has no wall to hang one on.
constant float2 kHearthSockLo = float2(-0.063, -0.252);
constant float2 kHearthSockHi = float2(0.122, kHearthCuffHem);
static float2 hearthSockAt(float2 q, int kind) {
    return q - kHearthSockLo + float2(kind == 0 ? -0.190 : 0.005, 0.162);
}

// The cloth, and in the alpha how much it hides of what is behind it, its
// shadow included: that reaches half of `kHearthSockShadow` at the outline.
static float4 hearthCloth(float2 q, int kind, float aa) {
    float sock = hearthSock(q);
    float3 wool = kind == 0 ? float3(0.52, 0.028, 0.035) : float3(0.040, 0.235, 0.085);
    float3 trim = kind == 0 ? float3(0.045, 0.24, 0.09) : float3(0.56, 0.035, 0.04);
    float patch = max(aaFill(length(q - float2(0.074, -0.206)) - 0.034, aa),       // toe
                      aaFill(length(q - float2(-0.030, -0.196)) - 0.028, aa));     // heel
    float3 cloth = mix(wool, trim, patch);
    float band = smoothstep(0.003, 0.0, fabs(fabs(q.y + 0.098) - 0.017) - 0.0035);
    cloth = mix(cloth, float3(0.74, 0.70, 0.62), band);
    // knit: little Vs in columns
    float2 kn = q * float2(150.0, 118.0);
    float stitch = 0.5 + 0.5 * sin((kn.y + fabs(fract(kn.x / 3.14159) - 0.5) * 3.4) * 2.0);
    cloth *= 0.70 + 0.42 * stitch;
    cloth *= 0.45 + 0.55 * sqrt(clamp(-sock / 0.034, 0.0, 1.0));

    float shadow = float(kHearthSockShadow) * aaFill(sock, 0.018);
    // The fur of the cuff hangs over the top.
    float bare = 1.0 - aaFill(hearthCuff(q), aa * 1.6);
    return float4(cloth, bare * (1.0 - (1.0 - aaFill(sock, aa)) * (1.0 - shadow)));
}

// Pillar candles stand on the mantel in the gaps above the swags, up to three
// either side of the middle.
constant int kHearthCandles = 6;
constant float kHearthCandleW = 0.0195;
struct HearthCandle {
    float x;
    float tall;
    int seed;
    bool there;
};
static HearthCandle hearthCandle(int n, constant VizUniforms& u) {
    const float3 away = float3(0.36, 0.42, 0.78);
    const float3 tall = float3(0.074, 0.050, 0.064);
    int i = n >> 1;
    HearthCandle c;
    c.there = away[i] <= 0.5 * u.resolution.x / u.resolution.y - 0.03;
    if ((n & 1) == 0) {
        c.x = -away[i] - 0.02;
        c.tall = tall[i];
        c.seed = 2 + i;
    } else {
        c.x = away[i] + 0.015;
        c.tall = tall[(i + 1) % 3];
        c.seed = 12 + i;
    }
    return c;
}

static float hearthCandleWax(float2 q, float tall) {
    return sdRoundBox(q - float2(0.0, tall * 0.5), float2(kHearthCandleW, tall * 0.5), 0.004);
}

// The glow around its flame.
static float hearthCandleHalo(float2 q, float tall) {
    float d = length((q - float2(0.0, tall + 0.022)) * float2(1.0, 0.85));
    return 0.26 * exp(-d * 46.0) + 0.045 * exp(-d * 13.0);
}

// ---- the hearth slab ----

// Where the ray through p meets the slab, running toward us from the wall.
static float2 hearthSlabPoint(float2 p) {
    float t = (kHearthFloor - kHearthEyeY) / (p.y - kHearthEyeY);
    return float2(p.x * t, kHearthEye * (1.0 - t));     // z is 0 at the wall, growing toward us
}

// The fire reaches the slab through the opening, so it is a pool of light
// rather than an even wash.
static float hearthPool(float2 at, float halfW) {
    float spread = at.x / (halfW * (1.0 + 0.9 * at.y));
    return 1.15 * exp(-spread * spread * 1.35) / (0.24 + 1.7 * at.y);
}

// ---- the firebox ----

// Which wall the ray through p meets first inside the firebox, and where.
struct HearthWall {
    float3 at;
    float3 normal;  // of the wall itself, before its bricks tilt it
    int which;      // 0 the back, 1 a side, 2 the floor
};
static HearthWall hearthWall(float2 p, float halfW) {
    float k = 0.30 * halfW / kHearthDepth;
    float zSide = (halfW - fabs(p.x)) / (fabs(p.x) / kHearthEye + k);
    float zFloor = p.y < kHearthEyeY - 1e-3
        ? kHearthEye * ((kHearthFloor - kHearthEyeY) / (p.y - kHearthEyeY) - 1.0) : 1e3;
    float z = min(min(zSide, zFloor), kHearthDepth);
    float scale = 1.0 + z / kHearthEye;
    HearthWall w;
    w.at = float3(p.x * scale, kHearthEyeY + (p.y - kHearthEyeY) * scale, z);
    w.which = z == zFloor ? 2 : (z == zSide ? 1 : 0);
    w.normal = w.which == 2 ? float3(0.0, 0.55, -0.6)
             : w.which == 1 ? float3(p.x < 0.0 ? 1.0 : -1.0, 0.0, -0.30) : float3(0.0, 0.0, -1.0);
    return w;
}

// How much of the fire's light falls on a wall at P facing n. The light sits
// in the flames, so it moves with them.
static float hearthThrow(float3 P, float3 n, float lean, float flare) {
    float3 toL = float3(lean * 0.10, kHearthFloor + 0.17 + 0.05 * flare, 0.16) - P;
    float d2 = dot(toL, toL);
    return (0.10 + 0.90 * max(dot(normalize(n), toL) / sqrt(d2), 0.0)) * 0.30 / (d2 + 0.055);
}

// The firebox's bricks, lit by a fire that stands still. The mesh that draws
// them carries the ratio between that light and the real one.
static float3 hearthFirebox(float2 p, float halfW, float aa) {
    HearthWall w = hearthWall(p, halfW);
    float3 P = w.at, n;
    HearthBrick b;
    float2 brick = float2(0.118, 0.043);
    if (w.which == 2) {
        b = hearthBricks(P.xz + 3.0, float2(0.118, 0.075), 400, aa * 3.0);
        b.albedo = mix(b.albedo * 0.45, float3(0.075, 0.068, 0.064),
                       0.65 + 0.5 * hearthNoise(P.xz * 14.0));                  // drifted ash
        n = w.normal + float3(b.bevel.x * 0.4, 0.0, 0.0);
    } else if (w.which == 1) {
        b = hearthBricks(float2(P.z + (p.x < 0.0 ? 5.0 : 9.0), P.y), brick, 200, aa * 2.5);
        n = w.normal + float3(0.0, b.bevel.y, b.bevel.x);
    } else {
        b = hearthBricks(P.xy, brick, 100, aa * 1.2);
        n = w.normal + float3(b.bevel, 0.0);
    }
    // Soot: heaviest straight above the fire, where years of it have gone up.
    float soot = smoothstep(0.24, 0.62, P.y + 0.10 * hearthNoise(P.xy * 6.0))
               * (1.0 - 0.35 * smoothstep(0.1, 0.45, fabs(P.x)));
    float3 albedo = mix(b.albedo, float3(0.030, 0.025, 0.023), 0.30 + 0.62 * soot);
    return max(albedo, 0.0) * hearthThrow(P, n, 0.0, 0.0)
         * (1.0 - 0.75 * smoothstep(0.50, 0.70, p.y));      // the throat swallows the light
}

// ---- the wood ----

// What stands in front of the firebox's walls. Its cracks and coals glow by
// themselves, and it stands between the sheets of flame rather than behind
// them.
struct HearthWood {
    float3 fire;    // sent back for each unit of firelight
    float sheets;   // how many sheets of flame are in front: none for the andirons, all three for the walls
    float ember;    // glow: of the cracks in a log, or of a coal
    float ash;      // the coals' gray skin; for an andiron, what the room lights
    float phase;    // when a coal pulses; for an andiron, how yellow its metal is
    float patch;    // where the bed runs hot, ±
};

// With fewer sheets of flame than this in front of it, a pixel is lit as wood.
// Otherwise it is a wall or a coal.
constant float kHearthWoodSheets = 2.5;

static HearthWood hearthCover(HearthWood under, HearthWood over, float cover) {
    under.fire = mix(under.fire, over.fire, cover);
    under.sheets = mix(under.sheets, over.sheets, cover);
    under.ember = mix(under.ember, over.ember, cover);
    under.ash = mix(under.ash, over.ash, cover);
    under.phase = mix(under.phase, over.phase, cover);
    under.patch = mix(under.patch, over.patch, cover);
    return under;
}

// What still shows of `w` along the outline of a log or an andiron that leaves
// so many sheets of flame in front of the pixel. Once that pixel is lit as wood
// a coal in it glows like a crack, which is brighter, so without a correction
// the outline would be a thin bright line.
static HearthWood hearthBehind(HearthWood w, float sheets) {
    if (sheets < kHearthWoodSheets && w.sheets >= kHearthWoodSheets) {
        w.ember *= 0.4;
        w.ash = 0.0;
    }
    return w;
}

// One split log from a to b, painted over `w`. `cut` marks which end shows its
// rings (+1 for b, −1 for a). `sheets` is how many flames burn in front of it.
static HearthWood hearthLog(HearthWood w, float2 p, float2 a, float2 b, float r, float cut, int seed,
                            float sheets, float aa) {
    float2 ba = b - a;
    float len = length(ba);
    float2 dir = ba / len;
    float2 rel = p - a;
    float along = dot(rel, dir);
    float across = dot(rel, float2(-dir.y, dir.x));
    if (fabs(across) > r * 1.5 || along < -r || along > len + r) { return w; }

    float knots = hearthNoise(float2(along * 9.0 + float(seed), across * 6.0));
    float rr = r * (1.0 + 0.10 * knots);
    // the sawn end, an ellipse because we see it nearly side-on
    float endAt = cut > 0.0 ? len : 0.0;
    float2 e = float2((along - endAt) / 0.36, across);
    float endD = length(e) - rr;
    float side = max(fabs(across) - rr, max(-along, along - len));
    // the far end, broken off rather than sawn
    float splinter = 0.40 + 0.35 * hearthNoise(float2(across * 60.0, float(seed)));
    float2 fe = float2((along - (len - endAt)) / splinter, across);
    float mask = aaFill(min(side, min(endD, length(fe) - rr)), aa);
    if (mask <= 0.0) { return w; }

    float s = clamp(across / rr, -1.0, 1.0);
    float facing = sqrt(max(1.0 - s * s, 0.0));
    // bark: ridges running along the log, crossed by fewer, deeper splits
    float2 bark = float2(along * 13.0 + float(seed) * 5.0, asin(s) * 7.0);
    float ridge = hearthNoise(bark) + 0.5 * hearthNoise(bark * float2(2.3, 2.7));
    float split = hearthNoise(float2(along * 34.0 + float(seed), asin(s) * 3.2));
    float char_ = smoothstep(-0.25, 0.55, hearthNoise(float2(along * 5.0 + float(seed), s * 1.5)) + 0.35);
    float3 wood = mix(float3(0.115, 0.072, 0.045), float3(0.022, 0.018, 0.016), char_);
    wood *= 0.75 + 0.9 * ridge;
    wood = mix(wood, float3(0.30, 0.28, 0.26), smoothstep(0.55, 1.0, s + 0.5 * ridge) * 0.40);  // ash

    // Fire above and behind catches the top; coals catch the belly.
    float top = smoothstep(0.0, 1.0, s + 0.25 * ridge);
    float belly = smoothstep(0.1, -1.0, s);
    HearthWood log = {};
    log.sheets = sheets;
    log.fire = wood * (0.55 * facing + 2.6 * top * top + 1.7 * belly);
    log.fire += 0.10 * smoothstep(0.86, 1.0, s) * (0.6 + ridge);

    // Cracks that glow from inside, brighter in some places than others.
    float seat = smoothstep(-0.20, 0.35, hearthNoise(float2(along * 7.0 - float(seed), s * 1.8 + 5.0)));
    float crack = smoothstep(0.075, 0.0, fabs(ridge * 0.7 + split * 0.6)) * char_ * (0.15 + 0.85 * seat);
    log.ember = crack * (0.35 + 0.65 * belly + 0.3 * facing);

    if (endD < aa) {
        float rings = length(e) / rr;
        float ring = 0.5 + 0.5 * sin(rings * 34.0 + 5.0 * hearthNoise(e * 40.0));
        float3 face = mix(float3(0.34, 0.21, 0.115), float3(0.20, 0.115, 0.06), ring * 0.7);
        face = mix(face, float3(0.05, 0.035, 0.028), smoothstep(0.80, 0.98, rings));
        face *= (0.75 + 0.5 * hearthNoise(e * 90.0)) * (0.65 + 0.55 * s);
        float sawn = aaFill(endD, aa);
        log.fire = mix(log.fire, max(face, 0.0), sawn);
        log.ember *= 1.0 - sawn;
    }
    log.fire = max(log.fire, 0.0) * 1.1;
    return hearthCover(hearthBehind(w, mix(w.sheets, sheets, mask)), log, mask);
}

// The bed of coals under the grate.
static HearthWood hearthCoals(HearthWood w, float2 p, float halfW, float aa) {
    float bed = 0.186 + 0.016 * hearthNoise(float2(p.x * 11.0, 4.0))
              + 0.010 * hearthNoise(float2(p.x * 31.0, 8.0))
              + 0.018 * (1.0 - pow(p.x / (halfW * 0.72), 2.0));
    float d = p.y - bed;
    if (d > 0.03 || fabs(p.x) > halfW * 0.95) { return w; }
    float mask = aaFill(d, aa * 2.0) * smoothstep(halfW * 0.92, halfW * 0.70, fabs(p.x));

    // Lumps, from the nearest of a jittered grid of centers. The grid tightens
    // toward the back, which is what lays the bed down flat.
    float2 g = float2(p.x * 72.0, (p.y - 0.10) * 128.0);
    g += 0.55 * float2(hearthNoise(p * 110.0), hearthNoise(p * 110.0 + 40.0));
    int2 id = int2(floor(g));
    float near = 9.0, second = 9.0;
    float2 pick = float2(0.0), to = float2(0.0);
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            int2 c = id + int2(i, j);
            float2 o = float2(hearthHash(c), hearthHash(c + 91));
            float2 v = float2(c) + 0.10 + 0.80 * o - g;
            float l = length(v);
            if (l < near) { second = near; near = l; pick = o; to = v; } else { second = min(second, l); }
        }
    }
    float gap = smoothstep(0.0, 0.50, second - near);
    // The fire shows through the gaps. The lumps themselves are skinned in
    // ash, lit from above, and only some are hot enough to glow through it.
    float crownLit = smoothstep(0.7, -0.7, to.y);
    HearthWood coal = {};
    coal.sheets = 3.0;
    coal.ember = mix(1.45, (0.10 + 0.75 * smoothstep(0.45, 1.0, pick.x))
                         * (0.75 + 0.9 * hearthNoise(p * float2(160.0, 240.0))), gap);
    coal.ash = mix(0.030, 0.17, pick.y * crownLit) * gap;
    w = hearthCover(w, coal, mask);
    // A lump pulses as one, however thin the bed is where it lies.
    w.phase = fract(pick.x * 7.0 + 0.75);
    w.patch = 0.5 * hearthNoise(float2(p.x * 23.0, p.y * 40.0));
    return w;
}

// ---- the wall ----

// Brick around the opening, the mantel, the plaster above it.
//
// The fire can't shine straight onto the wall it is set into. What does is the
// light coming back up off the slab, so the brick is brightest low down and
// near the opening, and the mantel is lit from underneath.
static HearthSurface hearthFace(float2 p, float halfW, float aa) {
    HearthSurface s;
    if (p.y > kHearthMantelHi) {
        // painted plaster above, with only the candles and the bulbs on it
        float3 paint = float3(0.150, 0.205, 0.170) * (0.92 + 0.10 * hearthNoise(p * 60.0));
        s = { paint * kHearthDusk * 2.6, paint * 0.10 };
        return hearthShade(s, 0.60 + 0.40 * smoothstep(kHearthMantelHi, kHearthMantelHi + 0.03, p.y));
    }
    if (p.y > kHearthMantelLo) {
        // the mantel: one oak beam, top edge catching the room, the underside
        // catching the hearth
        float v = (p.y - kHearthMantelLo) / (kHearthMantelHi - kHearthMantelLo);
        float grain = hearthNoise(float2(p.x * 3.2, p.y * 88.0) + hearthNoise(p * 7.0) * 1.4);
        float fine = hearthNoise(float2(p.x * 16.0, p.y * 390.0));
        float3 oak = mix(float3(0.205, 0.112, 0.055), float3(0.105, 0.054, 0.027),
                         smoothstep(-0.35, 0.45, grain)) * (0.90 + 0.35 * fine);
        float reach = exp(-pow(p.x / (halfW * 1.5), 2.0));
        s = {
            oak * kHearthDusk * (1.7 + 2.6 * smoothstep(0.86, 0.97, v)),
            oak * reach * (0.22 + 1.10 * exp(-v * 4.5))
        };
        // a routed groove
        return hearthShade(s, 1.0 - 0.55 * smoothstep(0.014, 0.0, fabs(v - 0.80) * 0.08));
    }
    // brick: courses, with a ring of upright bricks around the arch
    HearthBrick b;
    const float ringW = 0.066;
    float2 circle = hearthArch(halfW);
    float R = circle.y;
    float2 rq = p - float2(0.0, circle.x);
    float rad = length(rq) - R;
    float arc = atan2(rq.x, rq.y);
    if (rad > 0.0 && rad < ringW && p.y > kHearthSpring - 0.01
        && fabs(arc) < asin(min(halfW / R, 1.0)) + 0.018) {
        // a single course: no half-brick offset and no joint across it
        float cell = (arc * R + 0.0205) / 0.041;
        b = hearthBricks(float2(cell * 0.041, rad), float2(0.041, ringW * 2.0), 900, aa);
        float2 f = float2((fract(cell) - 0.5) * 0.041, rad - ringW * 0.5);
        float d = sdRoundBox(f, float2(0.0165, ringW * 0.5 - 0.0035), 0.004)
                + 0.0014 * hearthNoise(p * 95.0);
        b.mortar = smoothstep(-aa, aa + 0.0012, d);
        float3 clay = mix(float3(0.33, 0.115, 0.066), float3(0.45, 0.185, 0.110),
                          hearthHash(int2(int(floor(cell)), 31)))
                    * (0.88 + 0.42 * hearthNoise(p * 95.0));
        b.albedo = mix(clay, float3(0.225, 0.195, 0.170) * 0.85, b.mortar);
    } else {
        b = hearthBricks(p + float2(0.059, 0.0), float2(0.118, 0.043), 0, aa);
    }
    float3 toL = float3(0.0, kHearthFloor + 0.02, -0.34) - float3(p, 0.0);
    float d2 = dot(toL, toL);
    float lambert = max(dot(normalize(float3(b.bevel, -1.0)), toL) / sqrt(d2), 0.0);
    // The arris: the opening's own edge is the one bit of the face that the
    // flames do see.
    float arris = 1.1 * exp(-max(hearthOpening(p, halfW), 0.0) * 95.0);
    s = {
        b.albedo * kHearthDusk * (1.35 + 0.6 * b.bevel.y),
        b.albedo * (lambert * 0.23 / (d2 + 0.09) + arris)
    };
    s = hearthShade(s, 1.0 - 0.72 * smoothstep(0.050, 0.0, kHearthMantelLo - p.y));     // under the shelf
    return hearthShade(s, 0.55 + 0.45 * smoothstep(0.0, 0.022, p.y - kHearthFloor));
}

// ---- the bakes ----

// The room, the slab and the walls of the firebox: a color, and in the alpha
// whatever else that part of the picture needs. For the wall that is the fire's
// share of the light (`hearthPack`), for the plaster the glow of the candles,
// for the slab how polished it is, and for the firebox some of `noise` (0…1).
static float4 hearthRoomTexel(float2 p, float noise, constant HearthLayout& at, constant VizUniforms& u) {
    float aa = 1.1 / u.resolution.y;
    float halfW = at.halfWidth;
    float corners = hearthVignette(p, u);
    float veil = hearthVeil(p);

    if (p.y < at.floorY) {
        float2 q = hearthSlabPoint(p);
        HearthBrick b = hearthBricks(float2(q.x + 0.17, q.y), float2(0.34, 0.27), 700, aa * 2.2);
        float slate = 0.75 + 0.5 * hearthNoise(q * 9.0) + 0.30 * hearthNoise(q * 44.0);
        float3 stone = mix(float3(0.215, 0.200, 0.190) * slate, float3(0.070, 0.062, 0.058), b.mortar);
        float pool = hearthPool(q, halfW);
        float joint = 0.45 + 0.55 * smoothstep(0.0, 0.035, q.y);     // where it meets the wall
        HearthSurface slab = { stone * kHearthDusk * 1.1 * joint, stone * pool * joint };
        // honed, not polished
        float gloss = (1.0 - b.mortar) * (0.70 + 0.6 * hearthNoise(float2(q.x * 26.0, q.y * 5.0))) * joint;
        float left;
        HearthSurface feet = hearthAndiron(p, halfW * 0.50, aa, left);
        float onStone = 1.0 - saturate(feet.dusk.g / kHearthIron.g);
        float shine = max(gloss * left * corners / kHearthGlossRange, kHearthStoneGloss * onStone);
        slab = hearthShade(slab, left);
        // Along their outline the stone's gloss hides the mark of the iron.
        slab.dusk += feet.dusk - kHearthIron * saturate(1.0 - shine / kHearthStoneGloss);
        slab.fire += feet.fire + veil;
        // The stone comes out exactly, because `holidaysSlabVertex` adds up its
        // two lights the same way. The veil and the outline of the feet come out
        // right when the fire's light is `kHearthReference`.
        float3 color = (slab.dusk + slab.fire * kHearthReference)
                     / (kHearthDusk * 1.1 + kHearthReference * pool);
        return float4(color * corners / kHearthSlabRange, shine);
    }
    if (fabs(p.x) < halfW && hearthArchDistance(p, halfW) < -1.2 * aa) {
        int kind = p.x < 0.0 ? 0 : 1;
        float2 q = p - hearthSockAt(float2(0.0), kind);
        // with a margin, because the picture is read between its pixels
        bool sock = all(q > kHearthSockLo - aa) && all(q < kHearthSockHi + aa);
        if (sock && u.p[kHolidaysDecor] > 0.5 && hearthHooks(at, u).last >= 0.0) {
            return hearthCloth(q, kind, aa);
        }
        // Only the top four of the 256 values an alpha has. The GPU compresses
        // its textures, and noise over all of them would undo that.
        return float4(hearthFirebox(p, halfW, aa) * corners, 1.0 - floor(noise * 4.0) / 255.0);
    }

    HearthSurface s = hearthFace(p, halfW, aa);
    float candles = 0.0;
    if (u.p[kHolidaysDecor] > 0.5) {
        for (int n = 0; n < kHearthCandles && p.y > at.shelfY; n++) {
            HearthCandle c = hearthCandle(n, u);
            if (!c.there) { continue; }
            float2 q = p - float2(c.x, kHearthMantelHi);
            float across = q.x / kHearthCandleW;
            HearthSurface wax = { float3(0.78, 0.71, 0.58)
                                  * (0.085 + 0.075 * sqrt(max(1.0 - across * across, 0.0))), float3(0.0) };
            s = hearthCover(s, wax, aaFill(hearthCandleWax(q, c.tall), aa));
            candles += hearthCandleHalo(q, c.tall);
        }
        s = hearthCuffs(s, p, aa, at, u);
        s = hearthGarland(s, p, aa);
    }
    s.fire += veil;
    s = hearthShade(s, corners);
    if (p.y > at.shelfY) {
        return float4(hearthColor(s, kHearthPlasterShare), sqrt(candles * corners / kHearthCandleRange));
    }
    return hearthPack(s);
}

fragment float4 holidaysRoomBake(FSQuadOut in [[stage_in]],
                                 constant VizUniforms& u [[buffer(0)]],
                                 constant HearthLayout& at [[buffer(4)]]) {
    float2 p = hearthPoint(in.position.xy, u);
    int2 pixel = int2(in.position.xy);
    float4 texel = hearthRoomTexel(p, hearthHash(pixel + 4099), at, u);
    // Up to a step of noise either way, which the light then carries into the
    // picture: the plaster and the soot are long dark gradients, which band.
    // The steps of an sRGB texture grow with the value.
    float grain = hearthHash(pixel) - 0.5;
    texel.rgb += grain * (0.0006 + 0.0133 * sqrt(max(texel.rgb, 0.0)));
    if (p.y > at.shelfY) { texel.a += grain * 2.0 / 255.0; }
    return texel;
}

struct HearthWoodTexel {
    float4 lit [[color(0)]];    // what it does with the firelight; how many sheets of flame are in front
    float4 glow [[color(1)]];   // its own light: `HearthWood`'s ember, ash, phase, patch
};

// The coals, the logs and the andirons, over the bottom of the firebox.
fragment HearthWoodTexel holidaysWoodBake(FSQuadOut in [[stage_in]],
                                          constant VizUniforms& u [[buffer(0)]],
                                          constant HearthLayout& at [[buffer(4)]]) {
    float aa = 1.1 / u.resolution.y;
    float2 p = hearthPoint(in.position.xy + at.woodOrigin, u);
    float halfW = at.halfWidth;
    float fireW = halfW * 0.72;

    HearthWood w = {};
    w.fire = hearthFirebox(p, halfW, aa);
    w.sheets = 3.0;
    w = hearthCoals(w, p, halfW, aa);
    w = hearthLog(w, p, float2(-fireW * 0.80, 0.284), float2(fireW * 0.74, 0.270), 0.040, 1.0, 3, 2.0, aa);
    w = hearthLog(w, p, float2(-fireW * 0.54, 0.312), float2(fireW * 0.60, 0.346), 0.035, -1.0, 8, 1.0, aa);
    w = hearthLog(w, p, float2(-fireW * 0.88, 0.226), float2(fireW * 0.90, 0.236), 0.045, -1.0, 14, 1.0, aa);

    float left;
    HearthSurface andiron = hearthAndiron(p, halfW * 0.50, aa, left);
    // Along its outline only the share `left` of the flames in front of what is
    // behind it should show. Down by the coals most of their light is the front
    // sheet's, and up at the balls it is the last one's.
    float sheets = w.sheets * (p.y > 0.3 ? sqrt(left) : left);
    w = hearthBehind(w, sheets);
    w.fire = w.fire * left + andiron.fire;
    w.sheets = sheets;
    w.ember *= left;
    w.ash = w.ash * left + dot(andiron.dusk, float3(0.36));
    // Iron is gray and brass is not, and a highlight on brass is halfway.
    float yellow = 1.44 * (1.0 - andiron.dusk.b / max(andiron.dusk.r, 1e-3));
    w.phase = mix(saturate(yellow), w.phase, left);

    float corners = hearthVignette(p, u);
    HearthWoodTexel out;
    out.lit = float4(w.fire * corners / kHearthWoodRange, w.sheets / 3.0);
    out.glow = float4(w.ember * corners / kHearthEmberRange, w.ash * corners / kHearthAshRange,
                      w.phase, 0.5 + w.patch);
    return out;
}

// One tile of `hearthNoise` for `hearthLick`, repeating both ways.
fragment float4 holidaysNoiseBake(FSQuadOut in [[stage_in]]) {
    float2 p = in.uv * float(kHearthTile);
    float2 fl = floor(p);
    float2 f = p - fl;
    float2 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float4 n;
    for (int k = 0; k < 4; k++) {
        int2 i = int2(fl), j = (i + 1) & (kHearthTile - 1);
        i.x += 1000 * k;
        j.x += 1000 * k;
        n[k] = mix(mix(hearthCorner(i, f),
                       hearthCorner(int2(j.x, i.y), f - float2(1.0, 0.0)), w.x),
                   mix(hearthCorner(int2(i.x, j.y), f - float2(0.0, 1.0)),
                       hearthCorner(j, f - float2(1.0, 1.0)), w.x), w.y);
    }
    return n;
}

// ---- the flames ----

// Three sheets of flame, worked out together: x is the one licking up round the
// front of the wood, y the one between the logs, z the big one behind them.
constant float3 kHearthSheetBase = float3(0.190, 0.282, 0.250);     // height of the wood it burns from
constant float3 kHearthSheetReach = float3(0.150, 0.340, 0.420);    // its full height above that
constant float3 kHearthSheetWidth = float3(0.95, 0.92, 1.00);       // of the fire's
constant half3 kHearthSheetGaps = half3(0.75h, 0.40h, 0.0h);        // how far it breaks up into licks
constant half3 kHearthSheetLight = half3(0.95h, 0.80h, 0.85h);
constant half3 kHearthSheetHides = half3(0.50h, 0.60h, 0.75h);      // how much of what is behind it

// The light of the flames, as seen from each depth that something can stand at.
// Slice 0 is in front of them all, where there is only the veil on the lens;
// the others are behind one sheet, two, and all three. In rgb what the light
// leaves dark (`hearthDark`), in a how much of what stands there shows through.
kernel void holidaysFlames(uint2 gid [[thread_position_in_grid]],
                           uint2 size [[threads_per_grid]],
                           constant VizUniforms& u [[buffer(0)]],
                           constant float* st [[buffer(3)]],
                           constant HearthLayout& at [[buffer(4)]],
                           texture2d<half> tile [[texture(0)]],
                           texture3d<half, access::write> sheets [[texture(1)]]) {
    float2 uv = (float2(gid) + 0.5) / float2(size);
    float2 p = float2((uv.x * 2.0 - 1.0) * at.halfWidth, mix(kHearthTop, at.floorY, uv.y));
    float clock = st[kHearthClock];
    float height = u.p[kHolidaysHeight];
    float fireW = at.halfWidth * 0.72;
    // Above 1 it does a third as much, or the small licks flash.
    float wished = u.p[kHolidaysFlicker];
    half flick = half((min(wished, 1.0) + 0.3 * max(wished - 1.0, 0.0)) * (1.0 - 0.45 * u.reduceMotion));
    int scheme = int(u.p[kHolidaysColor] + 0.5);

    // The veil on the lens, and the glow of the flames in the smoky air around
    // them. That glow is in front of the walls but behind the coals, and the last
    // slice is for both, so it ends at the top of the bed, as far out as there is
    // one.
    half corners = half(hearthVignette(p, u));
    half3 lamp = half3(hearthLight(p.x, clock, u) * hearthPower(st, u)) * corners;
    half3 veilLight = lamp * half(hearthVeil(p));
    float2 gq = (p - float2(st[kHearthLean] * 0.05, 0.30))
              / float2(fireW * 1.05, 0.26 * (0.6 + 0.4 * height));
    float bed = 0.186 + 0.018 * (1.0 - pow(p.x / fireW, 2.0));
    float coals = smoothstep(0.020, -0.010, p.y - bed)
                * smoothstep(at.halfWidth * 0.92, at.halfWidth * 0.70, fabs(p.x));
    half3 haze = lamp * half(0.16 * exp(-dot(gq, gq) * 1.25) * (1.0 - coals));

    float3 y = p.y - kHearthSheetBase;
    float3 reach = kHearthSheetReach * height;

    // If the noise only scrolled up its small tile, the same fire would be back in
    // about a minute. So the layers that shape it drift sideways too, too slowly
    // to show beside their climb. Each crosses the tile a whole number of times
    // while the clock goes round once, and no two of those numbers share a factor,
    // or that pair would line up again early.
    float drift = clock / float(kHearthTile);

    // The fire wanders, more the higher it gets, and leans toward whichever
    // side is burning harder.
    float lift = clamp(y.z / reach.z, 0.0, 1.6);
    half sway = hearthLick(tile, float2(p.x * 2.6 + 11.0 + drift * 3.0, p.y * 2.2 - clock * 1.25)).r;
    half curl = hearthLick(tile, float2(p.x * 7.0 - 11.0, p.y * 5.0 - clock * 2.0 + 9.0)).g;
    float qx = p.x + float((sway * 0.105h + curl * 0.040h) * flick) * smoothstep(0.0, 0.75, lift)
             - st[kHearthLean] * 0.05 * lift;

    // Tongues: noise stretched along the flame and scrolled up it. Each octave
    // climbs at its own speed, the finer the slower, so small licks fall behind
    // the big shapes instead of riding on them.
    float3 fx = qx / (fireW * kHearthSheetWidth);
    float2 n = float2(qx * 10.0, p.y * 3.4);
    half3 t1 = hearthLick(tile, float2(n.x + drift * 7.0, n.y - clock * 2.5)).xyz;
    half3 t2 = hearthLick(tile, float2(n.x * 2.0 + 17.0 - drift * 5.0, n.y * 2.0 - clock * 4.0)).xyz;
    half3 t3 = hearthLick(tile, float2(n.x * 4.0 + 41.0, n.y * 3.6 - clock * 6.5)).xyz;
    half3 t4 = hearthLick(tile, float2(n.x * 7.5 - 23.0, n.y * 6.0 - clock * 9.0)).xyz;
    // The faster they pass, the less they differ, and the less light a beat adds to them, or
    // what passes a spot flashes. In a pure red it does that sooner, see MildRed.h.
    half slower = half(1.0 / max(st[kHearthPace] * st[kHearthPace], 1.0)) * (scheme == 1 ? 0.7h : 1.0h);
    half3 tongues = (t1 * 1.05h + t2 * 0.72h + (t3 * 0.42h + t4 * 0.20h) * flick) * slower;

    // What this strip was burning when the gas now at this height left the
    // logs: the fuel history, read further back the higher we are. Floored
    // where the 0.8 s of history still reaches the top of the flame; any slower
    // and everything above the oldest row would move as one block.
    //
    // One reading does for all three sheets, which leave the wood within a
    // tenth of a second of each other. The gas climbs unevenly, as its tongues
    // do, or every kick would go up the fire as a level line.
    float climb = max(y.z, 0.0) * (1.0 + float(t1.z));
    half fuel = half(hearthFuel(st, fx.z, climb / (0.95 * max(st[kHearthPace], 0.55))));
    half3 crown = half3(1.0 - 0.55 * fx * fx);          // tallest in the middle
    half3 v = half3(y / max(reach * float3(crown * (0.34h + 0.80h * fuel)), 0.02));

    half3 heat = 1.0h - v + tongues * (0.30h + 0.85h * clamp(v, 0.0h, 1.2h));
    heat -= 2.6h * smoothstep(0.66h, 1.12h, abs(half3(fx)));
    half3 gaps = hearthLick(tile, float2(p.x * 8.0 + drift, 2.0 - clock * 0.5)).xyz;
    heat -= kHearthSheetGaps * (0.75h + 2.2h * gaps);
    // Burn out before 1.9 times the reach, however long the tongue.
    heat -= 1.6h * smoothstep(1.35h, 1.9h, half3(y / reach));
    heat *= smoothstep(-0.045h, 0.02h, half3(y));

    // Flames are sheets, not solids: bright where the sheet turns edge-on,
    // which is near its outline, and thinner through the middle.
    half3 body = smoothstep(0.0h, 0.20h, heat);
    half3 strands = hearthLick(tile, float2(qx * 34.0 + float(t1.z) * 2.2, p.y * 5.0 - clock * 4.5)).xyz;
    half3 veil = 0.80h + 0.20h * smoothstep(0.5h, 0.1h, abs(t2 + 0.5h * t1))
               - 0.45h * smoothstep(0.0h, 0.42h, strands + 0.4h * t3);
    // Gas has to climb a little before it burns: a flame is thin and dark
    // where it leaves the wood, not at its brightest.
    half3 lit = smoothstep(-0.02h, 0.085h, half3(y) + 0.05h * strands);
    half3 hot = smoothstep(0.42h, 1.20h, heat + 0.18h * fuel) * (0.72h + 0.28h * veil)
              * (0.25h + 0.75h * lit);
    half3 warm = smoothstep(0.0h, 0.34h, heat);
    half3 gain = body * veil * (0.45h + 0.55h * lit)
               * (0.70h + 0.55h * fuel + 0.35h * half(st[kHearthFlare]) * slower)
               * kHearthSheetLight * corners * half(hearthIntro(u));
    half3 through = 1.0h - body * (0.45h + 0.4h * hot) * kHearthSheetHides;

    HearthHue here = hearthHue(0.0, 0.0, u), there = hearthHue(1.0, 0.0, u);
    half3 edge = half3(here.edge), mid = half3(here.body), core = half3(here.core);
    if (scheme == 1 || scheme == 2) {
        half side = half(hearthSide(p, clock));
        edge = mix(edge, half3(there.edge), side);
        mid = mix(mid, half3(there.body), side);
        core = mix(core, half3(there.core), side);
    }
    half3 light = veilLight;
    half shown = 1.0h;
    sheets.write(half4(hearthDark(veilLight), 1.0h), uint3(gid, 0));
    for (int k = 0; k < 3; k++) {
        if (scheme == 5) {
            HearthHue hue = hearthHue(0.0, 0.30 + 0.35 * fx[k] + 0.30 * float(v[k]), u);
            edge = half3(hue.edge);
            mid = half3(hue.body);
            core = half3(hue.core);
        }
        half3 col = mix(edge * 0.9h, mid * 1.55h, warm[k]);
        col = mix(col, core * 2.5h, hot[k]);
        light += col * gain[k] * shown;
        shown *= through[k];
        if (k == 2) { light += haze * shown; }
        sheets.write(half4(hearthDark(light), shown), uint3(gid, k + 1));
    }
}

// ---- the picture ----

// Where the corners of the room's cells are: in column i, at this height…
static float2 hearthCell(int i, float y, constant HearthLayout& at, constant VizUniforms& u) {
    return hearthSnap(float2((float(i) / at.columns - 0.5) * u.resolution.x / u.resolution.y, y), u);
}

// …and the same for a mesh over the opening, which has to reach both jambs
// even where they stand on odd pixels.
static float2 hearthBoxCell(int i, int columns, float y, constant HearthLayout& at, constant VizUniforms& u) {
    float x = (2.0 * float(i) / float(columns) - 1.0) * at.halfWidth;
    float2 p = hearthSnap(float2(x, y), u);
    return i == 0 || i == columns ? float2(x, p.y) : p;
}

// One string light. Each bulb belongs to a band, so the strand is a spectrum
// that happens to be hung on a garland. The shared Palette colors it.
struct HearthBulb {
    float2 at;
    float3 tint;
    float on;
};
static HearthBulb hearthBulb(int n, constant float* bands, constant float* st,
                             constant HearthLayout& at, constant VizUniforms& u) {
    int2 id = int2(n, 5);
    float h = hearthHash(id), h2 = hearthHash(id + 77);
    HearthBulb b;
    b.at = float2((float(n) + 0.5 + 0.35 * (h - 0.5)) * at.bulbSpacing, 0.0);
    b.at.y = hearthGarlandY(b.at.x) + (h2 - 0.5) * 0.034;
    // The raw bands have no damped copy, so under Reduce Motion a bulb follows
    // a strip of the fire instead: `HearthFire` has already slowed those to a
    // swell (and scaled them by the sensitivity).
    float heard = u.reduceMotion > 0.5 ? st[kHearthFuel + int(h * float(kHearthLanes - 1))]
                                       : bandAt(bands, h) * u.sensitivity;
    float e = clamp(heard * 1.1, 0.0, 1.2);
    // half the strand answers the hi-hats, the other half the beat
    float hit = h2 > 0.5 ? u.trebleBeat : st[kHearthFlare];
    float idle = 0.34 + 0.10 * sin(6.28318 * (h * 9.0 + st[kHearthClock] * 0.25));
    b.on = idle + 0.95 * e * e + 0.45 * hit;
    b.tint = cosPalette(fract(float(n) * 0.381966), u);
    b.tint = max(mix(float3(dot(b.tint, float3(0.333))), b.tint, 1.25), 0.0);
    return b;
}

// A bulb's glow is a point too sharp for a mesh to carry, on a skirt too wide
// to draw a quad for. This is the skirt, rounded off inside `kHearthBulbReach`:
// the meshes carry it, and `holidaysBulbFragment` adds the difference, which
// reaches zero there.
constant float kHearthBulbReach = 0.028;
constant float kHearthBulbFade = 36.0;
static float hearthBulbSkirt(float d) {
    float r = d / kHearthBulbReach;
    const float inner = kHearthBulbFade * kHearthBulbReach;
    return 0.17 * (r > 1.0 ? exp(-kHearthBulbFade * d) : exp(-inner) * (1.0 + 0.5 * inner * (1.0 - r * r)));
}

// The light the bulbs throw on what is around them.
static float3 hearthGlow(float2 p, constant float* bands, constant float* st,
                         constant HearthLayout& at, constant VizUniforms& u) {
    float3 glow = float3(0.0);
    int nearest = int(floor(p.x / at.bulbSpacing));
    for (int k = -2; k <= 2 && u.p[kHolidaysDecor] > 0.5; k++) {
        HearthBulb b = hearthBulb(nearest + k, bands, st, at, u);
        glow += b.tint * b.on * hearthBulbSkirt(length((p - b.at) * float2(1.25, 1.0)));
    }
    return glow * hearthVignette(p, u) * hearthIntro(u);
}

// How a candle is burning: with the fire's flicker, and dipping when the
// hi-hats land.
static float hearthCandleGust(int seed, constant float* st) {
    return hearthNoise(float2(float(seed) * 3.7, -st[kHearthClock] * 1.5));
}
static float hearthCandleOn(float gust, constant VizUniforms& u) {
    return 0.85 + 0.35 * gust * u.p[kHolidaysFlicker] - 0.22 * u.trebleBeat + 0.25 * u.level;
}
static HearthHue hearthCandleHue(HearthCandle c, constant VizUniforms& u) {
    return hearthHue(hearthHash(int2(c.seed, 3)) > 0.5 ? 1.0 : 0.0, 0.25 + c.x * 0.5, u);
}

struct HearthWallOut {
    float4 position [[position]];
    half3 lamp;     // the firelight here, less the room's own light
    half3 glow;     // light from the bulbs
};

// Everything between the slab and the top of the mantel, the opening included:
// the firebox's own mesh is drawn over it, and an Apple GPU never shades a
// pixel that something opaque will hide.
vertex HearthWallOut holidaysWallVertex(uint vid [[vertex_id]],
                                        uint row [[instance_id]],
                                        constant VizUniforms& u [[buffer(0)]],
                                        constant float* bands [[buffer(1)]],
                                        constant float* st [[buffer(3)]],
                                        constant HearthLayout& at [[buffer(4)]]) {
    int r = int(row + (vid & 1u));
    // One row takes in all the brick the bulbs don't reach.
    float y = r == 0 ? at.floorY : mix(0.58, at.shelfY, float(r - 1) / float(kHearthWallRows - 1));
    float2 p = hearthCell(int(vid >> 1), y, at, u);

    float3 lamp = hearthLight(p.x, st[kHearthClock], u) * hearthPower(st, u);
    HearthWallOut out;
    out.position = hearthClip(p, u);
    out.lamp = half3((lamp - kHearthDusk * hearthIntro(u)) * kHearthRoomRange);
    out.glow = row == 0 ? half3(0.0h) : half3(hearthGlow(p, bands, st, at, u));
    return out;
}

fragment half4 holidaysWallFragment(HearthWallOut in [[stage_in]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    texture2d<half, access::read> room [[texture(0)]]) {
    half4 s = room.read(uint2(in.position.xy));
    half3 dusk = half3(kHearthDusk * kHearthRoomRange) * half(hearthIntro(u));
    return half4(1.0h - hearthDark(s.rgb * (dusk + s.a * s.a * in.lamp) + in.glow), 1.0h);
}

struct HearthPlasterOut {
    float4 position [[position]];
    half3 light;
    half3 candles;
    half3 glow;
};

// The wall above the mantel, and what stands on it.
vertex HearthPlasterOut holidaysPlasterVertex(uint vid [[vertex_id]],
                                              uint row [[instance_id]],
                                              constant VizUniforms& u [[buffer(0)]],
                                              constant float* bands [[buffer(1)]],
                                              constant float* st [[buffer(3)]],
                                              constant HearthLayout& at [[buffer(4)]]) {
    float y = mix(at.shelfY, 1.0, float(row + (vid & 1u)) / float(kHearthPlasterRows));
    float2 p = hearthCell(int(vid >> 1), y, at, u);

    // Each candle burns in its own way. The bake has the sum of their glows, so
    // the color it takes here is theirs in proportion to how near they are.
    float3 color = float3(0.0);
    float total = 1e-6;
    for (int n = 0; n < kHearthCandles; n++) {
        HearthCandle c = hearthCandle(n, u);
        if (!c.there) { continue; }
        HearthHue hue = hearthCandleHue(c, u);
        float on = hearthCandleOn(hearthCandleGust(c.seed, st), u);
        float share = hearthCandleHalo(p - float2(c.x, kHearthMantelHi), c.tall);
        color += (hue.body * 0.75 + hue.core * 0.25) * on * share;
        total += share;
    }
    float3 lamp = hearthLight(p.x, st[kHearthClock], u) * hearthPower(st, u);
    HearthPlasterOut out;
    out.position = hearthClip(p, u);
    out.light = half3(mix(kHearthDusk * hearthIntro(u), lamp, kHearthPlasterShare) * kHearthRoomRange);
    out.candles = half3(color / total * kHearthCandleRange * hearthIntro(u));
    out.glow = half3(hearthGlow(p, bands, st, at, u));
    return out;
}

fragment half4 holidaysPlasterFragment(HearthPlasterOut in [[stage_in]],
                                       texture2d<half, access::read> room [[texture(0)]]) {
    half4 s = room.read(uint2(in.position.xy));
    return half4(1.0h - hearthDark(s.rgb * in.light + s.a * s.a * in.candles + in.glow), 1.0h);
}

struct HearthSlabOut {
    float4 position [[position]];
    half3 light;
    half3 smear;    // the flames, reflected
};

vertex HearthSlabOut holidaysSlabVertex(uint vid [[vertex_id]],
                                        uint row [[instance_id]],
                                        constant VizUniforms& u [[buffer(0)]],
                                        constant float* st [[buffer(3)]],
                                        constant HearthLayout& at [[buffer(4)]]) {
    // The rows crowd toward the wall, where the light falls off fastest.
    float down = pow(float(row + (vid & 1u)) / float(kHearthSlabRows), 1.3);
    float2 p = hearthCell(int(vid >> 1), at.floorY * (1.0 - down), at, u);
    float2 q = hearthSlabPoint(p);
    float clock = st[kHearthClock];
    float power = hearthPower(st, u);

    // The flames show in the slab as a long soft smear, which is the fuel under
    // this point drawn out along the floor.
    float smear = hearthFuel(st, q.x / (at.halfWidth * 0.72), 0.05 + q.y * 0.4);
    HearthHue hue = hearthHue(hearthSide(float2(q.x, 0.25), clock), 0.3 + 0.5 * q.x, u);
    HearthSlabOut out;
    out.position = hearthClip(p, u);
    float3 pool = hearthLight(p.x, clock, u) * power * hearthPool(q, at.halfWidth);
    out.light = half3((kHearthDusk * 1.1 * hearthIntro(u) + pool) * kHearthSlabRange);
    out.smear = half3(hue.body * (0.35 + smear) * power * exp(-q.y * 3.4)
                      * exp(-pow(q.x / (at.halfWidth * 0.70), 4.0)) * 0.55 * kHearthGlossRange);
    return out;
}

fragment half4 holidaysSlabFragment(HearthSlabOut in [[stage_in]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    texture2d<half, access::read> room [[texture(0)]]) {
    half4 s = room.read(uint2(in.position.xy));
    half feet = saturate(1.0h - s.a / half(kHearthStoneGloss));
    half3 light = s.rgb * in.light + s.a * in.smear + feet * half3(kHearthIron * hearthIntro(u));
    return half4(1.0h - hearthDark(light), 1.0h);
}

// Where p is in the flames' textures.
static float2 hearthSheetPoint(float2 p, constant HearthLayout& at) {
    return float2(p.x / at.halfWidth * 0.5 + 0.5, (kHearthTop - p.y) / (kHearthTop - at.floorY));
}

// How the light on the firebox's walls differs from the still fire their bake
// was lit by: the flames lean, flare up, and ripple.
static float hearthStir(float2 p, constant float* st, constant VizUniforms& u, constant HearthLayout& at) {
    HearthWall w = hearthWall(p, at.halfWidth);
    float ripple = 1.0 + 0.22 * u.p[kHolidaysFlicker]
                 * hearthNoise(float2(w.at.x * 3.0, w.at.y * 3.0 - st[kHearthClock] * 2.0));
    return ripple * hearthThrow(w.at, w.normal, st[kHearthLean], st[kHearthFlare])
         / hearthThrow(w.at, w.normal, 0.0, 0.0);
}

struct HearthBoxOut {
    float4 position [[position]];
    float2 sheet;
    half3 lamp;
    float edge;     // distance to the arch, in pixels' worth of softening
};

// The firebox's walls, up to just short of the arch…
vertex HearthBoxOut holidaysBoxVertex(uint vid [[vertex_id]],
                                      uint row [[instance_id]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      constant float* st [[buffer(3)]],
                                      constant HearthLayout& at [[buffer(4)]]) {
    int r = int(row + (vid & 1u));
    float2 circle = hearthArch(at.halfWidth);
    float aa = 1.1 / u.resolution.y;
    float2 p = hearthBoxCell(int(vid >> 1), kHearthBoxColumns,
                             mix(at.floorY, 0.58, float(r) / float(kHearthBoxRows - 1)), at, u);
    float inner = circle.x + sqrt(max(pow(circle.y - 2.0 * aa, 2.0) - p.x * p.x, 0.0));
    HearthBoxOut out;
    if (int(row) < kHearthBoxRows) {
        p.y = r == kHearthBoxRows ? inner : min(p.y, inner);
        out.edge = 0.0;
    } else {
        // …and in one last row the arch itself, for `holidaysArchFragment`.
        p.y = (vid & 1u) == 0 ? inner : circle.x + sqrt(max(pow(circle.y + 2.0 * aa, 2.0) - p.x * p.x, 0.0));
        out.edge = (vid & 1u) == 0 ? -2.0 : 2.0;
    }
    out.position = hearthClip(p, u);
    out.sheet = hearthSheetPoint(p, at);
    out.lamp = half3(hearthLight(p.x, st[kHearthClock], u) * hearthPower(st, u) * hearthStir(p, st, u, at));
    return out;
}

// What is inside the firebox, with the flames in front of it, as it goes to the display.
//
// Brick in firelight would be a purer red than the fire, and flames that lick over it would
// make that come and go, which counts as flashing red. So the brick is sooty: a red with
// some gray in it. As much yellow would do as well, and it is mustard. The flames do get
// yellow, because gray ones are smoke. So this goes by how much of the red is the brick's.
// A fire that is meant to be red stays red, and holidaysFlames keeps it calm.
static half3 hearthInside(half4 over, half3 light, bool isBrick, constant VizUniforms& u) {
    half3 behind = hearthDark(light * over.a);
    half3 color = 1.0h - over.rgb * behind;
    if (int(u.p[kHolidaysColor] + 0.5) == 1) { return color; }
    half brick = isBrick ? (1.0h - behind.r) / max(2.0h - behind.r - over.r, 1e-3h) : 0.0h;
    return mildRed(max(color, 0.0h), mix(color, kMildGray, brick));
}

constexpr sampler hearthSoft(filter::linear, address::clamp_to_edge);

// The walls are behind all three sheets of flame, so they look through the last
// slice. Nothing but the fire lights them, and a low one is too weak to carry
// the noise in their color into the picture. So there is more in the alpha: four
// values, a little over a step of the picture from the first to the last.
static half3 hearthBoxPicture(half4 wall, float2 sheet, half3 lamp, constant VizUniforms& u,
                              texture3d<half> sheets) {
    half4 over = sheets.sample(hearthSoft, float3(sheet, 0.875));
    half noise = (wall.a - 0.9941h) * 0.375h;
    return hearthInside(over, wall.rgb * lamp, true, u) + noise;
}

fragment half4 holidaysBoxFragment(HearthBoxOut in [[stage_in]],
                                   constant VizUniforms& u [[buffer(0)]],
                                   texture2d<half, access::read> room [[texture(0)]],
                                   texture3d<half> sheets [[texture(1)]]) {
    half4 wall = room.read(uint2(in.position.xy));
    return half4(hearthBoxPicture(wall, in.sheet, in.lamp, u, sheets), 1.0h);
}

// The arch is the one edge of the opening that isn't straight, so it is blended
// over the brick. The bake has brick here, so the wall behind comes from three
// pixels further in.
fragment half4 holidaysArchFragment(HearthBoxOut in [[stage_in]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant HearthLayout& at [[buffer(4)]],
                                    texture2d<half, access::read> room [[texture(0)]],
                                    texture3d<half> sheets [[texture(1)]]) {
    float2 circle = hearthArch(at.halfWidth);
    float2 outward = (hearthPoint(in.position.xy, u) - float2(0.0, circle.x)) / circle.y;
    half4 wall = room.read(uint2(in.position.xy - 3.0 * float2(outward.x, -outward.y)));
    half3 col = hearthBoxPicture(wall, in.sheet, in.lamp, u, sheets);
    half cover = half(smoothstep(1.0, -1.0, in.edge));
    return half4(col * cover, cover);
}

struct HearthWoodOut {
    float4 position [[position]];
    float2 sheet;
    half3 lamp;
    half3 crack;            // the glow inside a log
    half3 ash;              // light on the coals' gray skin
    half3 cool;             // what a coal gives off, from barely alight…
    half3 warm;
    half3 white;            // …to white-hot
    half heat;              // how hot this part of the bed is running
    half drift;             // hot patches wander through the bed
    half stir;              // `hearthStir`, for the walls between the logs
};

// The wood stands in the lower part of the firebox: as high as the andirons
// between the ends of the longest log, and only the coals beyond them.
vertex HearthWoodOut holidaysWoodVertex(uint vid [[vertex_id]],
                                        uint row [[instance_id]],
                                        constant VizUniforms& u [[buffer(0)]],
                                        constant float* st [[buffer(3)]],
                                        constant HearthLayout& at [[buffer(4)]]) {
    float x = (2.0 * float(vid >> 1) / float(kHearthWoodColumns) - 1.0) * at.halfWidth;
    float cell = 2.0 * at.halfWidth / float(kHearthWoodColumns);
    float top = fabs(x) < at.halfWidth * 0.72 * 0.90 + 0.036 + cell ? kHearthWoodTop : 0.240;
    top += 2.0 / u.resolution.y;        // which `hearthSnap` may take away again
    float2 p = hearthBoxCell(int(vid >> 1), kHearthWoodColumns,
                             mix(at.floorY, top, float(row + (vid & 1u)) / float(kHearthWoodRows)), at, u);

    float clock = st[kHearthClock];
    float embers = st[kHearthEmbers], flare = st[kHearthFlare];
    float intro = hearthIntro(u);
    HearthHue hue = hearthHue(hearthSide(p, clock), 0.3 + p.x, u);
    HearthWoodOut out;
    out.position = hearthClip(p, u);
    out.sheet = hearthSheetPoint(p, at);
    out.lamp = half3(hearthLight(p.x, clock, u) * hearthPower(st, u) * kHearthWoodRange);
    out.stir = half(hearthStir(p, st, u, at));
    out.drift = half(hearthNoise(float2(p.x * 9.0, 3.0 - clock * 0.25)));
    // Brighter the hotter the coals have been running, and breathing with the
    // beat.
    float breathe = 0.65 + 0.7 * hearthNoise(float2(p.x * 8.0, p.y * 20.0 - clock * 0.5));
    out.crack = half3((hue.edge * 0.8 + hue.body * 0.9) * (0.30 + 0.75 * embers + 0.8 * flare) * breathe
                      * kHearthEmberRange * intro);

    out.heat = half(0.26 + 0.50 * embers + 0.40 * flare + 0.30 * hearthFuel(st, p.x / at.halfWidth, 0.0));
    out.cool = half3(hue.edge * 0.8 * kHearthEmberRange * intro);
    out.warm = half3(hue.body * 1.3 * kHearthEmberRange * intro);
    out.white = half3(hue.core * 1.6 * kHearthEmberRange * intro);
    out.ash = half3((hue.body * 0.5 + hue.core * 0.4) * float3(1.0, 0.90, 0.84) * kHearthAshRange * intro);
    return out;
}

fragment half4 holidaysWoodFragment(HearthWoodOut in [[stage_in]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant float* st [[buffer(3)]],
                                    constant HearthLayout& at [[buffer(4)]],
                                    texture3d<half> sheets [[texture(1)]],
                                    texture2d<half, access::read> lit [[texture(2)]],
                                    texture2d<half, access::read> glow [[texture(3)]]) {
    uint2 texel = uint2(in.position.xy - at.woodOrigin);
    half4 wood = lit.read(texel), own = glow.read(texel);
    half3 light = wood.rgb * in.lamp;
    bool isBrick = false;
    if (wood.a < half(kHearthWoodSheets / 3.0)) {
        // a log, or an andiron, which the room lights too: gray iron, yellow brass
        half3 metal = mix(half3(0.93h, 0.89h, 0.96h), half3(1.38h, 0.98h, 0.42h), own.b);
        light += in.crack * own.r + metal * (own.g * half(kHearthAshRange * hearthIntro(u)));
    } else {
        light *= in.stir;
        isBrick = own.r + own.g <= 0.0h;
        if (!isBrick) {
            // a coal, which swells and dies away
            half beat = half(fract(float(own.b) + st[kHearthClock] * 0.25));
            half heat = in.heat * (0.62h + 0.38h * abs(2.0h * beat - 1.0h))
                      * (0.30h + 0.70h * smoothstep(-0.30h, 0.35h, in.drift + own.a - 0.5h));
            half3 glowing = mix(in.cool, in.warm, smoothstep(0.10h, 0.70h, heat));
            glowing = mix(glowing, in.white, smoothstep(0.85h, 1.45h, heat));
            light += glowing * (heat * own.r) + in.ash * ((0.6h + 0.8h * heat) * own.g);
        }
    }
    // The bake says how many sheets of flame are in front of this pixel, and
    // so how deep to look: into none of them, one, two or all three.
    half4 over = sheets.sample(hearthSoft, float3(in.sheet, 0.125 + 0.75 * float(wood.a)));
    return half4(hearthInside(over, light, isBrick, u), 1.0h);
}

// ---- what moves by itself ----
//
// Blended over the finished picture. A stocking hides what is behind it. The
// candles only add light, and "one, one minus source color" adds it as if it had
// come in before the exposure (`hearthDark`). A bulb does both.

struct HearthStockingOut {
    float4 position [[position]];
    float2 at;                  // where its cloth is in the room bake
    half2 bauble;               // where this is on the one that may hang in front of it
    half3 light;
    half3 glow;                 // from the string lights, and the veil on the lens
};

// The leg and foot of a stocking, a strip to an instance, hung from the hem of
// its cuff. The odd stockings are on the right.
vertex HearthStockingOut holidaysStockingVertex(uint vid [[vertex_id]],
                                                uint iid [[instance_id]],
                                                constant VizUniforms& u [[buffer(0)]],
                                                constant float* bands [[buffer(1)]],
                                                constant float* st [[buffer(3)]],
                                                constant HearthLayout& at [[buffer(4)]]) {
    int hung = int(iid) / kHearthStockingRows, row = int(iid) % kHearthStockingRows;
    HearthHooks hooks = hearthHooks(at, u);
    float i = float(hung >> 1);
    float hand = (hung & 1) == 0 ? -1.0 : 1.0;
    float hook = hand * (hooks.first + i * at.hookSpacing);
    int kind = hearthStockingKind(i, hand);

    float across = float(vid >> 1) / float(kHearthStockingColumns);
    float down = float(row + int(vid & 1u)) / float(kHearthStockingRows);
    // The upper half needs no room for the foot.
    float2 q = float2(mix(kHearthSockLo.x, row < kHearthStockingRows / 2 ? 0.060 : kHearthSockHi.x, across),
                      mix(kHearthSockHi.y, kHearthSockLo.y, down));
    // They stir a little in the draft, the toe the most.
    float swing = (1.0 - u.reduceMotion) * 0.013 * (1.0 + st[kHearthFlare])
                * sin(6.28318 * (st[kHearthClock] * 0.25 + hearthHash(int2(int(i), kind))));
    float2 p = float2(hook - hand * q.x - swing * (kHearthSockHi.y - q.y), kHearthHookY + q.y);

    HearthStockingOut out;
    out.position = i <= hooks.last ? hearthClip(p, u) : float4(2.0, 2.0, 0.0, 1.0);
    float2 cloth = hearthSockAt(q, kind) * float2(u.resolution.y / u.resolution.x, 1.0);
    out.at = float2(0.5 + cloth.x, 1.0 - cloth.y);
    // On a wide wall some hang right behind the lowest point of a swag.
    out.bauble = half2(hearthBauble(p, round(hook / kHearthSwag) * kHearthSwag));
    // The hearth lights it from below.
    float3 lamp = hearthLight(p.x, st[kHearthClock], u) * hearthPower(st, u);
    float near = exp(-(fabs(hook) - at.halfWidth) * 1.8);
    float corners = hearthVignette(p, u);
    out.light = half3((0.075 * hearthIntro(u) + lamp * near * (0.10 + 0.34 * smoothstep(0.02, -0.24, q.y)))
                      * corners * hearthGarlandShade(p));
    out.glow = half3(hearthGlow(p, bands, st, at, u) + lamp * hearthVeil(p) * corners);
    return out;
}

// Blended over the wall, which its shadow dims, but not over a bauble.
fragment half4 holidaysStockingFragment(HearthStockingOut in [[stage_in]],
                                        texture2d<half> room [[texture(0)]]) {
    half4 cloth = room.sample(hearthSoft, in.at);
    half cover = saturate((cloth.a - kHearthSockShadow * 0.5h) / (1.0h - kHearthSockShadow * 0.5h));
    return half4((1.0h - hearthDark(cloth.rgb * in.light + in.glow)) * cover, cloth.a)
         * smoothstep(0.96h, 1.04h, length(in.bauble));
}

struct HearthCandleOut {
    float4 position [[position]];
    half2 q;                // from the wick, in half widths and heights of the flame
    half sway [[flat]];     // how far the tip is blown aside
    half3 body [[flat]];
    half3 core [[flat]];
};

// The flame of a pillar candle, the same color as the fire. Its glow on the
// wall is in the bake.
vertex HearthCandleOut holidaysCandleVertex(uint vid [[vertex_id]],
                                            uint iid [[instance_id]],
                                            constant VizUniforms& u [[buffer(0)]],
                                            constant float* st [[buffer(3)]]) {
    HearthCandle c = hearthCandle(int(iid), u);
    HearthHue hue = hearthCandleHue(c, u);
    float gust = hearthCandleGust(c.seed, st);
    float on = hearthCandleOn(gust, u);
    float2 size = float2(0.018, 0.036 * (0.86 + 0.20 * on));
    float2 q = float2((vid & 1u) == 0 ? -0.8 : 0.8, float(vid >> 1));
    float2 wick = float2(c.x, kHearthMantelHi + c.tall + 0.007);
    float shown = on * hearthVignette(wick + float2(0.0, 0.5 * size.y), u) * hearthIntro(u);
    HearthCandleOut out;
    out.position = c.there ? hearthClip(wick + q * size, u) : float4(2.0, 2.0, 0.0, 1.0);
    out.q = half2(q);
    out.sway = half(gust * 0.007 / size.x);
    out.body = half3(hue.body * shown);
    out.core = half3(hue.core * shown);
    return out;
}

fragment half4 holidaysCandleFragment(HearthCandleOut in [[stage_in]]) {
    half v = saturate(in.q.y);
    half x = in.q.x - in.sway * smoothstep(0.0h, 1.0h, v);
    half inside = smoothstep(0.078h, -0.089h, abs(x) - sqrt(v) * (1.0h - v));
    half3 light = mix(in.body * 1.3h, in.core * 2.6h, smoothstep(0.95h, 0.15h, v)) * inside;
    return half4(1.0h - hearthDark(light), 0.0h);
}

struct HearthWaxOut {
    float4 position [[position]];
    float2 q;               // from the foot of the candle
    half3 light [[flat]];
    float tall [[flat]];
    float aa [[flat]];
};

// The wax, which glows for an inch below its own flame.
vertex HearthWaxOut holidaysWaxVertex(uint vid [[vertex_id]],
                                      uint iid [[instance_id]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      constant float* st [[buffer(3)]]) {
    HearthCandle c = hearthCandle(int(iid), u);
    HearthHue hue = hearthCandleHue(c, u);
    float2 foot = float2(c.x, kHearthMantelHi);
    HearthWaxOut out;
    out.aa = 1.1 / u.resolution.y;
    out.tall = c.tall;
    out.q = float2((kHearthCandleW + out.aa) * ((vid & 1u) == 0 ? -1.0 : 1.0),
                   (vid >> 1) == 0 ? -out.aa : c.tall + out.aa);
    out.position = c.there ? hearthClip(foot + out.q, u) : float4(2.0, 2.0, 0.0, 1.0);
    out.light = half3((hue.body * 0.55 + hue.core * 0.45) * float3(0.95, 0.80, 0.62) * 0.55
                      * hearthCandleOn(hearthCandleGust(c.seed, st), u)
                      * hearthVignette(foot + float2(0.0, c.tall), u) * hearthIntro(u));
    return out;
}

fragment half4 holidaysWaxFragment(HearthWaxOut in [[stage_in]]) {
    half glow = half(exp(-(in.tall - in.q.y) * 34.0) * aaFill(hearthCandleWax(in.q, in.tall), in.aa));
    return half4(1.0h - hearthDark(in.light * glow), 0.0h);
}

struct HearthBulbOut {
    float4 position [[position]];
    half2 q;                    // in units of the glow's reach
    half3 glow [[flat]];
    half3 glass [[flat]];
    half fine [[flat]];         // pixels to the glow's reach
};

// An octagon, which wastes less than a quad on corners that stay dark.
vertex HearthBulbOut holidaysBulbVertex(uint vid [[vertex_id]],
                                        uint iid [[instance_id]],
                                        constant VizUniforms& u [[buffer(0)]],
                                        constant float* bands [[buffer(1)]],
                                        constant float* st [[buffer(3)]],
                                        constant HearthLayout& at [[buffer(4)]]) {
    int first = int(floor(-0.5 * u.resolution.x / u.resolution.y / at.bulbSpacing)) - 1;
    HearthBulb b = hearthBulb(first + int(iid), bands, st, at, u);
    // The strip zigzags between the two sides: corners 0, 1, 7, 2, 6, 3, 5, 4.
    int corner = (vid & 1u) == 0 ? (8 - int(vid >> 1)) & 7 : int(vid >> 1) + 1;
    float turn = (float(corner) + 0.5) * 0.785398;
    float2 q = float2(cos(turn), sin(turn)) * 1.0824;
    HearthBulbOut out;
    out.position = hearthClip(b.at + q * kHearthBulbReach / float2(1.25, 1.0), u);
    out.q = half2(q);
    float shown = hearthVignette(b.at, u) * hearthIntro(u);
    out.glow = half3(b.tint * b.on * shown);
    out.glass = half3(mix(b.tint, float3(1.0), 0.45) * (0.5 + 1.7 * b.on) * shown);
    out.fine = half(kHearthBulbReach * u.resolution.y / 1.1);
    return out;
}

struct HearthBulbLight {
    half4 adds [[color(0), index(0)]];
    half4 hides [[color(0), index(1)]];     // how much of the picture behind it
};

fragment HearthBulbLight holidaysBulbFragment(HearthBulbOut in [[stage_in]]) {
    constexpr float R = kHearthBulbReach;
    constexpr float tight = R * R / 0.00016, inner = kHearthBulbFade * R;
    half d2 = min(dot(in.q, in.q), 1.0h);
    half d = sqrt(d2);
    half skirt = half(0.17 * exp(-inner)) * (1.0h + half(0.5 * inner) * (1.0h - d2));
    half glow = 0.85h * (exp2(d2 * half(-1.442695 * tight)) - half(exp(-tight)))
              + 0.17h * exp2(d * half(-1.442695 * inner));
    half glass = saturate(0.5h - (d - half(0.0052 / R)) * in.fine * 0.5h);
    half3 adds = 1.0h - hearthDark(mix(in.glow * max(glow - skirt, 0.0h), in.glass, glass));
    HearthBulbLight out;
    out.adds = half4(adds, 0.0h);
    // With its vibrance a colored glow takes something from the colors it lacks,
    // which `adds` can't. Hiding a few times as much of the needles comes close.
    out.hides = half4(max(max(adds, -5.0h * adds), glass), 0.0h);
    return out;
}

struct HearthSparkOut {
    float4 position [[position]];
    float2 local;       // −1…1 across the quad
    float2 p;           // where it is in the scene, to clip it to the opening
    float3 color;
};

// Where a spark is, `a` seconds after it left the logs. `h` is its own four
// random numbers. The heat carries it up, slowing as it cools, and the draft
// winds it from side to side more the longer it has been out.
static float2 hearthSparkPath(float a, float2 from, float2 vel, float4 h) {
    float drag = (1.0 - exp(-1.5 * a)) / 1.5;
    float2 p = from + vel * drag;
    p.y += 0.16 * a;
    p.x += (0.030 * sin(a * (5.0 + 6.0 * h.x) + h.y * 6.28318)
          + 0.016 * sin(a * (11.0 + 8.0 * h.z) + h.w * 6.28318)) * smoothstep(0.0, 0.7, a);
    return p;
}

vertex HearthSparkOut holidaysSparkVertex(uint vid [[vertex_id]],
                                          uint iid [[instance_id]],
                                          constant VizUniforms& u [[buffer(0)]],
                                          constant float* st [[buffer(3)]],
                                          constant HearthLayout& at [[buffer(4)]]) {
    HearthSparkOut out;
    out.position = float4(2.0, 2.0, 0.0, 1.0);      // off screen until proven lit
    out.local = float2(0.0);
    out.p = float2(0.0);
    out.color = float3(0.0);

    float amount = u.p[kHolidaysSparks];
    float clock = st[kHearthClock];

    int i = int(iid);
    int seed;
    float age, life, strength, spread, launch, originX;
    if (i < kHearthSparksAmbient) {
        // Embers that drift up whether or not anything is playing. The rate is
        // a multiple of 1/64, so each one makes a whole number of trips per
        // clock period, and counting trips modulo that number lets one that is
        // in the air when the clock wraps carry on where it was.
        int rate64 = 18 + int(hearthHashBits(int2(i, 71)) % 30u);
        float rate = float(rate64) / 64.0;
        float trip = clock * rate + hearthHash(int2(i, 72));
        seed = i * 977 + int(trip) % (rate64 * 16);
        life = 1.0 / rate;
        age = fract(trip) * life;
        strength = 0.25 + 0.75 * st[kHearthEmbers];
        spread = 1.0;
        launch = 0.16;
        originX = 0.0;
    } else {
        i -= kHearthSparksAmbient;
        int beats = kHearthBurstsPerKind * kHearthSparksPerBeat;
        bool beat = i < beats;
        int per = beat ? kHearthSparksPerBeat : kHearthSparksPerCrackle;
        int j = beat ? i : i - beats;
        int burst = j / per + (beat ? 0 : kHearthBurstsPerKind);
        constant float* s = st + kHearthBursts + burst * 4;
        seed = int(s[1]) * 53 + j % per + (beat ? 5000 : 9000);
        age = s[0];
        strength = s[2];
        originX = s[3];
        life = (beat ? 0.55 : 0.28) + (beat ? 1.15 : 0.40) * hearthHash(int2(seed, 1));
        spread = beat ? 0.42 : 0.10;
        launch = beat ? 0.62 : 0.40;
    }
    float4 h = float4(hearthHash(int2(seed, 11)), hearthHash(int2(seed, 12)),
                      hearthHash(int2(seed, 13)), hearthHash(int2(seed, 14)));
    // The Sparks slider thins the shower below 1 and brightens it above. The
    // draw is separate from `h`, which also sets how fast each spark leaves:
    // thinning on that would keep only the slow ones and sink the shower.
    bool thinned = hearthHash(int2(seed, 15)) > amount * 1.05;
    if (age >= life || thinned || strength <= 0.0) { return out; }

    float fireW = at.halfWidth * 0.72;
    float2 from = float2(clamp(originX + (h.x * 2.0 - 1.0) * spread, -0.92, 0.92) * fireW,
                         0.260 + 0.090 * h.y);
    float2 vel = float2((h.z - 0.5) * launch * 0.95, launch * (0.35 + 0.95 * h.w) * (0.6 + 0.5 * strength));
    float2 now = hearthSparkPath(age, from, vel, h);
    float2 was = hearthSparkPath(max(age - 0.022, 0.0), from, vel, h);

    // Stretch along the path, like a shutter left open.
    float2 streak = now - was;
    float len = length(streak);
    float2 dir = len > 1e-5 ? streak / len : float2(0.0, 1.0);
    float size = (0.0021 + 0.0020 * h.y) * (1.0 - 0.45 * age / life) * 2.2;
    float2 corner = float2(float(vid & 1u), float(vid >> 1)) * 2.0 - 1.0;
    float2 pos = now - streak * 0.5
               + dir * corner.y * (size + len * 0.6)
               + float2(dir.y, -dir.x) * corner.x * size;

    HearthHue hue = hearthHue(hearthSide(float2(from.x, 0.3), clock), 0.3 + from.x, u);
    float cool = age / life;
    float gutter = 0.70 + 0.30 * sin(age * (30.0 + 30.0 * h.x) + h.z * 6.28318);
    float bright = (1.0 - cool) * (1.0 - cool) * smoothstep(0.05, 0.20, age) * gutter
                 * strength * (0.75 + 0.75 * clamp(amount - 0.5, 0.0, 1.5));
    out.color = mix(hue.core, hue.body, smoothstep(0.0, 0.55, cool)) * bright * 1.9
              * hearthIntro(u);
    out.local = corner;
    out.p = pos;
    out.position = hearthClip(pos, u);
    return out;
}

fragment float4 holidaysSparkFragment(HearthSparkOut in [[stage_in]],
                                      constant HearthLayout& at [[buffer(4)]]) {
    float r2 = dot(in.local, in.local);
    float a = (exp(-r2 * 9.0) + 0.30 * exp(-r2 * 2.6)) * smoothstep(1.0, 0.55, r2);
    // They go up the chimney, so the wall has to hide them.
    a *= smoothstep(0.0, -0.012, hearthOpening(in.p, at.halfWidth));
    return float4(in.color * a, 0.0);
}
