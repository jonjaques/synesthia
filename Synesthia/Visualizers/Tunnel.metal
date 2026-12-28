// Spectrum Tunnel
//
// A flight through a winding cave. The tunnel is a bore of varying radius
// around a centerline that snakes through space, so bends really occlude —
// the far end disappears behind the curve of the wall and you never see the
// end. The camera rides the centerline. Adapted from two Shadertoy
// references: XtdGR7 (the winding tunnel) and the "Hyper Tunnel" from the
// demo "Sailing Beyond" (crevice lighting from the iteration count,
// power-shaped fbm crags, the volumetric steam pass, and the audio-pumped
// exposure). Their texture lookups are replaced with procedural 3D value
// noise, so no assets are needed.
//
// The audio is carved into the geometry itself: each angular lane of the
// wall reads one slice of the 64-band spectrum (bass at the floor, treble
// overhead, mirror-folded so there is no seam) and loud bands physically
// bulge the rock inward; the bass swells the whole bore; spiral ridges
// corkscrew past at a rate set by the Twist slider with depth from the
// low-mids; the waveform rings the bore along its length; every beat gives the
// flight a push and sends a ring of light down the tunnel; the mids and the
// presence band pump the steam; and the scene's exposure breathes with the
// track's overall loudness.
//
// The bands and the levels come from an Afterglow, which lets them down slowly.
// All of the picture is wall, so a hi-hat that lit up its lanes or an exposure
// that jumped with every onset made most of it flash. What still jumps is the
// ring, which is narrow and on its way, and the glitter. And whatever brings more
// crags past a spot, or brighter ones, takes some of their contrast away, see
// tunnelLook. Crags in pure red would flash all the same, so there is none, see
// MildRed.h.
//
// The wall is one radius per angle and depth, so it unrolls into a texture,
// and all the work is done there, per texel of the wall rather than per
// pixel of the canvas. The crags don't answer to the audio, so tunnelRock
// carves them ahead of the flight, a stretch at a time. The rest is done
// every frame:
//
//   tunnelLook, tunnelColumns,    what is the same for the whole wall, for
//   tunnelRows, tunnelLine        a column of it, and for a row
//   tunnelWall                    the radius of the bore
//   tunnelSteam                   how thick the steam is in front of it
//   tunnelLight                   its color, lit by a march from the camera
//   tunnelVertex, tunnelFragment  a mesh with that radius and that color
//
// Depths are measured from the camera. Measured from where the flight set
// out they would run out of float precision within hours, and take the rock
// with them; what does depend on the distance flown arrives as a phase that
// TunnelFlight has already wrapped, or for the rock as a whole number of rows.

#include "MildRed.h"
#include "Shared.h"

// The tunnel's option slots, in the order TunnelVisualizer.descriptor
// declares them (`u.p[kTunnelGlow]` reads the Glow slider). Slot 0, Twist,
// is a rate: TunnelFlight integrates it and nothing here reads it.
constant int kTunnelGlow = 1;
constant int kTunnelBend = 2;
constant int kTunnelPulse = 3;
constant int kTunnelRipple = 4;
constant int kTunnelFog = 5;

// How the rock and the wall are laid out. The mesh and the textures are built
// from the same numbers, so TunnelVisualizer.layout holds them, and passes
// them in when it makes the pipelines.
//
// The rock has kTunnelRowsPerUnit rows per unit of depth and no end. Only
// the rows that the wall needs exist, and some of those it will need next:
// a texture holds kTunnelRing, a power of 2, and the row that comes after
// its last one replaces its first.
constant float kTunnelRowsPerUnit [[function_constant(0)]];
constant float kTunnelRing [[function_constant(1)]];
// The unrolled wall: `u` runs around the bore and `v` along it, from just
// behind the camera. Its rows are as deep as the rock's, with two
// exceptions. Just ahead of the camera, where a row covers the most pixels,
// they are half as deep: that is from row kTunnelNear, for kTunnelNearDepth
// rows of rock. From row kTunnelBreak on they are twice as deep.
constant float kTunnelColumns [[function_constant(2)]];
constant float kTunnelRows [[function_constant(3)]];
constant float kTunnelNear [[function_constant(4)]];
constant float kTunnelNearDepth [[function_constant(5)]];
constant float kTunnelBreak [[function_constant(6)]];
// The wall has three mip levels, each used for one stretch of depth. The
// second and the third take over at these rows.
constant float kTunnelMiddle [[function_constant(7)]];
constant float kTunnelFar [[function_constant(8)]];

// What 1.0 stands for in the normalized textures.
constant float kTunnelRadiusScale = 4.0;
constant float kTunnelLineScale = 4.0;
constant float kTunnelCragScale = 1.25;

// Zoom of the camera: a pixel at (x, y), with y from -1 to 1, looks along
// x * right + y * up + kTunnelZoom * forward.
constant float kTunnelZoom = 1.4;

// Where the vignette reaches black, in half heights from the middle of the
// canvas. No ray inside that looks backward, however sharp the bend.
constant float kTunnelVignette = 2.1213;

// The step count past which the rock gets no brighter.
constant float kTunnelFullCount = 36.0;

// Where the flight is, from TunnelFlight.Frame in TunnelVisualizer.swift,
// which has the same layout.
struct TunnelFrame {
    float3 right, up, forward;    // the camera's axes; it sits at the origin
    float4 sway;                  // phases of the centerline's four sines
    float4 cavern;                // knots of the bore's slow breathing…
    float2 eye;                   // the centerline at the camera
    float cavernPhase;            // …and where between them the camera is
    float start;                  // depth of the wall's first row
    float spin, ring, rib;        // phases of the ridges, waveform and ribs
    float twinkle, glitter;
    float steam;
    float hue, steamHue;
    int row;                      // the row of rock the wall starts at,
                                  //   counted from where the flight set out
};
static_assert(sizeof(TunnelFrame) == 144,
              "TunnelFrame must stay byte-identical to TunnelFlight.Frame");

// One mip level of the wall over the rows that use it, from
// TunnelVisualizer.Section, which has the same layout.
struct TunnelSection {
    uint shift;        // the mip level
    uint first, rows;  // the rows it covers, counted at that level
    uint column, row;  // where its entries start in the tables below
};
static_assert(sizeof(TunnelSection) == 20,
              "TunnelSection must stay byte-identical to TunnelVisualizer.Section");

// Rows of rock to carve, from TunnelRock.Patch in TunnelVisualizer.swift,
// which has the same layout.
struct TunnelPatch {
    float ripple;  // the Ripple slider
    uint shift;    // the mip level
    int first;     // counted at that level from where the flight set out
    uint rows;
};
static_assert(sizeof(TunnelPatch) == 16, "TunnelPatch must stay byte-identical to TunnelRock.Patch");

struct TunnelLook {
    half3 middle, cosine, sine;  // the strata at hue t: middle
                                 //   + cosine * cos(2πt) - sine * sin(2πt)
    half3 twice, crosswise;      //   + twice * cos(4πt) - crosswise * sin(4πt)
    half3 pulse, fog, steam;
    half gain, haze, flare;
    half relief;                 // how much the crags stand out, see tunnelCrevice
    float height;                // of the canvas, in pixels
    float lamp;                  // how far off the rock is fully lit
    float2 edge;                 // how far out the picture goes, in half
                                 //   heights of the canvas
};
static_assert(sizeof(TunnelLook) == 88, "mirrored by TunnelVisualizer.lookStride");

struct TunnelColumn {
    float2 direction;
    half2 ridge;               // sine and cosine parts of the spiral ridges
    half bulge, shine, hue;
    packed_half3 rib, spark;
};
static_assert(sizeof(TunnelColumn) == 32, "mirrored by TunnelVisualizer.columnStride");

struct TunnelRow {
    float2 center;             // the middle of the bore
    float z, bore;             // its depth, and its radius before the columns' share
    half2 ridge;
    ushort2 rock;              // the two rows of rock it lies between…
    half blend;                // …and how far it is from one to the other
    half extent;               // the depth it covers, a row of rock at the least
    half cap, rib, twinkle, pulse, clear;
};
static_assert(sizeof(TunnelRow) == 40, "mirrored by TunnelVisualizer.rowStride");

constexpr sampler tunnelWrap(coord::normalized, filter::linear, mip_filter::nearest,
                             s_address::repeat, t_address::clamp_to_edge);
constexpr sampler tunnelRepeat(coord::normalized, filter::linear, address::repeat);

// ---- the rock

// Random value at a lattice point. Integer arithmetic, so that every cell of
// the lattice is as random as the first. The rock kernel comes here a few
// hundred times per texel, and 16 bits turn into a float faster than 32.
static float tunnelHash(int3 c) {
    uint h = uint(c.x) * 374761393u + uint(c.y) * 668265263u + uint(c.z) * 2147483647u;
    h = (h ^ (h >> 13)) * 1274126177u;
    h = (h ^ (h >> 16)) * 2246822519u;
    return float(ushort(h >> 16)) * (1.0 / 65536.0);
}

// 3D value noise. Its depth comes in two parts, because one float for the
// whole distance flown would blur the finest crags within hours: `block`
// counts blocks of 2^kTunnelBlockBits rows of rock, and `along` runs from 0
// to 1 over the next one. `cells` of noise go into a block.
constant int kTunnelBlockBits = 12;
static float tunnelNoise(float2 p, int block, float along, int cells) {
    float3 q = float3(p, along * float(cells));
    int3 i = int3(floor(q));
    float3 f = q - float3(i);
    f = f * f * (3.0 - 2.0 * f);
    i.z += block * cells;
    float n000 = tunnelHash(i);
    float n100 = tunnelHash(i + int3(1, 0, 0));
    float n010 = tunnelHash(i + int3(0, 1, 0));
    float n110 = tunnelHash(i + int3(1, 1, 0));
    float n001 = tunnelHash(i + int3(0, 0, 1));
    float n101 = tunnelHash(i + int3(1, 0, 1));
    float n011 = tunnelHash(i + int3(0, 1, 1));
    float n111 = tunnelHash(i + int3(1, 1, 1));
    return mix(mix(mix(n000, n100, f.x), mix(n010, n110, f.x), f.y),
               mix(mix(n001, n101, f.x), mix(n011, n111, f.x), f.y), f.z);
}

// Which way column coordinate `u` faces: +x, +y, -x and -y at 0, 1/4, 1/2
// and 3/4. It walks a diamond pushed out to near a circle, which tunnelGap
// can undo without a square root or an arctangent, so the length is only
// close to 1.
static float2 tunnelDirection(float u) {
    float x = u < 0.5 ? 1.0 - 4.0 * u : 4.0 * u - 3.0;
    float2 p = float2(x, u < 0.5 ? 1.0 - fabs(x) : fabs(x) - 1.0);
    return p / (1.0 - 1.17157 * fabs(p.x * p.y));
}

// A 64-cell cube of random values, for the noise that moves through the
// cave and so can't be part of the rock: glitter and steam.
kernel void tunnelLattice(texture3d<float, access::write> lattice [[texture(0)]],
                          uint3 id [[thread_position_in_grid]]) {
    lattice.write(tunnelHash(int3(id)), id);
}

// What the strata below average out to.
constant float kTunnelMeanStrata = 0.4375;

// The rock: how far it stands out, and the strata that color it. Rows are
// carved once, shortly before the flight gets to see them, and what is in
// view all over again when the Ripple slider moves, because taller crags are
// not the same ones stretched: they lean over further.
kernel void tunnelRock(constant TunnelPatch& patch [[buffer(0)]],
                       texture2d<float, access::write> crags [[texture(0)]],
                       texture2d<float, access::write> strata [[texture(1)]],
                       uint2 id [[thread_position_in_grid]]) {
    int row = patch.first + int(id.y), bits = kTunnelBlockBits - int(patch.shift);
    int block = row >> bits;
    float along = (float(row & ((1 << bits) - 1)) + 0.5) / float(1 << bits);
    uint2 texel = uint2(id.x, uint(row) % uint(kTunnelRing));
    float2 direction = normalize(tunnelDirection((float(id.x) + 0.5) / float(crags.get_width())));
    float ripple = patch.ripple;
    // Heavily weighted first octave with the frequency *tripling* per
    // octave (after "Sailing Beyond"); the power curve turns it into
    // terraced, cliff-like billows rather than soft lumps. 0 to 1.11.
    auto carve = [&](float radius) {
        float2 p = direction * radius * 1.65;
        float n = 0.25 * tunnelNoise(p, block, along, 88)
                + 0.0625 * tunnelNoise(p * 3.0 + 31.0, block, along, 264)
                + 0.015625 * tunnelNoise(p * 9.0 + 77.0, block, along, 792);
        return pow(n * 3.3, 1.3);
    };

    // The noise fills the space of the cave, so the radius it carves is the
    // one it is read at. With crags this tall it would carve overhangs, and
    // a wall with one radius per texel can only follow those with sheer
    // faces a texel wide. Drawing the radii it is read at closer together
    // as the crags grow keeps them just short of that.
    float bore = 1.25 - 0.30 * ripple, height = max(0.42 * ripple, 1e-3);
    float middle = bore + 0.36 * height, spread = pow(max(ripple, 1.0), -1.5);
    auto gap = [&](float radius) {
        return bore + height * carve(middle + spread * (radius - middle)) - radius;
    };
    // The surface in view is the first on the way out from the axis: step
    // outward to just past it, then close in on it.
    float inner = bore, outer = bore, before = gap(bore), after = before;
    for (int i = 0; i < 8 && after > 0.0; i++) {
        inner = outer;
        before = after;
        outer += height * 0.14;
        after = gap(outer);
    }
    float radius = outer;
    for (int i = 0; i < 4; i++) {
        radius = mix(inner, outer, before / max(before - after, 1e-6));
        float left = gap(radius);
        if (left > 0.0) { inner = radius; before = left; } else { outer = radius; after = left; }
    }
    crags.write((radius - bore) / height / kTunnelCragScale, texel);

    float2 q = direction * radius * 0.35;
    strata.write(0.5 * tunnelNoise(q + 11.0, block, along, 19)
                 + 0.25 * tunnelNoise(q * 2.03 + 23.0, block, along, 38)
                 + 0.125 * tunnelNoise(q * 4.12 + 5.0, block, along, 77), texel);
}

// ---- once per frame, per column and per row

// Depth in rows of rock at row coordinate `y` of the wall…
static float tunnelDepth(float y) {
    return y - 0.5 * clamp(y - kTunnelNear, 0.0, 2.0 * kTunnelNearDepth)
        + max(y - kTunnelBreak, 0.0);
}

// …and the row coordinate at a depth.
static float tunnelRowAt(float depth) {
    return depth + clamp(depth - kTunnelNear, 0.0, kTunnelNearDepth)
        - 0.5 * max(depth - (kTunnelBreak - kTunnelNearDepth), 0.0);
}

// The mip level in use at `v`. A texel covers fewer pixels the further off
// it is, and from about two units on these keep it a few pixels wide.
// Compared rather than computed, because a level that rounds the other way
// reads rows nobody has written.
static float tunnelLevel(float v) {
    return v < kTunnelMiddle / kTunnelRows ? 0.0 : v < kTunnelFar / kTunnelRows ? 1.0 : 2.0;
}

// Where the tunnel's centerline sits at depth z: layered incommensurate
// sines, so the path winds forever without repeating. The amplitude is on
// the order of the bore radius — that is what makes curves actually occlude
// instead of just leaning. TunnelFlight.center is the same curve.
static float2 tunnelCenter(float z, constant TunnelFrame& f, float bend) {
    float4 s = sin(f.sway + z * float4(0.31, 0.17, 0.23, 0.13));
    return float2(s.x + 0.6 * s.y, s.z + 0.6 * s.w) * 0.55 * bend - f.eye;
}

kernel void tunnelLook(constant VizUniforms& u [[buffer(0)]],
                       constant TunnelFrame& f [[buffer(3)]],
                       device TunnelLook& look [[buffer(7)]]) {
    TunnelLook l;
    // Mineral coloring: a base hue steered by the timbre, on top of which
    // every texel adds its place between floor and ceiling and its strata.
    // Turning the palette by the base hue here leaves each texel with one sine and
    // cosine of its own place in it.
    PaletteWave w = paletteWave(u);
    float c, s = sincos(6.2831853 * (0.06 + u.centroid * 0.30), c);
    l.middle = half3(w.middle);
    l.cosine = half3(w.cosine * c + w.sine * s);
    l.sine = half3(w.cosine * s - w.sine * c);
    l.twice = half3(w.twice * (2.0 * c * c - 1.0));
    l.crosswise = half3(w.twice * (2.0 * s * c));

    // the whole scene breathes with the track's loudness (the demoscene
    // audio-exposure trick, driven by our smoothed RMS level). A light palette would
    // flash where a dark one doesn't, so it gets less light.
    float gain = (0.50 + 0.85 * u.level * u.sensitivity) * 1.6 * 0.75 / max(paletteLightness(u), 0.75);
    l.gain = half(gain);

    // every beat sends a ring of light down the tunnel, which the Pulse slider
    // scales: some of it in a color of its own, and most of it brightens the
    // rock that is there. Where Sensitivity or Glow leaves that dark, the ring gets
    // darker with it, because next to nothing else on the canvas it would flash. In a
    // light palette it gets less of it, and still less the louder the music is.
    l.flare = half(underway(u) * min(u.sensitivity, 1.0) * min(u.p[kTunnelGlow], 1.0)
                   * u.p[kTunnelPulse] * (1.6 + 0.8 * u.bass) * pow(paletteRoom(u), max(gain, 1.0)));
    l.pulse = half3(cosPalette(0.1 + u.centroid * 0.3, u)) * l.flare * 0.2h;
    // distance dissolves into palette haze that glows with the low end (Fog
    // slider) — the far end of the cave is never a picture, just glow
    l.fog = half3(cosPalette(0.6 + u.centroid * 0.25 + f.hue, u)
                  * (0.06 + 0.45 * u.bass * u.sensitivity));
    l.haze = half(0.010 * u.p[kTunnelFog]);
    // the mids and the presence band (vocals) pump the steam
    l.steam = half3(cosPalette(0.55 + u.centroid * 0.3 + f.steamHue, u)
                    * (0.35 + 1.6 * clamp(u.mid * u.sensitivity, 0.0, 1.0)
                       + 1.0 * clamp(u.presence * u.sensitivity, 0.0, 1.2)));
    l.height = max(u.resolution.y, 1.0);
    // The rock flies by faster than the eye can follow long before Speed is at its
    // end. Every crag that passes a spot lights it up once, so what is close to the
    // camera would flash. The faster it goes, the further ahead the lamp points
    // and the smoother the rock is lit; and deep crags get no more contrast than
    // the usual ones.
    float slower = 1.0 / max(u.speed, 1.0);
    l.lamp = 3.2 * (4.0 - 3.0 * slower);
    l.relief = half(slower / max(u.p[kTunnelRipple], 1.0));
    // the vignette is black from kTunnelVignette on
    l.edge = float2(min(u.resolution.x / l.height, kTunnelVignette), 1.0);
    look = l;
}

kernel void tunnelColumns(constant VizUniforms& u [[buffer(0)]],
                          constant float* bands [[buffer(1)]],
                          device TunnelColumn* columns [[buffer(4)]],
                          constant TunnelSection* sections [[buffer(6)]],
                          uint id [[thread_position_in_grid]]) {
    int s = 3;
    while (id < sections[s].column) { s--; }
    float across = (float(id - sections[s].column) + 0.5) * float(1 << sections[s].shift);
    TunnelColumn c;
    c.direction = tunnelDirection(across / kTunnelColumns);
    float2 d = normalize(c.direction);
    // Mirror-folded angle around the bore (0 = floor, 1 = ceiling): band 0
    // and band 63 never sit next to each other, so the spectrum wall has no
    // seam. y points up, so the bass really is at the floor.
    float fold = 0.5 + asin(clamp(d.y, -1.0, 1.0)) * M_1_PI_F;
    float energy = bandAt(bands, fold) * u.sensitivity;
    float glow = u.p[kTunnelGlow];

    // loud bands bulge the wall inward
    float e = clamp(energy, 0.0, 1.2);
    c.bulge = half(0.30 * e * e);
    // three spiral ridges, their depth from the low-mids: sine and cosine of
    // three times the angle, for the rows to turn by the spiral's phase
    float2 twice = float2(d.x * d.x - d.y * d.y, 2.0 * d.x * d.y);
    float2 thrice = float2(twice.x * d.x - twice.y * d.y, twice.x * d.y + twice.y * d.x);
    c.ridge = half2(thrice * (0.05 + 0.25 * clamp(u.lowMid * u.sensitivity, 0.0, 1.0)));

    // the bass→treble floor-to-ceiling gradient
    c.hue = half(fold * 0.45);
    e = clamp(energy, 0.0, 1.5);
    c.shine = half((0.35 + 3.0 * e * e) * glow);
    // ribs streaming past with the high-mids
    c.rib = half3(cosPalette(0.5 + fold * 0.3, u)
                  * (0.08 + 1.0 * clamp(u.highMid * u.sensitivity, 0.0, 1.2)) * glow);
    // glitter answering hi-hats and air. Hi-hats come too often to light up
    // anything larger, and close to the camera even a spark is large.
    c.spark = half3(cosPalette(0.85 + fold * 0.3 + u.centroid * 0.2, u)
                    * (1.6 * u.trebleBeat + 0.8 * u.air * u.sensitivity) * 2.0);
    columns[id] = c;
}

kernel void tunnelRows(constant VizUniforms& u [[buffer(0)]],
                       constant float* wave [[buffer(2)]],
                       constant TunnelFrame& f [[buffer(3)]],
                       device TunnelRow* rows [[buffer(5)]],
                       constant TunnelSection* sections [[buffer(6)]],
                       uint id [[thread_position_in_grid]]) {
    int s = 3;
    while (id < sections[s].row) { s--; }
    uint shift = sections[s].shift, index = sections[s].first + id - sections[s].row;
    float depth = tunnelDepth((float(index) + 0.5) * float(1 << shift));
    float z = f.start + (depth - 0.5) / kTunnelRowsPerUnit;
    TunnelRow r;
    r.center = tunnelCenter(z, f, u.p[kTunnelBend]);
    r.z = z;

    // the bore's own slow, irregular breathing: a drifting noise field, so
    // caverns open and close instead of repeating like a sine would
    float knot = f.cavernPhase + z * 0.06;
    int k = int(knot);
    float cavern = mix(f.cavern[k], f.cavern[min(k + 1, 3)], smoothstep(0.0, 1.0, fract(knot))) - 0.5;
    r.bore = 1.1
        + 0.5 * cavern
        + 0.35 * u.bass * u.sensitivity                     // bass blows the tunnel wide
        + u.p[kTunnelRipple] * (0.06 * waveAt(wave, fract(f.ring + z * 0.10)) - 0.30);
    float phase = f.spin - z * 0.4;
    r.ridge = half2(sin(phase), cos(phase));

    float rock = depth / float(1 << shift) - 0.5, whole = floor(rock);
    uint above = uint((f.row >> int(shift)) + int(whole));
    r.rock = ushort2(uint2(above, above + 1) % uint(kTunnelRing));
    r.blend = half(rock - whole);
    float extent = tunnelDepth(float((index + 1) << shift)) - tunnelDepth(float(index << shift));
    r.extent = half(max(extent, 1.0) / kTunnelRowsPerUnit);

    // The rows end somewhere, and there the bore rounds off to a point. What
    // varies along the wall fades out before that, and the lanes of the
    // spectrum are left to run together at the vanishing point: with no fog
    // and no bends the end is in plain view, and has to look like more of
    // the same.
    float left = tunnelDepth(kTunnelRows - 2.0) - depth;
    r.cap = half(sqrt(max(1.5 * left / kTunnelRowsPerUnit, 0.0)));
    r.clear = half(smoothstep(24.0, 14.0, z));

    float rib = fract(f.rib + z * 0.9);
    r.rib = half(smoothstep(0.10, 0.0, min(rib, 1.0 - rib))) * r.clear;
    r.twinkle = half(0.5 + 0.5 * sin(f.twinkle + z * 3.0)) * r.clear;
    // The ring sets out a little way ahead. From the camera on it would first
    // light up everything there is to see. Its length grows with the distance, so
    // it stays as wide on the canvas, which is as wide as it can be without flashing
    // in a light palette.
    float ring = 3.0 + 15.0 * sinceBeat(u);
    r.pulse = half(exp(-fabs(z - ring) / (0.10 * ring))) * r.clear;
    rows[id] = r;
}

// The centerline, for the march and the mesh to look up by `v`.
kernel void tunnelLine(constant VizUniforms& u [[buffer(0)]],
                       constant TunnelFrame& f [[buffer(3)]],
                       texture2d<float, access::write> line [[texture(0)]],
                       uint id [[thread_position_in_grid]]) {
    float depth = tunnelDepth((float(id) + 0.5) * kTunnelRows / float(line.get_width()));
    float z = f.start + (depth - 0.5) / kTunnelRowsPerUnit;
    float2 center = tunnelCenter(z, f, u.p[kTunnelBend]);
    line.write(float4(center / kTunnelLineScale, 0.0, 0.0), uint2(id, 0));
}

// ---- the wall and the steam

// The bore before the crags: everything audible deforms it — see the
// comment at the top.
static float tunnelBore(constant TunnelColumn& c, constant TunnelRow& r) {
    return r.bore + dot(float2(r.ridge), float2(c.ridge)) - c.bulge;
}

// The rock behind a texel of the wall. Its columns are the wall's, and
// reading the two rows costs a fraction of filtering them.
static float tunnelStone(texture2d<float> rock, uint column, constant TunnelRow& r) {
    return mix(rock.read(uint2(column, r.rock.x)).x, rock.read(uint2(column, r.rock.y)).x, float(r.blend));
}

// Floors the bore radius so a worst-case pile-up of carvings can never
// close the tunnel over the camera (which rides the centerline).
static float tunnelRadius(float carved, constant TunnelRow& r) {
    return min(max(carved, 0.30), float(r.cap));
}

kernel void tunnelWall(constant VizUniforms& u [[buffer(0)]],
                       constant TunnelColumn* columns [[buffer(4)]],
                       constant TunnelRow* rows [[buffer(5)]],
                       constant TunnelSection& section [[buffer(6)]],
                       texture2d<float> crags [[texture(0)]],
                       texture2d<float, access::write> wall [[texture(1)]],
                       uint2 id [[thread_position_in_grid]]) {
    constant TunnelColumn& c = columns[section.column + id.x];
    constant TunnelRow& r = rows[section.row + id.y];
    float carved = tunnelBore(c, r)
        + u.p[kTunnelRipple] * 0.42 * kTunnelCragScale * tunnelStone(crags, id.x, r);
    wall.write(tunnelRadius(carved, r) / kTunnelRadiusScale, uint2(id.x, id.y + section.first));
}

// Value noise out of the lattice: one trilinear fetch, moved to where the
// smoothed weights would be.
static float tunnelSmoke(texture3d<float> lattice, float3 p) {
    float3 i = floor(p), f = p - i;
    return lattice.sample(tunnelRepeat, (i + f * f * (3.0 - 2.0 * f) + 0.5) / 64.0, level(0)).x;
}

// Volumetric steam (after "Sailing Beyond"): the mean of the noise between
// the camera and the wall, and the noise 0.4 in front of the camera. Both
// vary slowly across the wall, so the map is a small one and takes the crags
// at their average height.
kernel void tunnelSteam(constant VizUniforms& u [[buffer(0)]],
                        constant TunnelFrame& f [[buffer(3)]],
                        constant TunnelColumn* columns [[buffer(4)]],
                        constant TunnelRow* rows [[buffer(5)]],
                        constant TunnelSection& section [[buffer(6)]],
                        texture3d<float> lattice [[texture(0)]],
                        texture2d<float, access::write> steam [[texture(1)]],
                        uint2 id [[thread_position_in_grid]]) {
    constant TunnelColumn& c = columns[section.column + id.x];
    constant TunnelRow& r = rows[section.row + id.y];
    float radius = tunnelRadius(tunnelBore(c, r) + u.p[kTunnelRipple] * 0.15, r);
    float3 at = float3(r.center + c.direction * radius, r.z);
    float far = length(at);
    float3 rd = at / far, from = float3(f.eye * 0.9, f.steam);
    const int samples = 12;
    float sum = 0.0;
    for (int i = 0; i < samples; i++) {
        float t = mix(0.275, far, (float(i) + 0.5) / float(samples));
        sum += tunnelSmoke(lattice, rd * (0.9 * t) + from);
    }
    float near = tunnelSmoke(lattice, rd * (0.9 * 0.4) + from);
    steam.write(float4(sum / float(samples), near, 0.0, 0.0), id);
}

// ---- the light

// A ray from the camera, in the units of the textures it samples.
struct TunnelRay {
    float2 aside;       // sideways travel, in units of the centerline texture
    float rate, start;  // depth in rows of rock at distance t: rate * t + start
};

static TunnelRay tunnelRay(float3 rd, constant TunnelFrame& f) {
    TunnelRay ray;
    ray.aside = rd.xy / kTunnelLineScale;
    ray.rate = rd.z * kTunnelRowsPerUnit;
    ray.start = 0.5 - f.start * kTunnelRowsPerUnit;
    return ray;
}

// The signed-distance field: positive inside the air of the tunnel, zero at
// the wall, measured straight out from the centerline.
static float tunnelGap(TunnelRay ray, float t, texture2d<float> wall, texture2d<float> line) {
    float v = tunnelRowAt(ray.rate * t + ray.start) / kTunnelRows;
    float2 p = ray.aside * t - line.sample(tunnelWrap, float2(v, 0.5), level(0)).xy;
    // tunnelDirection backward: p is `away` times the direction at `u`. With
    // Bend at 0 the rays to the far end run along the centerline, where p is 0,
    // and fast math makes no promise about 0 / 0.
    float2 m = fabs(p);
    float sum = m.x + m.y, inverse = 1.0 / max(sum, 1e-7);
    float u = 0.25 - 0.25 * p.x * inverse;
    u = p.y < 0.0 ? 1.0 - u : u;
    float away = sum - 1.17157 * m.x * m.y * inverse;
    return wall.sample(tunnelWrap, float2(u, v), level(tunnelLevel(v))).x * kTunnelRadiusScale
        - away * kTunnelLineScale;
}

// A trace that steps 0.8 of the way to the nearest wall until it is within
// this of one…
constant float kTunnelTouch = 0.0025;

// …takes this many steps for its last stretch, of length `s`, when the gap
// closes evenly over it from `gap`.
static float tunnelLanding(float s, float gap) {
    return 0.8664 * s / gap * log2(gap / kTunnelTouch);
}

// How many steps such a trace takes to the wall, `far` away along `rd`,
// after a first one of length `first`. Grazing rays rack up iterations, and
// that count *is* the lighting: crevices, crags and silhouettes glow with no
// normal computation at all (the demoscene trick).
//
// Taking the steps is the expensive way to count them. Where the gap changes
// slowly there is one per 0.8 gaps of distance, less half the logarithm of
// what the gap shrinks by, because each step is as long as the gap was at
// its start. So this integrates 1 / (0.8 gap) with a handful of long
// strides, each taking the gap as linear, which makes its share
// stride / (0.8 * the logarithmic mean of the gaps at its ends); the ratio
// below is a close fit to that.
//
// `extent` is the depth the texel covers. A ray can enter rock before it
// gets to its texel, and then nobody sees the texel itself — but filtering
// reaches it from the visible ones past the crest in front, and those are
// the brightest there are, because the closer a ray shaves past a crest the
// more steps that takes it. So it goes on where they leave off, 32 steps up:
// any less and the light would fade out just short of the silhouette it is
// there to draw. Only right behind the crest, where the texel is on the near
// side's edge, it has to match that.
static float tunnelCount(float3 rd, float far, float first, float extent, constant TunnelFrame& f,
                         texture2d<float> wall, texture2d<float> line) {
    TunnelRay ray = tunnelRay(rd, f);
    // a gap smaller than this is mostly what filtering the wall got wrong
    const float least = 0.006;
    float left = far - first;
    float gap = max(tunnelGap(ray, first, wall, line), least);
    float count = 0.5 - 0.3466 * log2(gap / kTunnelTouch);
    while (left > 2.5 * extent && count < kTunnelFullCount) {
        float stride = min(4.0 * gap, 0.6 * left);
        float next = tunnelGap(ray, far - left + stride, wall, line);
        if (next < 0.0) {
            float hit = stride * gap / (gap - next);
            return mix(count + tunnelLanding(hit, gap), count + 32.0,
                       smoothstep(1.5 * extent, 4.0 * extent, left - hit));
        }
        next = max(next, least);
        count += 3.75 * stride * (gap + next) / (gap * gap + next * (4.0 * gap + next));
        left -= stride;
        gap = next;
    }
    return count + tunnelLanding(max(left, 0.001), gap);
}

// Vibrance, then tone: push saturation while still HDR, Reinhard tone map
// (c/(1+c)) so the additive pile-up rolls smoothly into 0...1 instead of
// clipping at white, and finish with a gentle S-curve — the deepened shadows
// and richer primaries keep the cave from going muddy.
static half3 tunnelTone(half3 col) {
    half luma = dot(col, half3(0.299, 0.587, 0.114));
    col = max(col * 1.5h - luma * 0.5h, 0.0h);
    col = col / (1.0h + col);
    return col * col * (3.0h - 2.0h * col);
}

// How much light a count is worth. At a `relief` of 1 that is all in the
// crevices, and at 0 the rock is lit evenly, about as bright on the whole.
static half tunnelCrevice(float count, half relief) {
    return mix(0.45h, half(min(0.85, count / 42.0) + 0.06), relief);
}

// The finished color of a texel of the wall, as the camera sees it.
//
// Two things in it go in whole steps, the march's count and the number of
// samples of steam, and the steps draw contour lines on the rock. Lines are
// too fine for this texture, so `color` is shaded with both numbers left as
// fractions, `counts` holds the two and what one more of each would add to
// the brightness, and tunnelFragment puts the steps in. It works in halves,
// which are finest around 0, so both are stored less the middle of their
// range.
kernel void tunnelLight(constant TunnelFrame& f [[buffer(3)]],
                        constant TunnelColumn* columns [[buffer(4)]],
                        constant TunnelRow* rows [[buffer(5)]],
                        constant TunnelSection& section [[buffer(6)]],
                        constant TunnelLook& look [[buffer(7)]],
                        texture2d<float> wall [[texture(0)]],
                        texture2d<float> line [[texture(1)]],
                        texture3d<float> lattice [[texture(2)]],
                        texture2d<float> steam [[texture(3)]],
                        texture2d<float> strata [[texture(4)]],
                        texture2d<half, access::write> color [[texture(5)]],
                        texture2d<float, access::write> counts [[texture(6)]],
                        uint2 id [[thread_position_in_grid]]) {
    constant TunnelColumn& c = columns[section.column + id.x];
    constant TunnelRow& r = rows[section.row + id.y];
    uint2 texel = uint2(id.x, id.y + section.first);
    float radius = wall.read(texel, section.shift).x * kTunnelRadiusScale;
    float3 at = float3(r.center + c.direction * radius, r.z);

    // Texels out of the picture stay black. The margin is wider than a
    // texel, so next to none of them gets blended into one that shows.
    float3 view = float3(dot(at, f.right), dot(at, f.up), dot(at, f.forward));
    float2 screen = kTunnelZoom * view.xy;
    if (any(fabs(screen) > look.edge * view.z + 0.35)) {
        color.write(0.0h, id);
        counts.write(0.0, id);
        return;
    }
    screen /= max(view.z, 0.05);

    // The march sets out from the centerline, where no column is nearer than
    // another. Its first step goes by column 0.
    float far = length(at);
    uint camera = uint(0.5 - f.start * kTunnelRowsPerUnit);
    float first = 0.8 * kTunnelRadiusScale * wall.read(uint2(0, camera), 0).x;
    float count = min(tunnelCount(at / far, far, first, float(r.extent), f, wall, line), kTunnelFullCount);
    count = mix(kTunnelFullCount, count, float(r.clear));

    // Mineral coloring: the same noise family that carved the rock steers
    // the hue on top of the floor-to-ceiling gradient, so colored strata
    // run through the walls. `lit` is what the crevice light falls on.
    float layer = mix(kTunnelMeanStrata, tunnelStone(strata, id.x, r), float(r.clear));
    float cosine, sine = sincos(6.28318 * (float(c.hue) + 1.1 * layer), cosine);
    half3 lit = (look.middle + look.cosine * half(cosine) - look.sine * half(sine)
                 + look.twice * half(2.0 * cosine * cosine - 1.0)
                 - look.crosswise * half(2.0 * sine * cosine))
        * (c.shine + look.flare * r.pulse) + half3(c.rib) * r.rib;

    // glitter veins: soft pow-shaped noise spots tinted by the palette,
    // twinkling as they stream past (hard hash cells here read as flat gray
    // confetti — never again)
    float3 vein = float3((at.xy + f.eye) * 13.0, f.glitter + r.z * 13.0);
    half spot = max(half(tunnelSmoke(lattice, vein)) - 0.72h, 0.0h) * 3.5h;
    half3 own = half3(c.spark) * (spot * spot * spot * r.twinkle) + look.pulse * r.pulse;

    // What is about to go past the camera does so within a few frames, and bright
    // crags would flicker there. So the lamp is on what lies ahead.
    lit *= half(mix(0.25, 1.0, smoothstep(0.3, look.lamp, far)));

    half air = half(1.0 / (1.0 + far * far * float(look.haze)));
    lit *= air;
    own = mix(look.fog, own, air);

    // Steam is the cube of a sum: samples of the noise a quarter of a unit
    // apart, from the wall to 0.4 in front of the camera, 16 at most. Where the
    // wall gets far enough away for one more, that goes in next to the camera.
    float samples = clamp(far * 4.0 - 1.6, 0.0, 15.5);
    float2 uv = (float2(texel) + 0.5) / (float2(kTunnelColumns, kTunnelRows) / float(1 << section.shift));
    float2 noise = steam.sample(tunnelWrap, uv, level(0)).xy;
    half thin = half(0.0675 * noise.x * samples), thick = thin + half(0.0675 * noise.y);

    // exposure and vignette
    half gain = look.gain * half(smoothstep(kTunnelVignette * kTunnelVignette, 0.8, dot(screen, screen)));
    lit *= gain;
    own = (own + look.steam * (thin * thin * thin)) * gain;
    half3 puff = look.steam * ((thick * thick * thick - thin * thin * thin) * gain);

    // A lane so bright that the tone map has no more room for it gets less
    // contrast instead, or its crags would go from black to white.
    half relief = look.relief * min(1.0h, 1.2h / (c.shine * look.gain));
    half3 light = lit * tunnelCrevice(count, relief) + own;
    half3 col = tunnelTone(light);
    half3 brighter = tunnelTone(lit * tunnelCrevice(count + 1.0, relief) + own);
    half3 steamier = tunnelTone(lit * tunnelCrevice(count, relief) + own + puff);
    const half3 weights = half3(0.299, 0.587, 0.114);
    half2 more = half2(dot(brighter - col, weights), dot(steamier - col, weights));

    // tunnelFragment draws the edge of a step one pixel wide, so it has to know
    // how many pixels a whole step takes. It measures that for the march. The
    // samples only go by distance, and `sharp` is their number of pixels on a
    // wall that runs straight ahead. Close to the camera it is too low, but the
    // steam there is too thin to see.
    float sharp = kTunnelZoom * radius * look.height / (8.0 * far * max(r.z, 0.1));
    color.write(half4(mildRed(col, light), half(clamp(sharp, 1.0, 1000.0))), id);
    counts.write(float4(count - 18.0, samples - 8.0, float2(more / max(dot(col, weights), 1e-3h))), id);
}

// ---- drawing it

struct TunnelPoint {
    float4 position [[position]];
    // In the textures of the section being drawn. One triangle covers so
    // little depth that leaving out the perspective shows nowhere, and it makes
    // every pixel cheaper.
    //
    // Where a triangle covers a sample but not the middle of the pixel, this
    // reaches past its edge, and a few pixels a frame along the silhouettes take
    // their color from elsewhere on the wall. Interpolating at the centroid ends
    // that, but adds almost a quarter to the cost of the whole frame.
    float2 uv [[center_no_perspective]];
};

// `grid` holds a vertex's column and row, and how many rows of rock there
// are between its ring and the one before it where that is more than
// TunnelFlight moves the wall by. Those rings move back to a multiple of it
// in the rock: a mesh that slid over the crags would make them boil.
vertex TunnelPoint tunnelVertex(uint id [[vertex_id]],
                                constant VizUniforms& u [[buffer(0)]],
                                constant TunnelFrame& f [[buffer(3)]],
                                const device ushort3* grid [[buffer(4)]],
                                constant TunnelSection& section [[buffer(6)]],
                                texture2d<float> wall [[texture(0)]],
                                texture2d<float> line [[texture(1)]]) {
    uint3 g = uint3(grid[id]);
    float row = float(g.y);
    if (g.z > 0) { row -= 0.5 * float((uint(f.row) + uint(tunnelDepth(row))) % g.z); }

    float2 uv = float2(float(g.x) / kTunnelColumns, row / kTunnelRows);
    float radius = wall.sample(tunnelWrap, uv, level(tunnelLevel(uv.y))).x * kTunnelRadiusScale;
    float2 center = line.sample(tunnelWrap, float2(uv.y, 0.5), level(0)).xy * kTunnelLineScale;
    float3 at = float3(center + tunnelDirection(uv.x) * radius,
                       f.start + (tunnelDepth(row) - 0.5) / kTunnelRowsPerUnit);

    TunnelPoint o;
    o.uv = float2(uv.x, (row / float(1 << section.shift) - float(section.first)) / float(section.rows));
    // Depth runs from 1 at 0.05 units to 0 at infinity.
    o.position = float4(dot(at, f.right) * kTunnelZoom * u.resolution.y / u.resolution.x,
                        dot(at, f.up) * kTunnelZoom, 0.05, dot(at, f.forward));
    return o;
}

fragment half4 tunnelFragment(TunnelPoint in [[stage_in]],
                              texture2d<half> color [[texture(0)]],
                              texture2d<half> counts [[texture(1)]]) {
    half4 lit = color.sample(tunnelWrap, in.uv);
    half4 n = counts.sample(tunnelWrap, in.uv);
    // How far each count is from the next whole number, with the jump at whole
    // numbers smoothed over a pixel. Where the march's is flat its width is 0,
    // which has to stay out of the division.
    half2 sharp = half2(1.0h / saturate(fwidth(n.x) + 1e-3h), lit.a);
    half2 past = n.xy - rint(n.xy);
    half2 rise = saturate(past * sharp + 0.5h) - past;
    return half4(lit.rgb + lit.rgb * dot(rise, n.zw), 1.0h);
}
