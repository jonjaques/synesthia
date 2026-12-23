// All shader code for the built-in visualizers, compiled at build time into
// the app's default Metal library (loaded via device.makeDefaultLibrary()).
//
// A primer for readers new to shaders: a *vertex* function runs once per
// vertex and decides where geometry lands on screen; a *fragment* function
// runs once per covered pixel and decides its color. The visualizers here
// are mostly "full-screen shader" style — a single triangle covers the
// window, and the fragment function computes every pixel's color from
// scratch each frame using only its coordinates, the clock, and the audio
// uniforms (the style popularized by Shadertoy).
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
// `p` is the visualizer's own options in descriptor order — an array rather
// than p0…p15 fields so it can be indexed: each visualizer names its slots
// with `constant int k…` below, and a future generic host for data-only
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
    float intro;          // 0 → 1 ramp after this visualizer was built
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
// scalar t to a smooth cyclic gradient. Coefficients must stay in sync with
// the CPU mirror in VisualizerCore.swift (Palettes.color).
static float3 cosPalette(float t, float which) {
    float3 a, b, c, d;
    int p = int(which + 0.5);
    if (p == 1)      { a = float3(0.55, 0.25, 0.12); b = float3(0.45, 0.35, 0.20); c = float3(1.0); d = float3(0.00, 0.12, 0.25); } // Ember
    else if (p == 2) { a = float3(0.10, 0.35, 0.45); b = float3(0.25, 0.35, 0.45); c = float3(1.0); d = float3(0.00, 0.10, 0.20); } // Ocean
    else if (p == 3) { a = float3(0.40, 0.20, 0.50); b = float3(0.50, 0.30, 0.50); c = float3(1.0); d = float3(0.80, 0.90, 0.30); } // Violet
    else if (p == 4) { a = float3(0.60);             b = float3(0.40);             c = float3(1.0); d = float3(0.0);              } // Mono
    else             { a = float3(0.50);             b = float3(0.50);             c = float3(1.0); d = float3(0.00, 0.33, 0.67); } // Prism
    return a + b * cos(6.28318 * (c * t + d));
}

// Samples the 64-band spectrum at a continuous position x in 0...1, linearly
// interpolating between neighboring bands so sweeps look smooth.
static float bandAt(constant float* bands, float x) {
    float f = clamp(x, 0.0, 0.9999) * 63.0;
    int i = int(f);
    return mix(bands[i], bands[min(i + 1, 63)], fract(f));
}

// Samples the 256-point waveform at x in 0...1, averaged with its neighbors
// to soften single-sample spikes.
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

// Sparse twinkling point field; returns brightness at uv for one layer.
// Space is cut into a grid; ~8% of cells (hash > 0.92) contain a star at a
// hashed offset, each pulsing on its own phase.
static float starLayer(float2 uv, float scale, float t, float twinkleSpeed) {
    float2 g = uv * scale;
    float2 id = floor(g);
    float h = hash21(id);
    if (h < 0.92) { return 0.0; }
    float2 f = fract(g) - 0.5;
    float2 offs = float2(hash21(id + 7.1), hash21(id + 3.7)) - 0.5;
    float d = length(f - offs * 0.6);
    float tw = 0.55 + 0.45 * sin(t * twinkleSpeed * (0.5 + h) + h * 40.0);
    return smoothstep(0.10, 0.0, d) * tw * (h - 0.92) * 12.5;
}

// ---------------------------------------------------------------- Spectrum Tunnel
//
// A raymarched flight through a winding cave. Unlike the other fragment
// shaders (which fake depth with a polar mapping), this one marches an
// actual 3D signed-distance field: the tunnel is a bore of varying radius
// around a centerline that snakes through space, so bends really occlude —
// the far end disappears behind the curve of the wall and you never see the
// end. The camera rides the centerline. Adapted from two Shadertoy
// references: XtdGR7 (the winding SDF tunnel) and the "Hyper Tunnel" from
// the demo "Sailing Beyond" (crevice lighting from the iteration count,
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

// The tunnel's option slots, in the order TunnelVisualizer.descriptor
// declares them (`u.p[kTunnelGlow]` reads the Glow slider).
constant int kTunnelTwist = 0;
constant int kTunnelGlow = 1;
constant int kTunnelBend = 2;
constant int kTunnelPulse = 3;
constant int kTunnelRipple = 4;
constant int kTunnelFog = 5;

// 3D value-noise stack standing in for Shadertoy's RGBA-noise texture.
static float hash31(float3 p) {
    p = fract(p * float3(443.897, 441.423, 437.195));
    p += dot(p, p.yzx + 19.19);
    return fract((p.x + p.y) * p.z);
}

static float vnoise3(float3 x) {
    float3 i = floor(x), f = fract(x);
    f = f * f * (3.0 - 2.0 * f);
    float n000 = hash31(i);
    float n100 = hash31(i + float3(1.0, 0.0, 0.0));
    float n010 = hash31(i + float3(0.0, 1.0, 0.0));
    float n110 = hash31(i + float3(1.0, 1.0, 0.0));
    float n001 = hash31(i + float3(0.0, 0.0, 1.0));
    float n101 = hash31(i + float3(1.0, 0.0, 1.0));
    float n011 = hash31(i + float3(0.0, 1.0, 1.0));
    float n111 = hash31(i + float3(1.0, 1.0, 1.0));
    return mix(mix(mix(n000, n100, f.x), mix(n010, n110, f.x), f.y),
               mix(mix(n001, n101, f.x), mix(n011, n111, f.x), f.y), f.z);
}

// Balanced three-octave fbm, ~0…0.875 — used for color/steam variation.
static float fbm3(float3 p) {
    float v = 0.0, amp = 0.5;
    for (int i = 0; i < 3; i++) {
        v += amp * vnoise3(p);
        p *= 2.03;
        amp *= 0.5;
    }
    return v;
}

// Demoscene-style fbm (after "Sailing Beyond"): heavily weighted first
// octave with frequency *tripling* per octave, ~0…0.33. Shaped with a power
// curve at the call site it makes terraced, cliff-like billows rather than
// soft lumps.
static float fbmSharp(float3 p) {
    float r = 0.0, w = 1.0, s = 1.0;
    for (int i = 0; i < 3; i++) {
        w *= 0.25;
        s *= 3.0;
        r += w * vnoise3(p * s);
    }
    return r;
}

// Where the tunnel's centerline sits at distance z: layered incommensurate
// sines, so the path winds forever without repeating. The amplitude is on
// the order of the bore radius — that is what makes curves actually occlude
// instead of just leaning.
static float2 tunnelCenter(float z, float bend) {
    return float2(sin(z * 0.31) + 0.6 * sin(z * 0.17 + 4.0),
                  cos(z * 0.23) + 0.6 * sin(z * 0.13 + 1.0)) * 0.55 * bend;
}

// Mirror-folded angle around the bore (0 = floor, 1 = ceiling): band 0 and
// band 63 never sit next to each other, so the spectrum wall has no seam.
// The +0.25 phase puts the fold's minimum at angle -π/2 (straight down), so
// the bass really is at the floor and the treble overhead as documented —
// +0.75 (the obvious other choice) flips the whole spectrum upside down.
static float tunnelFold(float angle) {
    return 1.0 - fabs(fract(angle / 6.28318 + 0.25) * 2.0 - 1.0);
}

// The signed-distance field: positive inside the air of the tunnel, zero at
// the wall. Everything audible deforms it — see the section comment.
static float tunnelMap(float3 pos, constant VizUniforms& u,
                       constant float* bands, constant float* wave) {
    float2 xy = pos.xy - tunnelCenter(pos.z, u.p[kTunnelBend]);
    float angle = atan2(xy.y, xy.x);
    float e = clamp(bandAt(bands, tunnelFold(angle)) * u.sensitivity, 0.0, 1.2);
    // spiral ridges spinning past: rate from the Twist slider, depth from
    // the low-mids
    float arms = sin(angle * 3.0 - pos.z * 0.4 + u.time * u.speed * (0.5 + 1.0 * u.p[kTunnelTwist]))
               * (0.05 + 0.25 * clamp(u.lowMid * u.sensitivity, 0.0, 1.0));
    // power-shaped noise carves terraced crags into the rock
    float crags = pow(fbmSharp(pos * 0.55) * 3.3, 1.3);
    // the bore's own slow, irregular breathing: a drifting noise field, so
    // caverns open and close instead of repeating like a sine would
    float cavern = vnoise3(float3(1.7, 2.9, pos.z * 0.06) + float3(0.0, u.time * 0.05, 0.0)) - 0.5;
    float r = 1.1
        + 0.5 * cavern
        + 0.35 * u.bass * u.sensitivity                     // bass blows the tunnel wide
        + u.p[kTunnelRipple] * (0.42 * crags - 0.30                       // crags (Ripple slider)
                  + 0.06 * waveAt(wave, fract(pos.z * 0.10)))
        + arms
        - 0.30 * e * e;                                     // loud bands bulge the wall inward
    // Floor the bore radius so a worst-case pile-up of carvings can never
    // close the tunnel over the camera (which rides the centerline).
    r = max(r, 0.30);
    return r - length(xy);
}

fragment float4 tunnelFragment(FSQuadOut in [[stage_in]],
                               constant VizUniforms& u [[buffer(0)]],
                               constant float* bands [[buffer(1)]],
                               constant float* wave [[buffer(2)]]) {
    float glow = u.p[kTunnelGlow];
    float pulse = u.p[kTunnelPulse];
    float fogAmt = u.p[kTunnelFog];

    // Square-space pixel coordinates (y half-height = 1).
    float2 suv = in.uv * 2.0 - 1.0;
    suv.x *= u.resolution.x / max(u.resolution.y, 1.0);

    // The camera rides the centerline, aimed at the centerline further on
    // (that look-ahead is what keeps the mouth centered while the far end
    // swings). The kick surges it forward; a slow continuous roll keeps the
    // flight alive.
    float camZ = u.time * u.speed * 2.2 + 0.4 * u.beat;
    float3 ro = float3(tunnelCenter(camZ, u.p[kTunnelBend]), camZ);
    float3 ta = float3(tunnelCenter(camZ + 2.0, u.p[kTunnelBend]), camZ + 2.0);
    float rollA = u.time * 0.1 + 0.6 * sin(u.time * 0.3);
    float3 fw = normalize(ta - ro);
    float3 right = normalize(cross(fw, float3(sin(rollA), cos(rollA), 0.0)));
    float3 up = cross(right, fw);
    float3 rd = normalize(suv.x * right + suv.y * up + 1.4 * fw);

    // Sphere-trace to the wall, counting steps: grazing rays rack up
    // iterations, and that count *is* the lighting — crevices, crags and
    // silhouettes glow with no normal computation at all (the demoscene
    // trick).
    float t = 0.0;
    float3 p = ro;
    float steps = 0.0;
    for (int i = 0; i < 60; i++) {
        float d = tunnelMap(p, u, bands, wave);
        if (d < 0.0025 || t > 26.0) break;
        t += max(d * 0.8, 0.004);
        p = ro + rd * t;
        steps += 1.0;
    }

    // Recover the wall's slice of the spectrum.
    float2 xy = p.xy - tunnelCenter(p.z, u.p[kTunnelBend]);
    float fold = tunnelFold(atan2(xy.y, xy.x));
    float e = clamp(bandAt(bands, fold) * u.sensitivity, 0.0, 1.5);

    float crevice = min(0.85, steps / 42.0) + 0.06;

    // Mineral coloring: the same noise family that carved the rock steers
    // the hue on top of the bass→treble floor-to-ceiling gradient, so
    // colored strata run through the walls.
    float3 wallColor = cosPalette(0.06 + fold * 0.45 + 1.1 * fbm3(p * 0.35)
                                  + u.centroid * 0.30, u.palette);
    float3 col = wallColor * (0.35 + 3.0 * e * e) * crevice * glow;

    // ribs streaming past with the high-mids
    float segF = fract(p.z * 0.9);
    float rib = smoothstep(0.10, 0.0, min(segF, 1.0 - segF));
    col += cosPalette(0.5 + fold * 0.3, u.palette) * rib * crevice
         * (0.08 + 1.0 * clamp(u.highMid * u.sensitivity, 0.0, 1.2)) * glow;

    // glitter veins answering hi-hats and air: soft pow-shaped noise spots
    // tinted by the palette, twinkling as they stream past (hard hash cells
    // here read as flat gray confetti — never again)
    float sp = vnoise3(p * 13.0 + float3(0.0, 0.0, u.time * 0.6));
    float glit = pow(max(sp - 0.72, 0.0) * 3.5, 3.0);
    col += cosPalette(0.85 + fold * 0.3 + u.centroid * 0.2, u.palette) * glit
         * (0.5 + 0.5 * sin(u.time * 12.0 + p.z * 3.0))
         * (1.4 * u.trebleBeat + 0.8 * u.air * u.sensitivity) * 2.0;

    // every kick throws a wall of light up the tunnel toward the camera
    // (beat 1 → 0 maps far → here) — the Pulse slider scales it
    float lightZ = camZ + 1.5 + u.beat * 10.0;
    float pulseGlow = exp(-fabs(p.z - lightZ) * 0.6) * u.beat * pulse;
    col += cosPalette(0.1 + u.centroid * 0.3, u.palette) * pulseGlow * (1.5 + 1.0 * u.bass);

    // distance dissolves into palette haze pulsing with the low end (Fog
    // slider) — the far end of the cave is never a picture, just glow
    float atten = 1.0 / (1.0 + t * t * 0.010 * fogAmt);
    float3 fogColor = cosPalette(0.6 + u.centroid * 0.25 + u.time * 0.01, u.palette)
                    * (0.06 + 0.45 * u.bass * u.sensitivity + 0.20 * u.flux);
    col = col * atten + fogColor * (1.0 - atten);

    // volumetric steam (after "Sailing Beyond"): march back from the wall
    // toward the camera stacking noise, cube it, and let the mids, the
    // presence band (vocals) and onsets pump its brightness
    float f = 0.0;
    float distC = t;
    for (int i = 0; i < 16; i++) {
        float3 sp = ro + rd * distC;
        f += vnoise3(sp * 0.9 + float3(0.0, 0.0, -u.time * 0.30)) * 0.045;
        distC -= max(t * 0.06, 0.25);
        if (distC < 0.4) break;
    }
    float3 steamColor = cosPalette(0.55 + u.centroid * 0.3 + u.time * 0.008, u.palette);
    col += steamColor * pow(fabs(f * 1.5), 3.0)
         * (0.35 + 1.6 * clamp(u.mid * u.sensitivity, 0.0, 1.0)
            + 1.0 * clamp(u.presence * u.sensitivity, 0.0, 1.2) + 0.8 * u.flux);

    // the whole scene breathes with the track's loudness (the demoscene
    // audio-exposure trick, driven by our smoothed RMS level)
    col *= (0.50 + 0.85 * u.level * u.sensitivity) * (1.0 + 0.20 * u.flux) * 1.6;

    // vignette, then vibrance: push saturation while still HDR, Reinhard
    // tone map (c/(1+c)) so the additive pile-up rolls smoothly into 0...1
    // instead of clipping at white, and finish with a gentle S-curve — the
    // deepened shadows and richer primaries keep the cave from going muddy
    col *= smoothstep(4.5, 0.8, dot(suv, suv));
    float luma = dot(col, float3(0.299, 0.587, 0.114));
    col = max(mix(float3(luma), col, 1.5), 0.0);
    col = col / (1.0 + col);
    col = col * col * (3.0 - 2.0 * col);
    return float4(col, 1.0);
}

// ---------------------------------------------------------------- Aurora
//
// A night-sky scene built in layers, back to front: gradient sky, a star
// field that flashes with the percussion, haze, ground fog, and up to eight
// aurora ribbons — one per instrument group, sub-bass at the bottom of the
// sky through air at the top, each with its own motion personality and each
// shaded along its length by the fine spectrum inside its own range.

// The aurora's option slots, in descriptor order.
constant int kAuroraRibbons = 0;
constant int kAuroraHeight = 1;
constant int kAuroraStars = 2;

// One layer of the aurora's star field: a jittered grid where ~10% of cells
// hold a star, each with its own size, tint, twinkle phase, and flash
// gates. The air band sets the ambient twinkle level; every hi-hat lights a
// different constellation and every kick a different (larger) one, so the
// sky visibly plays the drum kit.
static float3 auroraStarLayer(float2 sp, float scale, constant VizUniforms& u) {
    float2 g = sp * scale;
    float2 id = floor(g);
    float h1 = hash21(id);
    if (h1 < 0.90) { return float3(0.0); }
    float2 offs = float2(hash21(id + 7.1), hash21(id + 3.7)) - 0.5;
    float2 f = fract(g) - 0.5 - offs * 0.7;
    float d = length(f);
    float h2 = hash21(id + 11.3);
    float h3 = hash21(id + 17.9);
    float h4 = hash21(id + 23.7);
    float core = exp(-d * d * (150.0 - 90.0 * h2));
    // 4-point diffraction cross on the brightest few
    float sparkle = (exp(-fabs(f.x) * 42.0) * exp(-fabs(f.y) * 8.0)
                   + exp(-fabs(f.y) * 42.0) * exp(-fabs(f.x) * 8.0))
                  * max(h1 - 0.975, 0.0) * 40.0;
    float twinkle = 0.45 + 0.55 * sin(u.time * (2.0 + 4.0 * h3) + h3 * 40.0);
    // two independent, periodically reshuffled gates: each hi-hat lights a
    // different constellation, each kick a different (larger) one
    float gateHat = step(0.55, fract(h4 + floor(u.time * 1.5) * 0.618));
    float gateKick = step(0.45, fract(h4 * 3.7 + floor(u.time * 2.0) * 0.618));
    float amp = (0.30 + 0.70 * twinkle) * (0.30 + 0.70 * clamp(u.air * u.sensitivity, 0.0, 1.0))
              + gateHat * u.trebleBeat * 1.3
              + gateKick * u.beat * 1.2;
    float3 tint = mix(float3(1.0), cosPalette(h2, u.palette), 0.35);
    return tint * (core + sparkle) * amp * (h1 - 0.90) * 10.0;
}

fragment float4 auroraFragment(FSQuadOut in [[stage_in]],
                               constant VizUniforms& u [[buffer(0)]],
                               constant float* bands [[buffer(1)]],
                               constant float* wave [[buffer(2)]]) {
    float2 uv = in.uv;
    float aspect = u.resolution.x / max(u.resolution.y, 1.0);
    float2 suv = float2(uv.x * aspect, uv.y);
    float starsAmt = u.p[kAuroraStars];

    // Night-sky gradient, tinted faintly by the palette and the spectral
    // centroid so the sky's mood follows the music's brightness.
    float3 col = mix(float3(0.008, 0.010, 0.026), float3(0.016, 0.026, 0.050), uv.y);
    col += cosPalette(0.62 + u.centroid * 0.3, u.palette) * 0.012;

    // the star field (see auroraStarLayer): three depths of sky
    float3 stars = auroraStarLayer(suv, 40.0, u)
                 + auroraStarLayer(suv + 5.3, 75.0, u) * 0.6
                 + auroraStarLayer(suv + 9.1, 140.0, u) * 0.35;
    col += stars * starsAmt * smoothstep(0.16, 0.50, uv.y);

    // drifting haze that brightens with the low end, tinted by brightness
    float haze = fbm(uv * 3.0 + float2(u.time * 0.05 * u.speed, 0.0));
    col += cosPalette(0.6 + u.centroid * 0.3 + u.time * 0.01, u.palette) * haze
         * (0.03 + 0.10 * u.bass * u.sensitivity);

    // ground fog breathing with the sub-bass
    float fog = fbm(float2(uv.x * 4.0 + u.time * 0.08 * u.speed, uv.y * 9.0));
    col += cosPalette(0.05, u.palette) * fog * smoothstep(0.30, 0.0, uv.y)
         * (0.04 + 0.30 * u.subBass * u.sensitivity);

    int layers = clamp(int(u.p[kAuroraRibbons] + 0.5), 2, 8);
    float height = u.p[kAuroraHeight];

    // One ribbon per instrument group, low to high: sub-bass at the bottom
    // of the sky through air at the top. Each has its own motion
    // personality — lows are fat and slow and jump on the kick, mids carry
    // the waveform (melody and vocals) and answer onsets, highs are thin
    // and fast and shiver on hi-hats — and each is shaded along its length
    // by the fine spectrum *inside* its own frequency range, so every
    // ribbon is a small equalizer for its register.
    float comps[8] = {u.subBass, u.bass, u.lowMid, u.mid,
                      u.highMid, u.presence, u.treble, u.air};
    for (int i = 0; i < 8; i++) {
        if (i >= layers) break;
        float fi = float(i) / float(max(layers - 1, 1));
        int cIdx = int(fi * 7.0 + 0.5);
        float reg = float(cIdx) / 7.0;
        float compE = clamp(comps[cIdx] * u.sensitivity, 0.0, 1.3);
        // the fine spectrum inside this register, spread across the screen
        float localE = clamp(bandAt(bands, (float(cIdx) + clamp(uv.x, 0.0, 1.0)) / 8.0)
                           * u.sensitivity, 0.0, 1.3);
        // transient personality: lows jump on the kick, mids on onsets,
        // highs shiver on hi-hat transients
        float transient = u.beat * (1.0 - smoothstep(0.15, 0.45, reg))
                        + u.flux * exp(-pow((reg - 0.5) * 3.5, 2.0))
                        + u.trebleBeat * smoothstep(0.55, 0.85, reg);
        // mids carry the waveform; lows and highs mostly ignore it
        float wWeight = exp(-pow((reg - 0.5) * 2.4, 2.0));
        float w = waveAt(wave, fract(uv.x + fi * 0.13));
        // low ribbons undulate slowly and widely, high ribbons shiver fast
        float sway = (0.065 * (1.0 - reg) + 0.018)
                   * sin(uv.x * (4.0 + reg * 14.0)
                         + u.time * u.speed * (0.4 + 1.6 * reg) * (0.6 + fi * 0.8));
        float ripple = 0.014 * reg
                     * sin(uv.x * (30.0 + 60.0 * reg) + u.time * u.speed * (2.0 + 3.0 * reg))
                     * clamp(u.highMid * u.sensitivity, 0.0, 1.2);
        float yC = 0.5
                 + (fi - 0.5) * 0.58
                 + w * height * wWeight * (0.5 + 0.8 * compE)
                 + sway + ripple
                 + 0.04 * transient * (1.0 - 0.5 * reg);
        // thickness: fat lows, thin highs, detailed by the local spectrum,
        // puffed by this register's transients
        float thickness = (0.004 + 0.030 * compE) * (1.6 - 1.1 * reg)
                        * (0.6 + 0.9 * localE) * (1.0 + 0.5 * transient);
        // t/(|dy|+t) is a soft glow profile: 1 on the center line, falling
        // off hyperbolically; the pow sharpens its core.
        float glowR = thickness / (fabs(uv.y - yC) + thickness);
        glowR = pow(glowR, 1.6);
        // vertical curtain rays driven by the presence band
        float rays = 0.85 + 0.30 * sin(uv.x * (90.0 + fi * 20.0) + u.time * u.speed * (1.5 + fi))
                   * clamp(u.presence * u.sensitivity * 1.5, 0.0, 1.0);
        col += cosPalette(fi * 0.85 + u.centroid * 0.2 + u.time * 0.015, u.palette)
             * glowR * rays * (0.10 + 0.85 * compE + 0.30 * localE) * (1.0 + 0.45 * transient);
    }

    // beat lift + onset shimmer
    col *= 1.0 + 0.18 * u.beat + 0.10 * u.flux;

    // vibrance, Reinhard tone mapping, and a gentle S-curve — the same
    // finishing chain as the tunnel, so the ribbons saturate instead of
    // washing out
    float luma = dot(col, float3(0.299, 0.587, 0.114));
    col = max(mix(float3(luma), col, 1.35), 0.0);
    col = col / (1.0 + col);
    col = col * col * (3.0 - 2.0 * col);
    return float4(col, 1.0);
}

// ---------------------------------------------------------------- Nebula
//
// The compute visualizer. Up to 131,072 particles live in device-private
// memory and are advanced entirely on the GPU; the CPU encodes a dispatch and
// otherwise never touches them (see NebulaVisualizer.swift and
// ParticleSystem.swift for the buffers, and docs/rendering.md for why). Four
// stages per frame:
//
//   1. nebulaStep                one thread per particle: forces, integration,
//                                and the particle's own size and color
//   2. nebulaBackgroundFragment  the smoky sky, into a float16 HDR target
//   3. nebulaSpriteVertex/Fragment  one additively blended quad per particle,
//                                stretched along its own velocity
//   4. nebulaTonemapFragment     bloom off the HDR mip chain, then display
//
// The simulation is *force-based*, not kinematic. The three bodies (bass core,
// mid disc, treble halo) define a target position for every particle, and the
// particle is pulled toward it by a spring while turbulence, comet impulses
// and the kick shockwave push it off — so it overshoots, lags, and streams,
// instead of tracking a formula exactly. That difference is the whole reason
// to move to the GPU: the shapes stay legible while the motion between them
// becomes weather.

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

// Which body a band belongs to: 0 = bass core (bands 0–11), 1 = mid disc
// (12–46), 2 = treble halo (47–63).
static int nebulaBody(int band) {
    return band < 12 ? 0 : (band >= 47 ? 2 : 1);
}

// One particle's simulation state, 96 bytes, living in device-private memory
// for the whole life of the visualizer. `posSize` and `color` are outputs the
// vertex shader reads; the rest is state only the kernels care about.
// Mirrored by NebulaVisualizer.GPUParticle — not because the CPU reads one
// (it never does), but so the Swift side derives the buffer stride from a
// layout instead of a hand-written byte count.
struct NebulaParticle {
    float4 posSize;    // xyz world position, w sprite size
    float4 color;      // rgb, w intensity
    float4 velHeat;    // xyz velocity, w heat (0…1, decays)
    float4 dirSpin;    // xyz orbit direction (unit), w spin rate
    float4 axisBand;   // xyz orbit axis, w band index 0…63
    float4 traits;     // x phase, y radius bias, z per-particle seed, w spare
};

static_assert(sizeof(NebulaParticle) == 96,
              "NebulaParticle must stay byte-identical to NebulaVisualizer.GPUParticle");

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
// This used to be mirrored in Swift (`NebulaVisualizer.orbCenter`) because the
// CPU placed the particles; now the kernel and this shader both call it and
// the mirror is gone, along with the risk of the two drifting apart.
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
    float2 clip = pos.xy * persp * 1.6;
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

// Seeds one particle. Runs once over the whole buffer (both halves of the
// ping-pong), so raising Density later switches on slots that already hold a
// plausible particle.
kernel void nebulaSeed(device NebulaParticle* out [[buffer(1)]],
                       constant VizUniforms& u [[buffer(2)]],
                       uint gid [[thread_position_in_grid]]) {
    float fi = float(gid);
    float h1 = hash31(float3(fi, 1.7, 9.2));
    float h2 = hash31(float3(fi, 5.1, 2.3));
    float h3 = hash31(float3(fi, 8.9, 4.4));
    float h4 = hash31(float3(fi, 3.3, 7.7));
    float h5 = hash31(float3(fi, 6.6, 1.1));
    float h6 = hash31(float3(fi, 2.2, 5.5));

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
    p.posSize = float4(dir * radius, 0.0);
    p.color = float4(0.0);
    p.velHeat = float4(0.0);
    p.dirSpin = float4(dir, mix(0.15, 0.9, h5) * (h6 < 0.5 ? -1.0 : 1.0));
    // Bands are dealt round-robin by index, so *any* prefix of the buffer
    // still covers the whole spectrum evenly — which is what makes the
    // Density control safe to move at will.
    p.axisBand = float4(axis, float(gid % 64u));
    p.traits = float4(h3 * 6.28318, mix(0.7, 1.35, h6), h2, 0.0);
    out[gid] = p;
}

// Advances one particle. This is the whole simulation; there is no CPU side.
kernel void nebulaStep(const device NebulaParticle* inState [[buffer(0)]],
                       device NebulaParticle* out [[buffer(1)]],
                       constant VizUniforms& u [[buffer(2)]],
                       constant float* bands [[buffer(3)]],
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

    float3 pos = p.posSize.xyz;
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
    // scroll rate set by the treble. This is what a CPU loop could never
    // afford and what makes the cloud look alive between hits.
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
    // same construction the background's ring uses, so for the first time the
    // particles and the background ride literally the same wave.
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
    // Sprites shrink as the count rises: 130k particles should read as fine
    // dust and 10k as distinct motes, and the fill-rate cost of the additive
    // quads stays roughly constant across the range either way. These numbers
    // are a good deal smaller than the CPU simulation's — at twenty times the
    // count, its sprite sizes turn the cloud into overlapping blobs.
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

    p.posSize = float4(pos, size);
    p.color = float4(col, alpha);
    p.velHeat = float4(vel, heat);
    p.dirSpin = float4(dir, p.dirSpin.w);
    out[gid] = p;
}

fragment float4 nebulaBackgroundFragment(FSQuadOut in [[stage_in]],
                                         constant VizUniforms& u [[buffer(0)]],
                                         constant float* bands [[buffer(1)]],
                                         constant float* wave [[buffer(2)]]) {
    float2 uv = in.uv * 2.0 - 1.0;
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

    // deep-space stars, twinkling harder as the air band opens up
    float stars = starLayer(uv, 40.0, u.time, 2.0) + starLayer(uv + 11.3, 80.0, u.time, 4.0) * 0.5;
    col += stars * (0.20 + 0.80 * clamp(u.air * u.sensitivity, 0.0, 1.0));

    // slow smoky nebula, breathing with the bass and lifting on any onset
    // (two fbm fields multiplied and drifting in different directions gives
    // the billowing look)
    float smoke = fbm(uv * 1.6 + float2(u.time * 0.03 * u.speed, -u.time * 0.02 * u.speed));
    smoke *= fbm(uv * 3.1 - float2(0.0, u.time * 0.04 * u.speed));
    col += cosPalette(0.15 + u.centroid * 0.3 + u.time * 0.008, u.palette) * smoke
         * (0.05 + 0.22 * u.bass * u.sensitivity + 0.08 * u.flux);

    // A second cloud half a palette away from the first, riding the high-mids
    // and drifting the other way. One hue is a tinted fog; two interleaved
    // hues is a nebula — this is the cheapest big win in the whole frame.
    float veil = fbm(rot2(uv, 2.1) * 2.4 - float2(u.time * 0.017 * u.speed, u.time * 0.011 * u.speed));
    col += cosPalette(0.65 + u.centroid * 0.3 + u.time * 0.008, u.palette) * veil * veil
         * (0.04 + 0.20 * clamp(u.highMid * u.sensitivity, 0.0, 1.2) + 0.07 * u.flux);

    // counter-drifting wisp layer riding the low-mids
    float wisp = fbm(rot2(uv, 0.7) * 2.2 + float2(-u.time * 0.025 * u.speed, u.time * 0.018 * u.speed));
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

    // The disc's dust lane: a dark band lying in the disc's own plane, like
    // the obscuring dust in an edge-on galaxy. It *removes* light instead of
    // adding it, which is what gives the particle field somewhere to be dense
    // — and it tracks the disc's tilt for free, because its direction is the
    // projected galactic axis rather than a fixed screen angle.
    float2 discC = orbC[1];
    float2 tilt = nebulaProject(nebulaOrbCenter(1, u) + nebulaGalacticAxis(u) * 0.6, u).xy - discC;
    float2 across = length(tilt) > 1e-4 ? normalize(tilt) : float2(0.0, 1.0);
    float2 rel = uv - discC;
    float lane = dot(rel, across);
    float along = length(rel - across * lane);
    col *= 1.0 - 0.45 * exp(-lane * lane * 30.0) * smoothstep(1.7, 0.15, along)
         * (0.35 + 0.65 * halos);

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

    // oscilloscope halo: the live waveform wrapped in a ring around the
    // cloud, mirrored left/right so the wrap point has no seam; overall
    // loudness fades it in.
    float theta = atan2(uv.y, uv.x) / 6.28318 + 0.5;
    float w = waveAt(wave, 1.0 - fabs(theta * 2.0 - 1.0));
    float scopeR = 0.85 + 0.30 * w * u.sensitivity;
    float scope = smoothstep(0.030, 0.0, fabs(r - scopeR));
    col += cosPalette(0.35 + u.centroid * 0.4, u.palette) * scope * (0.04 + 0.35 * u.level);

    col *= smoothstep(2.0, 0.5, r);
    return float4(col, 1.0);
}

struct NebulaSpriteOut {
    float4 position [[position]];
    /// -1…1 across the sprite in its own (possibly stretched) frame, so the
    /// fragment shader can shade a round profile whatever shape the quad is.
    float2 local;
    float4 color;
};

// One instanced quad per particle: four vertices, corners generated from the
// vertex index, no vertex buffer beyond the simulation state itself.
//
// The quad exists so the sprite can be *oriented*. A Metal point sprite is
// always an axis-aligned square with a device-dependent size ceiling (90 px
// here, and reachable), which rules out the streaking below.
vertex NebulaSpriteOut nebulaSpriteVertex(uint vid [[vertex_id]],
                                          uint iid [[instance_id]],
                                          const device NebulaParticle* particles [[buffer(0)]],
                                          constant VizUniforms& u [[buffer(1)]]) {
    NebulaParticle p = particles[iid];
    float3 proj = nebulaProject(p.posSize.xyz, u);
    // Where this particle was a moment ago, through the same camera. The
    // difference is its direction of travel *on screen*, which is what the
    // sprite stretches along — projecting the offset rather than rotating the
    // velocity by hand keeps the streak correct through the perspective divide
    // and the camera roll for free.
    float3 back = nebulaProject(p.posSize.xyz - p.velHeat.xyz * 0.035, u);
    float2 travel = proj.xy - back.xy;

    // Half-extent in square-space units (y half-height 1). Floored at about a
    // pixel so distant dust doesn't flicker in and out between frames, and
    // capped so a single near particle can't cost a full-screen fill.
    //
    // The perspective factor is *itself* clamped before it scales the sprite:
    // it reaches 4 for a particle that swings right up to the camera, against
    // ~0.3 for one out in the cloud, and letting that through unchecked turns
    // every close pass into a solid disc over a third of the frame.
    float persp = proj.z;
    float halfSize = clamp(
        p.posSize.w * min(persp, 1.0) * 0.012, 1.2 / max(u.resolution.y, 1.0), 0.11);

    float travelLen = length(travel);
    float2 along = travelLen > 1e-6 ? travel / travelLen : float2(1.0, 0.0);
    float2 across = float2(-along.y, along.x);
    // Trails: stretch the sprite along its own motion, which is what a camera
    // does with a moving light in a long exposure. Capped at 8× so a comet
    // stays a streak rather than a line across the frame.
    float stretch = 1.0 + min(travelLen / halfSize, 16.0) * 0.45 * u.p[kNebulaTrails];

    float2 corner = float2((vid & 1u) != 0u ? 1.0 : -1.0, (vid & 2u) != 0u ? 1.0 : -1.0);
    float2 clip = proj.xy + along * (corner.x * halfSize * stretch) + across * (corner.y * halfSize);
    clip.x *= u.resolution.y / max(u.resolution.x, 1.0);

    NebulaSpriteOut out;
    out.position = float4(clip, 0.0, 1.0);
    out.local = corner;
    out.color = p.color;
    // A streak spreads the same light over more pixels rather than adding
    // light, so its intensity comes down with the square root of its length.
    out.color.a /= sqrt(stretch);
    // Atmospheric perspective: the perspective factor stands in for how near
    // the particle is, so near ones run warm and bright, far ones cool and dim
    // — the cue that makes an additive cloud read as a volume with a front and
    // a back instead of a flat spray. Kept deliberately gentle: push the far
    // tint any bluer and the whole back half of the cloud goes one color,
    // throwing away the band-by-band hue the kernel just computed.
    float near = clamp((persp - 0.20) * 3.4, 0.0, 1.0);
    out.color.rgb *= mix(float3(0.74, 0.82, 1.02), float3(1.08, 1.00, 0.92), near);
    // …and then defocus takes over. A sprite this close is spreading a fixed
    // amount of light over a much larger area, so it has to dim as it grows,
    // the same argument as the streak above. Together these two make a close
    // pass read as a soft out-of-focus bokeh ball rather than a spotlight.
    out.color.a *= (0.40 + 0.60 * near) * min(1.0, 0.45 / max(persp, 0.02));
    return out;
}

// Shades one particle's quad. Rendered with additive blending, so overlaps
// brighten like real light.
fragment float4 nebulaSpriteFragment(NebulaSpriteOut in [[stage_in]]) {
    float d = length(in.local);
    // Two lobes rather than one Gaussian: a tight core inside a wide halo is
    // what an out-of-focus point of light actually looks like, and it is what
    // makes a hundred thousand of these read as stars rather than cotton wool.
    float halo = exp(-d * d * 3.2);
    float core = exp(-d * d * 14.0);
    float a = (halo * 0.55 + core * 0.90) * smoothstep(1.15, 0.55, d);
    return float4(in.color.rgb * a * in.color.a, a * in.color.a);
}

// Bloom, in three cheap steps: the scene's mip chain (generated by a blit) is
// the downsample, this pass blurs a coarse level of it *in that coarse level's
// own space* into a small target, and the tonemap samples that target
// bilinearly.
//
// The blur is the whole point, and it is the part the first version of this
// skipped. Sampling a coarse mip and stretching it back to full screen shows
// the mip's own bilinear tent: 128-pixel blocks, hard diagonal seams, and — if
// you try to hide them with a few offset taps — the taps themselves, as visible
// crosses around every bright particle. Blurring in coarse space removes the
// texel-to-texel contrast that makes any of that visible, and a smooth image
// stays smooth at any magnification. 25 taps of a 40×25 mip is nothing.
fragment float4 nebulaBloomFragment(FSQuadOut in [[stage_in]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    texture2d<float> src [[texture(0)]]) {
    constexpr sampler s(mag_filter::linear, min_filter::linear, mip_filter::linear);
    // Same top-down flip as the tonemap below, so this target lines up with
    // the scene it blurs.
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    const float lod = 4.0;
    float2 step = exp2(lod) / max(u.resolution, float2(1.0));
    // 5×5 separable Gaussian, σ ≈ 1.2 texels of this level — about 20 pixels
    // of the full-resolution frame per texel, so a glow spanning ~100.
    const float weights[5] = {0.0637, 0.1806, 0.2557, 0.1806, 0.0637};
    float3 sum = float3(0.0);
    for (int y = 0; y < 5; y++) {
        for (int x = 0; x < 5; x++) {
            float2 offset = float2(float(x - 2), float(y - 2)) * step;
            sum += src.sample(s, uv + offset, level(lod)).rgb * (weights[x] * weights[y]);
        }
    }
    // Only the highlights bloom; without the floor the whole frame hazes over.
    return float4(max(sum - 0.08, 0.0), 1.0);
}

// Final pass: the background and the additive particles have been rendered
// into a float16 HDR texture, and this maps it to the display — add the bloom,
// then exposure, vibrance, Reinhard, S-curve.
fragment float4 nebulaTonemapFragment(FSQuadOut in [[stage_in]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      texture2d<float> src [[texture(0)]],
                                      texture2d<float> bloom [[texture(1)]]) {
    constexpr sampler s(mag_filter::linear, min_filter::linear);
    // texture rows run top-down while uv runs bottom-up, hence the flip
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float3 col = src.sample(s, uv).rgb;
    col += bloom.sample(s, uv).rgb * 0.85 * u.p[kNebulaGlow];

    // Exposure lift and vibrance while still HDR, Reinhard tone mapping, then
    // a gentle S-curve. Additive pile-ups roll into bloom-like highlights
    // instead of clipping hard at white.
    col *= 1.15;
    float luma = dot(col, float3(0.299, 0.587, 0.114));
    col = max(mix(float3(luma), col, 1.30), 0.0);
    col = col / (1.0 + col);
    col = col * col * (3.0 - 2.0 * col);
    // The whole scene rises out of black on a visualizer switch rather than
    // popping in mid-motion (see VizUniforms.intro).
    col *= smoothstep(0.0, 1.0, u.intro);
    return float4(col, 1.0);
}

// ---------------------------------------------------------------- Bars
//
// A mixing console seen from the producer's chair, drawn entirely with
// signed-distance fields in one fullscreen pass. The meter bridge stands
// vertically at the back (LED spectrum wall, two analog VU meters, a
// phosphor scope) and the desk surface recedes in perspective in front of
// it (one channel strip per slice of the spectrum: moving fader, EQ knob
// with an LED collar, channel lamp).
//
// Two conventions make the rest of this section readable:
//
//  * **Everything is measured in screen-height units.** `uv` is 0…1 on both
//    axes, so a y distance is already in height units and an x distance
//    becomes one by multiplying by the aspect ratio. Sizes written here are
//    therefore literally "fraction of the window's height", and one pixel is
//    `aa` — which is all the anti-aliasing any of these edges needs.
//  * **No audio is read directly.** Every value comes from `st`, the state
//    buffer that BarsVisualizer's CPU simulation fills each frame (column
//    ballistics, peak-hold caps, fader positions, needle angles). Meters are
//    defined by their time constants, and time constants need memory between
//    frames, which a fragment shader does not have.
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

// Coverage of an SDF shape: 1 inside, 0 outside, `aa` of soft edge. Every
// edge in this section goes through here, which is why nothing crawls.
static float aaFill(float d, float aa) {
    return smoothstep(aa, -aa, d);
}

// Linearly interpolated waveform sample. `waveAt` snaps to whole samples,
// which is invisible in a ribbon but turns the scope's thin trace into a
// staircase of disconnected dots.
static float waveLerp(constant float* wave, float x) {
    float f = clamp(x, 0.0, 0.9999) * 255.0;
    int i = int(f);
    return mix(wave[i], wave[min(i + 1, 255)], fract(f));
}

// Brushed-aluminium panel: anisotropic grain (fine across, stretched along),
// plus a broad specular sweep standing in for a lamp somewhere in the room.
static float3 barsPanel(float2 uv, constant VizUniforms& u) {
    float brush = 0.65 * vnoise(float2(uv.x * 6.0, uv.y * 520.0))
                + 0.35 * vnoise(float2(uv.x * 17.0, uv.y * 1900.0));
    float3 col = float3(0.052, 0.055, 0.064) * (0.55 + 0.9 * brush);
    float lx = 0.5 + 0.42 * sin(u.time * 0.05 * u.speed);
    col += float3(0.030, 0.032, 0.040) * exp(-pow((uv.x - lx) * 1.6, 2.0))
         * (0.35 + 0.65 * uv.y);
    return col;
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

// One pixel of the LED ladder.
//   wx, wy  position on the wall: 0…1 across the columns, 0…1 up the ladder
//           (the reflection passes a mirrored wy, hence no upper clamp here)
//   ww, wh  the ladder's size in screen-height units, so a lens keeps its
//           shape whatever the window aspect is
static float3 barsWall(float wx, float wy, float ww, float wh,
                       int cols, int segs, float glow, float peakAmt,
                       constant float* st, constant VizUniforms& u, float aa) {
    float3 col = float3(0.0);
    if (wx < 0.0 || wx > 1.0 || wy < 0.0 || wy > 1.0) { return col; }

    float cf = wx * float(cols);
    int ci = clamp(int(cf), 0, cols - 1);
    float h = st[kBarsHeights + ci];
    float pk = st[kBarsPeaks + ci];
    float colFrac = (float(ci) + 0.5) / float(cols);

    float cw = ww / float(cols);
    float qx = (fract(cf) - 0.5) * cw;
    float halfW = cw * 0.38;
    float yh = wy * wh;      // height above the base, in screen-height units

    // Two ways to draw a column. Segmented is the LED ladder; "0 segments"
    // is one continuous bar, and it needs its own path rather than a ladder
    // of very fine segments — once a segment is thinner than the pixel that
    // anti-aliases it, the boundaries come back as banding.
    float2 q, b;      // this pixel's position within the drawn shape
    float unlitD;     // the dark lens/tube that is visible even when off
    float lit, sc, capT;
    if (segs >= 2) {
        float ch = wh / float(segs);
        float sf = wy * float(segs);
        float si = floor(sf);
        lit = clamp(h * float(segs) - si, 0.0, 1.0);
        sc = (si + 0.5) / float(segs);
        q = float2(qx, (fract(sf) - 0.5) * ch);
        b = float2(halfW, ch * 0.35);
        unlitD = sdRoundBox(q, b, 0.34 * min(b.x, b.y));
        capT = max(0.55 / float(segs), 0.006);
    } else {
        lit = 1.0;                    // coverage comes from the bar's own edge
        sc = wy;
        b = float2(halfW, max(h * wh * 0.5, 1e-5));
        q = float2(qx, yh - h * wh * 0.5);
        unlitD = sdRoundBox(float2(qx, yh - wh * 0.5), float2(halfW, wh * 0.5), halfW * 0.35);
        capT = 0.006;
    }
    float d = sdRoundBox(q, b, 0.34 * min(b.x, b.y));
    float face = aaFill(d, aa);

    // The hue ladder climbs the bar rather than running across the wall: a
    // meter is read vertically, and 0.66 → 1.0 of the cosine palette happens
    // to be exactly the green → amber → red of hardware in the default
    // palette, while every other palette gets its own cool-to-hot run. The
    // top of the scale is pushed red in *all* of them — the "over" cue is
    // universal enough on real gear to be worth breaking palette purity for.
    float3 hue = cosPalette(0.56 + 0.46 * sc + 0.05 * colFrac + 0.06 * u.centroid, u.palette);
    float3 c = mix(hue, float3(1.0, 0.13, 0.04), smoothstep(0.76, 1.0, sc) * 0.7);
    // Saturate and ramp: a lit LED is driven hard enough to wash toward white
    // through the exposure curve, so the ladder needs more colour than the
    // palette's raw value to survive the trip.
    c = max(mix(float3(dot(c, float3(0.299, 0.587, 0.114))), c, 1.4), 0.0);
    c *= 0.85 + 0.30 * sc;

    // unlit lens: dark smoked plastic that still shows the whole ladder
    float tube = aaFill(unlitD, aa);
    col += mix(c, float3(0.5), 0.65) * tube * 0.030;
    col += c * face * (0.35 + 1.6 * lit) * lit;           // the lit face
    col += c * exp(-max(d, 0.0) * (34.0 / max(glow, 0.25))) * lit * 0.55 * glow;
    // moulded highlight across the top of a lit lens
    col += mix(float3(1.0), c, 0.45) * face * lit * 0.20
         * smoothstep(-b.y, b.y, q.y) * smoothstep(b.x, 0.25 * b.x, fabs(q.x));

    // Peak-hold cap: one LED hanging at the loudest recent value, its core
    // driven white. `wy` and `pk` are both normalised, so `capT` is too — a
    // little over half a segment, which snaps it to the lens grid.
    // (`tube`, not `face`: the cap floats above the bar top, where the lit
    // face has no coverage at all in continuous mode.)
    float cap = smoothstep(capT, capT * 0.3, fabs(wy - pk)) * step(0.02, pk)
              * clamp(peakAmt, 0.0, 1.0);
    col += mix(c, float3(1.0), 0.30) * cap
         * (tube * 0.95 + exp(-max(unlitD, 0.0) * 50.0) * (1.0 - tube) * 0.5 * glow);
    return col;
}

// One lamp-lit analog VU meter, centred on `p` with ext-extents `ext`.
// `value` 0…1 sweeps the needle across the arc; `lamp` pulses the backlight.
static float3 barsVU(float3 col, float2 p, float2 ext, float value,
                     float lamp, float glow, float aa, constant VizUniforms& u) {
    if (fabs(p.x) > ext.x + 0.05 || fabs(p.y) > ext.y + 0.05) { return col; }

    float bezelD = sdRoundBox(p, ext, min(ext.x, ext.y) * 0.22);
    float faceD = sdRoundBox(p, ext - 0.011, min(ext.x, ext.y) * 0.14);
    float bezel = aaFill(bezelD, aa);
    float faceM = aaFill(faceD, aa);
    float up = smoothstep(-ext.y, ext.y, p.y);

    // machined frame with a top-lit bevel
    col = mix(col, float3(0.075, 0.078, 0.088) * (0.5 + 1.0 * up), bezel);
    col += float3(0.10, 0.105, 0.115) * smoothstep(0.0022, 0.0, fabs(bezelD)) * (0.25 + 0.9 * up);

    // The face is cream card lit by a warm lamp behind the glass. The lamp
    // takes a little of the palette so the meter belongs to the scene, but
    // half-desaturated first — at full strength the palette can land on a
    // saturated hue and the meter stops reading as a lamp-lit card at all.
    float3 tint = cosPalette(0.10 + 0.30 * u.centroid, u.palette);
    tint = mix(float3(dot(tint, float3(0.299, 0.587, 0.114))), tint, 0.5);
    float3 lampCol = mix(float3(1.0, 0.84, 0.60), tint, 0.30);
    float3 face = float3(1.05, 1.00, 0.86) * (0.55 + 0.80 * smoothstep(-ext.y * 1.5, ext.y, p.y));
    face *= mix(float3(1.0), lampCol, 0.60) * (0.80 + 0.50 * lamp);
    col = mix(col, face, faceM);

    // Scale arc, struck from a pivot below the face like the real movement.
    float2 pivot = float2(0.0, -ext.y * 1.30);
    float2 rp = p - pivot;
    float rr = length(rp);
    float ang = atan2(rp.x, rp.y);
    float R = ext.y * 1.95;
    float aMax = 0.52;
    float inArc = step(fabs(ang), aMax) * faceM;
    col = mix(col, float3(0.10, 0.09, 0.08),
              smoothstep(0.0030, 0.0, fabs(rr - R)) * inArc * 0.95);
    // the red zone above 0 VU
    col = mix(col, float3(0.80, 0.10, 0.07),
              step(0.16, ang) * inArc * smoothstep(0.0042, 0.0, fabs(rr - R * 1.015)));
    // graduations, every other one long
    float tf = (ang + aMax) / (2.0 * aMax) * 10.0;
    float ti = round(tf);
    float tickLen = mix(0.055, 0.105, step(fract(ti * 0.5), 0.25)) * R;
    float tick = smoothstep(0.0016, 0.0, fabs(tf - ti) * (2.0 * aMax / 10.0) * rr)
               * step(rr, R) * step(R - tickLen, rr) * inArc;
    col = mix(col, float3(0.08, 0.075, 0.07), tick);
    // the bold 0 VU mark where the red zone begins
    col = mix(col, float3(0.06, 0.055, 0.05),
              smoothstep(0.0030, 0.0, fabs(ang - 0.16) * rr)
              * step(R * 0.83, rr) * step(rr, R) * inArc);

    // The needle, with its shadow cast on the card just below it.
    float na = mix(-aMax * 0.97, aMax * 0.97, clamp(value, 0.0, 1.0));
    float2 dir = float2(sin(na), cos(na));
    float w = 0.0022 - 0.0012 * clamp(dot(rp, dir) / R, 0.0, 1.0);
    col = mix(col, col * 0.62,
              aaFill(sdSegment(rp - float2(0.0018, -0.0018), dir * R * 0.20, dir * R) - w, aa * 2.0)
              * faceM * 0.55);
    col = mix(col, float3(0.06, 0.05, 0.045),
              aaFill(sdSegment(rp, dir * R * 0.20, dir * R * 1.005) - w, aa) * faceM);
    col = mix(col, float3(0.13, 0.12, 0.11), aaFill(rr - ext.y * 0.09, aa) * faceM);

    // glass: one diagonal reflection band, then a soft edge vignette
    col += float3(0.85, 0.90, 1.0) * faceM
         * exp(-pow((p.x * 0.7 + p.y * 1.5 - ext.y * 0.35) * 6.0, 2.0)) * 0.07;
    col *= 1.0 - 0.22 * faceM * smoothstep(0.45, 1.0, length(p / ext));
    // the lamp spilling out onto the panel around the bezel
    col += lampCol * exp(-max(bezelD, 0.0) * 26.0) * (0.03 + 0.05 * lamp) * glow;
    return col;
}

// The phosphor scope between the meters: the live waveform on a curved CRT.
static float3 barsScope(float3 col, float2 p, float2 ext, float glow, float aa,
                        constant float* wave, constant VizUniforms& u) {
    if (fabs(p.x) > ext.x + 0.04 || fabs(p.y) > ext.y + 0.04) { return col; }

    float bezelD = sdRoundBox(p, ext, 0.012);
    float faceD = sdRoundBox(p, ext - 0.009, 0.010);
    float bezel = aaFill(bezelD, aa);
    float faceM = aaFill(faceD, aa);
    col = mix(col, float3(0.060, 0.063, 0.072) * (0.5 + 1.0 * smoothstep(-ext.y, ext.y, p.y)), bezel);
    col += float3(0.09) * smoothstep(0.0022, 0.0, fabs(bezelD));

    // Barrel distortion, so the tube reads as glass rather than a flat rect.
    float2 q = p / (ext - 0.009);
    q *= 1.0 + 0.055 * dot(q, q);
    if (max(fabs(q.x), fabs(q.y)) > 1.0) { return col; }
    float3 screen = float3(0.012, 0.020, 0.017) * (1.0 - 0.45 * dot(q, q));

    // graticule
    float2 g = q * float2(6.0, 3.0);
    float2 gd = fabs(g - round(g)) / float2(6.0, 3.0);
    screen += float3(0.06, 0.10, 0.08) * smoothstep(0.006, 0.0, min(gd.x, gd.y));

    // The trace: nearest distance to a few samples either side, so steep
    // slopes stay a connected line instead of breaking into dots.
    float gain = 0.72 * clamp(u.sensitivity, 0.2, 2.0);
    float tx = q.x * 0.5 + 0.5;
    float best = 1e3;
    for (int k = -3; k <= 3; k++) {
        float xs = tx + float(k) * 0.0055;
        float ys = waveLerp(wave, xs) * gain;
        best = min(best, length(float2((xs - tx) * 2.0, q.y - ys)));
    }
    float3 phosphor = mix(cosPalette(0.42 + 0.25 * u.centroid, u.palette),
                          float3(0.55, 1.0, 0.70), 0.45);
    screen += phosphor * (pow(0.035 / (best + 0.035), 2.6) * 1.5 + 0.13 / (best * 6.0 + 0.13) * glow);

    // scanlines and a slow bright band rolling up the tube
    screen *= 0.85 + 0.15 * sin(q.y * 190.0);
    screen *= 1.0 + 0.10 * exp(-pow((q.y - fract(u.time * 0.11 * u.speed) * 2.4 + 1.2) * 3.0, 2.0));
    col = mix(col, screen, faceM);
    col += float3(0.8, 0.9, 1.0) * faceM
         * exp(-pow((q.x * 0.6 + q.y * 1.1 - 0.55) * 2.6, 2.0)) * 0.030;
    return col;
}

// The desk surface, in its own world coordinates: X across (-0.5…0.5 spans
// the desk), Z into the screen (0 at the front edge, 0.45 at the meter
// bridge). `aaX`/`aaZ` are one pixel measured in those units — they grow
// toward the back, which is exactly the blur the foreshortening needs.
static float3 barsDesk(float3 col, float X, float Z, float aaX, float aaZ,
                       int chans, int cols, float glow,
                       constant float* st, constant VizUniforms& u) {
    float aa = max(aaX, aaZ);
    float edge = sdBox(float2(X, Z - 0.225), float2(0.5, 0.225));
    if (edge > 0.012) {
        // Off the desk: studio floor, lit by nothing but what the meter wall
        // throws down onto it, with the desk's shadow pooling along its edge.
        float3 floorCol = col * 0.5
                        + float3(0.017, 0.018, 0.022) * (0.5 + 0.9 * vnoise(float2(X * 16.0, Z * 44.0)));
        floorCol += cosPalette(0.60 + 0.16 * u.centroid, u.palette)
                  * exp(-(0.45 - Z) * 5.0) * 0.055 * glow;
        return floorCol * mix(1.0, 0.30, smoothstep(0.20, 0.0, edge));
    }

    float3 surface = float3(0.070, 0.073, 0.084);
    surface *= 0.82 + 0.36 * vnoise(float2(X * 70.0, Z * 300.0));
    surface += float3(0.030, 0.031, 0.038) * smoothstep(0.10, 0.45, Z);
    surface *= 1.0 - 0.50 * smoothstep(0.39, 0.45, Z);          // bridge shadow
    // the armrest trim along the front edge, catching the room light
    surface = mix(float3(0.115, 0.105, 0.092), surface, smoothstep(0.014, 0.034, Z));
    col = mix(col, surface, aaFill(edge, aa));
    col += float3(0.12) * smoothstep(0.0018, 0.0, fabs(edge));

    float sw = 1.0 / float(chans);
    float sf = (X + 0.5) / sw;
    int ci = clamp(int(sf), 0, chans - 1);
    float lx = (fract(sf) - 0.5) * sw;
    float fader = st[kBarsFaders + ci];
    float knob = st[kBarsKnobs + ci];
    float3 accent = cosPalette(0.12 + 0.52 * ((float(ci) + 0.5) / float(chans))
                               + 0.16 * u.centroid, u.palette);

    // engraved separator between strips
    float bnd = fabs(fabs(lx) - sw * 0.5);
    col *= 1.0 - 0.55 * smoothstep(0.0040, 0.0, bnd);
    col += float3(0.05, 0.052, 0.060) * smoothstep(0.0018, 0.0, fabs(bnd - 0.0042));

    // Fader slot, its printed travel scale, and the moving cap.
    float slotW = min(sw * 0.11, 0.013);
    float2 fq = float2(lx, Z - 0.175);
    float slotD = sdRoundBox(fq, float2(slotW, 0.115), slotW);
    col = mix(col, float3(0.008, 0.008, 0.010), aaFill(slotD, aa));
    col += float3(0.06) * smoothstep(0.0014, 0.0, fabs(slotD));
    float tickZ = fabs(fract((Z - 0.062) / 0.0440) - 0.5) * 0.0440;
    col += float3(0.10, 0.102, 0.11)
         * smoothstep(0.0016, 0.0, tickZ)
         * smoothstep(0.0040, 0.0, fabs(fabs(lx) - slotW - 0.008))
         * step(0.055, Z) * step(Z, 0.292);

    float capZ = 0.070 + clamp(fader, 0.0, 1.0) * 0.205;
    float2 cq = float2(lx, Z - capZ);
    float capW = min(sw * 0.34, 0.040);
    float capD = sdRoundBox(cq, float2(capW, 0.0165), 0.006);
    float capM = aaFill(capD, aa);
    col *= 1.0 - 0.6 * aaFill(sdRoundBox(cq + float2(0.0, 0.008), float2(capW, 0.020), 0.008),
                              aa * 2.5) * (1.0 - capM);
    // The cap is a moulded plastic block: bright on the face turned toward
    // the viewer, falling into shadow along its far edge.
    float3 capCol = float3(0.26, 0.265, 0.285) * (0.35 + 1.05 * smoothstep(0.020, -0.014, cq.y));
    capCol *= 0.86 + 0.28 * vnoise(float2(lx * 420.0, 0.0));    // moulded ribs
    col = mix(col, capCol, capM);
    col += float3(0.16) * smoothstep(0.0022, 0.0, fabs(capD))
         * smoothstep(-0.004, 0.012, cq.y);                     // lit top edge
    float capLine = aaFill(sdRoundBox(cq, float2(capW * 0.86, 0.0022), 0.0018), aa);
    col += accent * capLine * (0.25 + 1.7 * fader) * glow;
    // spill onto the desk *around* the cap — inside is moulded plastic, and
    // exp(-max(d,0)) is 1 everywhere inside a shape, which would flood it
    col += accent * exp(-max(capD, 0.0) * 110.0) * (1.0 - capM) * (0.06 + 0.45 * fader) * glow;

    // EQ knob: dished cap, pointer, and an LED collar that fills as it turns.
    float kr = min(sw * 0.30, 0.028);
    float2 kq = float2(lx, Z - 0.378);
    float kd = length(kq) - kr;
    float km = aaFill(kd, aa);
    float3 knobCol = float3(0.155, 0.160, 0.178) * (0.45 + 1.00 * smoothstep(-kr, kr, kq.y));
    knobCol *= 1.0 - 0.30 * smoothstep(kr * 0.45, kr, length(kq));
    col = mix(col, knobCol, km);
    col += float3(0.11) * smoothstep(0.0016, 0.0, fabs(kd));
    float ka = mix(-2.35, 2.35, clamp(knob, 0.0, 1.0));
    float2 kdir = float2(sin(ka), cos(ka));
    col = mix(col, float3(0.85, 0.87, 0.92),
              aaFill(sdSegment(kq, kdir * kr * 0.20, kdir * kr * 0.82) - kr * 0.10, aa) * km);
    float collar = smoothstep(0.0030 + aa, 0.0, fabs(length(kq) - kr * 1.22))
                 * step(fabs(atan2(kq.x, kq.y)), 2.35)
                 * step(atan2(kq.x, kq.y), ka);
    col += accent * collar * (0.20 + 1.3 * knob) * glow;

    // channel lamp, between the knob and the head of the fader slot
    float2 bq = float2(lx, Z - 0.315);
    float bd = sdRoundBox(bq, float2(min(sw * 0.26, 0.028), 0.0085), 0.004);
    float bm = aaFill(bd, aa);
    col = mix(col, float3(0.055, 0.057, 0.064), bm);
    col += accent * (bm + exp(-max(bd, 0.0) * 130.0) * 0.4)
         * (0.05 + 1.1 * smoothstep(0.10, 0.75, fader)) * glow;

    // The meter wall spills its colour down onto the back of the desk.
    int wc = clamp(int((X + 0.5) * float(cols)), 0, cols - 1);
    float3 spill = cosPalette(0.05 + 0.48 * ((float(wc) + 0.5) / float(cols))
                              + 0.12 + 0.16 * u.centroid, u.palette);
    col += spill * st[kBarsHeights + wc] * exp(-(0.45 - Z) * 7.0) * 0.30 * glow;
    return col;
}

// (No `bands` at buffer(1): the columns arrive pre-aggregated and shaped in
// `st`. The waveform stays at buffer(2) so that index means the same thing
// here as in every other visualizer.)
fragment float4 barsFragment(FSQuadOut in [[stage_in]],
                             constant VizUniforms& u [[buffer(0)]],
                             constant float* wave [[buffer(2)]],
                             constant float* st [[buffer(3)]]) {
    float2 uv = in.uv;
    float A = u.resolution.x / max(u.resolution.y, 1.0);
    float aa = 1.4 / max(u.resolution.y, 1.0);

    int cols = clamp(int(u.p[kBarsOptColumns] + 0.5), 8, 64);
    int segs = int(u.p[kBarsOptSegments] + 0.5);
    float peakAmt = u.p[kBarsOptPeakHold];
    float glow = u.p[kBarsOptGlow];
    bool showDesk = u.p[kBarsOptShowDesk] > 0.5;
    float deskAmt = clamp(u.p[kBarsOptDesk], 0.0, 1.0);
    int chans = clamp(int(u.p[kBarsOptChannels] + 0.5), 4, 16);
    float meters = clamp(u.p[kBarsOptMeters], 0.0, 2.0);
    float lamp = st[kBarsLamp];

    // Vertical layout, bottom to top: desk, gloss shelf (which catches the
    // wall's reflection), LED ladder, meter bay. The controls that hide a
    // section give its space back to the ladder rather than leaving a hole.
    float bayH = 0.165 * min(meters, 1.0);
    float bayHi = 0.986;
    float bayLo = bayHi - bayH;
    bool hasDesk = showDesk && deskAmt > 0.03;
    float horizon = 0.015 + 0.50 * deskAmt;
    float panelLo = hasDesk ? horizon : 0.010;
    float shelfHi = panelLo + 0.050;
    float wallLo = shelfHi;
    float wallHi = bayLo - (bayH > 0.001 ? 0.014 : 0.0);
    float ladderHi = wallHi - 0.026;   // the strip above holds the over-lamps

    // the room the console sits in
    float3 col = float3(0.008, 0.008, 0.011);
    col += cosPalette(0.55 + 0.25 * u.centroid, u.palette) * 0.012 * (0.35 + 0.65 * uv.y);

    if (hasDesk && uv.y < horizon) {
        // Floor projection: a fixed world width appears `dy` wide on screen,
        // so world x is (screen x)/dy and world depth is 1/dy. `e` stops the
        // far edge at a finite distance — it is what sets how hard the desk
        // converges (here, the back edge is 46% of the near edge's width).
        float conv = 0.46;
        float e = conv * horizon / (1.0 - conv);
        float dyB = horizon + e;
        float dy = horizon - uv.y + e;
        float X = (uv.x - 0.5) * dyB / dy;
        float Z = 0.45 * (1.0 / dy - 1.0 / dyB) / (1.0 / e - 1.0 / dyB);
        // One pixel in world units, differentiated analytically (fwidth would
        // be undefined in the quads that straddle the horizon).
        float aaX = 1.4 * (dyB / dy) / max(u.resolution.x, 1.0);
        float aaZ = 1.4 * 0.45 / (dy * dy * (1.0 / e - 1.0 / dyB)) / max(u.resolution.y, 1.0);
        col = barsDesk(col, X, Z, aaX, aaZ, chans, cols, glow, st, u);
    } else {
        // ---- the meter bridge ----
        float2 pc = float2((uv.x - 0.5) * A, uv.y - (panelLo + bayHi) * 0.5);
        float2 ph = float2(0.492 * A, (bayHi - panelLo) * 0.5);
        float panelD = sdRoundBox(pc, ph, 0.014);
        float panel = aaFill(panelD, aa);
        col = mix(col, barsPanel(uv, u), panel);
        col += float3(0.075, 0.078, 0.088) * smoothstep(0.0030, 0.0, fabs(panelD))
             * (0.30 + 0.70 * smoothstep(panelLo, bayHi, uv.y));

        // The ladder sits in a smoked recess; the bevel is dark along the top
        // inside edge and bright along the bottom, which is what reads as
        // "cut into the panel" rather than "printed on it".
        float2 wc = float2((uv.x - 0.5) * A, uv.y - (wallLo + wallHi) * 0.5);
        float2 wh2 = float2(0.470 * A, (wallHi - wallLo) * 0.5);
        float windowD = sdRoundBox(wc, wh2, 0.008);
        float window = aaFill(windowD, aa);
        col = mix(col, float3(0.014, 0.015, 0.019), window);
        col += mix(float3(0.075), float3(0.012), smoothstep(-0.5, 0.5, wc.y / max(wh2.y, 1e-4)))
             * smoothstep(0.0035, 0.0, fabs(windowD)) * window;

        float ladderX0 = 0.045, ladderX1 = 0.955;
        float wx = (uv.x - ladderX0) / (ladderX1 - ladderX0);
        float ww = (ladderX1 - ladderX0) * A;
        // The ladder stops just short of the recess floor. That sliver of
        // sill is what separates the bars from their reflection below —
        // without it the two run together into one continuous bar.
        float ladderLo = wallLo + 0.011;
        float wh = ladderHi - ladderLo;

        // printed dB scale: engraved rules behind the columns, matching ticks
        // in the margins outside the recess
        float scaleY = (uv.y - ladderLo) / max(wh, 1e-4);
        float rule = smoothstep(0.0016, 0.0, fabs(fract(scaleY * 5.0 + 0.5) - 0.5) / 5.0);
        float overLine = smoothstep(0.0022, 0.0, fabs(scaleY - 0.86));
        if (scaleY > 0.0 && scaleY < 1.0) {
            float gapMask = 1.0 - step(fabs(fract(wx * float(cols)) - 0.5) * 2.0, 0.80);
            col += float3(0.055, 0.058, 0.066) * rule * gapMask * step(0.0, wx) * step(wx, 1.0);
            col += float3(0.25, 0.05, 0.03) * overLine * gapMask * step(0.0, wx) * step(wx, 1.0);
            float margin = step(uv.x, ladderX0 - 0.004) + step(ladderX1 + 0.004, uv.x);
            col += float3(0.12, 0.125, 0.14) * (rule + overLine) * margin * (1.0 - window);
        }

        col += barsWall(wx, scaleY, ww, wh, cols, segs, glow, peakAmt, st, u, aa);

        // Over-lamps: one tiny red LED per column, latched by the peak cap.
        if (uv.y > ladderHi + 0.004 && uv.y < wallHi - 0.004 && wx > 0.0 && wx < 1.0) {
            float lampX = fract(wx * float(cols)) - 0.5;
            int lc = clamp(int(wx * float(cols)), 0, cols - 1);
            float over = smoothstep(0.94, 1.0, st[kBarsPeaks + lc]);
            float2 lq = float2(lampX * ww / float(cols), uv.y - (ladderHi + wallHi) * 0.5);
            float ld = length(lq) - min(0.0055, ww / float(cols) * 0.22);
            float lm = aaFill(ld, aa);
            col += float3(0.30, 0.03, 0.02) * lm * 0.25;
            col += float3(1.0, 0.12, 0.06) * over
                 * (lm * 1.6 + exp(-max(ld, 0.0) * 90.0) * 0.8 * glow);
        }

        // Gloss shelf: the ladder reflected in the polished sill below it.
        if (uv.y < shelfHi && uv.y > panelLo) {
            float below = shelfHi - uv.y;
            col *= 0.30;
            col += barsWall(wx, (below + 0.011) / max(wh, 1e-4), ww, wh, cols, segs,
                            glow, 0.0, st, u, aa * 3.0)
                 * 0.26 * exp(-below * 30.0);
            col += float3(0.05) * smoothstep(0.0022, 0.0, fabs(uv.y - shelfHi));
        }

        // ---- the meter bay ----
        if (bayH > 0.001 && uv.y > bayLo - 0.02) {
            float cy = (bayLo + bayHi) * 0.5;
            float vuHy = bayH * 0.44;
            float vuHx = vuHy * 1.45;
            float vuHxUV = vuHx / A;
            float cxL = 0.028 + vuHxUV;
            float cxR = 0.972 - vuHxUV;
            float gain = min(meters, 1.6);
            col = barsVU(col, float2((uv.x - cxL) * A, uv.y - cy), float2(vuHx, vuHy),
                         st[kBarsVU], lamp, glow * gain, aa, u);
            col = barsVU(col, float2((uv.x - cxR) * A, uv.y - cy), float2(vuHx, vuHy),
                         st[kBarsVU + 1], lamp, glow * gain, aa, u);
            // The scope keeps a tube-like aspect instead of stretching to
            // fill; whatever is left over stays panel.
            float freeHx = max((cxR - cxL) * 0.5 * A - vuHx - 0.045, 0.02);
            float scopeHx = min(freeHx, vuHy * 4.6);
            col = barsScope(col, float2((uv.x - 0.5) * A, uv.y - cy),
                            float2(scopeHx, vuHy * 0.94), glow * gain, aa, wave, u);

            // Between scope and meters, a cluster of eight indicator LEDs —
            // one per named band, sub-bass on the left through air on the
            // right, mirrored on both sides of the bay.
            float comps[8] = {u.subBass, u.bass, u.lowMid, u.mid,
                              u.highMid, u.presence, u.treble, u.air};
            float clusterX = (scopeHx + freeHx) * 0.5;
            for (int i = 0; i < 8; i++) {
                float2 lp = float2(fabs((uv.x - 0.5) * A) - clusterX,
                                   uv.y - cy - (float(i / 4) - 0.5) * 0.026);
                lp.x -= (float(i % 4) - 1.5) * 0.020;
                float ld = length(lp) - 0.0042;
                float lm = aaFill(ld, aa);
                float e = clamp(comps[i] * u.sensitivity * 1.6, 0.0, 1.0);
                float3 lc = cosPalette(0.66 + 0.30 * float(i) / 7.0, u.palette);
                col += lc * (lm * (0.05 + 1.5 * e)
                             + exp(-max(ld, 0.0) * 220.0) * e * 0.5 * glow) * gain;
                col += float3(0.05) * smoothstep(0.0016, 0.0, fabs(ld + 0.0016));
            }
        }

        // fixings, on the metal only
        float pin = 1.0 - window;
        float sy0 = panelLo + 0.020, sy1 = bayHi - 0.020;
        col += barsScrew(float2((uv.x - 0.016) * A, uv.y - sy0), aa) * pin;
        col += barsScrew(float2((uv.x - 0.984) * A, uv.y - sy0), aa) * pin;
        col += barsScrew(float2((uv.x - 0.016) * A, uv.y - sy1), aa) * pin;
        col += barsScrew(float2((uv.x - 0.984) * A, uv.y - sy1), aa) * pin;
    }

    // Room light: the lamp over the desk lifts with the kick, and the whole
    // frame falls off toward the corners.
    col *= 1.0 + 0.14 * lamp;
    col *= 1.0 - 0.40
         * smoothstep(0.55, 1.45, length(float2((uv.x - 0.5) * 1.9, (uv.y - 0.5) * 1.25)));
    // Film grain, reshuffled 12×/second rather than every frame: at display
    // rate this reads as static rather than grain, and it is the one thing
    // here that would flicker on a 120 Hz panel.
    col += (hash21(uv * 640.0 + floor(u.time * 12.0)) - 0.5) * 0.009;

    // Vibrance, then an exposure curve rather than the Reinhard + S-curve the
    // other visualizers finish with: this frame is lit *hardware*, not an
    // additive glow, and the S-curve's midtone crush would swallow the panel
    // detail. 1 - exp(-x) leaves the dark end nearly untouched and rolls the
    // LED pile-ups smoothly into white.
    float luma = dot(col, float3(0.299, 0.587, 0.114));
    col = max(mix(float3(luma), col, 1.22), 0.0);
    col = 1.0 - exp(-col * 1.18);
    return float4(col, 1.0);
}

// ---------------------------------------------------------------- Holidays
//
// The Yule log. One fixed shot of a brick fireplace, drawn back to front in a
// single fullscreen pass: the firebox, flames behind the logs, the logs,
// flames in front of them, then the room around the opening. The sparks are a
// second, additive draw (`holidaysSparkVertex`).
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
// visualizer somebody leaves running all evening.)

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

// The camera: this far in front of the wall, at this height.
constant float kHearthEye = 2.4;
constant float kHearthEyeY = 0.46;
constant float kHearthFloor = 0.155;    // where the slab meets the wall
constant float kHearthDepth = 0.45;     // how deep the firebox is
constant float kHearthSpring = 0.600;   // where the opening's arch begins
constant float kHearthRise = 0.090;     // and how far it rises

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

// Signed distance to the fireplace opening: straight sides, a shallow arch.
static float hearthOpening(float2 p, float halfW) {
    float R = (halfW * halfW + kHearthRise * kHearthRise) / (2.0 * kHearthRise);
    float cy = kHearthSpring + kHearthRise - R;
    float arch = length(p - float2(0.0, cy)) - R;
    float box = max(fabs(p.x) - halfW, kHearthFloor - p.y);
    return max(box, p.y > cy ? arch : -1.0);
}

// Half the width of the opening, which narrows to fit a tall window.
static float hearthHalfWidth(float aspect) {
    return clamp(0.5 * aspect - 0.045, 0.12, 0.50);
}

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

// One sheet of flame: returns its light in rgb and how much it hides in a.
// `base` is the height of the wood it burns from, `reach` its full height, and
// `seed` keeps the sheets from moving together. `gaps` breaks the sheet into
// separate licks, for the flames that come round the front of a log.
static float4 hearthFlame(float2 p, float base, float halfW, float reach, float seed, float gaps,
                          constant float* st, constant VizUniforms& u) {
    float clock = st[kHearthClock];
    float flick = u.p[kHolidaysFlicker] * (1.0 - 0.45 * u.reduceMotion);
    float y = p.y - base;
    if (y < -0.05 || y > reach * 1.9 || fabs(p.x) > halfW * 1.35) { return float4(0.0); }
    float lift = clamp(y / reach, 0.0, 1.6);

    // The whole sheet wanders, more the higher it gets, and leans toward
    // whichever side is burning harder.
    float2 q = float2(p.x, y);
    float sway = hearthNoise(float2(p.x * 2.6 + seed, y * 2.2 - clock * 1.25));
    float curl = hearthNoise(float2(p.x * 7.0 - seed, y * 5.0 - clock * 2.0 + 9.0));
    q.x += (sway * 0.105 + curl * 0.040) * flick * smoothstep(0.0, 0.75, lift);
    q.x -= st[kHearthLean] * 0.05 * lift;

    // What this strip was burning when the gas now at this height left the
    // logs: the fuel history, read further back the higher we are. Floored
    // where the 0.8 s of history still reaches the top of the flame; any slower
    // and everything above the oldest row would move as one block.
    float fx = q.x / halfW;
    float fuel = hearthFuel(st, fx, max(y, 0.0) / (0.95 * max(u.speed, 0.55)));
    float crown = 1.0 - 0.55 * fx * fx;                 // tallest in the middle
    float H = reach * crown * (0.34 + 0.80 * fuel);
    float v = y / max(H, 0.02);

    // Tongues: noise stretched along the flame and scrolled up it. Each octave
    // climbs faster than the last, so small licks overtake the big shapes
    // instead of riding on them.
    float2 n = float2(q.x * 10.0 + seed * 3.1, y * 3.4);
    float t1 = hearthNoise(float2(n.x, n.y - clock * 2.5));
    float t2 = hearthNoise(float2(n.x * 2.0 + 17.0, n.y * 2.0 - clock * 4.0));
    float t3 = hearthNoise(float2(n.x * 4.0 + 41.0, n.y * 3.6 - clock * 6.5));
    float t4 = hearthNoise(float2(n.x * 7.5 - 23.0, n.y * 6.0 - clock * 9.0));
    float tongues = t1 * 1.05 + t2 * 0.72 + (t3 * 0.42 + t4 * 0.20) * flick;

    float heat = 1.0 - v + tongues * (0.30 + 0.85 * clamp(v, 0.0, 1.2));
    heat -= 2.6 * smoothstep(0.66, 1.12, fabs(fx));
    heat -= gaps * (0.75 + 2.2 * hearthNoise(float2(p.x * 8.0 + seed, 2.0 - clock * 0.5)));
    // Burn out before the height the early return above gives up at, or it
    // slices the tallest tongues off in a straight line.
    heat -= 1.6 * smoothstep(1.35, 1.9, y / reach);
    heat *= smoothstep(-0.045, 0.02, y);
    if (heat <= 0.0) { return float4(0.0); }

    // Flames are sheets, not solids: bright where the sheet turns edge-on,
    // which is near its outline, and thinner through the middle.
    float body = smoothstep(0.0, 0.20, heat);
    float strands = hearthNoise(float2(q.x * 34.0 + t1 * 2.2 + seed, y * 5.0 - clock * 4.5));
    float veil = 0.80 + 0.20 * smoothstep(0.5, 0.1, fabs(t2 + 0.5 * t1))
               - 0.45 * smoothstep(0.0, 0.42, strands + 0.4 * t3);
    // Gas has to climb a little before it burns: a flame is thin and dark
    // where it leaves the wood, not at its brightest.
    float lit = smoothstep(-0.02, 0.085, y + 0.05 * strands);
    float hot = smoothstep(0.42, 1.20, heat + 0.18 * fuel) * (0.72 + 0.28 * veil) * (0.25 + 0.75 * lit);

    HearthHue hue = hearthHue(hearthSide(p, clock),
                              0.30 + 0.35 * fx + 0.30 * v, u);
    float3 col = mix(hue.edge * 0.9, hue.body * 1.55, smoothstep(0.0, 0.34, heat));
    col = mix(col, hue.core * 2.5, hot);
    col *= body * veil * (0.45 + 0.55 * lit) * (0.70 + 0.55 * fuel + 0.35 * st[kHearthFlare]);
    return float4(col, body * (0.45 + 0.4 * hot));
}

// One split log from a to b, painted over `col`. `cut` marks which end shows
// its rings (+1 for b, −1 for a). `under` is the coals' light from below.
static float3 hearthLog(float3 col, float2 p, float2 a, float2 b, float r, float cut, int seed,
                        float aa, float3 light, float power,
                        constant float* st, constant VizUniforms& u) {
    float2 ba = b - a;
    float len = length(ba);
    float2 dir = ba / len;
    float2 rel = p - a;
    float along = dot(rel, dir);
    float across = dot(rel, float2(-dir.y, dir.x));
    if (fabs(across) > r * 1.5 || along < -r || along > len + r) { return col; }

    float knots = hearthNoise(float2(along * 9.0 + float(seed), across * 6.0));
    float rr = r * (1.0 + 0.10 * knots);
    // the sawn end, an ellipse because we see it nearly side-on
    float endAt = cut > 0.0 ? len : 0.0;
    float2 e = float2((along - endAt) / 0.36, across);
    float endD = length(e) - rr;
    float side = max(fabs(across) - rr, max(-along, along - len));
    // the far end, broken off rather than sawn
    float2 fe = float2((along - (len - endAt)) / (0.40 + 0.35 * hearthNoise(float2(across * 60.0, float(seed)))),
                       across);
    float mask = aaFill(min(side, min(endD, length(fe) - rr)), aa);
    if (mask <= 0.0) { return col; }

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
    float3 lit = wood * light * power * (0.55 * facing + 2.6 * top * top + 1.7 * belly);
    lit += light * power * 0.10 * smoothstep(0.86, 1.0, s) * (0.6 + ridge);

    // Cracks that glow from inside, brighter the hotter the coals have been
    // running, and breathing with the kick.
    float seat = smoothstep(-0.20, 0.35, hearthNoise(float2(along * 7.0 - float(seed), s * 1.8 + 5.0)));
    float crack = smoothstep(0.075, 0.0, fabs(ridge * 0.7 + split * 0.6)) * char_ * (0.15 + 0.85 * seat);
    HearthHue hue = hearthHue(hearthSide(p, st[kHearthClock]), 0.3 + p.x, u);
    float heat = 0.30 + 0.75 * st[kHearthEmbers] + 0.8 * st[kHearthFlare];
    float breathe = 0.65 + 0.7 * hearthNoise(float2(along * 8.0, float(seed) - st[kHearthClock] * 0.5));
    lit += (hue.edge * 0.8 + hue.body * 0.9) * crack * heat * breathe * (0.35 + 0.65 * belly + 0.3 * facing);

    if (endD < aa) {
        float rings = length(e) / rr;
        float ring = 0.5 + 0.5 * sin(rings * 34.0 + 5.0 * hearthNoise(e * 40.0));
        float3 face = mix(float3(0.34, 0.21, 0.115), float3(0.20, 0.115, 0.06), ring * 0.7);
        face = mix(face, float3(0.05, 0.035, 0.028), smoothstep(0.80, 0.98, rings));
        face *= 0.75 + 0.5 * hearthNoise(e * 90.0);
        face *= light * power * (0.65 + 0.55 * s);
        lit = mix(lit, max(face, 0.0), aaFill(endD, aa));
    }
    return mix(col, max(lit, 0.0), mask);
}

// The bed of coals under the grate.
static float3 hearthCoals(float3 col, float2 p, float halfW, float aa,
                          constant float* st, constant VizUniforms& u) {
    float bed = 0.186 + 0.016 * hearthNoise(float2(p.x * 11.0, 4.0))
              + 0.010 * hearthNoise(float2(p.x * 31.0, 8.0))
              + 0.018 * (1.0 - pow(p.x / (halfW * 0.72), 2.0));
    float d = p.y - bed;
    if (d > 0.03 || fabs(p.x) > halfW * 0.95) { return col; }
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
    float clock = st[kHearthClock];
    float pulse = 0.5 + 0.5 * sin(6.28318 * (pick.x * 7.0 + clock * 0.25));
    // Hot patches wander through the bed; in between it has gone grey.
    float patch = smoothstep(-0.30, 0.35, hearthNoise(float2(p.x * 9.0, 3.0 - clock * 0.25))
                                        + 0.5 * hearthNoise(float2(p.x * 23.0, p.y * 40.0)));
    float heat = 0.26 + 0.50 * st[kHearthEmbers] + 0.40 * st[kHearthFlare]
               + 0.30 * hearthFuel(st, p.x / halfW, 0.0);
    heat *= (0.30 + 0.70 * patch) * (0.62 + 0.38 * pulse);
    HearthHue hue = hearthHue(hearthSide(p, clock), 0.3 + p.x, u);
    float3 glowing = mix(hue.edge * 0.8, hue.body * 1.3, smoothstep(0.10, 0.70, heat));
    glowing = mix(glowing, hue.core * 1.6, smoothstep(0.85, 1.45, heat));
    // The fire shows through the gaps. The lumps themselves are skinned in
    // ash, lit from above, and only some are hot enough to glow through it.
    float crownLit = smoothstep(0.7, -0.7, to.y);
    float3 ash = mix(float3(0.030, 0.026, 0.024), float3(0.17, 0.155, 0.145), pick.y * crownLit);
    float3 lump = ash * (hue.body * 0.5 + hue.core * 0.4) * (0.6 + 0.8 * heat)
                + glowing * heat * (0.10 + 0.75 * smoothstep(0.45, 1.0, pick.x))
                  * (0.75 + 0.9 * hearthNoise(p * float2(160.0, 240.0)));
    float3 seam = glowing * heat * 1.45;
    return mix(col, max(mix(seam, lump, gap), 0.0), mask);
}

// The andirons: a wrought-iron post with a brass ball either side of the grate.
static float3 hearthAndiron(float3 col, float2 p, float at, float aa,
                            float3 light, float power) {
    float2 q = float2(fabs(p.x) - at, p.y);
    if (fabs(q.x) > 0.09 || q.y > 0.40 || q.y < 0.09) { return col; }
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
    col *= 1.0 - 0.55 * exp(-dot(sh, sh) * 1.4) * step(q.y, kHearthFloor);
    // the inner edge faces the fire
    float inward = smoothstep(0.004, -0.0085, q.x);
    float3 ironCol = float3(0.024, 0.023, 0.025)
                   + light * power * (0.055 * inward + 0.30 * inward * smoothstep(-0.004, -0.0085, q.x))
                     * (iron == post ? 1.0 : 0.0)
                   + light * power * 0.16 * smoothstep(0.0, 0.0062, bow) * (iron == feet ? 1.0 : 0.0);
    col = mix(col, ironCol, aaFill(iron, aa));

    float brass = min(collar, ball);
    float2 bn = b / ballR;
    float nz = sqrt(max(1.0 - dot(bn, bn), 0.0));
    // Polished: it mirrors the fire along its inner side and the dark room
    // everywhere else.
    float mirror = exp(-pow((dot(bn, normalize(float2(-1.0, 0.25))) - 0.62) * 4.2, 2.0));
    float3 metal = float3(0.85, 0.60, 0.26);
    float3 brassCol = metal * (0.030 + light * power * (0.12 * nz + 1.55 * mirror));
    brassCol += float3(1.0, 0.9, 0.7) * exp(-dot(bn - float2(0.30, 0.42), bn - float2(0.30, 0.42)) * 26.0) * 0.16;
    if (collar < ball) { brassCol = metal * (0.03 + light * power * (0.10 + 0.45 * inward)); }
    return mix(col, brassCol, aaFill(brass, aa));
}

// Height of the garland where it crosses x: swags between pins on the mantel.
constant float kHearthSwag = 0.46;
static float hearthGarlandY(float x) {
    float s = fract(x / kHearthSwag + 0.5);
    return 0.842 - 0.058 * 4.0 * s * (1.0 - s);
}

// Fir garland, string lights and baubles along the mantel.
static float3 hearthGarland(float3 col, float2 p, float aa, float3 light, float power,
                            constant float* bands, constant float* st, constant VizUniforms& u) {
    float gy = hearthGarlandY(p.x);
    float off = p.y - gy;
    if (fabs(off) > 0.22) { return col; }       // where the bulbs' glow has died away
    float clock = st[kHearthClock];
    float slope = (hearthGarlandY(p.x + 0.004) - hearthGarlandY(p.x - 0.004)) / 0.008;
    float tangent = atan(clamp(slope, -1.2, 1.2));

    // Four layers of needles, dark at the back, over the shaded heart of the
    // branch. Each grid cell holds the middle of one, splayed off the branch;
    // the outline is made of their tips. The search goes two cells out because
    // half a needle is longer than one cell, and stopping short would chop the
    // tips off along the grid.
    col *= 1.0 - 0.65 * smoothstep(0.055, 0.0, fabs(off + 0.012));     // its own shadow
    float heart = fabs(off) - 0.017 + 0.012 * hearthNoise(p * 70.0);
    col = mix(col, float3(0.004, 0.013, 0.008), smoothstep(0.010, -0.004, heart));
    const float reach = 0.0155 + 0.00145 + aa;      // half the longest needle, and its edge
    for (int layer = 0; layer < 4 && fabs(off) < 0.055; layer++) {
        float cell = 0.0128 - 0.0008 * float(layer);
        float2 g = p / cell + float2(float(layer) * 7.3, float(layer) * 3.1);
        int2 id = int2(floor(g));
        for (int j = -2; j <= 2; j++) {
            for (int i = -2; i <= 2; i++) {
                int2 c = id + int2(i, j);
                float h1 = hearthHash(c + layer * 131), h2 = hearthHash(c + layer * 131 + 47);
                float2 mid = (float2(c) + float2(h1, h2) - float2(float(layer) * 7.3, float(layer) * 3.1)) * cell;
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
                fir = fir * 0.60 + fir * light * power * (0.9 - 11.0 * away) * 0.60;
                col = mix(col, max(fir, 0.0), needle);
            }
        }
    }

    // Baubles hang where the swags are pinned and at their lowest point.
    float slotF = p.x / (kHearthSwag * 0.5);
    float slot = round(slotF);
    float2 at = float2(slot * kHearthSwag * 0.5, 0.0);
    at.y = hearthGarlandY(at.x) - 0.030;
    float2 b = (p - at) / 0.0215;
    float bd = length(b);
    if (bd < 1.2) {
        int which = int(slot) & 1;
        float3 paint = which == 0 ? float3(0.62, 0.025, 0.030) : float3(0.80, 0.52, 0.16);
        float nz = sqrt(max(1.0 - bd * bd, 0.0));
        float3 ball = paint * (0.045 + 0.20 * nz * (0.5 + 0.5 * b.y));
        ball += paint * light * power * 0.75 * smoothstep(0.25, -0.95, b.y);       // hearth below
        ball += light * power * 0.55 * exp(-dot(b + float2(0.0, 0.68), b + float2(0.0, 0.68)) * 16.0);
        ball += float3(0.9) * exp(-dot(b - float2(-0.35, 0.42), b - float2(-0.35, 0.42)) * 30.0) * 0.45;
        col = mix(col, ball, aaFill((bd - 1.0) * 0.0215, aa));
    }

    // String lights: each bulb belongs to a band, so the strand is a spectrum
    // that happens to be hung on a garland. The shared Palette colors it.
    const float spacing = 0.0575;
    float nearest = floor(p.x / spacing);
    for (int k = -1; k <= 2; k++) {
        float n = nearest + float(k);
        int2 id = int2(int(n), 5);
        float h = hearthHash(id), h2 = hearthHash(id + 77);
        float2 c = float2((n + 0.5 + 0.35 * (h - 0.5)) * spacing, 0.0);
        c.y = hearthGarlandY(c.x) + (h2 - 0.5) * 0.034;
        // The raw bands have no damped copy, so under Reduce Motion a bulb
        // follows a strip of the fire instead: `HearthFire` has already slowed
        // those to a swell (and scaled them by the sensitivity).
        float heard = u.reduceMotion > 0.5 ? st[kHearthFuel + int(h * float(kHearthLanes - 1))]
                                           : bandAt(bands, h) * u.sensitivity;
        float e = clamp(heard * 1.1, 0.0, 1.2);
        // half the strand answers the hi-hats, the other half the kick
        float hit = h2 > 0.5 ? u.trebleBeat : st[kHearthFlare];
        float idle = 0.34 + 0.10 * sin(6.28318 * (h * 9.0 + clock * 0.25));
        float on = idle + 0.95 * e * e + 0.45 * hit;
        float3 tint = cosPalette(fract(n * 0.381966), u.palette);
        tint = max(mix(float3(dot(tint, float3(0.333))), tint, 1.25), 0.0);
        float2 q = (p - c) * float2(1.25, 1.0);
        float d = length(q);
        col += tint * on * (0.85 * exp(-d * d / 0.00016) + 0.17 * exp(-d * 36.0));
        col = mix(col, mix(tint, float3(1.0), 0.45) * (0.5 + 1.7 * on), aaFill(d - 0.0052, aa));
    }
    return col;
}

// One stocking hung with its top at the origin. `flip` turns the toe.
static float3 hearthStocking(float3 col, float2 q, float flip, int which, float aa,
                             float3 light, float power) {
    if (fabs(q.x) > 0.13 || q.y > 0.03 || q.y < -0.27) { return col; }
    q.x *= flip;
    float leg = sdRoundBox(q - float2(0.0, -0.090), float2(0.037 - 0.05 * (q.y + 0.09) * 0.2, 0.088), 0.012);
    float foot = sdSegment(q, float2(0.004, -0.176), float2(0.060, -0.198)) - 0.0345;
    // blend the ankle instead of creasing it
    float k = 0.030;
    float m = clamp(0.5 + 0.5 * (foot - leg) / k, 0.0, 1.0);
    float sock = mix(foot, leg, m) - k * m * (1.0 - m);
    float cuff = sdRoundBox(q - float2(0.0, -0.010), float2(0.047, 0.0265), 0.016)
               + 0.0022 * hearthNoise(q * 210.0);

    float shadow = aaFill(sock, 0.018);
    col *= 1.0 - 0.45 * shadow;

    float3 wool = which == 0 ? float3(0.52, 0.028, 0.035) : float3(0.040, 0.235, 0.085);
    float3 trim = which == 0 ? float3(0.045, 0.24, 0.09) : float3(0.56, 0.035, 0.04);
    float patch = max(aaFill(length(q - float2(0.074, -0.206)) - 0.034, aa),       // toe
                      aaFill(length(q - float2(-0.030, -0.196)) - 0.028, aa));     // heel
    float3 cloth = mix(wool, trim, patch);
    float band = smoothstep(0.003, 0.0, fabs(fabs(q.y + 0.098) - 0.017) - 0.0035);
    cloth = mix(cloth, float3(0.74, 0.70, 0.62), band);
    // knit: little Vs in columns
    float2 kn = q * float2(150.0, 118.0);
    float stitch = 0.5 + 0.5 * sin((kn.y + fabs(fract(kn.x / 3.14159) - 0.5) * 3.4) * 2.0);
    cloth *= 0.70 + 0.42 * stitch;

    float round_ = clamp(-sock / 0.034, 0.0, 1.0);
    float form = 0.45 + 0.55 * sqrt(round_);
    // the hearth lights it from below and from the side nearer the opening
    float under = smoothstep(0.02, -0.24, q.y);
    float3 lit = cloth * (0.075 * form + light * power * (0.10 + 0.34 * under) * form);
    col = mix(col, lit, aaFill(sock, aa));

    float fluff = 0.72 + 0.55 * hearthNoise(q * 120.0) + 0.25 * hearthNoise(q * 47.0);
    float3 fur = float3(0.80, 0.76, 0.70) * fluff
               * (0.11 + light * power * (0.12 + 0.16 * smoothstep(0.015, -0.035, q.y)));
    return mix(col, max(fur, 0.0), aaFill(cuff, aa * 1.6));
}

// A pillar candle on the mantel. Its flame is the same color as the fire and
// dips when the hi-hats land.
static float3 hearthCandle(float3 col, float2 p, float x, float tall, int seed, float aa,
                           constant float* st, constant VizUniforms& u) {
    float2 q = float2(p.x - x, p.y - 0.868);
    if (fabs(q.x) > 0.32 || q.y < -0.005) { return col; }
    float clock = st[kHearthClock];
    HearthHue hue = hearthHue(hearthHash(int2(seed, 3)) > 0.5 ? 1.0 : 0.0, 0.25 + x * 0.5, u);
    float gust = hearthNoise(float2(float(seed) * 3.7, -clock * 1.5));
    float on = 0.85 + 0.35 * gust * u.p[kHolidaysFlicker] - 0.22 * u.trebleBeat + 0.25 * u.level;

    const float w = 0.0195;
    float body = sdRoundBox(q - float2(0.0, tall * 0.5), float2(w, tall * 0.5), 0.004);
    float s = q.x / w;
    float3 wax = float3(0.78, 0.71, 0.58) * (0.085 + 0.075 * sqrt(max(1.0 - s * s, 0.0)));
    // wax glows for an inch below its own flame
    wax += (hue.body * 0.55 + hue.core * 0.45) * float3(0.95, 0.80, 0.62)
         * exp(-(tall - q.y) * 34.0) * 0.55 * on;
    col = mix(col, wax, aaFill(body, aa));

    float2 f = q - float2(0.0, tall + 0.007);
    f.x -= gust * 0.007 * smoothstep(0.0, 0.035, f.y);
    float hgt = 0.036 * (0.86 + 0.20 * on);
    float v = f.y / hgt;
    float shape = 0.0072 * sqrt(max(v, 0.0)) * (1.0 - v) * 2.5;
    float fd = fabs(f.x) - shape;
    float inside = (v > 0.0 && v < 1.0) ? smoothstep(0.0014, -0.0016, fd) : 0.0;
    col += mix(hue.body * 1.3, hue.core * 2.6, smoothstep(0.95, 0.15, v)) * inside * on;
    float halo = length((q - float2(0.0, tall + 0.022)) * float2(1.0, 0.85));
    col += (hue.body * 0.75 + hue.core * 0.25) * on * (0.26 * exp(-halo * 46.0) + 0.045 * exp(-halo * 13.0));
    return col;
}

// Inside the opening: the firebox, the coals, and the fire itself.
static float3 hearthFirebox(float2 p, float halfW, float aa, float3 lamp, float power,
                            constant float* st, constant VizUniforms& u) {
    float clock = st[kHearthClock];
    // Cast the ray through this pixel into the box: whichever wall it meets
    // first is the one we see.
    float k = 0.30 * halfW / kHearthDepth;
    float zSide = (halfW - fabs(p.x)) / (fabs(p.x) / kHearthEye + k);
    float zFloor = p.y < kHearthEyeY - 1e-3
        ? kHearthEye * ((kHearthFloor - kHearthEyeY) / (p.y - kHearthEyeY) - 1.0) : 1e3;
    float z = min(min(zSide, zFloor), kHearthDepth);
    float scale = 1.0 + z / kHearthEye;
    float3 P = float3(p.x * scale, kHearthEyeY + (p.y - kHearthEyeY) * scale, z);

    float3 n;
    HearthBrick b;
    float2 brick = float2(0.118, 0.043);
    if (z == zFloor) {
        b = hearthBricks(float2(P.x, P.z * 1.0) + 3.0, float2(0.118, 0.075), 400, aa * 3.0);
        b.albedo = mix(b.albedo * 0.45, float3(0.075, 0.068, 0.064),
                       0.65 + 0.5 * hearthNoise(P.xz * 14.0));                  // drifted ash
        n = normalize(float3(b.bevel.x * 0.4, 0.55, -0.6));
    } else if (z == zSide) {
        float sgn = p.x < 0.0 ? 1.0 : -1.0;
        b = hearthBricks(float2(P.z + (sgn > 0.0 ? 5.0 : 9.0), P.y), brick, 200, aa * 2.5);
        n = normalize(float3(sgn, b.bevel.y, -0.30 + b.bevel.x));
    } else {
        b = hearthBricks(P.xy, brick, 100, aa * 1.2);
        n = normalize(float3(b.bevel, -1.0));
    }
    // Soot: heaviest straight above the fire, where years of it have gone up.
    float soot = smoothstep(0.24, 0.62, P.y + 0.10 * hearthNoise(P.xy * 6.0))
               * (1.0 - 0.35 * smoothstep(0.1, 0.45, fabs(P.x)));
    float3 albedo = mix(b.albedo, float3(0.030, 0.025, 0.023), 0.30 + 0.62 * soot);

    float3 L = float3(st[kHearthLean] * 0.10, kHearthFloor + 0.17 + 0.05 * st[kHearthFlare], 0.16);
    float3 toL = L - P;
    float d2 = dot(toL, toL);
    float lambert = max(dot(n, toL) / sqrt(d2), 0.0);
    float ripple = 1.0 + 0.22 * u.p[kHolidaysFlicker] * hearthNoise(float2(P.x * 3.0, P.y * 3.0 - clock * 2.0));
    float3 col = albedo * lamp * power * ripple * (0.10 + 0.90 * lambert) * 0.30 / (d2 + 0.055);
    col *= 1.0 - 0.75 * smoothstep(0.50, 0.70, p.y);        // the throat swallows the light

    // ---- the fire ----
    float height = u.p[kHolidaysHeight];
    float fireW = halfW * 0.72;
    // the glow of the flames in the smoky air around them
    float2 gq = (p - float2(st[kHearthLean] * 0.05, 0.30)) / float2(fireW * 1.05, 0.26 * (0.6 + 0.4 * height));
    col += lamp * power * 0.16 * exp(-dot(gq, gq) * 1.25);

    col = hearthCoals(col, p, halfW, aa, st, u);

    float4 f = hearthFlame(p, 0.250, fireW, 0.42 * height, 11.0, 0.0, st, u);
    col = col * (1.0 - f.a * 0.75) + f.rgb * 0.85;

    float3 logLight = lamp * 1.1;
    col = hearthLog(col, p, float2(-fireW * 0.80, 0.284), float2(fireW * 0.74, 0.270), 0.040, 1.0, 3,
                    aa, logLight, power, st, u);

    f = hearthFlame(p, 0.282, fireW * 0.92, 0.34 * height, 29.0, 0.40, st, u);
    col = col * (1.0 - f.a * 0.60) + f.rgb * 0.80;

    col = hearthLog(col, p, float2(-fireW * 0.54, 0.312), float2(fireW * 0.60, 0.346), 0.035, -1.0, 8,
                    aa, logLight, power, st, u);
    col = hearthLog(col, p, float2(-fireW * 0.88, 0.226), float2(fireW * 0.90, 0.236), 0.045, -1.0, 14,
                    aa, logLight, power, st, u);

    // short flames licking up round the front of the wood
    f = hearthFlame(p, 0.190, fireW * 0.95, 0.150 * height, 53.0, 0.75, st, u);
    return col * (1.0 - f.a * 0.50) + f.rgb * 0.95;
}

// Everything that isn't the firebox: hearth slab, brick face, mantel, wall.
static float3 hearthRoom(float2 p, float halfW, float aspect, float openD, float aa,
                         float3 lamp, float power, bool decor,
                         constant float* bands, constant float* st, constant VizUniforms& u) {
    float clock = st[kHearthClock];
    const float3 dusk = float3(0.150, 0.128, 0.122);     // the rest of the room
    float3 col;

    if (p.y < kHearthFloor) {
        // The slab, running toward us. The fire reaches it through the
        // opening, so it is a pool of light rather than an even wash.
        float t = (kHearthFloor - kHearthEyeY) / (p.y - kHearthEyeY);
        float X = p.x * t;
        float Z = kHearthEye * (1.0 - t);     // 0 at the wall, growing toward us
        HearthBrick b = hearthBricks(float2(X + 0.17, Z), float2(0.34, 0.27), 700, aa * 2.2);
        float slate = 0.75 + 0.5 * hearthNoise(float2(X, Z) * 9.0) + 0.30 * hearthNoise(float2(X, Z) * 44.0);
        float3 stone = mix(float3(0.215, 0.200, 0.190) * slate, float3(0.070, 0.062, 0.058), b.mortar);
        float spread = X / (halfW * (1.0 + 0.9 * Z));
        float pool = exp(-spread * spread * 1.35) / (0.24 + 1.7 * Z);
        col = stone * (dusk * 1.1 + lamp * power * pool * 1.15);
        // honed, not polished: the flames show in it as a long soft smear,
        // which is the fuel under this pixel drawn out along the floor
        float smear = hearthFuel(st, X / (halfW * 0.72), 0.05 + Z * 0.4);
        float rough = 0.70 + 0.6 * hearthNoise(float2(X * 26.0, Z * 5.0));
        HearthHue hue = hearthHue(hearthSide(float2(X, 0.25), clock), 0.3 + 0.5 * X, u);
        col += hue.body * (1.0 - b.mortar) * rough * (0.35 + smear) * power
             * exp(-Z * 3.4) * exp(-pow(X / (halfW * 0.70), 4.0)) * 0.55;
        col *= 0.45 + 0.55 * smoothstep(0.0, 0.035, Z);          // the joint at the wall
        return col;
    }

    // The fire can't shine straight onto the wall it is set into. What does is
    // the light coming back up off the slab, so the brick is brightest low
    // down and near the opening, and the mantel is lit from underneath.
    float3 P = float3(p, 0.0);
    float3 L = float3(0.0, kHearthFloor + 0.02, -0.34);

    const float mantelLo = 0.788, mantelHi = 0.868;
    if (p.y > mantelHi) {
        // painted plaster above, with only the candles and the bulbs on it
        float3 paint = float3(0.150, 0.205, 0.170) * (0.92 + 0.10 * hearthNoise(p * 60.0));
        col = paint * dusk * 2.6;
        col += paint * lamp * power * 0.10;
        col *= 0.60 + 0.40 * smoothstep(mantelHi, mantelHi + 0.03, p.y);
    } else if (p.y > mantelLo) {
        // the mantel: one oak beam, top edge catching the room, the underside
        // catching the hearth
        float v = (p.y - mantelLo) / (mantelHi - mantelLo);
        float grain = hearthNoise(float2(p.x * 3.2, p.y * 88.0) + hearthNoise(p * 7.0) * 1.4);
        float fine = hearthNoise(float2(p.x * 16.0, p.y * 390.0));
        float3 oak = mix(float3(0.205, 0.112, 0.055), float3(0.105, 0.054, 0.027),
                         smoothstep(-0.35, 0.45, grain)) * (0.90 + 0.35 * fine);
        col = oak * dusk * (1.7 + 2.6 * smoothstep(0.86, 0.97, v));
        float reach = exp(-pow(p.x / (halfW * 1.5), 2.0));
        col += oak * lamp * power * reach * (0.22 + 1.10 * exp(-v * 4.5));
        col *= 1.0 - 0.55 * smoothstep(0.014, 0.0, fabs(v - 0.80) * 0.08);     // a routed groove
    } else {
        // brick: courses, with a ring of upright bricks around the arch
        HearthBrick b;
        const float ringW = 0.066;
        float R = (halfW * halfW + kHearthRise * kHearthRise) / (2.0 * kHearthRise);
        float cy = kHearthSpring + kHearthRise - R;
        float2 rq = p - float2(0.0, cy);
        float rad = length(rq) - R;
        bool ring = rad > 0.0 && rad < ringW && p.y > kHearthSpring - 0.01
                 && fabs(atan2(rq.x, rq.y)) < asin(min(halfW / R, 1.0)) + 0.018;
        if (ring) {
            float arc = atan2(rq.x, rq.y) * R;
            b = hearthBricks(float2(arc + 0.0205, rad), float2(0.041, ringW * 2.0), 900, aa);
            // a single course: no half-brick offset and no joint across it
            float2 f = float2((fract((arc + 0.0205) / 0.041) - 0.5) * 0.041, rad - ringW * 0.5);
            float d = sdRoundBox(f, float2(0.0165, ringW * 0.5 - 0.0035), 0.004)
                    + 0.0014 * hearthNoise(p * 95.0);
            float h = hearthHash(int2(int(floor((arc + 0.0205) / 0.041)), 31));
            b.mortar = smoothstep(-aa, aa + 0.0012, d);
            float3 clay = mix(float3(0.33, 0.115, 0.066), float3(0.45, 0.185, 0.110), h)
                        * (0.88 + 0.42 * hearthNoise(p * 95.0));
            b.albedo = mix(clay, float3(0.225, 0.195, 0.170) * 0.85, b.mortar);
        } else {
            b = hearthBricks(p + float2(0.059, 0.0), float2(0.118, 0.043), 0, aa);
        }
        float3 n = normalize(float3(b.bevel, -1.0));
        float3 toL = L - P;
        float d2 = dot(toL, toL);
        float lambert = max(dot(n, toL) / sqrt(d2), 0.0);
        col = b.albedo * dusk * (1.35 + 0.6 * b.bevel.y);
        col += b.albedo * lamp * power * lambert * 0.23 / (d2 + 0.09);
        // The arris: the opening's own edge is the one bit of the face that
        // the flames do see.
        col += b.albedo * lamp * power * 1.1 * exp(-max(openD, 0.0) * 95.0);
        col *= 1.0 - 0.72 * smoothstep(0.050, 0.0, mantelLo - p.y);     // under the shelf
        col *= 0.55 + 0.45 * smoothstep(0.0, 0.022, p.y - kHearthFloor);
    }

    if (!decor) { return col; }

    float side = 0.5 * aspect;
    // Candles stand in the gaps above the swags.
    float3 cs = float3(0.36, 0.42, 0.78);
    float3 ct = float3(0.074, 0.050, 0.064);
    for (int i = 0; i < 3; i++) {
        if (cs[i] > side - 0.03) { continue; }
        col = hearthCandle(col, p, -cs[i] - 0.02, ct[i], 2 + i, aa, st, u);
        col = hearthCandle(col, p, cs[i] + 0.015, ct[(i + 1) % 3], 12 + i, aa, st, u);
    }

    // As many stockings as the wall either side of the opening has room for.
    float room = side - halfW;
    if (room > 0.19) {
        const float pitch = 0.20;
        float first = halfW + min(0.145, room * 0.5);
        float most = max(floor((side - 0.075 - first) / pitch), 0.0);
        float i = clamp(round((fabs(p.x) - first) / pitch), 0.0, most);
        float hand = p.x < 0.0 ? -1.0 : 1.0;
        int which = (int(i) + (hand > 0.0 ? 1 : 0)) & 1;
        float hx = hand * (first + i * pitch);
        // they stir a little in the draft
        float swing = (1.0 - u.reduceMotion) * 0.012
                    * sin(6.28318 * (clock * 0.25 + hearthHash(int2(int(i), which)))) * (1.0 + st[kHearthFlare]);
        float2 q = p - float2(hx, 0.784);
        q = rot2(q, swing);
        col = hearthStocking(col, q, -hand, which, aa, lamp, power * exp(-(fabs(hx) - halfW) * 1.8));
    }

    return hearthGarland(col, p, aa, lamp, power, bands, st, u);
}

fragment float4 holidaysFragment(FSQuadOut in [[stage_in]],
                                 constant VizUniforms& u [[buffer(0)]],
                                 constant float* bands [[buffer(1)]],
                                 constant float* st [[buffer(3)]]) {
    float aspect = u.resolution.x / max(u.resolution.y, 1.0);
    float aa = 1.1 / max(u.resolution.y, 1.0);
    float2 p = float2((in.uv.x - 0.5) * aspect, in.uv.y);
    float clock = st[kHearthClock];
    float halfW = hearthHalfWidth(aspect);
    float openD = hearthOpening(p, halfW);
    bool decor = u.p[kHolidaysDecor] > 0.5;

    // All the light in the picture is the fire's, so the whole room moves with
    // it: a slow swell from `glow`, the kick on top, and a flutter that is
    // there even in silence.
    float flutter = 0.10 * u.p[kHolidaysFlicker] * (1.0 - 0.6 * u.reduceMotion)
                  * hearthNoise(float2(2.5, -clock * 3.5));
    float power = u.p[kHolidaysFirelight]
                * (0.50 + 0.66 * st[kHearthGlow] + 0.38 * st[kHearthFlare] + flutter)
                * mix(0.75, 1.15, clamp(u.p[kHolidaysHeight] - 0.4, 0.0, 1.0));
    float3 lamp = hearthLight(p.x, clock, u);

    float3 col = float3(0.0);
    if (openD < aa) {
        col = hearthFirebox(p, halfW, aa, lamp, power, st, u);
    }
    if (openD > -aa) {
        float3 room = hearthRoom(p, halfW, aspect, openD, aa, lamp, power, decor, bands, st, u);
        col = mix(room, col, aaFill(openD, aa));
    }
    col = hearthAndiron(col, p, halfW * 0.50, aa, lamp, power);

    // Lens: a warm veil of the fire over everything near it, then the corners
    // falling away.
    float2 v = p - float2(0.0, 0.34);
    col += lamp * power * 0.020 * exp(-dot(v, v) * 3.2);
    float2 c = float2(p.x / max(aspect * 0.5, 0.1), (in.uv.y - 0.44) * 1.75);
    col *= 1.0 - 0.52 * smoothstep(0.45, 1.65, dot(c, c));

    // Vibrance and an exposure curve, like Bars: this is a lit room, and the
    // S-curve the glowing visualizers end with would crush the brick to black.
    float luma = dot(col, float3(0.299, 0.587, 0.114));
    col = max(mix(float3(luma), col, 1.12), 0.0);
    col = 1.0 - exp(-col * 1.55);
    // Dither: the plaster and the soot are long dark gradients, which band.
    int2 px = int2(in.position.xy);
    col += (hearthHash(px + int(u.frame) % 64 * 131) - 0.5) / 160.0;
    col *= smoothstep(0.0, 1.0, u.intro);
    return float4(col, 1.0);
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
                                          constant float* st [[buffer(3)]]) {
    HearthSparkOut out;
    out.position = float4(2.0, 2.0, 0.0, 1.0);      // off screen until proven lit
    out.local = float2(0.0);
    out.p = float2(0.0);
    out.color = float3(0.0);

    float aspect = u.resolution.x / max(u.resolution.y, 1.0);
    float halfW = hearthHalfWidth(aspect);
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

    float fireW = halfW * 0.72;
    float2 from = float2(clamp(originX + (h.x * 2.0 - 1.0) * spread, -0.92, 0.92) * fireW,
                         0.260 + 0.090 * h.y);
    float2 vel = float2((h.z - 0.5) * launch * 0.95, launch * (0.35 + 0.95 * h.w) * (0.6 + 0.5 * strength));
    float2 at = hearthSparkPath(age, from, vel, h);
    float2 was = hearthSparkPath(max(age - 0.022, 0.0), from, vel, h);

    // Stretch along the path, like a shutter left open.
    float2 streak = at - was;
    float len = length(streak);
    float2 dir = len > 1e-5 ? streak / len : float2(0.0, 1.0);
    float size = (0.0021 + 0.0020 * h.y) * (1.0 - 0.45 * age / life) * 2.2;
    float2 corner = float2(float(vid & 1u), float(vid >> 1)) * 2.0 - 1.0;
    float2 pos = at - streak * 0.5
               + dir * corner.y * (size + len * 0.6)
               + float2(dir.y, -dir.x) * corner.x * size;

    HearthHue hue = hearthHue(hearthSide(float2(from.x, 0.3), clock), 0.3 + from.x, u);
    float cool = age / life;
    float gutter = 0.70 + 0.30 * sin(age * (30.0 + 30.0 * h.x) + h.z * 6.28318);
    float bright = (1.0 - cool) * (1.0 - cool) * smoothstep(0.05, 0.20, age) * gutter
                 * strength * (0.75 + 0.75 * clamp(amount - 0.5, 0.0, 1.5));
    out.color = mix(hue.core, hue.body, smoothstep(0.0, 0.55, cool)) * bright * 1.9
              * smoothstep(0.0, 1.0, u.intro);
    out.local = corner;
    out.p = pos;
    out.position = float4(pos.x / (0.5 * aspect), pos.y * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

fragment float4 holidaysSparkFragment(HearthSparkOut in [[stage_in]],
                                      constant VizUniforms& u [[buffer(0)]]) {
    float aspect = u.resolution.x / max(u.resolution.y, 1.0);
    float r2 = dot(in.local, in.local);
    float a = (exp(-r2 * 9.0) + 0.30 * exp(-r2 * 2.6)) * smoothstep(1.0, 0.55, r2);
    // They go up the chimney, so the wall has to hide them.
    a *= smoothstep(0.0, -0.012, hearthOpening(in.p, hearthHalfWidth(aspect)));
    return float4(in.color * a, 0.0);
}
