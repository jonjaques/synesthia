// Bars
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
// Four conventions make the rest of this file readable:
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

#include "Shared.h"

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
