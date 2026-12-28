// Mycelium: three colonies of living threads, one for each third of the spectrum, wet and lit from one side.
//
// Nobody draws the threads. Hundreds of thousands of tips smell what other tips have left behind, turn toward
// it and leave more of it, and nets, branches and rivers come of that on their own (J. Jones, Characteristics
// of pattern formation and evolution in approximations of Physarum transport networks, 2010). Here each
// colony follows its own trail and keeps away from the other two, and all of them know where the heart of the
// picture is.
//
// In steps of a sixtieth of a second, on a field that is smaller than the canvas:
//
//  1. myceliumStep: every tip smells, turns, goes on and leaves its mark.
//  2. myceliumSpread: the marks go into the trail, which spreads a little and fades. While a Build draws
//     everything together, the trail is carried along with the tips. At half the size it is what they smell
//     in the next step.
//
// Then once a frame:
//
//  3. myceliumBody: the trail without the grain of single tips, which is what one gets to see.
//  4. myceliumRings: what depends on nothing but the distance from the heart, as a table: the rings of
//     light of the last beats, and the music that runs out through the threads.
//  5. myceliumHazeFragment: how high it is around here, blurred, at a quarter of the size of the field.
//     Shadows and what the threads shine onto the ground are made of it.
//  6. myceliumShowFragment: threads out of trails, at the full size of the canvas. Across a thread the
//     trail falls off like a bell. So its logarithm is a parabola, and the root of that is a round tube,
//     whose edge is a line that stays sharp however small the field is.
//  7. HDRFinish: glow, film curve, canvas.
//
// MyceliumGrowth.swift says how the tips steer, and MyceliumVisualizer.swift how large everything is.

#include "Shared.h"

// Option slot, mirroring MyceliumVisualizer.Opt. The other three are in the frame already.
constant int kMyceliumRelief = 3;

// Mirrored by MyceliumGrowth.Frame, which says what is in it.
struct MyceliumFrame {
    float4 waveAge, waveLight;
    float3 reach, lean, slant, feed;
    float4 edges;
    float2 heart, light, clearing;
    float wander, colonies;
    float gather, knot, whirl, burst, reborn, force, stroke;
    float glow, awake, heat, calm;
    float now, loud, share, flow, ember;
};
static_assert(sizeof(MyceliumFrame) == 208, "MyceliumFrame must stay like MyceliumGrowth.Frame");

struct MyceliumTip {
    packed_float2 at;   // 0...1 in the field, from the top left
    float heading;
};
static_assert(sizeof(MyceliumTip) == 12, "MyceliumTip must stay as large as MyceliumVisualizer.tipSize says");

// How much of the field one gets to see. Tips come and go in the margin around it.
constant float kMyceliumSeen = 0.94;
// A mark is a whole number, because that is what many tips can add to at once.
constant float kMyceliumUnit = 64.0;
// Where the table of the rings ends, in heights of the canvas. The corner of a 32:9 window is 2.4 from a
// heart that is off to the other side.
constant float kMyceliumFar = 2.6;

// How many beats the music takes for a height of the canvas on its way out through the threads. It is so slow
// that two kicks are close together. Further apart, a small window would flash twice a beat: once from the
// ring and once from this.
constant float kMyceliumPace = 9.0;

// Bass, middle and treble: how far to the side a tip smells and how far it turns, in radians, and how far it
// goes in a step, in texels. The rest of what makes a colony what it is follows the music, so it is in the
// frame.
constant float3 kMyceliumAngle = float3(0.42, 0.60, 0.75);
constant float3 kMyceliumTurn = float3(0.42, 0.50, 0.55);
constant float3 kMyceliumStride = float3(1.5, 1.2, 0.8);
// How much trail there is at the edge of a thread, and how high it stands, in texels
constant float3 kMyceliumEdge = float3(3.2, 2.6, 1.7);
constant float3 kMyceliumHeight = float3(9.5, 5.5, 2.4);

// Of twenty tips, six belong to the bass, eight to the middle and six to the treble.
static int myceliumColony(uint id) {
    uint k = id % 20u;
    return k < 6u ? 0 : k < 14u ? 1 : 2;
}

static float2 myceliumCanvas(float2 field) { return (field - 0.5) / kMyceliumSeen + 0.5; }
static float2 myceliumField(float2 canvas) { return (canvas - 0.5) * kMyceliumSeen + 0.5; }

// How far a ring has run after so many seconds, in heights of the canvas. What it has gone over grows
// evenly, so it is fast at first, and every frame has as much that is new.
static float myceliumRun(float age) { return sqrt(0.012 + 2.4 * max(age, 0.0)); }

// Soft noise between 0 and 1, the same as `MyceliumGrowth.noise`. `vnoise` can come out differently on the
// CPU, because its hash shows every rounding.
static float myceliumNoise(float2 p) {
    float2 i = floor(p), f = p - i;
    int2 cell = int2(i);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(scatter(cell), scatter(cell + int2(1, 0)), f.x),
               mix(scatter(cell + int2(0, 1)), scatter(cell + int2(1, 1)), f.x), f.y);
}

// ---- The beginning

// The way to the nearest line between two cells of a net, and which way it runs there. `net` says which
// cells.
static float2 myceliumToNet(float2 q, int2 net, thread float2& way) {
    float2 cell = floor(q), f = q - cell;
    float2 mine = 0.0;
    int2 owner = 0;
    float nearest = 9.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            int2 i = net + int2(cell) + int2(x, y);
            float2 r = float2(x, y) + float2(scatter(i), scatter(i + int2(311, 97))) - f;
            if (dot(r, r) < nearest) { nearest = dot(r, r); mine = r; owner = int2(x, y); }
        }
    }
    float2 across = float2(1.0, 0.0);
    nearest = 9.0;
    for (int y = -2; y <= 2; y++) {
        for (int x = -2; x <= 2; x++) {
            int2 i = net + int2(cell) + owner + int2(x, y);
            float2 r = float2(owner + int2(x, y)) + float2(scatter(i), scatter(i + int2(311, 97))) - f;
            if (dot(mine - r, mine - r) < 1e-5) continue;
            float2 to = normalize(r - mine);
            float d = dot(0.5 * (mine + r), to);
            if (d < nearest) { nearest = d; across = to; }
        }
    }
    way = float2(-across.y, across.x);
    return across * nearest;
}

// The tips begin on the lines of three nets, a coarse one, a finer one and the finest. From dots all over the
// place it takes ten seconds until there are threads, and from here not one.
kernel void myceliumSeed(device MyceliumTip* tips [[buffer(0)]],
                         constant float2& size [[buffer(1)]],
                         constant uint& net [[buffer(2)]],
                         uint id [[thread_position_in_grid]]) {
    int own = myceliumColony(id);
    float cells = own == 0 ? 5.0 : own == 1 ? 9.0 : 15.0;
    float2 scale = float2(size.x / size.y, 1.0) * cells;
    uint luck = scramble(net), dice = scramble(id ^ luck);
    int2 cell = int2(luck & 0xffffu, luck >> 16) + own * 1999;
    float2 at = float2(scatter(dice), scatter(dice + 1u)), way = 0.0;
    // Where three cells meet, the first line it gets to can be the wrong one.
    for (int i = 0; i < 4; i++) at += myceliumToNet(at * scale, cell, way) / scale;
    tips[id].at = fract(at);
    tips[id].heading = atan2(way.y, way.x) + (scatter(dice + 2u) < 0.5 ? 0.0 : M_PI_F);
}

// The field has grown and has room for more tips. The new ones start out from those that are there, each from
// one of its own colony. Where they had been waiting, they would all at once draw the net of the beginning
// across the picture.
kernel void myceliumWake(device MyceliumTip* tips [[buffer(0)]],
                         constant uint& before [[buffer(1)]],
                         constant float2& size [[buffer(2)]],
                         uint index [[thread_position_in_grid]]) {
    uint id = before + index, dice = scramble(id);
    MyceliumTip from = tips[id % (before - before % 20u)];
    tips[id].at = saturate(float2(from.at) + (float2(scatter(dice), scatter(dice + 1u)) - 0.5) * 3.0 / size);
    tips[id].heading = from.heading + scatter(dice + 2u) - 0.5;
}

// Nothing has a trail before anybody was there.
kernel void myceliumBare(texture2d<float, access::write> trail [[texture(0)]],
                         uint2 cell [[thread_position_in_grid]]) {
    trail.write(float4(0.0), cell);
}

// The trail in a field of another size, when the canvas has got another one.
kernel void myceliumStretch(texture2d<float> from [[texture(0)]],
                            texture2d<float, access::write> to [[texture(1)]],
                            uint2 cell [[thread_position_in_grid]]) {
    constexpr sampler inside(filter::linear, address::clamp_to_edge);
    float2 uv = (float2(cell) + 0.5) / float2(to.get_width(), to.get_height());
    to.write(from.sample(inside, uv, level(0.0)), cell);
}

// ---- A step

// How small the knot gets. Threads are as thick on a small field as on a large one, so they need more of it.
static float myceliumKnot(constant MyceliumFrame& f, float2 size) {
    return max(f.knot, 1.4 - size.y / 1000.0);
}

// How far out something is for a knot, which is as wide as the window asks for
static float myceliumOut(float2 q, float aspect) { return length(q / float2(max(aspect / 1.6, 0.6), 1.0)); }

// Where a Build carries whatever is at `q`, in texels a step: toward the heart, and around it while a Drop is
// close that everybody knows of. The tips and their trail go together. When only the tips went, what they had
// left stayed behind and starved in crumbs, and they drew ribs across it.
//
// Things go the faster the further out they are, in proportion, so what is drawn in keeps its shape. By the
// square of the way, threads were crushed into crumbs.
static float2 myceliumPull(float2 q, constant MyceliumFrame& f, float2 size) {
    float R = max(length(q), 1e-4);
    float knot = myceliumOut(q, size.x / size.y) / myceliumKnot(f, size);
    float2 in = -q / R * f.gather * smoothstep(0.06, 0.45, knot) * min(4.5 * knot, 7.0);
    return (in + float2(-q.y, q.x) * f.whirl * size.y * exp(-1.2 * R)) * f.force;
}

kernel void myceliumStep(device MyceliumTip* tips [[buffer(0)]],
                         constant MyceliumFrame& f [[buffer(1)]],
                         constant uint& tick [[buffer(2)]],
                         device atomic_uint* marks [[buffer(3)]],
                         constant float2& size [[buffer(4)]],
                         texture2d<float> scent [[texture(2)]],
                         uint id [[thread_position_in_grid]]) {
    constexpr sampler inside(filter::linear, address::clamp_to_edge);
    float aspect = size.x / size.y;
    int own = myceliumColony(id);
    float2 at = float2(tips[id].at) * size;
    float heading = tips[id].heading;
    uint dice = scramble(id ^ scramble(tick));
    float chance = scatter(dice);
    // From the heart, in heights of the canvas
    float2 q = (myceliumCanvas(float2(tips[id].at)) - f.heart) * float2(aspect, 1.0);
    float R = max(length(q), 1e-4);
    float2 out = q / R;

    // Its own trail draws it on, and the others keep it off.
    float3 like = -0.55;
    if (f.colonies < 1.5) like = 1.0;
    else if (f.colonies < 2.5 && own > 0) like = float3(-0.55, 1.0, 1.0);
    like[own] = 1.0;

    // It smells ahead and to both sides, further on a thick thread than on a thin one, which is what keeps
    // the thick ones apart.
    float3 here = scent.sample(inside, at / size, level(0.0)).rgb;
    float reach = f.reach[own] * (0.62 + min(0.05 * dot(here, float3(1.0)), 1.0));
    float l = heading - kMyceliumAngle[own], r = heading + kMyceliumAngle[own];
    float2 sniff = reach / size, place = at / size;
    float3 ahead = scent.sample(inside, place + sniff * float2(cos(heading), sin(heading)), level(0.0)).rgb;
    float3 left = scent.sample(inside, place + sniff * float2(cos(l), sin(l)), level(0.0)).rgb;
    float3 right = scent.sample(inside, place + sniff * float2(cos(r), sin(r)), level(0.0)).rgb;
    float toLeft = dot(left, like), toRight = dot(right, like), straight = dot(ahead, like);
    // With a low Speed a step is only a part of one: it goes less far, turns less, and the trail changes
    // less.
    float turn = f.stroke * kMyceliumTurn[own] * (0.6 + 0.8 * chance);
    if (straight < toLeft && straight < toRight) heading += chance > 0.5 ? turn : -turn;
    else if (toLeft > toRight) heading -= turn;
    else if (toRight > toLeft) heading += turn;

    // Along the way out from the heart, or across it. Forward and backward are the same to it.
    float2 way = float2(cos(heading), sin(heading));
    float2 along = rot2(out, f.slant[own]);
    heading += f.stroke * f.lean[own] * 2.0 * (way.x * along.y - way.y * along.x) * dot(way, along);
    if (own == 2) {
        // Hairs stand on the thick threads: they turn to where there gets to be more of those, or less.
        float2 slope = float2(0.3 * (left.r + right.r) + 0.4 * ahead.r - here.r, 0.7 * (right.r - left.r));
        heading += f.stroke * 0.5 * slope.x * slope.y / (dot(slope, slope) + 0.02);
    }
    heading += f.stroke * (chance - 0.5) * 0.6 * f.wander;

    // The rings push it out, and a Drop throws it to a place of its own somewhere between the heart and the
    // edge, so all of the canvas is covered, however wide it is. What a ring breaks has to grow together
    // again before the next one, so with a low Speed it pushes less. Otherwise the finer threads are crumbs.
    float push = 0.0;
    for (int i = 0; i < 4; i++) {
        float off = (R - myceliumRun(f.waveAge[i])) / 0.05;
        push += min(f.waveLight[i], 1.0) * exp(-off * off - 2.2 * f.waveAge[i]);
    }
    float2 drive = out * push * 4.0 * f.stroke * (1.0 - f.calm);
    if (f.burst > 0.01) {
        float2 edge = select(-f.heart, 1.0 - f.heart, out > 0.0) * float2(aspect, 1.0);
        float2 far = edge / select(out, float2(1e-4), abs(out) < 1e-4);
        // How empty the middle is differs from one direction to the next.
        float least = 0.15 + 0.45 * myceliumNoise(2.0 * out + f.clearing);
        float goal = min(abs(far.x), abs(far.y)) * mix(least, 1.05, sqrt(scatter(id * 11u + 5u)));
        // Straight out, they lay side by side like the spokes of a wheel for seconds. So they run together in
        // six to ten arms, which part in two further out. A third of them is the spray in between.
        float luck = myceliumNoise(2.5 * q + f.clearing.yx + 57.0) - 0.5;
        float arm = float(6 + 2 * own) * atan2(q.y, q.x) + 6.0 * luck + 2.0 * float(own);
        float bent = 1.4 * luck + (scatter(id * 7u + 3u) < 0.65 ? 1.0 : 0.15)
                   * mix(-0.5 * sin(arm), 0.7 * sin(2.0 * arm), smoothstep(0.22, 0.38, R));
        // The larger the window, the faster, or a Drop would leave the edges of it empty.
        drive += rot2(out, bent) * clamp((goal - R) * size.y * 0.12, 0.0, 22.0 * max(goal / 0.42, 1.0))
               * f.burst;
    }
    float2 to = at + way * f.stroke * kMyceliumStride[own] + drive * f.force;
    if (f.gather > 0.001) to += myceliumPull(q, f, size);
    if (any(to < 0.0) || any(to >= size)) {
        // It is gone, and another one begins: at the heart, which is how a new one grows after a Drop, or
        // anywhere.
        float2 spot = float2(scatter(dice + 1u), scatter(dice + 2u));
        if (chance < f.reborn) {
            float2 aside = rot2(float2(0.14 * sqrt(spot.x), 0.0), spot.y * 2.0 * M_PI_F);
            spot = saturate(myceliumField(f.heart + aside / float2(aspect, 1.0)));
        }
        at = to = min(spot, 0.9999) * size;
        heading = scatter(dice + 3u) * 2.0 * M_PI_F;
    }
    tips[id].at = to / size;
    tips[id].heading = heading;

    // What it leaves is more the louder its third of the spectrum is. In a clearing the two thin colonies
    // leave nothing, so there are places for the eye to rest. When the song is calm, some of the tips are
    // asleep.
    float grows = 1.0;
    if (own > 0) {
        float2 aside = own == 1 ? f.clearing : f.clearing.yx + 31.0;
        float2 edge = own == 1 ? f.edges.xy : f.edges.zw;
        grows = smoothstep(edge.x, edge.y, myceliumNoise(2.3 * q + aside));
        // In a knot the clearings have grown over, and outside of it there is little of these two, because a
        // Build tears it to shreds. What a Drop throws out has every color.
        float knot = 1.0 - smoothstep(0.35, 0.70, myceliumOut(q, aspect));
        grows = max(mix(grows, knot, min(f.gather, 1.0)), f.burst);
    }
    grows *= step(scatter(id * 3u + 1u), f.awake);
    float amount = (own == 0 ? 0.30 : 0.18) + 1.45 * f.feed[own];
    // A knot that gets smaller has as many tips in it as before. With less from each its threads stay apart.
    amount *= min(myceliumKnot(f, size), 1.0);
    // Out of the smallest knot they go so far that most of them would leave less than one gets to see.
    amount *= 1.0 + 1.2 * f.heat * f.burst;
    amount = grows * (amount + 3.0 * push);
    // One that is thrown far leaves a line. With marks further apart than a texel it had teeth, and the light
    // on the threads made a comb of them. What a mark has less than a whole unit is left to chance.
    int count = clamp(int(length(to - at) + 0.5), 1, 60);
    uint units = uint(amount * kMyceliumUnit / float(count) + scatter(dice + 4u));
    if (units == 0u) return;
    for (int i = 0; i < count; i++) {
        uint2 cell = min(uint2(mix(to, at, float(i) / float(count))), uint2(size) - 1u);
        atomic_fetch_add_explicit(marks + 3u * (cell.y * uint(size.x) + cell.x) + uint(own), units,
                                  memory_order_relaxed);
    }
}

kernel void myceliumSpread(device packed_uint3* marks [[buffer(0)]],
                           constant MyceliumFrame& f [[buffer(1)]],
                           texture2d<float> from [[texture(0)]],
                           texture2d<float, access::write> to [[texture(1)]],
                           texture2d<float, access::write> scent [[texture(2)]],
                           uint2 cell [[thread_position_in_grid]]) {
    // Nothing comes in from outside of the field.
    constexpr sampler inside(filter::linear, address::clamp_to_zero);
    float2 size = float2(from.get_width(), from.get_height()), texel = 1.0 / size;
    float2 uv = (float2(cell) + 0.5) * texel;
    bool moves = f.gather > 0.001;
    if (moves) {
        float2 q = (myceliumCanvas(uv) - f.heart) * float2(size.x / size.y, 1.0);
        uv -= myceliumPull(q, f, size) * texel;
    }
    // The nine around it, weighed as a tent
    float4 near = 0.25 * (from.sample(inside, uv + texel * float2(-0.5, -0.5), level(0.0))
                        + from.sample(inside, uv + texel * float2(0.5, -0.5), level(0.0))
                        + from.sample(inside, uv + texel * float2(-0.5, 0.5), level(0.0))
                        + from.sample(inside, uv + texel * float2(0.5, 0.5), level(0.0)));
    float4 here = moves ? from.sample(inside, uv, level(0.0)) : from.read(cell);
    uint at = cell.y * from.get_width() + cell.x;
    uint3 left = marks[at];
    if (any(left > 0u)) marks[at] = uint3(0u);
    float3 fresh = float3(left) / kMyceliumUnit;
    // The less a trail spreads, the finer its threads.
    float3 kept = float3(0.915, 0.905, 0.87);
    if (f.stroke < 1.0) kept = pow(kept, f.stroke);
    float3 trail = mix(here.rgb, near.rgb, float3(0.85, 0.60, 0.30) * f.stroke) * kept + fresh * f.stroke;
    // What stays on the ground for some seconds
    float film = mix(here.a, near.a, 0.10) * 0.9965 + 0.0035 * dot(trail, float3(1.0));
    to.write(float4(trail, film), cell);
    // Half the size, and a step old. Nobody can tell, and the tips take half the time: they are all over the
    // place, so most of it goes into waiting for memory. It has to be taken from between the four texels it
    // stands for. From the first of them, all threads crept toward the lower right.
    if (all((cell & 1u) == 0u)) scent.write(from.sample(inside, uv + 0.5 * texel, level(0.0)), cell / 2u);
}

// ---- What there is to see

kernel void myceliumBody(constant MyceliumFrame& f [[buffer(0)]],
                         texture2d<float> trail [[texture(0)]],
                         texture2d<float, access::read_write> body [[texture(1)]],
                         texture2d<float> scent [[texture(2)]],
                         uint2 cell [[thread_position_in_grid]]) {
    constexpr sampler inside(filter::linear, address::clamp_to_edge);
    float2 texel = 1.0 / float2(trail.get_width(), trail.get_height());
    float2 uv = (float2(cell) + 0.5) * texel;
    float4 c = 0.25 * (trail.sample(inside, uv + texel * float2(-0.5, -0.5), level(0.0))
                     + trail.sample(inside, uv + texel * float2(0.5, -0.5), level(0.0))
                     + trail.sample(inside, uv + texel * float2(-0.5, 0.5), level(0.0))
                     + trail.sample(inside, uv + texel * float2(0.5, 0.5), level(0.0)));
    // The thick threads are wide enough for more of it, and what a Drop has just scattered needs it. That
    // lies in single grains, and on the thick threads the light made bark of them.
    float3 wide = 0.25 * (trail.sample(inside, uv + texel * float2(-1.6, -0.7), level(0.0)).rgb
                        + trail.sample(inside, uv + texel * float2(0.7, -1.6), level(0.0)).rgb
                        + trail.sample(inside, uv + texel * float2(-0.7, 1.6), level(0.0)).rgb
                        + trail.sample(inside, uv + texel * float2(1.6, 0.7), level(0.0)).rgb);
    float grains = smoothstep(0.01, 0.10, f.burst);
    if (grains > 0.0) {
        // At half the size, where a texel has four of the grains
        float3 around = 0.25 * (scent.sample(inside, uv + texel * float2(-3.2, -1.4), level(0.0)).rgb
                              + scent.sample(inside, uv + texel * float2(1.4, -3.2), level(0.0)).rgb
                              + scent.sample(inside, uv + texel * float2(-1.4, 3.2), level(0.0)).rgb
                              + scent.sample(inside, uv + texel * float2(3.2, 1.4), level(0.0)).rgb);
        wide = mix(wide, around, grains * float3(0.8, 0.4, 0.0));
    }
    c.rgb = mix(c.rgb, wide, max(float3(0.6, 0.0, 0.0), 0.9 * grains));
    body.write(mix(body.read(cell), c, f.share), cell);
}

// How far the louder of two bands stands above what it was in the beat before, so many beats ago. A bass that
// hums all the time has no shape. Its kicks have.
static float myceliumOnset(texture2d<float> past, float now, float2 bands, float ago) {
    float loud = 0.0, before = 0.0;
    for (int i = 0; i < 2; i++) {
        loud = max(loud, bandAgo(past, now, bands[i], ago));
        for (int k = 1; k <= 4; k++) before += 0.125 * bandAgo(past, now, bands[i], ago + 0.25 * float(k));
    }
    return max(loud - 0.7 * before, 0.0);
}

// Row 0: what bass, middle and treble send out through their threads. Row 1: the rings, their light and
// how it changes along the way.
kernel void myceliumRings(constant MyceliumFrame& f [[buffer(0)]],
                          texture2d<float> past [[texture(0)]],
                          texture2d<float, access::write> rings [[texture(1)]],
                          uint2 cell [[thread_position_in_grid]]) {
    float R = (float(cell.x) + 0.5) / float(rings.get_width()) * kMyceliumFar;
    if (cell.y == 0) {
        float ago = kMyceliumPace * R;
        float3 onset = float3(myceliumOnset(past, f.now, float2(0.05, 0.10), ago),
                              myceliumOnset(past, f.now, float2(0.36, 0.48), ago),
                              myceliumOnset(past, f.now, float2(0.76, 0.92), ago) * 2.0);
        rings.write(float4(smoothstep(0.12, 0.50, onset * f.loud), 0.0), cell);
    } else {
        float light = 0.0, slope = 0.0;
        for (int i = 0; i < 4; i++) {
            float off = (R - myceliumRun(f.waveAge[i])) / (0.045 + 0.012 * f.waveLight[i]);
            float g = f.waveLight[i] * exp(-3.0 * f.waveAge[i] - off * off);
            light += g;
            slope -= 2.0 * off * g;
        }
        rings.write(float4(min(light, 1.0), slope, 0.0, 0.0), cell);
    }
}

// How high the threads are, from their trail. `up` is the logarithm of it: 0 at the edge.
static float3 myceliumUp(float3 trail) { return log2(max(trail, 1e-3) / kMyceliumEdge); }

fragment float4 myceliumHazeFragment(FSQuadOut in [[stage_in]], texture2d<float> body [[texture(0)]]) {
    constexpr sampler inside(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 texel = 4.0 / float2(body.get_width(), body.get_height());
    float4 sum = 0.0;
    float total = 0.0;
    for (int y = -2; y <= 2; y++) {
        for (int x = -2; x <= 2; x++) {
            float w = exp(-0.28 * float(x * x + y * y));
            float3 up = max(myceliumUp(body.sample(inside, uv + texel * float2(x, y), level(0.0)).rgb), 0.0);
            sum += w * float4(saturate(up), dot(sqrt(up), kMyceliumHeight));
            total += w;
        }
    }
    return sum / total;
}

struct MyceliumShape {
    float3 trail, dx, dy;   // and its slopes, per texel
    float film;
};

// The trail between the texels, as a cubic B-spline: smooth in its slope as well, so light on it is. The 16
// texels that takes come in four reads, and each slope in four of its own. The slope between the first four
// is cheaper, and shows the grid of the texels on every thread.
static MyceliumShape myceliumShape(texture2d<float> body, float2 uv) {
    constexpr sampler inside(filter::linear, address::clamp_to_edge);
    float2 size = float2(body.get_width(), body.get_height());
    float2 p = uv * size - 0.5, i = floor(p), x = p - i, x2 = x * x, x3 = x2 * x;
    float2 w1 = (4.0 - 6.0 * x2 + 3.0 * x3) / 6.0, w3 = x3 / 6.0;
    float2 g0 = (1.0 - 3.0 * x + 3.0 * x2 - x3) / 6.0 + w1, g1 = 1.0 - g0;
    float2 a = (i - 0.5 + w1 / g0) / size, b = (i + 1.5 + w3 / g1) / size;
    // The same with the slopes of the weights
    float2 h = 0.5 + x - x2;
    float2 c = (i - 0.5 + (2.0 * x - 1.5 * x2) / h) / size, d = (i + 1.5 + 0.5 * x2 / h) / size;
    float4 here = g0.y * (g0.x * body.sample(inside, a, level(0.0))
                          + g1.x * body.sample(inside, float2(b.x, a.y), level(0.0)))
                + g1.y * (g0.x * body.sample(inside, float2(a.x, b.y), level(0.0))
                          + g1.x * body.sample(inside, b, level(0.0)));
    MyceliumShape s = {max(here.rgb, 1e-3), 0.0, 0.0, here.a};
    // Far below the edge of a thread nobody asks for the slope, and that is most of the picture.
    if (all(s.trail < 0.5 * kMyceliumEdge)) return s;
    s.dx = h.x * (g0.y * (body.sample(inside, float2(d.x, a.y), level(0.0)).rgb
                          - body.sample(inside, float2(c.x, a.y), level(0.0)).rgb)
                  + g1.y * (body.sample(inside, float2(d.x, b.y), level(0.0)).rgb
                            - body.sample(inside, float2(c.x, b.y), level(0.0)).rgb));
    s.dy = h.y * (g0.x * (body.sample(inside, float2(a.x, d.y), level(0.0)).rgb
                          - body.sample(inside, float2(a.x, c.y), level(0.0)).rgb)
                  + g1.x * (body.sample(inside, float2(b.x, d.y), level(0.0)).rgb
                            - body.sample(inside, float2(b.x, c.y), level(0.0)).rgb));
    return s;
}

// Whether nothing has lain here for a while, by what stays on the ground for some seconds. After a Drop that is
// where it throws things. The knot isn't new, and the ring of the same beat has just run over it, so with more light
// there it flashed once more than there are beats.
static float myceliumNew(MyceliumShape s) {
    return 1.0 - smoothstep(0.03, 0.16, s.film / (s.trail.r + s.trail.g + s.trail.b));
}

// ---- Colors

struct MyceliumDye {
    float3 deep, main, hot;   // at the foot of a thread, on it, and where music runs through it
    float glass;              // 1 is black with a bright rim, for what has no color to be told by
};

// Where in each Palette the colonies are furthest apart. As selects, like the Palettes themselves in
// Shared.h.
static float3 myceliumPlaces(constant VizUniforms& u) {
    int p = int(u.palette + 0.5);
    float3 places = float3(0.00, 0.50, 0.25);                    // Prism and Cover. Mono has no places.
    places = select(places, float3(0.02, 0.25, 0.78), p == 1);   // Ember
    places = select(places, float3(0.00, 0.52, 0.78), p == 2);   // Ocean
    return select(places, float3(0.44, 0.72, 0.16), p == 3);     // Violet
}

// A colony's colors: `own`, or what the Palette has at `place`. Where that is gray, there is lightness to
// tell the colonies by.
static MyceliumDye myceliumDye(constant VizUniforms& u, MyceliumDye own, float place, float gray,
                               float glass) {
    float3 c = max(cosPalette(place, u), 0.0);
    c *= c;   // into light, more or less
    float most = max(max3(c.r, c.g, c.b), 0.02);
    float pale = smoothstep(0.45, 0.85, min3(c.r, c.g, c.b) / most) * (isOwn(u) ? 0.0 : 1.0);
    gray = mix(1.0, gray, pale);
    c /= most;
    // None so bright that its threads look flat, and none so dark that they get lost
    float light = dot(c, float3(0.2126, 0.7152, 0.0722));
    c = mix(c, float3(1.0), max(0.16 - light, 0.0) / (1.0 - min(light, 0.16)));
    c *= min(1.0, 0.42 / max(light, 0.16)) * gray;
    MyceliumDye dye;
    dye.deep = select(0.4 * c * c, own.deep, isOwn(u));
    dye.main = select(c, own.main, isOwn(u));
    dye.hot = select(mix(c, float3(1.0), 0.45 * gray), own.hot, isOwn(u));
    dye.glass = glass * pale;
    return dye;
}

// The light on a thread that is `thick`, `lit` from the front and a little from the `back`, with so much
// music in it and a ring that runs over it.
static float3 myceliumLight(MyceliumDye dye, float bright, float thick, float lit, float open, float back,
                            float edge, float flow, float ring) {
    float t = saturate(thick / 3.2);
    float3 light = mix(dye.deep, dye.main, smoothstep(0.02, 0.60, t)) * (0.03 + 1.05 * lit * sqrt(lit) * open)
                 * bright;
    light = mix(light, dye.main * 1.3 * smoothstep(0.15, 0.55, edge) * bright, dye.glass);
    light += dye.main * back;
    light += mix(dye.main, dye.hot, smoothstep(0.2, 0.9, t)) * smoothstep(0.05, 0.7, t) * flow
           * (0.10 + 0.90 * lit * lit);
    return light + mix(dye.main, dye.hot, 0.45) * ring * (0.25 + 1.5 * lit);
}

fragment float4 myceliumShowFragment(FSQuadOut in [[stage_in]],
                                     constant VizUniforms& u [[buffer(0)]],
                                     constant MyceliumFrame& f [[buffer(3)]],
                                     texture2d<float> body [[texture(0)]],
                                     texture2d<float> haze [[texture(1)]],
                                     texture2d<float> rings [[texture(2)]]) {
    constexpr sampler inside(filter::linear, address::clamp_to_edge);
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 square = float2(u.resolution.x / u.resolution.y, 1.0);
    float2 q = (uv - f.heart) * square;
    float R = max(length(q), 1e-4);
    float2 out = q / R;

    // A ring moves all of it out of its way for a moment.
    float2 ring = rings.sample(inside, float2(R / kMyceliumFar, 0.75), level(0.0)).xy;
    float2 at = myceliumField(uv - 0.020 * (1.0 - f.calm) * ring.x * out / square);

    MyceliumDye bass = {float3(0.30, 0.015, 0.03), float3(1.00, 0.17, 0.04), float3(1.00, 0.62, 0.26), 0.0};
    MyceliumDye middle = {float3(0.00, 0.07, 0.24), float3(0.01, 0.42, 0.72), float3(0.42, 0.95, 1.00), 0.0};
    MyceliumDye treble = {float3(0.12, 0.015, 0.34), float3(0.52, 0.12, 0.92), float3(0.95, 0.46, 1.00), 0.0};
    float3 places = myceliumPlaces(u);
    bass = myceliumDye(u, bass, places.x, 1.0, 0.0);
    middle = myceliumDye(u, middle, places.y, 0.60, 1.0);
    treble = myceliumDye(u, treble, places.z, 0.45, 0.0);

    MyceliumShape s = myceliumShape(body, at);
    float4 soft = haze.sample(inside, at, level(0.0));
    float relief = u.p[kMyceliumRelief], low = max(relief, 1.0);
    // How thick each colony is here, what it has of the pixel, how much of the pixel has a thread at all, how
    // high that is, and which way it leans
    float3 thick = 0.0, share = 0.0;
    float there = 0.0, height = 0.0;
    float2 slope = 0.0;
    if (any(s.trail >= 0.5 * kMyceliumEdge)) {
        float3 up = myceliumUp(s.trail) + float3(0.0, 0.6 * middle.glass, 0.0);
        float3 dx = 1.4427 * s.dx / s.trail, dy = 1.4427 * s.dy / s.trail;
        // Half a pixel to either side of the edge
        float3 blur = 0.6 * sqrt(dx * dx + dy * dy)
                    * float(body.get_height()) * kMyceliumSeen / u.resolution.y;
        // A thin thread that hardly gets over the edge fades instead of breaking into dashes, and specks with
        // nothing around them stay away. While a Build tears off what is far out, so do larger ones.
        float3 thin = 0.40 * (1.0 - smoothstep(0.15, 0.45, soft.rgb));
        float torn = min(f.gather, 1.0);
        float3 cover = smoothstep(-blur, blur + 0.06 + thin, up)
                     * smoothstep(0.015 + 0.035 * torn, 0.075 + 0.105 * torn, soft.rgb);
        thick = max(up, 0.0);
        float3 root = sqrt(thick + 0.05), high = root * kMyceliumHeight;
        // Where two of them meet, the higher one and little of the other. Three colors in equal parts are
        // cream.
        share = cover * pow(0.2 + high, 2.0 + 5.0 * saturate(3.0 * f.burst));
        share /= max(share.r + share.g + share.b, 1e-3);
        there = max3(cover.r, cover.g, cover.b);
        height = dot(share, high) * there;
        float3 rise = 0.5 * share * kMyceliumHeight / root;
        slope = float2(dot(rise, dx), dot(rise, dy)) * relief;
    }
    // How much it turns within a pixel. On a thread as thin as that a highlight is wide and weak, or it would
    // fall between the pixels and leave a row of dots.
    float2 bendX = dfdx(slope), bendY = dfdy(slope);
    float bend = 0.2 * (dot(bendX, bendX) + dot(bendY, bendY));

    // The ground is wet and nearly black, and what lay there a moment ago still shows.
    float2 stride = 1.6 * f.light / float2(haze.get_width(), haze.get_height());
    float toward = haze.sample(inside, at + stride, level(0.0)).a;
    float3 spill = bass.main * soft.r + middle.main * soft.g + treble.main * soft.b;
    float film = 0.75 * s.film / (s.film + 9.0);
    float3 light = float3(0.010, 0.013, 0.022) + 0.035 * spill;
    light += 0.05 * film * film * (bass.deep + middle.deep + treble.deep);
    // What stands between here and the light, and what stands around here
    float shade = max(toward - height, 0.0) / 4.5;
    for (int i = 2; i <= 3; i++) {
        float h = haze.sample(inside, at + stride * float(i), level(0.0)).a;
        shade = max(shade, (h - height) / (2.0 + 2.5 * float(i)));
    }
    float open = exp(-low * (0.10 * max(soft.a - height, 0.0) + 0.8 * shade));
    light *= open * saturate(0.75 - 0.10 * (toward - soft.a));
    light += ring.x * (float3(0.004, 0.005, 0.008) + 0.060 * spill);

    if (there > 0.0) {
        float3 n = normalize(float3(-slope - 0.16 * out * ring.y, 1.0));
        // With more Relief it comes in lower, because the side of a thread that faces it can't get any
        // brighter.
        float3 sun = normalize(float3(f.light, 0.75 / low));
        float lit = saturate(dot(n, sun));
        float shine = saturate(dot(n, normalize(sun + float3(0.0, 0.0, 1.0))));
        float turn = min(bend * n.z * n.z, 0.12);
        float2 sharp = 1.0 / (float2(1.0 / 90.0, 1.0 / 14.0) + turn);
        float2 glint = pow(shine, sharp) * sharp / float2(90.0, 14.0);
        float gloss = 1.9 * glint.x + 0.16 * glint.y;
        float edge = 1.0 - n.z;
        float back = saturate(dot(n, float3(-0.75 * f.light, 0.35))) * (0.10 + 0.35 * edge * edge);

        // Music doesn't get equally far everywhere, or it would be one more ring. The heart has the rings
        // already.
        float late = 0.18 * (vnoise(5.0 * q + 40.0) - 0.5);
        float3 flow = rings.sample(inside, float2(max(R + late, 0.0) / kMyceliumFar, 0.25), level(0.0)).rgb;
        flow *= f.flow * float3(2.0, 2.0, 1.4) * smoothstep(0.03, 0.25, R);
        // The thick threads are the ones in front.
        float3 bright = float3(1.10, 0.75, 0.55) * (0.50 + 0.95 * f.feed);
        // What a Drop throws out glows on its way if it has no ring of its own.
        float r = min(ring.x + f.ember * myceliumNew(s), 1.0);
        float3 wet = share.r * myceliumLight(bass, bright.r, thick.r, lit, open, back, edge, flow.r, r)
                   + share.g * myceliumLight(middle, bright.g, thick.g, lit, open, back, edge, flow.g, r)
                   + share.b * myceliumLight(treble, bright.b, thick.b, lit, open, back, edge, flow.b, r);
        wet += gloss * open * (0.35 + 0.65 * dot(share, float3(1.0, 0.8, 0.5)));
        light = mix(light, wet, there);
    }

    // Brightest around the heart, on the side of the light
    float2 aside = q - 0.12 * f.light;
    light *= 0.20 + exp(-2.0 * dot(aside, aside)) + 0.65 * f.heat * exp(-7.0 * R * R);
    light *= (0.70 + 0.6 * f.glow) * (1.0 - 0.45 * min(f.gather, 1.0) * smoothstep(0.1, 0.8, R));
    return float4(light, 1.0);
}
