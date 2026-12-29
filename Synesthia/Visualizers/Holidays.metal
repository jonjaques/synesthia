// Holidays: a fire in a fireplace on Christmas Eve.
//
// What is drawn, in this order:
//
//  1. holidaysCurl … holidaysBurn: hot gas in the firebox, in steps of 1/60 s. How fast it goes is known on
//     a grid of 80 × 72 × 36, and how hot it is and how much of it is left to burn on one twice as fine.
//  2. holidaysFlames: a picture of 720 × 500 with one ray through that gas for each pixel, once as far as the
//     logs and once as far as the wall behind them. holidaysBlocks tells it where there is nothing to see and
//     holidaysWood where the logs begin, and holidaysEven keeps it from flashing.
//  3. holidaysRoomFragment: the room, which HearthRoom.metal has painted, in the light that there is now, and
//     in it the logs and the coals, which move and are worked out anew in every frame.
//  4. Sparks and the flames of the candles.
//  5. HDRFinish.
//
// HearthFire.swift says what the fire gets to burn, what the chain does, and where the logs are.

#include "Hearth.h"

// Mirrored by HearthFire.Step.
struct HearthStep {
    float4 logs[8];   // where each begins and ends, and how thick it is there
    float feed[16];   // of the fire, from left to right
    float dt;         // of the gas
    float number;     // of the step
    float supply;     // how much burns
    float lift;       // how fast it goes up
    float puff;       // what the beat adds at the foot of the flames
    float wear;       // how fast the gas burns out
    float bed;        // how much comes out of the coals and not out of the logs
    float firstSpark; // the sparks that begin in this step
    float sparks;
    float throwing;   // how hard they are thrown
    float isBreak;    // out of a log that breaks, and not from anywhere
};
static_assert(sizeof(HearthStep) == 240, "HearthStep must stay like HearthFire.Step");

constant int3 kGas = int3(80, 72, 36);
constant float kGasCell = 0.0125;
constant float3 kGasCorner = float3(-0.5, 0.08, -0.45);
constant float3 kGasSize = float3(1.0, 0.9, 0.45);

constexpr sampler gasSmooth(filter::linear, address::clamp_to_edge);
// For what was painted of the room. In the moments in which a window shows more than that, its edges mirror
// it.
constexpr sampler plateSmooth(filter::linear, address::mirrored_repeat);
constexpr sampler hearthSmooth(filter::linear, mip_filter::linear, address::clamp_to_edge);

static float3 gasPlace(uint3 cell) { return kGasCorner + (float3(cell) + 0.5) * kGasCell; }
static float3 gasIn(float3 p) { return (p - kGasCorner) / kGasSize; }

// No log is quite straight. How far the middle of each is above the line between its ends, in meters.
constant float kHearthBend[4] = {0.012, -0.011, 0.009, -0.008};

// How far it is to the bark of a log, without its knots, and in y how far along it that is, 0...1.
static float2 hearthLogNear(float3 p, float4 a, float4 b, int log) {
    float t = hearthAlong(p, a.xyz, b.xyz);
    float3 middle = mix(a.xyz, b.xyz, t);
    middle.y += 4.0 * kHearthBend[log] * t * (1.0 - t);
    return float2(length(p - middle) - mix(a.w, b.w, t), t);
}

static float hearthLogs(float3 p, constant float4* logs) {
    // Most of the gas is above them, and needn't know more than that.
    float top = 0.0, d = 1.0;
    for (int i = 0; i < 8; i++) { top = max(top, logs[i].y + logs[i].w); }
    if (p.y > top + 0.06) { return p.y - top - 0.012; }
    for (int i = 0; i < 4; i++) { d = min(d, hearthLogNear(p, logs[2 * i], logs[2 * i + 1], i).x); }
    return d;
}

// Below zero in the stones above the opening, which stand in the way up to the chimney.
static float gasStone(float3 p) { return max(-hearthOpening(p.xy), -kHearthFront - p.z); }

static float gasSolid(float3 p, constant float4* logs) {
    float walls = min3(hearthHalf(p.z) - fabs(p.x), p.y - kHearthFloor, gasStone(p));
    return min(walls, hearthLogs(p, logs));
}

// ---- The gas
//
// J. Stam's stable fluids: everything is carried along by looking where it has come from, and then the
// pressure sees to it that as much goes into every cell as comes out. How fast the gas goes is kept on the
// faces between the cells (F. Harlow and E. Welch): x on the one to the left, y on the one below and z on the
// one behind. With all three in the middle of a cell every other cell goes its own way, and the flames are
// full of specks.

static float3 gasFast(texture3d<float> gas, float3 p) {
    const float h = 0.5 * kGasCell;
    return float3(gas.sample(gasSmooth, gasIn(p + float3(h, 0.0, 0.0))).x,
                  gas.sample(gasSmooth, gasIn(p + float3(0.0, h, 0.0))).y,
                  gas.sample(gasSmooth, gasIn(p + float3(0.0, 0.0, h))).z);
}

// How it turns, and how fast in w.
kernel void holidaysCurl(uint3 cell [[thread_position_in_grid]],
                         texture3d<float> gas [[texture(0)]],
                         texture3d<float, access::write> curl [[texture(1)]]) {
    float3 p = gasPlace(cell);
    const float h = kGasCell;
    float3 x = gasFast(gas, p + float3(h, 0.0, 0.0)) - gasFast(gas, p - float3(h, 0.0, 0.0));
    float3 y = gasFast(gas, p + float3(0.0, h, 0.0)) - gasFast(gas, p - float3(0.0, h, 0.0));
    float3 z = gasFast(gas, p + float3(0.0, 0.0, h)) - gasFast(gas, p - float3(0.0, 0.0, h));
    float3 w = float3(y.z - z.y, z.x - x.z, x.y - y.x) * 0.5 / h;
    curl.write(float4(w, length(w)), cell);
}

// What pushes it: R. Fedkiw's confinement, which gives back the eddies that the grid swallows, and the air of
// the room, which is never quite still.
kernel void holidaysSwirl(uint3 cell [[thread_position_in_grid]],
                          constant HearthStep& step [[buffer(0)]],
                          texture3d<float> curl [[texture(0)]],
                          texture3d<float> heat [[texture(1)]],
                          texture3d<float, access::write> push [[texture(2)]]) {
    int3 i = int3(cell), most = kGas - 1;
    float3 slope = float3(
        curl.read(uint3(min(i + int3(1, 0, 0), most))).w - curl.read(uint3(max(i - int3(1, 0, 0), 0))).w,
        curl.read(uint3(min(i + int3(0, 1, 0), most))).w - curl.read(uint3(max(i - int3(0, 1, 0), 0))).w,
        curl.read(uint3(min(i + int3(0, 0, 1), most))).w - curl.read(uint3(max(i - int3(0, 0, 1), 0))).w);
    float3 force = 0.5 * cross(slope / (length(slope) + 6.0), curl.read(cell).xyz);
    float3 p = gasPlace(cell);
    float2 hot = heat.sample(gasSmooth, gasIn(p)).xy;
    float3 q = p * float3(11.0, 7.0, 11.0) + float3(0.0, -step.number * 0.05, step.number * 0.02);
    float much = saturate(hot.x * 1.5 + hot.y);
    if (much > 0.001) {
        float3 stir = float3(hearthNoise(q), hearthNoise(q + 31.7), hearthNoise(q + 73.1)) - 0.5;
        force += stir * float3(16.0, 5.0, 16.0) * much;
    }
    push.write(float4(force, hot.x), cell);
}

kernel void holidaysPush(uint3 cell [[thread_position_in_grid]],
                         constant HearthStep& step [[buffer(0)]],
                         texture3d<float> gas [[texture(0)]],
                         texture3d<float> push [[texture(1)]],
                         texture3d<float, access::write> next [[texture(2)]]) {
    float3 p = gasPlace(cell), result;
    for (int axis = 0; axis < 3; axis++) {
        float3 at = p;
        at[axis] -= 0.5 * kGasCell;
        if (cell[axis] == 0) { result[axis] = 0.0; continue; }
        if (gasSolid(at, step.logs) < 0.0) { result[axis] = 0.0; continue; }
        float3 from = at - 0.5 * step.dt * gasFast(gas, at);
        from = at - step.dt * gasFast(gas, from);
        float3 aside = 0.0;
        aside[axis] = 0.5 * kGasCell;
        float v = gas.sample(gasSmooth, gasIn(from + aside))[axis];
        float4 force = push.sample(gasSmooth, gasIn(at));
        v += step.dt * (force[axis] + (axis == 1 ? step.lift * force.w : 0.0));
        // What the chimney doesn't take would come down again beside the fire and press it to the floor.
        result[axis] = clamp(v * exp(-step.dt * (axis == 1 && v < 0.0 ? 9.0 : 1.6)), -6.0, 6.0);
    }
    next.write(float4(result, 0.0), cell);
}

static uint gasIndex(int3 i) { return uint(i.x + kGas.x * (i.y + kGas.y * i.z)); }

constant float kGasWood = 1e8;    // the mark of a cell inside of a log or of the stones
constant float kGasDraft = 0.9;   // how fast the air goes up the chimney

// How much more goes into a cell than comes out. Gas that burns takes up more room.
kernel void holidaysPiles(uint3 cell [[thread_position_in_grid]],
                          constant HearthStep& step [[buffer(0)]],
                          device float* piles [[buffer(1)]],
                          texture3d<float> gas [[texture(0)]],
                          texture3d<float> heat [[texture(1)]]) {
    int3 i = int3(cell);
    float3 p = gasPlace(cell);
    if (min(hearthLogs(p, step.logs), gasStone(p)) < 0.0) { piles[gasIndex(i)] = kGasWood; return; }
    float3 here = gas.read(cell).xyz;
    float x = i.x < kGas.x - 1 ? gas.read(uint3(i + int3(1, 0, 0))).x : 0.0;
    float y = i.y < kGas.y - 1 ? gas.read(uint3(i + int3(0, 1, 0))).y : kGasDraft;
    float z = gas.read(uint3(i.x, i.y, min(i.z + 1, kGas.z - 1))).z;
    float2 hot = heat.sample(gasSmooth, gasIn(p)).xy;
    float swell = (3.0 + 5.0 * step.puff) * smoothstep(0.1, 0.7, hot.y);
    piles[gasIndex(i)] = (x + y + z - here.x - here.y - here.z) / kGasCell - swell;
}

// Half of the cells, those of one color of a chessboard, from the others. D. Young's overrelaxation gets
// there in a quarter of the rounds.
kernel void holidaysPressure(uint3 cell [[thread_position_in_grid]],
                             constant uint& color [[buffer(0)]],
                             device const float* piles [[buffer(1)]],
                             device float* pressure [[buffer(2)]]) {
    int3 i = int3(int(cell.x) * 2 + int((cell.y + cell.z + color) & 1), int(cell.y), int(cell.z));
    const int up = kGas.x, front = kGas.x * kGas.y;
    int at = int(gasIndex(i));
    if (piles[at] >= kGasWood) { return; }
    float here = pressure[at];
    // Nothing goes through the walls, the floor and the logs, and what goes up the chimney is given. In front
    // it is open, up to the arch.
    float sum = i.x > 0 && piles[at - 1] < kGasWood ? pressure[at - 1] : here;
    sum += i.x < kGas.x - 1 && piles[at + 1] < kGasWood ? pressure[at + 1] : here;
    sum += i.y > 0 && piles[at - up] < kGasWood ? pressure[at - up] : here;
    sum += i.y < kGas.y - 1 && piles[at + up] < kGasWood ? pressure[at + up] : here;
    sum += i.z > 0 && piles[at - front] < kGasWood ? pressure[at - front] : here;
    sum += i.z == kGas.z - 1 ? 0.0 : piles[at + front] < kGasWood ? pressure[at + front] : here;
    // Some of it leaks. Logs can close in on a cell from all sides, and there it would add up for good.
    pressure[at] = 0.999 * (here + 1.65 * ((sum - piles[at] * kGasCell * kGasCell) / 6.0 - here));
}

kernel void holidaysSettle(uint3 cell [[thread_position_in_grid]],
                           device const float* piles [[buffer(1)]],
                           device const float* pressure [[buffer(2)]],
                           texture3d<float> gas [[texture(0)]],
                           texture3d<float, access::write> next [[texture(1)]]) {
    int3 i = int3(cell);
    int at = int(gasIndex(i));
    float3 v = gas.read(cell).xyz;
    bool isWood = piles[at] >= kGasWood;
    const int3 back = int3(1, kGas.x, kGas.x * kGas.y);
    for (int axis = 0; axis < 3; axis++) {
        if (i[axis] == 0 || isWood || piles[at - back[axis]] >= kGasWood) { v[axis] = 0.0; continue; }
        v[axis] -= (pressure[at] - pressure[at - back[axis]]) / kGasCell;
    }
    next.write(float4(v, 0.0), cell);
}

// How hot the gas is in x, and in y what of it is still burning. That goes down by as much in every second,
// and so its edge stays sharp however much the grid blurs it: what is thin is gone first. D. Nguyen, R.
// Fedkiw and H. Jensen paint their flames with such a clock.
kernel void holidaysBurn(uint3 cell [[thread_position_in_grid]],
                         constant HearthStep& step [[buffer(0)]],
                         texture3d<float> gas [[texture(0)]],
                         texture3d<float> heat [[texture(1)]],
                         texture3d<float, access::write> next [[texture(2)]]) {
    float3 p = kGasCorner + (float3(cell) + 0.5) * kGasCell * 0.5;
    float solid = gasSolid(p, step.logs);
    if (solid < -0.006) { next.write(float4(0.0), cell); return; }
    float3 v = gasFast(gas, p - 0.5 * step.dt * gasFast(gas, p));
    float2 hot = heat.sample(gasSmooth, gasIn(p - step.dt * v)).xy;

    hot.x += step.dt * 16.0 * smoothstep(0.0, 0.5, hot.y) * max(1.0 - hot.x, 0.0);
    hot.x *= exp(-step.dt * 2.6);
    hot.y = max(hot.y - step.dt * step.wear, 0.0);

    // Wood gives off gas in places, and those wander. The ends of a log hardly do.
    float wood = 1.0, ends = 1.0;
    for (int i = 0; i < 4 && solid < 0.05; i++) {
        float2 log = hearthLogNear(p, step.logs[2 * i], step.logs[2 * i + 1], i);
        if (log.x < wood) { wood = log.x; ends = smoothstep(0.0, 0.22, min(log.y, 1.0 - log.y)); }
    }
    float from = smoothstep(0.036, 0.014, wood) * ends * (1.0 - step.bed);
    float heap = hearthHeap(p.xz);
    float coals = smoothstep(0.030, 0.008, fabs(p.y - kHearthFloor - heap - 0.012))
                * smoothstep(0.012, 0.035, heap);
    bool isCoal = coals * step.bed > from;
    from = max(from, coals * step.bed);
    if (from > 0.001 && solid > -0.004) {
        // The bands of the middle lie side by side from one end of the logs to the other.
        float place = saturate(p.x / 0.68 + 0.5) * 15.0;
        int k = min(int(place), 14);
        float feed = mix(step.feed[k], step.feed[k + 1], place - float(k)) * step.supply;
        float3 q = float3(p.x * 15.0, p.z * 15.0, step.number * 0.012);
        float patch = hearthNoise(q) * 0.6 + hearthNoise(q * 2.3 + 5.0) * 0.4;
        // The more there is, the larger the places are, and the longer it burns.
        float add = smoothstep(0.00, 0.08, patch - 0.75 + 0.27 * min(feed, 1.3))
                  * smoothstep(0.05, 0.5, from);
        // Over the coals there are only small ones.
        hot.y = max(hot.y, add * (0.55 + 0.45 * min(feed, 1.5)) * (isCoal ? 0.45 : 1.0));
        hot.x = max(hot.x, 0.35 * add);
    }
    next.write(float4(hot, 0.0, 0.0), cell);
}

// ---- The colors of the fire

constant int kHolidaysColor = 0;
constant int kHolidaysSnow = 2;

constant float kGasSeen = 0.02;       // gas that has no more than this left to burn can't be seen

struct HearthHue {
    float3 edge, body, core;
};

// The flame colors, in the order of HolidaysVisualizer.flameColors. A two-tone fire has the one color where
// `side` is 0 and the other where it is 1. `along` goes through the Palette for the one that follows it.
static HearthHue hearthHue(float side, float along, constant VizUniforms& u) {
    HearthHue h = {float3(0.85, 0.055, 0.003), float3(1.00, 0.225, 0.024), float3(1.00, 0.500, 0.130)};
    switch (int(u.p[kHolidaysColor] + 0.5)) {
        case 1: {   // strontium and boron
            HearthHue red = {float3(0.55, 0.004, 0.010), float3(1.00, 0.050, 0.040),
                             float3(1.00, 0.34, 0.24)};
            HearthHue green = {float3(0.00, 0.20, 0.03), float3(0.05, 0.66, 0.10), float3(0.48, 1.00, 0.36)};
            h = {mix(red.edge, green.edge, side), mix(red.body, green.body, side),
                 mix(red.core, green.core, side)};
            break;
        }
        case 2:
            h = {mix(float3(0.01, 0.05, 0.55), float3(0.14, 0.18, 0.32), side),
                 mix(float3(0.05, 0.26, 1.00), float3(0.60, 0.70, 0.90), side),
                 mix(float3(0.56, 0.80, 1.00), float3(1.00), side)};
            break;
        case 3:     // copper, which burns blue at the edge
            h = {float3(0.00, 0.17, 0.15), float3(0.05, 0.74, 0.20), float3(0.66, 1.00, 0.56)};
            break;
        case 4:     // potassium
            h = {float3(0.20, 0.00, 0.42), float3(0.60, 0.12, 0.92), float3(0.96, 0.66, 1.00)};
            break;
        case 5: {
            // Most Palettes are dark somewhere, and Ember is a dark violet there. A fire takes the color
            // across from it.
            float3 c = saturate(cosPalette(along, u)), across = saturate(cosPalette(along + 0.5, u));
            c = mix(across, c, smoothstep(0.25, 0.60, max3(c.r, c.g, c.b)));
            c *= c;
            float gray = dot(c, float3(0.2126, 0.7152, 0.0722));
            c = max(mix(float3(gray), c, 1.25), 0.0) + 0.03;
            c *= min(1.0 / max3(c.r, c.g, c.b), 2.2);
            h = {c * c * 0.8, c, mix(c, float3(1.0), 0.45)};
        }
    }
    // White looks three times as bright as an orange with as much red in it, and such a fire was one white
    // patch that flashed. The natural one stays as it is, and the paler another is, the more it is dimmed.
    float bright = dot(h.body, float3(0.2126, 0.7152, 0.0722));
    float share = min(mix(0.38, 0.28, saturate((bright - 0.38) / 0.40)) / bright, 1.0);
    h = {h.edge * share, h.body * share, h.core * mix(share, 1.0, 0.3)};
    return h;
}

// Which of its two colors a fire burns in at a place, in tongues that slowly trade places.
static float hearthSide(float3 p, float time) {
    float n = hearthNoise(float3(p.x * 6.0 + 3.7, p.y * 1.6 - time * 0.23, p.z * 5.0)) - 0.5;
    return smoothstep(-0.10, 0.10, 0.22 * sin(p.x * 15.0 + 2.0) + 0.9 * n);
}

static float hearthAlongPalette(float3 p, float time) { return 0.42 * p.x + 0.36 * p.y + 0.012 * time; }

// That of a place. Only where a color needs to know which place it is does anybody work that out.
static HearthHue hearthHueAt(float3 p, float time, constant VizUniforms& u) {
    int scheme = int(u.p[kHolidaysColor] + 0.5);
    return hearthHue(scheme == 1 || scheme == 2 ? hearthSide(p, time) : 0.0,
                     scheme == 5 ? hearthAlongPalette(p, time) : 0.0, u);
}

// What gas gives off that has so much left to burn. It is soot that glows: white where it is hottest, and a
// dark red at the tips. Before there is any soot it is blue and clear.
//
// Most of it is at the outside, where the gas meets the air. So a flame is a hollow thing with a bright edge,
// and one sees through it.
static float hearthSoot(float left) {
    return smoothstep(kGasSeen, 0.16, left) * mix(1.0, 0.24, smoothstep(0.22, 0.65, left));
}

// The foot of a flame, where there is no soot in it yet: blue, and so dim that one only sees it against the
// dark. In front of anything that glows it would only turn that gray.
static float3 hearthRoot(float blue, float3 light, constant VizUniforms& u) {
    float3 color = int(u.p[kHolidaysColor] + 0.5) == 5 ? hearthHue(0.0, 0.0, u).body
                                                       : float3(0.00, 0.20, 0.72);
    float much = blue * blue * 1200.0;
    return color * 0.15 * much / (1.0 + much) * exp(-9.0 * dot(light, float3(0.2126, 0.7152, 0.0722)));
}

static float3 hearthGlow(float left, HearthHue h) {
    float3 color = mix(h.edge, h.body, smoothstep(0.05, 0.35, left));
    // What is inside glows less, and a pale color that is dim is a gray.
    return mix(color, h.core, 0.5 * smoothstep(0.35, 0.80, left)) * hearthSoot(left);
}

// ---- What the picture gets to know

// Mirrored by HolidaysVisualizer.Frame.
struct HearthFrame {
    HearthView canvas;     // what of the room the canvas shows
    HearthView plate;      // what was painted of it
    HearthView flames;     // and what the picture of the flames has
    float4 logs[8];
    float4 wires[4];       // the color of each wire, and in w how bright it is
    float4 candles;        // how bright each is
    float2 wave;           // the light that runs along the chain: how far from the middle, and how strong
    float glow;            // of the coals
    float swell;           // what the beat adds to the light of the fire
    float time;
    float pixel;           // in meters
};
static_assert(sizeof(HearthFrame) == 288, "HearthFrame must stay like HolidaysVisualizer.Frame");

// ---- The logs

struct HearthWood {
    float d;
    int which;       // 0...3 for a log, and 4 for the coals
    float along;     // in meters
    float2 around;   // which way it is from the middle of the log
    float end;       // below zero on the bark, and above on the faces at both ends
};

// Whether a log was sawn off at the end where it begins (x) and at the other (y), or has broken there.
constant bool2 kHearthSawn[4] = {bool2(true, true), bool2(true, false), bool2(false, true),
                                 bool2(false, false)};

// A log with its bark. It has been in the fire for a while: here and there it is thinner, a branch has been
// cut off, and where that is gone, wood has cracked into blocks.
static HearthWood hearthLog(float3 p, constant HearthFrame& f, int log) {
    float4 a = f.logs[2 * log], b = f.logs[2 * log + 1];
    float3 axis = b.xyz - a.xyz;
    float tall = length(axis);
    axis /= tall;
    float3 q = p - a.xyz;
    float h = dot(q, axis), t = saturate(h / tall);
    float3 r = q - h * axis - float3(0.0, 4.0 * kHearthBend[log] * t * (1.0 - t), 0.0);
    float out = length(r), end = max(-h, h - tall);
    float round = out - mix(a.w, b.w, t);
    HearthWood wood = {max(round, end), log, h, float2(1.0, 0.0), end};
    if (wood.d < 0.03) {
        float3 up = normalize(cross(axis, float3(0.0, 0.0, 1.0)));
        float2 on = float2(dot(r, up), dot(r, cross(axis, up))) / max(out, 1e-4);
        wood.around = on;
        float3 bark = float3(h * 13.0, on * 2.4 + float(log) * 9.0);
        float rough = hearthNoise(bark) - 0.5, fine = hearthNoise(bark * float3(3.4, 2.6, 2.6)) - 0.5;
        if (!(h < 0.5 * tall ? kHearthSawn[log].x : kHearthSawn[log].y)) {
            // Broken: splinters, some of them longer than others.
            end += 0.030 * hearthNoise(float3(on * 3.0 * out / a.w, float(log) * 5.0 + 0.4))
                 + 0.012 * max(rough, 0.0);
            wood.end = end;
        }
        round += (0.013 * rough + 0.008 * fine) * smoothstep(0.0, -0.012, end);
        // The stub of a branch.
        float2 knot = float2(h - tall * (0.30 + 0.45 * scatter(uint(log + 30))), 0.0);
        float turned = on.x * cos(float(log) * 1.3 + 0.4) + on.y * sin(float(log) * 1.3 + 0.4);
        knot.y = out * sqrt(max(2.0 - 2.0 * turned, 0.0));
        float ring = length(knot) / 0.016;
        round -= 0.009 * smoothstep(1.3, 0.75, ring) * (0.45 + 0.55 * smoothstep(0.2, 0.7, ring));
        wood.d = min(max(round, end), 0.0) + length(max(float2(round, end), 0.0)) - 0.002;
    }
    return wood;
}

// Where a ray can meet a log: inside of a bar that has room for the bark, the stubs and the bend, and so much
// more. x is where it goes in and y where it comes out, and x is more than y if it goes past. Most rays meet
// none of the logs or one, and this is far cheaper than going there to see.
static float2 hearthLogSpan(float3 enter, float3 way, constant HearthFrame& f, int log, float more) {
    float4 a = f.logs[2 * log], b = f.logs[2 * log + 1];
    float3 axis = normalize(b.xyz - a.xyz), q = enter - a.xyz;
    q.y -= 0.5 * kHearthBend[log];
    float h = dot(q, axis), along = dot(way, axis);
    float3 from = q - h * axis, go = way - along * axis;
    float wide = max(a.w, b.w) + 0.022 + 0.5 * fabs(kHearthBend[log]) + more;
    float far = max(dot(go, go), 1e-6), half_ = dot(from, go);
    float root = half_ * half_ - far * (dot(from, from) - wide * wide);
    if (root <= 0.0) { return float2(1.0, 0.0); }
    float2 span = (float2(-1.0, 1.0) * sqrt(root) - half_) / far;
    float2 ends = (float2(-0.004 - more, distance(a.xyz, b.xyz) + 0.004 + more) - h)
                / (fabs(along) > 1e-4 ? along : 1e-4);
    return float2(max(span.x, min(ends.x, ends.y)), min(span.y, max(ends.x, ends.y)));
}

// ---- The flames, seen from the camera

// Most of the firebox is empty air, and a ray needn't look at it cell by cell. This says of each block of
// 8 × 8 × 8 cells whether a ray would see anything in it, or in the next cell before and behind it.
constant int kGasBlock = 8;

kernel void holidaysBlocks(uint3 block [[thread_position_in_grid]],
                           texture3d<float> heat [[texture(0)]],
                           texture3d<float, access::write> blocks [[texture(1)]]) {
    float3 cells = float3(heat.get_width(), heat.get_height(), heat.get_depth());
    float seen = 0.0;
    for (int z = 0; z <= kGasBlock; z += 2) {
        for (int y = 1; y < kGasBlock; y += 2) {
            for (int x = 1; x < kGasBlock; x += 2) {
                // Where eight cells meet, so this is their average.
                float3 corner = float3(block * kGasBlock) + float3(x, y, z);
                seen = max(seen, heat.sample(gasSmooth, corner / cells).y);
            }
        }
    }
    blocks.write(float4(seen * 8.0 < kGasSeen ? 0.0 : 1.0), block);
}

// Where the two upper logs are, seen from the front, for whoever wants to know whether they are above a
// place.
struct HearthRoof {
    float2 from;    // the lower edge of a log where it begins
    float2 way;     // one over how far it goes to the side, and how far up
};

static HearthRoof hearthRoof(float4 a, float4 b) {
    float across = b.x - a.x;
    return {float2(a.x, a.y - a.w), float2(1.0 / (fabs(across) > 0.01 ? across : 0.01), b.y - b.w - a.y + a.w)};
}

static float hearthUnder(HearthRoof roof, float3 p) {
    float t = (p.x - roof.from.x) * roof.way.x;
    return smoothstep(-0.02, 0.05, roof.from.y + roof.way.y * t - p.y)
         * smoothstep(-0.10, 0.05, t) * smoothstep(1.10, 0.95, t);
}

// However many flames stand behind each other, one still sees some of the color in them.
static float3 hearthThick(float3 light) {
    return light / (1.0 + 0.24 * max(max3(light.r, light.g, light.b) - 0.7, 0.0));
}

kernel void holidaysFlames(uint2 pixel [[thread_position_in_grid]],
                           constant HearthFrame& f [[buffer(0)]],
                           constant VizUniforms& u [[buffer(1)]],
                           texture3d<float> heat [[texture(0)]],
                           texture2d<float, access::write> all [[texture(1)]],
                           texture2d<float, access::write> front [[texture(2)]],
                           texture2d<float> wood [[texture(3)]],
                           texture3d<float> blocks [[texture(4)]]) {
    float2 uv = (float2(pixel) + 0.5) / float2(all.get_width(), all.get_height());
    float3 way = hearthLook(f.flames, float2(uv.x, 1.0 - uv.y));
    float3 enter = kHearthEye + way * (kHearthEye.z / -way.z);
    way /= -way.z;   // so that a step is a depth
    float stop = wood.read(pixel).x;
    // A step for every cell on the way back.
    const int steps = kGas.z * 2;
    float each = kHearthDeep / float(steps);
    int scheme = int(u.p[kHolidaysColor] + 0.5);
    HearthHue hue = hearthHue(0.0, 0.0, u);
    HearthRoof one = hearthRoof(f.logs[4], f.logs[5]), other = hearthRoof(f.logs[6], f.logs[7]);
    float3 light = 0.0, before = 0.0;
    float open = 1.0, openBefore = -1.0, blue = 0.0;
    for (int i = 0; i < steps; i++) {
        float3 p = enter + way * ((float(i) + 0.5) * each);
        if (i % kGasBlock == 0) {
            float3 middle = enter + way * (float(i + kGasBlock / 2) * each);
            if (blocks.sample(gasSmooth, gasIn(middle)).x == 0.0) { i += kGasBlock - 1; continue; }
        }
        if (p.y > kGasCorner.y + kGasSize.y || fabs(p.x) > 0.5) { continue; }
        // In the cells of the wood there is no gas, and next to it one would see them: ring after ring, each a
        // cell deeper. So right in front of it the gas is as it is a cell before.
        float from = float(i) * each, back = from < stop ? max(from + 0.5 * each + 0.016 - stop, 0.0) : 0.0;
        float2 hot = heat.sample(gasSmooth, gasIn(p - way * back)).xy;
        if (hot.y < kGasSeen) { continue; }
        if (scheme == 1 || scheme == 2 || scheme == 5) { hue = hearthHueAt(p, f.time, u); }
        // The gas is thinnest at its edge, and the top of the grid must not show.
        float top = smoothstep(kGasCorner.y + kGasSize.y, kGasCorner.y + kGasSize.y - 0.12, p.y);
        // Under the logs one sees the coals and not what burns over them.
        top *= smoothstep(0.03, 0.12, p.y - kHearthFloor);
        // High up they come and go more often than three times a second. There they have to be dim, or it
        // flashes.
        top *= mix(1.0, 0.24, smoothstep(0.33, 0.63, p.y));
        // Between the logs the gas has only just let go of the wood. It is clear there, and one sees the back
        // log and its cracks through it. As bright as above them it is a plate with the edges of the logs.
        if (p.z < -0.15) {
            float under = max(hearthUnder(one, p), hearthUnder(other, p)) * smoothstep(-0.15, -0.20, p.z);
            top *= 1.0 - 0.88 * under;
        }
        float young = smoothstep(0.62, 0.36, hot.x);
        float3 lit = light + open * hearthGlow(hot.y, hue) * (1.0 - 0.92 * young) * each * 30.0 * top;
        float left = open * exp(-each * 3.5 * smoothstep(0.1, 0.6, hot.y) * top);
        blue += open * young * smoothstep(0.1, 0.5, hot.y) * each
              * smoothstep(0.03, 0.10, p.y - kHearthFloor);
        // Of the step in which the wood begins only what is in front of it counts, or a round log cuts the
        // gas into terraces.
        float share = saturate(stop / each - float(i));
        if (share < 1.0 && openBefore < 0.0) {
            before = mix(light, lit, share);
            openBefore = mix(open, left, share);
        }
        light = lit;
        open = left;
    }
    if (openBefore < 0.0) { before = light; openBefore = open; }
    // In front of wood that the fire shines on, the blue of the foot would only be a gray.
    all.write(float4(hearthThick(light) + hearthRoot(blue, light, u), open), pixel);
    front.write(float4(hearthThick(before), openBefore), pixel);
}

// A flame crosses the same place many times a second, and a whole hearth of them flashes. A long exposure
// helps, but then they are fog. So the flames stay sharp, and only how bright they are around a place is
// exposed for a moment: for each cell of a coarse grid this finds how much brighter or darker they have to be
// to look as bright there, on the display, as they did on average a moment ago.
constant int2 kFlameCells = int2(45, 32);

kernel void holidaysEven(uint2 at [[thread_position_in_grid]],
                         constant float& fresh [[buffer(0)]],
                         device float* kept [[buffer(1)]],
                         texture2d<float> flames [[texture(0)]],
                         texture2d<float, access::write> even [[texture(1)]]) {
    const float4 tries = float4(0.3, 0.6, 1.0, 1.6);
    const float3 weights = float3(0.2126, 0.7152, 0.0722);
    float4 bright = 0.0;
    // A quarter of their size. A cell sees half of each of its neighbors as well.
    int2 first = int2(at) * 4 - 2, most = int2(flames.get_width(2), flames.get_height(2)) - 1;
    for (int y = 0; y < 8; y++) {
        for (int x = 0; x < 8; x++) {
            float3 light = flames.read(uint2(clamp(first + int2(x, y), 0, most)), 2).rgb * 0.9;
            for (int i = 0; i < 4; i++) { bright[i] += dot(filmed(light * tries[i]), weights) / 64.0; }
        }
    }
    int index = int(at.x) + int(at.y) * kFlameCells.x;
    float wanted = mix(kept[index], bright.z, fresh);
    kept[index] = wanted;
    // Between two of those that were tried, in a straight line.
    int i = wanted < bright.y ? 0 : wanted < bright.z ? 1 : 2;
    float share = saturate((wanted - bright[i]) / max(bright[i + 1] - bright[i], 1e-5));
    even.write(float4(bright.z < 1e-3 ? 1.0 : mix(tries[i], tries[i + 1], share)), at);
}

// ---- The light that the fire throws into the room
//
// It is measured in the gas. The first of these adds up what glows above each place of the hearth and the
// second makes three lamps of it, which follow slowly: the flames flicker more than a wall may.

kernel void holidaysColumns(uint2 at [[thread_position_in_grid]],
                            texture3d<float> heat [[texture(0)]],
                            texture2d<float, access::write> columns [[texture(1)]]) {
    float sum = 0.0;
    for (uint z = 0; z < 9; z++) {
        float t = heat.sample(gasSmooth, (float3(float2(at), float(z)) + 0.5) / float3(40.0, 36.0, 9.0)).y;
        sum += hearthSoot(t);
    }
    columns.write(float4(sum), at);
}

kernel void holidaysLamps(uint one [[thread_position_in_grid]],
                          constant float& dt [[buffer(0)]],
                          device float4& lamps [[buffer(1)]],
                          texture2d<float> columns [[texture(0)]]) {
    float3 sum = 0.0;
    for (uint x = 0; x < 40; x++) {
        float column = 0.0;
        for (uint y = 0; y < 36; y++) { column += columns.read(uint2(x, y)).x; }
        float place = (float(x) + 0.5) / 40.0 - 0.5;
        sum += column * float3(saturate(-place * 3.2 + 0.1), saturate(1.0 - fabs(place) * 3.2),
                               saturate(place * 3.2 + 0.1));
    }
    // Twice as many flames aren't twice as bright, because they stand behind each other.
    float3 light = pow(sum / 900.0, float3(0.75));
    if (dt < 0.0) {
        lamps.xyz = light;
    } else {
        lamps.xyz += (light - lamps.xyz)
                   * (1.0 - exp(-dt / select(float3(0.22), float3(0.11), light > lamps.xyz)));
    }
}

// ---- Sparks

struct HearthSpark {
    float4 at;     // and how much of its life is left, from 1 to 0
    float4 fast;   // and what it is like, 0...1
};

// One in seven isn't a spark but a flake of ash. It glows when it lets go and floats up gray.
static bool hearthIsAsh(uint id) { return scatter(id + 60000u) < 0.14; }

kernel void holidaysSparks(uint id [[thread_position_in_grid]],
                           constant HearthStep& step [[buffer(0)]],
                           device HearthSpark* sparks [[buffer(1)]],
                           texture3d<float> gas [[texture(0)]]) {
    HearthSpark spark = sparks[id];
    uint nth = (id + 1024 - uint(step.firstSpark)) & 1023;
    if (float(nth) < step.sparks) {
        uint seed = scramble(id * 7919u + uint(step.number) * 104729u);
        float4 any = float4(scatter(seed), scatter(seed + 1), scatter(seed + 2), scatter(seed + 3));
        int log = step.isBreak > 0.5 ? 2 : int(any.x * 3.99);
        // Out of a log that breaks they come from around the break.
        float along = step.isBreak > 0.5 ? 0.32 + 0.36 * any.y * scatter(seed + 6) + 0.18 * any.x
                                         : 0.1 + 0.8 * any.y;
        float4 on = mix(step.logs[2 * log], step.logs[2 * log + 1], along);
        float out = hearthIsAsh(id) ? 0.12 : 0.30 + 0.9 * step.throwing;
        spark.fast.xyz = float3((any.z - 0.5) * 1.8 * out, (0.35 + 1.6 * any.w * out + 0.8 * step.throwing),
                                (scatter(seed + 4) - 0.35) * 1.2 * out);
        spark.fast.w = scatter(seed + 5);
        // They haven't all let go at the same moment, or they stood in a row like the teeth of a comb.
        float ago = 0.07 * scatter(seed + 7);
        spark.at = float4(on.xyz + float3(0.0, on.w + 0.004, 0.0) + spark.fast.xyz * ago, 1.0);
    } else if (spark.at.w > 0.0) {
        float3 p = spark.at.xyz, v = spark.fast.xyz;
        float3 air = fabs(p.x) < 0.5 && p.z < 0.0 ? gasFast(gas, p) : float3(0.0, 0.25, 0.0);
        // A small one goes where the air goes, and a large one flies. Ash is lighter than any of them.
        bool isAsh = hearthIsAsh(id);
        float light = isAsh ? 6.0 : 1.0 + 3.0 * spark.fast.w;
        v += (air * (isAsh ? 0.55 : 1.25) - v) * (1.0 - exp(-step.dt * light))
            + float3(0.0, isAsh ? 0.0 : -1.5 * (1.0 - spark.fast.w) * step.dt, 0.0);
        float3 q = p * 9.0 + float3(0.0, 0.0, step.number * 0.02);
        v += step.dt * 7.0 * (float3(hearthNoise(q), hearthNoise(q + 17.0), hearthNoise(q + 41.0)) - 0.5);
        bool wasBehind = p.z < -kHearthFront, wasInside = p.z < 0.0;
        p += v * step.dt;
        if ((wasInside || p.z < 0.0) && gasStone(float3(p.xy, min(p.z, -0.001))) < 0.0) {
            // The stones above the opening. Whatever is behind them goes on up the chimney, what has left the
            // fireplace stays in front of them, and what comes from below bounces off the arch.
            if (wasBehind || !wasInside) {
                p.z = wasBehind ? -kHearthFront - 0.002 : 0.002;
                v.z = (wasBehind ? -0.4 : 0.4) * fabs(v.z);
            } else {
                float2 from = p.xy - float2(0.0, kHearthArchFoot);
                float2 out = normalize(from);
                p.xy -= out * max(length(from) - kHearthArch + 0.002, 0.0);
                v.xy -= out * 1.4 * max(dot(v.xy, out), 0.0);
            }
        }
        if (p.y < kHearthFloor + 0.004) {
            p.y = kHearthFloor + 0.004;
            v = float3(v.x * 0.5, fabs(v.y) * 0.35, v.z * 0.5);
        }
        if (p.z < 0.0 && fabs(p.x) > hearthHalf(p.z) - 0.01) {
            v.x = -0.4 * v.x;
            p.x = sign(p.x) * (hearthHalf(p.z) - 0.01);
        }
        if (p.z < -kHearthDeep + 0.01) { v.z = fabs(v.z) * 0.4; p.z = -kHearthDeep + 0.01; }
        spark.at = float4(p, spark.at.w - step.dt / (isAsh ? 3.6 : 0.7 + 1.5 * spark.fast.w));
        spark.fast.xyz = v;
    }
    sparks[id] = spark;
}

struct HearthSparkOut {
    float4 position [[position]];
    float3 color;
    float2 across;   // -1...1 along it and across it
    float2 front;    // where the line of sight goes through the front of the fireplace
    float behind;    // 1 while it is behind that
};

vertex HearthSparkOut holidaysSparkVertex(uint corner [[vertex_id]], uint id [[instance_id]],
                                          constant VizUniforms& u [[buffer(0)]],
                                          constant HearthFrame& f [[buffer(3)]],
                                          const device HearthSpark* sparks [[buffer(4)]]) {
    HearthSparkOut out = {};
    HearthSpark spark = sparks[id];
    if (spark.at.w <= 0.0) { out.position = float4(-3.0, -3.0, 0.0, 1.0); return out; }
    float2 size = f.canvas.size / f.pixel;   // of the canvas, in pixels
    float2 head = hearthPlace(f.canvas, spark.at.xyz) * size;
    float2 tail = hearthPlace(f.canvas, spark.at.xyz - spark.fast.xyz * 0.014) * size;
    float2 way = head - tail;
    float far = length(way);
    way = far > 0.01 ? way / far : float2(0.0, 1.0);
    // About as thick as a real one, and never thinner than a pixel, or it flickers. Then it is dimmer.
    float thick = (0.0005 + 0.0008 * spark.fast.w * spark.fast.w) / f.pixel;
    float wide = max(thick, 0.8);
    float2 at = float2(corner & 1 ? 1.0 : -1.0, corner & 2 ? 1.0 : -1.0);
    float2 place = 0.5 * (head + tail) + way * at.x * (0.5 * far + 1.6 * wide)
                 + float2(-way.y, way.x) * at.y * 1.6 * wide;
    float2 uv = place / size;
    out.position = float4(uv * 2.0 - 1.0, 0.0, 1.0);
    out.across = at;
    out.front = f.canvas.corner + uv * f.canvas.size;
    out.behind = spark.at.z < 0.0 ? 1.0 : 0.0;
    float t = spark.at.w;
    float3 p = spark.at.xyz;
    HearthHue hue = hearthHueAt(p, f.time, u);
    if (hearthIsAsh(id)) {
        // It turns over as it goes, and only the light of the fire shows it.
        float turn = 0.35 + 0.65 * fabs(sin(f.time * (3.0 + 5.0 * spark.fast.w) + float(id)));
        float3 gray = mix(hue.body, float3(dot(hue.body, float3(0.33))), 0.45) * 0.55 * turn;
        out.color = (gray * smoothstep(0.0, 0.3, t) + hue.body * 6.0 * smoothstep(0.86, 1.0, t))
                  * saturate(1.6 * thick / wide);
        return out;
    }
    float twinkle = 0.75 + 0.5 * scatter(id * 31u + uint(f.time * 17.0));
    out.color = mix(hue.body, hue.core, 0.7 * smoothstep(0.4, 1.0, t)) * smoothstep(0.0, 0.5, t) * twinkle
              * 7.0 * (thick / wide) * (0.35 + 0.65 * smoothstep(0.0, 6.0, 6.0 / max(far, 1.0)));
    return out;
}

fragment float4 holidaysSparkFragment(HearthSparkOut in [[stage_in]]) {
    if (in.behind > 0.5 && hearthOpening(in.front) > 0.0) { return float4(0.0); }
    float2 d = fabs(in.across);
    float round = saturate(1.0 - d.y * d.y) * smoothstep(1.0, 0.6, d.x);
    return float4(in.color * round * round, 0.0);
}

// ---- The flames of the candles

struct HearthCandleOut {
    float4 position [[position]];
    float2 at;
    float light;
    float seed;
};

vertex HearthCandleOut holidaysCandleVertex(uint corner [[vertex_id]], uint id [[instance_id]],
                                            constant HearthFrame& f [[buffer(3)]]) {
    HearthCandleOut out;
    float2 at = float2(corner & 1 ? 1.0 : -1.0, corner & 2 ? 1.0 : 0.0);
    float3 wick = kHearthCandle[id].xyz;
    float2 uv = hearthPlace(f.canvas, wick + float3(at.x * 0.040, at.y * 0.105 - 0.030, 0.0));
    out.position = float4(uv * 2.0 - 1.0, 0.0, 1.0);
    out.at = float2(at.x * 0.040, at.y * 0.105 - 0.030);
    out.light = f.candles[id];
    out.seed = float(id) * 13.7;
    return out;
}

fragment float4 holidaysCandleFragment(HearthCandleOut in [[stage_in]],
                                       constant HearthFrame& f [[buffer(3)]]) {
    if (in.light < 0.01) { return float4(0.0); }
    float2 p = in.at;
    // It stands still for the most part, leans now and then, and gets longer and shorter.
    float lean = hearthNoise(float3(f.time * 0.9, in.seed, 0.0)) - 0.5;
    float tall = 0.034 * (0.86 + 0.28 * hearthNoise(float3(f.time * 2.3, in.seed, 5.0)))
               * (0.4 + 0.6 * in.light);
    float up = p.y / tall;
    p.x -= lean * 0.010 * max(up, 0.0) * max(up, 0.0);
    // A drop that is widest a quarter of the way up.
    float wide = 0.0062 * sqrt(saturate(up * 4.0 + 0.10)) * pow(saturate(1.0 - up), 0.75) * 1.5;
    float body = up > -0.03 && up < 1.0 ? smoothstep(wide, wide * 0.55, fabs(p.x)) : 0.0;
    float hot = smoothstep(0.0, 0.45, up);
    float3 color = mix(float3(0.10, 0.17, 0.75) * 0.5, float3(1.0, 0.52, 0.16) * 7.0, hot) * body;
    float2 q = (p - float2(0.0, tall * 0.5)) / float2(0.012, 0.018);
    color += float3(1.0, 0.42, 0.10) * 0.55 * exp(-dot(q, q) * 0.55);
    return float4(color * in.light, 0.0);
}

// ---- The coals

// The coals: a heap of lumps, each in its cell of the hearth, with ash between them. `which` is a number of
// its own for each lump, 0...1.
static float hearthCoals(float3 p, thread float& which) {
    which = 0.5;
    float high = hearthHeap(p.xz);
    float ground = p.y - kHearthFloor - high;
    if (ground >= 0.036) { return ground - 0.016; }
    // Where no lump reaches there is only the bare floor, which is the room's. A lump that lies across the
    // edge of the heap has to be whole, or rays land inside of it and it is full of dots.
    if (hearthOut(p.xz) > 1.62) { return max(0.7 * ground, 0.006); }
    // Level with the floor where the heap ends.
    float deep = 0.012 * smoothstep(0.004, 0.020, high);
    float d = ground + deep;
    if (high <= 0.0) { d = max(0.7 * ground, 0.006); }
    // The cells are turned, or the front of the heap is a row of teeth.
    const float size = 0.037;
    float2 grid = rot2(p.xz, -0.6) / size;
    int2 cell = int2(floor(grid - 0.5));
    for (int i = 0; i < 4; i++) {
        int2 c = cell + int2(i & 1, i >> 1);
        float any = scatter(c + 4000), other = scatter(c + 9000);
        float2 middle = rot2((float2(c) + 0.25 + 0.5 * float2(any, other)) * size, 0.6);
        float up = hearthHeap(middle);
        float round = (0.009 + 0.017 * scatter(c + 2000)) * smoothstep(0.0, 0.006, up);
        if (round <= 0.0) { continue; }
        float3 way = p - float3(middle.x, kHearthFloor + up * (0.76 + 0.34 * other), middle.y);
        way.xz = rot2(way.xz, any * -6.0);
        way.xy = rot2(way.xy, (other - 0.5) * 0.9);
        float lump = 0.55 * length(way * float3(1.0, 1.2, 1.0))
                   + 0.45 * max3(fabs(way.x), fabs(way.y) * 1.15, fabs(way.z)) * 1.25 - round;
        if (lump < d) { d = lump; which = scatter(c + 6000); }
    }
    // What makes it rough only matters close by.
    return 0.8 * (d > 0.008 ? d - 0.002 : d + (hearthNoise(p * 90.0) - 0.5) * 0.004);
}

static float hearthCoals(float3 p) {
    float which;
    return hearthCoals(p, which);
}

// ---- How deep the logs and the coals are
//
// They hardly ever move, so a picture as large as that of the flames remembers it. In it 1 is where there are
// none. Whoever wants to know it better begins to look a little in front of that.

constant float kHearthNear = 0.006;

// The logs, with their bark and their broken ends. With smooth ones the flames behind a log ended where it
// would have its edge if it were smooth, and that was a line as straight as a ruler.
kernel void holidaysWood(uint2 pixel [[thread_position_in_grid]],
                         constant HearthFrame& f [[buffer(0)]],
                         texture2d<float, access::write> wood [[texture(0)]]) {
    float2 uv = (float2(pixel) + 0.5) / float2(wood.get_width(), wood.get_height());
    float3 way = hearthLook(f.flames, float2(uv.x, 1.0 - uv.y));
    float3 enter = kHearthEye + way * (kHearthEye.z / -way.z);
    way /= -way.z;
    float stop = 1.0;
    for (int log = 0; log < 4; log++) {
        float2 span = hearthLogSpan(enter, way, f, log, 0.0);
        float t = max(span.x, 0.03), far = min3(span.y, stop, kHearthDeep);
        for (int i = 0; i < 60 && t < far; i++) {
            float d = hearthLog(enter + way * t, f, log).d;
            if (d < 0.0002) { stop = t; break; }
            t += max(0.8 * d, 0.0004);
        }
    }
    wood.write(float4(stop), pixel);
}

// The coals, which never move at all.
kernel void holidaysBed(uint2 pixel [[thread_position_in_grid]],
                        constant HearthView& flames [[buffer(0)]],
                        texture2d<float, access::write> bed [[texture(0)]]) {
    float2 uv = (float2(pixel) + 0.5) / float2(bed.get_width(), bed.get_height());
    float3 way = hearthLook(flames, float2(uv.x, 1.0 - uv.y));
    float3 enter = kHearthEye + way * (kHearthEye.z / -way.z);
    way /= -way.z;
    float stop = 1.0;
    if (fabs(enter.x) < 0.48) {
        // The heap is as high as this at the most, and there is nothing in front of it or beside it.
        const float top = kHearthFloor + 0.080;
        float t = max((top - enter.y) / min(way.y, -1e-4), 0.0);
        float far = min(0.42, (kHearthFloor - 0.002 - enter.y) / min(way.y, -1e-4));
        for (int i = 0; i < 96 && t < far; i++) {
            float d = hearthCoals(enter + way * t);
            if (d < 0.0005) { stop = t; break; }
            t += d * 0.85;
        }
    }
    bed.write(float4(stop), pixel);
}

// The cracks between the blocks into which wood breaks when it chars, from 0 to 1 in the middle of one. The
// blocks are the cells around scattered points (S. Worley), thirteen of them around a log. A crack along the
// grain is wider than one across it. `pixel` is how much of this a pixel has: what is thinner is dimmer
// instead, or it would be a dotted line.
static float hearthCracks(float2 p, int log, float2 pixel) {
    int2 cell = int2(floor(p));
    float first = 9.0, second = 9.0;
    float2 one = 0.0, other = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            int2 c = cell + int2(x, y);
            int2 same = int2(c.x + 100 * log + 50, (c.y + 13) % 13);
            float2 point = float2(c) + 0.08 + 0.84 * float2(scatter(same), scatter(same + 700));
            float2 way = point - p;
            float d = 0.55 * fabs(way.x) + 0.75 * fabs(way.y) + 0.35 * length(way);
            if (d < first) { second = first; first = d; other = one; one = way; }
            else if (d < second) { second = d; other = way; }
        }
    }
    float2 slope = float2(0.55, 0.75) * (sign(one) - sign(other))
                 + 0.35 * (normalize(one + 1e-4) - normalize(other + 1e-4));
    float wide = 0.07 + 1.3 * length(slope * pixel);
    return smoothstep(wide, 0.0, second - first) * 0.07 / wide;
}

// The light of an ember that is so hot: a dark red about 0.3, and orange about 1.
static float3 hearthEmber(float hot, HearthHue h) {
    float3 color = mix(h.edge, h.body, smoothstep(0.30, 1.10, hot));
    return mix(color, h.core, 0.6 * smoothstep(1.00, 1.90, hot)) * 2.3 * hot * hot / (1.0 + 0.35 * hot * hot);
}

// What of a pixel is wood or coal in w, and its light. `at` is the pixel in the front of the fireplace. `start`
// is how deep behind it the first log is around there, and `bed` the first coal, 1 where there is none. `deep`
// is how deep the wood is that one sees there, and 1 for the coals.
static float4 hearthLogsSeen(float2 at, float start, float bed, constant HearthFrame& f, float3 lamps,
                             float3 lamp, HearthHue hue, thread float& deep) {
    deep = 1.0;
    float3 way = normalize(float3(at, 0.0) - kHearthEye);
    float3 enter = float3(at, 0.0);
    float t = 0.0, seen = 0.0;
    HearthWood wood = {1.0, 4, 0.0, float2(1.0, 0.0), -1.0};
    if (start < 1.0) {
        t = max(start - kHearthNear, 0.0) / -way.z;
        float far = min(t + 0.30, kHearthDeep / -way.z), closest = 1.0;
        HearthWood near = wood;
        // Along the edge of a log a ray goes in small steps. It has to get past it all the same, or one sees
        // the coals through the logs behind.
        float least = max(0.6 * f.pixel, 0.0016);
        bool4 can;
        for (int log = 0; log < 4; log++) {
            float2 span = hearthLogSpan(enter, way, f, log, 2.0 * f.pixel);
            can[log] = span.x < span.y && span.x < far && span.y > t;
        }
        for (int i = 0; i < 36 && t < far && any(can); i++) {
            near = {1.0, 4, 0.0, float2(1.0, 0.0), -1.0};
            for (int log = 0; log < 4; log++) {
                if (!can[log]) { continue; }
                HearthWood one = hearthLog(enter + way * t, f, log);
                if (one.d < near.d) { near = one; }
            }
            if (near.d < closest) { closest = near.d; wood = near; seen = t; }
            if (near.d < 0.35 * f.pixel) { break; }
            t += max(near.d * 0.72, least);
        }
        // A ray that only just misses it has some of it in its pixel.
        t = seen;
        seen = saturate(1.35 - closest / f.pixel);
        deep = -way.z * t;
    }
    float lump = 0.5;
    if (seen < 1.0 && bed < 1.0) {
        float s = max(bed - kHearthNear, 0.0) / -way.z, far = min(0.42, bed + 0.15) / -way.z;
        for (int i = 0; i < 40 && s < far; i++) {
            float d = hearthCoals(enter + way * s, lump);
            if (d < 0.4 * f.pixel) {
                t = s;
                wood = {d, 4, 0.0, float2(1.0, 0.0), -1.0};
                seen = deep = 1.0;
                break;
            }
            s += d * 0.85;
        }
    }
    if (seen <= 0.0) { return float4(0.0); }

    float3 p = enter + way * t;
    const float2 k = float2(1.0, -1.0);
    float e = max(0.0012, f.pixel);
    float4 slope;
    if (wood.which == 4) {
        slope = float4(hearthCoals(p + k.xyy * e), hearthCoals(p + k.yyx * e), hearthCoals(p + k.yxy * e),
                       hearthCoals(p + k.xxx * e));
    } else {
        slope = float4(hearthLog(p + k.xyy * e, f, wood.which).d, hearthLog(p + k.yyx * e, f, wood.which).d,
                       hearthLog(p + k.yxy * e, f, wood.which).d, hearthLog(p + k.xxx * e, f, wood.which).d);
    }
    float3 n = normalize(k.xyy * slope.x + k.yyx * slope.y + k.yxy * slope.z + k.xxx * slope.w);
    // Air makes a coal glow, and the air wanders.
    float draft = hearthNoise(float3(p.xz * 11.0, f.time * 0.33)) * 0.6
                + hearthNoise(float3(p.xz * 27.0, f.time * 0.6)) * 0.4;
    float3 color, glow;
    if (wood.which == 4) {
        // An ember glows from the inside: a dark red at first, and then orange. One that lies on top cools at
        // its upper side and has ash there, and between them it is the hottest. The crust is full of cracks.
        float fine = 0.55 * hearthNoise(p * 105.0) + 0.45 * hearthNoise(p.zxy * 247.0);
        float below = smoothstep(0.012, -0.012, p.y - kHearthFloor - hearthHeap(p.xz));
        float ash = smoothstep(0.50, 1.05, n.y + 0.9 * (fine - 0.5) + 0.35 * (lump - 0.5));
        float crust = smoothstep(0.72, 0.30, fine + 0.25 * (n.y - 0.3));
        float middle = smoothstep(1.35, 0.35, hearthOut(p.xz) + 0.5 * (lump - 0.5));
        float hot = f.glow * (0.30 + 0.62 * lump * lump + 0.42 * below) * (0.45 + 1.10 * draft)
                  * (0.25 + 0.75 * middle) * (1.0 - 0.6 * ash) * (0.60 + 0.55 * crust);
        color = mix(float3(0.014, 0.012, 0.011), float3(0.105, 0.099, 0.094), 0.85 * ash);
        glow = hearthEmber(hot, hue);
    } else {
        // Charred wood breaks into blocks, longer along the grain than across it, and it glows between them,
        // most where the fire has been longest: below. Here and there the bark still holds.
        float turn = atan2(wood.around.y, wood.around.x) / 6.2831853 + 0.5;
        float3 on = float3(wood.along * 22.0, wood.around * 2.0 + float(wood.which) * 9.0);
        float warp = hearthNoise(on * float3(1.0, 1.4, 1.4)), other = hearthNoise(on + 60.0);
        float charred = 0.55 * hearthNoise(on * float3(0.42, 0.7, 0.7) + 11.0) + 0.45 * other;
        charred = smoothstep(0.36, 0.58, charred + 0.10 * saturate(-n.y));
        float2 block = float2(20.0, 38.0 / max(-dot(n, way), 0.12)) * f.pixel;
        float crack = 1.25 * charred * hearthCracks(float2(wood.along / 0.050 + 0.5 * warp,
                                                           turn * 13.0 + 0.5 * other), wood.which, block);
        float low = saturate(0.50 - 0.70 * n.y) + 0.06;
        float middle = saturate(1.25 - fabs(p.x) / 0.30);
        // Bark, with its furrows, and ash where the wood has burned away.
        float furrow = hearthNoise(float3(wood.along * 30.0, wood.around * 11.0 + float(wood.which) * 5.0));
        float ash = smoothstep(0.50, 0.80, hearthNoise(on * 3.1 + 80.0)) * saturate(0.3 + n.y) * charred;
        color = mix(mix(float3(0.050, 0.033, 0.022), float3(0.150, 0.105, 0.070), furrow * furrow),
                    float3(0.021, 0.018, 0.016) * (0.6 + 0.8 * furrow), 0.35 + 0.65 * charred);
        color = mix(color, float3(0.24, 0.225, 0.215), 0.8 * ash);
        color *= 1.0 - 0.75 * crack;
        // Only some of the cracks are open, and which ones changes slowly.
        float open = hearthNoise(float3(on.xy * 0.6, on.z * 0.6 + f.time * 0.03) + 20.0);
        open = smoothstep(0.48, 0.68, 0.6 * open + 0.4 * draft);
        if (wood.end > -0.003) {
            // The end, half burned. A sawn one has rings.
            bool isSawn = wood.along < 0.1 ? kHearthSawn[wood.which].x : kHearthSawn[wood.which].y;
            float ring = isSawn ? 0.5 + 0.5 * sin(length(cross(p, float3(0.0, 0.0, 1.0))) * 700.0) : furrow;
            color = mix(float3(0.13, 0.080, 0.042), float3(0.020), 0.45 + 0.5 * ring);
            crack = 0.0;
        }
        float hot = crack * (0.03 + 0.97 * open) * low * middle;
        float under = low * middle * open * draft;
        glow = mix(hue.edge, hue.body, saturate(0.9 * hot + 0.10)) * (hot * 9.0 + 1.6 * under * under)
             * f.glow;
    }
    // The flames are above and behind.
    float up = 0.35 + 0.65 * saturate(0.5 * n.y + 0.5);
    float rim = pow(saturate(1.0 + dot(n, way)), 2.5) * smoothstep(0.002, -0.008, wood.end);
    float share = mix(mix(lamps.x, lamps.y, smoothstep(-0.25, 0.0, p.x)), lamps.z,
                      smoothstep(0.0, 0.25, p.x));
    // The embers lie in the shadow of the logs, and the logs get their light from below.
    float3 light = color * lamp * share * (wood.which == 4 ? 0.55 * up : 1.3 * up + 3.0 * rim);
    if (wood.which < 4) {
        light += (color + 0.012) * hearthEmber(0.9 * f.glow, hue) * 1.6 * saturate(0.35 - 0.9 * n.y)
               * smoothstep(0.22, 0.02, p.y - kHearthFloor - 0.05) * saturate(1.3 - fabs(p.x) / 0.32);
    }
    // Toward its edge the heap is dust, and there the floor of the room shows.
    float whole = wood.which == 4 ? saturate(smoothstep(0.0, 0.016, hearthHeap(p.xz))
                                             + smoothstep(0.004, 0.008, p.y - kHearthFloor)) : seen;
    return float4(light + glow, whole);
}

// ---- Outside
//
// A night with snow, in the light of a moon that nobody sees.

// A row of firs, each in its cell of `wide` meters: how much of one there is at a place in x, and in y how
// much snow lies on it there. `foot` is where they stand.
static float2 hearthFirs(float2 p, float wide, float tall, float foot, int row, float soft) {
    float2 seen = 0.0;
    int cell = int(floor(p.x / wide - 0.5));
    for (int i = cell; i <= cell + 1; i++) {
        float any = scatter(uint(i + 700 + 300 * row)), other = scatter(uint(i + 5700 + 300 * row));
        float high = tall * (0.62 + 0.38 * any);
        float2 q = float2(p.x - (float(i) + 0.32 + 0.36 * other) * wide, foot + high - p.y);
        float down = q.y / high;
        if (down < -0.05 || down > 1.0) { continue; }
        // Tiers of branches, each wider than the one above. They hang down at their ends, and no two of them
        // are alike.
        float side = fabs(q.x) / high;
        float ragged = hearthNoise(float3(q / high * float2(34.0, 60.0), any * 90.0)) - 0.5;
        float tier = down * (6.0 + 3.0 * other) - 2.2 * side + 0.5 * ragged
                   + 0.8 * hearthNoise(float3(sign(q.x) * 3.0, down * 5.0, any * 50.0));
        float edge = 0.008 + 0.25 * down * (0.55 + 0.45 * fract(tier)) + 0.030 * ragged;
        float here = smoothstep(soft, -soft, (side - edge) * high) * smoothstep(-0.02, 0.01, down);
        float snow = smoothstep(0.50, 0.10, fract(tier) + 0.5 * ragged) * smoothstep(0.02, 0.20, down);
        if (here > seen.x) { seen = float2(here, snow); }
    }
    return seen;
}

// `p` is on the pane, in meters.
static float3 hearthNight(float2 p, float time, float snow) {
    float2 from = p - float2(p.x < 0.0 ? -kHearthWindow.x : kHearthWindow.x, kHearthWindow.y);
    float high = saturate((from.y + 0.6) / 1.2);
    float3 sky = mix(float3(0.050, 0.105, 0.215), float3(0.012, 0.030, 0.085), pow(high, 0.7));
    const float3 haze = float3(0.046, 0.096, 0.190);
    // Hills under snow, with a wood on the ridge that the haze nearly hides, and one tree after another
    // in front.
    float far = -0.17 + 0.05 * sin(p.x * 3.1 + 0.4) + 0.018 * sin(p.x * 9.0);
    float2 wood = hearthFirs(float2(p.x, from.y), 0.075, 0.13, far - 0.015, 0, 0.0030);
    sky = mix(sky, mix(haze, float3(0.018, 0.042, 0.090), 0.80), wood.x);
    sky = mix(sky, float3(0.062, 0.124, 0.232), smoothstep(0.004, -0.004, from.y - far));
    if (p.x < 0.0) {
        // Somebody else is at home as well.
        float2 house = from - float2(-0.055, far - 0.012);
        float wall = max(fabs(house.x) - 0.026, max(house.y - 0.026, -house.y));
        float roof = max(fabs(house.x) + 1.5 * (house.y - 0.050), 0.024 - house.y) - 0.002;
        sky = mix(sky, float3(0.018, 0.026, 0.045), smoothstep(0.002, -0.002, wall));
        sky = mix(sky, float3(0.120, 0.200, 0.330), smoothstep(0.002, -0.002, roof));
        float2 pane = fabs(house - float2(-0.004, 0.012)) - float2(0.0075, 0.0065);
        sky += float3(1.0, 0.46, 0.13) * (1.5 * smoothstep(0.0015, -0.0015, max(pane.x, pane.y))
                                          + 0.10 * exp(-dot(house, house) / 0.0011));
    }
    // They leave a gap where one sees the house.
    float middle = -0.27 + 0.03 * sin(p.x * 4.3 + 2.0);
    float gap = smoothstep(0.20, 0.0, fabs(from.x + 0.055));
    float2 trees = hearthFirs(float2(p.x, from.y), 0.125, 0.37 - 0.20 * gap, middle - 0.03 - 0.08 * gap, 1,
                              0.0022);
    sky = mix(sky, mix(float3(0.008, 0.020, 0.041), float3(0.070, 0.136, 0.245), 0.45 * trees.y), trees.x);
    float near = -0.34 + 0.035 * sin(p.x * 2.4 + 1.0);
    sky = mix(sky, float3(0.095, 0.175, 0.310) * (0.75 + 0.5 * saturate((near - from.y) * 3.0)),
              smoothstep(0.035, -0.010, from.y - near));
    if (snow <= 0.0) { return sky; }
    // Curtains of flakes, one behind the other. Each cell has one flake, or none. Close to the pane there are
    // a few large ones, out of focus.
    float light = 0.0;
    const float sizes[4] = {0.230, 0.112, 0.074, 0.043};
    for (int i = 0; i < 4; i++) {
        float size = sizes[i];
        float2 q = p + float2(0.030 * sin(time * 0.35 + float(i) * 2.0) + time * (0.004 + 0.13 * size),
                              time * (0.06 + 1.15 * size)) + float(i) * 3.7;
        float2 cell = floor(q / size), in = q / size - cell;
        int2 c = int2(cell) + int2(500 + 100 * i, 700);
        float any = scatter(c), other = scatter(c + 311), third = scatter(c + 97);
        float2 middle = float2(0.3 + 0.4 * any + 0.12 * sin(time * (0.8 + any) + other * 6.3),
                               0.25 + 0.5 * other);
        float round = 0.020 + 0.050 * third * third, blur = i == 0 ? 0.040 : 0.012;
        light += smoothstep(round + blur, round - blur, length(in - middle))
               * step(scatter(c + 53), 0.62 * snow) * (i == 0 ? 0.11 : 0.32 - 0.07 * float(i));
    }
    return sky + light * float3(0.62, 0.78, 1.0);
}

// ---- The room

static float2 hearthOn(HearthView from, HearthView to, float2 uv) {
    float2 at = (from.corner + uv * from.size - to.corner) / to.size;
    return float2(at.x, 1.0 - at.y);
}

fragment float4 holidaysRoomFragment(FSQuadOut in [[stage_in]],
                                     constant VizUniforms& u [[buffer(0)]],
                                     constant float* bands [[buffer(1)]],
                                     constant HearthFrame& f [[buffer(3)]],
                                     const device float4& lamps [[buffer(4)]],
                                     texture2d<float> colors [[texture(0)]],
                                     texture2d<float> fires [[texture(1)]],
                                     texture2d<float> wires [[texture(2)]],
                                     texture2d<float> rest [[texture(3)]],
                                     texture2d<float> mirrors [[texture(4)]],
                                     texture2d<float> flames [[texture(5)]],
                                     texture2d<float> front [[texture(6)]],
                                     texture2d<float> even [[texture(7)]],
                                     texture2d<float> wood [[texture(8)]],
                                     texture2d<float> beds [[texture(9)]]) {
    float2 at = hearthOn(f.canvas, f.plate, in.uv);
    float2 world = f.canvas.corner + in.uv * f.canvas.size;
    float4 color = colors.sample(plateSmooth, at), fire = fires.sample(plateSmooth, at);
    float4 wire = wires.sample(plateSmooth, at), other = rest.sample(plateSmooth, at);
    float3 skin = color.rgb * color.rgb;
    fire *= fire;

    // Firelight. Farther away it is a little redder than at the hearth, as the walls between have taken their
    // part.
    HearthHue left = hearthHue(0.0, hearthAlongPalette(float3(-0.25, 0.3, -0.2), f.time), u);
    HearthHue right = hearthHue(1.0, hearthAlongPalette(float3(0.25, 0.3, -0.2), f.time), u);
    float3 lampLeft = mix(left.body, left.core, 0.55), lampRight = mix(right.body, right.core, 0.55);
    float3 lampMiddle = 0.5 * (lampLeft + lampRight);
    float3 strong = (lamps.xyz + 0.020 * f.glow) * (1.0 + 0.16 * f.swell);
    float3 light = 10.0 * (fire.x * strong.x * lampLeft + fire.y * strong.y * lampMiddle
                           + fire.z * strong.z * lampRight);
    if (fire.w > 0.0005) {
        // Each candle lights what is near it.
        float4 near;
        for (int i = 0; i < 4; i++) {
            float2 d = world - (kHearthEye.xy + (kHearthCandle[i].xy - kHearthEye.xy) * 1.03);
            near[i] = 1.0 / (dot(d, d) + 0.002);
        }
        light += float3(1.0, 0.50, 0.16) * fire.w * 5.0 * dot(near, f.candles) / dot(near, float4(1.0));
    }
    light += float3(0.10, 0.22, 0.50) * other.x * other.x * 1.6;
    float4 mirror = mirrors.sample(plateSmooth, at);
    light += mix(left.edge, left.body, 0.7) * mirror.w * mirror.w * f.glow * f.glow * 5.5;
    float3 result = skin * light;

    // The chain. A bulb itself is far brighter than what it lights, but one that is off is only colored
    // glass: the eye goes by the bulbs, and all of them bright would hide the beat.
    float4 on = 0.0;
    float bulb = other.w, twinkle = 1.0;
    int which = 0;
    if (any(wire > 0.004) || bulb > 0.004) {
        // The treble twinkles in it, every few centimeters another band.
        float2 grid = world / 0.052;
        float2 cell = floor(grid), way = smoothstep(0.15, 0.85, grid - cell);
        float4 bright;
        for (int i = 0; i < 4; i++) {
            int2 c = int2(cell) + int2(i & 1, i >> 1) + 600;
            bright[i] = heard(u, bandAt(bands, 0.68 + 0.30 * scatter(c))) * (0.4 + 1.2 * scatter(c + 77));
        }
        twinkle = 0.55 + 1.15 * mix(mix(bright.x, bright.y, way.x), mix(bright.z, bright.w, way.x), way.y);
        // A light runs along the garland and up the tree. Where it is all four wires are lit, and the others
        // hold back for it.
        float run = fabs(world.x) + 0.6 * max(fabs(world.y - 1.12) - 0.1, 0.0);
        float crest = exp(-pow((run - f.wave.x) / 0.115, 2.0));
        on = float4(f.wires[0].w, f.wires[1].w, f.wires[2].w, f.wires[3].w) * (1.0 - 0.45 * f.wave.y)
           + 2.6 * f.wave.y * crest;
        // Where a bulb takes up a part of the pixel, the wire that it is on has that much more in it.
        for (int i = 1; i < 4; i++) { which = wire[i] > wire[which] ? i : which; }
        wire[which] = max(wire[which] - bulb, 0.0);
        wire /= max(1.0 - bulb, 0.05);
        float4 w = wire * wire * on;
        float3 chain = w.x * f.wires[0].rgb + w.y * f.wires[1].rgb + w.z * f.wires[2].rgb
                     + w.w * f.wires[3].rgb;
        result += (skin * 4.0 + 0.05) * chain * twinkle;
    }

    float3 shine = 0.0;
    if (color.a > 0.02) {
        float2 seen = hearthPlace(f.flames, float3(mirror.xy, kHearthFireAt));
        float blurred = log2(max(mirror.z * float(flames.get_height()) * 0.35, 1.0));
        float2 inside = smoothstep(-0.02, 0.05, seen) * smoothstep(1.02, 0.95, seen);
        shine = color.a * color.a * mix(skin * 2.0, float3(1.0), 0.5) * inside.x * inside.y
              * flames.sample(hearthSmooth, float2(seen.x, 1.0 - seen.y), level(blurred)).rgb
              * even.sample(hearthSmooth, float2(seen.x, 1.0 - seen.y)).x;
        result += shine;
    }
    if (bulb > 0.004) {
        // Glass is brightest and palest where one looks through the most of it.
        float deep = skin.g * smoothstep(0.4, 1.0, bulb), power = 1.15 * max(on[which] * twinkle - 0.18, 0.0);
        float3 tint = f.wires[which].rgb;
        float3 glass = tint * tint * (light + 0.03) * (0.04 + 0.30 * deep * deep) + shine
                     + mix(tint, float3(1.0, 0.9, 0.8), 0.40 * deep * deep * saturate(power)) * power * power
                       * sqrt(power) * mix(1.2, 11.0, deep * deep);
        // Mixed as they come out of the film curve, or the edge of a bright one would be a row of steps.
        float3 under = result / (1.0 + max3(result.r, result.g, result.b));
        glass /= 1.0 + max3(glass.r, glass.g, glass.b);
        glass = mix(under, glass, bulb);
        result = glass / max(1.0 - max3(glass.r, glass.g, glass.b), 0.02);
    }
    if (other.z > 0.0) {
        float2 pane = kHearthEye.xy + (world - kHearthEye.xy) * ((kHearthEye.z - kHearthWall) / kHearthEye.z);
        result += other.z * hearthNight(pane, f.time, u.p[kHolidaysSnow]);
    }

    float ember = 0.0;
    if (other.y > 0.0) {
        float2 on = hearthOn(f.canvas, f.flames, in.uv);
        float4 burning = flames.sample(hearthSmooth, on, level(0.0));
        if (world.y < 0.50 && fabs(world.x) < 0.47) {
            float4 four = wood.gather(hearthSmooth, on), low = beds.gather(hearthSmooth, on);
            float start = min(min(four.x, four.y), min(four.z, four.w));
            float bed = min(min(low.x, low.y), min(low.z, low.w));
            if (start < 1.0 || bed < 1.0) {
                HearthHue hue = hearthHueAt(float3(world, -0.2), f.time, u);
                float deep;
                float3 lamp = mix(hue.body, hue.core, 0.55);
                float4 log = hearthLogsSeen(world, start, bed, f, strong, lamp, hue, deep);
                result = mix(result, log.rgb, log.a * other.y);
                ember = log.a * other.y * (deep == 1.0 ? 1.0 : 0.6);
                // What burns in front of it. The picture of that is coarser, and next to the edge of a log it
                // is about the one behind. So only those of its pixels count that are as deep.
                float2 grid = on * float2(front.get_width(), front.get_height()) - 0.5;
                float2 in = fract(grid);
                float4 share = float4((1.0 - in.x) * in.y, in.x * in.y, in.x * (1.0 - in.y),
                                      (1.0 - in.x) * (1.0 - in.y));
                share = share * exp(-fabs(four - deep) * 80.0) + share * 1e-4;
                float4x4 before = float4x4(front.gather(hearthSmooth, on, int2(0), component::x),
                                           front.gather(hearthSmooth, on, int2(0), component::y),
                                           front.gather(hearthSmooth, on, int2(0), component::z),
                                           front.gather(hearthSmooth, on, int2(0), component::w));
                burning = mix(burning, share * before / dot(share, float4(1.0)), log.a);
            }
        }
        burning.rgb *= even.sample(hearthSmooth, on).x;
        ember *= saturate(1.0 - 3.0 * burning.g);
        result = result * mix(1.0, burning.a, other.y) + other.y * burning.rgb;
    }
    float near = smoothstep(0.12, 0.05, max(hearthOpening(world), 0.10 - world.y));
    // No flame gets as far as the walls at the sides.
    near *= mix(1.0, 0.35, smoothstep(0.37, 0.46, fabs(world.x)));
    if (near > 0.0) {
        // The flames cross a place again and again, and a pure red flashes long before an orange does. So
        // nothing in here is redder than `mildRed` would leave it, which is this much green before the film
        // curve. In the rest of the room the finish may be laxer, and stockings and bulbs stay red. So do the
        // embers and the cracks in the wood where no flame is in front of them. Their light comes and goes
        // slowly.
        near *= 1.0 - 0.75 * ember;
        float strongest = max(0.9 * result.r, 0.0);
        result.g = max(result.g, near * min(0.43 * strongest, 0.155 * sqrt(strongest)) / 0.9);
    }
    return float4(result, 1.0);
}
