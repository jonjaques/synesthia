// Pulsar: the last beats as ridgelines, one behind the other, in the manner of H. Craft's plot of the
// pulsar CP 1919 from 1970. The lines stand still, and the music runs back through them.
//
// A kernel, one pass and the finish:
//
//  1. pulsarShapeKernel: how high every line is at every column, and its light. A point costs some
//     lookups in the past of the spectrum and some noise, and there are 74,000 of them, not millions.
//  2. The lines, from the last to the first, each a strip along its curve and black from there down to
//     where it would lie without any sound. That black hides whatever is behind. The strip only says
//     where a line can be. Its pixels work out how far they are from the curve, so it is as
//     smooth as it gets and needs no samples and no depths.
//  3. HDRFinish: a little glow, film curve, canvas.
//
// PulsarChart.swift knows which moment of the music every line shows.

#include "Shared.h"

// Option slots, mirroring PulsarVisualizer.Opt.
constant int kPulsarColor = 3;

// Mirrored by PulsarChart.Line, which says what is in it.
struct PulsarLine {
    float row, ago, span, wide, loud;
    float lift, accent, color;
    half2 forms, part;
    float still;
};
static_assert(sizeof(PulsarLine) == 44, "PulsarLine must stay like PulsarChart.Line");

// Mirrored by PulsarChart.Frame.
struct PulsarFrame {
    float4 waves, waveLight;
    float4 paper, accent0, accent1, accent2;
    float flood, floodLight;
    float lines, columns, step, weight;
    float front, spread, zoom, reach, tall;
    float light, dark, now;
};
static_assert(sizeof(PulsarFrame) == 160, "PulsarFrame must stay like PulsarChart.Frame");

constant float kPulsarDepth = 0.5;    // how much further away the last line is than the first, which is at 1
constant int kPulsarMargin = 2;       // columns outside of the picture, on either side
constant int kPulsarCircle = 1024;    // PulsarChart.circle

// ---- The shape of a line

// Smooth noise over a line and from one moment to the next. `often` cells to a beat, and it is the same
// again after a circle.
static float pulsarNoise(float x, float row, int often) {
    float s = row * float(often);
    int2 i = int2(floor(float2(x, s)));
    int above = (i.y + 1) % (kPulsarCircle * often);
    float2 f = fract(float2(x, s));
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(scatter(i), scatter(i + int2(1, 0)), f.x),
               mix(scatter(int2(i.x, above)), scatter(int2(i.x + 1, above)), f.x), f.y);
}

// The same with a crest where it is highest, that is as round as `round` says. With none at all every
// mountain ends in a corner, or in two with a table between them.
static float pulsarCrest(float x, float row, int often, float round) {
    float away = 2.0 * pulsarNoise(x, row, often) - 1.0;
    float most = sqrt(1.0 + round * round), n = (most - sqrt(away * away + round * round)) / (most - round);
    return n * n;
}

// A band as a line shows it: the loudest of all that falls between it and the one behind, or a hi-hat
// would go through between two of them. The front line has what is heard right now.
//
// `bandAt` and `bandAgo` go straight from one of the 64 bands to the next, and a line as large as this
// shows every corner. So this is a cubic B-spline through them, which is two of their samples with the right
// weights (C. Sigg and M. Hadwiger, GPU Gems 2, chapter 20).
static float pulsarHeard(constant VizUniforms& u, constant float* bands, texture2d<float> past, float now,
                         PulsarLine line, float where) {
    float band = saturate(where) * 63.0, i = floor(band), t = band - i, r = 1.0 - t;
    float w0 = r * r * r / 6.0, w1 = 2.0 / 3.0 - t * t + 0.5 * t * t * t, w3 = t * t * t / 6.0;
    float low = w0 + w1, high = 1.0 - low;
    float a = (i - 1.0 + w1 / low) / 63.0, b = (i + 1.0 + w3 / high) / 63.0;
    float v = 0.0;
    for (int k = 0; k < 4; k++) {
        float ago = line.ago + line.span * 0.25 * float(k);
        v = max(v, low * bandAgo(past, now, a, ago) + high * bandAgo(past, now, b, ago));
    }
    float front = low * bandAt(bands, a) + high * bandAt(bands, b);
    v = mix(front, v, smoothstep(0.0, 0.0625, line.ago));
    // Below 1 only the root of the Sensitivity, because pulsarRise takes nearly the square of this. A fifth of
    // it left a twentieth of the mountains, and it looked as if nobody were listening any more.
    return u.sensitivity < 1.0 ? saturate(v) * sqrt(u.sensitivity) : heard(u, v, 2.0);
}

// How high a line rises where it shows the place `t` of the spectrum, from 0 to 1, if that is `v` loud, and
// how much it shines there. x is where it is in the world, for the fine structure: hills of bass, crags of
// the middle and needles of treble. Hills and crags last a beat, so that it is the same mountain on four
// lines. When they changed twice as often, no two lines had their peaks in the same place, and all one saw
// was a net.
static float2 pulsarRise(float v, float t, float x, float row) {
    float bass = 1.0 - smoothstep(0.22, 0.42, t), treble = smoothstep(0.56, 0.72, t);
    float middle = 1.0 - bass - treble;
    float hills = pulsarCrest(x * 4.6 + 31.0, row, 1, 0.4), crags = pulsarCrest(x * 7.5 + 97.0, row, 1, 0.3);
    float needles = pulsarCrest(x * 24.0 + 211.0, row, 2, 0.12);
    float shape = bass * (0.12 + 0.72 * hills + 0.36 * crags * (0.3 + hills))
                + middle * (0.05 + 0.34 * hills + 0.50 * crags + 0.10 * needles * crags)
                + treble * (0.03 + 0.25 * crags + 0.85 * needles);
    // About as loud as it gets there. Music has less of the high notes.
    float loud = v / mix(0.72, 0.27, smoothstep(-0.10, 0.80, t));
    loud = pow(loud / sqrt(sqrt(1.0 + pow(loud, 4.0))), 1.9) * 1.1;
    return loud * float2(shape * (0.45 * bass + 0.24 * middle + 0.21 * treble),
                         0.85 * bass + 0.28 * middle + 0.90 * treble + 0.95 * shape);
}

kernel void pulsarShapeKernel(constant VizUniforms& u [[buffer(0)]],
                              constant float* bands [[buffer(1)]],
                              constant PulsarFrame& f [[buffer(3)]],
                              constant PulsarLine* lines [[buffer(4)]],
                              texture2d<float> past [[texture(0)]],
                              texture2d<float, access::write> curves [[texture(1)]],
                              texture2d<half, access::write> lights [[texture(2)]],
                              uint2 at [[thread_position_in_grid]]) {
    PulsarLine line = lines[at.y];
    float d = float(at.y) / f.lines, per = 1.0 / (1.0 + kPulsarDepth * d);
    float aspect = u.resolution.x / u.resolution.y;
    float across = ((float(at.x) - float(kPulsarMargin)) * f.step / u.resolution.x * 2.0 - 1.0) * aspect;
    float x = across / (per * f.zoom);          // in the world, where the front line is at its true size
    float out = abs(x) / f.reach;               // 1 where the music ends at most
    // The ridge wanders a little on its way, and no two lines have their peaks in the same places.
    float side = x - 0.16 * f.reach * (pulsarNoise(3.0, line.row, 1) - 0.5);
    float place = side / (f.reach * line.wide);
    float warp = 0.09 * (pulsarNoise(x * 3.1 + 57.0, line.row, 1) - 0.5);
    // Round in the middle, or every line has a corner there. It is always above 0.
    float a = length(float2(place, 0.046)) + warp;
    float ends = 1.0 - smoothstep(0.88, 1.0, a);

    // Three arrangements: a massif with the bass in the middle, a valley with the bass on both sides, and a
    // slope from the bass on the left to the treble on the right.
    float2 rise = 0.0;
    if (ends > 0.0) {
        float2 forms = float2(line.forms), part = float2(line.part);
        float3 shares = float3(1.0 - forms.x - forms.y, forms);
        float3 places = saturate(float3(a * (0.65 + 0.43 * a), 1.0 - a / 0.84, 0.5 + 0.54 * (place + warp)));
        places = mix(part.x, part.y, places);
        for (int i = 0; i < 3; i++) {
            if (shares[i] <= 0.004) continue;
            float v = pulsarHeard(u, bands, past, f.now, line, places[i]);
            rise += shares[i] * pulsarRise(v, places[i], x, line.row);
        }
    }
    rise *= ends * smoothstep(31.5, 27.0, line.ago);

    // Loud and quiet parts are told apart by this alone where nobody listens for the beat, because the
    // automatic gain lifts the bands of a break to where those of a chorus are.
    rise *= mix(float2(0.42, 0.34), float2(1.0), line.loud);

    // The ridge of a Drop.
    float crest = 0.45 + 0.55 * pulsarCrest(x * 4.1 + 7.0, line.row, 1, 0.3)
                + 0.30 * pulsarCrest(x * 12.0, line.row, 2, 0.2);
    float strong = min(0.05 + 0.95 * u.sensitivity, 1.0);
    rise += float2(0.42, 1.0) * strong * line.lift * (1.0 - smoothstep(0.55, 1.0, out)) * crest;

    // In silence it records the star that gave it its name, as on the sleeve: a few peaks in the middle.
    if (line.still > 0.0) {
        float among = exp(-pow(side / 0.40, 4.0)), peaks = pulsarCrest(x * 6.5 + 11.0, line.row, 6, 0.25);
        peaks = 0.10 + 0.75 * peaks + 0.35 * pulsarCrest(x * 17.0 + 5.0, line.row, 6, 0.12) * (0.3 + peaks);
        rise += line.still * among * peaks * float2(0.17, 0.62);
    }
    float height = rise.x * f.tall;

    // A hand that isn't quite steady.
    float rest = 0.005 * pulsarNoise(x * 24.0, float(at.y) * 7.0, 1);
    float y = f.front + f.spread * (1.0 - per) + (height + rest) * per * f.zoom;
    curves.write(float4((0.5 - 0.5 * y) * u.resolution.y), at);

    // What is flat is dark, and what rises shines.
    float shine = pow(smoothstep(0.02, 1.0, rise.y), 1.6);
    float frame = 1.0 - smoothstep(0.80, 1.12, abs(across) / aspect * 1.02);
    float3 accent = (line.color < 0.5 ? f.accent0 : line.color < 1.5 ? f.accent1 : f.accent2).rgb;
    // Beyond 1, Color gets to all the peaks.
    float colored = max(line.accent * smoothstep(0.02, 0.30, rise.y), smoothstep(0.3, 0.5, line.lift));
    colored = saturate(colored * u.p[kPulsarColor]);
    colored = max(colored, 0.8 * (u.p[kPulsarColor] - 1.0) * smoothstep(0.10, 0.70, rise.y));
    float3 color = mix(f.paper.rgb, accent, colored);

    // Light that sets out from the middle of the front line on every beat. Before a Drop it goes down with
    // the rest, or it would light up the whole dark picture.
    float way = length(float2(x / f.reach * 0.35, d));
    float wave = 0.0;
    for (int i = 0; i < 4; i++) wave += f.waveLight[i] * exp(-pow((way - f.waves[i]) / 0.10, 2.0));
    wave *= 1.0 - 0.75 * f.dark;
    // Before a Drop the dark comes from the back and leaves the lines in front. What is in color keeps the
    // most.
    float dark = mix(0.76, 0.35, colored) * f.dark * smoothstep(0.02, 0.16, d);
    float ring = 0.10 * min(u.sensitivity, 1.0) + 4.6 * shine * (1.0 - 0.7 * shine);
    float body = (0.045 + 0.95 * shine) * (1.0 - dark) + wave * ring
               + mix(0.2, 0.9, colored) * line.lift * shine;
    // Bright lines side by side are stripes, so only the front ones are white. Behind them all peaks are as
    // bright as they can be without counting as one, which is a tenth of white, however high they are. So one
    // can follow every beat to the last line. The bars stay in color, and there are no more than five.
    float light = body * mix(1.4 * exp(-pow(d / 0.112, 2.0)), mix(0.8, 0.3, d), line.lift * line.lift)
                + mix(0.10, 0.28, colored) * body / (body + 0.16) * smoothstep(0.0, 0.2, d);
    // After it, the light runs to the last line and stays on all of them for a while.
    light += strong * f.floodLight * (1.0 - smoothstep(f.flood - 0.25, f.flood, d)) * (0.015 + 0.55 * shine);
    light *= f.light;
    light *= frame;
    // How much thicker it is where it is in color.
    lights.write(half4(half3(color * light), half(mix(1.0, f.paper.w, saturate(line.accent - line.lift)))), at);
}

// ---- The lines

struct PulsarStrip {
    float4 position [[position]];
    // The same for all of a line. They could be `flat`, but then an M6 with macOS 27.2.1 left out stretches
    // of some lines, other ones in every run.
    float line [[center_no_perspective]];
    float isSkirt [[center_no_perspective]];
};

vertex PulsarStrip pulsarLineVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant PulsarFrame& f [[buffer(3)]],
                                    texture2d<float> curves [[texture(1)]]) {
    int columns = int(f.columns) + 1, count = int(ceil(f.lines));
    PulsarStrip out;
    // The last one first.
    int line = count - 1 - int(iid);
    out.line = float(line);
    bool isSkirt = int(vid) >= 2 * columns;
    out.isSkirt = isSkirt;
    // Along the curve to the right, and with the skirt back to the left.
    int v = int(vid) - (isSkirt ? 2 * columns : 0);
    int column = isSkirt ? columns - 1 - v / 2 : v / 2, side = (v & 1) + (isSkirt ? 1 : 0);
    float d = out.line / f.lines, per = 1.0 / (1.0 + kPulsarDepth * d);
    float y0 = curves.read(uint2(column + kPulsarMargin - 1, line)).x;
    float y1 = curves.read(uint2(column + kPulsarMargin, line)).x;
    float y2 = curves.read(uint2(column + kPulsarMargin + 1, line)).x;
    float pad = f.weight * per * f.paper.w + 1.5;
    float foot = (0.5 - 0.5 * (f.front + f.spread * (1.0 - per))) * u.resolution.y + pad;
    float y = side == 0 ? min3(y0, y1, y2) - pad
            : side == 1 ? min(max3(y0, y1, y2) + pad, foot + pad) : foot + pad;
    float2 at = float2(float(column) * f.step, y) / u.resolution;
    out.position = float4(at.x * 2.0 - 1.0, 1.0 - 2.0 * at.y, 0.0, 1.0);
    return out;
}

static float pulsarSegment(float2 p, float2 a, float2 b) {
    float2 pa = p - a, ba = b - a;
    return length(pa - ba * saturate(dot(pa, ba) / dot(ba, ba)));
}

// How much of a pixel is on a line that is `half_` wide to either side, if its middle is `away` from it. No
// line is thinner than a pixel. It gets dimmer instead.
static float pulsarStroke(float away, float half_) {
    float wide = max(half_, 0.5);
    return saturate(wide + 0.5 - away) * min(half_ / wide, 1.0);
}

// Light in the first three, and in the fourth how much of what is behind it hides.
fragment float4 pulsarLineFragment(PulsarStrip in [[stage_in]],
                                   constant PulsarFrame& f [[buffer(3)]],
                                   texture2d<float> curves [[texture(1)]],
                                   texture2d<half> lights [[texture(2)]]) {
    if (in.isSkirt > 0.5) return float4(0.0, 0.0, 0.0, 1.0);
    float2 p = in.position.xy;
    float place = p.x / f.step;
    int column = int(place);
    uint at = uint(column + kPulsarMargin), line = uint(in.line + 0.5);
    float y0 = curves.read(uint2(at - 1, line)).x, y1 = curves.read(uint2(at, line)).x;
    float y2 = curves.read(uint2(at + 1, line)).x, y3 = curves.read(uint2(at + 2, line)).x;
    float x1 = float(column) * f.step;
    float2 p0 = float2(x1 - f.step, y0), p1 = float2(x1, y1);
    float2 p2 = float2(x1 + f.step, y2), p3 = float2(x1 + 2.0 * f.step, y3);
    float away = min3(pulsarSegment(p, p0, p1), pulsarSegment(p, p1, p2), pulsarSegment(p, p2, p3));
    float per = 1.0 / (1.0 + kPulsarDepth * float(line) / f.lines);
    half4 light = mix(lights.read(uint2(at, line)), lights.read(uint2(at + 1, line)), half(fract(place)));
    float half_ = f.weight * per * light.a;
    float on = pulsarStroke(away, half_);
    float hides = p.y > mix(y1, y2, fract(place)) ? 1.0 : saturate(max(half_, 0.5) + 0.5 - away);
    // Like the beam of an oscilloscope: the faster it goes up or down, the less light it leaves on the way.
    float slope = mix(y2 - y0, y3 - y1, fract(place)) * 0.5 / f.step;
    float beam = rsqrt(1.0 + slope * slope);
    float last = saturate(f.lines - float(line));
    return float4(float3(light.rgb) * on * beam * last, hides);
}
