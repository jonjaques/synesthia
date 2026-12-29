// The room of Holidays. Nothing in it moves, so it is painted once, and slowly: rays go through it, every
// pixel is the average of several, and what comes out isn't how the room looks but what it does with each
// light in it. Holidays.metal turns those lights up and down.
//
// The room is a distance field. `roomNear` says how far the nearest thing is and which one, so a ray can go
// that far without looking.

#include "Hearth.h"

// Mirrored by HearthRoom.Order in HearthRoom.swift.
struct RoomOrder {
    HearthView view;
    float2 canvas;     // in pixels
    uint2 corner;      // of the tile
    float decorations;
    float before;      // how many rays each pixel has had
    float rays;        // and how many it gets now
};

enum RoomThing : int {
    kRoomWall, kRoomFloor, kRoomStone, kRoomSlab, kRoomBrick, kRoomBeam, kRoomIron, kRoomStocking, kRoomCandle,
    kRoomNeedle, kRoomHeart, kRoomBulb, kRoomCord, kRoomBall, kRoomGift, kRoomWood, kRoomFrame, kRoomPane,
    kRoomLittleTree, kRoomBark
};

// ---- What is made of stone

struct RoomStone {
    float edge;    // how far it is to the joint, in meters
    float which;   // 0...1, another for each stone
};

// Rows of stones, each of another height and width. The lines are bent where they are counted, so there is
// always a joint to the left and to the right of a place, and nobody has to look for it.
static RoomStone roomCourses(float2 p) {
    float3 q = float3(p * 7.0, 3.7);
    p += 0.030 * (float2(hearthNoise(q), hearthNoise(q + 19.3)) - 0.5) + 0.006 * (hearthNoise(q * 5.0) - 0.5);
    float up = p.y / 0.128 + 0.24 * sin(p.y * 9.0 + 0.6) + 0.35;
    float row = floor(up);
    float steepUp = 7.8 + 2.16 * cos(p.y * 9.0 + 0.6);
    float shift = scatter(uint(int(row) + 100)) * 6.28;
    float along = p.x / 0.235 + shift + 0.17 * sin(p.x * 11.0 + row * 2.1);
    float column = floor(along);
    float steepAlong = 4.26 + 1.87 * cos(p.x * 11.0 + row * 2.1);
    float2 f = float2(along - column, up - row);
    float2 edge = min(f, 1.0 - f) / float2(steepAlong, steepUp);
    // Round corners.
    float2 in = max(0.022 - edge, 0.0);
    RoomStone stone;
    stone.edge = min(0.022 - length(in), min(edge.x, edge.y));
    stone.which = scatter(int2(int(column) + 50, int(row) + 50));
    return stone;
}

static RoomStone roomStones(float3 p) {
    // The sides of the chimney show the same rows.
    float2 on = p.z > -0.004 ? p.xy : float2(p.z * 1.02 + 3.1 * sign(p.x), p.y);
    RoomStone stone = roomCourses(on);
    float2 q = p.xy - float2(0.0, kHearthArchFoot);
    float r = length(q), a = atan2(q.x, q.y);
    float outer = kHearthArch + 0.155;
    float side = max(fabs(a) - 0.655, r - outer);
    if (side < 0.0 && r > kHearthArch - 0.02 && p.y > 0.4) {
        // The nine that carry the opening.
        const float each = 1.31 / 9.0;
        float turn = a / each + 0.5;
        float cell = floor(turn);
        float f = turn - cell;
        float2 edge = float2(min(f, 1.0 - f) * each * r, min(outer - r, r - kHearthArch + 0.012));
        float2 in = max(0.018 - edge, 0.0);
        stone.edge = min(0.018 - length(in), min(edge.x, edge.y));
        stone.which = scatter(uint(int(cell) + 900));
    } else {
        stone.edge = min(stone.edge, side);
    }
    return stone;
}

// How far the face of the stones stands out.
static float roomRelief(float3 p, RoomStone stone) {
    float swell = 1.0 - exp(-max(stone.edge - 0.003, 0.0) / 0.011);
    float rough = (hearthNoise(p * 17.0) - 0.5) * 0.016 + (hearthNoise(p * 47.0) - 0.5) * 0.006;
    return swell * (0.016 + 0.014 * stone.which + rough);
}

// ---- What is made of fir

// Needles all around the y axis, as long as `needle` there. They stand in rings, `each` apart and `count` to
// one, lean forward by `lean` and are `thick` in radius. No two are quite the same length or quite where they
// belong.
static float roomNeedles(float3 q, float needle, float each, float count, float lean, float thick,
                         float turn) {
    float r = length(q.xz);
    // A needle that is here has left the twig further down.
    float from = q.y - lean * r;
    float ring = round(from / each);
    float sector = 6.2831853 / count;
    float a = (atan2(q.z, q.x) + turn) / sector + ring * 0.382 * count;
    float slot = round(a);
    float h = scatter(int2(int(ring) + 4000, int(slot) + 4000));
    float side = (a - slot - 0.7 * (h - 0.5)) * sector;
    float2 off = float2(r * sin(side), (from - (ring + 0.6 * (fract(h * 13.0) - 0.5)) * each)
                        / sqrt(1.0 + lean * lean));
    float d = length(off) - thick * (1.0 - 0.5 * saturate(r / needle));
    return max(d, r - needle * (0.70 + 0.35 * fract(h * 37.0)));
}

constant float kRoomNeedle_ = 0.025;

// A twig of fir from the origin along y, `tall` long.
static float roomTwig(float3 q, float tall, float turn) {
    float needle = kRoomNeedle_ * saturate((tall + 0.016 - q.y) / 0.045);
    float d = roomNeedles(q, max(needle, 1e-4), 0.0048, 7.0, 0.85, 0.00085, turn);
    d = min(d, length(q.xz) - 0.0017);
    return max(d, max(-q.y - 0.002, q.y - tall - 0.016));
}

// How far it is to the twig from `from` along `way`. Its needles only count if it is close.
static float roomTake(float3 p, float3 from, float3 way, float tall, float turn) {
    float3 q = p - from;
    float along = dot(q, way);
    float near = length(q - way * clamp(along, 0.0, tall)) - kRoomNeedle_;
    if (near > 0.004) { return near; }
    float3 side = normalize(cross(way, fabs(way.y) < 0.9 ? float3(0.0, 1.0, 0.0) : float3(1.0, 0.0, 0.0)));
    float3 other = cross(side, way);
    return max(roomTwig(float3(dot(q, side), along, dot(q, other)), tall, turn), near - 0.001);
}

// The middle of the garland over the mantel. It hangs in three bows.
static float3 roomGarland(float x) {
    float t = fract((x + 0.96) / 0.64);
    float dip = 4.0 * t * (1.0 - t);
    return float3(x, 1.130 - 0.125 * dip, 0.225 + 0.012 * dip);
}

static float roomGarlandNear(float3 p) {
    float x = clamp(p.x, -0.98, 0.98);
    float d = length(p - roomGarland(x));
    float3 end = float3(sign(p.x) * 0.965, clamp(p.y, 0.80, 1.12), 0.225);
    return min(d, length(p - end)) - 0.115;
}

static float roomGarlandFir(float3 p) {
    float fir = 1.0;
    const float each = 0.0120;
    int middle = int(round(clamp(p.x, -0.98, 0.98) / each));
    for (int i = middle - 6; i <= middle + 6; i++) {
        float x = float(i) * each;
        if (fabs(x) > 0.98) { continue; }
        float a = scatter(uint(i + 500)) * 6.2831853, b = scatter(uint(i + 9000)),
            c = scatter(uint(i + 7000));
        float3 way = normalize(float3((b - 0.5) * 2.4, cos(a), sin(a) * 0.8 + 0.25));
        fir = min(fir, roomTake(p, roomGarland(x), way, 0.050 + 0.048 * c, a));
    }
    if (fabs(p.x) > 0.80) {
        int down = int(round((1.12 - clamp(p.y, 0.80, 1.12)) / each));
        for (int i = max(down - 7, 0); i <= min(down + 3, 27); i++) {
            int which = i + (p.x > 0.0 ? 40 : 0);
            float a = scatter(uint(which + 1500)) * 6.2831853, c = scatter(uint(which + 7700));
            float share = 1.0 - 0.45 * float(i) / 27.0;
            float3 from = float3(sign(p.x) * 0.965, 1.12 - float(i) * each, 0.225);
            float3 way = normalize(float3(cos(a), -0.9, sin(a)));
            fir = min(fir, roomTake(p, from, way, (0.05 + 0.035 * c) * share, a));
        }
    }
    return fir;
}

constant float3 kRoomTree = float3(1.40, 0.0, 0.42);
constant float kRoomTreeFoot = 0.24;
constant float kRoomTreeTop = 2.15;

// How far out the branches go at a height.
static float roomTreeWide(float y) {
    return 0.66 * pow(saturate((kRoomTreeTop - y) / (kRoomTreeTop - kRoomTreeFoot)), 0.85) + 0.02;
}

constant float kRoomTier = 0.105;   // from one ring of branches to the next

struct RoomBranch {
    float angle;    // around the trunk
    float reach;
    float tall;     // how far out all of its ring goes
    int id;
};

// A ring has `count` branches. `which` can be any whole number.
static float roomBranches(int l) {
    return floor(7.0 + 8.0 * roomTreeWide(kRoomTreeFoot + float(l) * kRoomTier));
}

static RoomBranch roomBranch(int l, float which) {
    float tall = roomTreeWide(kRoomTreeFoot + float(l) * kRoomTier), count = roomBranches(l);
    float sector = 6.2831853 / count;
    int id = l * 31 + int(which - count * floor(which / count));
    RoomBranch branch;
    branch.angle = (which + (scatter(uint(id + 333)) - 0.5) * 0.5) * sector - float(l) * 2.4;
    branch.reach = tall * (0.82 + 0.25 * scatter(uint(id + 777)));
    branch.tall = tall;
    branch.id = id;
    return branch;
}

// They hang, and turn up again at their ends.
static float roomBend(float along, float tall) {
    return -0.16 * along + 0.22 * along * along / max(tall, 0.1);
}

static float roomTreeFir(float3 p) {
    float fir = 1.0;
    float3 q = p - kRoomTree;
    float r = length(q.xz);
    float level = (q.y - kRoomTreeFoot + 0.10 * r) / kRoomTier;
    for (int k = 0; k <= 1; k++) {
        int l = int(floor(level)) + k;
        float y = kRoomTreeFoot + float(l) * kRoomTier;
        if (l < 0 || y > kRoomTreeTop - 0.06) { continue; }
        float a = atan2(q.z, q.x);
        RoomBranch branch = roomBranch(l, round((a + float(l) * 2.4) * roomBranches(l) / 6.2831853));
        // In the frame of this branch: along it, to its side and up from it.
        float along = r * cos(a - branch.angle), side = r * sin(a - branch.angle);
        float reach = branch.reach;
        int id = branch.id;
        float up = q.y - y - roomBend(along, branch.tall);
        // The branch itself is a twig at its end and wood before that.
        float3 f = float3(side, along - reach * 0.55, up);
        float near = length(float3(side, along - clamp(along, 0.0, reach), up)) - kRoomNeedle_;
        if (near > 0.006) {
            fir = min(fir, near);
        } else {
            fir = min(fir, max(roomTwig(f, reach * 0.45, float(id)), near));
            fir = min(fir, max(length(float2(side, up)) - 0.004, along - reach));
        }
        // Twigs to both sides, half forward.
        const float step = 0.034;
        float from = along - 0.9 * fabs(side);
        float slot = clamp(round(from / step), 2.0, floor(reach * 0.93 / step));
        for (float s = slot; s >= max(slot - 1.0, 2.0); s -= 1.0) {
            float at = s * step;
            float long_ = (0.045 + 0.42 * (reach - at)) * (0.75 + 0.5 * scatter(uint(id * 64 + int(s))));
            long_ = min(long_, 0.17);
            float2 way = normalize(float2(1.0, 0.9));   // to the side, and ahead
            float2 g = float2(fabs(side), along - at);
            float ahead = dot(g, way), beside = g.y * way.x - g.x * way.y;
            float lift = up + 0.25 * ahead * ahead / 0.17 + 0.01;
            float close = length(float3(beside, ahead - clamp(ahead, 0.0, long_), lift)) - kRoomNeedle_;
            if (close > 0.004) {
                fir = min(fir, close);
            } else {
                float twig = roomTwig(float3(beside, ahead, lift), long_, s + float(id));
                fir = min(fir, max(twig, close - 0.001));
            }
        }
    }
    return fir;
}

// ---- Lights and balls
//
// Every fourth bulb of a chain is on the same wire, as in the real ones. That is all a chain can do: each of
// its four wires brighter or darker.

constant int kRoomGarlandBulbs = 48;
constant int kRoomTreeBulbs = 104;

struct RoomBulb {
    float3 at;
    float3 way;   // from its socket to its tip
};

// Nobody turns every bulb of a chain the same way.
static float3 roomAskew(int i, float much) {
    return much * (float3(scatter(uint(i + 2100)), scatter(uint(i + 2300)), scatter(uint(i + 2500))) - 0.5);
}

static RoomBulb roomGarlandBulb(int i) {
    if (i < 6 || i >= 42) {
        float side = i < 6 ? -1.0 : 1.0;
        float down = float(i < 6 ? 5 - i : i - 42);
        float a = down * 2.1 + side;
        float3 out = float3(sin(a), 0.0, 0.8 + 0.4 * cos(a * 1.7));
        return {float3(side * 0.965, 1.075 - 0.052 * down, 0.225) + float3(0.048, 0.0, 0.058) * out,
                normalize(out + roomAskew(i, 1.5))};
    }
    float a = 1.05 * sin(float(i) * 2.4 + 0.4);
    float3 out = float3(0.0, sin(a), cos(a));
    return {roomGarland(-0.945 + float(i - 6) * 0.054) + (0.056 + 0.024 * scatter(uint(i + 60))) * out,
            normalize(out + roomAskew(i, 1.7))};
}

static RoomBulb roomTreeBulb(int i) {
    float y = kRoomTreeFoot + 0.04 + (float(i) + 0.5) / float(kRoomTreeBulbs) * 1.62;
    float a = float(i) * 2.3999632;
    float reach = roomTreeWide(y) * (0.80 + 0.17 * scatter(uint(i + 4000)));
    float3 out = float3(cos(a), 0.0, sin(a));
    return {kRoomTree + reach * out + float3(0.0, y - 0.02, 0.0),
            normalize(out + float3(0.0, 0.25, 0.0) + roomAskew(i + 700, 1.5))};
}

// Glass that is widest at the socket.
static float roomBulbNear(float3 p, RoomBulb bulb) {
    float3 q = p - bulb.at;
    float t = saturate(dot(q, bulb.way) / 0.015 + 0.36);
    return length(q - bulb.way * (t - 0.36) * 0.015) - mix(0.0066, 0.0030, t * t);
}

// A cord between two places that hangs a little.
static float roomCordNear(float3 p, float3 a, float3 b, float3 hang) {
    float t = hearthAlong(p, a, b);
    return length(p - mix(a, b, t) - 4.0 * t * (1.0 - t) * hang) - 0.0013;
}

// The socket of a bulb and the cord to the next one, or into the tree.
static float roomSocketNear(float3 p, RoomBulb bulb, float3 next, float3 hang) {
    float3 q = p - bulb.at;
    float along = dot(q, bulb.way) + 0.0115;
    float socket = max(length(q - bulb.way * dot(q, bulb.way)) - 0.0046, fabs(along) - 0.0062) - 0.0006;
    return min(socket, roomCordNear(p, bulb.at - 0.017 * bulb.way, next, hang));
}

static float roomGarlandCord(float3 p, int i) {
    RoomBulb bulb = roomGarlandBulb(i), next = roomGarlandBulb(min(i + 1, kRoomGarlandBulbs - 1));
    return roomSocketNear(p, bulb, next.at - 0.017 * next.way,
                          float3(0.0, -0.010 - 0.010 * scatter(uint(i + 90)), -0.012));
}

static float roomTreeCord(float3 p, int i) {
    RoomBulb bulb = roomTreeBulb(i);
    float3 in = float3(kRoomTree.x - bulb.at.x, 0.0, kRoomTree.z - bulb.at.z);
    float3 foot = bulb.at - 0.017 * bulb.way;
    return roomSocketNear(p, bulb, foot + 0.12 * normalize(in) + float3(0.0, 0.012, 0.0),
                          float3(0.0, -0.012, 0.0));
}

// Glass balls, their middle and how large they are. Those on the tree hang from the ends of branches, on the
// side that one sees, from the bottom to the top.
constant int kRoomBalls = 30;
static float4 roomTreeBall(int i) {
    int l = int(float(i) * 0.55 + 1.1);
    float toward = 2.0 + 1.45 * (2.0 * fract(float(i) * 0.6180340 + 0.2) - 1.0);
    RoomBranch branch = roomBranch(l, round((toward + float(l) * 2.4) * roomBranches(l) / 6.2831853));
    float size = 0.029 + 0.016 * scatter(uint(i + 80)), out = 0.92 * branch.reach;
    return float4(kRoomTree + float3(cos(branch.angle) * out,
                                     kRoomTreeFoot + float(l) * kRoomTier + roomBend(out, branch.tall)
                                         - 1.40 * size - 0.030,
                                     sin(branch.angle) * out), size);
}

constant int kRoomGarlandBalls = 7;
static float4 roomGarlandBall(int i) {
    const float places[7] = {-0.865, -0.61, -0.32, 0.0, 0.32, 0.61, 0.865};
    float3 at = roomGarland(places[i]);
    bool isLow = i == 1 || i == 3 || i == 5;
    return float4(at + float3(0.0, isLow ? -0.088 : -0.062, 0.058), isLow ? 0.031 : 0.025);
}

// A ball with its cap, and the thread that it hangs on.
static float roomHung(float3 p, float4 ball) {
    float3 q = p - ball.xyz;
    float glass = length(q) - ball.w, r = length(q.xz);
    if (glass > 0.06) { return glass - 0.045; }
    // Below and beside it there is only glass.
    if (q.y < 0.0 || r > 0.022) { return min(glass, max(r - 0.017, 0.8 * ball.w - q.y)); }
    float cap = max(r - 0.32 * ball.w, fabs(q.y - 1.06 * ball.w) - 0.13 * ball.w);
    float eye = length(float2(length(q.xy - float2(0.0, 1.30 * ball.w)) - 0.13 * ball.w, q.z)) - 0.0009;
    float thread_ = max(r - 0.0007, fabs(q.y - 1.40 * ball.w - 0.020) - 0.022);
    return min(glass, 0.9 * min3(cap, eye, thread_));
}

// The ball that a place belongs to, and its number: first those on the garland, then those on the tree.
static float4 roomBallAt(float3 p, thread int& which) {
    float4 best = 0.0;
    float near = 1e3;
    for (int i = 0; i < kRoomGarlandBalls + kRoomBalls; i++) {
        float4 ball = i < kRoomGarlandBalls ? roomGarlandBall(i) : roomTreeBall(i - kRoomGarlandBalls);
        float d = length(p - ball.xyz) - ball.w;
        if (d < near) { near = d; best = ball; which = i; }
    }
    return best;
}

// ---- Everything else

static float roomStocking(float3 p, float size) {
    p /= size;
    float3 q = float3(p.xy, p.z * 1.9);
    float a = hearthAlong(q, float3(0.0, -0.02, 0.0), float3(0.0, -0.25, 0.0));
    float leg = length(q - float3(0.0, -0.02 - 0.23 * a, 0.0)) - mix(0.056, 0.049, a);
    float b = hearthAlong(q, float3(0.005, -0.265, 0.0), float3(0.092, -0.315, 0.0));
    float foot = length(q - mix(float3(0.005, -0.265, 0.0), float3(0.092, -0.315, 0.0), b))
               - mix(0.052, 0.044, b);
    float h = saturate(0.5 + 0.5 * (foot - leg) / 0.035);
    float d = mix(foot, leg, h) - 0.035 * h * (1.0 - h);
    d = max(d, p.y);
    // The knitting.
    d += 0.0016 * sin(p.y * 520.0) * sin(p.x * 420.0 + (sin(p.y * 520.0) > 0.0 ? 0.0 : 1.5));
    return d * 0.55 * size;
}

static float roomCuff(float3 p, float size) {
    p /= size;
    float d = hearthBox(float3(p.x, p.y + 0.012, p.z * 1.5), float3(0.064, 0.030, 0.050), 0.018);
    d -= 0.009 * (hearthNoise(p * 95.0) - 0.4);
    return d * 0.6 * size;
}

// Where they hang, how large they are and how far they are turned.
constant int kRoomStockings = 3;
constant float4 kRoomStocking_[3] = {float4(-0.800, 0.985, 0.200, 0.98), float4(-0.660, 0.990, 0.215, 0.80),
                                     float4(0.735, 0.985, 0.205, 1.02)};

static float roomGift(float3 p, float3 at, float3 size, float turn, thread float& ribbon) {
    float3 q = p - at;
    q.xz = rot2(q.xz, -turn);
    float d = hearthBox(q, size, 0.004);
    float band = min(max(fabs(q.x) - 0.014, 0.0), max(fabs(q.z) - 0.014, 0.0));
    float around = hearthBox(q, size + 0.0025, 0.004) + step(1e-5, band) * 1.0;
    float3 b = q - float3(0.0, size.y + 0.012, 0.0);
    b.x = fabs(b.x);
    b.xy = rot2(b.xy, -0.5);
    float bow = length(float2(length(b.xy - float2(0.026, 0.0)) - 0.018, b.z * 0.8)) - 0.006;
    ribbon = min(around, bow * 0.8);
    return d;
}

// The rounds of firewood under the left window: the middle and the radius of the nearest.
static float3 roomRound(float2 p) {
    float3 best = float3(0.0, 0.0, 0.01);
    float near = 1e3;
    for (int row = 0; row < 4; row++) {
        int count = 5 - row;
        float y = 0.056 + float(row) * 0.094;
        float first = -1.47 + float(row) * 0.055;
        int i = clamp(int(round((p.x - first) / 0.110)), 0, count - 1);
        float r = 0.047 + 0.009 * scatter(uint(row * 7 + i + 20));
        float2 at = float2(first + float(i) * 0.110, y);
        float d = length(p - at) - r;
        if (d < near) {
            near = d;
            best = float3(at, r);
        }
    }
    return best;
}

static float2 roomWindow(float3 p) {
    // The same window again and again along the wall, for whoever has a very wide one of their own.
    float x = fabs(p.x) - kHearthWindow.x;
    x -= 1.56 * clamp(round(x / 1.56), 0.0, 3.0);
    return float2(x, p.y - kHearthWindow.y);
}

static float roomIron(float3 p) {
    float3 q = float3(fabs(p.x), p.yz);
    // Two dogs, a bar between them and the feet.
    float d = max(length(q.xz - float2(0.335, 0.015)) - 0.0085, max(q.y - 0.335, 0.08 - q.y));
    d = min(d, length(q - float3(0.335, 0.350, 0.015)) - 0.021);
    d = min(d, length(float2(length(q.xz - float2(0.335, 0.015)) - 0.010, q.y - 0.322)) - 0.005);
    float2 foot = float2(q.x - 0.335, q.y - 0.08);
    d = min(d, length(float2(length(foot * float2(1.0, 1.15)) - 0.058, q.z - 0.015)) - 0.0075
            + step(foot.y, 0.0) * 0.1);
    d = min(d, hearthBox(q - float3(0.0, 0.142, 0.012), float3(0.335, 0.0055, 0.0055), 0.002));
    return d;
}

static float roomLittleTree(float3 p, float3 at, float tall) {
    float3 q = p - at;
    float r = length(q.xz);
    float share = saturate(q.y / tall);
    // A brush whose bristles get shorter toward the top, in tiers.
    float wide = 0.40 * tall * (1.03 - share) * (0.80 + 0.30 * (1.0 - fract(share * 5.0)));
    float d = max(r - wide, max(q.y - tall, 0.020 - q.y));
    if (d < 0.004) {
        d = max(roomNeedles(q, max(wide, 1e-4), 0.0042, 26.0, -0.10, 0.0010, 0.0),
                max(q.y - tall, 0.020 - q.y));
    }
    d = min(d, max(r - 0.004, max(q.y - 0.03, -q.y)));
    return min(d, max(r - 0.026, fabs(q.y - 0.004) - 0.004));
}

struct RoomNear {
    float d;
    int what;
};

static inline void roomOffer(thread RoomNear& near, float d, int what) {
    if (d < near.d) { near = {d, what}; }
}

static RoomNear roomNear(float3 p, bool isDecorated) {
    RoomNear near = {1e3, kRoomWall};

    // The floor, with a groove between the boards.
    float board = fabs(fract(p.x / 0.142 + 0.5) - 0.5) * 0.142;
    roomOffer(near, p.y + 0.0025 * exp(-board / 0.0022), kRoomFloor);

    // The wall behind, and its windows.
    if (p.z < 0.05 && fabs(p.x) > 0.80) {
        float batten = fabs(fract(p.x / 0.195) - 0.5) * 0.195;
        float wall = p.z - kHearthWall - 0.009 * smoothstep(0.024, 0.020, batten)
                   - 0.018 * smoothstep(0.128, 0.120, p.y)
                   - 0.010 * smoothstep(0.012, 0.004, fabs(p.y - 0.47));
        float2 w = roomWindow(p);
        float2 hole = fabs(w) - kHearthPanes;
        float inside = max(hole.x, hole.y);
        wall = max(wall * 0.8, -inside);
        roomOffer(near, wall, kRoomWall);
        float casing = max(max(inside - 0.070, -inside), fabs(p.z - kHearthWall) - 0.022);
        float sill = hearthBox(float3(w.x, w.y + kHearthPanes.y + 0.018, p.z - kHearthWall - 0.03),
                               float3(kHearthPanes.x + 0.10, 0.018, 0.055), 0.006);
        float2 bars = float2(fabs(fabs(w.x) - 0.145), fabs(fabs(w.y) - 0.30));
        float bar = min(min(bars.x, bars.y) - 0.0095, fabs(w.y) - 0.020);
        bar = max(max(bar, inside), fabs(p.z - kHearthWall + 0.022) - 0.014);
        roomOffer(near, min(min(casing, sill), bar), kRoomFrame);
        roomOffer(near, max(p.z - kHearthWall + 0.034, inside), kRoomPane);
    } else if (fabs(p.x) > 0.80) {
        // Or a ray that comes from the side of a wide window goes through it.
        roomOffer(near, p.z - 0.045, kRoomWall);
    }

    // The chimney, with the firebox in it.
    float breast = max(fabs(p.x) - 0.88, p.z);
    if (breast < 0.05) {
        float hole = hearthHole(p);
        if (-hole > breast) {
            // Bricks, in the firebox.
            float d = -hole;
            if (d < 0.02) {
                float2 on = fabs(p.z + kHearthDeep) < 0.02 ? p.xy : float2(p.z, p.y);
                float row = floor(on.y / 0.068);
                float2 f = float2(on.x / 0.205 + 0.5 * fmod(row, 2.0), on.y / 0.068);
                f = fabs(fract(f) - 0.5);
                float2 edge = (0.5 - f) * float2(0.205, 0.068);
                float joint = min(edge.x, edge.y);
                d += 0.005 * exp(-joint / 0.004) - 0.004 * (hearthNoise(p * 60.0) - 0.5);
                if (p.y < kHearthFloor + 0.01) { d = p.y - kHearthFloor; }
            }
            roomOffer(near, d * 0.8, kRoomBrick);
        } else {
            float d = breast;
            if (d < 0.05) { d = (d - roomRelief(p, roomStones(p))) * 0.62; }
            roomOffer(near, max(d, -hole), kRoomStone);
        }
    } else {
        roomOffer(near, breast - 0.034, kRoomStone);
    }

    // The slab in front of it.
    float slab = hearthBox(p - float3(0.0, 0.035, 0.205), float3(0.90, 0.045, 0.235), 0.012);
    if (slab < 0.02) {
        // Level with the floor of the firebox where they meet.
        slab += (0.0035 * hearthNoise(p * float3(9.0, 30.0, 9.0)) + 0.002 * hearthNoise(p * 60.0) - 0.002)
              * smoothstep(0.0, 0.05, p.z);
    }
    roomOffer(near, slab * 0.9, kRoomSlab);

    // The mantel, a beam that somebody has hewn by hand, on two stones.
    float beam = hearthBox(p - float3(0.0, 1.065, 0.095), float3(0.985, 0.065, 0.105), 0.014);
    if (beam < 0.03) {
        beam += 0.013 * (hearthNoise(p * float3(4.5, 15.0, 15.0)) - 0.5)
              + 0.005 * (hearthNoise(p * float3(9.0, 90.0, 90.0)) - 0.5);
    }
    roomOffer(near, beam * 0.8, kRoomBeam);
    float3 k = float3(fabs(p.x) - 0.765, p.y - 0.955, p.z - 0.055);
    float corbel = hearthBox(k, float3(0.050, 0.050, 0.090), 0.02);
    corbel = max(corbel, dot(k - float3(0.0, -0.03, 0.08), normalize(float3(0.0, -1.0, 1.0))));
    if (corbel < 0.03) { corbel += 0.010 * (hearthNoise(p * 28.0) - 0.5); }
    roomOffer(near, corbel * 0.85, kRoomStone);

    if (fabs(p.x) < 0.45 && p.z < 0.12) { roomOffer(near, roomIron(p), kRoomIron); }

    // Firewood.
    float stack = hearthBox(p - float3(-1.25, 0.20, -0.17), float3(0.31, 0.21, 0.18), 0.0);
    if (stack < 0.03) {
        float3 round = roomRound(p.xy);
        float2 q = p.xy - round.xy;
        float bark = 0.005 * hearthNoise(float3(atan2(q.y, q.x) * 6.0, round.x * 90.0, p.z * 14.0));
        float length_ = 0.150 + 0.016 * sin(round.x * 900.0);
        float2 e = float2(length(q) - round.z - bark, fabs(p.z + 0.17) - length_);
        roomOffer(near, (min(max(e.x, e.y), 0.0) + length(max(e, 0.0))) * 0.8, kRoomWood);
    } else {
        roomOffer(near, stack, kRoomWood);
    }

    if (!isDecorated) { return near; }

    // What stands on the mantel.
    if (p.y > 1.05 && p.z < 0.35) {
        for (int i = 0; i < kHearthCandles; i++) {
            float4 candle = kHearthCandle[i];
            float2 q = float2(length(p.xz - candle.xz), p.y);
            float top = candle.y - 0.012;
            float d = max(q.x - candle.w, max(q.y - top - 0.004 * hearthNoise(p * 60.0),
                                              kHearthMantel - 0.01 - q.y));
            // Burned down in the middle, with a rim.
            d = max(d, -(length(float2(q.x, (q.y - top - 0.004) * 1.6)) - candle.w * 0.72));
            d = min(d, max(q.x - 0.0012, max(q.y - candle.y, top - 0.02 - q.y)));
            roomOffer(near, d * 0.9, kRoomCandle);
        }
        roomOffer(near, roomLittleTree(p, float3(0.655, kHearthMantel + 0.004, 0.075), 0.205),
                  kRoomLittleTree);
        roomOffer(near, roomLittleTree(p, float3(0.760, kHearthMantel + 0.004, 0.105), 0.140),
                  kRoomLittleTree);
        roomOffer(near, roomLittleTree(p, float3(0.395, kHearthMantel + 0.004, 0.065), 0.120),
                  kRoomLittleTree);
    }

    if (p.y < 1.05 && p.y > 0.55 && fabs(p.x) > 0.5 && p.z > 0.1) {
        for (int i = 0; i < kRoomStockings; i++) {
            float4 hung = kRoomStocking_[i];
            float3 q = p - hung.xyz;
            q.xy = rot2(q.xy, i == 1 ? 0.07 : -0.045);
            q.x *= i == 2 ? -1.0 : 1.0;
            roomOffer(near, min(roomStocking(q, hung.w), roomCuff(q, hung.w)), kRoomStocking);
        }
    }

    float garland = roomGarlandNear(p);
    if (garland > 0.01) {
        roomOffer(near, garland, kRoomNeedle);
    } else {
        roomOffer(near, roomGarlandFir(p), kRoomNeedle);
        int middle = int(round((p.x + 0.945) / 0.054)) + 6;
        for (int i = max(middle - 2, 0); i <= min(middle + 2, kRoomGarlandBulbs - 1); i++) {
            roomOffer(near, roomBulbNear(p, roomGarlandBulb(i)), kRoomBulb);
            roomOffer(near, 0.9 * roomGarlandCord(p, i), kRoomCord);
        }
        if (fabs(p.x) > 0.8) {
            int first = p.x < 0.0 ? 0 : 41;
            for (int i = first; i < first + 7; i++) {
                roomOffer(near, roomBulbNear(p, roomGarlandBulb(i)), kRoomBulb);
                roomOffer(near, 0.9 * roomGarlandCord(p, i), kRoomCord);
            }
        }
        for (int i = 0; i < kRoomGarlandBalls; i++) {
            roomOffer(near, roomHung(p, roomGarlandBall(i)), kRoomBall);
        }
    }

    float3 t = p - kRoomTree;
    float r = length(t.xz);
    float tree = max((r - roomTreeWide(t.y) * 1.08 - 0.05) * 0.88, kRoomTreeFoot - 0.16 - t.y);
    if (tree > 0.01) {
        roomOffer(near, tree, kRoomNeedle);
    } else {
        roomOffer(near, roomTreeFir(p), kRoomNeedle);
        roomOffer(near, r - 0.034, kRoomBark);
        // Further in there are so many twigs that nobody looks through them.
        float heart = (r - 0.66 * roomTreeWide(t.y)) * 0.9;
        if (heart < 0.04) { heart += 0.030 * (hearthNoise(p * float3(19.0, 34.0, 19.0)) - 0.35); }
        roomOffer(near, 0.7 * max(heart, kRoomTreeFoot - 0.02 - t.y), kRoomHeart);
        int middle = int((t.y - kRoomTreeFoot - 0.02) / 1.62 * float(kRoomTreeBulbs));
        for (int i = max(middle - 1, 0); i <= min(middle + 1, kRoomTreeBulbs - 1); i++) {
            roomOffer(near, roomBulbNear(p, roomTreeBulb(i)), kRoomBulb);
            roomOffer(near, 0.9 * roomTreeCord(p, i), kRoomCord);
        }
        int ball = int((t.y - kRoomTreeFoot + 0.05) / (0.55 * kRoomTier));
        for (int i = max(ball - 2, 0); i <= min(ball + 2, kRoomBalls - 1); i++) {
            roomOffer(near, roomHung(p, roomTreeBall(i)), kRoomBall);
        }
    }
    roomOffer(near, max(r - 0.04, t.y - 0.4), kRoomBark);
    roomOffer(near, max(r - 0.13 + 0.25 * t.y, t.y - 0.15), kRoomGift);

    float gifts = hearthBox(p - float3(1.10, 0.13, 0.62), float3(0.36, 0.19, 0.32), 0.0);
    if (gifts < 0.02) {
        float ribbon, d = 1.0;
        d = min(roomGift(p, float3(0.965, 0.095, 0.50), float3(0.115, 0.095, 0.095), 0.35, ribbon), ribbon);
        d = min(d, min(roomGift(p, float3(1.185, 0.062, 0.68), float3(0.125, 0.062, 0.090), -0.28, ribbon),
                       ribbon));
        d = min(d, min(roomGift(p, float3(0.985, 0.232, 0.49), float3(0.070, 0.040, 0.060), -0.15, ribbon),
                       ribbon));
        roomOffer(near, d * 0.9, kRoomGift);
    } else {
        roomOffer(near, gifts, kRoomGift);
    }
    return near;
}

// ---- Light
//
// What stands in its way doesn't need its details, so shadows go by simple shapes.

static float roomSolid(float3 p, bool isDecorated) {
    // Behind the face of the stones, or they would stand in their own light.
    float d = max(max(fabs(p.x) - 0.85, p.z + 0.03), -hearthHole(p));
    d = min(d, hearthBox(p - float3(0.0, 0.033, 0.205), float3(0.90, 0.045, 0.235), 0.012));
    d = min(d, hearthBox(p - float3(0.0, 1.065, 0.095), float3(0.985, 0.062, 0.102), 0.014));
    d = min(d, p.y + 0.002);
    d = min(d, max(p.z - kHearthWall + 0.03, 0.80 - fabs(p.x)));
    d = min(d, hearthBox(p - float3(-1.25, 0.15, -0.17), float3(0.26, 0.15, 0.15), 0.05));
    if (isDecorated) {
        float3 t = p - kRoomTree;
        d = min(d, max(length(t.xz) - roomTreeWide(t.y) * 0.72, kRoomTreeFoot - t.y) * 0.85);
        d = min(d, length(p - roomGarland(clamp(p.x, -0.96, 0.96))) - 0.050);
        for (int i = 0; i < kRoomStockings; i++) {
            float4 hung = kRoomStocking_[i];
            float3 q = (p - hung.xyz) / hung.w;
            q.x *= i == 2 ? -1.0 : 1.0;
            d = min(d, hearthBox(q - float3(0.005, -0.15, 0.0), float3(0.050, 0.15, 0.022), 0.02) * hung.w);
        }
        float3 g = p - float3(0.965, 0.13, 0.50);
        g.xz = rot2(g.xz, -0.35);
        d = min(d, hearthBox(g, float3(0.105, 0.13, 0.085), 0.01));
        g = p - float3(1.185, 0.062, 0.68);
        g.xz = rot2(g.xz, 0.28);
        d = min(d, hearthBox(g, float3(0.12, 0.062, 0.085), 0.01));
    }
    return d;
}

// The share of a lamp as wide as `wide` that a place sees. S. Aaltonen's way of finding the narrowest place
// between.
static float roomSeen(float3 p, float3 to, float wide, bool isDecorated) {
    float far = length(to);
    float3 way = to / far;
    float seen = 1.0, before = 1e10, t = 0.012;
    for (int i = 0; i < 26 && t < far - 0.04; i++) {
        float d = roomSolid(p + way * t, isDecorated);
        float y = d < before ? d * d / (2.0 * before) : 0.0;
        float x = sqrt(max(d * d - y * y, 0.0));
        seen = min(seen, x * far / (wide * max(t - y, 1e-3)));
        if (seen < 0.005 || d < 0.0005) { return 0.0; }
        before = d;
        t += clamp(d, 0.008, 0.25);
    }
    return smoothstep(0.0, 1.0, seen);
}

// What a place sees of the lights that are far away. It is worked out once for each pixel, because the
// samples of one see the same.
struct RoomView {
    float3 fire, slab;
    float floor_, window, open;
};

static RoomView roomView(float3 p, float3 n, bool isDecorated) {
    RoomView view;
    float3 from = p + n * 0.012;
    for (int i = 0; i < 3; i++) {
        view.fire[i] = roomSeen(from, kHearthLamps[i] - from, 0.12, isDecorated);
        float3 slab = float3(0.42 * float(i - 1), 0.10, 0.30);
        view.slab[i] = roomSeen(from, slab - from, 0.10, isDecorated);
    }
    view.floor_ = roomSeen(from, float3(0.0, 0.03, 0.95) - from, 0.16, isDecorated);
    float side = p.x < 0.0 ? -1.0 : 1.0;
    view.window = roomSeen(from, float3(side * kHearthWindow.x, kHearthWindow.y, kHearthWall + 0.05) - from,
                           0.40, isDecorated);
    float open = 0.0, weight = 0.0;
    for (int i = 1; i <= 5; i++) {
        float h = 0.022 * float(i * i);
        float w = 1.0 / float(i);
        open += w * saturate(roomSolid(from + n * h, isDecorated) / h);
        weight += w;
    }
    view.open = open / weight;
    return view;
}

// ---- What things are made of

struct RoomSkin {
    float3 color;
    float gloss;    // how much of the fire it mirrors
    float rough;    // and how blurred
    float glow;     // how much light goes through it, for wax and needles
};

static float roomGrain(float3 p) { return 0.6 * hearthNoise(p) + 0.4 * hearthNoise(p * 2.3 + 7.1); }

static RoomSkin roomSkin(float3 p, float3 n, int what) {
    RoomSkin skin = {float3(0.3), 0.0, 0.5, 0.0};
    switch (what) {
        case kRoomWall:
            skin.color = float3(0.125, 0.150, 0.140)
                       * (0.92 + 0.16 * hearthNoise(p * float3(40.0, 4.0, 4.0)));
            break;
        case kRoomFloor: {
            float board = floor(p.x / 0.142 + 0.5);
            float which = scatter(uint(int(board) + 200));
            float3 q = float3(p.x * 46.0, which * 90.0, p.z * 2.6 + which * 40.0);
            float grain = hearthNoise(q + 1.6 * hearthNoise(q * float3(0.12, 1.0, 1.1)));
            float fine = hearthNoise(float3(p.x * 260.0, which * 50.0, p.z * 9.0));
            skin.color = mix(float3(0.205, 0.108, 0.050), float3(0.330, 0.190, 0.092),
                             grain * 0.75 + 0.25 * fine)
                       * (0.72 + 0.5 * which);
            // The ends of the boards, and the grooves between them.
            float end = fabs(fract(p.z / 0.9 + which * 3.0) - 0.5) * 0.9;
            float side = fabs(fract(p.x / 0.142 + 0.5) - 0.5) * 0.142;
            float groove = max(0.75 * exp(-end / 0.0016), 0.85 * exp(-side / 0.0020));
            skin.color *= 1.0 - groove;
            skin.gloss = (0.20 + 0.10 * fine) * (1.0 - groove);
            skin.rough = 0.20;
            break;
        }
        case kRoomStone: {
            RoomStone stone = roomStones(p);
            float w = stone.which;
            float3 base = w < 0.33 ? float3(0.40, 0.345, 0.285) : w < 0.62 ? float3(0.31, 0.285, 0.265)
                        : w < 0.85 ? float3(0.46, 0.380, 0.280) : float3(0.27, 0.225, 0.200);
            float spots = roomGrain(p * 85.0), veins = hearthNoise(p * float3(14.0, 40.0, 14.0));
            skin.color = base * (0.62 + 0.55 * spots + 0.28 * veins) * (0.85 + 0.3 * fract(w * 7.0));
            skin.color = mix(float3(0.30, 0.275, 0.245) * (0.7 + 0.5 * spots), skin.color,
                             smoothstep(0.001, 0.006, stone.edge));
            // Smoke has blackened what is above the fire.
            float soot = exp(-max(hearthOpening(p.xy), 0.0) / 0.05) * smoothstep(0.45, 0.85, p.y);
            skin.color *= 1.0 - 0.62 * soot;
            break;
        }
        case kRoomSlab: {
            float spots = roomGrain(p * 60.0);
            float layers = hearthNoise(p * float3(7.0, 40.0, 7.0));
            skin.color = mix(float3(0.215, 0.210, 0.205), float3(0.330, 0.310, 0.285), layers)
                       * (0.75 + 0.4 * spots);
            skin.gloss = n.y > 0.5 ? 0.075 : 0.0;
            skin.rough = 1.0;
            break;
        }
        case kRoomBrick: {
            float2 on = fabs(p.z + kHearthDeep) < 0.02 ? p.xy : float2(p.z, p.y);
            float row = floor(on.y / 0.068);
            float column = floor(on.x / 0.205 + 0.5 * fmod(row, 2.0));
            float which = scatter(int2(int(column) + 40, int(row) + 40));
            float2 f = fabs(fract(float2(on.x / 0.205 + 0.5 * fmod(row, 2.0), on.y / 0.068)) - 0.5);
            float2 edge = (0.5 - f) * float2(0.205, 0.068);
            float3 brick = mix(float3(0.34, 0.215, 0.150), float3(0.25, 0.180, 0.140), which);
            skin.color = mix(float3(0.26, 0.23, 0.20), brick, smoothstep(0.002, 0.006, min(edge.x, edge.y)));
            skin.color *= 0.7 + 0.6 * roomGrain(p * 50.0);
            // Soot, most of it above the middle of the fire.
            float2 q = float2(p.x * 0.8, max(p.y - 0.30, 0.0));
            float soot = saturate(0.55 + 0.9 * q.y - 1.1 * q.x * q.x + 0.5 * (hearthNoise(p * 9.0) - 0.5));
            // It is black, and not only a darker brick: with the light of the flames on a brick there would
            // be nothing dark behind them.
            float gray = dot(skin.color, float3(0.3, 0.5, 0.2));
            skin.color = mix(skin.color, float3(gray) * float3(1.0, 1.0, 1.05), 0.35 + 0.55 * soot);
            skin.color *= mix(0.17, 0.020, soot);
            if (p.y < kHearthFloor + 0.012) {
                skin.color = float3(0.066, 0.061, 0.058) * (0.6 + 0.8 * roomGrain(p * 70.0));
            }
            break;
        }
        case kRoomBeam: {
            float3 q = p * float3(5.0, 70.0, 70.0);
            float grain = hearthNoise(q + 2.0 * hearthNoise(p * float3(3.0, 12.0, 12.0)));
            float fine = hearthNoise(p * float3(16.0, 260.0, 260.0));
            float crack = smoothstep(0.70, 0.78, hearthNoise(p * float3(2.6, 34.0, 34.0) + 9.0));
            skin.color = mix(float3(0.150, 0.078, 0.036), float3(0.300, 0.168, 0.080),
                             0.65 * grain + 0.35 * fine);
            skin.color *= 1.0 - 0.7 * crack;
            skin.gloss = 0.02;
            break;
        }
        case kRoomIron:
            skin.color = float3(0.050, 0.048, 0.046) * (0.7 + 0.6 * roomGrain(p * 120.0));
            skin.gloss = 0.05;
            skin.rough = 0.5;
            break;
        case kRoomStocking: {
            int i = p.x > 0.0 ? 2 : p.x < -0.735 ? 0 : 1;
            float4 hung = kRoomStocking_[i];
            float3 q = (p - hung.xyz) / hung.w;
            q.xy = rot2(q.xy, i == 1 ? 0.07 : -0.045);
            q.x *= i == 2 ? -1.0 : 1.0;
            float3 cream = float3(0.72, 0.66, 0.55);
            float3 red = float3(0.50, 0.040, 0.070), green = float3(0.060, 0.170, 0.085);
            float3 main = i == 1 ? green : red, other = i == 1 ? red : i == 0 ? cream : green;
            float stitch = 0.75 + 0.5 * fabs(fract(q.x * 62.0 + fabs(fract(q.y * 80.0) - 0.5)) - 0.5) * 2.0;
            skin.color = main;
            float band = fract((q.y + 0.09) / 0.052);
            bool isBand = q.y < -0.075 && q.y > -0.215 && band < 0.36;
            if (i == 2) {
                // Small trees or zigzags in the knitting.
                float zig = fabs(fract(q.x * 24.0) - 0.5) * 0.030;
                isBand = q.y < -0.070 && q.y > -0.225 && fract((q.y + zig) / 0.050) < 0.30;
            }
            if (isBand) { skin.color = i == 2 ? cream : other; }
            bool isToe = length(q.xy - float2(0.112, -0.325)) < 0.052;
            bool isHeel = length(q.xy - float2(-0.030, -0.300)) < 0.044;
            if (isToe || isHeel) { skin.color = other; }
            skin.color *= stitch;
            if (q.y > -0.044) { skin.color = cream * (0.75 + 0.5 * hearthNoise(p * 160.0)); }
            break;
        }
        case kRoomCandle:
            skin.color = float3(0.78, 0.70, 0.56);
            skin.glow = 1.0;
            break;
        case kRoomNeedle:
            skin.color = mix(float3(0.036, 0.098, 0.040), float3(0.095, 0.185, 0.068),
                             hearthNoise(p * 22.0) * 0.6 + 0.4 * hearthNoise(p * 140.0));
            skin.glow = 0.5;
            break;
        case kRoomBulb:
            // Glass, of which this is only how thick it is. Its color comes with its wire.
            skin.color = float3(1.0);
            skin.gloss = 0.60;
            skin.rough = 0.12;
            break;
        case kRoomCord:
            skin.color = float3(0.012, 0.036, 0.018);
            skin.gloss = 0.05;
            break;
        case kRoomHeart:
            skin.color = mix(float3(0.008, 0.021, 0.010), float3(0.040, 0.075, 0.032),
                             smoothstep(0.35, 0.75, hearthNoise(p * float3(60.0, 150.0, 60.0))));
            skin.glow = 0.3;
            break;
        case kRoomBall: {
            int i;
            float4 ball = roomBallAt(p, i);
            if (p.y > ball.y + 0.8 * ball.w && length(p - ball.xyz) > 1.01 * ball.w) {
                // The cap, of brass.
                skin.color = float3(0.42, 0.29, 0.11);
                skin.gloss = 0.10;
                skin.rough = 0.6;
                break;
            }
            // Dark glass: red, gold or a green that is nearly black.
            float any = i < kRoomGarlandBalls ? float(i % 2) * 0.5 : scatter(uint(i + 300));
            skin.color = any < 0.44 ? float3(0.150, 0.010, 0.012) : any < 0.80 ? float3(0.190, 0.105, 0.024)
                       : float3(0.012, 0.060, 0.045);
            skin.gloss = 0.95;
            skin.rough = 0.0;
            break;
        }
        case kRoomGift: {
            float ribbon, first, second, third;
            first = roomGift(p, float3(0.965, 0.095, 0.50), float3(0.115, 0.095, 0.095), 0.35, ribbon);
            float bands = ribbon - first;
            second = roomGift(p, float3(1.185, 0.062, 0.68), float3(0.125, 0.062, 0.090), -0.28, ribbon);
            if (second < first) { bands = ribbon - second; }
            third = roomGift(p, float3(0.985, 0.232, 0.49), float3(0.070, 0.040, 0.060), -0.15, ribbon);
            if (third < min(first, second)) { bands = ribbon - third; }
            float nearest = min3(first, second, third);
            float3 paper = nearest == first ? float3(0.36, 0.050, 0.042)
                         : nearest == second ? float3(0.42, 0.345, 0.235)
                         : float3(0.075, 0.165, 0.110);
            float3 band = nearest == second ? float3(0.42, 0.045, 0.040) : float3(0.62, 0.475, 0.200);
            float2 dot_ = fract(p.xy * 38.0 + float2(0.5 * floor(p.y * 38.0), 0.0)) - 0.5;
            if (nearest == first) {
                paper = mix(float3(0.62, 0.55, 0.42), paper, smoothstep(0.14, 0.18, length(dot_)));
            }
            skin.color = nearest > 0.03 ? float3(0.22, 0.13, 0.06) : bands < 0.0005 ? band : paper;
            skin.gloss = bands < 0.0005 ? 0.10 : 0.03;
            skin.rough = 0.8;
            break;
        }
        case kRoomWood: {
            float3 round = roomRound(p.xy);
            float2 q = p.xy - round.xy;
            float r = length(q);
            if (n.z > 0.6) {
                float rings = 0.5 + 0.5 * sin(r * 1050.0
                                              + 5.0 * hearthNoise(float3(q * 60.0, round.x * 50.0)));
                float ray = hearthNoise(float3(atan2(q.y, q.x) * 14.0, r * 30.0, round.x * 70.0));
                skin.color = mix(float3(0.44, 0.290, 0.155), float3(0.58, 0.420, 0.245), rings)
                           * (0.7 + 0.45 * ray);
                skin.color *= mix(0.7, 1.0, smoothstep(0.0, 0.012, round.z - r));
            } else {
                skin.color = mix(float3(0.085, 0.062, 0.045), float3(0.200, 0.155, 0.115),
                                 roomGrain(p * float3(90.0, 90.0, 20.0)));
            }
            break;
        }
        case kRoomFrame:
            skin.color = float3(0.40, 0.385, 0.350) * (0.9 + 0.2 * hearthNoise(p * float3(60.0, 8.0, 60.0)));
            skin.gloss = 0.02;
            break;
        case kRoomPane:
            skin.color = float3(0.004);
            break;
        case kRoomLittleTree: {
            float frost = smoothstep(0.45, 0.75, hearthNoise(p * 130.0)) * saturate(n.y + 0.6);
            skin.color = mix(float3(0.050, 0.120, 0.070), float3(0.60, 0.62, 0.62), 0.7 * frost);
            break;
        }
        default:
            skin.color = float3(0.105, 0.070, 0.045)
                       * (0.6 + 0.8 * hearthNoise(p * float3(60.0, 14.0, 60.0)));
    }
    return skin;
}

// Light that comes back from a place that a lamp shines on, without its shadow.
static float roomLit(float3 p, float3 n, float3 lamp, float soft, float wrap) {
    float3 to = lamp - p;
    float d2 = dot(to, to);
    return max(dot(n, to) / sqrt(d2) + wrap, 0.0) / (1.0 + wrap) / (d2 + soft);
}

// So far the light of a bulb gets, in meters. It fades until there is none left, or one sees an edge on the wall.
constant float kRoomBulbReach = 0.45;

static float roomBulbLit(float3 p, float3 n, float3 bulb, float soft, float wrap, float fade) {
    float d = length(bulb - p), far = d / kRoomBulbReach;
    float left = saturate(1.0 - far * far * far * far);
    return left * left * exp(-d * fade) * roomLit(p, n, bulb, soft, 0.35 + wrap);
}

struct RoomLight {
    float3 fire;
    float embers;
    float candles;
    float4 wires;
    float window;
};

static RoomLight roomLight(float3 p, float3 n, int what, RoomSkin skin, RoomView view, bool isDecorated) {
    RoomLight light = {float3(0.0), 0.0, 0.0, float4(0.0), 0.0};
    if (what == kRoomPane) { return light; }
    float wrap = skin.glow * 0.6;
    for (int i = 0; i < 3; i++) {
        light.fire[i] = 0.070 * view.fire[i] * roomLit(p, n, kHearthLamps[i], 0.012, wrap);
        // Most of the room only sees the light that the slab and the floor throw back.
        float3 slab = float3(0.42 * float(i - 1), 0.07, 0.30);
        float up = max(p.y - 0.05, 0.0) / (length(p - slab) + 0.02);
        light.fire[i] += 0.052 * view.slab[i] * up * roomLit(p, n, slab, 0.05, 0.25 + wrap);
        float3 ground = float3(0.62 * float(i - 1), 0.0, 0.95);
        up = max(p.y, 0.0) / (length(p - ground) + 0.02);
        light.fire[i] += 0.034 * view.floor_ * up * roomLit(p, n, ground, 0.12, 0.35 + wrap);
        light.fire[i] += 0.0040 * view.open;
        // The embers shine out from under the logs, on whatever is near and low.
        float3 bed = float3(0.25 * float(i - 1), 0.120, -0.060);
        light.embers += 0.020 * view.fire[i] * roomLit(p, n, bed, 0.010, 0.10 + wrap)
                      * smoothstep(0.62, 0.25, length(p - bed));
    }
    float side = p.x < 0.0 ? -1.0 : 1.0;
    float3 pane = float3(side * kHearthWindow.x, kHearthWindow.y, kHearthWall + 0.02);
    float ahead = max(p.z - kHearthWall - 0.02, 0.0) / length(p - pane);
    light.window = 0.42 * view.window * ahead * roomLit(p, n, pane, 0.10, wrap)
                 + 0.05 * view.open * (0.6 + 0.4 * n.z);

    if (!isDecorated) { return light; }
    if (p.y > 0.85) {
        for (int i = 0; i < kHearthCandles; i++) {
            float4 candle = kHearthCandle[i];
            float3 flame = candle.xyz + float3(0.0, 0.016, 0.0);
            float lit = 0.0042 * roomLit(p, n, flame, 0.0006, wrap);
            // The mantel is below, and the wax of the candle itself hides nothing of it.
            if (p.y < kHearthMantel - 0.01 && p.z < 0.21) { lit = 0.0; }
            light.candles += lit;
            if (what == kRoomCandle && length(p.xz - candle.xz) < candle.w + 0.004) {
                light.candles += 0.55 * exp(-(candle.y - p.y) / 0.034) + 0.035;
            }
        }
    }
    // The chains. A needle lets some of the light through, so what hides behind others still glows.
    // The wood behind it gets the light of the bulbs in front.
    float near = roomGarlandNear(p);
    float fade = what == kRoomNeedle && near < -0.02 ? 16.0 : 6.0;
    if (near < kRoomBulbReach) {
        for (int i = 0; i < kRoomGarlandBulbs; i++) {
            float3 bulb = roomGarlandBulb(i).at;
            if (fabs(bulb.x - p.x) > kRoomBulbReach) { continue; }
            light.wires[i % 4] += 0.00085 * roomBulbLit(p, n, bulb, 0.00025, wrap, fade);
        }
    }
    float3 t = p - kRoomTree;
    if (length(t.xz) < roomTreeWide(t.y) + kRoomBulbReach) {
        int middle = int((t.y - kRoomTreeFoot - 0.02) / 1.62 * float(kRoomTreeBulbs));
        for (int i = max(middle - 30, 0); i <= min(middle + 30, kRoomTreeBulbs - 1); i++) {
            light.wires[i % 4] += 0.0016 * roomBulbLit(p, n, roomTreeBulb(i).at, 0.0008, wrap, 6.0);
        }
    }
    return light;
}

static float3 roomNormal(float3 p, bool isDecorated, float e) {
    float2 k = float2(1.0, -1.0);
    return normalize(k.xyy * roomNear(p + k.xyy * e, isDecorated).d
                     + k.yyx * roomNear(p + k.yyx * e, isDecorated).d
                     + k.yxy * roomNear(p + k.yxy * e, isDecorated).d
                     + k.xxx * roomNear(p + k.xxx * e, isDecorated).d);
}

// ---- One tile of it
//
//   0  the color of things, or how thick the glass of a bulb is, and how much of the fire they mirror
//   1  the fire's light: from the left, the middle and the right of it, and that of the candles
//   2  the light of the four wires, 1 for a bulb itself
//   3  the light of the window, and how much of the pixel looks into the firebox, how much out of the window and
//      how much is a bulb
//   4  at half the size: where in the fire a mirror looks, how blurred it is, and the light of the embers
//
// All but the last are square roots, because that is how the eye goes about the dark. Each is the average of
// all rays so far, so the next ones only need to know how many that were.
kernel void holidaysRoom(uint2 gid [[thread_position_in_grid]],
                         constant RoomOrder& order [[buffer(0)]],
                         texture2d<float, access::read_write> colors [[texture(0)]],
                         texture2d<float, access::read_write> fires [[texture(1)]],
                         texture2d<float, access::read_write> wires [[texture(2)]],
                         texture2d<float, access::read_write> rest [[texture(3)]],
                         texture2d<float, access::read_write> mirrors [[texture(4)]]) {
    uint2 pixel = order.corner + gid;
    if (pixel.x >= uint(order.canvas.x) || pixel.y >= uint(order.canvas.y)) { return; }
    bool isDecorated = order.decorations > 0.5;
    int before = int(order.before), rays = int(order.rays);
    float size = order.view.size.y / order.canvas.y;   // of a pixel at the fireplace

    float4 color = 0.0, fire = 0.0, wire = 0.0, other = 0.0;
    float3 mirror = 0.0;
    float mirrored = 0.0, embers = 0.0;
    RoomView view;
    float3 viewAt = 1e5, viewNormal = 0.0;

    // As far as the whole pixel gets without touching anything, all of its rays go together (cone marching).
    float start = 1.7;
    {
        float2 middle = float2(float(pixel.x) + 0.5, order.canvas.y - float(pixel.y) - 0.5);
        float3 way = hearthLook(order.view, middle / order.canvas);
        // In an upright window the floor comes closer than anything else does.
        if (way.y < 0.0) { start = min(start, 0.95 * kHearthEye.y / -way.y); }
        for (int i = 0; i < 160; i++) {
            float d = roomNear(kHearthEye + way * start, isDecorated).d - 1.5 * size;
            if (d < 0.5 * size || start > 6.5) { break; }
            start += d * 0.92;
        }
    }
    int taken = 0;
    bool isPlain = true;   // one face of one thing, so far
    float3 firstAt = 0.0, firstNormal = 0.0;
    int first = -1;
    // Half of the rays are plenty for a face of stone. Needles and edges get all of them, and two rays are
    // too few to tell.
    for (int s = before; s < before + rays && !(isPlain && taken * 2 >= rays && taken > 2); s++) {
        taken += 1;
        // M. Roberts' sequence, which fills a square evenly from the first number on.
        float2 in = fract(float2(0.7548777, 0.5698403) * float(s) + 0.5);
        float2 at = float2(float(pixel.x) + in.x, order.canvas.y - float(pixel.y) - in.y) / order.canvas;
        float3 way = hearthLook(order.view, at);

        float t = start;
        RoomNear near = {1.0, kRoomWall};
        for (int i = 0; i < 220; i++) {
            near = roomNear(kHearthEye + way * t, isDecorated);
            if (near.d < 0.22 * size) { break; }
            t += near.what == kRoomNeedle && near.d < 0.004 ? max(near.d, 0.8 * size) : near.d * 0.92;
            if (t > 7.0) { break; }
        }
        float3 p = kHearthEye + way * t;
        bool isFine = near.what == kRoomNeedle || near.what == kRoomLittleTree;
        float3 n = roomNormal(p, isDecorated, isFine ? 0.0004 : max(0.45 * size, 0.0004));
        if (dot(n, way) > 0.0) { n = normalize(n - 1.05 * way * dot(n, way)); }
        if (near.what == kRoomFloor) {
            // Where a groove is thinner than a pixel, a few rays see one of its sides and the next few don't.
            n = normalize(mix(n, float3(0.0, 1.0, 0.0), smoothstep(0.0007, 0.0014, size)));
        }
        if (taken == 1) { firstAt = p; firstNormal = n; first = near.what; }
        isPlain = isPlain && !isFine && near.what == first && near.what != kRoomBulb && near.what != kRoomBall
               && length(p - firstAt) < 5.0 * size && dot(n, firstNormal) > 0.8;
        RoomSkin skin = roomSkin(p, n, near.what);
        // Leaves see what the pixel sees, whichever way each of them is turned.
        if (length(p - viewAt) > (isFine ? 0.03 : 4.0 * size) || (!isFine && dot(n, viewNormal) < 0.9)) {
            viewAt = p;
            viewNormal = n;
            view = roomView(p, isFine ? normalize(float3(-way.x, 0.35, -way.z)) : n, isDecorated);
        }
        RoomLight light = roomLight(p, n, near.what, skin, view, isDecorated);

        float inside = 0.0;
        if (p.z < 0.0 && hearthOpening(kHearthEye.xy + way.xy * (kHearthEye.z / -way.z)) < 0.0) {
            inside = 1.0;
        }
        if (near.what == kRoomIron) { inside = 0.0; }
        float facing = saturate(1.0 + dot(n, way));
        float gloss = skin.gloss * mix(0.35, 1.6, facing * facing * facing);
        if (skin.gloss > 0.0) {
            float3 back = reflect(way, n);
            float3 hit = p + back * ((kHearthFireAt - p.z) / min(back.z, -1e-3));
            float3 front = p + back * (-p.z / min(back.z, -1e-3));
            // What blurs the fire in it blurs the edges of the opening as well.
            float blur = max(skin.rough * length(front - p), 1e-4);
            float sees = back.z < -0.02 ? 1.0 : 0.0;
            if (p.z > 0.0) { sees *= smoothstep(blur, -blur, hearthOpening(front.xy)); }
            sees *= smoothstep(-0.5 * blur, 0.5 * blur, front.y - kHearthFloor);
            if (near.what == kRoomFloor) {
                // Next to the slab the floor mirrors that.
                float over = p.y + back.y * (p.z - 0.44) / max(-back.z, 1e-3) - kHearthFloor;
                sees *= smoothstep(-0.055, 0.030, over);
            }
            // A round ball shows all of the room, and most of it is dark.
            if (sees > 0.0) {
                mirror += float3(hit.xy, skin.rough * length(hit - p));
                mirrored += 1.0;
            }
            gloss *= sees;
            if (near.what == kRoomBall && skin.rough == 0.0) {
                // As much of the fire as there is in one pixel of such a small mirror.
                int i;
                float round = roomBallAt(p, i).w;
                if (sees > 0.0) { mirror.z += 7.2 * size * length(hit - p) / round; }
                // The window and the bulbs around it are in there, too.
                light.window += 0.9 * smoothstep(0.90, 0.99,
                                                 dot(back, normalize(float3(-1.62, 0.34, -0.75))));
                for (int j = 0; j < kRoomGarlandBulbs + kRoomTreeBulbs; j++) {
                    float3 bulb = j < kRoomGarlandBulbs ? roomGarlandBulb(j).at
                                                        : roomTreeBulb(j - kRoomGarlandBulbs).at;
                    float far = length(bulb - p);
                    if (far > 0.30) { continue; }
                    light.wires[j % 4] += 0.6 * smoothstep(0.980, 0.997, dot(back, (bulb - p) / far));
                }
            }
        }
        // What isn't fire is as dark in here as the fire can make it, but coals and logs are drawn over it.
        bool isBulb = near.what == kRoomBulb;
        if (isBulb) { skin.color = float3(facing > 0.0 ? 1.0 - facing : 1.0); }
        color += float4(sqrt(skin.color), sqrt(gloss));
        fire += float4(sqrt(light.fire), sqrt(light.candles));
        embers += sqrt(min(light.embers, 1.0));
        wire += isBulb ? float4(0.0) : sqrt(min(light.wires, 0.80));
        if (isBulb) {
            // Which wire it is on: that of the nearest one.
            float best = 1e3;
            int which = 0;
            for (int i = 0; i < kRoomGarlandBulbs; i++) {
                float d = length(p - roomGarlandBulb(i).at);
                if (d < best) { best = d; which = i; }
            }
            for (int i = 0; i < kRoomTreeBulbs; i++) {
                float d = length(p - roomTreeBulb(i).at);
                if (d < best) { best = d; which = i; }
            }
            float4 one = 0.0;
            one[which % 4] = 1.0;
            wire += one;
        }
        other += float4(sqrt(light.window), inside, near.what == kRoomPane ? 1.0 : 0.0, isBulb ? 1.0 : 0.0);
    }
    float share = 1.0 / float(taken), much = float(taken) / float(before + taken);
    float noise = dithered(float2(pixel) + 0.5);
    color *= share, fire *= share, wire *= share, other *= share, embers *= share;
    if (before > 0) {
        color = mix(colors.read(pixel), color, much);
        fire = mix(fires.read(pixel), fire, much);
        wire = mix(wires.read(pixel), wire, much);
        other = mix(rest.read(pixel), other, much);
    }
    colors.write(color + noise, pixel);
    fires.write(fire + noise, pixel);
    wires.write(wire + noise * step(1e-4, wire), pixel);
    rest.write(other + float4(noise, 0.0, 0.0, 0.0), pixel);
    if ((pixel.x & 1) == 0 && (pixel.y & 1) == 0) {
        float4 seen = float4(mirrored > 0.0 ? mirror / mirrored : float3(0.0), embers);
        if (before > 0) {
            float4 old = mirrors.read(pixel / 2);
            // What sees nothing of the fire has nothing to say about where one would look.
            bool3 where = bool3(mirrored > 0.0), was = bool3(any(old.xyz != 0.0));
            seen = float4(select(old.xyz, mix(old.xyz, seen.xyz, select(float3(1.0), float3(much), was)), where),
                          mix(old.w, embers, much));
        }
        mirrors.write(seen, pixel / 2);
    }
}
