// Laser Show: a club seen from the crowd. Lasers in fog, a wall of LEDs, somebody who plays, and people.
//
// What is drawn, in this order:
//
//  1. laserWallFragment: the picture on the wall, one pixel for each LED.
//  2. laserHazeFragment: the light that hangs in the air around the lasers and in front of the wall, at a
//     quarter of the size. laserSheetFragment adds the sheets of light, which are smoke and need no more.
//  3. laserCoreFragment: a box in everybody's back. It has a depth, so nothing behind one costs anything.
//  4. laserRoomFragment: the wall, the truss, the stage and the booth, in one pass over everything.
//  5. Whoever plays, and then what comes toward the crowd in front of them: beams, the edges of the sheets,
//     the dots where beams meet a wall, and the lasers themselves. All of that is light, so it adds up, and
//     nothing has to be sorted. A beam is a strip a few pixels wide along its way.
//  6. The jets of fog on a Drop, and the crowd from the last row to the first.
//  7. HDRFinish: glow, film curve, canvas.
//
// The fog is a texture with depth that is made once. A sheet of light cuts through it, and that cut is what
// makes it look like one. LaserDesk.swift says where every laser points.

#include "Shared.h"

// Option slots, mirroring LaserShowVisualizer.Opt. LaserDesk reads the one for the beams.
constant int kLaserFog = 1;
constant int kLaserWall = 2;
constant int kLaserCrowd = 3;

// Mirrored by LaserDesk.Head and LaserDesk.Frame, which say what is in them.
struct LaserHead {
    float3 place, aim, across, color, air;
    float spread, round, wave, turn;
    float beams, beamLight, sheetLight;
    float low, high, reach, isUpper, number;
    float glow;
};
static_assert(sizeof(LaserHead) == 144, "LaserHead must stay like LaserDesk.Head");

struct LaserFrame {
    float3 first, second, airFirst, airSecond, drift, driftFine;
    float stage, room, ledsAcross, ledsUp;
    float lens, horizon, height, aside;
    float shot, shotLight, haze;
    float clip, wall, closed;
    float beatAge, groove, sway, hype, jump;
    float blast, blastLight, blastNumber;
    float now, light;
    float riders, riding;
    float idle;
};
static_assert(sizeof(LaserFrame) == 208, "LaserFrame must stay like LaserDesk.Frame");

constant float kLaserWallAt = 9.2;     // how far away the LEDs are
constant float kLaserWallFoot = 2.6;
constant float kLaserWallTall = 4.0;
constant float kLaserBack = 9.7;       // the wall behind them
constant float kLaserCeiling = 9.0;
constant float kLaserTruss = 8.2;      // the front of it, its middle and half of how high it is
constant float kLaserTrussAt = 6.98;
constant float kLaserTrussTall = 0.21;
constant float kLaserStage = 1.0;      // how high it is, and where its edge is
constant float kLaserEdge = 6.2;
constant float kLaserBooth = 7.4;      // how far away the front of the booth is, and how high its upper edge
constant float kLaserBoothTop = 2.70;
constant int kLaserBeamsEach = 16;     // at most, of one head
constant int kLaserStripsEach = 18;    // those and the two edges of its sheet
constant int kLaserTurns = 64;         // pieces of a beam's strip. Between them the fog is a straight line
constant int kLaserSheetTurns = 48;
constant float kLaserWide = 7.0;       // half of the strip, in radii of the beam

constexpr sampler laserAround(filter::linear, address::repeat);
constexpr sampler laserSmooth(filter::linear, address::clamp_to_edge);

// ---- The camera

// It looks straight ahead, and the horizon is moved down instead of the camera tilted, so whatever stands
// upright stays upright.
static float4 laserProject(constant VizUniforms& u, constant LaserFrame& f, float3 p) {
    float3 q = p - float3(f.aside, f.height, 0.0);
    return float4(q.x * f.lens * u.resolution.y / u.resolution.x, q.y * f.lens + f.horizon * q.z, 0.1, q.z);
}

// The same place in the picture, but behind everybody in the crowd. In front of somebody a beam would be
// drawn over the box in their back, which is nearer than their outline, and that outline covers it everywhere
// else.
static float4 laserBehind(float4 at) {
    at.z = min(at.z, 0.1 / kLaserEdge * at.w);
    return at;
}

// What a place in the picture looks at: a point one meter ahead.
static float3 laserLook(constant VizUniforms& u, constant LaserFrame& f, float2 uv) {
    float2 p = (uv * 2.0 - 1.0) * float2(u.resolution.x / u.resolution.y, 1.0);
    return float3(p.x, p.y - f.horizon, f.lens) / f.lens;
}

// How large a pixel is one meter ahead.
static float laserPixel(constant VizUniforms& u, constant LaserFrame& f) {
    return 2.0 / (f.lens * u.resolution.y);
}

// ---- The fog

static float laserGradient(int3 cell, float3 off, int circle) {
    cell = ((cell % circle) + circle) % circle;
    uint3 c = uint3(cell) * uint3(1597334677u, 3812015801u, 2798796415u);
    uint h = scramble(c.x ^ c.y ^ c.z ^ uint(circle));
    float3 g = float3(h & 1023u, (h >> 10) & 1023u, (h >> 20) & 1023u) / 511.5 - 1.0;
    return dot(g, off);
}

// K. Perlin's gradient noise that is the same again after `circle` cells.
static float laserPerlin(float3 p, int circle) {
    int3 i = int3(floor(p));
    float3 f = fract(p), w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float v[8];
    for (int k = 0; k < 8; k++) {
        int3 c = int3(k & 1, (k >> 1) & 1, k >> 2);
        v[k] = laserGradient(i + c, f - float3(c), circle);
    }
    return mix(mix(mix(v[0], v[1], w.x), mix(v[2], v[3], w.x), w.y),
               mix(mix(v[4], v[5], w.x), mix(v[6], v[7], w.x), w.y), w.z);
}

static float laserPuffs(float3 p) {
    float sum = 0.0, share = 0.6;
    for (int k = 4; k <= 32; k *= 2) {
        sum += share * laserPerlin(p * float(k), k);
        share *= 0.52;
    }
    return sum;
}

// Smoke in still air: puffs that have been pulled along by other puffs, so they have threads and folds.
kernel void laserFogKernel(texture3d<float, access::write> fog [[texture(0)]],
                           uint3 id [[thread_position_in_grid]]) {
    float3 p = (float3(id) + 0.5) / float(fog.get_width());
    float3 pull = float3(laserPerlin(p * 4.0 + 1.7, 4), laserPerlin(p.zxy * 4.0 + 2.3, 4),
                         laserPerlin(p.yzx * 4.0 + 5.1, 4));
    float v = laserPuffs(p + 0.17 * pull);
    fog.write(float4(saturate(0.5 + 0.85 * v)), id);
}

// How thick it is at a place, about 0 to 1, with 0.45 or so in the middle.
static float laserFog(constant LaserFrame& f, texture3d<float> fog, float3 p) {
    float wide = fog.sample(laserAround, p * float3(0.105, 0.15, 0.105) + f.drift).x;
    float fine = fog.sample(laserAround, p * float3(0.29, 0.41, 0.29) + f.driftFine + 0.35 * wide).x;
    return saturate(1.5 * (0.62 * wide + 0.38 * fine) - 0.25);
}

// The drift begins again after one turn of the texture, so nothing but a whole number may stand in front of
// it.
static float3 laserDrift(float3 drift, int times) { return drift * float(times); }

// The same with its smallest threads, for the sheets, which come close to the camera.
static float laserSmoke(constant LaserFrame& f, texture3d<float> fog, float3 p) {
    float wide = fog.sample(laserAround, p * float3(0.105, 0.15, 0.105) + f.drift).x;
    float fine = fog.sample(laserAround, p * float3(0.27, 0.38, 0.27) + f.driftFine + 0.45 * wide).x;
    float3 at = p * float3(0.74, 0.9, 0.74) + laserDrift(f.driftFine.zxy, 2) + 0.5 * fine;
    float wisp = fog.sample(laserAround, at).x;
    return saturate(2.1 * (0.42 * wide + 0.36 * fine + 0.22 * wisp) - 0.62);
}

// ---- Where the light goes

// How far it is to a wall, the floor or the ceiling.
static float laserReach(constant LaserFrame& f, float3 from, float3 way) {
    float3 to = select(float3(-f.room, 0.0, -9.0), float3(f.room, kLaserCeiling, kLaserBack), way > 0.0);
    float3 t = abs(to - from) / max(abs(way), 1e-4);
    return min3(t.x, t.y, t.z);
}

// The way of the light at `s` along the figure of a head, from -1 to 1. `off` is 1 or -1 for the two sides
// that the beams of a wave go to, and 0 for a sheet.
static float3 laserWay(constant LaserHead& h, float s, float off) {
    float3 up = cross(h.aim, h.across);
    float3 line = cos(s * h.spread) * h.aim + sin(s * h.spread) * h.across + off * h.wave * up;
    float turn = (0.5 * s + 0.5 + h.turn) * 6.2831853;
    float3 circle = cos(h.spread) * h.aim + sin(h.spread) * (cos(turn) * h.across + sin(turn) * up);
    return normalize(mix(line, circle, h.round));
}

static float laserBeamAt(constant LaserHead& h, int k) {
    float line = h.beams < 1.5 ? 0.0 : 2.0 * float(k) / (h.beams - 1.0) - 1.0;
    return mix(line, 2.0 * float(k) / h.beams - 1.0, h.round);
}

// How bright the beam at `s` is. Each has a place in the spectrum: the ones from below in the bass and those
// from above in the treble, with the lowest in the middle of a fan.
static float laserBeamLight(constant LaserHead& h, constant float* heard, float s) {
    float v = bandAt(heard, mix(h.low, h.high, abs(s)));
    return h.beamLight * (h.isUpper > 0.5 ? 0.16 + 1.5 * pow(v, 1.4) : 0.08 + 1.5 * pow(v, 1.8));
}

// Light that is thrown about loses what little it has of the other colors, or an orange would be brown.
static float3 laserDeep(float3 c) { return c * c / max(max3(c.r, c.g, c.b), 1e-3); }

// ---- The beams

struct LaserBeamOut {
    float4 position [[position]];
    float3 along;                                // meters from the laser, across the strip from -1 to 1, and
                                                 // 1 for the edge of a sheet
    float2 air;                                  // how thick the fog is, and how much of the beam there is
    float3 light [[center_no_perspective]];
};

// A corner of the strip of beam `k`, without the fog. The two after the last beam are the edges of the sheet:
// at full size, because at that of the haze they had stairs.
static LaserBeamOut laserStrip(constant VizUniforms& u, constant LaserFrame& f, constant LaserHead& h,
                               constant float* heard, int k, uint vid, thread float3& p) {
    LaserBeamOut out = {};
    out.position = float4(2.0, 2.0, 2.0, 1.0);
    bool isEdge = k >= kLaserBeamsEach;
    bool isOff = isEdge ? h.sheetLight < 0.003 || h.round > 0.5 : float(k) >= h.beams || h.beamLight < 0.003;
    if (isOff) return out;
    float s = isEdge ? (k > kLaserBeamsEach ? 1.0 : -1.0) : laserBeamAt(h, k);
    float3 way = laserWay(h, s, isEdge ? 0.0 : k & 1 ? 1.0 : -1.0);
    float end = min(laserReach(f, h.place, way), 30.0);
    // Up to the camera and no farther, in pieces that are shorter where it comes close.
    float3 eye = float3(f.aside, f.height, 0.0);
    if (way.z < 0.0) end = min(end, (0.12 - h.place.z) / way.z);
    float t = float(vid / 2) / float(kLaserTurns);
    float at = end * (1.0 - pow(1.0 - t, way.z < -0.3 ? 2.0 : 1.0));
    p = h.place + way * at;
    float pixel = laserPixel(u, f) * max(p.z, 0.12);
    float core = max(0.0085, 0.80 * pixel);
    float side = vid & 1 ? 1.0 : -1.0;
    float3 sideways = cross(way, normalize(p - eye));
    // One that comes straight at the camera would have all of its light in a single spot.
    float beside = length(cross(way, normalize(h.place - eye)));
    if (beside < 0.02) return out;
    sideways /= max(length(sideways), 1e-4);
    out.along = float3(at, side, isEdge ? 1.0 : 0.0);
    out.position = laserBehind(laserProject(u, f, p + sideways * side * core * kLaserWide));
    // The crowd is in its way, and what it lights there nobody sees.
    float down = p.z < kLaserEdge ? smoothstep(1.2, 1.75, p.y) : 1.0;
    out.air.y = smoothstep(0.25, 2.2, p.z) * smoothstep(h.reach, h.reach - 1.0, at);
    out.air.y *= mix(1.0, down, u.p[kLaserCrowd]);
    out.light = isEdge ? laserDeep(h.color) * h.sheetLight * h.glow * f.haze * u.p[kLaserFog]
                       : h.color * laserBeamLight(h, heard, s);
    // Where it can't be drawn as thin as it is, it is dimmer.
    out.light *= mix(1.0, 0.0085 / core, 0.6) * smoothstep(0.02, 0.12, beside);
    return out;
}

vertex LaserBeamOut laserBeamVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant float* heard [[buffer(1)]],
                                    constant LaserFrame& f [[buffer(3)]],
                                    constant LaserHead* heads [[buffer(4)]],
                                    texture3d<float> fog [[texture(0)]]) {
    float3 p = 0.0;
    LaserBeamOut out = laserStrip(u, f, heads[iid / uint(kLaserStripsEach)], heard,
                                  int(iid % uint(kLaserStripsEach)), vid, p);
    out.air.x = laserFog(f, fog, p);
    return out;
}

fragment float4 laserBeamFragment(LaserBeamOut in [[stage_in]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant LaserFrame& f [[buffer(3)]]) {
    float d = abs(in.along.y) * kLaserWide, b = in.along.x, thick = in.air.x;
    float strength = u.p[kLaserFog];
    float edge = 1.0 - in.along.y * in.along.y;
    if (in.along.z > 0.5) {
        // The mirrors slow down where they turn around, so a sheet is brightest there.
        float rim = exp(-0.60 * d * d) * edge * (0.25 + 1.5 * thick) / (0.5 + 0.16 * b);
        return float4(in.light * rim * 0.20 * in.air.y, 0.0);
    }
    // What one sees of a beam is the fog in it: where there is none, there is a gap.
    float core = exp(-0.75 * d * d) * mix(0.5, 0.10 + 3.4 * thick * thick, saturate(0.8 * strength));
    float halo = 0.13 * exp(-0.50 * d) * edge * edge * (0.2 + 1.8 * thick) * strength;
    float near = 0.07 + 0.55 * exp(-0.33 * b) + 9.0 * exp(-1.1 * b);
    float shot = f.shotLight * exp(-pow((b - f.shot) / 1.5, 2.0));
    float light = (core + halo) * near * (0.50 + 2.2 * shot) * mix(0.35, 1.0, saturate(strength)) * in.air.y;
    return float4(in.light * light * 1.35, 0.0);
}

// ---- The sheets

struct LaserSheetOut {
    float4 position [[position]];
    float3 world;
    float3 normal;
    float2 place;                                // along the figure, and how much of the way to the wall
    float3 light [[center_no_perspective]];
    float3 from [[center_no_perspective]];
    float2 kind [[center_no_perspective]];       // how round, and the number of the head
};

vertex LaserSheetOut laserSheetVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      constant LaserFrame& f [[buffer(3)]],
                                      constant LaserHead* heads [[buffer(4)]]) {
    LaserSheetOut out = {};
    constant LaserHead& h = heads[iid];
    out.position = float4(2.0, 2.0, 2.0, 1.0);
    if (h.sheetLight < 0.003) return out;
    // A little wider than what is lit, so that there is room for a soft edge.
    float s = (2.0 * float(vid / 2) / float(kLaserSheetTurns) - 1.0) * mix(1.06, 1.0, h.round);
    float3 way = laserWay(h, s, 0.0);
    float end = min(laserReach(f, h.place, way), 30.0);
    if (way.z < 0.0) end = min(end, (0.12 - h.place.z) / way.z);
    float at = vid & 1 ? end : 0.02;
    float3 p = h.place + way * at;
    out.world = p;
    float3 up = cross(h.aim, h.across);
    out.normal = mix(up, cross(way, laserWay(h, s + 0.02, 0.0)) * 50.0, h.round);
    out.place = float2(s, vid & 1 ? 1.0 : 0.0);
    out.position = laserProject(u, f, p);
    out.light = laserDeep(h.color) * h.sheetLight * h.glow * min(h.reach / 6.0, 1.0);
    out.from = h.place;
    out.kind = float2(h.round, h.number);
    return out;
}

fragment float4 laserSheetFragment(LaserSheetOut in [[stage_in]],
                                   constant VizUniforms& u [[buffer(0)]],
                                   constant LaserFrame& f [[buffer(3)]],
                                   constant LaserHead* heads [[buffer(4)]],
                                   texture3d<float> fog [[texture(0)]]) {
    constant LaserHead& h = heads[int(in.kind.y + 0.5)];
    float3 look = normalize(in.world - float3(f.aside, f.height, 0.0));
    float3 away = in.world - in.from;
    float b = length(away);
    float3 way = away / max(b, 1e-3), up = cross(h.aim, h.across);
    float line = atan2(dot(way, h.across), dot(way, h.aim)) / h.spread;
    float circle = atan2(dot(way, up), dot(way, h.across)) / 6.2831853;
    float s = in.kind.x > 0.5 ? circle : line;
    // The flatter one looks at it, the more of it there is in a pixel.
    float thin = min(1.0 / max(abs(dot(normalize(in.normal), look)), 0.05), 7.0);
    float thick = laserSmoke(f, fog, in.world);
    // Smoke close to the laser takes light away from all that is behind it, so there are streaks.
    float turn = s * 6.2831853;
    float2 around = in.kind.x > 0.5 ? 0.55 * float2(cos(turn), sin(turn)) : float2(s * 1.3, 0.3);
    float streak = fog.sample(laserAround, float3(around, 0.23 * in.kind.y + 0.04 * b + f.drift.z)).x;
    streak = smoothstep(0.25, 0.75, streak);
    float light = pow(thick, 2.0) * 2.0 * (0.25 + 1.2 * streak);
    light *= thin * 0.060 * f.haze / (0.5 + 0.16 * b);
    if (in.kind.x < 0.5) light *= saturate(0.5 + (1.0 - abs(s)) / (1.5 * max(fwidth(s), 1e-4)));
    light *= u.p[kLaserFog] * smoothstep(0.3, 2.5, in.world.z);
    return float4(in.light * light * 1.6 / (1.0 + 1.6 * light), 0.0);
}

// ---- Where the beams end, and where they come from

struct LaserDotOut {
    float4 position [[position]];
    float2 place;
    float3 light [[center_no_perspective]];
};

static LaserDotOut laserDot(constant VizUniforms& u, constant LaserFrame& f, constant LaserHead& h,
                            constant float* heard, int k, uint vid) {
    LaserDotOut out = {};
    out.position = float4(2.0, 2.0, 2.0, 1.0);
    if (float(k) >= h.beams || h.beamLight < 0.003) return out;
    float s = laserBeamAt(h, k);
    float3 way = laserWay(h, s, k & 1 ? 1.0 : -1.0);
    float end = laserReach(f, h.place, way);
    float3 p = h.place + way * end;
    if (end > 30.0 || end > h.reach || p.z < 0.8) return out;
    // On the wall that it is on.
    float3 one = float3(1.0, 0.0, 0.0), two = float3(0.0, 1.0, 0.0);
    if (p.y > kLaserCeiling - 0.01 || p.y < 0.01) two = float3(0.0, 0.0, 1.0);
    else if (abs(p.x) > f.room - 0.01) one = float3(0.0, 0.0, 1.0);
    out.place = float2(vid & 1 ? 1.0 : -1.0, vid & 2 ? 1.0 : -1.0);
    out.position = laserBehind(laserProject(u, f, p + 0.55 * (one * out.place.x + two * out.place.y)));
    out.light = h.color * laserBeamLight(h, heard, s);
    return out;
}

vertex LaserDotOut laserDotVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant float* heard [[buffer(1)]],
                                  constant LaserFrame& f [[buffer(3)]],
                                  constant LaserHead* heads [[buffer(4)]]) {
    return laserDot(u, f, heads[iid / uint(kLaserBeamsEach)], heard, int(iid % uint(kLaserBeamsEach)), vid);
}

fragment float4 laserDotFragment(LaserDotOut in [[stage_in]]) {
    float r = length(in.place) * 0.55;
    float light = 1.5 * exp(-pow(r / 0.045, 2.0)) + 0.16 * exp(-r / 0.10) * saturate(1.0 - r / 0.55);
    return float4(in.light * light, 0.0);
}

struct LaserLampOut {
    float4 position [[position]];
    float2 place;
    float3 light [[center_no_perspective]];
};

vertex LaserLampOut laserLampVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant LaserFrame& f [[buffer(3)]],
                                    constant LaserHead* heads [[buffer(4)]]) {
    constant LaserHead& h = heads[iid];
    LaserLampOut out;
    out.place = float2(vid & 1 ? 1.0 : -1.0, vid & 2 ? 1.0 : -1.0);
    out.position = laserProject(u, f, h.place + 0.75 * float3(out.place, 0.0));
    float3 toEye = normalize(float3(f.aside, f.height, 0.0) - h.place);
    float faces = saturate(dot(toEye, h.aim));
    out.light = h.color * (h.beamLight + 0.6 * h.sheetLight) * (0.4 + 0.6 * h.glow);
    out.light *= 0.45 + 0.9 * pow(faces, 3.0);
    return out;
}

fragment float4 laserLampFragment(LaserLampOut in [[stage_in]]) {
    float2 q = in.place * 0.75;
    float r = length(q), fade = saturate(1.0 - r / 0.75);
    float2 a = abs(q);
    float star = exp(-a.y / 0.010 - a.x / 0.16) + 0.5 * exp(-a.x / 0.010 - a.y / 0.09);
    float3 light = in.light * (0.5 * exp(-r / 0.10) + 0.8 * star) * fade * fade;
    light += (in.light + 0.5 * max3(in.light.r, in.light.g, in.light.b)) * 2.6 * exp(-pow(r / 0.045, 2.0));
    return float4(light, 0.0);
}

// ---- The air

// The light in the haze: around every laser, and in front of the wall. The option Fog isn't in it, because
// the same light falls on people, and without fog too.
fragment float4 laserHazeFragment(FSQuadOut in [[stage_in]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant LaserFrame& f [[buffer(3)]],
                                  constant LaserHead* heads [[buffer(4)]],
                                  constant float& count [[buffer(5)]],
                                  texture3d<float> fog [[texture(0)]],
                                  texture2d<float> wall [[texture(1)]]) {
    float3 look = laserLook(u, f, in.uv);
    float3 eye = float3(f.aside, f.height, 0.0);
    float near = laserFog(f, fog, eye + look * 3.2), far = laserFog(f, fog, eye + look * 7.0);
    float thick = 0.12 + 2.5 * pow(0.45 * near + 0.55 * far, 2.0);
    float3 light = 0.0;
    float2 here = look.xy;
    for (int i = 0; i < int(count); i++) {
        constant LaserHead& h = heads[i];
        float2 at = (h.place.xy - eye.xy) / h.place.z;
        float d = length(here - at);
        light += laserDeep(h.air) * h.glow * 0.0115 / (d * d * 7.0 + 0.05);
    }
    // What the wall throws into the room: what is on it, out of focus.
    float2 at = eye.xy + look.xy * kLaserWallAt - float2(0.0, kLaserWallFoot + 0.5 * kLaserWallTall);
    float3 glow = 0.0;
    for (int i = 0; i < 12; i++) {
        float turn = 2.4 * float(i), far = 1.9 * sqrt((float(i) + 0.5) / 12.0);
        float2 side = (at + far * float2(cos(turn), sin(turn))) / float2(f.stage, 0.5 * kLaserWallTall);
        float2 led = clamp(0.5 + 0.5 * side * float2(1.0, -1.0), 0.02, 0.98) * float2(f.ledsAcross, f.ledsUp);
        glow += wall.sample(laserSmooth, led / float2(wall.get_width(), wall.get_height())).rgb;
    }
    float beside = max(sdBox(at, float2(f.stage, 0.5 * kLaserWallTall)), 0.0);
    light += laserDeep(glow / 12.0) * 0.085 * exp(-0.75 * beside);
    // Something that is never quite out, or a quiet song would be a black picture.
    float low = exp(-3.0 * abs(look.y + 0.02));
    light += laserDeep(mix(f.airFirst, f.airSecond, 0.5 + 0.5 * sin(look.x * 1.7))) * (0.009 + 0.024 * low);
    light *= thick * f.haze;
    return float4(light, thick);
}

// ---- The wall of LEDs

// Which band a ridge has so far from the middle, and how high it is there. The outer half has the air, of
// which there is always little.
static float laserRidgeBand(float a) { return 0.03 + 0.72 * pow(a, 0.8); }
static float laserRidge(constant VizUniforms& u, float v, float a) {
    v = heard(u, v);
    return v * v * (1.0 - 0.3 * v * v) * (1.0 + 1.6 * a) * (1.0 - pow(a, 6.0));
}

// How long ago the sound was that something carries which set out `age` beats ago. A kick is loudest a moment
// after its beat, so for that long it still listens.
static float laserOnset(float age) { return max(age - 0.12, 0.0); }

// A band as it was then, with the slow wave that LaserDesk.heard has when there is nothing to hear.
static float laserPast(constant LaserFrame& f, texture2d<float> past, float band, float ago) {
    float wave = 0.5 + 0.5 * sin(3.1415927 * (band * 63.0 / 16.0 - (f.sway - ago) / 8.0));
    return max(bandAgo(past, f.now, band, ago), f.idle * (0.10 + 0.40 * wave));
}

// The clip that runs on it, as light at one LED. `at` is -1 to 1 and 0 to 1, `wide` how many times as wide as
// high the wall is, and `led` the size of an LED.
static float3 laserClip(constant VizUniforms& u, constant LaserFrame& f, constant float* heard,
                        texture2d<float> past, float2 at, float wide, float2 led) {
    float a = abs(at.x);
    int clip = int(f.clip + 0.5);
    if (clip == 0) {
        // The spectrum in columns of whole LEDs, with the bass in the middle.
        // The first one is on both sides of it.
        float across = 0.5 / led.x, each = max(round(across / 26.0), 3.0);
        float index = floor(a * across) + floor(0.5 * each), column = floor(index / each);
        float v = bandAt(heard, column * each / across);
        float top = 0.05 + 0.90 * v;
        float lit = step(at.y, top) * step(index - column * each, each - 1.5);
        float cap = step(top - 1.6 * led.y, at.y);
        return lit * mix(f.second * (0.30 + 0.45 * at.y / top), f.first * 1.25, cap);
    }
    if (clip == 1) {
        // Hexagons that set out in the middle, one on every beat, each turned a little farther than the one
        // before. They stay as bright as the bass was then, and their corners as the treble.
        float2 q = float2(at.x * wide * 0.62, (at.y - 0.5) * 2.0);
        float run = fract(f.sway);
        // About a twentieth of `sway`, and whole hexagons when that begins again.
        float side = 1.0471976;
        q = rot2(q, 0.20 * length(q) - 196.0 / 4096.0 * side * f.sway);
        float turn = atan2(q.y, q.x), off = turn - side * floor(turn / side + 0.5);
        float far = length(q) * cos(off) * 2.6, number = floor(far - run + 0.5), age = max(number + run, 0.0);
        float ago = laserOnset(age);
        float low = laserPast(f, past, 0.05, ago), high = laserPast(f, past, 0.80, ago);
        float thin = max(0.17, 6.2 * led.y), corner = smoothstep(0.55, 1.0, abs(off) / (0.5 * side));
        float edge = far - age, on = smoothstep(thin, 0.6 * thin, abs(edge));
        on += edge < 0.0 ? 0.22 * exp(3.0 * edge) : 0.0;
        float3 light = mix(f.second * (0.10 + low * low), f.first * (0.25 + 1.3 * high), corner);
        return light * on * smoothstep(0.0, 0.5, far);
    }
    if (clip == 2) {
        // A line for every beat that sets out at the bottom with the spectrum of its moment and takes it to
        // the top. Whatever is in front hides what is behind it. Two for each beat would flash in a small
        // window, where they are thick. Between two columns a line goes up or down as far as it has to, or
        // where it is steep it would fall apart into dots.
        float apart = max(6.5 * led.y, 0.105), run = fract(f.sway), next = min(a + 2.0 * led.x, 1.0);
        float tallest = -1.0;
        float3 light = 0.0;
        for (int k = 0; k < 10; k++) {
            float foot = (float(k) + run) * apart;
            if (foot > 1.0) break;
            float age = float(k) + run, ago = laserOnset(age);
            float v = laserRidge(u, laserPast(f, past, laserRidgeBand(a), ago), a);
            float w = laserRidge(u, laserPast(f, past, laserRidgeBand(next), ago), next);
            float tall = 0.46 * (1.0 - 0.5 * foot) * smoothstep(0.0, 0.6, age);
            float line = foot + tall * v, other = foot + tall * w;
            float off = max(max(min(line, other) - at.y, at.y - max(line, other)), 0.0);
            float on = smoothstep(1.3 * led.y, 0.5 * led.y, off) * step(tallest, at.y);
            // It goes up quickly and across a dark part, on every beat, so until then it has less light.
            on *= mix(0.5, 1.0, smoothstep(0.2, 1.0, age));
            light += mix(f.first, f.second, smoothstep(0.1, 0.85, foot)) * on * (1.25 - 0.75 * foot);
            // What is below a line is dark, but for a little light at its crest.
            if (at.y < line && at.y > tallest) light += f.second * 0.16 * exp(-9.0 * (line - at.y)) * v;
            tallest = max(tallest, line);
        }
        return light;
    }
    // A sun behind whoever plays, with the spectrum around it, and smaller ones beside it as far as the wall
    // goes.
    float2 q = float2(at.x * wide, (at.y - 0.40) * 2.0);
    if (abs(q.x) > 1.62 && led.y < 0.045) {
        q.x = abs(q.x) - 2.26;
        q.x -= 1.28 * max(round(q.x / 1.28), 0.0);
        q *= 2.4;
    }
    float r = length(q), turn = abs(atan2(q.x, q.y)) / 3.1415927;
    float spokes = 30.0, spoke = floor(turn * spokes), off = turn * spokes - spoke;
    float v = bandAt(heard, (spoke + 0.5) / spokes);
    float ray = step(0.62, r) * step(r, 0.66 + 0.55 * v) * step(0.25, off);
    float disc = step(r, 0.54);
    float3 light = f.first * disc * (0.35 + 0.35 * smoothstep(-0.5, 0.5, q.y));
    return light + f.second * ray * (0.95 - 0.35 * saturate(r - 0.6));
}

// The picture on the wall, one pixel for each LED.
fragment float4 laserWallFragment(FSQuadOut in [[stage_in]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant float* heard [[buffer(1)]],
                                  constant LaserFrame& f [[buffer(3)]],
                                  texture2d<float> past [[texture(1)]]) {
    float2 many = float2(f.ledsAcross, f.ledsUp), at = in.position.xy / many;
    float3 c = laserClip(u, f, heard, past, float2(at.x * 2.0 - 1.0, 1.0 - at.y),
                         f.stage / (0.5 * kLaserWallTall), 1.0 / many);
    // A Build closes it from above and from below.
    float left = 1.08 * (1.0 - f.closed), off = f.closed > 0.01 ? abs(at.y - 0.5) * 2.0 : 0.0;
    return float4(c * f.wall * smoothstep(0.0, 0.08, left - off) * u.p[kLaserWall] * f.light, 1.0);
}

// ---- The room

// Struts that go up and down between two pipes, and the pipes. `p` is from their middle and `tall` is half of
// the way from one to the other. In y how much light the pipe gets there from below.
static float2 laserSteel(float2 p, float tall, float thick, float pixel) {
    float beside = abs(p.y) - tall, pipe = abs(beside) - thick;
    float cell = 0.42, x = abs(fract(p.x / (2.0 * cell)) - 0.5) * 2.0 * cell;
    float away = abs((x / cell - 0.5) * 2.0 * tall - p.y);
    float strut = away * cell / length(float2(cell, 2.0 * tall)) - 0.55 * thick;
    float round = 0.5 - 0.5 * beside * sign(p.y) / thick;
    return float2(saturate(0.5 - min(pipe, max(strut, beside)) / pixel),
                  pipe < strut ? 0.15 + 0.85 * saturate(round) * saturate(round) : 0.35);
}

// The truss, from one wall to the other, and the lasers that hang from it. `behind` is what it covers, and
// most of the air is behind it as well.
static float3 laserTruss(constant VizUniforms& u, constant LaserFrame& f, constant LaserHead* heads,
                         float count, float3 behind, float3 air, float3 look, float3 eye, float pixel) {
    float3 c = behind;
    float2 front = eye.xy + look.xy * kLaserTruss - float2(0.0, kLaserTrussAt);
    if (front.y < -0.7 || front.y > 0.3) return c;
    float3 lit = 0.0;
    float box = 1.0;
    for (int i = 0; i < int(count); i++) {
        constant LaserHead& h = heads[i];
        if (h.isUpper < 0.5) continue;
        float d = length(front + float2(0.0, kLaserTrussAt) - h.place.xy);
        lit += h.color * (h.beamLight + h.sheetLight) * h.glow * 0.10 / (0.10 + d * d);
        // It hangs in a yoke.
        float2 q = eye.xy + look.xy * h.place.z - h.place.xy;
        box = min(box, sdRoundBox(q - float2(0.0, 0.03), float2(0.145, 0.095), 0.03));
        q.x = abs(q.x);
        box = min(box, sdBox(q - float2(0.170, 0.16), float2(0.010, 0.14)));
        box = min(box, sdBox(q - float2(0.0, 0.29), float2(0.180, 0.016)));
    }
    // Its back is farther away, so from below one sees it lower, and the struts between the two.
    float wide = pixel * kLaserTruss, back = kLaserTruss + 2.0 * kLaserTrussTall;
    float2 far = eye.xy + look.xy * back - float2(0.0, kLaserTrussAt);
    float low = (kLaserTrussAt - kLaserTrussTall - eye.y) * (kLaserTruss / back - 1.0);
    float2 under = front - float2(0.21, 0.5 * low - kLaserTrussTall);
    float3 dim = 0.35 * air;
    float2 steel = laserSteel(far, kLaserTrussTall, 0.026, wide);
    c = mix(c, lit * 0.10 * steel.y + 0.55 * air, steel.x);
    steel = laserSteel(under, -0.5 * low, 0.024, wide);
    c = mix(c, lit * 0.24 + dim, steel.x);
    steel = laserSteel(front, kLaserTrussTall, 0.030, wide);
    c = mix(c, lit * 0.60 * steel.y + dim, steel.x);
    return mix(c, 0.10 * air + 0.006 * lit, saturate(0.5 - box / (pixel * 7.9)));
}

// The stage from its edge to the wall, with the booth on it. `behind` is what it covers.
static float3 laserStage(constant VizUniforms& u, constant LaserFrame& f, constant float* heard,
                         constant LaserHead* heads, float count, texture2d<float> wave, texture2d<float> haze,
                         float3 behind, float3 air, float3 look, float3 eye, float pixel) {
    float3 c = behind;
    float3 line = mix(f.first, f.second, 0.5) * f.light * (0.3 + 0.7 * f.wall);
    // Its floor is as smooth as a mirror, nearly.
    if (look.y > 0.12) return c;
    float mirrored = 0.5 + look.x * 0.4 * f.lens * u.resolution.y / u.resolution.x;
    float3 above = haze.sample(laserSmooth, float2(mirrored, 0.42)).rgb;
    float away = look.y < 0.0 ? (kLaserStage - eye.y) / look.y : 100.0;
    if (away < kLaserWallAt && away > kLaserEdge) {
        // The fog is in front of it, less of it the closer it is, or it would end in a line.
        float deep = smoothstep(kLaserEdge - 0.4, kLaserWallAt, away);
        c = 0.14 * above * smoothstep(kLaserWallAt, kLaserWallAt - 1.6, away);
        c += mix(0.22, 1.0, deep * deep) * air;
    }
    // The front of it, with subwoofers underneath. They move, and that is all the light there is on them.
    float2 e = eye.xy + look.xy * kLaserEdge;
    if (e.y < kLaserStage) {
        float2 box = float2(fract(e.x / 1.1) - 0.5, (e.y - 0.45) / 1.1) * 1.1;
        float cone = length(box) - 0.36 - 0.02 * bandAt(heard, 0.03);
        c = 0.12 * above * (0.35 + 0.65 * exp(-pow(cone / 0.022, 2.0)) + 0.25 * smoothstep(0.0, -0.3, cone));
        // Its edge has a line of light. Between people that would be specks.
        float edge = (e.y - kLaserStage + 0.05) / max(0.018, pixel * kLaserEdge);
        c += line * 0.55 * exp(-edge * edge) * (1.0 - smoothstep(0.4, 0.8, u.p[kLaserCrowd]));
        c += 0.22 * air * smoothstep(0.5, 1.0, e.y);
    }
    // The lower lasers, each on a pole with a foot, and all of that once more in the floor.
    float2 foot = eye.xy + look.xy * 6.6;
    if (e.y > kLaserStage && foot.y < 2.5) {
        float up = abs(foot.y - kLaserStage) + kLaserStage, d = 1.0;
        for (int i = 0; i < int(count); i++) {
            if (heads[i].isUpper > 0.5) continue;
            float2 q = float2(foot.x, up) - heads[i].place.xy;
            d = min(d, sdRoundBox(q + float2(0.0, 0.03), float2(0.165, 0.10), 0.03));
            d = min(d, sdBox(q + float2(0.0, 0.68), float2(0.032, 0.56)));
            d = min(d, sdRoundBox(q + float2(0.0, 1.225), float2(0.21, 0.025), 0.015));
        }
        c = mix(c, c * (foot.y < kLaserStage ? 0.45 : 0.10), saturate(0.5 - d / (pixel * 6.6)));
    }
    // The booth.
    float2 b = eye.xy + look.xy * kLaserBooth;
    float wide = 1.35;
    if (abs(b.x) < wide + 0.1 && b.y < kLaserBoothTop + 0.05) {
        float2 q = b - float2(0.0, kLaserBoothTop - 0.85);
        float d = sdRoundBox(q, float2(wide, 0.85), 0.05), blur = pixel * kLaserBooth;
        float3 front = air * 0.25;
        // Its front is one more wall of LEDs, with what comes out of the speakers on it.
        float led = max(0.033, 3.2 * blur);
        float2 cell = (floor(q / led) + 0.5) * led;
        float v = sampleAt(wave, 0.5 + 0.40 * cell.x / wide) * (u.sensitivity > 1.0 ? 1.0 : u.sensitivity);
        float swing = abs(v) * 0.62 * (1.0 - pow(abs(cell.x) / wide, 4.0));
        float on = smoothstep(swing + led, swing, abs(cell.y - 0.30));
        on *= saturate(0.5 - sdRoundBox(q - cell, float2(0.33 * led), 0.12 * led) / blur);
        float3 lit = mix(f.second, f.first, saturate(abs(cell.y - 0.30) / 0.3)) * 0.55 * f.light * f.wall;
        if (sdBox(q, float2(wide - 0.13, 0.72)) < 0.0) front += lit * on * (1.0 - 0.8 * f.closed);
        // Its edge has a line of light.
        front += line * 0.5 * exp(-pow((d + 0.06) / max(0.016, blur), 2.0));
        c = mix(c, front, saturate(0.5 - d / blur));
    }
    return c;
}

fragment float4 laserRoomFragment(FSQuadOut in [[stage_in]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant float* heard [[buffer(1)]],
                                  constant LaserFrame& f [[buffer(3)]],
                                  constant LaserHead* heads [[buffer(4)]],
                                  constant float& count [[buffer(5)]],
                                  texture2d<float> wall [[texture(1)]],
                                  texture2d<float> haze [[texture(2)]],
                                  texture2d<float> wave [[texture(3)]]) {
    float3 look = laserLook(u, f, in.uv);
    float3 eye = float3(f.aside, f.height, 0.0);
    float4 air = haze.sample(laserSmooth, float2(in.uv.x, 1.0 - in.uv.y));
    air.rgb *= u.p[kLaserFog];
    float pixel = laserPixel(u, f);
    float3 c = 0.0;

    // The LEDs.
    float2 p = eye.xy + look.xy * kLaserWallAt;
    float2 at = float2(p.x / f.stage, (p.y - kLaserWallFoot) / kLaserWallTall);
    if (abs(at.x) < 1.0 && at.y > 0.0 && at.y < 1.0) {
        float2 many = float2(f.ledsAcross, f.ledsUp);
        float2 cell = float2(0.5 * at.x + 0.5, at.y) * many;
        float3 clip = wall.read(uint2(float2(cell.x, many.y - cell.y))).rgb;
        float led = kLaserWallTall / f.ledsUp, blur = pixel * kLaserWallAt / led;
        float lit = saturate(0.5 - sdRoundBox(fract(cell) - 0.5, float2(0.33), 0.16) / max(blur, 1e-3));
        c += (0.006 * (f.first + f.second) * f.light * u.p[kLaserWall] + clip) * lit;
        // Panels of 1 m with a thin gap.
        float gap = abs(fract(p.x) - 0.5);
        c *= 1.0 - 0.35 * smoothstep(0.5 - 1.2 * pixel * kLaserWallAt, 0.5, gap);
    }
    // The fog lies in front of it.
    c *= exp(-0.5 * air.a * u.p[kLaserFog]);

    c += air.rgb;

    c = laserTruss(u, f, heads, count, c, air.rgb, look, eye, pixel);
    c = laserStage(u, f, heard, heads, count, wave, haze, c, air.rgb, look, eye, pixel);
    return float4(c, 1.0);
}

// ---- The jets

struct LaserJetOut {
    float4 position [[position]];
    float2 place;                                // beside the nozzle and above it, in meters
    float2 own [[center_no_perspective]];        // its number, and how high it shoots
    float3 left [[center_no_perspective]];       // the light from either side, and that from the stage
    float3 right [[center_no_perspective]];
    float3 below [[center_no_perspective]];
};

// How long ago one of them went off, how high it is, and how wide so far above the nozzle.
static float laserJetTime(constant LaserFrame& f, float number) {
    return f.blast - 0.05 * fract(number * 0.618);
}
static float laserJetTop(float high, float t) {
    return high * (1.0 - exp(-4.2 * t)) + 0.35 * max(t - 0.9, 0.0);
}
static float laserJetWide(float y, float t) { return 0.060 + 0.15 * y + 0.22 * max(t - 0.9, 0.0); }

vertex LaserJetOut laserJetVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  constant LaserFrame& f [[buffer(3)]],
                                  constant LaserHead* heads [[buffer(4)]],
                                  constant float2& count [[buffer(5)]]) {
    LaserJetOut out;
    float side = 2.0 * float(iid) / (count.x - 1.0) - 1.0;
    // Upright, apart or across, another way each time. The two in the middle never cross: whoever plays is
    // behind them.
    int way = int(f.blastNumber + 0.5) % 3, fromMiddle = int(abs(side) * 0.5 * (count.x - 1.0));
    float lean = way == 1 ? 0.30 * side : way == 2 ? (fromMiddle & 1 ? -0.34 : 0.34) * sign(side) : 0.0;
    out.own = float2(float(iid), 5.6 * mix(0.80, 1.12, scatter(iid * 7u + uint(f.blastNumber + 0.5) + 3u)));
    // As narrow as it is, because there is a lot to look up in it.
    float t = max(laserJetTime(f, out.own.x), 0.0);
    float y = vid & 2 ? min(laserJetTop(out.own.y, t) + 1.4, 8.0) : 0.0;
    float2 q = float2(vid & 1 ? 2.3 : -2.3, 1.0) * float2(laserJetWide(y, t), y);
    out.place = q;
    q = rot2(q, -lean);
    float3 nozzle = float3(side * 0.82 * f.stage, kLaserStage, kLaserEdge + 0.2);
    out.position = laserProject(u, f, nozzle + float3(q, 0.0));
    // Of every laser on the stage, by how close it is.
    out.left = out.right = 0.0;
    for (int i = 0; i < int(count.y); i++) {
        constant LaserHead& h = heads[i];
        float apart = h.place.x - nozzle.x;
        float3 light = h.air * h.glow / (0.6 + apart * apart * (h.isUpper > 0.5 ? 0.6 : 0.25));
        out.left += light * smoothstep(0.7, -0.7, apart);
        out.right += light * smoothstep(-0.7, 0.7, apart);
    }
    out.below = 0.5 * (f.airFirst + f.airSecond) * f.light * (0.4 + 0.6 * f.haze);
    return out;
}

// Cold gas out of a nozzle: a white column that shoots up, gets wider in larger and larger puffs, and falls
// apart.
fragment float4 laserJetFragment(LaserJetOut in [[stage_in]],
                                 constant VizUniforms& u [[buffer(0)]],
                                 constant LaserFrame& f [[buffer(3)]],
                                 texture3d<float> fog [[texture(0)]],
                                 texture2d<float> haze [[texture(2)]]) {
    float2 p = in.place;
    float t = laserJetTime(f, in.own.x), high = in.own.y;
    float top = laserJetTop(high, t), wide = laserJetWide(p.y, t);
    // It is blown for so long, and then the column comes off its nozzle.
    float late = max(t - 0.9, 0.0), foot = 3.2 * (1.0 - exp(-1.1 * late));
    // Everything in it gets larger and slower the higher it is, so the puffs are as large as the column is
    // wide.
    float2 q = float2(p.x / wide, log2(0.35 + p.y));
    float3 at = float3(0.105 * q.x, 0.27 * q.y - 0.62 * t * exp(-0.6 * late), 0.31 * in.own.x + 0.07 * t);
    float big = fog.sample(laserAround, at).x, edge = 1.0 - abs(q.x + 0.5 * (big - 0.5)) + 1.35 * (big - 0.5);
    if (t < 0.0 || edge < -0.48) discard_fragment();
    float beside = fog.sample(laserAround, at + float3(0.045, 0.0, 0.0)).x;
    float small = fog.sample(laserAround, at * 2.3 + 0.35 * big).x;
    float fine = fog.sample(laserAround, at * 5.6 + 0.30 * small).x;
    float puffs = 1.35 * (big - 0.5) + 0.60 * (small - 0.5);
    float inside = edge + 0.60 * (small - 0.5) + 0.35 * (fine - 0.5);
    float height = saturate(p.y / high);
    float body = smoothstep(0.0, mix(0.22, 1.05, height), inside);
    body *= smoothstep(top + 0.35, top - 1.1, p.y - 1.4 * puffs) * smoothstep(7.9, 6.0, p.y);
    if (late > 0.0) body *= smoothstep(foot - 0.5, foot + 0.6, p.y + puffs);
    body = saturate(body * mix(0.98, 0.50, smoothstep(0.30, 1.0, height)) * exp(-1.35 * late)) * f.blastLight;
    // Lit from both sides by the lasers next to it and from below by the stage. The creases stay dark.
    float faces = clamp(0.9 * q.x + 7.0 * (big - beside), -1.0, 1.0);
    float3 light = in.left * (0.5 - 0.5 * faces) + in.right * (0.5 + 0.5 * faces);
    light = mix(light, float3(dot(light, float3(0.2126, 0.7152, 0.0722))), 0.25);
    float3 white = mix(in.below, float3(dot(in.below, float3(0.3333))), 0.55);
    light += white * (0.30 + 1.6 * exp(-1.1 * p.y) + 0.35 * saturate(inside));
    // Not all of it white next to a strong laser, and large as it is, that would be a flash.
    light /= 1.0 + 0.6 * dot(light, float3(0.2126, 0.7152, 0.0722));
    light *= 0.35 + 1.15 * smoothstep(0.30, 0.72, 0.6 * small + 0.4 * big + 0.12 * saturate(inside));
    float3 air = haze.sample(laserSmooth, in.position.xy / u.resolution).rgb * u.p[kLaserFog];
    return float4((0.55 * light + 0.35 * air) * body, body);
}

// ---- The crowd

// What a row of people looks like. The one with a number below 0 is the DJ.
struct LaserRow {
    float away;       // from the camera
    float apart;      // between two people
    float people;
    float number;
};

// How somebody stands there, in meters from between the feet.
struct LaserStand {
    float3 place;     // in the room
    float tall;
    float2 head;
    float shoulders;
    float hair;       // which of those in laserHead
    float kind;       // what they do with their hands: 0 a fist, 1 waves, 2 films, 3 points, 4 claps
    float2 up;        // how far each arm is up
    float4 left;      // the elbow and the hand
    float4 right;
    float rides;      // on somebody's shoulders
    float number;     // of their own
};

struct LaserPersonOut {
    float4 position [[position]];
    float2 place;
    float4 left [[center_no_perspective]];
    float4 right [[center_no_perspective]];
    float4 head [[center_no_perspective]];       // where it is, the hair and the shoulders
    float4 hands [[center_no_perspective]];      // what they do, whether they ride, how far each arm is up
    float4 seen [[center_no_perspective]];       // meters per pixel, how soft, how far away, and the number
};

// Between two whole numbers, for each its own, and it changes slowly. It is the same again after 256, which
// is where a sixteenth of `sway` begins anew.
static float laserMood(uint who, float time) {
    float i = floor(time), t = smoothstep(0.0, 1.0, time - i);
    return mix(scatter(who * 131u + uint(int(i) & 255)), scatter(who * 131u + uint(int(i + 1.0) & 255)), t);
}

static LaserStand laserStand(constant VizUniforms& u, constant LaserFrame& f, constant LaserRow& row,
                             uint iid) {
    LaserStand s;
    bool plays = row.number < 0.0;
    int n = int(iid) - int(row.people) / 2;
    uint who = uint(int(row.number) * 977 + n + 5000);
    float r0 = scatter(who * 9u + 1u), r1 = scatter(who * 9u + 2u), r2 = scatter(who * 9u + 3u);
    float r3 = scatter(who * 9u + 4u), r4 = scatter(who * 9u + 5u), r5 = scatter(who * 9u + 6u);
    s.number = float(who & 1023u);
    float x = (float(n) + 0.5 * fmod(abs(row.number), 2.0) + 0.55 * (r0 - 0.5)) * row.apart;
    float z = row.away * (1.0 + 0.10 * (r1 - 0.5));
    // Two or three are up on somebody's shoulders, not in front of whoever plays.
    bool isUp = scatter(who * 9u + 8u + uint(f.riders) * 7919u) < 0.035 && abs(x) > 0.8;
    isUp = isUp && !plays && row.number > 1.5 && row.number < 5.5;
    s.rides = isUp ? f.riding : 0.0;
    s.tall = plays ? 1.10 : mix(0.90, 1.06, r2);
    // Whoever isn't there stands below the picture.
    float here = plays ? 1.0 : smoothstep(0.0, 0.08, 1.20 * u.p[kLaserCrowd] - scatter(who * 9u + 7u));

    // Everybody has a beat of their own: a little late, a little more or less of it, and now and then none.
    float late = 0.085 * r3, age = f.beatAge - late;
    float dip = age > 0.0 ? exp(-6.5 * age) * (1.0 - exp(-45.0 * age)) * 1.25 : 0.0;
    float into = plays ? 0.9 : smoothstep(0.12, 0.6, laserMood(who, f.sway / 16.0 + r4)) * (0.45 + 0.75 * r5);
    float move = f.groove * into;
    // Everybody is down again before the next Pulse can come, and that is 0.34 s at the least.
    float phase = saturate((f.beatAge - 0.5 * late) / 0.29);
    float jumps = plays ? 0.0 : step(r5, f.jump) * f.jump * (1.0 - s.rides);
    float swing = sin((f.sway * 0.5 + r3) * 3.1415927 * (r4 > 0.6 ? 1.0 : 0.5));
    x += 0.035 * swing * into * (0.3 + 0.7 * f.groove);
    float lift = -0.055 * dip * move + 0.13 * 4.0 * phase * (1.0 - phase) * jumps;

    s.head = float2(0.012 * swing * into, 1.625 - 0.022 * dip * move);
    s.shoulders = mix(0.165, 0.205, r1);
    float r6 = scatter(who * 9u + 9u);
    s.hair = plays ? 7.0 : r6 < 0.27 ? 0.0 : r6 < 0.39 ? 1.0 : r6 < 0.60 ? 2.0 : r6 < 0.69 ? 3.0
           : r6 < 0.80 ? 4.0 : r6 < 0.92 ? 5.0 : r6 < 0.98 ? 6.0 : 8.0;
    // From nearby, whoever has no hair looks as if somebody had forgotten it.
    if (s.hair == 8.0 && row.number > 5.5) s.hair = 0.0;

    // In front of the lens an arm covers the show, so there are fewer.
    float wants = f.hype + 0.34 * (laserMood(who + 77u, f.sway / 16.0 + r2) - 0.5) + 0.6 * s.rides;
    float raised = plays ? 0.0 : saturate((wants - r4 * mix(1.6, 1.05, smoothstep(1.6, 3.2, z))) * 7.0);
    s.kind = r3 < 0.30 ? 0.0 : r3 < 0.56 ? 1.0 : r3 < 0.67 ? 2.0 : r3 < 0.84 ? 3.0 : 4.0;
    bool both = r0 > 0.55 || s.kind == 4.0;
    // Whoever rides has the second one up as well.
    float other = both ? raised : raised * s.rides;
    s.up = r1 > 0.5 ? float2(raised, other) : float2(other, raised);
    if (s.kind == 2.0) s.up = float2(0.0, raised);
    float4 arms[2];
    for (int k = 0; k < 2; k++) {
        float side = k == 0 ? -1.0 : 1.0;
        float2 shoulder = float2(side * s.shoulders, 1.375);
        float a = mix(0.10, 0.70, r2) + 0.08 * swing * side, bend = mix(0.05, 0.60, r5);
        float length_ = mix(0.72, 1.0, r0);
        float pump = dip * move * (s.kind == 0.0 || s.kind == 3.0 ? 0.75 : s.kind == 1.0 ? 0.0 : 0.15);
        a += pump * 0.5;
        float2 elbow = shoulder + 0.28 * length_ * float2(side * sin(a), cos(a));
        float fore = a - bend - 0.6 * pump + (s.kind == 1.0 ? 0.28 * swing * side : 0.0);
        if (s.kind == 4.0) fore = -0.35 - 0.35 * dip * f.groove;
        if (s.kind == 2.0) fore = -0.25;
        float2 hand = elbow + 0.25 * mix(length_, 1.0, 0.5) * float2(side * sin(fore), cos(fore));
        // Down it hangs beside the body.
        float t = smoothstep(0.0, 1.0, s.up[k]);
        float2 lowElbow = shoulder + float2(side * 0.07, -0.27);
        float2 lowHand = shoulder + float2(side * 0.02, -0.50);
        if (plays) {
            // The hands are on the decks, and one of them goes up when it gets loud.
            lowElbow = shoulder + float2(side * 0.13, -0.24);
            lowHand = shoulder + float2(side * 0.24, -0.36);
            t = k == 1 ? smoothstep(0.55, 0.9, f.hype) : 0.0;
            elbow = shoulder + 0.27 * float2(0.62, 0.78);
            hand = elbow + 0.25 * float2(0.1 + 0.25 * swing, 0.97);
        }
        arms[k] = float4(mix(lowElbow, elbow, t), mix(lowHand, hand, t));
    }
    s.left = arms[0];
    s.right = arms[1];
    s.place = float3(x, (plays ? 1.72 : 0.62 * s.rides - 2.0 * (1.0 - here)) + lift * s.tall, z);
    if (plays) s.place.xz = float2(0.0, 7.9);
    return s;
}

struct LaserCoreOut {
    float4 position [[position]];
    float away [[center_no_perspective]];
};

// What is certainly inside of somebody: a box for the back and one for the head.
vertex LaserCoreOut laserCoreVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant LaserFrame& f [[buffer(3)]],
                                    constant LaserRow& row [[buffer(4)]]) {
    LaserStand s = laserStand(u, f, row, iid);
    // Two triangles each.
    const float2 corners[6] = {float2(-1.0, 0.0), float2(1.0, 0.0), float2(1.0, 1.0),
                               float2(-1.0, 0.0), float2(1.0, 1.0), float2(-1.0, 1.0)};
    float2 side = corners[vid % 6u];
    float2 q = vid < 6u ? float2(side.x * (s.shoulders - 0.055), mix(0.40, 1.345, side.y))
                        : s.head + float2(side.x * 0.040, mix(-0.035, 0.056, side.y));
    LaserCoreOut out;
    // A little nearer than the rest of them, which then isn't drawn here.
    float3 p = s.place + float3(q * s.tall, 0.0);
    out.position = laserProject(u, f, p);
    out.position.z *= 1.0005;
    out.away = p.z;
    return out;
}

// Somebody's back: next to nothing, and the farther away, the more of the air is in front of it.
static float3 laserBack(float3 air, float away) { return air * mix(0.05, 0.50, smoothstep(1.6, 6.0, away)); }

fragment float4 laserCoreFragment(LaserCoreOut in [[stage_in]],
                                  constant VizUniforms& u [[buffer(0)]],
                                  texture2d<float> haze [[texture(2)]]) {
    float3 air = haze.sample(laserSmooth, in.position.xy / u.resolution).rgb * u.p[kLaserFog];
    return float4(laserBack(air, in.away), 1.0);
}

// A corner of the rectangle that somebody is drawn in.
static LaserPersonOut laserCorner(constant VizUniforms& u, constant LaserFrame& f, constant LaserRow& row,
                                  uint iid, float2 corner) {
    LaserStand s = laserStand(u, f, row, iid);
    LaserPersonOut out;
    bool plays = row.number < 0.0;
    // A hand with a phone in it takes 0.17 m to every side.
    float top = max(1.84, max(s.left.w, s.right.w) + 0.20);
    float hands = max(-s.left.z, s.right.z) + 0.17, elbows = max(-s.left.x, s.right.x) + 0.09;
    float reach = max(s.shoulders + 0.13, max(hands, elbows));
    // Down to the lower edge of the picture, or to that of the booth, which covers the rest of whoever plays.
    float edge = plays ? f.height + (kLaserBoothTop - f.height) * s.place.z / kLaserBooth
                       : f.height - (1.0 + f.horizon) / f.lens * s.place.z - 0.02;
    float foot = min((edge - s.place.y) / s.tall, top);
    float2 q = float2(corner.x * reach, mix(foot, top, 0.5 + 0.5 * corner.y));
    out.place = q;
    out.position = laserProject(u, f, s.place + float3(q * s.tall, 0.0));
    out.left = s.left;
    out.right = s.right;
    out.head = float4(s.head, s.hair, s.shoulders);
    out.hands = float4(s.kind, s.rides, s.up);
    if (plays) out.hands = float4(1.0, 0.0, 1.0, 1.0);
    float z = s.place.z, pixel = laserPixel(u, f) * z / s.tall;
    // Whoever stands right in front of the lens isn't sharp.
    out.seen = float4(pixel, max(1.0, 0.006 / (pixel * z * z)), z, s.number);
    return out;
}

vertex LaserPersonOut laserPersonVertex(uint vid [[vertex_id]], uint iid [[instance_id]],
                                        constant VizUniforms& u [[buffer(0)]],
                                        constant LaserFrame& f [[buffer(3)]],
                                        constant LaserRow& row [[buffer(4)]]) {
    return laserCorner(u, f, row, iid, float2(vid & 1 ? 1.0 : -1.0, vid & 2 ? 1.0 : -1.0));
}

// Whoever is cut off by the edge of the picture gets new corners, and there these aren't quite whole any
// more.
static LaserPersonOut laserWhole(LaserPersonOut in) {
    in.head.z = rint(in.head.z);
    in.hands.x = rint(in.hands.x);
    in.seen.w = rint(in.seen.w);
    return in;
}

static float laserLimb(float2 p, float2 a, float2 b, float ra, float rb) {
    float2 pa = p - a, ba = b - a;
    float h = saturate(dot(pa, ba) / max(dot(ba, ba), 1e-6));
    return length(pa - ba * h) - mix(ra, rb, h);
}

static float laserBlend(float a, float b, float k) {
    float h = max(k - abs(a - b), 0.0) / k;
    return min(a, b) - h * h * k * 0.25;
}

static float laserFinger(float2 q, float2 from, float way, float bend, float far) {
    float2 joint = from + 0.52 * far * float2(sin(way), cos(way));
    float2 tip = joint + 0.48 * far * float2(sin(way + bend), cos(way + bend));
    return min(laserLimb(q, from, joint, 0.0116, 0.0102), laserLimb(q, joint, tip, 0.0102, 0.0080));
}

// A hand seen from behind. `q` is from the wrist, up is where the arm points and the thumb is on the right.
// No two are the same: more or less open, with the fingers together or apart.
static float laserHand(float2 q, float kind, float own) {
    float r1 = fract(own * 7.31), r2 = fract(own * 17.93), r3 = fract(own * 31.17);
    // Nothing is farther than 0.10 from here.
    float far = length(q - float2(0.0, 0.085));
    if (far > 0.15) return far - 0.10;
    float d = laserLimb(q, float2(0.0, 0.020), float2(0.0, 0.055), 0.028, 0.038);
    if (kind != 1.0 && kind != 4.0) {
        // A fist, with its knuckles and the thumb around it.
        d = laserBlend(d, sdRoundBox(q - float2(0.0, 0.058), float2(0.041, 0.034), 0.017), 0.015);
        d -= 0.0022 * cos((q.x + 0.031) * 304.0) * smoothstep(0.075, 0.090, q.y);
        d = laserBlend(d, laserLimb(q, float2(0.030, 0.028), float2(0.040, 0.062), 0.013, 0.011), 0.006);
        if (kind != 3.0) return d;
        float up = laserFinger(q, float2(0.027, 0.080), 0.06 + 0.1 * r1, -0.05, 0.074);
        // Some of them with the little one as well.
        if (r2 > 0.6) up = min(up, laserFinger(q, float2(-0.029, 0.076), -0.12, 0.0, 0.060));
        return laserBlend(d, up, 0.010);
    }
    // How far it is closed, which from behind makes the fingers shorter, and how far apart they are.
    float closed = kind == 4.0 ? 0.25 * r1 : 0.95 * smoothstep(0.30, 1.0, r1);
    float apart = (kind == 4.0 ? 0.35 : mix(0.45, 1.20, r2)) * (1.0 - 0.6 * closed);
    float lean = 0.16 * (r3 - 0.5), size = 1.0 - 0.60 * closed, bend = -0.10 - 0.25 * r1;
    float one = laserFinger(q, float2(0.0280, 0.074), lean + (0.17 + 0.09 * (r2 - 0.5)) * apart, bend,
                            0.070 * size);
    float two = laserFinger(q, float2(0.0095, 0.081), lean + 0.05 * apart, 0.4 * bend, 0.080 * size);
    float three = laserFinger(q, float2(-0.0095, 0.078), lean - (0.09 + 0.08 * r3) * apart, -0.4 * bend,
                              0.074 * mix(size, 1.0, 0.3 * r2));
    float four = laserFinger(q, float2(-0.0275, 0.067), lean - (0.30 + 0.10 * r1) * apart, -0.9 * bend,
                             0.057 * size);
    float2 joint = float2(0.050 - 0.006 * closed, 0.052);
    float2 tip = joint + float2(0.012 * (1.0 - 2.0 * closed), 0.031);
    float thumb = min(laserLimb(q, float2(0.024, 0.024), joint, 0.0155, 0.0120),
                      laserLimb(q, joint, tip, 0.0115, 0.0088));
    return laserBlend(d, min(min(min(one, two), min(three, four)), thumb), 0.012);
}

// A skull that gets narrower toward the neck, seen from behind, and what is on it. `h` is from its middle.
static float2 laserHead(float2 h, float hair, float side) {
    float skin = laserBlend(length(h - float2(0.0, 0.022)) - 0.079,
                            laserLimb(h, float2(0.0, -0.01), float2(0.0, -0.08), 0.066, 0.050), 0.03);
    float ears = length(float2(abs(h.x) - 0.080, (h.y + 0.004) * 0.6)) - 0.013, d = 1.0;
    if (hair == 0.0) {  // short, down to the neck
        d = max(length((h - float2(0.0, 0.032)) * float2(0.97, 0.95)) - 0.087, -0.052 - h.y);
    } else if (hair == 1.0) {  // a bun
        d = min(length(h - float2(0.0, 0.026)) - 0.085, length(h - float2(0.0, 0.128)) - 0.036);
    } else if (hair == 2.0) {  // long
        d = laserLimb(h, float2(0.0, 0.026), float2(0.0, -0.17), 0.093, 0.082);
    } else if (hair == 3.0) {  // a cap, whose peak looks to one side
        float2 k = abs(h - float2(0.0, 0.020)) / float2(0.090, 0.112);
        d = max((pow(pow(k.x, 2.6) + pow(k.y, 2.6), 1.0 / 2.6) - 1.0) * 0.090, 0.006 - h.y);
        float brim = laserLimb(h, float2(0.060 * side, 0.026), float2(0.146 * side, 0.004), 0.018, 0.007);
        d = laserBlend(d, brim, 0.012);
    } else if (hair == 4.0) {  // curls
        d = length((h - float2(0.0, 0.036)) * float2(0.92, 1.0)) - 0.112;
    } else if (hair == 5.0) {  // a tail
        d = min(length(h - float2(0.0, 0.028)) - 0.085,
                laserLimb(h, float2(0.0, 0.045), float2(0.034 * side, -0.18), 0.036, 0.012));
    } else if (hair == 6.0) {  // a hat with a brim all around
        float crown = sdRoundBox(h - float2(0.0, 0.066), float2(0.087 - 0.24 * (h.y - 0.04), 0.052), 0.036);
        float2 b = float2(abs(h.x), h.y);
        d = laserBlend(crown, laserLimb(b, float2(0.070, 0.036), float2(0.120, -0.002), 0.016, 0.009), 0.030);
    } else if (hair == 7.0) {  // headphones, over short hair
        d = max(length((h - float2(0.0, 0.032)) * float2(0.97, 0.95)) - 0.087, -0.052 - h.y);
        d = min(d, max(abs(length((h - float2(0.0, 0.012)) * float2(1.0, 0.92)) - 0.100) - 0.008, -h.y));
        d = min(d, sdRoundBox(float2(abs(h.x) - 0.092, h.y + 0.006), float2(0.018, 0.034), 0.012));
    }
    bool covers = hair == 2.0 || hair == 4.0 || hair == 6.0 || hair == 7.0;
    return float2(covers ? skin : min(skin, ears), d);
}

// One arm from the shoulder to the hand, or far away if it is: skin, and the sleeve. Most of a person's
// rectangle is nowhere near.
static float2 laserArm(float2 p, float2 shoulder, float4 arm, float kind, float up, float side,
                       float number) {
    float2 low = min(min(shoulder, arm.xy), arm.zw), high = max(max(shoulder, arm.xy), arm.zw);
    float margin = up > 0.3 ? 0.21 : 0.10;
    if (any(p < low - margin) || any(p > high + margin)) return 1.0;
    float2 ahead = normalize(arm.zw - arm.xy), q = p - arm.zw;
    float along = dot(q, ahead), length_ = distance(arm.xy, arm.zw);
    // A forearm is thickest just after the elbow.
    float swell = saturate(1.0 + along / length_);
    float upper = laserLimb(p, shoulder, arm.xy, 0.052, 0.041);
    float fore = laserLimb(p, arm.xy, arm.zw, 0.038, 0.024);
    fore -= 0.048 * swell * (1.0 - swell) * (1.0 - swell);
    float limb = laserBlend(upper, fore, 0.02), skin = limb;
    if (up > 0.3) {
        // It opens while the arm goes up. With no size at all it would be everywhere.
        float size = max(smoothstep(0.3, 0.6, up), 0.05);
        float2 h = float2(dot(q, float2(ahead.y, -ahead.x)) * -side, along) / size;
        skin = laserBlend(skin, laserHand(h, kind, fract(number * 0.5698 + 0.37 * side)) * size, 0.016);
    }
    // None, short or long.
    float own = fract(number * 0.7548777), cloth = 1.0;
    if (own > 0.68) {
        cloth = max(limb - 0.013, along + 0.035);
    } else if (own > 0.16) {
        cloth = max(upper - 0.014, dot(p - shoulder, normalize(arm.xy - shoulder)) - 0.17);
    }
    return float2(skin, cloth);
}

// How far a place is from the three parts of a person, less than 0 inside: skin, cloth, and hair or a hat.
static float3 laserParts(float2 p, LaserPersonOut in) {
    float wide = in.head.w, own = fract(in.seen.w * 0.7548777);
    float side = fract(in.seen.w * 0.5) > 0.25 ? 1.0 : -1.0;
    float3 d = 1.0;
    float2 h = p - in.head.xy, q = float2(abs(p.x), p.y);
    if (abs(h.x) < 0.20 && h.y > -0.30) d.xz = laserHead(h, in.head.z, side);
    if (p.y < 1.66 && q.x < wide + 0.16) {
        float body = laserLimb(p, in.head.xy + float2(0.0, -0.05), float2(0.0, 1.42), 0.047, 0.056);
        body = laserBlend(body, laserLimb(q, float2(0.0, 1.430), float2(wide, 1.360), 0.045, 0.056), 0.07);
        float narrower = 0.10 * saturate(1.30 - p.y);
        float chest = sdRoundBox(p - float2(0.0, 0.70), float2(wide + 0.035 - narrower, 0.68), 0.09);
        d.y = laserBlend(body, chest, 0.05);
        // Whoever has long sleeves has a hood down the back.
        float hood = laserLimb(q, float2(0.0, 1.462), float2(0.058, 1.450), 0.052, 0.046);
        if (own > 0.68) d.y = laserBlend(d.y, hood, 0.025);
        // Whoever rides sits on these shoulders.
        if (in.hands.y > 0.01) {
            d.y = laserBlend(d.y, laserLimb(q, float2(0.0, 0.83), float2(0.20, 0.755), 0.05, 0.06), 0.05);
        }
    }
    float2 left = laserArm(p, float2(-wide, 1.365), in.left, in.hands.x, in.hands.z, -1.0, in.seen.w);
    float2 right = laserArm(p, float2(wide, 1.365), in.right, in.hands.x, in.hands.w, 1.0, in.seen.w);
    d.x = min(d.x, min(left.x, right.x));
    d.y = laserBlend(d.y, min(left.y, right.y), 0.025);
    return d;
}

static float laserOutline(float3 part) {
    return laserBlend(laserBlend(part.x, part.y, 0.018), part.z, 0.008);
}

// How much light each part throws back where one sees it. Without that all of them are bare and made of one
// piece.
static float laserCloth(float2 p, float3 part, LaserPersonOut in) {
    float2 h = p - in.head.xy;
    float own = fract(in.seen.w * 0.7548777), dark = fract(in.seen.w * 0.3819660);
    if (part.z < min(part.x, part.y) + 0.004) {
        if (in.head.z == 3.0 || in.head.z == 6.0) return 0.25 + 0.6 * dark;
        // Hair is dark, and where it shines one sees that it is hair.
        float strand = vnoise(float2(h.x * (260.0 - 500.0 * abs(h.x)), h.y * 34.0) + in.seen.w);
        return (0.16 + 0.30 * dark) * (0.35 + 1.3 * strand * strand);
    }
    // Skin, also at the neck.
    if (part.x < part.y || own <= 0.68 && p.y > 1.445) return 0.85;
    return (0.22 + 0.75 * dark * dark) * (0.70 + 0.6 * vnoise(p * float2(23.0, 11.0) + in.seen.w));
}

// The phone that somebody holds up, and where on its screen a place is.
static float laserPhone(float2 p, LaserPersonOut in, thread float2& screen) {
    float2 way = normalize(in.right.zw - in.right.xy);
    float size = smoothstep(0.3, 0.6, in.hands.w);
    float2 q = rot2(p - in.right.zw - way * 0.075, 0.09 - 0.05 * fract(in.seen.w * 0.29)) / size;
    screen = q / float2(0.069, 0.033);
    return sdRoundBox(q, float2(0.076, 0.039), 0.009) * size;
}

// What it films: the stage as it is at this moment, with the haze, the wall and the lasers. `at` is on its
// screen, -1 to 1 both ways, and everybody holds it a little differently.
static float3 laserFilm(constant VizUniforms& u, constant LaserFrame& f, constant LaserHead* heads,
                        float count, texture2d<float> wall, texture2d<float> haze, float2 at, float own) {
    float2 look = float2(at.x * 0.98, at.y * 0.47) * mix(0.75, 1.05, own);
    look += float2(0.5 * (fract(own * 7.0) - 0.5), 0.27);
    float2 q = look * f.lens + float2(0.0, f.horizon);
    float2 uv = 0.5 + 0.5 * float2(q.x * u.resolution.y / u.resolution.x, -q.y);
    float3 c = 1.3 * haze.sample(laserSmooth, uv).rgb;
    float2 eye = float2(f.aside, f.height), led = eye + look * kLaserWallAt - float2(0.0, kLaserWallFoot);
    led = float2(0.5 + 0.5 * led.x / f.stage, 1.0 - led.y / kLaserWallTall);
    if (all(led > 0.0) && all(led < 1.0)) {
        led *= float2(f.ledsAcross, f.ledsUp) / float2(wall.get_width(), wall.get_height());
        c += 0.9 * wall.sample(laserSmooth, led).rgb;
    }
    for (int i = 0; i < int(count); i++) {
        constant LaserHead& h = heads[i];
        float2 from = (h.place.xy - eye) / h.place.z, d = look - from;
        float3 end = h.place + 2.0 * h.aim;
        float2 way = (end.xy - eye) / end.z - from;
        float turn = atan2(way.x * d.y - way.y * d.x, dot(way, d)) / (h.spread + 0.04), far = length(d);
        float fan = smoothstep(1.15, 0.95, abs(turn)) * (0.4 + 0.6 * cos(turn * 3.1415927 * (h.beams - 1.0)));
        c += h.color * h.beamLight * (0.0035 / (far * far + 0.002) + 0.55 * max(fan, 0.0) * exp(-2.6 * far));
    }
    return c;
}

fragment float4 laserPersonFragment(LaserPersonOut in [[stage_in]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant float* heard [[buffer(1)]],
                                    constant LaserFrame& f [[buffer(3)]],
                                    constant LaserHead* heads [[buffer(4)]],
                                    constant float& count [[buffer(5)]],
                                    texture2d<float> wall [[texture(1)]],
                                    texture2d<float> haze [[texture(2)]]) {
    in = laserWhole(in);
    float2 p = in.place, screen = 10.0;
    float soft = in.seen.x * in.seen.y;
    float3 part = laserParts(p, in);
    float outline = laserOutline(part), d = outline;
    // Hair and cloth aren't cut with a knife, and skin is smooth.
    if (abs(d) < 0.02) {
        bool isHair = in.head.z != 3.0 && in.head.z < 6.0;
        float hair = saturate(0.5 + (min(part.x, part.y) - part.z) / 0.012);
        float rough = mix(0.003, isHair ? 0.012 : 0.0, hair);
        rough *= saturate(0.5 + (part.x - min(part.y, part.z)) / 0.008);
        d += rough * (vnoise(p * 46.0 + in.seen.w) - 0.5);
    }
    if (in.hands.x == 2.0 && in.hands.w > 0.3) d = min(d, laserPhone(p, in, screen));
    float cover = saturate(0.5 - d / soft);
    if (cover <= 0.0) discard_fragment();

    float2 uv = in.position.xy / u.resolution;
    float3 c = laserBack(haze.sample(laserSmooth, uv).rgb * u.p[kLaserFog], in.seen.z);
    // A thin line of light, also on the ones in front, who are large: with more of it they were dolls.
    float thin = min(0.0024 * in.seen.z, 0.010) + in.seen.x;
    if (outline > -2.0 * thin) {
        // The stage lights their upper edges. How steep the outline is upward comes from a second look at it,
        // because the GPU's own derivatives are the same for 2 x 2 pixels and gave the fingers teeth.
        float rise = laserOutline(laserParts(p + float2(0.0, in.seen.x), in)) - outline;
        float up = saturate(0.22 + 0.78 * rise / in.seen.x);
        float3 stage = haze.sample(laserSmooth, float2(uv.x, 0.42)).rgb;
        // Not as much as there is, or nobody would be seen in a quiet part.
        stage *= 0.85 / sqrt(max3(stage.r, stage.g, stage.b) + 1e-3);
        stage *= mix(0.55, 1.0, smoothstep(1.7, 3.2, in.seen.z));
        c += stage * laserCloth(p, part, in) * up * up * exp(-pow(outline / thin, 2.0));
    }
    if (max(abs(screen.x), abs(screen.y)) < 1.1) {
        float glass = saturate(0.5 - (max(abs(screen.x) - 1.0, abs(screen.y) - 1.0)) * 0.033 / soft);
        float3 film = laserFilm(u, f, heads, count, wall, haze, screen, fract(in.seen.w * 0.4142));
        c = mix(c, 0.75 * film + 0.006, glass);
    }
    // Some wear a ribbon of light, and each has a place in the spectrum.
    float own = fract(in.seen.w * 0.618);
    if (own < 0.45 && in.seen.z < 7.0) {
        float4 arm = own < 0.22 ? in.left : in.right;
        float2 way = normalize(arm.zw - arm.xy), q = p - (arm.zw - 0.035 * way);
        q = float2(dot(q, float2(way.y, -way.x)), dot(q, way));
        float band = sdRoundBox(q, float2(0.028, 0.010), 0.004);
        float lit = saturate(0.5 - band / soft) * step(0.3, own < 0.22 ? in.hands.z : in.hands.w);
        float3 color = own * 900.0 - floor(own * 900.0) > 0.5 ? f.first : f.second;
        c = mix(c, color * f.light * (0.10 + 1.5 * pow(bandAt(heard, 0.1 + own * 1.8), 2.0)), lit);
    }
    return float4(c * cover, cover);
}
