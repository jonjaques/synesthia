// All shader code for the built-in visualizers, compiled at build time into
// the app's default Metal library (loaded via device.makeDefaultLibrary()).
//
// A primer for readers new to shaders: a *vertex* function runs once per
// vertex and decides where geometry lands on screen; a *fragment* function
// runs once per covered pixel and decides its color; a *kernel* draws nothing
// and runs once per cell of a grid, to fill a texture or a buffer.
//
// The simplest visualizer is one fragment function over the whole window,
// which works out every pixel from its coordinates, the clock and the audio
// uniforms (the style popularized by Shadertoy). But there are millions of
// pixels, so the built-in ones do as little there as they can: they draw what
// never moves once, work out what is smooth on a small grid or at the corners
// of triangles, and leave the pixels to put it together. Each section starts by
// saying how.
//
// External visualizer plugins (a roadmap item) wouldn't compile into this
// library; they can ship MSL source and compile it at load time with
// MTLDevice.makeLibrary(source:), which is how this whole file used to work.

#include <metal_stdlib>
using namespace metal;

// Layout must match VizUniforms in VisualizerCore.swift exactly (42 floats /
// 168 bytes). The CPU fills that Swift struct each frame and copies its raw
// bytes here; see VisualizerCore.swift for what each field means.
//
// `p` is the visualizer's own options, each in the slot its descriptor names —
// an array rather than p0…p15 fields so it can be indexed: each visualizer names
// its slots with `constant int k…` below, and a future generic host for data-only
// plugins can map declared options onto slots it knows nothing about.
struct VizUniforms {
    float2 resolution;
    float time;
    float dt;
    float bass;
    float mid;
    float treble;
    float level;
    float beat;
    float sensitivity;
    float speed;
    float palette;
    float p[16];
    float subBass;
    float lowMid;
    float highMid;
    float presence;
    float air;
    float trebleBeat;
    float flux;
    float centroid;
    float beatHit;        // 1 on the frame a kick was detected, else 0
    float trebleHit;      // 1 on the frame a hi-hat/snare transient landed
    float beatCount;      // kicks counted since launch
    float frame;          // frames rendered since launch
    float reduceMotion;   // 1 when the system Reduce Motion setting is on
    float intro;          // 0 → 1 ramp of the first visualizer; 1 for one that arrives in a crossfade
};

// The one invariant that used to be uncheckable: both structs are 42 floats,
// and the Swift side is pinned by VizUniformsTests. Editing one without the
// other now fails the build here or the test suite there, instead of silently
// reading every field one slot over.
static_assert(sizeof(VizUniforms) == 168,
              "VizUniforms must stay byte-identical to the Swift struct in VisualizerCore.swift");

struct FSQuadOut {
    float4 position [[position]];
    float2 uv;
};

// The standard "fullscreen triangle" trick: one triangle big enough that the
// screen rectangle is entirely inside it (clipped at the edges). Cheaper and
// simpler than two triangles forming a quad, and the vertex positions are
// generated from the vertex index — no vertex buffer needed at all.
// uv comes out as 0...1 across the visible screen.
vertex FSQuadOut fullscreenVertex(uint vid [[vertex_id]]) {
    float2 pos[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    FSQuadOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    out.uv = pos[vid] * 0.5 + 0.5;
    return out;
}

// ---------------------------------------------------------------- helpers

// Cosine palette (Íñigo Quílez): a + b*cos(2π(c*t + d)) per channel maps any
// scalar t to a smooth cyclic gradient. c is 1 in every palette, so it is left
// out here. The others must stay in sync with the CPU mirror in
// VisualizerCore.swift (Palettes.color).
//
// `which` is always a uniform, so the choice of coefficients can happen once
// per draw. Written as an if chain it stays in every pixel, and a table turns
// into memory reads; as selects the compiler moves it out of the shader.
static float3 paletteRow(int p, float3 prism, float3 ember, float3 ocean, float3 violet, float3 mono) {
    return select(select(select(select(prism, ember, p == 1), ocean, p == 2), violet, p == 3), mono, p == 4);
}

static float3 cosPalette(float t, float which) {
    int p = int(which + 0.5);
    //                       Prism   Ember                     Ocean                     Violet                    Mono
    float3 a = paletteRow(p, 0.50,   float3(0.55, 0.25, 0.12), float3(0.10, 0.35, 0.45), float3(0.40, 0.20, 0.50), 0.60);
    float3 b = paletteRow(p, 0.50,   float3(0.45, 0.35, 0.20), float3(0.25, 0.35, 0.45), float3(0.50, 0.30, 0.50), 0.40);
    float3 d = paletteRow(p, float3(0.00, 0.33, 0.67),
                                     float3(0.00, 0.12, 0.25), float3(0.00, 0.10, 0.20), float3(0.80, 0.90, 0.30), 0.00);
    return a + b * cos(6.28318 * (t + d));
}

// Samples the 64-band spectrum at a continuous position x in 0...1, linearly
// interpolating between neighboring bands so sweeps look smooth.
static float bandAt(constant float* bands, float x) {
    float f = clamp(x, 0.0, 0.9999) * 63.0;
    int i = int(f);
    return mix(bands[i], bands[min(i + 1, 63)], fract(f));
}

// Samples the 256-point waveform at x in 0...1, averaged with its neighbors
// to soften single-sample spikes. It snaps to whole samples, which shows as
// steps in anything drawn along x; `waveLerp` doesn't.
static float waveAt(constant float* wave, float x) {
    int i = int(clamp(x, 0.0, 0.9999) * 255.0);
    int a = max(i - 1, 0), b = min(i + 1, 255);
    return (wave[a] + wave[i] + wave[b]) / 3.0;
}

// Cheap 2D → pseudo-random hash in 0...1. Not statistically great, but fast
// and stable per input — used to scatter stars/particles deterministically.
static float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

// Value noise: random values at integer grid points, smoothly interpolated
// between them. Gives soft, organic variation rather than white noise.
static float vnoise(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f * f * (3.0 - 2.0 * f);
    float a = hash21(i);
    float b = hash21(i + float2(1.0, 0.0));
    float c = hash21(i + float2(0.0, 1.0));
    float d = hash21(i + float2(1.0, 1.0));
    return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

// Fractal Brownian motion: several octaves of noise, each at double the
// frequency and half the amplitude of the last. The classic recipe for
// clouds, smoke, and haze.
static float fbm(float2 p) {
    float v = 0.0, amp = 0.5;
    for (int i = 0; i < 4; i++) {
        v += amp * vnoise(p);
        p *= 2.03;
        amp *= 0.5;
    }
    return v;
}

// 2D rotation by angle a.
static float2 rot2(float2 p, float a) {
    float c = cos(a), s = sin(a);
    return float2(c * p.x - s * p.y, s * p.x + c * p.y);
}

// Distance to the edge of a box: negative inside, positive outside.
static float sdBox(float2 p, float2 b) {
    float2 d = fabs(p) - b;
    return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

// Same, with rounded corners of radius r (shrink the box, then inflate the
// field — the standard SDF rounding trick).
static float sdRoundBox(float2 p, float2 b, float r) {
    r = min(r, min(b.x, b.y));
    return sdBox(p, b - r) - r;
}

// Distance to the line segment ab.
static float sdSegment(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-8), 0.0, 1.0);
    return length(pa - ba * h);
}

// Coverage of a shape at distance `d` from its edge: 1 inside, 0 outside, and a
// ramp `aa` to either side of the edge. A pixel or so of it is what keeps an edge
// from crawling when it moves.
static float aaFill(float d, float aa) {
    return smoothstep(aa, -aa, d);
}

// ---------------------------------------------------------------- Crossfade
//
// From one visualizer to another. Both have drawn their picture into a texture
// (see Crossfade.swift), and one fullscreen triangle puts the canvas together.
//
// The new picture comes in behind a wide, soft wave that runs from the middle to
// the corners. The wave bends both pictures like a lens, red less than blue, and
// lights up what it passes. All the light in it is theirs, so between two dark
// pictures there is nothing to see. The old picture also grows as it goes, by up to
// a tenth. Behind the wave the new one is untouched, so the first frame and the
// last are exactly what the two visualizers draw on their own.
//
// With Reduce Motion nothing moves, and the pictures dissolve in place.

// Mirrored by CrossfadeRenderer.Frame.
struct CrossfadeFrame {
    float2 reach;     // from the middle to the right and the top edge; a corner is at distance 1
    float progress;   // 0 → 1
    float isCalm;     // 1 with Reduce Motion
};

constant float kCrossfadeWidth = 0.60;   // of the wave, in the same units as `reach`
constant float kCrossfadeLens = 0.055;   // how far it bends the picture at its crest

fragment half4 crossfadeFragment(FSQuadOut in [[stage_in]],
                                 constant CrossfadeFrame& frame [[buffer(0)]],
                                 texture2d<float> leaving [[texture(0)]],
                                 texture2d<float> arriving [[texture(1)]]) {
    constexpr sampler smp(filter::linear, address::clamp_to_edge);
    float t = frame.progress;
    float moving = 1.0 - frame.isCalm;
    float2 p = (in.uv * 2.0 - 1.0) * frame.reach;
    float r = length(p);

    // How much of the new picture there is here. The wave sets out fast and slows
    // down, like one that a kick has launched. A little noise keeps its front from
    // being a circle.
    float ragged = r + 0.16 * (vnoise(p * 3.0 + float2(7.0, 3.0 - 2.0 * t)) - 0.5) * smoothstep(0.0, 0.5, r);
    float front = mix(-kCrossfadeWidth - 0.08, 1.08, 1.0 - pow(1.0 - t, 2.2));
    float arrived = mix(1.0 - smoothstep(front, front + kCrossfadeWidth, ragged),
                        smoothstep(0.0, 1.0, t), frame.isCalm);
    float crest = 4.0 * arrived * (1.0 - arrived) * moving;

    // Both pictures are carried along by the wave, the old one farther the longer
    // it lasts.
    float2 outward = p / max(r, 1e-3);
    float bend = kCrossfadeLens * crest * smoothstep(0.0, 0.12, r);
    float3 was, is;
    for (int c = 0; c < 3; c++) {
        float2 from = p - outward * bend * (0.88 + 0.12 * float(c));
        float2 old = from / (1.0 + 0.10 * t * t * moving) / frame.reach;
        float2 now = from / frame.reach;
        was[c] = leaving.sample(smp, float2(old.x, -old.y) * 0.5 + 0.5)[c];
        is[c] = arriving.sample(smp, float2(now.x, -now.y) * 0.5 + 0.5)[c];
    }

    // Highlights change over first: what is brighter in the new picture comes
    // through the old one early, and what is brighter in the old one lingers.
    // Mixed as light, because halfway between two encoded colors is a dip.
    float brighter = max3(is.r, is.g, is.b) - max3(was.r, was.g, was.b);
    float share = saturate(arrived + 0.9 * brighter * arrived * (1.0 - arrived) * 2.0);
    float3 light = mix(was * was, is * is, share) * (1.0 + 0.8 * crest * crest * (1.0 - t));
    float3 color = sqrt(light);

    // Two dark gradients on top of each other band where either alone doesn't.
    color += (hash21(in.position.xy) - 0.5) / 255.0 * 4.0 * t * (1.0 - t);
    return half4(half3(color), 1.0h);
}

// ---------------------------------------------------------------- Spectrum Tunnel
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
// low-mids; the waveform rings the bore along its length; every kick throws
// a wall of light up the tunnel toward the camera; the mids, presence and
// onsets pump the steam; and the scene's exposure breathes with the track's
// overall loudness.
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
    half3 pulse, fog, steam;
    half gain, haze;
    float height;                // of the canvas, in pixels
    float2 edge;                 // how far out the picture goes, in half
                                 //   heights of the canvas
};
static_assert(sizeof(TunnelLook) == 64, "mirrored by TunnelVisualizer.lookStride");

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
    // A palette is one sine per channel that goes around once as t goes from
    // 0 to 1 (`c` in cosPalette is 1 for all of them), so three colors a
    // quarter turn apart are enough to rebuild every other.
    float hue = 0.06 + u.centroid * 0.30;
    float3 a = cosPalette(hue, u.palette);
    float3 b = cosPalette(hue + 0.25, u.palette);
    float3 c = cosPalette(hue + 0.5, u.palette);
    l.middle = half3(0.5 * (a + c));
    l.cosine = half3(0.5 * (a - c));
    l.sine = half3(0.5 * (a + c) - b);

    // every kick throws a wall of light up the tunnel toward the camera —
    // the Pulse slider scales it
    l.pulse = half3(cosPalette(0.1 + u.centroid * 0.3, u.palette)
                    * u.beat * u.p[kTunnelPulse] * (1.5 + 1.0 * u.bass));
    // distance dissolves into palette haze pulsing with the low end (Fog
    // slider) — the far end of the cave is never a picture, just glow
    l.fog = half3(cosPalette(0.6 + u.centroid * 0.25 + f.hue, u.palette)
                  * (0.06 + 0.45 * u.bass * u.sensitivity + 0.20 * u.flux));
    l.haze = half(0.010 * u.p[kTunnelFog]);
    // the mids, the presence band (vocals) and onsets pump the steam
    l.steam = half3(cosPalette(0.55 + u.centroid * 0.3 + f.steamHue, u.palette)
                    * (0.35 + 1.6 * clamp(u.mid * u.sensitivity, 0.0, 1.0)
                       + 1.0 * clamp(u.presence * u.sensitivity, 0.0, 1.2) + 0.8 * u.flux));
    // the whole scene breathes with the track's loudness (the demoscene
    // audio-exposure trick, driven by our smoothed RMS level)
    l.gain = half((0.50 + 0.85 * u.level * u.sensitivity) * (1.0 + 0.20 * u.flux) * 1.6);
    l.height = max(u.resolution.y, 1.0);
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
    c.rib = half3(cosPalette(0.5 + fold * 0.3, u.palette)
                  * (0.08 + 1.0 * clamp(u.highMid * u.sensitivity, 0.0, 1.2)) * glow);
    // glitter answering hi-hats and air
    c.spark = half3(cosPalette(0.85 + fold * 0.3 + u.centroid * 0.2, u.palette)
                    * (1.4 * u.trebleBeat + 0.8 * u.air * u.sensitivity) * 2.0);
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
    // beat 1 → 0 maps far → here
    r.pulse = half(exp(-fabs(z - (1.5 + u.beat * 10.0)) * 0.6));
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
// section comment.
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

static half tunnelCrevice(float count) {
    return half(min(0.85, count / 42.0) + 0.06);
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
    half3 lit = (look.middle + look.cosine * half(cosine) - look.sine * half(sine)) * c.shine
        + half3(c.rib) * r.rib;

    // glitter veins: soft pow-shaped noise spots tinted by the palette,
    // twinkling as they stream past (hard hash cells here read as flat gray
    // confetti — never again)
    float3 vein = float3((at.xy + f.eye) * 13.0, f.glitter + r.z * 13.0);
    half spot = max(half(tunnelSmoke(lattice, vein)) - 0.72h, 0.0h) * 3.5h;
    half3 own = half3(c.spark) * (spot * spot * spot * r.twinkle) + look.pulse * r.pulse;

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

    half3 col = tunnelTone(lit * tunnelCrevice(count) + own);
    half3 brighter = tunnelTone(lit * tunnelCrevice(count + 1.0) + own);
    half3 steamier = tunnelTone(lit * tunnelCrevice(count) + own + puff);
    const half3 weights = half3(0.299, 0.587, 0.114);
    half2 more = half2(dot(brighter - col, weights), dot(steamier - col, weights));

    // tunnelFragment draws the edge of a step one pixel wide, so it has to know
    // how many pixels a whole step takes. It measures that for the march. The
    // samples only go by distance, and `sharp` is their number of pixels on a
    // wall that runs straight ahead. Close to the camera it is too low, but the
    // steam there is too thin to see.
    float sharp = kTunnelZoom * radius * look.height / (8.0 * far * max(r.z, 0.1));
    color.write(half4(col, half(clamp(sharp, 1.0, 1000.0))), id);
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

// ---------------------------------------------------------------- Aurora
//
// A night sky with haze, ground fog, a star field that flashes with the
// percussion, and up to eight aurora ribbons — one per instrument group,
// sub-bass at the bottom of the sky through air at the top, each with its own
// motion personality and each shaded along its length by the fine spectrum
// inside its own range.
//
// A ribbon is a curve across the canvas, which follows the waveform, and a glow
// that falls off with the vertical distance to it.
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

// Beat lift with onset shimmer, then vibrance. Both are linear, so they can go
// on each light before the lights are added up, which leaves only the tone
// curve to do per pixel. Vibrance can push a channel below zero; it is the sum
// that gets clamped.
static float3 auroraLight(float3 color, constant VizUniforms& u) {
    color *= 1.0 + 0.18 * u.beat + 0.10 * u.flux;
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

// The waveform at x, averaged over a bell-shaped window that reaches 2.5 samples
// to either side. A full mix throws neighboring samples to opposite sides. With a
// narrower window the ribbons turn into a net of thin crossing lines, and a wider
// one leaves little of the music in them.
static float auroraWave(constant float* wave, float x) {
    float s = clamp(x, 0.0, 1.0) * 255.0;
    int first = int(s) - 2;
    float sum = 0.0;
    for (int i = first; i < first + 6; i++) {
        float d = (float(i) - s) / 2.5;
        float weight = saturate(1.0 - d * d);
        sum += weight * weight * wave[clamp(i, 0, 255)];
    }
    // divided by the area under the bell
    return sum * (3.0 / 8.0);
}

// One ribbon's register and what it is doing this frame: everything about the
// ribbon that is the same along its whole length. Each register has its own
// motion personality — lows are fat and slow and jump on the kick, mids carry
// the waveform (melody and vocals) and answer onsets, highs are thin and fast
// and shiver on hi-hats.
struct AuroraVoice {
    float place;      // 0 for the lowest ribbon on screen, 1 for the highest
    float reg;        // 0 for sub-bass, 1 for air
    float energy;     // how loud the register is
    float transient;  // lows jump on the kick, mids on onsets, highs on hi-hats
    float swing;      // how far the waveform throws the ribbon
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
    int index = int(v.place * 7.0 + 0.5);
    v.reg = float(index) / 7.0;
    v.energy = clamp(registers[index] * u.sensitivity, 0.0, 1.3);
    v.transient = u.beat * (1.0 - smoothstep(0.15, 0.45, v.reg))
                + u.flux * exp(-pow((v.reg - 0.5) * 3.5, 2.0))
                + u.trebleBeat * smoothstep(0.55, 0.85, v.reg);
    // mids carry the waveform; lows and highs mostly ignore it
    v.swing = u.p[kAuroraHeight] * exp(-pow((v.reg - 0.5) * 2.4, 2.0)) * (0.5 + 0.8 * v.energy);
    // Only the last turn of each: added to a number this large, the position
    // along the ribbon would lose its digits, and the ribbon its smoothness.
    float3 rate = float3((0.4 + 1.6 * v.reg) * (0.6 + 0.8 * v.place), 2.0 + 3.0 * v.reg, 1.5 + v.place);
    v.phase = fract(u.time * u.speed * rate * (0.5 * M_1_PI_F)) * 2.0 * M_PI_F;
    return v;
}

// The height of a ribbon's curve at x.
static float auroraCurve(float x, thread const AuroraVoice& v,
                         constant VizUniforms& u, constant float* wave) {
    // low ribbons undulate slowly and widely, high ribbons shiver fast
    float sway = (0.065 * (1.0 - v.reg) + 0.018) * sin(x * (4.0 + 14.0 * v.reg) + v.phase.x);
    float ripple = 0.014 * v.reg * sin(x * (30.0 + 60.0 * v.reg) + v.phase.y)
                 * clamp(u.highMid * u.sensitivity, 0.0, 1.2);
    // Each ribbon reads its own stretch of the waveform. The stretches overlap
    // and end within it, because wrapping around from the last sample to the
    // first would break the ribbon in two.
    float w = auroraWave(wave, (x + v.place * 0.13) / 1.13) * v.swing;
    return 0.5
         + (v.place - 0.5) * 0.58
         + w
         + sway + ripple
         + 0.04 * v.transient * (1.0 - 0.5 * v.reg);
}

// One ribbon at x, for a field of `grid` cells. The field and the strips both
// get it from here, which is what makes the two parts of a glow add up.
static AuroraNode auroraNode(float x, int ribbon, uint2 grid, constant VizUniforms& u,
                             constant float* bands, constant float* wave) {
    AuroraVoice v = auroraVoice(ribbon, u);

    // Fat lows, thin highs, detailed by the fine spectrum inside this register,
    // which is spread across the screen so that every ribbon is a small
    // equalizer, and puffed by the register's transients.
    float local = clamp(bandAt(bands, (v.reg * 7.0 + x) / 8.0) * u.sensitivity, 0.0, 1.3);
    float curve = auroraCurve(x, v, u, wave);
    float thickness = (0.004 + 0.030 * v.energy) * (1.6 - 1.1 * v.reg)
                    * (0.6 + 0.9 * local) * (1.0 + 0.5 * v.transient);
    float falloff = 1.12 / thickness;
    // vertical curtain rays driven by the presence band
    float rays = 0.85 + 0.30 * sin(x * (90.0 + 20.0 * v.place) + v.phase.z)
               * clamp(u.presence * u.sensitivity * 1.5, 0.0, 1.0);
    float gain = rays * (0.10 + 0.85 * v.energy + 0.30 * local) * (1.0 + 0.45 * v.transient);

    // The reach is the shortest one the grid can carry. Interpolating between
    // cells comes out too dark by about step² / 8 times the curvature, which
    // peaks on the curve, and where a ribbon is steep the step between two
    // columns is mostly its rise. Lifting the field by a little under half of
    // that splits the error between too dark and too bright, so it can be twice
    // the tolerance to begin with. That takes one of the two reaches below,
    // whichever is shorter: the first for wide glows, the second for narrow ones.
    float2 cell = 1.0 / float2(grid - 1);
    float rise = max(fabs(curve - auroraCurve(x - cell.x, v, u, wave)),
                     fabs(curve - auroraCurve(x + cell.x, v, u, wave)));
    float stepSquared = cell.y * cell.y + rise * rise;
    float bend = gain * stepSquared / (2.0 * kAuroraTolerance);
    float reach = max(min(0.1875 * falloff * bend, sqrt(0.07 * bend)), cell.y);

    float3 hue = cosPalette(v.place * 0.85 + u.centroid * 0.2 + u.time * 0.015, u.palette);
    AuroraNode node;
    node.scale = half(1.0 / reach);
    node.center = curve * node.scale;
    node.falloff = half(falloff * reach);
    // `auroraSoften` never returns less than 0.5, so no distance goes negative.
    node.lift = half(min(0.05 * stepSquared / (reach * reach), 0.5));
    node.light = packed_half3(half3(auroraLight(hue, u) * gain));
    return node;
}

// Everything behind the ribbons except the stars.
static half3 auroraClouds(float2 uv, constant VizUniforms& u) {
    // Night-sky gradient, tinted faintly by the palette and the spectral
    // centroid so the sky's mood follows the music's brightness.
    float3 col = mix(float3(0.008, 0.010, 0.026), float3(0.016, 0.026, 0.050), uv.y);
    col += cosPalette(0.62 + u.centroid * 0.3, u.palette) * 0.012;

    // drifting haze that brightens with the low end, tinted by brightness
    float haze = fbm(uv * 3.0 + float2(u.time * 0.05 * u.speed, 0.0));
    col += cosPalette(0.6 + u.centroid * 0.3 + u.time * 0.01, u.palette) * haze
         * (0.03 + 0.10 * u.bass * u.sensitivity);

    // ground fog breathing with the sub-bass
    if (uv.y < 0.30) {
        float fog = fbm(float2(uv.x * 4.0 + u.time * 0.08 * u.speed, uv.y * 9.0));
        col += cosPalette(0.05, u.palette) * fog * (1.0 - smoothstep(0.0, 0.30, uv.y))
             * (0.04 + 0.30 * u.subBass * u.sensitivity);
    }
    return half3(auroraLight(col, u));
}

// How much is missing to white at this much light, with Reinhard tone mapping
// and a gentle S-curve, so that the ribbons saturate instead of washing out. The
// S-curve is smoothstep, which is symmetric: what it leaves of x / (1 + x) is
// smoothstep of 1 / (1 + x).
static float3 auroraMissing(float3 light) {
    float3 rest = 1.0 / (1.0 + light);
    return rest * rest * (3.0 - 2.0 * rest);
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
                        constant float* wave [[buffer(2)]],
                        constant uint2& grid [[buffer(4)]],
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
            nodes[column][ribbon] = auroraNode(x, ribbon, grid, u, bands, wave);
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
            float3 light = max(float3(red[i], green[i], blue[i]), 0.0);
            field.write(half4(half3(1.0 - auroraMissing(light)), 1.0h), uint2(left + id.x, rows[i]));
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
// `auroraMissing(sky)` to `auroraMissing(sky + light)`, and the ratio of the two
// is a factor that blending can apply: the `light` blend in
// `AuroraVisualizer.init` sets up new = old + this * (1 - old).
//
// Two small things are lost that way. A second light at the same pixel doesn't
// know about the first, so the spot where two crests cross is a few levels of an
// 8-bit display too dark. And vibrance makes the weakest channel of a saturated
// light negative, which would take a factor above 1. Leaving that channel alone
// makes a crest slightly paler.
static half4 auroraOver(half3 light, float2 at, texture2d<half> field) {
    float3 shown = float3(field.sample(auroraSampler, at).rgb);
    // the tone curve undone, to within a level of the result
    float3 curve = sqrt(shown / (2.7 - 1.4 * shown));
    float3 sky = curve / (1.0 - curve);
    float3 kept = auroraMissing(sky + float3(max(light, 0.0h))) / auroraMissing(sky);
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
                                          constant float* wave [[buffer(2)]],
                                          constant uint2& grid [[buffer(4)]]) {
    float x = float(vid / 2) / float(grid.x - 1);
    float side = vid % 2 == 0 ? -1.0 : 1.0;
    AuroraNode n = auroraNode(x, int(ribbon), grid, u, bands, wave);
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
    return auroraOver(in.light * crest, in.at, field);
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
// constellation and every kick a different (larger) one, so the sky visibly
// plays the drum kit.
vertex AuroraStarOut auroraStarVertex(uint id [[vertex_id]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      const device AuroraStar* stars [[buffer(1)]],
                                      constant uint2& grid [[buffer(4)]]) {
    AuroraStar s = stars[id];
    float twinkle = 0.45 + 0.55 * sin(u.time * (2.0 + 4.0 * s.phase) + s.phase * 40.0);
    // two independent, periodically reshuffled gates, one per drum
    float gateHat = step(0.55, fract(s.gate + floor(u.time * 1.5) * 0.618));
    float gateKick = step(0.45, fract(s.gate * 3.7 + floor(u.time * 2.0) * 0.618));
    float amp = (0.30 + 0.70 * twinkle) * (0.30 + 0.70 * clamp(u.air * u.sensitivity, 0.0, 1.0))
              + gateHat * u.trebleBeat * 1.3
              + gateKick * u.beat * 1.2;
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
    float3 tint = mix(float3(1.0), cosPalette(s.size, u.palette), 0.35);
    out.light = half3(auroraLight(tint, u) * amp);
    return out;
}

fragment half4 auroraStarFragment(AuroraStarOut in [[stage_in]],
                                  float2 point [[point_coord]],
                                  texture2d<half> field [[texture(0)]]) {
    half2 f = half2(fabs(point * 2.0 - 1.0)) * in.radius;
    half core = exp(-dot(f, f) * in.shape.x);
    // 4-point diffraction cross on the brightest few
    half cross = (exp(-f.x * 42.0h - f.y * 8.0h) + exp(-f.y * 42.0h - f.x * 8.0h)) * in.shape.y;
    return auroraOver(in.light * max(core + cross - in.shape.z, 0.0h), in.at, field);
}

// ---------------------------------------------------------------- Nebula
//
// The one that simulates: a particle cloud that lives in device-private memory
// and is advanced entirely on the GPU. The CPU encodes a dispatch and otherwise
// never touches it (see NebulaVisualizer.swift and ParticleSystem.swift for the
// buffers, and docs/rendering.md for why).
//
// Density asks for up to 131,072 particles, but nebulaSeed tells only 1,794 of
// them apart (NebulaCloud.swift finds them). Those are the *motes*: each is
// simulated and drawn once, with the light of every particle it stands for.
// Per frame:
//
//   1. nebulaStep      one thread per mote: forces, integration, and what the
//                      camera sees of it
//   2. nebulaSky       at the same time, the smoke, halos and dust lane, small,
//                      because nothing in them is sharp
//   3. the haze pass   a sixth as wide and as tall as the canvas: the glow of
//                      the motes and the scope, then nebulaHazeFragment puts the
//                      sky behind it, then the sprites wide enough to look no
//                      different this small
//   4. the final pass  what has to be sharp (stars, scope, the other sprites),
//                      added up in HDR; then nebulaResolveFragment adds the haze
//                      and takes the sum to the display
//
// Two kernels run on the first frame alone: nebulaSeed puts the motes in their
// places, and nebulaSmoke fills the tile that nebulaSky takes its smoke from.
//
// The simulation is *force-based*, not kinematic. The three bodies (bass core,
// mid disc, treble halo) define a target position for every particle, and the
// particle is pulled toward it by a spring while turbulence, comet impulses
// and the kick shockwave push it off — so it overshoots, lags, and streams,
// instead of tracking a formula exactly. The shapes stay legible while the
// motion between them becomes weather.

// Nebula's option slots, in the order NebulaVisualizer.descriptor declares
// them.
constant int kNebulaDensity = 0;
constant int kNebulaGlow = 1;
constant int kNebulaTrails = 2;
constant int kNebulaTurbulence = 3;
constant int kNebulaSwirl = 4;
constant int kNebulaOrbits = 5;
constant int kNebulaSpread = 6;
constant int kNebulaHalos = 7;
constant int kNebulaImpact = 8;
constant int kNebulaForm = 9;

// The first motes, one per band and in band order, hold most of the cloud: up
// to 1,854 particles each, where no other holds more than about a hundred.
constant uint kNebulaHeavyMotes = 64;
// How many particles' worth of light one spot can take before it stops getting
// much brighter (see nebulaCrowd).
constant float kNebulaCrowdLimit = 1800.0;

// The camera's zoom, the half width of a sprite of size 1 at distance 1, and
// the seconds of motion a trail shows.
constant float kNebulaZoom = 1.6;
constant float kNebulaSpriteScale = 0.012;
constant float kNebulaShutter = 0.035;

// Bloom is drawn, not blurred: every mote brings its own glow, the shape a
// Gaussian blur of this many pixels would have given it, holding this share of
// its light. What doesn't rise above the floor isn't shown, or the whole frame
// would haze over.
constant float kNebulaGlowPixels = 17.4;
constant float kNebulaGlowGain = 0.554;
constant half kNebulaGlowFloor = 0.08h;

// Sprites and glows are drawn out to where they add less light than this, which
// is a tenth of a level at the steepest part of the tone curve. The glows are
// wide and mostly faint: with the options at their defaults, this leaves less
// than a quarter of their area to draw.
constant float kNebulaCutoff = 0.0005;

// How far from the middle of a sprite its profile reaches zero, in half widths;
// the profile's integral; and its variance along either axis.
constant float kNebulaSpriteReach = 1.15;
constant float kNebulaSpriteFlux = 0.677;
constant float kNebulaSpriteVariance = 0.0919;

// A sprite with a half width of more pixels than this goes into the haze pass,
// where its tight core is still three and a half texels across. With Sensitivity
// and Glow high and Density low, such sprites are most of the pixels to fill.
constant float kNebulaWidePixels = 48.0;

// Which body a band belongs to: 0 = bass core (bands 0–11), 1 = mid disc
// (12–46), 2 = treble halo (47–63).
static int nebulaBody(int band) {
    return band < 12 ? 0 : (band >= 47 ? 2 : 1);
}

// One mote's simulation state, 80 bytes, living in device-private memory for
// the whole life of the visualizer. Mirrored by NebulaVisualizer.GPUParticle —
// not because the CPU reads one (it never does), but so the Swift side derives
// the buffer stride from a layout instead of a hand-written byte count.
struct NebulaParticle {
    float4 position;   // xyz world position, w spare
    float4 velHeat;    // xyz velocity, w heat (0…1, decays)
    float4 dirSpin;    // xyz orbit direction (unit), w spin rate
    float4 axisBand;   // xyz orbit axis, w band index 0…63
    float4 traits;     // x phase, y radius bias, z per-particle seed, w spare
};

static_assert(sizeof(NebulaParticle) == 80,
              "NebulaParticle must stay byte-identical to NebulaVisualizer.GPUParticle");

// What the camera sees of one mote. The step kernel writes it, so nothing that
// draws the mote has to project it again. Positions and lengths are in square
// space: y half-height 1, x before aspect correction. Mirrored by
// NebulaVisualizer.GPUMote, for its stride.
struct NebulaMote {
    float2 center;
    float2 along;      // unit direction it streaks in
    float2 extent;     // half length and half width of its sprite
    float2 glowExtent; // the same for its glow
    half4 light;       // rgb of its sprite, and how many extents out to draw it
    half4 glow;        // the same for its glow
};

static_assert(sizeof(NebulaMote) == 48,
              "NebulaMote must stay byte-identical to NebulaVisualizer.GPUMote");

// The axis the mid disc orbits: tilted off vertical and slowly precessing, so
// the disc leans and wanders over the course of a song. Shared by the kernel
// (which flattens the disc onto this plane) and the background (whose dust
// lane runs along it).
static float3 nebulaGalacticAxis(constant VizUniforms& u) {
    float precession = u.time * 0.02;
    return normalize(float3(0.30 * cos(precession), 1.0, 0.30 * sin(precession)));
}

// The nebula's three bodies: 0 = bass core, 1 = mid disc, 2 = treble halo.
// Each drifts on its own slow orbit — the heavy core lurches on kicks, the
// disc and halo counter-orbit around it, swinging wider as their register
// gets louder. The Orbit speed slider scales how fast they travel, Spread how
// far they roam — 0 collapses them back into one centered cloud.
//
// The step kernel, the halos and the dust lane all get a body's place from here,
// so it can't come apart from what belongs to it.
static float3 nebulaOrbCenter(int body, constant VizUniforms& u) {
    float t = u.time * u.speed * u.p[kNebulaOrbits];
    float spread = u.p[kNebulaSpread];
    if (body == 0) {
        float3 c = float3(0.20 * sin(t * 0.42), 0.10 * sin(t * 0.31 + 1.7), 0.16 * cos(t * 0.36));
        float3 lurch = float3(sin(t * 0.5), 0.3 * cos(t * 0.37), cos(t * 0.5));
        return (c + normalize(lurch) * (0.10 * u.beat)) * spread;
    }
    if (body == 1) {
        float a = t * 0.23;
        float radius = (0.45 + 0.30 * u.mid) * spread;
        return float3(cos(a), 0.22 * sin(a * 1.3), sin(a)) * radius;
    }
    float a = -t * 0.35 + 2.1;
    float radius = (0.70 + 0.45 * u.treble) * spread;
    return float3(radius * cos(a), 0.30 * sin(t * 0.55) * spread, radius * sin(a));
}

// The shared nebula camera: yaw/pitch orbit, centroid lean, kick dolly,
// perspective divide, slow roll. Returns square-space coordinates (y
// half-height 1, x before aspect correction) in xy and the perspective factor
// in z. The particle pass, the background halos and the dust lane all project
// through this, so everything sits in the same space.
static float3 nebulaProject(float3 world, constant VizUniforms& u) {
    float t = u.time * u.speed;
    // A non-uniform orbit around the whole cluster: the yaw speeds up and
    // slows down instead of turning at a constant rate, the pitch swings
    // from below the disc to high above it (leaned further by the spectral
    // centroid — bright music looks down, dark music up), and the distance
    // breathes in and out, so every pass frames the bodies differently.
    float yaw = t * 0.14 + 0.55 * sin(t * 0.047);
    float pitch = 0.55 * sin(t * 0.043) + 0.18 * (u.centroid - 0.5);
    float cy = cos(yaw), sy = sin(yaw);
    float cp = cos(pitch), sp = sin(pitch);
    float3x3 rotY = float3x3(float3(cy, 0.0, -sy), float3(0.0, 1.0, 0.0), float3(sy, 0.0, cy));
    float3x3 rotX = float3x3(float3(1.0, 0.0, 0.0), float3(0.0, cp, sp), float3(0.0, -sp, cp));
    float3 pos = rotX * (rotY * world);
    // Push the scene in front of the camera, then perspective-divide:
    // farther things land closer to center and draw smaller. The kick
    // envelope pulls the camera in, punching the whole frame on the beat.
    pos.z += 3.4 + 0.7 * sin(t * 0.037) - 0.35 * u.beat;
    float persp = 1.0 / max(pos.z, 0.25);
    float2 clip = pos.xy * persp * kNebulaZoom;
    // slow two-frequency roll so the scene never feels locked upright
    clip = rot2(clip, 0.09 * sin(t * 0.05) + 0.04 * sin(t * 0.013));
    return float3(clip, persp);
}

// Rodrigues' rotation: turn v around a unit axis by `angle`. The CPU
// simulation used a quaternion for this; in a kernel the closed form is
// cheaper and there is no quaternion type to reach for.
static float3 rotateAround(float3 v, float3 axis, float angle) {
    float c = cos(angle), s = sin(angle);
    return v * c + cross(axis, v) * s + axis * dot(axis, v) * (1.0 - c);
}

// The turbulence field the particles are stirred by, evaluated per particle
// per frame.
//
// Every component depends only on the *other* two axes, which makes the
// divergence ∂x/∂x + ∂y/∂y + ∂z/∂z exactly zero — this is the
// Arnold–Beltrami–Childress family of flows, and being divergence-free is the
// point. A field with sinks would vacuum the whole cloud into a few knots
// within seconds; an incompressible one shears it into filaments and sheets
// and keeps them moving. Two octaves, each incompressible, so their sum is
// too, for a dozen sin/cos — where the usual curl-of-noise field costs two
// dozen noise fetches per particle.
static float3 nebulaFlow(float3 p, float t) {
    float3 v = float3(sin(p.y * 1.7 + t) - cos(p.z * 1.3 - t * 0.7),
                      sin(p.z * 1.9 - t * 0.8) - cos(p.x * 1.5 + t * 0.6),
                      sin(p.x * 1.3 + t * 0.9) - cos(p.y * 1.7 - t * 0.5));
    float3 q = p * 2.7;
    v += 0.45 * float3(sin(q.y - t * 1.3) - cos(q.z + t * 1.1),
                       sin(q.z + t * 1.5) - cos(q.x - t * 1.2),
                       sin(q.x - t * 1.1) - cos(q.y + t * 1.4));
    return v;
}

// The linear half of the display transform: exposure lifted by 1.15, vibrance by
// 1.3. Being linear, it can be applied to each light before the lights are added
// up, which leaves the final pass only the curve to work out per pixel. A channel
// can come out negative; the curve clamps the sum.
static float3 nebulaVivid(float3 light) {
    return light * (1.15 * 1.30) - dot(light, float3(0.299, 0.587, 0.114)) * (1.15 * 0.30);
}

// Keeps one light small enough that a pile of a hundred still fits a half float.
static float3 nebulaCap(float3 light) {
    return light * min(1.0, 256.0 / max(max3(light.r, light.g, light.b), 1e-6));
}

// Trails: a sprite stretches along its own motion, which is what a camera does
// with a moving light in a long exposure. `travel` is how far it moved while the
// shutter was open, in half widths, capped so a comet stays a streak rather than
// a line across the frame.
static float nebulaStretch(float travel, constant VizUniforms& u) {
    return 1.0 + min(travel, 16.0) * 0.45 * u.p[kNebulaTrails];
}

// The light of one mote, in particles.
//
// Heavy motes cross all the time, each of them over a thousand particles at the
// default density. If their light simply added up, the bloom would flare at every
// crossing. So a spot fills up: the more light the heavy motes already bring to
// it, the less each of them adds. The others are too light to matter.
static float nebulaCrowd(uint self, float3 vel, float size, const device NebulaParticle* state,
                         constant ushort* weights, constant VizUniforms& u) {
    float own = float(weights[self]);
    if (self >= kNebulaHeavyMotes) { return own; }
    // The sprite's half width in world units, where the distance to the camera
    // cancels out, and its streak.
    float extent = max(size, 0.5) * (kNebulaSpriteScale / kNebulaZoom);
    float speed = length(vel);
    float3 heading = vel / max(speed, 1e-4);
    float stretch = nebulaStretch(speed * kNebulaShutter / extent, u);
    float crowd = own;
    for (uint i = 0; i < kNebulaHeavyMotes; i++) {
        float3 d = (state[i].position.xyz - state[self].position.xyz) / extent;
        float along = dot(d, heading);
        float d2 = dot(d, d) - along * along * (1.0 - 1.0 / (stretch * stretch));
        crowd += i == self ? 0.0 : float(weights[i]) * exp(-2.0 * d2);
    }
    float full = crowd / kNebulaCrowdLimit;
    return own / sqrt(1.0 + full * full);
}

// How close a light comes to the cutoff at its brightest: at 1 it is too faint
// to draw at all.
static float nebulaFaintness(float3 light) {
    return min(kNebulaCutoff / max(max3(light.r, light.g, light.b), 1e-6), 1.0);
}

// What the camera sees of a mote with this much light.
static NebulaMote nebulaSeen(float3 pos, float3 vel, float size, float3 light, constant VizUniforms& u) {
    float3 proj = nebulaProject(pos, u);
    // Where the mote was a moment ago, through the same camera. The difference
    // is its direction of travel *on screen*, which is what the sprite
    // stretches along — projecting the offset rather than rotating the
    // velocity by hand keeps the streak correct through the perspective divide
    // and the camera roll for free.
    float2 travel = proj.xy - nebulaProject(pos - vel * kNebulaShutter, u).xy;
    float travelLen = length(travel);
    float persp = proj.z;
    float pixel = 2.0 / max(u.resolution.y, 1.0);

    // Half width in square-space units. Floored at about a pixel so distant
    // dust doesn't flicker in and out between frames, and capped so a single
    // near mote can't cost a full-screen fill.
    //
    // The perspective factor is *itself* clamped before it scales the sprite:
    // it reaches 4 for a mote that swings right up to the camera, against ~0.3
    // for one out in the cloud, and letting that through unchecked turns every
    // close pass into a solid disc over a third of the frame.
    float halfSize = clamp(size * min(persp, 1.0) * kNebulaSpriteScale, 0.6 * pixel, 0.11);
    float stretch = nebulaStretch(travelLen / halfSize, u);
    // A streak spreads the same light over more pixels rather than adding
    // light, so its intensity comes down with the square root of its length.
    light /= sqrt(stretch);
    // Atmospheric perspective: the perspective factor stands in for how near
    // the mote is, so near ones run warm and bright, far ones cool and dim —
    // the cue that makes an additive cloud read as a volume with a front and a
    // back instead of a flat spray. Kept deliberately gentle: push the far tint
    // any bluer and the whole back half of the cloud goes one color, throwing
    // away the band-by-band hue the kernel just computed.
    float near = clamp((persp - 0.20) * 3.4, 0.0, 1.0);
    light *= mix(float3(0.74, 0.82, 1.02), float3(1.08, 1.00, 0.92), near);
    // …and then defocus takes over. A sprite this close is spreading a fixed
    // amount of light over a much larger area, so it has to dim as it grows,
    // the same argument as the streak above. Together these two make a close
    // pass read as a soft out-of-focus bokeh ball rather than a spotlight.
    light *= (0.40 + 0.60 * near) * min(1.0, 0.45 / max(persp, 0.02));

    NebulaMote m;
    m.center = proj.xy;
    m.along = travelLen > 1e-6 ? travel / travelLen : float2(1.0, 0.0);
    m.extent = halfSize * float2(stretch, 1.0);
    // The sprite ends where its two lobes, 1.45 high together, fall to the
    // cutoff. They have no inverse to solve for that radius, so this is a fit,
    // good to 2%.
    float3 vivid = nebulaVivid(nebulaCap(light));
    float reach = kNebulaSpriteReach * (1.0 - pow(nebulaFaintness(1.45 * vivid), 0.35));
    m.light = half4(half3(vivid), half(reach));

    // Blurring adds variances, so the glow is wider than the blur by the
    // sprite it came from. Its profile is (1 - r²)^8, a Gaussian that ends:
    // √20 sigmas out, with 20π/9 sigma² under it. This one can be solved for
    // the radius where it falls to the cutoff.
    float2 sigma = kNebulaGlowPixels * pixel;
    sigma = sqrt(sigma * sigma + kNebulaSpriteVariance * m.extent * m.extent);
    float3 glow = light * (kNebulaGlowGain * kNebulaSpriteFlux * m.extent.x * m.extent.y
                           / (6.98 * sigma.x * sigma.y));
    m.glowExtent = 4.472 * sigma;
    m.glow = half4(half3(nebulaCap(glow)), half(sqrt(1.0 - pow(nebulaFaintness(glow), 1.0 / 8.0))));
    return m;
}

// Cheap 3D → pseudo-random hash in 0…1. Which particles are alike follows from
// this function, so NebulaCloud.swift has to change along with it.
static float nebulaHash(float3 p) {
    p = fract(p * float3(443.897, 441.423, 437.195));
    p += dot(p, p.yzx + 19.19);
    return fract((p.x + p.y) * p.z);
}

// Seeds one mote, from the index of a particle it stands for.
kernel void nebulaSeed(device NebulaParticle* out [[buffer(1)]],
                       constant ushort* seeds [[buffer(6)]],
                       uint gid [[thread_position_in_grid]]) {
    uint index = seeds[gid];
    float fi = float(index);
    float h1 = nebulaHash(float3(fi, 1.7, 9.2));
    float h2 = nebulaHash(float3(fi, 5.1, 2.3));
    float h3 = nebulaHash(float3(fi, 8.9, 4.4));
    float h4 = nebulaHash(float3(fi, 3.3, 7.7));
    float h5 = nebulaHash(float3(fi, 6.6, 1.1));
    float h6 = nebulaHash(float3(fi, 2.2, 5.5));

    // A uniform direction on the sphere, analytically: z uniform in -1…1 and
    // the azimuth uniform gives equal area per band of z. (The CPU version
    // rejection-sampled the unit cube; a kernel wants no loops.)
    float z = h1 * 2.0 - 1.0;
    float a = h2 * 6.28318;
    float ring = sqrt(max(1.0 - z * z, 0.0));
    float3 dir = float3(ring * cos(a), z, ring * sin(a));

    // Orbit axis: perpendicular to the direction, so the particle circles its
    // body's center in its own plane.
    float3 axis = cross(dir, normalize(float3(h3, h4, h5) - 0.5 + 1e-3));
    axis = length(axis) > 0.01 ? normalize(axis) : float3(0.0, 1.0, 0.0);

    float radius = mix(0.6, 1.4, h4);
    NebulaParticle p;
    p.position = float4(dir * radius, 0.0);
    p.velHeat = float4(0.0);
    p.dirSpin = float4(dir, mix(0.15, 0.9, h5) * (h6 < 0.5 ? -1.0 : 1.0));
    // Bands are dealt round-robin by index, so however many particles there
    // are, they cover the whole spectrum evenly — which is what makes the
    // Density control safe to move at will.
    p.axisBand = float4(axis, float(index % 64u));
    p.traits = float4(h3 * 6.28318, mix(0.7, 1.35, h6), h2, 0.0);
    out[gid] = p;
}

// Advances one mote. This is the whole simulation; there is no CPU side.
kernel void nebulaStep(const device NebulaParticle* inState [[buffer(0)]],
                       device NebulaParticle* out [[buffer(1)]],
                       constant VizUniforms& u [[buffer(2)]],
                       constant float* bands [[buffer(3)]],
                       device NebulaMote* motes [[buffer(5)]],
                       constant ushort* weights [[buffer(7)]],
                       uint gid [[thread_position_in_grid]]) {
    NebulaParticle p = inState[gid];
    // One hitch (a window drag, a debugger pause) must not fling the cloud
    // apart; the host already clamps dt to 100 ms, this clamps it to a step
    // the spring below is unconditionally stable at.
    float dt = min(u.dt, 1.0 / 20.0);

    // Clamped rather than trusted: the band index is the one field that
    // indexes another buffer, and the seed is the only thing that ever sets it.
    int band = clamp(int(p.axisBand.w), 0, 63);
    int body = nebulaBody(band);
    float energy = min(bands[band] * u.sensitivity, 1.4);
    float phase = p.traits.x;
    float bias = p.traits.y;
    float seed = p.traits.z;

    float swirl = u.p[kNebulaSwirl];
    float form = u.p[kNebulaForm];
    float impact = u.p[kNebulaImpact];
    float density = clamp(u.p[kNebulaDensity], 0.0, 1.0);
    // Reduce Motion damps the transient features on the CPU, but turbulence
    // and impulses are structural — they have to be told.
    float calm = mix(1.0, 0.35, u.reduceMotion);

    float3 pos = p.position.xyz;
    float3 vel = p.velHeat.xyz;
    float heat = p.velHeat.w;
    float3 gAxis = nebulaGalacticAxis(u);
    float3 coreCenter = nebulaOrbCenter(0, u);
    float3 center = body == 0 ? coreCenter : nebulaOrbCenter(body, u);
    float here = length(pos - center);

    // ---- orbit: rotate the particle's direction around its own axis
    float3 axis = p.axisBand.xyz;
    float spin = p.dirSpin.w;
    float rate = 0.25 + energy + 0.4 * u.flux;
    if (body == 0) {
        rate *= 0.55;
    } else if (body == 2) {
        rate *= 1.6;
    } else {
        // Mids share the galactic axis (blended with a little per-particle
        // tilt for disc thickness) and all turn the same way; inner particles
        // orbit faster than outer ones, shearing the disc into spiral streaks
        // like a galaxy's differential rotation.
        axis = normalize(gAxis + axis * 0.22);
        spin = fabs(spin);
        rate *= 1.5 / (0.45 + here);
    }
    float3 dir = normalize(rotateAround(p.dirSpin.xyz, axis, spin * rate * dt * swirl * u.speed));

    // ---- where this particle would like to be: its band's energy sets a
    // distance from its body's center, and the body's shape bends the offset.
    float target;
    if (body == 0) {
        target = 0.40 + 0.9 * energy + 0.6 * u.beat;
    } else if (body == 2) {
        target = 0.80 + 1.3 * energy + 0.5 * u.trebleBeat;
    } else {
        target = 0.60 + 1.2 * energy + 0.35 * u.beat;
    }
    // Per-particle radius bias (Form): shells become ragged clouds instead of
    // crisp spheres.
    target *= 1.0 + (bias - 1.0) * form;

    float3 offset = dir * target;
    if (body == 1) {
        // Flatten the mid shell into a disc by squashing the component along
        // the galactic axis...
        offset -= gAxis * dot(offset, gAxis) * 0.55;
        // ...then warp it like a real galaxy: an m=2 corrugation that slowly
        // precesses, lifting opposite edges out of the plane (Form).
        float azimuth = atan2(offset.z, offset.x);
        offset += gAxis * (0.14 * form * sin(2.0 * azimuth + u.time * 0.35) * target);
    } else if (body == 0) {
        // The core's stretch axis tumbles slowly; kicks elongate the core
        // along it, so it reads as a pulsing ellipsoid, not a static ball.
        float3 stretchAxis = normalize(float3(sin(u.time * 0.11), 0.35, cos(u.time * 0.13)));
        offset += stretchAxis * dot(offset, stretchAxis) * (form * (0.30 + 0.35 * u.beat));
    }
    float3 goal = center + offset;

    // ---- forces
    // A spring toward the goal, so the body's shape is a destination rather
    // than a position: heavier for the core, looser for the disc and halo.
    float stiffness = body == 0 ? 26.0 : 16.0;
    vel += (goal - pos) * stiffness * dt;

    // Incompressible turbulence, opened up by the mids and any onset, its
    // scroll rate set by the treble. This is what makes the cloud look alive
    // between hits.
    float flowTime = u.time * u.speed * (0.35 + 0.5 * min(u.treble * u.sensitivity, 1.5));
    float flowAmp = u.p[kNebulaTurbulence] * calm
                  * (0.30 + 1.1 * min(u.mid * u.sensitivity, 1.2) + 0.9 * u.flux);
    vel += nebulaFlow(pos * (0.9 + 0.35 * seed) + float3(0.0, seed * 7.0, 0.0), flowTime)
         * flowAmp * dt;

    // Comets: every hi-hat/snare transient flings a hashed ~30% of the halo
    // outward. An impulse, not a force — the drag below is what reels it in.
    float3 outward = normalize(pos - center + 1e-4);
    if (body == 2 && u.trebleHit > 0.5 && fract(phase) < 0.3) {
        vel += outward * (2.2 + 2.8 * energy) * impact * calm;
        heat = max(heat, 0.9);
    }

    // The kick shockwave. `beat` decays 1 → 0, so (1 - beat) is a front
    // expanding out of the core and fading as it goes — stateless, and the
    // same construction the background's ring uses, so the particles and the
    // background ride the same wave.
    float shockFront = (1.0 - u.beat) * 3.0;
    float shockD = length(pos - coreCenter) - shockFront;
    float shock = exp(-shockD * shockD * 3.0) * u.beat * u.beat * impact;
    vel += normalize(pos - coreCenter + 1e-4) * shock * 12.0 * calm * dt;
    heat = max(heat * exp(-dt * 3.0), shock);

    // Drag: without it the spring rings forever and the turbulence keeps
    // accumulating. Tuned with the stiffness above for a slightly
    // underdamped, springy settle.
    vel *= exp(-dt * (body == 0 ? 6.0 : 4.2));
    pos += vel * dt;

    // Nothing escapes: a particle blown far enough out is pulled back to the
    // shell rather than left to fly off forever.
    float3 rel = pos - center;
    float far = length(rel);
    if (far > 6.0) {
        pos = center + rel * (6.0 / far);
        vel *= 0.4;
    }

    // ---- appearance
    // Sprites shrink as the count rises: a dense cloud should read as fine
    // dust, a sparse one as distinct motes.
    float sizeScale = u.p[kNebulaGlow] * mix(1.5, 0.45, density);
    float size;
    if (body == 0) {
        size = sizeScale * (1.4 + 4.5 * energy) * (1.0 + 0.4 * u.beat);
    } else if (body == 2) {
        float flicker = 0.55 + 0.45 * sin(phase + u.time * 30.0);
        size = sizeScale * (0.9 + 2.6 * energy + 2.2 * u.trebleBeat * flicker);
    } else {
        float flicker = 0.75 + 0.25 * sin(phase + u.time * 18.0);
        size = sizeScale * (1.1 + 3.6 * energy + 1.6 * u.presence * u.sensitivity * flicker);
    }
    size *= 1.0 + 0.9 * heat;

    // Hue comes from three things rather than one. The particle's *band* lays
    // the spectrum out across the cloud; its *body* gets its own arc of the
    // palette, so core, disc and halo read as three materials instead of one
    // gradient; and its own *speed* shifts it forward along the palette, which
    // turns motion itself into visible iridescence.
    float speedNow = length(vel);
    float bodyHue = body == 0 ? -0.06 : (body == 1 ? 0.16 : 0.42);
    float hue = float(band) / 64.0 * 0.55 + bodyHue
              + u.time * 0.012 + u.centroid * 0.35
              + min(speedNow, 6.0) * 0.045 + 0.04 * sin(phase);
    float3 col = cosPalette(hue, u.palette);
    // Saturate rather than wash out. The CPU version mixed toward white as a
    // band got loud, which is backwards in an HDR pipeline: brightness belongs
    // in the magnitude, and the tonemap turns a hot enough color white by
    // itself. Here energy pushes vibrance *up* and exposure with it, so a loud
    // cloud gets more colorful instead of less.
    float luma = dot(col, float3(0.299, 0.587, 0.114));
    col = max(mix(float3(luma), col, 1.15 + 0.35 * energy), 0.0);
    col *= 0.45 + 1.5 * energy;
    // Heat is the one thing that does go white-hot: comet flares and the
    // shockwave front.
    col = mix(col, float3(1.0, 0.94, 0.86), min(heat * 0.8, 0.8));

    float alpha;
    if (body == 0) {
        alpha = 0.16 + 0.84 * energy;
    } else if (body == 2) {
        alpha = 0.06 + 0.94 * min(energy + u.trebleBeat * 0.6 + heat * 0.5, 1.2);
    } else {
        alpha = 0.10 + 0.90 * min(energy + 0.25 * u.flux, 1.1);
    }
    // The additive pile-up scales with the count, so per-particle intensity
    // has to come down as Density goes up or a dense cloud is just a white
    // disc with a rim.
    alpha *= mix(0.90, 0.30, density);
    alpha *= nebulaCrowd(gid, vel, size, inState, weights, u);
    motes[gid] = nebulaSeen(pos, vel, size, col * alpha, u);

    p.position = float4(pos, 0.0);
    p.velHeat = float4(vel, heat);
    p.dirSpin = float4(dir, p.dirSpin.w);
    out[gid] = p;
}

// The disc's dust lane: a dark band lying in the disc's own plane, like the
// obscuring dust in an edge-on galaxy. It *removes* light instead of adding it,
// which is what gives the particle field somewhere to be dense — and it tracks
// the disc's tilt for free, because its direction is the projected galactic axis
// rather than a fixed screen angle. Returns the share of the light behind it that
// gets through at a point in square space.
static float nebulaDust(float2 at, constant VizUniforms& u) {
    float3 disc = nebulaOrbCenter(1, u);
    float2 center = nebulaProject(disc, u).xy;
    float2 tilt = nebulaProject(disc + nebulaGalacticAxis(u) * 0.6, u).xy - center;
    float2 across = length(tilt) > 1e-4 ? normalize(tilt) : float2(0.0, 1.0);
    float2 rel = at - center;
    float lane = dot(rel, across);
    float along = length(rel - across * lane);
    return 1.0 - 0.45 * exp(-lane * lane * 30.0) * smoothstep(1.7, 0.15, along)
         * (0.35 + 0.65 * u.p[kNebulaHalos]);
}

// The smoke is fbm that repeats, which lets one small tile hold all of it. The
// tile is 16 of fbm's cells wide, and the part of the sky the vignette leaves lit
// is never more than twelve and a half across, so no frame shows a cell twice.
constant float kNebulaSmokeCells = 16.0;

kernel void nebulaSmoke(texture2d<half, access::write> target [[texture(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
    float2 at = (float2(gid) + 0.5) / float(target.get_width());
    float v = 0.0, amp = 0.5, cells = kNebulaSmokeCells;
    for (int i = 0; i < 4; i++) {
        // Every octave has exactly twice the cells of the last one, or it would
        // not meet itself at the edge of the tile. The shift keeps the grids of
        // the octaves from lining up.
        float2 p = (at + 0.37) * cells;
        float2 f = fract(p);
        f = f * f * (3.0 - 2.0 * f);
        // Two opposite corners of the cell, wrapped at the edge of the tile, and
        // counted from `cells` up so that no two octaves share a random value.
        float2 a = cells + fmod(floor(p), cells), b = cells + fmod(floor(p) + 1.0, cells);
        v += amp * mix(mix(hash21(a), hash21(float2(b.x, a.y)), f.x),
                       mix(hash21(float2(a.x, b.y)), hash21(b), f.x), f.y);
        cells *= 2.0;
        amp *= 0.5;
    }
    target.write(half4(half(v)), gid);
}

// The tile's stand-in for fbm(p).
static float nebulaSmokeAt(texture2d<half> tile, float2 p) {
    constexpr sampler s(filter::linear, address::repeat);
    return tile.sample(s, p / kNebulaSmokeCells).r;
}

// Everything behind the cloud but the stars and the scope. The finest thing here
// is the last octave of the smoke, two and a half texels to a lump, so a target
// much smaller than this one could no longer hold it.
kernel void nebulaSky(texture2d<half, access::write> target [[texture(0)]],
                      texture2d<half> tile [[texture(1)]],
                      constant VizUniforms& u [[buffer(0)]],
                      uint2 gid [[thread_position_in_grid]]) {
    float2 uv = (float2(gid) + 0.5) / float2(target.get_width(), target.get_height()) * 2.0 - 1.0;
    uv.y = -uv.y; // texture rows run top-down
    uv.x *= u.resolution.x / max(u.resolution.y, 1.0);
    float r = length(uv);
    float halos = u.p[kNebulaHalos];

    // Where the three bodies are on screen this frame, through the same camera
    // the particles use, so every background feature sits behind the right orb.
    float2 orbC[3];
    for (int i = 0; i < 3; i++) {
        orbC[i] = nebulaProject(nebulaOrbCenter(i, u), u).xy;
    }

    // near-black base that slowly cycles hue instead of sitting on a fixed
    // navy, so even quiet passages drift through color
    float3 col = float3(0.004) + cosPalette(u.time * 0.006 + 0.5 * u.centroid, u.palette) * 0.014;

    // slow smoky nebula, breathing with the bass and lifting on any onset
    // (two fbm fields multiplied and drifting in different directions gives
    // the billowing look)
    float t = u.time * u.speed;
    float smoke = nebulaSmokeAt(tile, uv * 1.6 + float2(t * 0.03, -t * 0.02));
    smoke *= nebulaSmokeAt(tile, uv * 3.1 - float2(0.0, t * 0.04));
    col += cosPalette(0.15 + u.centroid * 0.3 + u.time * 0.008, u.palette) * smoke
         * (0.05 + 0.22 * u.bass * u.sensitivity + 0.08 * u.flux);

    // A second cloud half a palette away from the first, riding the high-mids
    // and drifting the other way. One hue is a tinted fog; two interleaved
    // hues is a nebula — this is the cheapest big win in the whole frame.
    float veil = nebulaSmokeAt(tile, rot2(uv, 2.1) * 2.4 - float2(t * 0.017, t * 0.011));
    col += cosPalette(0.65 + u.centroid * 0.3 + u.time * 0.008, u.palette) * veil * veil
         * (0.04 + 0.20 * clamp(u.highMid * u.sensitivity, 0.0, 1.2) + 0.07 * u.flux);

    // counter-drifting wisp layer riding the low-mids
    float wisp = nebulaSmokeAt(tile, rot2(uv, 0.7) * 2.2 + float2(-t * 0.025, t * 0.018));
    col += cosPalette(0.45 + u.centroid * 0.2, u.palette) * wisp * wisp
         * (0.03 + 0.18 * u.lowMid * u.sensitivity);

    // one colored halo behind each body: the bass halo strobes with the kick,
    // the mid halo breathes with onsets, the treble halo flickers with
    // hi-hats. The envelopes decay smoothly, so each strobe pulses and fades
    // rather than flashing hard, and each halo's hue drifts on its own.
    float3 lobeGain = float3(0.30 * u.bass * u.sensitivity + 0.35 * u.beat,
                             0.25 * u.mid * u.sensitivity + 0.20 * u.flux,
                             0.20 * u.treble * u.sensitivity + 0.30 * u.trebleBeat);
    for (int i = 0; i < 3; i++) {
        float2 d = uv - orbC[i];
        float lobe = exp(-dot(d, d) * (i == 0 ? 2.2 : 3.0));
        // Saturated before it is added: a wash this broad is the frame's main
        // source of color, and the palette's raw value is too pale to survive
        // the tone curve.
        float3 wash = cosPalette(0.08 + 0.38 * float(i) + u.time * 0.012 + u.centroid * 0.25, u.palette);
        float washLuma = dot(wash, float3(0.299, 0.587, 0.114));
        wash = max(mix(float3(washLuma), wash, 1.25), 0.0);
        // the Halos slider fades the washes from off to double strength
        col += wash * lobe * (0.035 + lobeGain[i]) * 0.45 * halos;
    }

    col *= nebulaDust(uv, u);

    // soft core glow pulsing on the beat and flaring with onsets, riding
    // along with the bass orb
    float rb = length(uv - orbC[0]);
    col += cosPalette(0.5, u.palette)
         * (0.05 + 0.30 * u.beat + 0.15 * u.flux + 0.18 * u.bass * u.sensitivity)
         * smoothstep(0.9, 0.0, rb) * 0.35;

    // kick shockwave: the beat envelope decays 1 → 0, so (1 - beat) is a ring
    // radius that expands outward from the core after every kick and fades as
    // it goes — the flat-screen half of the wave the kernel drives through the
    // particles, erupting from the same bass orb.
    float shockR = (1.0 - u.beat) * 1.5;
    float shock = exp(-pow((rb - shockR) * 8.0, 2.0)) * u.beat * u.beat;
    // the Impact slider scales the ring along with the particle wave
    col += cosPalette(0.12 + u.centroid * 0.25, u.palette) * shock * 0.45 * u.p[kNebulaImpact];

    col *= smoothstep(2.0, 0.5, r);
    target.write(half4(half3(col), 1.0h), gid);
}

// Every light below is a quad or a ribbon with a profile that ends at its edge,
// added to whatever else falls on the pixel.
struct NebulaLightOut {
    float4 position [[position]];
    // Where in the profile this is: 0 in the middle of the light.
    half2 local [[center_no_perspective]];
    half3 light [[flat]];
};

static float4 nebulaPosition(float2 at, constant VizUniforms& u) {
    return float4(at.x * u.resolution.y / max(u.resolution.x, 1.0), at.y, 0.0, 1.0);
}

// Corner `vid` of a quad that reaches `reach` times `extent` from its center.
//
// A quad rather than a Metal point sprite, so that it can be *oriented*. A point
// sprite is always an axis-aligned square, and never wider than 511 pixels,
// which rules out the streaks.
static NebulaLightOut nebulaQuad(uint vid, float2 center, float2 along, float2 extent, float reach,
                                 half3 light, constant VizUniforms& u) {
    float2 local = float2((vid & 1u) != 0u ? reach : -reach, (vid & 2u) != 0u ? reach : -reach);
    float2 offset = local * extent;
    NebulaLightOut out;
    out.position = nebulaPosition(center + along * offset.x + float2(-along.y, along.x) * offset.y, u);
    out.local = half2(local);
    out.light = light;
    return out;
}

static bool nebulaIsWide(const device NebulaMote& m, constant VizUniforms& u) {
    return m.extent.y * u.resolution.y > 2.0 * kNebulaWidePixels;
}

// Draws the sprites that aren't wide. The quads of the others reach nowhere.
vertex NebulaLightOut nebulaSpriteVertex(uint vid [[vertex_id]],
                                         uint iid [[instance_id]],
                                         const device NebulaMote* motes [[buffer(0)]],
                                         constant VizUniforms& u [[buffer(1)]]) {
    const device NebulaMote& m = motes[iid];
    float reach = nebulaIsWide(m, u) ? 0.0 : float(m.light.w);
    return nebulaQuad(vid, m.center, m.along, m.extent, reach, m.light.rgb, u);
}

// Draws the ones nebulaSpriteVertex leaves out.
vertex NebulaLightOut nebulaWideSpriteVertex(uint vid [[vertex_id]],
                                             uint iid [[instance_id]],
                                             const device NebulaMote* motes [[buffer(0)]],
                                             constant VizUniforms& u [[buffer(1)]]) {
    const device NebulaMote& m = motes[iid];
    float reach = nebulaIsWide(m, u) ? float(m.light.w) : 0.0;
    return nebulaQuad(vid, m.center, m.along, m.extent, reach, m.light.rgb, u);
}

vertex NebulaLightOut nebulaGlowVertex(uint vid [[vertex_id]],
                                       uint iid [[instance_id]],
                                       const device NebulaMote* motes [[buffer(0)]],
                                       constant VizUniforms& u [[buffer(1)]]) {
    const device NebulaMote& m = motes[iid];
    return nebulaQuad(vid, m.center, m.along, m.glowExtent, m.glow.w, m.glow.rgb, u);
}

// Scrambles a number into 32 bits that look random (the output step of PCG).
static uint nebulaScramble(uint x) {
    x = x * 747796405u + 2891336453u;
    x = ((x >> ((x >> 28u) + 4u)) ^ x) * 277803737u;
    return (x >> 22u) ^ x;
}

// Deep-space stars, twinkling harder as the air band opens up. One in five is
// large; the others are half as wide and half as bright, and twinkle twice as
// fast. They are numbered outward from the middle of the frame to where the
// vignette ends, so a canvas narrower than that draws only the first of them.
vertex NebulaLightOut nebulaStarVertex(uint vid [[vertex_id]],
                                       uint iid [[instance_id]],
                                       constant uint& count [[buffer(0)]],
                                       constant VizUniforms& u [[buffer(1)]]) {
    uint a = nebulaScramble(iid), b = nebulaScramble(a);
    float2 at = float2((float(iid) + 0.5) / float(count) * 2.0, float(a & 0xffffu) / 32767.5 - 1.0);
    at.x = (a & 0x10000u) != 0u ? at.x : -at.x;
    float bright = float(b & 0xffffu) / 65535.0;
    float phase = float(b >> 16u) / 65535.0 * 6.28318;
    float large = iid % 5u == 0u ? 1.0 : 0.5;

    float light = large * bright * (0.55 + 0.45 * sin(u.time * 2.9 / large + phase));
    light *= 0.20 + 0.80 * clamp(u.air * u.sensitivity, 0.0, 1.0);
    light *= nebulaDust(at, u) * smoothstep(2.0, 0.5, length(at));

    // Never narrower than a pixel, or it could fall between two of them. It gets
    // dimmer for that, but by less than it grows, or a small canvas would lose
    // most of its stars.
    float radius = 0.0024 * large;
    float drawn = max(radius, 2.0 / max(u.resolution.y, 1.0));
    light *= sqrt(radius / drawn);
    return nebulaQuad(vid, at, float2(1.0, 0.0), float2(drawn), 1.0, half3(nebulaVivid(float3(light))), u);
}

// The scope: the live waveform wrapped in a ring around the cloud, mirrored
// left/right so the wrap point has no seam; overall loudness fades it in.
//
// The steps around the ring, once through the waveform and once back. Must match
// NebulaVisualizer.scopeSteps.
constant int kNebulaScopeSteps = 510;
// Half the width of its line.
constant float kNebulaScopeWidth = 0.028;

// Vertex `vid` of a ribbon around that ring, with the waveform averaged over
// `taps` samples to either side.
static NebulaLightOut nebulaRibbon(uint vid, int taps, float halfWidth, float3 light,
                                   constant VizUniforms& u, constant float* wave) {
    int k = int(vid / 2u) % kNebulaScopeSteps;
    int i = min(k, kNebulaScopeSteps - 1 - k);
    float w = 0.0;
    for (int j = -taps; j <= taps; j++) { w += wave[clamp(i + j, 0, 255)]; }
    float middle = 0.85 + 0.30 * w / float(2 * taps + 1) * u.sensitivity;
    float r = max(middle + ((vid & 1u) != 0u ? halfWidth : -halfWidth), 0.0);
    float angle = ((float(k) + 0.5) / float(kNebulaScopeSteps) - 0.5) * 6.28318;
    NebulaLightOut out;
    out.position = nebulaPosition(float2(cos(angle), sin(angle)) * r, u);
    out.local = half2(half((r - middle) / halfWidth), 0.0h);
    out.light = half3(light * smoothstep(2.0, 0.5, middle));
    return out;
}

static float3 nebulaScopeColor(constant VizUniforms& u) {
    return cosPalette(0.35 + u.centroid * 0.4, u.palette) * (0.04 + 0.35 * u.level);
}

vertex NebulaLightOut nebulaScopeVertex(uint vid [[vertex_id]],
                                        constant VizUniforms& u [[buffer(1)]],
                                        constant float* wave [[buffer(2)]]) {
    return nebulaRibbon(vid, 1, kNebulaScopeWidth, nebulaVivid(nebulaScopeColor(u)), u, wave);
}

// The ring's glow, by the same reasoning as a mote's. Across a line, the profile
// nebulaSoftFragment draws has a variance of 1/7 and an integral of 16/15, and
// (1 - x²)^8 ends √19 sigmas out and has an integral of 0.6. The blur smooths the
// waveform along the ring as well: there are 95 steps to a unit of length, and a
// box has the blur's variance when it reaches √3 sigmas to either side.
vertex NebulaLightOut nebulaScopeGlowVertex(uint vid [[vertex_id]],
                                            constant VizUniforms& u [[buffer(1)]],
                                            constant float* wave [[buffer(2)]]) {
    float blur = kNebulaGlowPixels * 2.0 / max(u.resolution.y, 1.0);
    float halfWidth = 4.36 * sqrt(blur * blur + kNebulaScopeWidth * kNebulaScopeWidth / 7.0);
    float peak = kNebulaGlowGain * (16.0 / 15.0) * kNebulaScopeWidth / (0.6 * halfWidth);
    int taps = clamp(int(1.732 * 95.0 * blur), 1, 32);
    return nebulaRibbon(vid, taps, halfWidth, nebulaScopeColor(u) * peak, u, wave);
}

// Shades a sprite. Two lobes rather than one Gaussian: a tight core inside a wide
// halo is what an out-of-focus point of light actually looks like, and it is what
// makes a cloud of these read as stars rather than cotton wool.
fragment half4 nebulaSpriteFragment(NebulaLightOut in [[stage_in]]) {
    half d2 = dot(in.local, in.local);
    half halo = exp(-d2 * 3.2h);
    half core = exp(-d2 * 14.0h);
    half a = (halo * 0.55h + core * 0.90h) * smoothstep(half(kNebulaSpriteReach), 0.55h, sqrt(d2));
    return half4(in.light * a, 0.0h);
}

// Shades a star or the scope: a dot or a line with soft edges.
fragment half4 nebulaSoftFragment(NebulaLightOut in [[stage_in]]) {
    half t = saturate(1.0h - dot(in.local, in.local));
    return half4(in.light * (t * t), 0.0h);
}

// Shades a glow.
fragment half4 nebulaGlowFragment(NebulaLightOut in [[stage_in]]) {
    half t = saturate(1.0h - dot(in.local, in.local));
    t *= t;
    t *= t;
    t *= t;
    return half4(in.light * t, 0.0h);
}

// ---- from light to display

// The sky with the bloom on it: the glows drawn so far, the sky's own (which is
// too broad for a blur to change its shape), less the floor. Comes out as
// nebulaDisplay wants it, vivid and with 1 added.
static half3 nebulaHaze(half3 sky, half3 glow, constant VizUniforms& u) {
    half3 bloom = max(sky * half(kNebulaGlowGain) + glow - kNebulaGlowFloor, 0.0h);
    return half3(nebulaVivid(float3(sky + bloom * half(0.85 * u.p[kNebulaGlow])))) + 1.0h;
}

// Reinhard, then an S-curve: additive pile-ups roll into highlights instead of
// clipping hard at white. With c the light and y = 1 / (1 + c), Reinhard's
// c / (1 + c) is 1 - y, and the smoothstep of that is 1 - y²(3 - 2y).
//
// The whole scene rises out of black at launch rather than popping in mid-motion
// (see VizUniforms.intro; after that, crossfadeFragment does this job). The fade is a factor on every term, in
// steps of 1/512, because then a half holds its multiples exactly and black
// comes out black all the way up.
//
// The sky is mostly gradients of a few levels a thumb's width apart, so the 1
// carries a dither one level wide, which is what keeps them from showing as
// contours. It reaches 0.63 of a level down and only 0.37 up: halves just above
// 1 are a quarter of a level apart, and with any more black would round to a
// lit pixel here and there.
static half3 nebulaDisplay(float2 pixel, half3 light, half3 haze, constant VizUniforms& u) {
    float fade = round(512.0 * smoothstep(0.0, 1.0, u.intro)) / 512.0;
    float dither = fract(dot(pixel, float2(0.7548777, 0.5698403)));
    half white = half(dither / 255.0 + (fade - 0.63 / 255.0));
    half3 y = 1.0h / max(light + haze, 1.0h);
    return white - y * y * (half(3.0 * fade) - half(2.0 * fade) * y);
}

// Ends the haze pass by putting the sky under the glows already in the tile.
fragment half4 nebulaHazeFragment(FSQuadOut in [[stage_in]],
                                  half4 glow [[color(0)]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  texture2d<half> sky [[texture(0)]]) {
    constexpr sampler s(filter::linear);
    return half4(nebulaHaze(sky.sample(s, float2(in.uv.x, 1.0 - in.uv.y)).rgb, glow.rgb, u), 1.0h);
}

struct NebulaDisplayOut { half4 color [[color(1)]]; };

// Ends the final pass: reads the light the tile has gathered in attachment 0 and
// writes the drawable, attachment 1.
fragment NebulaDisplayOut nebulaResolveFragment(FSQuadOut in [[stage_in]],
                                                half4 light [[color(0)]],
                                                constant VizUniforms& u [[buffer(0)]],
                                                texture2d<half> haze [[texture(0)]]) {
    constexpr sampler s(filter::linear);
    float2 pixel = in.position.xy;
    half3 behind = haze.sample(s, pixel / u.resolution).rgb;
    return { half4(nebulaDisplay(pixel, light.rgb, behind, u), 1.0h) };
}

// The whole of it for GPUs that can't read the attachments they draw into: the
// glows and the light come from textures, and the haze is mixed here.
fragment half4 nebulaPlainFragment(FSQuadOut in [[stage_in]],
                                   constant VizUniforms& u [[buffer(0)]],
                                   texture2d<half> glow [[texture(0)]],
                                   texture2d<half> sky [[texture(1)]],
                                   texture2d<half> light [[texture(2)]]) {
    constexpr sampler s(filter::linear);
    float2 pixel = in.position.xy;
    float2 uv = pixel / u.resolution;
    half3 haze = nebulaHaze(sky.sample(s, uv).rgb, glow.sample(s, uv).rgb, u);
    return half4(nebulaDisplay(pixel, light.read(uint2(pixel)).rgb, haze, u), 1.0h);
}

// ---------------------------------------------------------------- Bars
//
// A mixing console seen from the producer's chair, drawn with signed-distance
// fields. The meter bridge stands vertically at the back (LED spectrum wall,
// two analog VU meters, a phosphor scope) and the desk surface recedes in
// perspective in front of it (one channel strip per slice of the spectrum:
// moving fader, EQ knob with an LED collar, channel lamp).
//
// Nearly all of that is furniture. `barsBakeFragment` draws the part that never
// moves into a texture, which stays good until the window, the palette or an
// option changes. A frame reads that texture back one to one
// (`barsConsoleFragment`) and lays an opaque quad over each place where something
// is moving: a lit LED, a VU needle, the scope, the fader of a channel strip. A
// quad's fragment function draws its pixels complete, from the baked light up.
// Nothing is ever blended, so an Apple GPU works out each pixel once, for the
// quad on top. Fragment functions that do nearly the same are written once, as
// templates, and compiled per kind of quad: code that a pixel skips still slows
// it down.
//
// Four conventions make the rest of this section readable:
//
//  * **Everything is measured in screen-height units.** `uv` is 0…1 on both
//    axes, so a y distance is already in height units and an x distance
//    becomes one by multiplying by the aspect ratio. Sizes written here are
//    therefore literally "fraction of the window's height", and the soft edge
//    that all of them share, 1.4 pixels, is `aa`.
//  * **Hardly any audio is read directly.** What moves comes from `st`, the state
//    buffer that BarsVisualizer's CPU simulation fills each frame (column
//    ballistics, peak-hold caps, fader positions, needle angles). Meters are
//    defined by their time constants, and time constants need memory between
//    frames, which a fragment shader does not have. The exceptions are the
//    scope, which draws the waveform itself, the indicators next to it, and the
//    spectral centroid, which shifts the hue of whatever is lit.
//  * **The baked texture holds light, not color**: `rgb` is what is there with
//    everything switched off, and `a` is how much of the one light that moves
//    over that spot gets through to it — the sweep over the metal, the lamp
//    behind a VU card, the scope's trace, what the meter wall spills on the desk.
//    Both already carry the vignette. `barsExpose` turns the sum into color.
//  * **Anything drawn in both halves is placed by `barsLayout`**, so the moving
//    half of a widget cannot drift off the half that was baked.
//
// Bars' option slots, in descriptor order. Named `kBarsOpt…` to keep them
// clearly apart from the `kBars…` offsets into the state buffer below.
constant int kBarsOptColumns = 0;
constant int kBarsOptSegments = 1;
constant int kBarsOptPeakHold = 2;
constant int kBarsOptGlow = 3;
constant int kBarsOptShowDesk = 4;
constant int kBarsOptDesk = 5;
constant int kBarsOptChannels = 6;
constant int kBarsOptMeters = 7;

// Layout of `st`, in floats — must match `BarsVisualizer.Slot` exactly.
constant int kBarsHeights = 0;    // 64 column heights, 0…1
constant int kBarsPeaks = 64;     // 64 peak-hold caps, 0…1
constant int kBarsFaders = 128;   // 16 fader positions, 0…1
constant int kBarsKnobs = 144;    // 16 knob values, 0…1
constant int kBarsVU = 160;       // 2 needle positions (program, peak)
constant int kBarsLamp = 162;     // console lamp brightness
constant int kBarsSpill = 163;    // 64 colors, what each column throws onto the desk
static_assert(kBarsSpill + 3 * 64 == 355, "the state buffer must match BarsVisualizer.Slot");

// How the quads are dealt out — must match `BarsVisualizer.Quads` exactly.
constant int kBarsSweepStrips = 16;   // strips the sweep is interpolated across
constant int kBarsTubeRows = 40;      // rows a column is cut into without segments
constant int kBarsCapRows = 3;        // rows a peak cap can reach into

// The room's tint and the unlit lenses lean a little on the spectral centroid.
// Over the centroid's whole range that is worth less than two steps of an
// 8-bit display, so they are baked at a typical value.
constant float kBarsBakedCentroid = 0.35;

// Linearly interpolated waveform sample. `waveAt` snaps to whole samples,
// which would turn the scope's thin trace into a staircase of disconnected
// dots.
static float waveLerp(constant float* wave, float x) {
    float f = clamp(x, 0.0, 0.9999) * 255.0;
    int i = int(f);
    return mix(wave[i], wave[i + 1], f - float(i));
}

// Where everything sits, in `uv`. It depends on nothing but the window and the
// options, so the compiler works it out once per draw however many pixels ask.
struct BarsLayout {
    float aspect;               // width over height
    float aa;                   // the soft edge of every shape: 1.4 pixels
    int cols, segs, chans;
    float glow;
    bool hasDesk;
    float horizon;              // where the desk meets the meter bridge
    float deskTop;              // the same on a pixel edge, or 0 without a desk
    float panelLo, panelHi;     // the bridge's metal
    float shelfLo, shelfHi;     // the gloss shelf, on pixel edges
    float wallLo, wallHi;       // the smoked recess above it
    float ladderLo, ladderH;    // the LED columns inside it, leaving a strip for the over-lamps
    float2 lens;                // half-size of one LED; the whole tube without segments
    bool hasBay;
    float bayLo, bayY;          // the meter bay: its floor and its center line
    float bayGain;
    float2 vu;                  // half-size of a VU meter …
    float vuX;                  // … and how far each stands from the middle
    float2 scope;
    float clusterX;             // likewise for the indicator LEDs
};

constant float kBarsLadderX0 = 0.045;
constant float kBarsLadderX1 = 0.955;
// The ladder stops just short of the recess floor. That sliver of sill is what
// separates the bars from their reflection below — without it the two run
// together into one continuous bar.
constant float kBarsSill = 0.011;

// `y` moved to the pixel edge that leaves the same rows below it. Zone
// boundaries go through here so that the bake, which compares pixel centers with
// them, and the quads, which are rasterized, can't disagree about a row. A
// boundary right on a center (the default horizon, 900 pixels tall) counts that
// row as below, whichever way it was rounded.
static float barsRow(float y, constant VizUniforms& u) {
    return floor(y * u.resolution.y + 0.501) / max(u.resolution.y, 1.0);
}

static BarsLayout barsLayout(constant VizUniforms& u) {
    BarsLayout l;
    l.aspect = u.resolution.x / max(u.resolution.y, 1.0);
    l.aa = 1.4 / max(u.resolution.y, 1.0);
    l.cols = clamp(int(u.p[kBarsOptColumns] + 0.5), 8, 64);
    l.segs = int(u.p[kBarsOptSegments] + 0.5);
    l.chans = clamp(int(u.p[kBarsOptChannels] + 0.5), 4, 16);
    l.glow = u.p[kBarsOptGlow];

    // Vertical layout, bottom to top: desk, gloss shelf (which catches the
    // wall's reflection), LED ladder, meter bay. The controls that hide a
    // section give its space back to the ladder rather than leaving a hole.
    float deskAmt = clamp(u.p[kBarsOptDesk], 0.0, 1.0);
    l.hasDesk = u.p[kBarsOptShowDesk] > 0.5 && deskAmt > 0.03;
    l.horizon = 0.015 + 0.50 * deskAmt;
    l.deskTop = l.hasDesk ? barsRow(l.horizon, u) : 0.0;
    float meters = clamp(u.p[kBarsOptMeters], 0.0, 2.0);
    float bayH = 0.165 * min(meters, 1.0);
    l.hasBay = bayH > 0.001;
    l.panelLo = l.hasDesk ? l.horizon : 0.010;
    l.panelHi = 0.986;
    l.bayLo = l.panelHi - bayH;
    l.wallLo = l.panelLo + 0.050;
    l.shelfLo = barsRow(l.panelLo, u);
    l.shelfHi = barsRow(l.wallLo, u);
    l.wallHi = l.bayLo - (l.hasBay ? 0.014 : 0.0);
    l.ladderLo = l.wallLo + kBarsSill;
    l.ladderH = l.wallHi - 0.026 - l.ladderLo;
    float cellW = (kBarsLadderX1 - kBarsLadderX0) * l.aspect / float(l.cols);
    l.lens = float2(cellW * 0.38, l.segs >= 2 ? l.ladderH / float(l.segs) * 0.35 : l.ladderH * 0.5);

    l.bayY = (l.bayLo + l.panelHi) * 0.5;
    l.bayGain = min(meters, 1.6);
    l.vu = float2(1.45, 1.0) * bayH * 0.44;
    l.vuX = 0.472 * l.aspect - l.vu.x;
    // The scope keeps a tube-like aspect instead of stretching to fill;
    // whatever is left over stays panel, with the indicators in its middle.
    float freeX = max(l.vuX - l.vu.x - 0.045, 0.02);
    l.scope = float2(min(freeX, l.vu.y * 4.6), l.vu.y * 0.94);
    l.clusterX = (l.scope.x + freeX) * 0.5;
    return l;
}

// The whole frame falls off toward the corners.
static float barsVignette(float2 uv) {
    return 1.0 - 0.40
         * smoothstep(0.55, 1.45, length(float2((uv.x - 0.5) * 1.9, (uv.y - 0.5) * 1.25)));
}

// A broad specular sweep over the metal, standing in for a lamp somewhere in
// the room.
static float3 barsSweep(float2 uv, constant VizUniforms& u) {
    float lx = 0.5 + 0.42 * sin(u.time * 0.05 * u.speed);
    return float3(0.030, 0.032, 0.040) * exp(-pow((uv.x - lx) * 1.6, 2.0)) * (0.35 + 0.65 * uv.y);
}

// The color of a lit LED at height `sc` of a column `across` the wall, both
// 0…1.
//
// The hue ladder climbs the bar rather than running across the wall: a meter
// is read vertically, and 0.66 → 1.0 of the cosine palette happens to be
// exactly the green → amber → red of hardware in the default palette, while
// every other palette gets its own cool-to-hot run. The top of the scale is
// pushed red in *all* of them — the "over" cue is universal enough on real gear
// to be worth breaking palette purity for.
static float3 barsLedColor(float sc, float across, float centroid, float palette) {
    float3 hue = cosPalette(0.56 + 0.46 * sc + 0.05 * across + 0.06 * centroid, palette);
    float3 c = mix(hue, float3(1.0, 0.13, 0.04), smoothstep(0.76, 1.0, sc) * 0.7);
    // Saturate and ramp: a lit LED is driven hard enough to wash toward white
    // through the exposure curve, so the ladder needs more color than the
    // palette's raw value to survive the trip.
    c = max(mix(float3(dot(c, float3(0.299, 0.587, 0.114))), c, 1.4), 0.0);
    return c * (0.85 + 0.30 * sc);
}

// The desk is a floor projection: a fixed world width appears `dy` wide on
// screen, so world x is (screen x)/dy and world depth is 1/dy. X runs across
// (-0.5…0.5 spans the desk), Z into the screen (0 at the front edge, 0.45 at
// the meter bridge).
constant float kBarsDeskFar = 0.45;
constant float kBarsDeskHalf = 0.5;
// The band of shadow around the desk that is still drawn as desk.
constant float kBarsDeskRim = 0.012;
// Stops the far edge at a finite distance — it is what sets how hard the desk
// converges (here, the back edge is 46% of the near edge's width).
constant float kBarsConverge = 0.46;
constant float kBarsDepth = kBarsDeskFar / (1.0 / kBarsConverge - 1.0);

struct BarsDeskPoint {
    float x, z;
    float aa;       // one pixel in world units; it grows toward the back, which
                    // is exactly the blur the foreshortening needs
};

static BarsDeskPoint barsDeskPoint(float2 uv, BarsLayout l, constant VizUniforms& u) {
    float near = l.horizon / (1.0 - kBarsConverge);
    float k = near / (near - uv.y);
    BarsDeskPoint w;
    w.x = (uv.x - 0.5) * k;
    w.z = kBarsDepth * (k - 1.0);
    // Differentiated analytically: fwidth would be undefined in the quads that
    // straddle the horizon.
    w.aa = 1.4 * max(k / max(u.resolution.x, 1.0), kBarsDepth * k * k / (near * max(u.resolution.y, 1.0)));
    return w;
}

// And back again: the screen height of a depth, and the screen x of a world x
// at that height.
static float barsDeskY(float z, BarsLayout l) {
    float near = l.horizon / (1.0 - kBarsConverge);
    return near - near / (z / kBarsDepth + 1.0);
}

static float barsDeskX(float x, float y, BarsLayout l) {
    float near = l.horizon / (1.0 - kBarsConverge);
    return 0.5 + x * (near - y) / near;
}

// One channel strip: its width, and how far across it a point is, 0 in the
// middle.
struct BarsStrip {
    float w, x;
};

static BarsStrip barsStrip(float X, BarsLayout l) {
    BarsStrip s;
    s.w = 1.0 / float(l.chans);
    s.x = (fract((X + 0.5) / s.w) - 0.5) * s.w;
    return s;
}

constant float kBarsKnobZ = 0.378;
constant float kBarsLampZ = 0.315;

static float barsKnobRadius(float w) { return min(w * 0.30, 0.028); }

// Distance to a channel's lamp.
static float barsChannelLamp(BarsStrip s, float Z) {
    return sdRoundBox(float2(s.x, Z - kBarsLampZ), float2(min(s.w * 0.26, 0.028), 0.0085), 0.004);
}

static float barsCapZ(float fader) { return 0.070 + clamp(fader, 0.0, 1.0) * 0.205; }
static float barsCapWidth(float w) { return min(w * 0.34, 0.040); }

// The corners of something lit that is `size` big, and how fast its halo falls off.
static float barsLedRound(float2 size) { return 0.34 * min(size.x, size.y); }
static float barsLedFall(BarsLayout l) { return 34.0 / max(l.glow, 0.25); }

// Half the height of a peak-hold cap as a fraction of the ladder: a little over
// half a segment, which snaps it to the lens grid.
static float barsCapHalf(BarsLayout l) {
    return l.segs >= 2 ? max(0.55 / float(l.segs), 0.006) : 0.006;
}

// How far the lamp behind a VU meter lights up the panel around it. The light
// stops there without having faded out, so the quad has to be exactly this big.
constant float kBarsMeterReach = 0.05;

// How wide the frame of a VU meter is, and that of the scope.
constant float kBarsMeterFrame = 0.011;
constant float kBarsScopeFrame = 0.009;

// A VU meter's glass: one diagonal reflection band, then a soft edge vignette.
// The needle is drawn under it, so both halves of the meter need these.
static float3 barsGlass(float2 p, float2 ext) {
    return float3(0.85, 0.90, 1.0) * exp(-pow((p.x * 0.7 + p.y * 1.5 - ext.y * 0.35) * 6.0, 2.0)) * 0.07;
}

static float barsGlassEdge(float2 p, float2 ext) {
    return 1.0 - 0.22 * smoothstep(0.45, 1.0, length(p / ext));
}

// Barrel distortion, so the scope's tube reads as glass rather than a flat rect.
static float2 barsTube(float2 p, float2 ext) {
    float2 q = p / (ext - kBarsScopeFrame);
    return q * (1.0 + 0.055 * dot(q, q));
}

// Between scope and meters, a cluster of eight indicator LEDs — one per named
// band, sub-bass on the left through air on the right, mirrored on both sides
// of the bay. Returns the offset from LED `i` of the cluster on this side.
static float2 barsIndicator(float2 p, int i, BarsLayout l) {
    return float2(fabs(p.x) - l.clusterX - (float(i % 4) - 1.5) * 0.020,
                  p.y - (float(i / 4) - 0.5) * 0.026);
}

constant float kBarsIndicatorRadius = 0.0042;

// Half the size of a cluster, out to `reach` from the middle of its outer LEDs.
static float2 barsClusterSize(float reach) { return float2(0.030, 0.013) + reach; }

static bool barsInCluster(float2 p, float reach, BarsLayout l) {
    return all(fabs(float2(fabs(p.x) - l.clusterX, p.y)) < barsClusterSize(reach));
}

static float3 barsIndicatorColor(int i, constant VizUniforms& u) {
    return cosPalette(0.66 + 0.30 * float(i) / 7.0, u.palette);
}

static float barsOverRadius(BarsLayout l) {
    return min(0.0055, l.lens.x / 0.38 * 0.22);
}

constant float kBarsBevel = 0.0022;         // half-width of the bright line around a meter's frame
constant float kBarsNeedleSwing = 0.52;     // half the scale's arc, in radians
constant float kBarsCardPeak = 1.35;        // the brightest the card's shading gets

// ---- What never moves
//
// These run once per bake. They work on `float4`, light plus the mask described
// at the top: covering something hides both, so one `mix` does for the two.

// Brushed-aluminum panel: anisotropic grain (fine across, stretched along).
static float3 barsPanel(float2 uv) {
    float brush = 0.65 * vnoise(float2(uv.x * 6.0, uv.y * 520.0))
                + 0.35 * vnoise(float2(uv.x * 17.0, uv.y * 1900.0));
    return float3(0.052, 0.055, 0.064) * (0.55 + 0.9 * brush);
}

// One panel screw: dark recessed head, top-lit bevel, driver slot, glint.
static float3 barsScrew(float2 d, float aa) {
    if (dot(d, d) > 0.00022) { return float3(0.0); }
    float r = length(d);
    float head = aaFill(r - 0.0080, aa);
    float ring = aaFill(r - 0.0098, aa) - head;
    float3 col = float3(0.030, 0.031, 0.035) * head;
    col += float3(0.10, 0.105, 0.115) * ring * (0.30 + 1.0 * smoothstep(-0.008, 0.008, d.y));
    col = mix(col, float3(0.018) * head, aaFill(sdBox(rot2(d, 0.7), float2(0.0062, 0.0010)), aa) * head);
    col += float3(0.30, 0.31, 0.34) * ring * exp(-pow((d.y - d.x - 0.006) * 260.0, 2.0));
    return col;
}

// The LED wall with the power off: dark smoked plastic that still shows the
// whole ladder. `wx` runs 0…1 across the columns and `wy` 0…1 up the ladder
// (the reflection passes a mirrored one).
static float3 barsLenses(float wx, float wy, BarsLayout l, constant VizUniforms& u, float aa) {
    if (wx < 0.0 || wx > 1.0 || wy < 0.0 || wy > 1.0) { return float3(0.0); }
    float cf = wx * float(l.cols);
    float across = (float(clamp(int(cf), 0, l.cols - 1)) + 0.5) / float(l.cols);
    float2 q = float2((fract(cf) - 0.5) * l.lens.x / 0.38, (wy - 0.5) * l.ladderH);
    float sc = wy;
    float round = 0.35 * l.lens.x;
    if (l.segs >= 2) {
        float sf = wy * float(l.segs);
        q.y = (fract(sf) - 0.5) * l.ladderH / float(l.segs);
        sc = (floor(sf) + 0.5) / float(l.segs);
        round = barsLedRound(l.lens);
    }
    float3 c = barsLedColor(sc, across, kBarsBakedCentroid, u.palette);
    return mix(c, float3(0.5), 0.65) * aaFill(sdRoundBox(q, l.lens, round), aa) * 0.030;
}

// One analog VU meter, needle and backlight excepted, centered on `p`.
static float4 barsMeterFace(float4 col, float2 p, float2 ext, float aa) {
    if (any(fabs(p) > ext + kBarsBevel + aa)) { return col; }
    float bezelD = sdRoundBox(p, ext, min(ext.x, ext.y) * 0.22);
    float faceD = sdRoundBox(p, ext - kBarsMeterFrame, min(ext.x, ext.y) * 0.14);
    float up = smoothstep(-ext.y, ext.y, p.y);
    float faceM = aaFill(faceD, aa);

    // machined frame with a top-lit bevel
    col = mix(col, float4(float3(0.075, 0.078, 0.088) * (0.5 + 1.0 * up), 0.0), aaFill(bezelD, aa));
    col.rgb += float3(0.10, 0.105, 0.115) * smoothstep(kBarsBevel, 0.0, fabs(bezelD)) * (0.25 + 0.9 * up);

    // The card is all mask: its light is the lamp behind the glass.
    float shade = 0.55 + 0.80 * smoothstep(-ext.y * 1.5, ext.y, p.y);
    col = mix(col, float4(float3(0.0), shade / kBarsCardPeak), faceM);

    // Scale arc, struck from a pivot below the face like the real movement.
    float2 rp = p + float2(0.0, ext.y * 1.30);
    float rr = length(rp);
    float ang = atan2(rp.x, rp.y);
    float R = ext.y * 1.95;
    float aMax = kBarsNeedleSwing;
    float inArc = step(fabs(ang), aMax) * faceM;
    col = mix(col, float4(0.10, 0.09, 0.08, 0.0), smoothstep(0.0030, 0.0, fabs(rr - R)) * inArc * 0.95);
    // the red zone above 0 VU
    col = mix(col, float4(0.80, 0.10, 0.07, 0.0),
              step(0.16, ang) * inArc * smoothstep(0.0042, 0.0, fabs(rr - R * 1.015)));
    // graduations, every other one long
    float tf = (ang + aMax) / (2.0 * aMax) * 10.0;
    float ti = round(tf);
    float tickLen = mix(0.055, 0.105, step(fract(ti * 0.5), 0.25)) * R;
    float tick = smoothstep(0.0016, 0.0, fabs(tf - ti) * (2.0 * aMax / 10.0) * rr)
               * step(rr, R) * step(R - tickLen, rr) * inArc;
    col = mix(col, float4(0.08, 0.075, 0.07, 0.0), tick);
    // the bold 0 VU mark where the red zone begins
    col = mix(col, float4(0.06, 0.055, 0.05, 0.0),
              smoothstep(0.0030, 0.0, fabs(ang - 0.16) * rr) * step(R * 0.83, rr) * step(rr, R) * inArc);

    col.rgb += barsGlass(p, ext) * faceM;
    return col * mix(1.0, barsGlassEdge(p, ext), faceM);
}

// The scope with nothing on it: bezel, graticule and scanlines. The mask is
// what the scanlines leave of the trace.
static float4 barsScopeFace(float4 col, float2 p, float2 ext, float aa) {
    if (any(fabs(p) > ext + kBarsBevel + aa)) { return col; }
    float bezelD = sdRoundBox(p, ext, 0.012);
    float faceM = aaFill(sdRoundBox(p, ext - kBarsScopeFrame, 0.010), aa);
    float up = smoothstep(-ext.y, ext.y, p.y);
    col = mix(col, float4(float3(0.060, 0.063, 0.072) * (0.5 + 1.0 * up), 0.0), aaFill(bezelD, aa));
    col.rgb += float3(0.09) * smoothstep(kBarsBevel, 0.0, fabs(bezelD));

    float2 q = barsTube(p, ext);
    if (max(fabs(q.x), fabs(q.y)) > 1.0) { return col; }
    float3 screen = float3(0.012, 0.020, 0.017) * (1.0 - 0.45 * dot(q, q));
    float2 g = q * float2(6.0, 3.0);
    float2 gd = fabs(g - round(g)) / float2(6.0, 3.0);
    screen += float3(0.06, 0.10, 0.08) * smoothstep(0.006, 0.0, min(gd.x, gd.y));
    col = mix(col, float4(screen, 1.0) * (0.85 + 0.15 * sin(q.y * 190.0)), faceM);
    col.rgb += float3(0.8, 0.9, 1.0) * faceM
             * exp(-pow((q.x * 0.6 + q.y * 1.1 - 0.55) * 2.6, 2.0)) * 0.030;
    return col;
}

// The meter bridge with the power off.
static float4 barsBridge(float4 col, float2 uv, BarsLayout l, constant VizUniforms& u) {
    float aa = l.aa;
    float x = (uv.x - 0.5) * l.aspect;

    float2 wc = float2(x, uv.y - (l.wallLo + l.wallHi) * 0.5);
    float2 wh = float2(0.470 * l.aspect, (l.wallHi - l.wallLo) * 0.5);
    float windowD = sdRoundBox(wc, wh, 0.008);
    float window = aaFill(windowD, aa);
    if (window < 1.0) {
        float2 pc = float2(x, uv.y - (l.panelLo + l.panelHi) * 0.5);
        float panelD = sdRoundBox(pc, float2(0.492 * l.aspect, (l.panelHi - l.panelLo) * 0.5), 0.014);
        col = mix(col, float4(barsPanel(uv), 1.0), aaFill(panelD, aa));
        col.rgb += float3(0.075, 0.078, 0.088) * smoothstep(0.0030, 0.0, fabs(panelD))
                 * (0.30 + 0.70 * smoothstep(l.panelLo, l.panelHi, uv.y));
    }

    // The ladder sits in a smoked recess; the bevel is dark along the top
    // inside edge and bright along the bottom, which is what reads as
    // "cut into the panel" rather than "printed on it".
    col = mix(col, float4(0.014, 0.015, 0.019, 0.0), window);
    col.rgb += mix(float3(0.075), float3(0.012), smoothstep(-0.5, 0.5, wc.y / max(wh.y, 1e-4)))
             * smoothstep(0.0035, 0.0, fabs(windowD)) * window;

    // printed dB scale: engraved rules behind the columns, matching ticks in
    // the margins outside the recess
    float wx = (uv.x - kBarsLadderX0) / (kBarsLadderX1 - kBarsLadderX0);
    float wy = (uv.y - l.ladderLo) / max(l.ladderH, 1e-4);
    if (wy > 0.0 && wy < 1.0) {
        float rule = smoothstep(0.0016, 0.0, fabs(fract(wy * 5.0 + 0.5) - 0.5) / 5.0);
        float overLine = smoothstep(0.0022, 0.0, fabs(wy - 0.86));
        float gap = 1.0 - step(fabs(fract(wx * float(l.cols)) - 0.5) * 2.0, 0.80);
        gap *= step(0.0, wx) * step(wx, 1.0);
        col.rgb += (float3(0.055, 0.058, 0.066) * rule + float3(0.25, 0.05, 0.03) * overLine) * gap;
        float margin = step(uv.x, kBarsLadderX0 - 0.004) + step(kBarsLadderX1 + 0.004, uv.x);
        col.rgb += float3(0.12, 0.125, 0.14) * (rule + overLine) * margin * (1.0 - window);
    }
    col.rgb += barsLenses(wx, wy, l, u, aa);

    // the over-lamps, one per column, unlit
    if (uv.y > l.wallHi - 0.022 && uv.y < l.wallHi - 0.004 && wx > 0.0 && wx < 1.0) {
        float2 lq = float2((fract(wx * float(l.cols)) - 0.5) * l.lens.x / 0.38, uv.y - l.wallHi + 0.013);
        col.rgb += float3(0.30, 0.03, 0.02) * aaFill(length(lq) - barsOverRadius(l), aa) * 0.25;
    }

    // Gloss shelf: the ladder reflected in the polished sill below it.
    if (uv.y < l.shelfHi && uv.y > l.shelfLo) {
        float below = l.wallLo - uv.y;
        col *= 0.30;
        col.rgb += barsLenses(wx, (below + kBarsSill) / max(l.ladderH, 1e-4), l, u, aa * 3.0)
                 * 0.26 * exp(-below * 30.0);
        col.rgb += float3(0.05) * smoothstep(0.0022, 0.0, fabs(below));
    }

    if (l.hasBay && uv.y > l.bayLo - 0.02) {
        float2 p = float2(x, uv.y - l.bayY);
        for (int side = -1; side <= 1; side += 2) {
            col = barsMeterFace(col, p - float2(float(side) * l.vuX, 0.0), l.vu, aa);
        }
        col = barsScopeFace(col, p, l.scope, aa);
        if (barsInCluster(p, kBarsIndicatorRadius + aa, l)) {
            for (int i = 0; i < 8; i++) {
                float ld = length(barsIndicator(p, i, l)) - kBarsIndicatorRadius;
                col.rgb += barsIndicatorColor(i, u) * aaFill(ld, aa) * 0.05 * l.bayGain;
                col.rgb += float3(0.05) * smoothstep(0.0016, 0.0, fabs(ld + 0.0016));
            }
        }
    }

    // fixings, on the metal only
    float pinX = x - copysign(0.484 * l.aspect, x);
    col.rgb += barsScrew(float2(pinX, uv.y - l.panelLo - 0.020), aa) * (1.0 - window);
    col.rgb += barsScrew(float2(pinX, uv.y - l.panelHi + 0.020), aa) * (1.0 - window);
    return col;
}

// The desk with nothing lit, and the floor either side of it.
static float4 barsDesk(float4 col, float2 uv, BarsLayout l, constant VizUniforms& u) {
    BarsDeskPoint w = barsDeskPoint(uv, l, u);
    float X = w.x, Z = w.z, aa = w.aa;
    float edge = sdBox(float2(X, Z - kBarsDeskFar * 0.5), float2(kBarsDeskHalf, kBarsDeskFar * 0.5));
    if (edge > kBarsDeskRim) {
        // Off the desk: studio floor, lit by nothing but what the meter wall
        // throws down onto it, with the desk's shadow pooling along its edge.
        float3 floorCol = col.rgb * 0.5
                        + float3(0.017, 0.018, 0.022) * (0.5 + 0.9 * vnoise(float2(X * 16.0, Z * 44.0)));
        return float4(floorCol, exp(-(kBarsDeskFar - Z) * 5.0))
             * mix(1.0, 0.30, smoothstep(0.20, 0.0, edge));
    }

    float3 surface = float3(0.070, 0.073, 0.084);
    surface *= 0.82 + 0.36 * vnoise(float2(X * 70.0, Z * 300.0));
    surface += float3(0.030, 0.031, 0.038) * smoothstep(0.10, 0.45, Z);
    surface *= 1.0 - 0.50 * smoothstep(0.39, 0.45, Z);          // bridge shadow
    // the armrest trim along the front edge, catching the room light
    surface = mix(float3(0.115, 0.105, 0.092), surface, smoothstep(0.014, 0.034, Z));
    col.rgb = mix(col.rgb, surface, aaFill(edge, aa));
    col.rgb += float3(0.12) * smoothstep(0.0018, 0.0, fabs(edge));

    BarsStrip s = barsStrip(X, l);

    // engraved separator between strips
    float bnd = fabs(fabs(s.x) - s.w * 0.5);
    col.rgb *= 1.0 - 0.55 * smoothstep(0.0040, 0.0, bnd);
    col.rgb += float3(0.05, 0.052, 0.060) * smoothstep(0.0018, 0.0, fabs(bnd - 0.0042));

    // Fader slot and its printed travel scale.
    float slotW = min(s.w * 0.11, 0.013);
    float slotD = sdRoundBox(float2(s.x, Z - 0.175), float2(slotW, 0.115), slotW);
    col.rgb = mix(col.rgb, float3(0.008, 0.008, 0.010), aaFill(slotD, aa));
    col.rgb += float3(0.06) * smoothstep(0.0014, 0.0, fabs(slotD));
    float tickZ = fabs(fract((Z - 0.062) / 0.0440) - 0.5) * 0.0440;
    col.rgb += float3(0.10, 0.102, 0.11)
             * smoothstep(0.0016, 0.0, tickZ)
             * smoothstep(0.0040, 0.0, fabs(fabs(s.x) - slotW - 0.008))
             * step(0.055, Z) * step(Z, 0.292);

    // EQ knob: a dished cap.
    float kr = barsKnobRadius(s.w);
    float2 kq = float2(s.x, Z - kBarsKnobZ);
    float kd = length(kq) - kr;
    float3 knobCol = float3(0.155, 0.160, 0.178) * (0.45 + 1.00 * smoothstep(-kr, kr, kq.y));
    knobCol *= 1.0 - 0.30 * smoothstep(kr * 0.45, kr, length(kq));
    col.rgb = mix(col.rgb, knobCol, aaFill(kd, aa));
    col.rgb += float3(0.11) * smoothstep(0.0016, 0.0, fabs(kd));

    // the housing of the channel lamp
    col.rgb = mix(col.rgb, float3(0.055, 0.057, 0.064), aaFill(barsChannelLamp(s, Z), aa));

    // The meter wall spills its color down onto the back of the desk.
    col.a = exp(-(kBarsDeskFar - Z) * 7.0);
    return col;
}

fragment float4 barsBakeFragment(FSQuadOut in [[stage_in]],
                                 constant VizUniforms& u [[buffer(0)]]) {
    BarsLayout l = barsLayout(u);
    // the room the console sits in
    float3 room = float3(0.008, 0.008, 0.011);
    room += cosPalette(0.55 + 0.25 * kBarsBakedCentroid, u.palette) * 0.012 * (0.35 + 0.65 * in.uv.y);
    float4 col = float4(room, 0.0);
    if (in.uv.y < l.deskTop) {
        col = barsDesk(col, in.uv, l, u);
    } else {
        col = barsBridge(col, in.uv, l, u);
    }
    return col * barsVignette(in.uv);
}

// ---- What moves
//
// Colors and masks are `half` from here on, which is plenty for light that ends
// up in eight bits. Positions and distances stay `float`.

// Corner `vid` of a quad drawn as a four-vertex strip: 0 or 1 along each axis.
static float2 barsCorner(uint vid) { return float2(vid & 1, vid >> 1); }

static float4 barsClip(float2 uv) { return float4(uv * 2.0 - 1.0, 0.0, 1.0); }

// `uv` of a pixel, measured the way `fullscreenVertex` hands it out.
static float2 barsUV(float4 position, constant VizUniforms& u) {
    return float2(position.x, u.resolution.y - position.y) / u.resolution;
}

// `aaFill` in half precision, for what is drawn on every frame. The width of the
// soft edge is passed as `sharp`: 0.5 / aa.
static half barsFill(float d, float sharp) {
    return smoothstep(0.0h, 1.0h, half(0.5 - d * sharp));
}

// How far from its source a light that starts out at `gain` and falls off as
// exp(-fall * distance) is still worth drawing. A quad ends there, so what is
// left has to be less than half a step of an 8-bit display.
static float barsReach(float gain, float fall) { return log(max(gain / 0.001, 1.0)) / fall; }

// What column `ci` of the wall throws onto the desk below it.
static half3 barsSpill(int ci, constant float* st) {
    constant float* spill = st + kBarsSpill + 3 * ci;
    return half3(spill[0], spill[1], spill[2]);
}

// Film grain, -0.5…0.5, reshuffled 12×/second rather than every frame: at
// display rate this reads as static rather than grain, and it is the one thing
// here that would flicker on a 120 Hz panel. Whole numbers wrap around where a
// float would lose precision, so it stays noise however long the window is open.
static float barsGrain(ushort2 pixel, constant VizUniforms& u) {
    uint n = (pixel.x * 3242174889u) ^ (pixel.y * 2447445413u + uint(u.time * 12.0) * 2654435769u);
    return float(as_type<int>(n * n)) / 4294967296.0;
}

// Light to screen color, the last step of every pixel.
//
// Vibrance, then an exposure curve rather than the Reinhard + S-curve that the
// glowing visualizers end with: this frame is lit *hardware*, not an additive glow,
// and the S-curve's midtone crush would swallow the panel detail. 1 - exp(-x)
// leaves the dark end nearly untouched and rolls the LED pile-ups smoothly into
// white. (Vibrance can push a channel below zero. The target clamps it.)
static half4 barsExpose(half3 light, ushort2 pixel, constant VizUniforms& u, constant float* st) {
    // Everything ahead of the exponential is linear, so it comes down to one
    // factor on the color and one gray term. The room light is part of the
    // factor: the lamp over the desk lifts with the kick.
    float exposure = -1.18 * M_LOG2E_F;
    half room = half(exposure * (1.0 + 0.14 * st[kBarsLamp]));
    half gray = dot(light, half3(0.299h, 0.587h, 0.114h) * (room * -0.22h))
              + half(barsGrain(pixel, u) * 0.009 * exposure);
    return half4(1.0h - exp2(light * (room * 1.22h) + gray), 1.0h);
}

struct BarsConsoleOut {
    float4 position [[position]];
    half3 tint [[center_no_perspective]];
};

// The backdrop, tiled out of quads that each carry the light the baked mask is
// waiting for: upright strips for the sweep over the metal, then the floor and
// one wedge of desk per column of the wall.
vertex BarsConsoleOut barsConsoleVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                        constant VizUniforms& u [[buffer(0)]],
                                        constant float* st [[buffer(3)]]) {
    BarsLayout l = barsLayout(u);
    float2 corner = barsCorner(vid);
    float2 uv;
    BarsConsoleOut out;
    int wedge = int(iid) - kBarsSweepStrips;
    if (wedge < 0) {
        uv = float2((float(iid) + corner.x) / float(kBarsSweepStrips), mix(l.deskTop, 1.0, corner.y));
        out.tint = half3(barsSweep(uv, u));
    } else {
        // Wedge 0 and the last are floor; the desk between them starts and
        // ends with its rim. World x is a straight line on screen, so each
        // edge needs nothing but its two ends.
        int edge = wedge + int(corner.x);
        float X = float(edge - 1) / float(l.cols) - kBarsDeskHalf;
        if (edge == 1) { X = -kBarsDeskHalf - kBarsDeskRim; }
        if (edge == l.cols + 1) { X = kBarsDeskHalf + kBarsDeskRim; }
        if (edge == 0) { X = -1.2; }
        if (edge == l.cols + 2) { X = 1.2; }
        uv.y = l.deskTop * corner.y;
        uv.x = barsDeskX(X, uv.y, l);
        bool ground = wedge == 0 || wedge == l.cols + 1;
        out.tint = ground ? half3(cosPalette(0.60 + 0.16 * u.centroid, u.palette) * 0.055 * l.glow)
                          : barsSpill(wedge - 1, st);
    }
    out.position = barsClip(uv);
    return out;
}

fragment half4 barsConsoleFragment(BarsConsoleOut in [[stage_in]],
                                   constant VizUniforms& u [[buffer(0)]],
                                   constant float* st [[buffer(3)]],
                                   texture2d<half> baked [[texture(0)]]) {
    ushort2 pixel = ushort2(in.position.xy);
    half4 s = baked.read(pixel);
    return barsExpose(s.rgb + s.a * in.tint, pixel, u, st);
}

struct BarsLedOut {
    float4 position [[position]];
    float2 at [[center_no_perspective]];      // 0 in the middle of what is lit, ±1 at its edges
    half3 color [[center_no_perspective]];
    half vignette [[center_no_perspective]];
    float2 size [[flat]];                     // half-size of what is lit
    float round [[flat]];                     // its corner radius
    half3 gain [[flat]];                      // brightness of face, halo and sheen
    float fall [[flat]];                      // the halo's falloff
    float peak [[flat]];                      // how far above the middle a peak cap hangs, 1e3 for none
};

// Every lit thing on the wall, one quad per LED: the ladder row by row, the
// row of over-lamps, then the LEDs a peak cap hangs in front of, once more and
// on top of the plain ones, then as many rows of reflection as the shelf can
// show. Whatever is dark collapses to nothing and leaves the baked lens showing.
vertex BarsLedOut barsLedVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                constant VizUniforms& u [[buffer(0)]],
                                constant float* st [[buffer(3)]]) {
    BarsLayout l = barsLayout(u);
    float2 corner = barsCorner(vid);
    bool segmented = l.segs >= 2;
    int rows = segmented ? l.segs : kBarsTubeRows;
    int ci = int(iid) % l.cols, ri = int(iid) / l.cols;
    float h = st[kBarsHeights + ci], pk = st[kBarsPeaks + ci];
    float capT = barsCapHalf(l);
    bool over = ri == rows, mirror = ri > rows + kBarsCapRows, capped = ri > rows && !mirror;
    if (capped) { ri += int(floor((pk - capT) * float(rows))) - rows - 1; }
    if (mirror) { ri -= rows + 1 + kBarsCapRows; }

    float across = (float(ci) + 0.5) / float(l.cols);
    float cellH = l.ladderH / float(rows);

    // Heights are measured up from the foot of the ladder.
    BarsLedOut out;
    float lo = float(ri) * cellH, hi = lo + cellH, middle;
    out.peak = 1e3;
    bool dark;
    if (over) {
        float on = smoothstep(0.94, 1.0, pk);
        lo = l.ladderH + 0.004;
        hi = l.ladderH + 0.022;
        middle = l.ladderH + 0.013;
        out.size = barsOverRadius(l);
        out.round = barsOverRadius(l);
        out.gain = half3(1.6 * on, 0.8 * l.glow * on, 0.0);
        out.fall = 90.0;
        dark = on <= 0.0;
    } else {
        // How far this LED is driven: all the way for every one the level has
        // passed, part way for the one it is in.
        float lit = segmented ? clamp(h * float(l.segs) - float(ri), 0.0, 1.0) : 1.0;
        middle = segmented ? lo + cellH * 0.5 : h * l.ladderH * 0.5;
        out.size = segmented ? l.lens : float2(l.lens.x, max(middle, 1e-5));
        out.round = barsLedRound(out.size);
        out.gain = half3((0.35 + 1.6 * lit) * lit, 0.55 * l.glow * lit, 0.20 * lit);
        out.fall = barsLedFall(l);
        dark = lit <= 0.0 || max(lo - h * l.ladderH, 0.0) > barsReach(0.55 * l.glow * lit, out.fall);
        if (capped) {
            out.peak = pk * l.ladderH - middle;
            dark = u.p[kBarsOptPeakHold] <= 0.0 || pk <= 0.02 || ri < 0 || ri >= rows
                || lo > (pk + capT) * l.ladderH;
        }
    }

    float2 uv;
    uv.x = mix(kBarsLadderX0, kBarsLadderX1, (float(ci) + corner.x) / float(l.cols));
    float y = corner.y > 0.5 ? hi : lo;
    uv.y = l.ladderLo + y;
    if (mirror) {
        uv.y = clamp(l.ladderLo - y, l.shelfLo, l.shelfHi);
        y = l.ladderLo - uv.y;
    }
    out.at = float2((corner.x - 0.5) * l.lens.x / 0.38, y - middle) / out.size;
    // Without segments the color runs smoothly up the tube.
    float sc = segmented ? (float(ri) + 0.5) / float(l.segs) : y / l.ladderH;
    float3 color = over ? float3(1.0, 0.12, 0.06) : barsLedColor(sc, across, u.centroid, u.palette);
    float vignette = barsVignette(uv);
    out.color = half3(color * vignette);
    out.vignette = half(vignette);
    out.position = dark ? float4(0.0) : barsClip(uv);
    return out;
}

enum BarsLit {
    kBarsLED,         // one of a segmented ladder, which are all the same size
    kBarsTubeSlice,   // a slice of an unsegmented tube, which is as tall as the level
    kBarsAnyLight,    // either of them with a peak cap in front, or an over-lamp
    kBarsMirrored,    // either of them as seen in the shelf
};

template <BarsLit kind>
fragment half4 barsLit(BarsLedOut in [[stage_in]],
                       constant VizUniforms& u [[buffer(0)]],
                       constant float* st [[buffer(3)]],
                       texture2d<half> baked [[texture(0)]]) {
    BarsLayout l = barsLayout(u);
    ushort2 pixel = ushort2(in.position.xy);
    half4 s = baked.read(pixel);
    half3 col = s.rgb;
    // The shelf is glossy, not a mirror: a third as sharp as the real thing.
    float sharp = 0.5 / l.aa * (kind == kBarsMirrored ? 1.0 / 3.0 : 1.0);
    // What depends on the layout alone is worked out once per draw. A varying is
    // loaded for every pixel.
    bool alike = kind == kBarsLED;
    float2 size = alike ? l.lens : in.size;
    float round = alike ? barsLedRound(l.lens) : in.round;
    float fall = alike ? barsLedFall(l) : in.fall;

    float2 q = in.at * size;
    float d = sdRoundBox(q, size, round);
    half face = barsFill(d, sharp);
    // Molded highlight across the top of a lit lens. `at.y` counts in heights of
    // the tube, and in one that is nearly empty that is more than a half can hold.
    half sheen = face * in.gain.z * half(smoothstep(-1.0, 1.0, in.at.y))
               * smoothstep(1.0h, 0.25h, half(fabs(in.at.x)));
    // How much light there is in the LED's own color, and how much in white.
    half tinted = face * in.gain.x + half(exp(-max(d, 0.0) * fall)) * in.gain.y + 0.45h * sheen;
    half white = 0.55h * sheen;

    if (kind == kBarsAnyLight) {
        // Peak-hold cap: one LED hanging at the loudest recent value, its core
        // driven white. It floats above the bar top, where the lit face has no
        // coverage at all without segments, so it is shaped by the tube instead.
        float tubeD = d;
        if (l.segs < 2) {
            tubeD = sdRoundBox(float2(q.x, q.y + size.y - l.lens.y), l.lens, l.lens.x * 0.35);
        }
        half tube = barsFill(tubeD, sharp);
        float capT = barsCapHalf(l) * l.ladderH;
        half cap = half(smoothstep(capT, capT * 0.3, fabs(q.y - in.peak)) * min(u.p[kBarsOptPeakHold], 1.0));
        cap *= tube * 0.95h + half(exp(-max(tubeD, 0.0) * 50.0)) * (1.0h - tube) * half(0.5 * l.glow);
        tinted += 0.70h * cap;
        white += 0.30h * cap;
    }
    if (kind == kBarsMirrored) {
        float2 uv = barsUV(in.position, u);
        half dim = half(0.26 * exp((uv.y - l.wallLo) * 30.0));
        tinted *= dim;
        white *= dim;
        // Unlike the wall, the shelf has the sweep on it.
        col += s.a * half3(barsSweep(uv, u));
    }
    return barsExpose(col + in.color * tinted + in.vignette * white, pixel, u, st);
}

template [[host_name("barsLedFragment")]] fragment decltype(barsLit<kBarsLED>) barsLit<kBarsLED>;
template [[host_name("barsTubeFragment")]] fragment decltype(barsLit<kBarsTubeSlice>) barsLit<kBarsTubeSlice>;
template [[host_name("barsLampFragment")]] fragment decltype(barsLit<kBarsAnyLight>) barsLit<kBarsAnyLight>;
template [[host_name("barsMirrorFragment")]] fragment decltype(barsLit<kBarsMirrored>) barsLit<kBarsMirrored>;

struct BarsBayOut {
    float4 position [[position]];
    float2 at [[center_no_perspective]];      // measured from the middle of the widget
    half3 tint [[center_no_perspective]];     // what the baked mask stands for here
    half3 glow [[center_no_perspective]];     // the light around a VU meter, right at its edge
    half vignette [[center_no_perspective]];
};

// The lamp behind the VU meters takes a little of the palette so the meters
// belong to the scene, but half-desaturated first — at full strength the palette
// can land on a saturated hue and a meter stops reading as a lamp-lit card at all.
static float3 barsMeterLamp(constant VizUniforms& u) {
    float3 hue = cosPalette(0.10 + 0.30 * u.centroid, u.palette);
    hue = mix(float3(dot(hue, float3(0.299, 0.587, 0.114))), hue, 0.5);
    return mix(float3(1.0, 0.84, 0.60), hue, 0.30);
}

// The face of a meter is cream card lit by that lamp through the glass. This is
// its color where the baked shading is brightest.
static float3 barsCardLight(constant VizUniforms& u, constant float* st) {
    return float3(1.05, 1.00, 0.86) * mix(float3(1.0), barsMeterLamp(u), 0.60)
         * (0.80 + 0.50 * st[kBarsLamp]) * kBarsCardPeak;
}

// The same lamp spilling out onto the panel around the bezel, at its brightest,
// and what is left of that at a distance `d` from the meter.
static float3 barsMeterGlow(BarsLayout l, constant VizUniforms& u, constant float* st) {
    return barsMeterLamp(u) * (0.03 + 0.05 * st[kBarsLamp]) * l.glow * l.bayGain;
}

static half barsMeterFade(float d) { return half(exp(-max(d, 0.0) * 26.0)); }

// Which way a needle at `value`, 0…1, leans.
static float2 barsNeedleDirection(float value) {
    float na = mix(-kBarsNeedleSwing * 0.97, kBarsNeedleSwing * 0.97, clamp(value, 0.0, 1.0));
    return float2(sin(na), cos(na));
}

// How far to either side of a needle there is anything of it or its shadow, not
// counting the soft edge.
constant float kBarsNeedleReach = 0.006;

// How far the light of an indicator reaches from its middle.
static float barsIndicatorReach(BarsLayout l) {
    return kBarsIndicatorRadius + barsReach(0.5 * l.glow * l.bayGain, 220.0);
}

// Where something moves in the meter bay, back to front: the VU meters with the
// light around them, their cards, the needles over those, the two clusters of
// indicators, the scope's tube. In a narrow window they shine on one another, and
// in a very low one the frame of a meter is less than three soft edges wide, which
// is too thin to keep its card apart from the panel. Drawing that takes a function
// that knows them all. The last quad is for that. It covers the whole bay, and
// collapses when there is room enough.
vertex BarsBayOut barsBayVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                constant VizUniforms& u [[buffer(0)]],
                                constant float* st [[buffer(3)]]) {
    BarsLayout l = barsLayout(u);
    float side = iid & 1 ? 1.0 : -1.0;
    float2 corner = barsCorner(vid) * 2.0 - 1.0;
    float2 meter = l.vu + kBarsMeterReach;
    float2 card = max(l.vu - kBarsMeterFrame + l.aa, 0.0);
    float2 cluster = barsClusterSize(barsIndicatorReach(l));
    bool crowded = l.clusterX - cluster.x < l.scope.x + l.aa || l.clusterX + cluster.x > l.vuX - meter.x
                || 3.0 * l.aa > kBarsMeterFrame;

    float middle = side * l.vuX;
    float2 at;
    if (iid < 2) {
        at = corner * meter;
    } else if (iid < 4) {
        at = corner * card;
    } else if (iid < 6) {
        // up the card, leaning with the needle
        float2 dir = barsNeedleDirection(st[kBarsVU + (iid & 1)]);
        at.y = corner.y * card.y;
        at.x = ((at.y + l.vu.y * 1.30) * dir.x + corner.x * (kBarsNeedleReach + 2.0 * l.aa)) / dir.y;
    } else if (iid < 8) {
        middle = side * l.clusterX;
        at = corner * cluster;
    } else if (iid < 9) {
        middle = 0.0;
        at = corner * max(l.scope - kBarsScopeFrame + l.aa, 0.0);
    } else {
        middle = 0.0;
        at = corner * (float2(l.vuX, 0.0) + meter);
    }
    at.y = max(at.y, l.bayLo - 0.02 - l.bayY);
    float2 uv = float2((middle + at.x) / l.aspect + 0.5, at.y + l.bayY);

    BarsBayOut out;
    out.at = at;
    float vignette = barsVignette(uv);
    out.vignette = half(vignette);
    out.tint = half3(iid / 2 == 1 ? barsCardLight(u, st) : barsSweep(uv, u));
    out.glow = half3(barsMeterGlow(l, u, st) * vignette);
    out.position = l.hasBay && (iid < 9 || crowded) ? barsClip(uv) : float4(0.0);
    return out;
}

// A VU meter except for its needle: either the card or everything around it.
fragment half4 barsMeterFragment(BarsBayOut in [[stage_in]],
                                 constant VizUniforms& u [[buffer(0)]],
                                 constant float* st [[buffer(3)]],
                                 texture2d<half> baked [[texture(0)]]) {
    BarsLayout l = barsLayout(u);
    ushort2 pixel = ushort2(in.position.xy);
    half4 s = baked.read(pixel);
    half fade = barsMeterFade(sdRoundBox(in.at, l.vu, l.vu.y * 0.22));
    return barsExpose(s.rgb + s.a * in.tint + in.glow * fade, pixel, u, st);
}

// Distance to the stretch from `lo` to `hi` of the ray that leaves the origin
// along `dir`.
static float barsSpoke(float2 p, float2 dir, float lo, float hi) {
    float along = dot(p, dir);
    return length(float2(p.x * dir.y - p.y * dir.x, along - clamp(along, lo, hi)));
}

// The needle, with its shadow cast on the card just below it, laid over a
// finished card that is `clear` of anything in front of it.
static half3 barsNeedle(half3 card, float2 p, float2 ext, float2 dir, half clear, float sharp, half vig) {
    float R = ext.y * 1.95;
    float2 rp = p + float2(0.0, ext.y * 1.30);
    if (fabs(rp.x * dir.y - rp.y * dir.x) > kBarsNeedleReach + 1.0 / sharp) { return card; }
    half faceM = barsFill(sdRoundBox(p, ext - kBarsMeterFrame, ext.y * 0.14), sharp) * clear;
    float w = 0.0022 - 0.0012 * clamp(dot(rp, dir) / R, 0.0, 1.0);
    half shadow = barsFill(barsSpoke(rp - float2(0.0018, -0.0018), dir, R * 0.20, R) - w, sharp * 0.5);
    half needle = barsFill(barsSpoke(rp, dir, R * 0.20, R * 1.005) - w, sharp) * faceM;
    half through = (1.0h - 0.38h * 0.55h * shadow * faceM) * (1.0h - needle);
    // The glass is in front of the needle, and the card already includes it.
    half3 glass = half3(barsGlass(p, ext)) * (1.0h - through);
    half3 added = half3(0.06h, 0.05h, 0.045h) * needle + glass;
    return card * through + added * half(barsGlassEdge(p, ext)) * vig;
}

// How brightly the live waveform lights a point of the scope's tube. The trace
// is the nearest distance to a few samples either side, so steep slopes stay a
// connected line instead of breaking into dots.
static half barsTrace(float2 q, half glow, constant float* wave, constant VizUniforms& u) {
    float gain = 0.72 * clamp(u.sensitivity, 0.2, 2.0);
    float nearest = 1e3;
    for (int k = -3; k <= 3; k++) {
        float dx = float(k) * 0.0055;
        float dy = q.y - waveLerp(wave, q.x * 0.5 + 0.5 + dx) * gain;
        nearest = min(nearest, dx * dx * 4.0 + dy * dy);
    }
    half d = half(sqrt(nearest));
    return pow(0.035h / (d + 0.035h), 2.6h) * 1.5h + 0.13h / (d * 6.0h + 0.13h) * glow;
}

// One row of a cluster of indicators, four LEDs driven by `level`. The first
// one is number `first` of the eight.
static half3 barsIndicatorRow(float2 p, int first, float4 level, float sharp, BarsLayout l,
                              constant VizUniforms& u) {
    float2 o = barsIndicator(p, first, l);
    float4 x = o.x - float4(0.0, 1.0, 2.0, 3.0) * 0.020;
    half4 d = half4(sqrt(x * x + o.y * o.y) - kBarsIndicatorRadius);
    half4 light = smoothstep(0.0h, 1.0h, 0.5h - d * half(sharp)) * 1.5h
                + exp(-max(d, 0.0h) * 220.0h) * half(0.5 * l.glow);
    light *= half4(clamp(level * u.sensitivity * 1.6, 0.0, 1.0));
    return half3(barsIndicatorColor(first, u)) * light.x
         + half3(barsIndicatorColor(first + 1, u)) * light.y
         + half3(barsIndicatorColor(first + 2, u)) * light.z
         + half3(barsIndicatorColor(first + 3, u)) * light.w;
}

// What a quad in the bay can show. Of a meter, only the needle takes this much:
// the rest is `barsMeterFragment`.
enum BarsWidgets {
    kBarsMeter = 1,
    kBarsCluster = 2,
    kBarsScope = 4,
    kBarsWholeBay = 7,
};

template <BarsWidgets shown>
fragment half4 barsBay(BarsBayOut in [[stage_in]],
                       constant VizUniforms& u [[buffer(0)]],
                       constant float* wave [[buffer(2)]],
                       constant float* st [[buffer(3)]],
                       texture2d<half> baked [[texture(0)]]) {
    BarsLayout l = barsLayout(u);
    ushort2 pixel = ushort2(in.position.xy);
    half4 s = baked.read(pixel);
    float2 uv = barsUV(in.position, u);
    float2 p = float2((uv.x - 0.5) * l.aspect, uv.y - l.bayY);
    float sharp = 0.5 / l.aa;
    // The bay as a whole is too wide to interpolate the vignette and the sweep.
    bool wide = shown == kBarsWholeBay;
    half vig = wide ? half(barsVignette(uv)) : in.vignette;
    half3 cardLight = half3(barsCardLight(u, st)), glow = half3(barsMeterGlow(l, u, st));

    // Back to front, as they would hide one another: `tint` is what the baked
    // mask stands for here, `needle` the direction of the one crossing the card
    // `card` is a point of, `clear` how much of that card is still in sight, and
    // `light` whatever shines on top.
    half3 tint = wide ? half3(barsSweep(uv, u)) : in.tint;
    half3 light = half3(0.0h);
    half roll = 1.0h, clear = 0.0h;
    float2 card = 0.0, needle = 0.0;
    for (int side = 0; (shown & kBarsMeter) && side < 2; side++) {
        float2 mp = p - float2(side == 0 ? -l.vuX : l.vuX, 0.0);
        if (any(fabs(mp) > l.vu + kBarsMeterReach)) { continue; }
        float d = sdRoundBox(mp, l.vu, l.vu.y * 0.22);
        half open = 1.0h - barsFill(d, sharp);
        light *= open;
        clear *= open;
        // Changing over in the middle of the frame, where the mask is zero.
        if (d < -0.5 * kBarsMeterFrame) {
            tint = cardLight;
            card = mp;
            needle = barsNeedleDirection(st[kBarsVU + side]);
            clear = 1.0h;
        }
        light += glow * barsMeterFade(d);
    }
    if ((shown & kBarsScope) && all(fabs(p) < l.scope + l.aa)) {
        half open = 1.0h - barsFill(sdRoundBox(p, l.scope, 0.012), sharp);
        light *= open;
        clear *= open;
        float2 q = barsTube(p, l.scope);
        if (max(fabs(q.x), fabs(q.y)) < 1.0) {
            float3 phosphor = mix(cosPalette(0.42 + 0.25 * u.centroid, u.palette),
                                  float3(0.55, 1.0, 0.70), 0.45);
            tint = half3(phosphor) * barsTrace(q, half(l.glow * l.bayGain), wave, u);
            // a slow bright band rolling up the tube
            roll += half(0.10 * exp(-pow((q.y - fract(u.time * 0.11 * u.speed) * 2.4 + 1.2) * 3.0, 2.0)));
        }
    }

    half3 col = (s.rgb + s.a * tint) * roll;
    if ((shown & kBarsMeter) && clear > 0.0h) {
        col = barsNeedle(col, card, l.vu, needle, clear, sharp, vig);
    }
    if ((shown & kBarsCluster) && barsInCluster(p, barsIndicatorReach(l), l)) {
        light += (barsIndicatorRow(p, 0, float4(u.subBass, u.bass, u.lowMid, u.mid), sharp, l, u)
                  + barsIndicatorRow(p, 4, float4(u.highMid, u.presence, u.treble, u.air), sharp, l, u))
               * half(l.bayGain);
    }
    return barsExpose(col + light * vig, pixel, u, st);
}

template [[host_name("barsNeedleFragment")]] fragment decltype(barsBay<kBarsMeter>) barsBay<kBarsMeter>;
template [[host_name("barsClusterFragment")]] fragment decltype(barsBay<kBarsCluster>) barsBay<kBarsCluster>;
template [[host_name("barsScopeFragment")]] fragment decltype(barsBay<kBarsScope>) barsBay<kBarsScope>;
template [[host_name("barsBayFragment")]] fragment decltype(barsBay<kBarsWholeBay>) barsBay<kBarsWholeBay>;

struct BarsStripOut {
    float4 position [[position]];
    half3 accent [[flat]];        // the channel's color
    half4 gain [[flat]];          // how brightly it lights the cap's line, the desk around that, the
                                  // lamp and the collar
    half vignette [[center_no_perspective]];
    float capZ [[flat]];
    float2 pointer [[flat]];      // which way the knob points
    float3 collar [[flat]];       // the middle of the collar's lit arc, and the cosine of half its width
};

// The two stretches of each channel strip where something moves: first all those
// around a fader cap, then the ones from the channel lamp to the back of the knob.
vertex BarsStripOut barsStripVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant float* st [[buffer(3)]]) {
    BarsLayout l = barsLayout(u);
    int ci = int(iid) % l.chans;
    bool knobEnd = int(iid) >= l.chans;
    float w = 1.0 / float(l.chans);
    float fader = st[kBarsFaders + ci], knob = st[kBarsKnobs + ci];

    BarsStripOut out;
    out.accent = half3(cosPalette(0.12 + 0.52 * (float(ci) + 0.5) * w + 0.16 * u.centroid, u.palette));
    float4 gain = float4(0.25 + 1.7 * fader, 0.06 + 0.45 * fader,
                         0.05 + 1.1 * smoothstep(0.10, 0.75, fader), 0.20 + 1.3 * knob) * l.glow;
    out.gain = half4(gain);
    out.capZ = barsCapZ(fader);
    float turn = mix(-2.35, 2.35, clamp(knob, 0.0, 1.0));
    out.pointer = float2(sin(turn), cos(turn));
    float arc = (turn + 2.35) * 0.5;
    out.collar = float3(sin(turn - arc), cos(turn - arc), cos(arc));

    float lo, hi, side = 1.0;
    if (knobEnd) {
        lo = kBarsLampZ - 0.0085 - barsReach(0.4 * gain.z, 130.0);
        hi = kBarsKnobZ + barsKnobRadius(w) * 1.22 + 0.003;
    } else {
        // never so little that it crops the cap's shadow
        float reach = max(barsReach(gain.y, 110.0), 0.03);
        lo = out.capZ - 0.0165 - reach;
        hi = out.capZ + 0.0165 + reach;
        side = barsCapWidth(w) + reach;
    }
    float2 corner = barsCorner(vid) * 2.0 - 1.0;
    float z = corner.y > 0.0 ? hi : lo;
    float2 uv = float2(0.5, barsDeskY(z, l));
    // Room for the soft edge, which in a narrow window is wider than a row.
    uv.y = clamp(barsDeskY(z + corner.y * barsDeskPoint(uv, l, u).aa, l), 0.0, l.deskTop);
    // The outermost strips take in the rim of the desk.
    bool outer = corner.x < 0.0 ? ci == 0 : ci == l.chans - 1;
    side = min(side, 0.5 * w + (outer ? kBarsDeskRim : 0.0));
    uv.x = barsDeskX((float(ci) + 0.5) * w - kBarsDeskHalf + corner.x * side, uv.y, l);
    out.vignette = half(barsVignette(uv));
    out.position = l.hasDesk ? barsClip(uv) : float4(0.0);
    return out;
}

// A cap and its light reach into the knob end of the strip, so that draws them
// too. Nothing in the knob end reaches out of it, and its quad lies on top.
template <bool knobEnd>
fragment half4 barsStripEnd(BarsStripOut in [[stage_in]],
                            constant VizUniforms& u [[buffer(0)]],
                            constant float* st [[buffer(3)]],
                            texture2d<half> baked [[texture(0)]]) {
    BarsLayout l = barsLayout(u);
    ushort2 pixel = ushort2(in.position.xy);
    half4 s = baked.read(pixel);
    BarsDeskPoint w = barsDeskPoint(barsUV(in.position, u), l, u);
    BarsStrip strip = barsStrip(w.x, l);
    float sharp = 0.5 / w.aa;
    half vig = in.vignette;
    half3 col = s.rgb;
    half lit = 0.0h;        // light in the channel's color
    half open = 1.0h;       // what the knob and the lamp's housing leave of the cap

    if (knobEnd) {
        // The channel lamp, between the knob and the head of the fader slot. Its
        // housing and the knob are baked, and the cap's light stops at both.
        float bd = barsChannelLamp(strip, w.z);
        half bm = barsFill(bd, sharp);
        open = 1.0h - bm;
        lit = (bm + half(exp(-max(bd, 0.0) * 130.0)) * 0.4h) * in.gain.z;

        // The knob's pointer, and an LED collar that fills as it turns.
        float kr = barsKnobRadius(strip.w);
        float2 kq = float2(strip.x, w.z - kBarsKnobZ);
        float r = length(kq);
        float ring = fabs(r - kr * 1.22) / (0.0030 + w.aa);
        if (r < kr || ring < 1.0) {
            half km = barsFill(r - kr, sharp);
            open *= 1.0h - km;
            col = mix(col, half3(0.85h, 0.87h, 0.92h) * vig,
                      barsFill(barsSpoke(kq, in.pointer, kr * 0.20, kr * 0.82) - kr * 0.10, sharp) * km);
            if (dot(kq, in.collar.xy) > r * in.collar.z) {
                lit += half(smoothstep(1.0, 0.0, ring)) * in.gain.w;
            }
        }
    }

    // The fader cap.
    float2 cq = float2(strip.x, w.z - in.capZ);
    float capW = barsCapWidth(strip.w);
    float capD = sdRoundBox(cq, float2(capW, 0.0165), 0.006);
    half capM = barsFill(capD, sharp) * open;
    // spill onto the desk *around* the cap — inside is molded plastic, and
    // exp(-max(d,0)) is 1 everywhere inside a shape, which would flood it
    lit += half(exp(-max(capD, 0.0) * 110.0)) * (1.0h - capM) * open * in.gain.y;
    if (capD < 0.0115 + 2.5 * w.aa) {
        col *= 1.0h - 0.6h * (1.0h - capM) * open
             * barsFill(sdRoundBox(cq + float2(0.0, 0.008), float2(capW, 0.020), 0.008), sharp / 2.5);
        // The cap is a molded plastic block: bright on the face turned toward
        // the viewer, falling into shadow along its far edge.
        half3 capCol = half3(0.26h, 0.265h, 0.285h) * half(0.35 + 1.05 * smoothstep(0.020, -0.014, cq.y));
        capCol *= half(0.86 + 0.28 * vnoise(float2(strip.x * 420.0, 0.0)));     // molded ribs
        col = mix(col, capCol * vig, capM);
        col += 0.16h * vig * half(smoothstep(0.0022, 0.0, fabs(capD))
                                  * smoothstep(-0.004, 0.012, cq.y));           // lit top edge
        lit += barsFill(sdRoundBox(cq, float2(capW * 0.86, 0.0022), 0.0018), sharp) * in.gain.x;
    }

    int wc = clamp(int((w.x + kBarsDeskHalf) * float(l.cols)), 0, l.cols - 1);
    return barsExpose(col + s.a * barsSpill(wc, st) + in.accent * (lit * vig), pixel, u, st);
}

template [[host_name("barsFaderFragment")]] fragment decltype(barsStripEnd<false>) barsStripEnd<false>;
template [[host_name("barsKnobFragment")]] fragment decltype(barsStripEnd<true>) barsStripEnd<true>;

// ---------------------------------------------------------------- Holidays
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
constant int kHearthFlare = 802;    // smoothed kick
constant int kHearthGlow = 803;     // how much light the fire gives off
constant int kHearthEmbers = 804;   // how hot the coals are
constant int kHearthLean = 805;     // which side the fire is burning on, ±1
// How the spark instances divide up — must match `HearthFire`'s counts.
constant int kHearthBurstsPerKind = 4;
constant int kHearthSparksAmbient = 48;
constant int kHearthSparksPerKick = 36;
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
        float3 c = cosPalette(along + 0.30 * u.centroid, u.palette);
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
// a slow swell from `glow`, the kick on top, and a flutter that is there even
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
    half flick = half(u.p[kHolidaysFlicker] * (1.0 - 0.45 * u.reduceMotion));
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
    half3 tongues = t1 * 1.05h + t2 * 0.72h + (t3 * 0.42h + t4 * 0.20h) * flick;

    // What this strip was burning when the gas now at this height left the
    // logs: the fuel history, read further back the higher we are. Floored
    // where the 0.8 s of history still reaches the top of the flame; any slower
    // and everything above the oldest row would move as one block.
    //
    // One reading does for all three sheets, which leave the wood within a
    // tenth of a second of each other. The gas climbs unevenly, as its tongues
    // do, or every kick would go up the fire as a level line.
    float climb = max(y.z, 0.0) * (1.0 + float(t1.z));
    half fuel = half(hearthFuel(st, fx.z, climb / (0.95 * max(u.speed, 0.55))));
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
    half3 gain = body * veil * (0.45h + 0.55h * lit) * (0.70h + 0.55h * fuel + 0.35h * half(st[kHearthFlare]))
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
    // half the strand answers the hi-hats, the other half the kick
    float hit = h2 > 0.5 ? u.trebleBeat : st[kHearthFlare];
    float idle = 0.34 + 0.10 * sin(6.28318 * (h * 9.0 + st[kHearthClock] * 0.25));
    b.on = idle + 0.95 * e * e + 0.45 * hit;
    b.tint = cosPalette(fract(float(n) * 0.381966), u.palette);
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

constexpr sampler hearthSoft(filter::linear, address::clamp_to_edge);

// The walls are behind all three sheets of flame, so they look through the last
// slice. Nothing but the fire lights them, and a low one is too weak to carry
// the noise in their color into the picture. So there is more in the alpha: four
// values, a little over a step of the picture from the first to the last.
static half3 hearthBoxPicture(half4 wall, float2 sheet, half3 lamp, texture3d<half> sheets) {
    half4 over = sheets.sample(hearthSoft, float3(sheet, 0.875));
    half noise = (wall.a - 0.9941h) * 0.375h;
    return 1.0h - over.rgb * hearthDark(wall.rgb * lamp * over.a) + noise;
}

fragment half4 holidaysBoxFragment(HearthBoxOut in [[stage_in]],
                                   texture2d<half, access::read> room [[texture(0)]],
                                   texture3d<half> sheets [[texture(1)]]) {
    half4 wall = room.read(uint2(in.position.xy));
    return half4(hearthBoxPicture(wall, in.sheet, in.lamp, sheets), 1.0h);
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
    half3 col = hearthBoxPicture(wall, in.sheet, in.lamp, sheets);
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
    // kick.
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
    if (wood.a < half(kHearthWoodSheets / 3.0)) {
        // a log, or an andiron, which the room lights too: gray iron, yellow brass
        half3 metal = mix(half3(0.93h, 0.89h, 0.96h), half3(1.38h, 0.98h, 0.42h), own.b);
        light += in.crack * own.r + metal * (own.g * half(kHearthAshRange * hearthIntro(u)));
    } else {
        light *= in.stir;
        if (own.r + own.g > 0.0h) {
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
    return half4(1.0h - over.rgb * hearthDark(light * over.a), 1.0h);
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
        int kicks = kHearthBurstsPerKind * kHearthSparksPerKick;
        bool kick = i < kicks;
        int per = kick ? kHearthSparksPerKick : kHearthSparksPerCrackle;
        int j = kick ? i : i - kicks;
        int burst = j / per + (kick ? 0 : kHearthBurstsPerKind);
        constant float* s = st + kHearthBursts + burst * 4;
        seed = int(s[1]) * 53 + j % per + (kick ? 5000 : 9000);
        age = s[0];
        strength = s[2];
        originX = s[3];
        life = (kick ? 0.55 : 0.28) + (kick ? 1.15 : 0.40) * hearthHash(int2(seed, 1));
        spread = kick ? 0.42 : 0.10;
        launch = kick ? 0.62 : 0.40;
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
