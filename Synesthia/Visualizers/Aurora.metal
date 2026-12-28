// Aurora
//
// A night sky with haze, ground fog, a star field that twinkles with the
// percussion, and up to eight aurora ribbons — one per instrument group,
// sub-bass at the bottom of the sky through air at the top, each with its own
// motion personality and each shaded along its length by the fine spectrum
// inside its own range.
//
// A ribbon is a curve across the canvas and a glow that falls off with the
// vertical distance to it. Its music sets out from one place and runs along it to
// both sides, as waves in the curve and as light, and so does every beat.
//
// The levels come from an Afterglow, which lets them down slowly. In 1.4 the
// waveform threw the ribbons about, and onsets lit up whole ribbons and the sky
// with them, which made most of the picture flash. The waves still would where
// one is a bright, pure red, so there is none, see auroraMild.
//
// The glow's tail reaches every pixel, so every pixel needs all eight ribbons,
// but only the crest right at the curve is too sharp for a coarse grid. Each
// glow is therefore the sum of two parts:
//
//     glow(d) = glow(soften(d)) + (glow(d) - glow(soften(d)))
//
// `auroraSoften` rounds the distance off close to the curve and leaves it
// alone beyond the ribbon's *reach*. That makes the first part smooth enough
// for a grid of 512 × 320 cells, and the second part, the crest, exactly zero
// past the reach, so a strip that tall along the curve can add it at full
// resolution. The two add up to the glow itself, not to a blurred copy of it.
//
//   1. auroraField      a compute pass that fills the grid: sky gradient, haze,
//                       fog and the smooth parts of all the glows, tone-mapped
//   2. auroraSky…       stretches the grid over the canvas
//   3. auroraRibbon…    the crests, one triangle strip per ribbon
//   4. auroraStar…      the stars, one point sprite each
//
// 2 to 4 are one render pass. Most pixels only ever see 2, so what it reads are
// finished colors, and `auroraOver` is how 3 and 4 add light to those.
//
// The strips work out where the ribbons are for themselves. Reading that from
// the compute pass would save them the work, but keep the vertex stage waiting
// for a pass it can otherwise run alongside.
//
// Heights are fractions of the canvas, 0 at the bottom.

#include "MildRed.h"
#include "Shared.h"

// The aurora's option slots, in descriptor order.
constant int kAuroraRibbons = 0;
constant int kAuroraHeight = 1;
constant int kAuroraStars = 2;

// What the Ribbons slider goes up to.
constant int kAuroraMaxRibbons = 8;

// What a ribbon's reach is chosen for: how far off its interpolated glow may be,
// in light before the tone curve. Where that curve is steepest this is 1.3
// levels of an 8-bit display. It is an estimate for one ribbon, not a bound:
// where steep ribbons overlap, the picture can be several levels off.
constant float kAuroraTolerance = 0.008;

// The least light worth a sprite: where a star's sprite ends, and what a star
// has to exceed to get one.
constant float kAuroraFaintest = 0.01;

// One ribbon at one column of the grid.
struct AuroraNode {
    float center;        // height of the curve, in units of the reach
    half scale;          // 1 / reach
    half falloff;        // how fast the glow fades, per reach
    half lift;           // taken off the field's distances within the reach
    packed_half3 light;  // color times brightness
};

static int auroraRibbonCount(constant VizUniforms& u) {
    return clamp(int(u.p[kAuroraRibbons] + 0.5), 2, kAuroraMaxRibbons);
}

// Vibrance. It is linear, so it can go on each light before the lights are added
// up, which leaves only the tone curve to do per pixel. It can push a channel
// below zero; it is the sum that gets clamped.
static float3 auroraLight(float3 color) {
    return mix(float3(dot(color, float3(0.299, 0.587, 0.114))), color, 1.35);
}

// The glow profile: 1 on the curve, then falling off as distance^-1.5. The
// distance is in reaches.
template <typename T> static T auroraGlow(T distance, half falloff) {
    T r = rsqrt(1.0h + distance * falloff);
    return r * r * r;
}

// The same distance without the crease at zero: (1 + d²) / 2 within the reach,
// which joins the straight line beyond it with no corner.
template <typename T> static T auroraSoften(T distance) {
    T inside = saturate(1.0h - distance);
    return distance + 0.5h * inside * inside;
}

// What the registers did in the last two seconds, from AuroraWaves in
// AuroraVisualizer.swift: kAuroraMoments values of each, the newest first.
constant int kAuroraMoments = 128;
constant float kAuroraMomentsPerSecond = 60.0;
struct AuroraWaves {
    constant float* values;
    float passed;   // how old the newest is, in moments
};

// Where a register was `delay` seconds ago, averaged over a bell-shaped window that
// reaches 5 moments to either side. A kick comes up within two of them, and a
// ribbon can't follow a step that steep.
static float auroraEcho(AuroraWaves waves, int reg, float delay) {
    float s = min(delay * kAuroraMomentsPerSecond - waves.passed, float(kAuroraMoments - 1));
    int first = int(floor(s)) - 4;
    float sum = 0.0;
    for (int i = first; i < first + 10; i++) {
        float d = (float(i) - s) / 5.0;
        float weight = saturate(1.0 - d * d);
        sum += weight * weight * waves.values[reg * kAuroraMoments + clamp(i, 0, kAuroraMoments - 1)];
    }
    // divided by the area under the bell
    return sum * (3.0 / 16.0);
}

// How fast everything runs along a ribbon, in widths of the canvas a second.
constant float kAuroraRun = 0.75;

// One ribbon's register and what it is doing this frame: everything about the
// ribbon that is the same along its whole length. Each register has its own
// motion personality — lows are fat and slow and jump on the beat, highs are
// thin and fast and shiver on hi-hats.
//
// What the register does starts in one place, `source`, and runs along the
// ribbon to both sides. So a ribbon never moves or lights up as a whole, which
// with eight of them on the canvas would make all of it flash.
struct AuroraVoice {
    float place;      // 0 for the lowest ribbon on screen, 1 for the highest
    float reg;        // 0 for sub-bass, 1 for air
    int index;        // the same as a number, 0 to 7
    float energy;     // how loud the register is, slowly
    float jump;       // how far the beat lifts it
    float swing;      // how far the register's echo does
    float source;     // where along the ribbon all of that starts
    float3 phase;     // where its slow wave, its ripple and its rays have got to
};

static AuroraVoice auroraVoice(int ribbon, constant VizUniforms& u) {
    // Fast math may round differently in the compute and in the vertex stage.
    // After a few days the last digit of the clock moves a ribbon by a few
    // pixels, and then its crest would leave its glow.
    #pragma METAL fp math_mode(safe)
    #pragma METAL fp contract(off)
    float registers[8] = {u.subBass, u.bass, u.lowMid, u.mid,
                          u.highMid, u.presence, u.treble, u.air};
    AuroraVoice v;
    v.place = float(ribbon) / float(auroraRibbonCount(u) - 1);
    v.index = int(v.place * 7.0 + 0.5);
    v.reg = float(v.index) / 7.0;
    v.energy = clamp(registers[v.index] * u.sensitivity, 0.0, 1.3);
    v.jump = 0.035 * u.beat * (1.0 - smoothstep(0.15, 0.45, v.reg));
    // the highs are too thin and too quick to be thrown as far
    v.swing = u.p[kAuroraHeight] * (0.60 - 0.30 * v.reg) * min(3.0 * v.energy, 1.0);
    v.source = 0.5 + 0.32 * sin(2.4 * float(ribbon) + 0.6);
    // Only the last turn of each: added to a number this large, the position
    // along the ribbon would lose its digits, and the ribbon its smoothness.
    float3 rate = float3((0.4 + 1.6 * v.reg) * (0.6 + 0.8 * v.place), 2.0 + 3.0 * v.reg, 1.5 + v.place);
    v.phase = fract(u.time * u.speed * rate * (0.5 * M_1_PI_F)) * 2.0 * M_PI_F;
    return v;
}

// How far x is from where the ribbon's music starts, rounded off at the source
// so that the ribbon has no corner there.
static float auroraAway(float x, thread const AuroraVoice& v) {
    float d = x - v.source;
    return sqrt(d * d + 0.0016) - 0.04;
}

// Where a ribbon's curve is at x, and how much of the music is there on its way.
struct AuroraPoint {
    float height;
    float echo;    // around 1 where the register was as loud as it is on average
};

static AuroraPoint auroraCurve(float x, thread const AuroraVoice& v,
                               constant VizUniforms& u, AuroraWaves waves) {
    // low ribbons undulate slowly and widely, high ribbons shiver fast
    float sway = (0.045 * (1.0 - v.reg) + 0.018) * sin(x * (4.0 + 14.0 * v.reg) + v.phase.x);
    float ripple = 0.014 * v.reg * sin(x * (30.0 + 60.0 * v.reg) + v.phase.y)
                 * (clamp(u.highMid * u.sensitivity, 0.0, 1.2) + 0.6 * u.trebleBeat);
    AuroraPoint point;
    // Compared with how loud the register is by itself, so that a quiet one has
    // waves too.
    point.echo = min(auroraEcho(waves, v.index, auroraAway(x, v) / kAuroraRun) * u.sensitivity
                     / (v.energy + 0.15), 1.5);
    point.height = 0.5
         + (v.place - 0.5) * 0.58
         + v.swing * (point.echo - 0.6)
         + sway + ripple + v.jump;
    return point;
}

// One ribbon at x, for a field of `grid` cells. The field and the strips both
// get it from here, which is what makes the two parts of a glow add up.
static AuroraNode auroraNode(float x, int ribbon, uint2 grid, constant VizUniforms& u,
                             constant float* bands, AuroraWaves waves) {
    AuroraVoice v = auroraVoice(ribbon, u);

    // Fat lows, thin highs, detailed by the fine spectrum inside this register,
    // which is spread across the screen so that every ribbon is a small
    // equalizer.
    float local = clamp(bandAt(bands, (v.reg * 7.0 + x) / 8.0) * u.sensitivity, 0.0, 1.3);
    AuroraPoint point = auroraCurve(x, v, u, waves);
    float curve = point.height;
    float thickness = (0.008 + 0.028 * v.energy) * (1.6 - 1.0 * v.reg) * (0.6 + 0.9 * local)
                    * (0.6 + 0.6 * point.echo);
    float falloff = 1.12 / thickness;
    // vertical curtain rays driven by the presence band
    float rays = 0.85 + 0.30 * sin(x * (90.0 + 20.0 * v.place) + v.phase.z)
               * clamp(u.presence * u.sensitivity * 1.5, 0.0, 1.0);
    // On every beat a light sets out from the source and runs along the ribbon. The fewer
    // there are, the less of it: the lowest is half the picture where there are two, and
    // macOS's detector gave it 29 of 100 in a loud waltz. A loud ribbon is bright without it
    // and gets less as well. A high Sensitivity makes them all loud, and then 30% flashed in
    // a Build, where the Hits come three times a second. With the highest waves the light
    // sweeps over more of the picture, and in Mono that was 28%.
    float front = (auroraAway(x, v) - 1.6 * sinceBeat(u)) / 0.07;
    float strength = 1.2 * float(auroraRibbonCount(u) + 1) / float(kAuroraMaxRibbons + 1)
                   * (1.0 - 0.35 * saturate(v.energy)) * paletteRoom(u);
    float runner = strength * underway(u) * exp(-front * front);
    // In silence a ribbon goes on glowing by itself.
    float rest = 0.26 + 0.4 * smoothstep(0.25, 0.0, v.energy);
    float gain = rays * (rest + 0.75 * v.energy + 0.30 * local) * (1.0 + 0.7 * v.reg)
               * (0.55 + 0.6 * point.echo) * (1.0 + runner);

    // The reach is the shortest one the grid can carry. Interpolating between
    // cells comes out too dark by about step² / 8 times the curvature, which
    // peaks on the curve, and where a ribbon is steep the step between two
    // columns is mostly its rise. Lifting the field by a little under half of
    // that splits the error between too dark and too bright, so it can be twice
    // the tolerance to begin with. That takes one of the two reaches below,
    // whichever is shorter: the first for wide glows, the second for narrow ones.
    float2 cell = 1.0 / float2(grid - 1);
    float rise = max(fabs(curve - auroraCurve(x - cell.x, v, u, waves).height),
                     fabs(curve - auroraCurve(x + cell.x, v, u, waves).height));
    float stepSquared = cell.y * cell.y + rise * rise;
    float bend = gain * stepSquared / (2.0 * kAuroraTolerance);
    float reach = max(min(0.1875 * falloff * bend, sqrt(0.07 * bend)), cell.y);

    float3 hue = cosPalette(v.place * 0.85 + u.centroid * 0.2 + u.time * 0.015, u);
    AuroraNode node;
    node.scale = half(1.0 / reach);
    node.center = curve * node.scale;
    node.falloff = half(falloff * reach);
    // `auroraSoften` never returns less than 0.5, so no distance goes negative.
    node.lift = half(min(0.05 * stepSquared / (reach * reach), 0.5));
    node.light = packed_half3(half3(auroraLight(hue) * gain));
    return node;
}

// Everything behind the ribbons except the stars.
static half3 auroraClouds(float2 uv, constant VizUniforms& u) {
    // Night-sky gradient, tinted faintly by the palette and the spectral
    // centroid so the sky's mood follows the music's brightness.
    float3 col = mix(float3(0.008, 0.010, 0.026), float3(0.016, 0.026, 0.050), uv.y);
    col += cosPalette(0.62 + u.centroid * 0.3, u) * 0.012;

    // drifting haze that brightens with the low end, tinted by brightness
    float haze = fbm(uv * 3.0 + float2(u.time * 0.05 * u.speed, 0.0));
    col += cosPalette(0.6 + u.centroid * 0.3 + u.time * 0.01, u) * haze
         * (0.03 + 0.10 * u.bass * u.sensitivity);

    // ground fog breathing with the sub-bass
    if (uv.y < 0.30) {
        float fog = fbm(float2(uv.x * 4.0 + u.time * 0.08 * u.speed, uv.y * 9.0));
        col += cosPalette(0.05, u) * fog * (1.0 - smoothstep(0.0, 0.30, uv.y))
             * (0.04 + 0.30 * u.subBass * u.sensitivity);
    }
    return half3(auroraLight(col));
}

// How much is missing to white at this much light, with Reinhard tone mapping
// and a gentle S-curve, so that the ribbons saturate instead of washing out. The
// S-curve is smoothstep, which is symmetric: what it leaves of x / (1 + x) is
// smoothstep of 1 / (1 + x).
static float3 auroraMissing(float3 light) {
    float3 rest = 1.0 / (1.0 + light);
    return rest * rest * (3.0 - 2.0 * rest);
}

// Waves that come and go in a pure red flash, so the bright ones turn orange or pink. The
// dark ones stay as they are, because they are what glows in Ember. That is no promise, as
// the full strictness would be: an orange wave out of a dark red still counts. So it has to
// be measured, and `make visualizers` finds half of what is too much.
static half3 auroraMild(half3 color, half3 light) {
    return mildRed(color, light, smoothstep(0.2h, 0.5h, color.r));
}

// How much is missing to white in what is shown of this much light.
static float3 auroraMissingMildly(float3 light) {
    float3 missing = auroraMissing(light);
    half3 color = half3(1.0 - missing);
    return missing - float3(auroraMild(color, half3(light)) - color);
}

// A group of threads fills this many columns of the grid, from the bottom of
// the canvas to the top, with this many threads to a column.
constant int kAuroraGroupColumns = 8;
constant int kAuroraGroupRows = 40;

// The clouds are smooth enough to work out at the two sides of a group only,
// and on every fourth row.
constant int kAuroraCloudRows = 2 * kAuroraGroupRows + 1;

static_assert(kAuroraGroupColumns * kAuroraMaxRibbons + 2 * kAuroraCloudRows
              <= kAuroraGroupColumns * kAuroraGroupRows, "a group has more to work out than threads");

// The smooth part of the picture, in the colors it is shown in. The attribute
// is there for the compiler, which may otherwise use so many registers that a
// group this large won't fit.
[[max_total_threads_per_threadgroup(kAuroraGroupColumns * kAuroraGroupRows)]]
kernel void auroraField(uint2 id [[thread_position_in_threadgroup]],
                        uint index [[thread_index_in_threadgroup]],
                        uint2 group [[threadgroup_position_in_grid]],
                        constant VizUniforms& u [[buffer(0)]],
                        constant float* bands [[buffer(1)]],
                        constant uint2& grid [[buffer(4)]],
                        constant float* waves [[buffer(5)]],
                        constant float& passed [[buffer(6)]],
                        texture2d<half, access::write> field [[texture(0)]]) {
    threadgroup AuroraNode nodes[kAuroraGroupColumns][kAuroraMaxRibbons];
    threadgroup half3 clouds[kAuroraCloudRows][2];

    // First, every thread works out one thing the whole group needs: a ribbon
    // at one of the columns, or the clouds at one height on one of the sides.
    int left = int(group.x) * kAuroraGroupColumns;
    int ribbons = auroraRibbonCount(u);
    int share = int(index);
    if (share < kAuroraGroupColumns * kAuroraMaxRibbons) {
        int column = share / kAuroraMaxRibbons;
        int ribbon = share % kAuroraMaxRibbons;
        if (ribbon < ribbons) {
            float x = float(left + column) / float(grid.x - 1);
            nodes[column][ribbon] = auroraNode(x, ribbon, grid, u, bands, { waves, passed });
        }
    } else {
        share -= kAuroraGroupColumns * kAuroraMaxRibbons;
        int row = share / 2;
        int side = share % 2;
        if (row < kAuroraCloudRows) {
            float2 cell = float2(left + side * kAuroraGroupColumns, row * 4);
            clouds[row][side] = auroraClouds(cell / float2(grid - 1), u);
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Then each thread fills eight cells of its column, four at a time.
    half across = half(id.x) / half(kAuroraGroupColumns);
    for (uint part = 0; part < 2; part++) {
        uint block = id.y * 2 + part;
        half3 low = mix(clouds[block][0], clouds[block][1], across);
        half3 high = mix(clouds[block + 1][0], clouds[block + 1][1], across);
        half4 up = half4(0.0h, 0.25h, 0.5h, 0.75h);
        half4 red = mix(half4(low.r), half4(high.r), up);
        half4 green = mix(half4(low.g), half4(high.g), up);
        half4 blue = mix(half4(low.b), half4(high.b), up);

        uint4 rows = block * 4 + uint4(0, 1, 2, 3);
        float4 y = float4(rows) / float(grid.y - 1);
        for (int i = 0; i < ribbons; i++) {
            AuroraNode n = nodes[id.x][i];
            half4 distance = half4(fabs(y * n.scale - n.center));
            half4 lift = select(half4(0.0h), half4(n.lift), distance < 1.0h);
            half4 glow = auroraGlow(auroraSoften(distance) - lift, n.falloff);
            red += glow * n.light.x;
            green += glow * n.light.y;
            blue += glow * n.light.z;
        }
        for (int i = 0; i < 4; i++) {
            half3 light = half3(red[i], green[i], blue[i]);
            half3 color = half3(1.0 - auroraMissing(max(float3(light), 0.0)));
            field.write(half4(auroraMild(color, light), 1.0h), uint2(left + id.x, rows[i]));
        }
    }
}

// Where in the field's texture to find a point of the canvas. The outermost
// cells are centered on the edges of the canvas, so that every pixel lies
// between cells that were computed.
static float2 auroraAt(float2 uv, uint2 grid) {
    float2 cells = float2(grid);
    return (uv * (cells - 1.0) + 0.5) / cells;
}

constexpr sampler auroraSampler(filter::linear, address::clamp_to_edge);

struct AuroraSkyOut {
    float4 position [[position]];
    float2 at [[center_no_perspective]];  // where to sample the field
};

vertex AuroraSkyOut auroraSkyVertex(uint vid [[vertex_id]], constant uint2& grid [[buffer(4)]]) {
    float2 uv = float2(vid == 1 ? 2.0 : 0.0, vid == 2 ? 2.0 : 0.0);
    return { float4(uv * 2.0 - 1.0, 0.0, 1.0), auroraAt(uv, grid) };
}

fragment half4 auroraSkyFragment(AuroraSkyOut in [[stage_in]], texture2d<half> field [[texture(0)]]) {
    return field.sample(auroraSampler, in.at);
}

// Light on top of the finished sky. The tone curve has been applied by then, so
// the light can't just be added. It has to take what is missing to white from
// `auroraMissingMildly(sky)` to `…(sky + light)`, and the ratio of the two
// is a factor that blending can apply: the `light` blend in
// `AuroraVisualizer.init` sets up new = old + this * (1 - old).
//
// Two small things are lost that way. A second light at the same pixel doesn't
// know about the first, so the spot where two crests cross is a few levels of an
// 8-bit display too dark. And vibrance makes the weakest channel of a saturated
// light negative, which would take a factor above 1. Leaving that channel alone
// makes a crest slightly paler.
//
// Without any light the factor is exactly 1, also where the sky is a red that
// `auroraMild` has changed. Otherwise a strip shows up along its whole length,
// and a star has a square around it.
static half4 auroraOver(half3 light, half3 sky) {
    // the tone curve undone, to within a level of the result
    float3 shown = float3(sky);
    float3 curve = sqrt(shown / (2.7 - 1.4 * shown));
    float3 before = curve / (1.0 - curve);
    float3 kept = auroraMissingMildly(before + float3(max(light, 0.0h))) / auroraMissingMildly(before);
    return half4(half3(1.0 - kept), 0.0h);
}

struct AuroraRibbonOut {
    float4 position [[position]];
    float2 at [[center_no_perspective]];
    half side;                              // distance from the curve in reaches, signed
    half falloff [[center_no_perspective]];
    half3 light [[center_no_perspective]];
};

// Two vertices per column, one reach below the curve and one above. The strip
// gets taller and shorter along the way, and interpolating a distance across a
// quad that does is what perspective correction is for: with 1 / reach for a w,
// `side` is right between the columns too, and not only on them.
vertex AuroraRibbonOut auroraRibbonVertex(uint vid [[vertex_id]],
                                          uint ribbon [[instance_id]],
                                          constant VizUniforms& u [[buffer(0)]],
                                          constant float* bands [[buffer(1)]],
                                          constant uint2& grid [[buffer(4)]],
                                          constant float* waves [[buffer(5)]],
                                          constant float& passed [[buffer(6)]]) {
    float x = float(vid / 2) / float(grid.x - 1);
    float side = vid % 2 == 0 ? -1.0 : 1.0;
    AuroraNode n = auroraNode(x, int(ribbon), grid, u, bands, { waves, passed });
    float w = n.scale;
    AuroraRibbonOut out;
    out.position = float4(float2(x * w, n.center + side) * 2.0 - w, 0.0, w);
    out.at = auroraAt(float2(x, (n.center + side) / w), grid);
    out.side = half(side);
    out.falloff = n.falloff;
    out.light = half3(n.light);
    return out;
}

fragment half4 auroraRibbonFragment(AuroraRibbonOut in [[stage_in]], texture2d<half> field [[texture(0)]]) {
    half distance = fabs(in.side);
    half crest = auroraGlow(distance, in.falloff) - auroraGlow(auroraSoften(distance), in.falloff);
    return auroraOver(in.light * crest, field.sample(auroraSampler, in.at).rgb);
}

// One star, laid out like `AuroraVisualizer.Star`, which places them.
struct AuroraStar {
    float2 position;   // from the bottom left corner, in canvas heights
    float cell;        // the star's unit of size, in canvas heights
    float brightness;
    float sparkle;     // strength of the diffraction cross, 0 on most stars
    float size;        // the star's own random numbers, 0…1: core and tint,
    float phase;       // twinkle,
    float gate;        // and which hits light it up
};
static_assert(sizeof(AuroraStar) == 32, "AuroraStar must match AuroraVisualizer.Star");

struct AuroraStarOut {
    float4 position [[position]];
    float side [[point_size]];
    float2 at [[flat]];     // the sky behind a star is the same all over it
    half radius [[flat]];   // half a side, in star cells
    half3 shape [[flat]];   // core sharpness, cross strength, level at the edge
    half3 light [[flat]];
};

// The air band sets the ambient twinkle level; every hi-hat lights a different
// constellation and every beat a different (larger) one, so the sky visibly
// plays the drum kit.
vertex AuroraStarOut auroraStarVertex(uint id [[vertex_id]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      const device AuroraStar* stars [[buffer(1)]],
                                      constant uint2& grid [[buffer(4)]]) {
    AuroraStar s = stars[id];
    float twinkle = 0.45 + 0.55 * sin(u.time * (2.0 + 4.0 * s.phase) + s.phase * 40.0);
    // two independent, reshuffled gates, one per drum
    float gateHat = step(0.55, fract(s.gate + floor(u.time * 1.5) * 0.618));
    float gateBeat = step(0.45, fract(s.gate * 3.7 + u.beatCount * 0.618));
    float amp = (0.30 + 0.70 * twinkle) * (0.30 + 0.70 * clamp(u.air * u.sensitivity, 0.0, 1.0))
              + gateHat * u.trebleBeat * 1.3
              + gateBeat * u.beat * 1.2;
    amp *= s.brightness * u.p[kAuroraStars];

    AuroraStarOut out = {};
    if (amp <= kAuroraFaintest) {
        // Outside the clip volume. A sprite of size zero is still binned into
        // tiles, which is most of what a small sprite costs.
        out.position = float4(2.0, 2.0, 0.0, 1.0);
        return out;
    }
    // The sprite ends where both the core and the arms of the cross are too
    // faint to see.
    float sharpness = 150.0 - 90.0 * s.size;
    float radius = sqrt(log(amp / kAuroraFaintest) / sharpness);
    if (s.sparkle > 0.0) { radius = max(radius, log(max(amp * s.sparkle / kAuroraFaintest, 1.0)) / 8.0); }
    float2 uv = s.position / float2(u.resolution.x / max(u.resolution.y, 1.0), 1.0);
    out.position = float4(uv * 2.0 - 1.0, 0.0, 1.0);
    out.side = radius * 2.0 * s.cell * u.resolution.y;
    out.at = auroraAt(uv, grid);
    out.radius = half(radius);
    out.shape = half3(sharpness, s.sparkle, kAuroraFaintest / amp);
    float3 tint = mix(float3(1.0), cosPalette(s.size, u), 0.35);
    out.light = half3(auroraLight(tint) * amp);
    return out;
}

fragment half4 auroraStarFragment(AuroraStarOut in [[stage_in]],
                                  float2 point [[point_coord]],
                                  texture2d<half> field [[texture(0)]]) {
    half2 f = half2(fabs(point * 2.0 - 1.0)) * in.radius;
    half core = exp(-dot(f, f) * in.shape.x);
    // 4-point diffraction cross on the brightest few
    half cross = (exp(-f.x * 42.0h - f.y * 8.0h) + exp(-f.y * 42.0h - f.x * 8.0h)) * in.shape.y;
    return auroraOver(in.light * max(core + cross - in.shape.z, 0.0h), field.sample(auroraSampler, in.at).rgb);
}
