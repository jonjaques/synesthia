// Nebula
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
// and the beat's shockwave push it off — so it overshoots, lags, and streams,
// instead of tracking a formula exactly. The shapes stay legible while the
// motion between them becomes weather.
//
// The bands and the levels come from an Afterglow, which lets them down slowly.
// Most of the light is in 64 motes, so when they jumped with every onset, a
// large part of the picture flashed. Between the beats, only dust jumps. And
// nebulaSpot holds the options back where they would make it flash after all.
// Red flashes sooner than that, so the last step takes the purity out of it, see
// MildRed.h.

#include "MildRed.h"
#include "Shared.h"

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
// How much light a heavy mote, and a mote of dust, brings to the spot it is over
// before more of it stops adding much. See nebulaSpot. The heavy ones follow one
// another along the disc, and in a light palette all of them are bright, so there
// it is less.
constant float kNebulaHeavyLight = 1.25;
constant float kNebulaDustLight = 0.4;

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
// Each drifts on its own slow orbit — the heavy core lurches on the beat, the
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

// How far the shockwave has come, 0 to 1: a beat sends it off, and it slows down
// on its way. `beat` won't do for this, because a soft one doesn't start at 1.
static float nebulaShockway(constant VizUniforms& u) {
    return 1.0 - exp(-7.0 * sinceBeat(u));
}

// The shared nebula camera: yaw/pitch orbit, centroid lean, a nudge on the beat,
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
    // farther things land closer to center and draw smaller. The beat pulls the
    // camera in, but not far: everything that is bright moves with it.
    pos.z += 3.4 + 0.7 * sin(t * 0.037) - 0.18 * u.beat;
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
//
// NebulaFlow wraps `t` after ten turns, so every factor of it has to be a multiple
// of a tenth.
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

// The share of its light that a mote keeps, so that what it passes over doesn't
// flash. Every pass lights a spot up once and leaves it dark once. So what
// counts is how much light the mote brings to a spot and how fast it goes, and the
// options can make that ten times as much and twelve times as fast. The more there
// is of both, the less a mote gets of what is asked for. With the options at their
// defaults only the loudest heavy motes lose some of their glare, on a Drop above
// all.
//
// A spot is about 3° of the view, a twentieth of the canvas to either side. What is
// larger than that doesn't bring more light to it.
static float nebulaSpot(float3 light, float2 extent, float limit, constant VizUniforms& u) {
    float covered = min(extent.x, 0.05) * min(extent.y, 0.05) / (0.04 * 0.05) * kNebulaSpriteFlux;
    float haste = max(u.speed, 1.0) * max(u.p[kNebulaSwirl], 1.0);
    return 1.0 / (1.0 + dot(light, float3(0.2126, 0.7152, 0.0722)) * covered * haste / limit);
}

// What the camera sees of a mote with this much light. `limit` is for nebulaSpot.
static NebulaMote nebulaSeen(float3 pos, float3 vel, float size, float3 light, float limit,
                             constant VizUniforms& u) {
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
    light *= nebulaSpot(light, m.extent, limit, u);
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
                       constant float& flowTime [[buffer(8)]],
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
    // In silence the cloud goes on glowing by itself.
    float rest = 0.3 * smoothstep(0.15, 0.0, u.level);
    float energy = min(bands[band] * u.sensitivity + rest, 1.4);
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
    // What twinkles, answers the hi-hats and flies off as a comet is dust. A heavy
    // mote lights up several degrees of the view, and if it did all that, it would
    // flash.
    float dust = gid < kNebulaHeavyMotes ? 0.0 : 1.0;
    float hats = u.trebleBeat * dust;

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
    float rate = 0.25 + energy * (0.6 + 0.4 * dust);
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
        target = 0.80 + 1.3 * energy + 0.5 * hats;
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
        // The core's stretch axis tumbles slowly; beats elongate the core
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
    // scroll rate set by the treble (NebulaFlow adds that up). This is what makes
    // the cloud look alive between hits.
    float flowAmp = u.p[kNebulaTurbulence] * calm
                  * (0.30 + 1.1 * min(u.mid * u.sensitivity, 1.2) + 0.9 * u.flux);
    vel += nebulaFlow(pos * (0.9 + 0.35 * seed) + float3(0.0, seed * 7.0, 0.0), flowTime)
         * flowAmp * dt;

    // Comets: every hi-hat/snare transient flings a hashed ~30% of the halo
    // outward. An impulse, not a force — the drag below is what reels it in.
    float3 outward = normalize(pos - center + 1e-4);
    if (body == 2 && dust > 0.5 && u.trebleHit > 0.5 && fract(phase) < 0.3) {
        vel += outward * (2.2 + 2.8 * energy) * impact * calm;
        heat = max(heat, 0.9);
    }

    // The shockwave: a front expanding out of the core and fading as it goes —
    // stateless, and the same construction the background's ring uses, so the
    // particles and the background ride the same wave.
    float shockway = nebulaShockway(u);
    float shockD = length(pos - coreCenter) - shockway * 3.0;
    float shock = exp(-shockD * shockD * 3.0) * (1.0 - shockway) * (1.0 - shockway) * u.beatStrength * impact;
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
    //
    // Glow above 1 grows them by its square root: at two and a half times the
    // size, every mote that passed lit up a sixth of the canvas.
    float glow = u.p[kNebulaGlow];
    float sizeScale = min(glow, sqrt(glow)) * mix(1.5, 0.45, density);
    float size;
    if (body == 0) {
        // no more than this on the beat: the heavy ones are most of the light
        size = sizeScale * (1.4 + 4.5 * energy) * (1.0 + 0.25 * u.beat);
    } else if (body == 2) {
        float flicker = 0.55 + 0.45 * sin(phase + u.time * 30.0);
        size = sizeScale * (0.9 + 2.6 * energy + 2.2 * hats * flicker);
    } else {
        float flicker = 0.75 + 0.25 * sin(phase + u.time * 18.0) * dust;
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
    float3 col = cosPalette(hue, u);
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
        alpha = 0.06 + 0.94 * min(energy + hats * 0.6 + heat * 0.5, 1.2);
    } else {
        alpha = 0.10 + 0.90 * min(energy + 0.25 * u.flux * dust, 1.1);
    }
    // The additive pile-up scales with the count, so per-particle intensity
    // has to come down as Density goes up or a dense cloud is just a white
    // disc with a rim.
    alpha *= mix(0.90, 0.30, density);
    alpha *= nebulaCrowd(gid, vel, size, inState, weights, u);
    motes[gid] = nebulaSeen(
        pos, vel, size, col * alpha,
        dust > 0.5 ? kNebulaDustLight : kNebulaHeavyLight * paletteRoom(u), u);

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
    float3 col = float3(0.004) + cosPalette(u.time * 0.006 + 0.5 * u.centroid, u) * 0.014;

    // slow smoky nebula, breathing with the bass (two fbm fields multiplied and
    // drifting in different directions gives the billowing look)
    float t = u.time * u.speed;
    float smoke = nebulaSmokeAt(tile, uv * 1.6 + float2(t * 0.06, -t * 0.04));
    smoke *= nebulaSmokeAt(tile, uv * 3.1 - float2(0.0, t * 0.08));
    col += cosPalette(0.15 + u.centroid * 0.3 + u.time * 0.008, u) * smoke
         * (0.22 + 0.42 * u.bass * u.sensitivity);

    // A second cloud half a palette away from the first, riding the high-mids
    // and drifting the other way. One hue is a tinted fog; two interleaved
    // hues is a nebula — this is the cheapest big win in the whole frame.
    float veil = nebulaSmokeAt(tile, rot2(uv, 2.1) * 2.4 - float2(t * 0.017, t * 0.011));
    col += cosPalette(0.65 + u.centroid * 0.3 + u.time * 0.008, u) * veil * veil
         * (0.16 + 0.38 * clamp(u.highMid * u.sensitivity, 0.0, 1.2));

    // counter-drifting wisp layer riding the low-mids
    float wisp = nebulaSmokeAt(tile, rot2(uv, 0.7) * 2.2 + float2(-t * 0.025, t * 0.018));
    col += cosPalette(0.45 + u.centroid * 0.2, u) * wisp * wisp
         * (0.12 + 0.32 * u.lowMid * u.sensitivity);

    // one colored halo behind each body, which breathes with its register. Each
    // halo's hue drifts on its own. They are far too wide to follow a drum.
    float3 lobeGain = float3(0.30 * u.bass, 0.32 * u.mid, 0.30 * u.treble) * u.sensitivity;
    for (int i = 0; i < 3; i++) {
        float2 d = uv - orbC[i];
        float lobe = exp(-dot(d, d) * (i == 0 ? 2.2 : 3.0));
        // Saturated before it is added: a wash this broad is the frame's main
        // source of color, and the palette's raw value is too pale to survive
        // the tone curve.
        float3 wash = cosPalette(0.08 + 0.38 * float(i) + u.time * 0.012 + u.centroid * 0.25, u);
        float washLuma = dot(wash, float3(0.299, 0.587, 0.114));
        wash = max(mix(float3(washLuma), wash, 1.25), 0.0);
        // the Halos slider fades the washes from off to double strength
        col += wash * lobe * (0.035 + lobeGain[i]) * 0.45 * halos;
    }

    col *= nebulaDust(uv, u);

    // soft core glow riding along with the bass orb. Only its middle pulses on the
    // beat: all of it is wide enough to flash in a light palette.
    float rb = length(uv - orbC[0]);
    col += cosPalette(0.5, u)
         * ((0.05 + 0.20 * u.bass * u.sensitivity) * smoothstep(0.9, 0.0, rb)
            + 0.30 * u.beat * smoothstep(0.45, 0.0, rb)) * 0.35;

    // shockwave: a ring that expands outward from the core after every beat and
    // fades as it goes — the flat-screen half of the wave the kernel drives
    // through the particles, erupting from the same bass orb. Its way begins where
    // the picture is brightest already, and twice as wide it flashed there in Mono
    // and with a light cover.
    float shockway = nebulaShockway(u);
    float shock = exp(-pow((rb - shockway * 1.5) * 14.0, 2.0))
                * (1.0 - shockway) * (1.0 - shockway) * u.beatStrength;
    // the Impact slider scales the ring along with the particle wave, but a light
    // palette takes less of what is above 1
    float impact = u.p[kNebulaImpact];
    shock *= min(impact, 1.0) + max(impact - 1.0, 0.0) * paletteRoom(u);
    // nebulaHaze blooms the sky, and this keeps the ring from growing brighter with Glow
    float bloom = 0.85 * float(kNebulaGlowGain);
    shock *= (1.0 + bloom) / (1.0 + bloom * max(u.p[kNebulaGlow], 1.0));
    col += cosPalette(0.12 + u.centroid * 0.25, u) * shock * 0.45;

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

// Deep-space stars, twinkling harder as the air band opens up. One in five is
// large; the others are half as wide and half as bright, and twinkle twice as
// fast. They are numbered outward from the middle of the frame to where the
// vignette ends, so a canvas narrower than that draws only the first of them.
vertex NebulaLightOut nebulaStarVertex(uint vid [[vertex_id]],
                                       uint iid [[instance_id]],
                                       constant uint& count [[buffer(0)]],
                                       constant VizUniforms& u [[buffer(1)]]) {
    uint a = scramble(iid), b = scramble(a);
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
    return cosPalette(0.35 + u.centroid * 0.4, u) * (0.04 + 0.35 * u.level);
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
// (see VizUniforms.intro; after that, crossfadeFragment does this job). The
// fade is a factor on every term, in steps of 1/512, because then a half holds
// its multiples exactly and black comes out black all the way up.
static half3 nebulaDisplay(half3 light, half3 haze, constant VizUniforms& u) {
    float fade = round(512.0 * smoothstep(0.0, 1.0, u.intro)) / 512.0;
    half3 y = 1.0h / max(light + haze, 1.0h);
    return half(fade) - y * y * (half(3.0 * fade) - half(2.0 * fade) * y);
}

// The sky is mostly gradients of a few levels a thumb's width apart, and a noise
// one level wide keeps them from showing as contours. It goes on last. mildRed
// would take most of it away again where it decides what green and blue are.
//
// It reaches 0.63 of a level down and only 0.37 up. nebulaDisplay takes halves
// close to 1 from one another, which are up to a quarter of a level apart, and
// what should be black must not round to a lit pixel here and there.
static half nebulaDither(float2 pixel) {
    return half((fract(dot(pixel, float2(0.7548777, 0.5698403))) - 0.63) / 255.0);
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
    half3 color = nebulaDisplay(light.rgb, behind, u);

    // In Ember, motes fly over a haze as red as they are. They turn orange, and the haze
    // would be khaki with that, so it gets gray.
    half3 own = light.rgb + behind - 1.0h;
    half3 lean = mix(kMildGray, own / max(own.r, 1e-3h), smoothstep(0.2h, 0.6h, color.r));
    return { half4(mildRed(color, lean) + nebulaDither(pixel), 1.0h) };
}
