// Ink: watercolor on wet paper, painted by five brushes that hear a part of the spectrum each.

#include "Shared.h"
#include "MildRed.h"

// Flow, Pigment and Swirl are in what InkHand says already.
constant int kInkPaper = 2;

// Mirrored by InkHand.Step.
struct InkStep {
    float2 page;      // the shorter side is 1
    float flow;       // how far the water goes in this step, in seconds
    float swirl;
    float pushes;     // how many there are
    float glides;     // how much of its speed the water keeps
    float spread;     // how far wet pigment creeps into the paper
    float sinks;      // how much of the pigment settles in a step …
    float dries;      // … how much of the water is left …
    float fades;      // … and how much of what has settled goes
    float ahead;      // the time since this step, in steps
    float number;     // of the step, for its noise
};

static_assert(sizeof(InkStep) == 48 && alignof(InkStep) == 8, "InkStep must stay like InkHand.Step");

// Mirrored by InkHand.Push.
struct InkPush {
    float2 at;
    float2 toward;    // how fast the water should be there …
    float radius;
    float grip;       // … and how much of the way it gets to that in a step
    float spin;
    float gush;       // how much water comes up there, in areas per second
};

// Mirrored by InkHand.Mark.
struct InkMark {
    float2 from;
    float2 to;
    float radius;
    float soft;       // a blot: how wide its edge is
    float ink;
    float water;
    float4 pigment;   // what it takes away of red, green and blue
    float kind;       // 0 a brush, 1 a blot
    float along;      // the way that the brush has come so far
    float seed;
    float dry;        // how much of it settles at once
};

static_assert(sizeof(InkPush) == 32 && sizeof(InkMark) == 64, "These are in InkHand.swift as well");

constant float kInkHold = 4.0;      // how much the paper holds fast water back
constant float kInkCreep = 0.0024;  // how far water creeps in a step, on the page
constant float kInkEddy = 5.0;      // how wide the eddies are that get their speed back, in cells
constant float kInkRim = 0.0055;    // how wide the rim of a dry stain is, on the page

constexpr sampler inkSampler(filter::linear, address::clamp_to_edge);

// ---- The water
//
// J. Stam, "Stable Fluids" (1999): let the velocity carry itself along, add what pushes, and take out
// whatever would pile up somewhere. The grid is coarse, because water is smooth.

static inline float inkTurn(texture2d<float> water, float2 uv, float2 cell) {
    float right = water.sample(inkSampler, uv + float2(cell.x, 0.0)).y;
    float left = water.sample(inkSampler, uv - float2(cell.x, 0.0)).y;
    float below = water.sample(inkSampler, uv + float2(0.0, cell.y)).x;
    float above = water.sample(inkSampler, uv - float2(0.0, cell.y)).x;
    return right - left - below + above;
}

kernel void inkPushKernel(constant InkStep& step [[buffer(0)]],
                          constant InkPush* pushes [[buffer(1)]],
                          texture2d<float> water [[texture(0)]],
                          texture2d<float, access::write> out [[texture(1)]],
                          uint2 id [[thread_position_in_grid]]) {
    float2 size = float2(out.get_width(), out.get_height()), cell = 1.0 / size;
    float2 uv = (float2(id) + 0.5) * cell;
    float2 v = water.sample(inkSampler, uv).xy;
    v = water.sample(inkSampler, uv - v * step.flow / step.page).xy;

    // Eddies die in a grid as coarse as this. R. Fedkiw, J. Stam and H. W. Jensen, "Visual Simulation of
    // Smoke" (2001), give them back what they lose. Only to those that are several cells wide: from one
    // cell to the next it is the grid itself that turns, and every edge got a row of equal teeth.
    float2 wide = kInkEddy * cell;
    float turn = inkTurn(water, uv, wide) / kInkEddy;
    float2 rise = float2(abs(inkTurn(water, uv + float2(wide.x, 0.0), wide)) -
                             abs(inkTurn(water, uv - float2(wide.x, 0.0), wide)),
                         abs(inkTurn(water, uv + float2(0.0, wide.y), wide)) -
                             abs(inkTurn(water, uv - float2(0.0, wide.y), wide)));
    rise /= length(rise) + 1e-4;
    v += float2(rise.y, -rise.x) * turn * 0.11 * step.swirl;

    float2 p = (uv - 0.5) * step.page;
    for (int i = 0; i < int(step.pushes); i++) {
        constant InkPush& push = pushes[i];
        float2 d = (p - push.at) / push.radius;
        float near = exp(-dot(d, d));
        v += ((push.toward - v) * push.grip + float2(-d.y, d.x) * push.spin) * near;
    }
    // The faster it is, the more the paper holds it back. A narrow whirl that turns several times a second
    // would flash with whatever is in it.
    out.write(float4(v * step.glides / (1.0 + kInkHold * step.flow * length(v)), 0.0, 0.0), id);
}

static inline float2 inkWaterAt(texture2d<float> water, int2 at) {
    int2 last = int2(water.get_width(), water.get_height()) - 1;
    return water.read(uint2(clamp(at, int2(0), last))).xy;
}

// Outside of the page the pressure is 0, so water can leave it.
static inline float inkPressureAt(texture2d<float> pressure, int2 at) {
    bool isOutside = any(at < 0) || any(at >= int2(pressure.get_width(), pressure.get_height()));
    return isOutside ? 0.0 : pressure.read(uint2(at)).x;
}

// What piles up, less what is meant to: a blot brings water of its own, and that has to go somewhere.
kernel void inkPilesKernel(constant InkStep& step [[buffer(0)]],
                           constant InkPush* pushes [[buffer(1)]],
                           texture2d<float> water [[texture(0)]],
                           texture2d<float, access::write> piles [[texture(1)]],
                           uint2 id [[thread_position_in_grid]]) {
    int2 at = int2(id);
    float across = inkWaterAt(water, at + int2(1, 0)).x - inkWaterAt(water, at - int2(1, 0)).x;
    float down = inkWaterAt(water, at + int2(0, 1)).y - inkWaterAt(water, at - int2(0, 1)).y;
    float pile = 0.5 * (across + down);
    float2 size = float2(piles.get_width(), piles.get_height());
    float2 p = ((float2(id) + 0.5) / size - 0.5) * step.page;
    for (int i = 0; i < int(step.pushes); i++) {
        constant InkPush& push = pushes[i];
        if (push.gush <= 0.0) { continue; }
        float2 d = (p - push.at) / push.radius;
        pile -= push.gush * exp(-dot(d, d)) / (M_PI_F * push.radius * push.radius) * step.page.y / size.y;
    }
    piles.write(float4(pile), id);
}

// Two looks in one. A look at the pressure takes the mean of four neighbors, so after two of them a cell has
// something of eight others and of itself, and of what piles up next to it.
constant int3 kInkAround[13] = {
    int3(0, 0, 4), int3(1, 1, 2), int3(1, -1, 2), int3(-1, 1, 2), int3(-1, -1, 2),
    int3(2, 0, 1), int3(-2, 0, 1), int3(0, 2, 1), int3(0, -2, 1),
    int3(1, 0, 0), int3(-1, 0, 0), int3(0, 1, 0), int3(0, -1, 0),
};

kernel void inkPressureKernel(texture2d<float> pressure [[texture(0)]],
                              texture2d<float> piles [[texture(1)]],
                              texture2d<float, access::write> out [[texture(2)]],
                              uint2 id [[thread_position_in_grid]]) {
    int2 at = int2(id);
    float around = 0.0;
    for (int i = 0; i < 9; i++) {
        around += float(kInkAround[i].z) * inkPressureAt(pressure, at + kInkAround[i].xy);
    }
    float pile = 4.0 * piles.read(id).x;
    for (int i = 9; i < 13; i++) { pile += inkPressureAt(piles, at + kInkAround[i].xy); }
    out.write(float4((around - pile) / 16.0), id);
}

kernel void inkEvenKernel(texture2d<float> water [[texture(0)]],
                          texture2d<float> pressure [[texture(1)]],
                          texture2d<float, access::write> out [[texture(2)]],
                          uint2 id [[thread_position_in_grid]]) {
    int2 at = int2(id);
    float across = inkPressureAt(pressure, at + int2(1, 0)) - inkPressureAt(pressure, at - int2(1, 0));
    float down = inkPressureAt(pressure, at + int2(0, 1)) - inkPressureAt(pressure, at - int2(0, 1));
    out.write(float4(water.read(id).xy - 0.5 * float2(across, down), 0.0, 0.0), id);
}

// ---- The pigment
//
// Two layers, after C. Curtis et al., "Computer-Generated Watercolor" (1997). `wet` is what floats in the
// water: how much it absorbs of red, green and blue, and how much water there is. `stain` is what has
// settled.

// Pigment floats as long as there is water, and stays where it dries. `way` is how far the water goes in a
// step, and a fast one takes along what little there is. Otherwise the last of a wet stain stayed behind, a
// strip of it at every step, and those were a net of fine lines.
static inline float inkMoves(float wetness, float2 way) {
    return smoothstep(0.02, 0.16, wetness * (1.0 + 4.0 * max(length(way) / kInkCreep - 1.0, 0.0)));
}

struct InkLayers {
    float4 wet [[color(0)]];
    float4 stain [[color(1)]];
};

// Catmull-Rom with five reads instead of sixteen, after J. Jimenez.
static inline float4 inkSharp(texture2d<float> t, float2 uv) {
    float2 size = float2(t.get_width(), t.get_height()), p = uv * size - 0.5;
    float2 i = floor(p) + 0.5, f = fract(p);
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f)), w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f), w12 = w1 + w2;
    float2 a = (i - 1.0) / size, b = (i + w2 / w12) / size, c = (i + 2.0) / size;
    float4 sum = t.sample(inkSampler, float2(b.x, a.y)) * w12.x * w0.y +
                 t.sample(inkSampler, float2(a.x, b.y)) * w0.x * w12.y +
                 t.sample(inkSampler, b) * w12.x * w12.y +
                 t.sample(inkSampler, float2(c.x, b.y)) * w3.x * w12.y +
                 t.sample(inkSampler, float2(b.x, c.y)) * w12.x * w3.y;
    return sum / (w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y);
}

fragment InkLayers inkFlowFragment(FSQuadOut in [[stage_in]],
                                   constant InkStep& step [[buffer(0)]],
                                   texture2d<float> wet [[texture(0)]],
                                   texture2d<float> stain [[texture(1)]],
                                   texture2d<float> water [[texture(2)]],
                                   texture2d<float> paper [[texture(3)]]) {
    float2 size = float2(wet.get_width(), wet.get_height()), uv = in.position.xy / size;
    float tooth = paper.sample(inkSampler, uv).x;

    // Pigment goes where the water goes, as long as there is some.
    float2 v = water.sample(inkSampler, uv).xy;
    float2 middle = uv - 0.5 * step.flow * v / step.page;
    float2 way = step.flow * water.sample(inkSampler, middle).xy;
    float2 back = uv - way / step.page;
    float wetness = max(wet.sample(inkSampler, back).a, wet.sample(inkSampler, uv).a);
    float moves = inkMoves(wetness, way);
    way *= moves;
    // Nothing comes in from beyond the edge, or it would bring clean water and a straight line with it.
    float2 away = uv - 0.5, inside = smoothstep(0.0, 0.05, (0.5 - abs(away)) * step.page);
    float2 stays = way * select(float2(0.0), 1.0 - inside, way * away < 0.0);
    // What lies there is drawn out toward the middle, and straight unless something bends it.
    way += stays.yx * 3.0 * (vnoise(uv * step.page * 26.0) - 0.5) - stays;

    // Wet paper hands water on to where there is less of it, further along some fibers than along others.
    // What one place loses the next one gets, or a stain would grow out of nothing.
    float2 from = uv - way / step.page;
    float4 c = max(inkSharp(wet, from), 0.0), here = c;
    float2 reach = kInkCreep / step.page;
    float2 slope = 0.0;
    for (int side = 0; side < 4; side++) {
        float2 to = side < 2 ? float2(side == 0 ? 1.0 : -1.0, 0.0) : float2(0.0, side == 2 ? 1.0 : -1.0);
        float4 there = wet.sample(inkSampler, from + to * reach);
        // In a puddle everything is wet already. Without a limit it would hand on more than it has.
        float gain = min(there.a, 0.8) - min(here.a, 0.8);
        float fiber = paper.sample(inkSampler, uv + 0.5 * to * reach).z;
        c += (gain > 0.0 ? there : here) * gain * step.spread * fiber;
        slope += to * there.a;
    }
    c = max(c, 0.0);

    // What settles: nearly all of it once the water is gone, and before that some at the edge.
    float edge = length(slope) / (c.a + 0.05);
    float share = saturate(step.sinks * (0.2 + 1.5 * smoothstep(0.1, 0.9, edge) * moves +
                                         14.0 * (1.0 - smoothstep(0.02, 0.12, c.a))) * (1.3 - 0.6 * tooth));
    float4 old = stain.sample(inkSampler, uv);
    // It fades, and faster where a lot of it lies, or the page would fill up and turn brown.
    float much = dot(old.rgb + c.rgb, float3(0.333));
    float fades = step.fades * (1.0 + 2.6 * smoothstep(0.45, 1.8, much) + 3.0 * smoothstep(1.6, 3.2, much));
    // Sixteen-bit floats would round so slow a change away, so chance does the rounding.
    float chance = scatter(int2(in.position.xy) + int2(int(step.number) * 71, int(step.number) * 113)) - 0.5;
    InkLayers out;
    // The light comes from the upper left, and water that rises toward it shines.
    float shine = saturate(-(slope.x + slope.y) * 0.8 - 0.05);
    out.stain = float4(old.rgb * (1.0 - fades + chance * 0.0009) + c.rgb * share, shine);
    // On a Drop the page is washed, but not the strokes that fall onto it at that moment.
    out.wet = float4(c.rgb * (1.0 - share) * (1.0 - min(fades, 5.0 * step.sinks)), c.a * step.dries);
    return out;
}

struct InkMarkOut {
    float4 position [[position]];
    float2 p;                         // on the page
    float2 from [[flat]];
    float much [[flat]];
    uint mark [[flat]];
};

vertex InkMarkOut inkMarkVertex(uint corner [[vertex_id]], uint mark [[instance_id]],
                                constant InkStep& step [[buffer(0)]],
                                constant InkMark* marks [[buffer(1)]],
                                texture2d<float> water [[texture(0)]]) {
    constant InkMark& m = marks[mark];
    InkMarkOut out;
    out.from = m.from;
    out.much = 1.0;
    if (m.kind < 0.5) {
        // The water has carried the end of the last step on. Wet paint that goes on where that was, and not
        // where it is, leaves a rung behind at every step. So it gets the way of the brush over the water,
        // and somewhat more ink where that is short, because the brush goes with the water.
        float2 v = water.sample(inkSampler, m.from / step.page + 0.5, level(0)).xy;
        float2 drift = step.flow * v;
        drift *= inkMoves(m.water, drift);
        out.from += drift;
        out.much = min(length(m.to - m.from) / max(length(m.to - out.from), 1e-6), 2.0);
    }
    float reach = m.radius * (m.kind > 0.5 ? 1.5 : 1.1);
    float2 low = min(min(m.from, m.to), out.from) - reach, high = max(max(m.from, m.to), out.from) + reach;
    out.p = float2(corner & 1 ? high.x : low.x, corner & 2 ? high.y : low.y);
    float2 q = 2.0 * out.p / step.page;
    out.position = float4(q.x, -q.y, 0.0, 1.0);
    out.mark = mark;
    return out;
}

// How much of its way a round brush has been over a spot, and how far to its side that is. Added up over the
// steps that is a stroke without seams, however fast it went.
static inline float2 inkSwept(float2 p, float2 from, float2 to, float radius) {
    float2 d = p - from, way = to - from;
    float far = max(length(way), 1e-5);
    way /= far;
    float x = dot(d, way), y = (d.x * way.y - d.y * way.x) / radius;
    float reach = radius * sqrt(max(1.0 - y * y, 0.0));
    return float2((clamp(far - x, -reach, reach) - clamp(-x, -reach, reach)) / (2.0 * radius), y);
}

fragment InkLayers inkMarkFragment(InkMarkOut in [[stage_in]],
                                   constant InkStep& step [[buffer(0)]],
                                   constant InkMark* marks [[buffer(1)]]) {
    constant InkMark& m = marks[in.mark];
    float amount, stays;
    if (m.kind > 0.5) {
        // A fleck has a tail, on the side that it came from.
        float2 tail = m.from - m.to;
        float back = saturate(dot(in.p - m.to, tail) / max(dot(tail, tail), 1e-9));
        float2 d = in.p - m.to - tail * back;
        float angle = atan2(d.y, d.x), r = length(d);
        float ragged = 0.16 * (vnoise(float2(angle * 1.6 + 20.0, m.seed)) - 0.5) +
                       0.10 * (vnoise(float2(cos(angle), sin(angle)) * 3.7 + m.seed * 1.7) - 0.5);
        float edge = m.radius * (1.0 + ragged * (1.0 - 0.6 * m.dry)) *
                     (1.0 - 0.9 * sqrt(back) * saturate(length(tail) / (2.0 * m.radius)));
        amount = stays = smoothstep(edge + m.soft, edge - m.soft, r);
    } else {
        // A brush. What settles at once stays where the brush was, and the rest goes with the water.
        float2 swept = inkSwept(in.p, m.from, m.to, m.radius);
        float y = swept.y;
        stays = swept.x;
        amount = in.much * inkSwept(in.p, in.from, m.to, m.radius).x;
        // Its hairs. A dry brush touches the paper with a few of them only, and in a wet one some carry more
        // than others. Each step stamps one row of them, and the way of the brush draws that out into lines.
        // A pattern that lies still on the page gives dashes. Where the brush is narrow there is room for
        // fewer hairs, and at its very tip for none: finer than a texel they were a dotted line.
        float room = m.radius / (2.5 * fwidth(in.p.x));
        float2 across = y * min(float2(7.0, 19.0), room) + m.seed;
        float dry = 0.6 * vnoise(float2(across.x, m.along * 3.0)) +
                    0.4 * vnoise(float2(across.y, m.along * 5.0));
        float wet = 0.6 * vnoise(float2(across.x, m.along * 0.5)) +
                    0.4 * vnoise(float2(across.y, m.along * 0.7));
        float bristly = mix(0.3 + 1.4 * wet, 2.9 * smoothstep(0.51, 0.70, dry), m.dry);
        bristly = mix(1.0, bristly, smoothstep(1.0, 2.5, room));
        amount *= bristly;
        stays *= bristly;
    }
    InkLayers out;
    float3 k = m.pigment.rgb * m.ink;
    out.wet = float4(k * (1.0 - m.dry), m.water) * amount;
    out.stain = float4(k * m.dry * stays, 0.0);
    return out;
}

// Another size of the canvas: what was there, from the middle out. `pages` is the new page and the old one,
// and `size` that of the new texture.
fragment float4 inkCarryFragment(FSQuadOut in [[stage_in]], constant float4& pages [[buffer(0)]],
                                 constant float2& size [[buffer(1)]],
                                 texture2d<float> old [[texture(0)]]) {
    float2 was = float2(old.get_width(), old.get_height());
    float2 p = (in.position.xy / size - 0.5) * pages.xy;
    float4 c;
    if (all(abs(pages.xy / pages.zw * was / size - 1.0) < 0.004)) {
        // Only the longer side has changed, so a texel is as large as before and the page moves by whole
        // ones. Somebody who drags an edge gets this sixty times a second, and a filter would sharpen what it
        // has sharpened already.
        int2 at = int2(in.position.xy) - int2(size) / 2 + int2(was) / 2;
        c = old.read(uint2(clamp(at, int2(0), int2(was) - 1)));
    } else {
        c = inkSharp(old, p / pages.zw + 0.5);
    }
    // Where the page has grown nothing lies yet. What lay at the old edge would be cut off there as with a
    // ruler, so it ends a little before, along a line that wanders like the edge of a stain. Doing that again
    // on the next frame takes hardly more away.
    float2 grown = saturate((pages.xy - pages.zw) / 0.01), left = 0.5 * pages.zw - abs(p);
    float wanders = 0.02 + 0.22 * vnoise(p * 5.0 + 9.0) + 0.05 * vnoise(p * 21.0);
    float2 ends = mix(1.0, smoothstep(0.0, 0.06, left - wanders), grown);
    return c * ends.x * ends.y * float(all(left > 0.0));
}

// ---- The paper, drawn once for a size: how high it is, how the light falls on that, and how well it hands
// water on.

// K. Perlin's noise, because value noise is a weave when it lies this close.
static inline float inkBump(float2 p) {
    float2 i = floor(p), f = fract(p), w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float corner[4];
    for (int k = 0; k < 4; k++) {
        float2 at = float2(k & 1, k >> 1);
        float angle = 6.2831853 * scatter(int2(i + at));
        corner[k] = dot(float2(cos(angle), sin(angle)), f - at);
    }
    return mix(mix(corner[0], corner[1], w.x), mix(corner[2], corner[3], w.x), w.y);
}

static inline float inkTooth(float2 p) {
    float2 q = rot2(p, 0.6);
    float bumps = inkBump(q) + 0.55 * inkBump(rot2(q, 1.1) * 1.93 + 17.0) +
                  0.35 * inkBump(rot2(q, 2.3) * 3.9 + 5.0);
    return saturate(0.5 + 0.62 * bumps);
}

// `paper` is its size in pixels and on the page.
fragment float4 inkPaperFragment(FSQuadOut in [[stage_in]], constant float4& paper [[buffer(0)]],
                                 constant float& grain [[buffer(1)]]) {
    float2 p = in.position.xy / grain;
    float h = inkTooth(p);
    float2 slope = float2(inkTooth(p + float2(0.25, 0.0)) - h, inkTooth(p + float2(0.0, 0.25)) - h);
    float light = 0.5 - 1.4 * (slope.x + slope.y);
    float2 q = rot2((in.position.xy / float2(paper.xy) - 0.5) * paper.zw, 0.5);
    float fiber = vnoise(q * 46.0) * 0.65 + vnoise(rot2(q, 0.9) * 118.0 + 9.0) * 0.35;
    return float4(h, saturate(light), smoothstep(0.3, 0.75, fiber), 1.0);
}

// ---- What one sees

fragment float4 inkShowFragment(FSQuadOut in [[stage_in]],
                                constant VizUniforms& u [[buffer(0)]],
                                constant InkStep& step [[buffer(3)]],
                                texture2d<float> wet [[texture(0)]],
                                texture2d<float> stain [[texture(1)]],
                                texture2d<float> water [[texture(2)]],
                                texture2d<float> paper [[texture(3)]]) {
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float3 grain = paper.sample(inkSampler, uv).xyz;
    float rough = u.p[kInkPaper];

    // The canvas can draw more often than the water takes a step, and between two of them it flows on.
    float2 flows = 0.0;
    if (step.ahead > 0.01) {
        flows = step.flow * water.sample(inkSampler, uv).xy;
        flows *= step.ahead * inkMoves(wet.sample(inkSampler, uv).a, flows);
    }
    float4 fresh = wet.sample(inkSampler, uv - flows / step.page);
    float4 dry = stain.sample(inkSampler, uv);

    // While a stain dries its water runs to the edge and takes pigment along, so it ends in a darker line.
    // The grid is too coarse for that. So a spot gets some more of what it has more of than those around it.
    float3 around = 0.0;
    for (int i = 0; i < 4; i++) {
        float2 to = kInkRim * float2(i < 2 ? 1.0 : -1.0, i & 1 ? 1.0 : -1.0) * 0.7071;
        around += 0.25 * stain.sample(inkSampler, uv + to / step.page).rgb;
    }
    dry.rgb += 2.2 * max(dry.rgb - around, 0.0);

    // Heavy pigment lies in the valleys, and where the paper drinks more water. Without that a wide wet
    // stroke is one flat color.
    float valley = 1.0 + rough * (0.7 * (0.5 - grain.x) + 0.34 * (grain.z - 0.5));
    float3 k = u.intro * (dry.rgb * valley * valley + fresh.rgb * mix(1.0, valley, 0.5));

    float2 q = in.uv - 0.5;
    float3 sheet = float3(0.80, 0.755, 0.66);
    sheet *= 1.0 + rough * 0.16 * (grain.y - 0.5);
    sheet *= 1.0 - 0.42 * dot(q, q) - 0.05 * dot(q, float2(0.7, -0.7));

    // Kubelka and Munk: what is left of the light under a layer that absorbs it and scatters a little. `deep`
    // is the color of a layer without an end.
    float s = 0.02 * (k.r + k.g + k.b) + 0.02;
    k = max(k, 1e-3);
    float3 b = sqrt(k * (k + 2.0 * s)), deep = s / (k + s + b), through = exp(-2.0 * b);
    float3 from = sheet - deep, to = sheet - 1.0 / deep;
    float3 color = (from * through / deep - deep * to) / (from * through - to);

    // Water on it shines a little, and darkens the paper.
    color += u.intro * dry.a * dry.a * (0.02 + 0.10 * color);
    color *= 1.0 - 0.05 * u.intro * saturate(fresh.a);
    float3 shown = float3(mildRed(half3(encoded(color)), half3(color)));
    return float4(shown + dithered(in.position.xy), 1.0);
}
