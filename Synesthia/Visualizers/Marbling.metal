#include "Shared.h"
#include "MildRed.h"

// Marbling: paint that floats on water, dropped on the beat and combed, bar by bar, as for the endpapers of
// old books. `MarblingBath` in Swift does the dropping and the combing, and hands over a list of all of it.
//
// Nothing here moves paint around. Every pixel goes back through the list, from the newest to the oldest, and
// undoes each of them for its own place: a comb that has pulled the paint along is pulled back, and where a
// drop has pushed everything aside the place moves toward the middle of it. Once it lies inside of a drop,
// that is its paint. The formulas are exact, so an edge is as sharp after ten combs as before the first (A.
// Jaffer, people.csail.mit.edu/jaffer/Marbling/Mathematics).
//
// Going all the way back would be too much for every pixel of every frame, and nearly all of it has come to
// rest. So that part is worked out once more now and then, into the sheet, and the picture only undoes what
// is still moving, most of it for one pixel in sixteen. The sheet doesn't hold colors, which would blur
// wherever the paint is still stretched. Each of its texels says which paint is there, which ones are to its
// two sides and exactly where the edges run, or, where there are too many of those, the paint at sixteen
// places in it.

constant int kMarblingGrain = 2;

/// One thing done to the bath, as `MarblingBath.Op` has it.
struct MarblingOp {
    float4 a, b, c, d;
};
static_assert(sizeof(MarblingOp) == 64, "MarblingOp must stay byte-identical to MarblingBath.Op");

constant int kMarblingDrop = 0;
constant int kMarblingFlecks = 1;
constant int kMarblingComb = 2;
constant int kMarblingCurls = 3;

/// The rest that the shaders get to know, as `MarblingBath.Frame` has it.
struct MarblingFrame {
    float2 page;     // half of it; its shorter side is 1
    float2 covers;   // half of what the sheet covers
    float count;     // how many ops there are …
    float live;      // … and where those begin that aren't in the sheet
    float drift;     // how far the water has moved …
    float sway;      // … and how much it does
};
static_assert(sizeof(MarblingFrame) == 32, "MarblingFrame must stay byte-identical to MarblingBath.Frame");

// Where the paint of a pixel came from, and how far from there that of its neighbors to the right and above
// did.
struct MarblingTrail {
    float2 p, dx, dy;
};

// ---- Paint

// A drop or a fleck, as seen from a place: from its middle, how far, and how large it is.
struct MarblingSpot {
    float2 away;
    float l, r;

    // How much further away it is from the next pixels.
    float2 slope(MarblingTrail t) const thread { return float2(dot(away, t.dx), dot(away, t.dy)) / l; }

    // Whether its rim is more than so many pixels away, at a glance.
    bool isFar(MarblingTrail t, float pixels) const thread {
        float gap = max(l - r, 0.0);
        return gap * gap > pixels * pixels * (dot(t.dx, t.dx) + dot(t.dy, t.dy));
    }
};

static inline MarblingSpot marblingSpot(float2 p, float2 middle, float r) {
    MarblingSpot s;
    s.away = p - middle;
    s.l = max(length(s.away), 1e-6);
    s.r = r;
    return s;
}

// Rows of cells that have flecks in them, and as many columns, as `MarblingBath.whisk` has it.
constant int kMarblingWhisk = 9;

// The fleck in whose cell this is. One of size 0 is none. They only lie on top of the paint: how much
// something so small pushes aside is more work than all the rest of it, and nobody sees it.
static inline MarblingSpot marblingFleck(float2 p, constant MarblingOp& op) {
    float2 along = op.c.xy, q = p - op.a.xy;
    int2 id = int2(floor(float2(dot(q, along), dot(q, float2(-along.y, along.x))) / op.b.x + 0.5));
    if (any(abs(id) > kMarblingWhisk / 2)) { return marblingSpot(p, op.a.xy, 0.0); }
    uint number = uint(id.x + kMarblingWhisk / 2 + kMarblingWhisk * (id.y + kMarblingWhisk / 2));
    // The bath knows which cells have one: 24 of them are in each of these.
    float cells = number < 24 ? op.c.z : number < 48 ? op.c.w : number < 72 ? op.d.y : op.d.w;
    float isThere = float((uint(cells) >> (number % 24)) & 1u);
    float4 dice = unpack_unorm4x8_to_float(scramble(number + 128 * uint(op.d.z)));
    // All of it stays in the cell, and a little away from the next one.
    float size = 0.34 * op.b.z * (0.25 + 0.75 * dice.w * dice.w);
    float2 m = (float2(id) + (dice.xy - 0.5) * (0.92 - 2.0 * size)) * op.b.x;
    float2 middle = op.a.xy + along * m.x + float2(-along.y, along.x) * m.y;
    return marblingSpot(p, middle, isThere * op.a.z * size * op.b.x);
}

// Undoes a drop if its rim is more than so many pixels away, and otherwise says that it isn't. This is what
// nearly every drop of the list does to nearly every pixel.
static inline bool marblingPasses(thread MarblingTrail& t, float2 middle, float r, float pixels) {
    float2 d = t.p - middle;
    float away = dot(d, d), square = r * r;
    float wide = pixels * pixels * (dot(t.dx, t.dx) + dot(t.dy, t.dy)), gap = away - square - wide;
    if (gap <= 0.0 || gap * gap <= 4.0 * square * wide) { return false; }
    float less = 1.0 / away, k = sqrt(1.0 - square * less), more = (1.0 / k - k) * less;
    t.p = middle + k * d;
    t.dx = k * t.dx + (more * dot(d, t.dx)) * d;
    t.dy = k * t.dy + (more * dot(d, t.dy)) * d;
    return true;
}

// The same from anywhere outside of it, or right on its rim for a place inside.
static inline MarblingTrail marblingPull(MarblingTrail t, MarblingSpot s) {
    float2 e = s.away / s.l;
    float l = max(s.l, s.r * 1.0001), was = sqrt(l * l - s.r * s.r);
    float k = was / l, q = l / max(was, 1e-7) - k;
    MarblingTrail u;
    u.p = t.p + e * (was - s.l);
    u.dx = k * t.dx + e * (q * dot(e, t.dx));
    u.dy = k * t.dy + e * (q * dot(e, t.dy));
    return u;
}

// Moves to what is left of a pixel once a drop has covered some of it, which lies outside of the drop. Its
// middle can be inside, and right at the rim the paint of a whole neighborhood has been pushed together.
static inline MarblingTrail marblingBeside(MarblingTrail t, thread MarblingSpot& s, float steep,
                                           float cover) {
    if (cover <= 0.0) { return t; }
    float2 way = s.slope(t) / steep, across = way.x * t.dx + way.y * t.dy;
    float l = s.r + 0.5 * steep * (1.0 - cover), further = l / s.l;
    t.p += s.away * (further - 1.0);
    t.dx -= cover * way.x * across;
    t.dy -= cover * way.y * across;
    s.away *= further;
    s.l = l;
    return t;
}

// ---- Tools

// Half as thick as a tine is.
constant float kMarblingTine = 0.005;

// How far away the nearest tine is, `d` to the side of one. There is one every `op.b.x`.
static inline float marblingTine(float d, constant MarblingOp& op) {
    float g = d * op.d.z;
    return (g - floor(g + 0.5)) * op.b.x;
}

// How far a comb has pulled the paint there, and how that changes to the side. Between two tines it feels
// both, and `op.d.y` is what is left of one at the next.
static inline float2 marblingTines(float d, constant MarblingOp& op) {
    float e = marblingTine(d, op), off = sqrt(e * e + kMarblingTine * kMarblingTine);
    float near = exp(-off * op.b.z), far = op.d.y / near;
    return op.b.y * float2(near + far, e / off * (far - near) * op.b.z);
}

// How much of its pull a row of tines has done at a place that it has passed by so much, and how that
// changes.
static inline float2 marblingPassed(float x, constant MarblingOp& op) {
    float s = saturate(x * op.b.w);
    return float2(s * s * (3.0 - 2.0 * s), 6.0 * s * (1.0 - s) * op.b.w);
}

// A row of tines that is drawn through all of the picture. While they are on their way they can sway from
// side to side, and with `d.x` every other one comes from the opposite edge.
static inline MarblingTrail marblingComb(MarblingTrail t, constant MarblingOp& op) {
    float2 m = op.a.xy, n = float2(-m.y, m.x);
    float sway = op.c.x, waves = op.c.y, phase = op.c.z;
    float along = dot(t.p, m), across = dot(t.p, n) - op.c.w;
    float2 dAlong = float2(dot(t.dx, m), dot(t.dy, m)), dAcross = float2(dot(t.dx, n), dot(t.dy, n));
    float c, s;
    if (sway != 0.0) {
        s = sincos(waves * along + phase, c);
        across -= sway * s;
        dAcross -= sway * waves * c * dAlong;
    }

    float2 pull = marblingTines(across, op), passed = marblingPassed(op.a.z - along, op);
    float was = along - pull.x * passed.x;
    float2 dWas = dAlong * (1.0 + pull.x * passed.y) - passed.x * pull.y * dAcross;
    if (op.d.x > 0.5) {
        pull = marblingTines(across + 0.5 * op.b.x, op);
        passed = marblingPassed(op.a.z + along, op);
        was += pull.x * passed.x;
        dWas += pull.x * passed.y * dAlong + passed.x * pull.y * dAcross;
    }
    if (sway != 0.0) {
        s = sincos(waves * was + phase, c);
        across += sway * s;
        dAcross += sway * waves * c * dWas;
    }
    across += op.c.w;
    MarblingTrail u;
    u.p = m * was + n * across;
    u.dx = m * dWas.x + n * dAcross.x;
    u.dy = m * dWas.y + n * dAcross.y;
    return u;
}

// What a needle leaves that goes around a place: at its middle everything has turned by `angle`, and nothing
// beyond `size`.
static inline MarblingTrail marblingTurn(MarblingTrail t, float2 middle, float size, float angle) {
    float2 d = t.p - middle;
    float l = length(d);
    if (l >= size || angle == 0.0) { return t; }
    float x = 1.0 - l / size;
    float turned = -angle * x * x, more = 2.0 * angle * x / size;
    float c;
    float s = sincos(turned, c);
    float2 e = d / max(l, 1e-6);
    MarblingTrail u;
    float2 r = float2(c * d.x - s * d.y, s * d.x + c * d.y), side = float2(-r.y, r.x);
    u.p = middle + r;
    u.dx = float2(c * t.dx.x - s * t.dx.y, s * t.dx.x + c * t.dx.y) + side * (more * dot(e, t.dx));
    u.dy = float2(c * t.dy.x - s * t.dy.y, s * t.dy.x + c * t.dy.y) + side * (more * dot(e, t.dy));
    return u;
}

// Rows of them, and the next row begins once a comb of so many needles gets there.
static inline MarblingTrail marblingCurls(MarblingTrail t, constant MarblingOp& op) {
    float2 m = op.a.xy, n = float2(-m.y, m.x);
    float cell = op.b.x;
    float2 g = float2(dot(t.p, m), dot(t.p, n) - op.c.w) * op.d.z;
    float row = floor(g.x + 0.5);
    float off = fract(0.5 * row);
    float2 middle = float2(row, floor(g.y - off + 0.5) + off) * cell;
    float size = 0.5 * cell * op.c.x;
    float angle = op.b.y * marblingPassed(op.a.z - middle.x, op).x;
    if (op.c.y > 0.5 && fract(0.5 * row) > 0.25) { angle = -angle; }
    return marblingTurn(t, m * middle.x + n * (middle.y + op.c.w), size, angle);
}

static inline MarblingTrail marblingUndo(MarblingTrail t, constant MarblingOp& op, int kind) {
    if (kind == kMarblingComb) { return marblingComb(t, op); }
    if (kind == kMarblingCurls) { return marblingCurls(t, op); }
    return marblingTurn(t, op.a.xy, op.b.x, op.a.z);
}

// Undoes this op, unless it is paint and this place lies in it or closer than so many pixels to its rim.
static inline bool marblingMeets(thread MarblingTrail& t, thread MarblingSpot& s, constant MarblingOp& op,
                                 int kind, float pixels) {
    if (kind == kMarblingDrop) {
        if (op.a.z <= 0.0 || marblingPasses(t, op.a.xy, op.a.z, pixels)) { return false; }
        s = marblingSpot(t.p, op.a.xy, op.a.z);
        return true;
    }
    if (kind > kMarblingFlecks) {
        t = marblingUndo(t, op, kind);
        return false;
    }
    // Most of the picture lies beyond all flecks of this op.
    float2 off = t.p - op.a.xy;
    float reach = op.b.y + op.b.x;
    if (dot(off, off) > reach * reach) { return false; }
    s = marblingFleck(t.p, op);
    return s.r > 0.0 && !s.isFar(t, pixels);
}

// ---- The sheet

// Threads in a threadgroup, each with a texel: `MarblingVisualizer.crew` by as many.
constant uint kMarblingCrew = 256;

// How far from its middle a texel looks for edges, in texels.
constant float kMarblingLook = 2.0;

// As far as this it has to be right, because the pixels between it and the next one look at both.
constant float kMarblingClose = 1.1;

// So many texels of a sheet can say more than that, as `MarblingVisualizer.closeUps` has it.
constant uint kMarblingCloseUps = 1 << 20;

// The edges close to a texel: the nearest one, and the nearest on the other side.
struct MarblingEdges {
    float2 way;
    float near, far;
    short beyond, behind;
    // There are more of them than these two can say.
    bool isCrowd;

    // An edge `d` texels away, and how wide the paint is that begins there.
    void see(float d, float2 toward, int paint, float wide) thread {
        if (d >= kMarblingLook) { return; }
        float side = dot(toward, way);
        bool isThird = near < kMarblingClose && side > -0.8;
        isCrowd = isCrowd || (d < kMarblingClose && (wide + d < kMarblingClose || isThird));
        if (d < near) {
            if (side < -0.3) {
                far = near;
                behind = beyond;
            } else if (side < 0.5) {
                far = kMarblingLook;
            }
            near = d;
            way = toward;
            beyond = paint;
        } else if (d < far && side < -0.3) {
            far = d;
            behind = paint;
        }
    }
};

// In which direction a step of one pixel goes furthest over there, and how far: that is where stripes are
// narrowest.
static inline float3 marblingLongest(MarblingTrail t) {
    float most = dot(t.dx, t.dx), both = dot(t.dx, t.dy), least = dot(t.dy, t.dy);
    float apart = 0.5 * (most - least), root = sqrt(apart * apart + both * both);
    float2 way = apart > 0.0 ? float2(apart + root, both) : float2(both, root - apart);
    float size = length(way);
    return float3(size > 0.0 ? way / size : float2(1.0, 0.0), sqrt(0.5 * (most + least) + root));
}

static inline int marblingRing(constant MarblingOp& op, int i) { return int(i < 4 ? op.c[i] : op.d.x); }

// The paint at a place, by the ops below `from`, and how many texels there are to the next edge at least.
// Nobody has dropped any there: the paper.
struct MarblingPatch {
    int paint;
    float clear;
};

static inline MarblingPatch marblingPatch(MarblingTrail t, constant MarblingOp* ops, int from) {
    MarblingPatch patch;
    patch.clear = kMarblingLook;
    for (int i = from; i >= 0; i--) {
        constant MarblingOp& op = ops[i];
        int kind = int(op.a.w);
        MarblingSpot s;
        if (!marblingMeets(t, s, op, kind, 1.0)) { continue; }
        bool isDrop = kind == kMarblingDrop;
        if (s.l >= s.r) {
            patch.clear = min(patch.clear, (s.l - s.r) / max(length(s.slope(t)), 1e-9));
            if (isDrop) { t = marblingPull(t, s); }
            continue;
        }
        int ring = 0;
        while (isDrop && ring < 4 && s.l < s.r * op.b[ring]) { ring++; }
        float gap = (ring > 0 ? s.r * op.b[ring - 1] : s.r) - s.l;
        if (isDrop && ring < 4 && op.b[ring] > 0.0) { gap = min(gap, s.l - s.r * op.b[ring]); }
        patch.clear = min(patch.clear, gap / marblingLongest(t).z);
        patch.paint = isDrop ? marblingRing(op, ring) : int(op.d.x);
        return patch;
    }
    patch.paint = 0;
    return patch;
}

// The paint at a place and nothing else.
static inline uint marblingPaint(float2 p, constant MarblingOp* ops, int from) {
    MarblingTrail t;
    t.p = p;
    t.dx = t.dy = 0.0;
    for (int i = from; i >= 0; i--) {
        constant MarblingOp& op = ops[i];
        int kind = int(op.a.w);
        MarblingSpot s;
        if (!marblingMeets(t, s, op, kind, 0.0)) { continue; }
        if (kind != kMarblingDrop) { return uint(op.d.x); }
        int ring = 0;
        while (ring < 4 && s.l < s.r * op.b[ring]) { ring++; }
        return uint(marblingRing(op, ring));
    }
    return 0;
}

// A texel and what is known about it so far.
struct MarblingTexel {
    // Where the first edge came close, and at which op. That is far down the list as a rule, and whoever
    // looks around later begins there.
    MarblingTrail start;
    // Half a texel beyond the rim of the drop that it lies in, which way that is, how far away the rim is,
    // and what comes beneath that drop.
    MarblingTrail beside;
    float2 outward;
    float gap;
    MarblingEdges edges;
    short from, beneath, paint;
};
static_assert(sizeof(MarblingTexel) == 96, "MarblingVisualizer.draw makes room for this many bytes");

// Goes down the list until it is inside of a drop, and collects the edges that come close on the way.
static inline MarblingTexel marblingLands(MarblingTrail t, constant MarblingOp* ops, int from) {
    MarblingTexel texel;
    texel.start = texel.beside = t;
    texel.outward = 0.0;
    texel.gap = kMarblingLook;
    texel.from = texel.beneath = -1;
    texel.paint = 0;
    MarblingEdges edges;
    edges.way = 0.0;
    edges.near = edges.far = kMarblingLook;
    edges.beyond = edges.behind = 0;
    edges.isCrowd = false;
    for (int i = from; i >= 0; i--) {
        constant MarblingOp& op = ops[i];
        int kind = int(op.a.w);
        MarblingSpot s;
        if (!marblingMeets(t, s, op, kind, kMarblingLook)) { continue; }
        bool isDrop = kind == kMarblingDrop;
        if (edges.near >= kMarblingLook) {
            texel.start = t;
            texel.from = i;
        }
        float2 slope = s.slope(t);
        float steep = max(length(slope), 1e-9);
        float2 outward = slope / steep;
        int outer = isDrop ? marblingRing(op, 0) : int(op.d.x);
        bool hasRings = isDrop && op.b.x > 0.0;
        if (s.l >= s.r) {
            edges.see((s.l - s.r) / steep, -outward, outer, s.r * (hasRings ? 1.0 - op.b.x : 2.0) / steep);
            if (isDrop) { t = marblingPull(t, s); }
            continue;
        }
        // Inside of it. The ring it lies in, and what is next to that.
        int ring = 0;
        while (hasRings && ring < 4 && s.l < s.r * op.b[ring]) { ring++; }
        int paint = isDrop ? marblingRing(op, ring) : outer;
        if (hasRings && ring < 4 && op.b[ring] > 0.0) {
            float next = ring < 3 ? op.b[ring + 1] : 0.0;
            edges.see((s.l - s.r * op.b[ring]) / steep, -outward, marblingRing(op, ring + 1),
                      s.r * (next > 0.0 ? op.b[ring] - next : 2.0 * op.b[ring]) / steep);
        }
        // A drop that has been drawn out to a thread is as far away from its edge along the thread as one
        // likes, and in the middle of it that is where `slope` points. There it is only certain that the edge
        // isn't closer than this.
        float rim = ring > 0 ? s.r * op.b[ring - 1] : s.r;
        float3 longest = marblingLongest(t);
        if (rim - s.l < kMarblingLook * longest.z) {
            if (steep < 0.7 * longest.z) {
                edges.see((rim - s.l) / longest.z, longest.xy, paint, 0.0);
            } else if (ring > 0) {
                float before = ring > 1 ? s.r * op.b[ring - 2] : s.r;
                edges.see((rim - s.l) / steep, outward, marblingRing(op, ring - 1), (before - rim) / steep);
            } else if (rim - s.l < kMarblingLook * steep) {
                texel.outward = outward;
                texel.gap = (rim - s.l) / steep;
                float further = (s.r + 0.5 * steep) / s.l;
                texel.beside = t;
                texel.beside.p += s.away * (further - 1.0);
                s.away *= further;
                s.l *= further;
                if (isDrop) { texel.beside = marblingPull(texel.beside, s); }
                texel.beneath = i - 1;
            }
        }
        texel.paint = paint;
        break;
    }
    texel.edges = edges;
    return texel;
}

// Where in a texel each of the places of its close-up is.
static inline float2 marblingPlace(uint i) {
    float2 cell = float2(i & 3u, i >> 2);
    return (cell + (cell.yx + 0.5) / 4.0) / 4.0 - 0.5;
}

// A strip of the sheet, from row `first` on. All of a threadgroup goes down the list once. Many of its
// texels have to go again, to see what lies beyond an edge or for a close-up, and those lie here and there.
// Side by side with the others they would keep all of them waiting, which took twice as long. So they are
// put on lists, and the whole threadgroup shares what is on those.
[[max_total_threads_per_threadgroup(kMarblingCrew)]]
kernel void marblingSheetKernel(constant MarblingFrame& f [[buffer(0)]],
                                constant MarblingOp* ops [[buffer(1)]],
                                constant uint& first [[buffer(2)]],
                                constant float2& covers [[buffer(3)]],
                                device uint2* closeUps [[buffer(4)]],
                                device atomic_uint& taken [[buffer(5)]],
                                texture2d<uint, access::write> sheet [[texture(0)]],
                                threadgroup MarblingTexel* texels [[threadgroup(0)]],
                                threadgroup atomic_uint* cells [[threadgroup(1)]],
                                threadgroup ushort* list [[threadgroup(2)]],
                                uint2 at [[thread_position_in_grid]],
                                uint2 crew [[threads_per_threadgroup]],
                                uint me [[thread_index_in_threadgroup]]) {
    threadgroup atomic_uint waiting[2];
    if (me == 0) {
        atomic_store_explicit(&waiting[0], 0, memory_order_relaxed);
        atomic_store_explicit(&waiting[1], 0, memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    at.y += first;
    float2 size = float2(sheet.get_width(), sheet.get_height());
    MarblingTrail t;
    t.p = ((float2(at) + 0.5) / size * 2.0 - 1.0) * covers;
    t.dx = float2(2.0 * covers.x / size.x, 0.0);
    t.dy = float2(0.0, 2.0 * covers.y / size.y);
    texels[me] = marblingLands(t, ops, int(f.live) - 1);
    if (texels[me].gap < kMarblingLook) {
        list[atomic_fetch_add_explicit(&waiting[0], 1, memory_order_relaxed)] = me;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // What lies beyond, half a texel after the edge.
    if (me < atomic_load_explicit(&waiting[0], memory_order_relaxed)) {
        threadgroup MarblingTexel& texel = texels[list[me]];
        MarblingPatch patch = marblingPatch(texel.beside, ops, texel.beneath);
        MarblingEdges edges = texel.edges;
        edges.see(texel.gap, texel.outward, patch.paint, patch.clear < 0.5 ? 0.0 : kMarblingLook);
        texel.edges = edges;
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    // Two edges don't say enough where there are stripes that are narrower than a texel. Such a texel gets a
    // close-up: the paint at sixteen places in it, no two of them in a row or in a column.
    if (texels[me].edges.isCrowd) {
        list[atomic_fetch_add_explicit(&waiting[1], 1, memory_order_relaxed)] = me;
    }
    atomic_store_explicit(&cells[2 * me], 0, memory_order_relaxed);
    atomic_store_explicit(&cells[2 * me + 1], 0, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    uint places = 16 * atomic_load_explicit(&waiting[1], memory_order_relaxed);
    for (uint i = me; i < places; i += crew.x * crew.y) {
        uint which = list[i / 16], place = i & 15u;
        MarblingTrail start = texels[which].start;
        float2 off = marblingPlace(place);
        uint paint = marblingPaint(start.p + off.x * start.dx + off.y * start.dy, ops, texels[which].from);
        atomic_fetch_or_explicit(&cells[2 * which + (place >> 3)], paint << (4 * (place & 7u)),
                                 memory_order_relaxed);
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);

    MarblingEdges edges = texels[me].edges;
    uint paint = uint(texels[me].paint);
    if (edges.isCrowd) {
        uint2 cell = uint2(atomic_load_explicit(&cells[2 * me], memory_order_relaxed),
                           atomic_load_explicit(&cells[2 * me + 1], memory_order_relaxed));
        // Often two edges say the same after all.
        int others = 0;
        for (uint i = 0; i < 16; i++) {
            float off = dot(edges.way, marblingPlace(i));
            uint here = off > edges.near ? uint(edges.beyond) : -off > edges.far ? uint(edges.behind) : paint;
            others += here != ((cell[i >> 3] >> (4 * (i & 7u))) & 15u);
        }
        if (others > 1) {
            uint number = atomic_fetch_add_explicit(&taken, 1, memory_order_relaxed);
            if (number < kMarblingCloseUps) {
                closeUps[number] = cell;
                sheet.write(uint4(number, 0, 0, 0), at);
                return;
            }
        }
    }
    // The way is a place on the rim of a square that stands on its corner, which needs no sine to read.
    float corner = edges.way.x / max(fabs(edges.way.x) + fabs(edges.way.y), 1e-6);
    uint turned = uint((edges.way.y < 0.0 ? 3.0 + corner : 1.0 - corner) * 64.0 + 0.5) & 255u;
    uint near = uint(saturate(edges.near / kMarblingLook) * 63.0 + 0.5);
    // A texel without a far edge is the number of a close-up.
    uint far = uint(saturate(edges.far / kMarblingLook) * 62.0 + 1.5);
    uint beyond = near == 63u ? paint : uint(edges.beyond);
    uint behind = far == 63u ? paint : uint(edges.behind);
    uint three = paint | beyond << 4 | behind << 8;
    sheet.write(uint4(three | turned << 12 | near << 20 | far << 26, 0, 0, 0), at);
}

// What a texel knows about the edges near it.
struct MarblingLines {
    half2 way, edges;

    MarblingLines(uint texel) thread {
        half turned = half(ushort((texel >> 12) & 255u)) / 64.0h, corner = fabs(turned - 2.0h) - 1.0h;
        way = normalize(half2(corner, turned < 2.0h ? 1.0h - fabs(corner) : fabs(corner) - 1.0h));
        half2 steps = half2(ushort2(uint2(texel >> 20, texel >> 26) & 63u));
        edges = half2(steps.x / 63.0h, (steps.y - 1.0h) / 62.0h) * half(kMarblingLook);
    }

    // How much of a pixel lies beyond the one, and how much beyond the other. `wide` is the pixel by itself.
    half2 beyond(half2 from, half wide) const thread {
        half off = dot(way, from);
        half2 much = saturate((half2(off, -off) - edges) * wide + 0.5h);
        return half2(much.x, min(much.y, 1.0h - much.x));
    }
};

// Where stripes are narrower than a texel: sixteen places in the pixel, no two of them in a row or a column.
// All of them are in the same four texels, `p` away from the corner of the first one.
static inline half3 marblingCloseUp(uint4 four, device const uint2* closeUps, constant float4* paints,
                                    half2 p, half2 along, half2 narrow) {
    // `gather` begins at the upper left and goes around.
    const uint texels[4] = {four.w, four.z, four.x, four.y};
    uint2 cells[4];
    half4 lines[4];
    for (int i = 0; i < 4; i++) {
        bool isClose = texels[i] >> 20 == 0u;
        cells[i] = isClose ? closeUps[texels[i]] : uint2(0);
        MarblingLines edges(texels[i]);
        lines[i] = isClose ? half4(0.0h) : half4(edges.way, edges.edges);
    }
    half3 color = 0.0h;
    for (uint i = 0; i < 16; i++) {
        half2 off = (half2(ushort2(i, reverse_bits(i) >> 28)) + 0.5h) / 16.0h - 0.5h;
        half2 at = clamp(p + off.x * along + off.y * narrow, 0.0h, 1.999h), corner = floor(at);
        int which = int(corner.x) + 2 * int(corner.y);
        ushort2 place = ushort2(4.0h * (at - corner));
        half away = dot(lines[which].xy, at - corner - 0.5h);
        uint close = cells[which][place.y >> 1] >> (4 * (place.x + 4 * (place.y & 1)));
        uint wide = texels[which] >> (away > lines[which].z ? 4 : -away > lines[which].w ? 8 : 0);
        color += half3(paints[(texels[which] >> 20 == 0u ? close : wide) & 15u].rgb);
    }
    return color / 16.0h;
}

// The color at a place on the sheet, in texels. Each of the four texels around it knows the edges near it as
// straight lines, so they are as sharp as the pixel is small. Of that, `along` is its longer side, and
// `narrow` how much shorter the other one is.
static inline half3 marblingTexels(texture2d<uint> sheet, device const uint2* closeUps,
                                   constant float4* paints, float2 p, float2 along, float2 narrow) {
    constexpr sampler nearest(coord::pixel, filter::nearest, address::clamp_to_edge);
    float2 at = p - 0.5, corner = floor(at);
    half2 f = half2(at - corner);
    uint4 four = sheet.gather(nearest, corner + 1.0);
    // No edge anywhere near.
    if (all(four == four.x) && four.x >> 20 == 4095u) { return half3(paints[four.x & 15u].rgb); }
    if (any(four >> 20 == 0u)) {
        return marblingCloseUp(four, closeUps, paints, f + 0.5h, half2(along), half2(narrow));
    }
    const half2 places[4] = {half2(0.0h, 1.0h), half2(1.0h, 1.0h), half2(1.0h, 0.0h), half2(0.0h, 0.0h)};
    half3 color = 0.0h;
    for (int i = 0; i < 4; i++) {
        uint texel = four[i];
        half2 from = f - places[i], weight = 1.0h - fabs(from);
        half share = weight.x * weight.y;
        half3 here = half3(paints[texel & 15u].rgb), beside = half3(paints[(texel >> 4) & 15u].rgb);
        half3 third = half3(paints[(texel >> 8) & 15u].rgb);
        MarblingLines lines(texel);
        half2 step = half2(dot(lines.way, half2(along)), dot(lines.way, half2(narrow)));
        half2 much = lines.beyond(from, 1.0h / max(length(step), 0.15h));
        color += share * (here + much.x * (beside - here) + much.y * (third - here));
    }
    return color;
}

// The same for a pixel of any shape. Where a comb is at work it can be many texels long, and asks several
// times.
static inline half3 marblingSheet(texture2d<uint> sheet, device const uint2* closeUps,
                                  constant float4* paints, MarblingTrail t) {
    float xx = t.dx.x * t.dx.x + t.dy.x * t.dy.x, yy = t.dx.y * t.dx.y + t.dy.y * t.dy.y;
    float xy = t.dx.x * t.dx.y + t.dy.x * t.dy.y, apart = 0.5 * (xx - yy);
    float root = sqrt(apart * apart + xy * xy), most = 0.5 * (xx + yy) + root;
    float2 along = t.dx, narrow = t.dy;
    int looks = 1;
    if (most > 2.2) {
        float2 way = apart > 0.0 ? float2(apart + root, xy) : float2(xy, root - apart);
        float size = length(way), longer = sqrt(most), shorter = sqrt(max(most - 2.0 * root, 0.0));
        way = size > 1e-6 ? way / size : float2(1.0, 0.0);
        looks = min(int(ceil(longer / 1.6)), 6);
        along = way * (longer / float(looks));
        narrow = float2(-way.y, way.x) * shorter;
    }
    half3 color = 0.0h;
    float2 at = t.p - along * (0.5 * float(looks - 1));
    for (int i = 0; i < looks; i++) {
        color += marblingTexels(sheet, closeUps, paints, at + along * float(i), along, narrow);
    }
    return color / half(looks);
}

// ---- The paper

// K. Perlin's noise, because value noise is a weave when it lies this close.
static inline float marblingNoise(float2 p) {
    float2 i = floor(p), f = p - i, w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float corner[4];
    for (int k = 0; k < 4; k++) {
        float2 at = float2(k & 1, k >> 1);
        float angle = 6.2831853 * scatter(int2(i + at));
        corner[k] = dot(float2(cos(angle), sin(angle)), f - at);
    }
    return mix(mix(corner[0], corner[1], w.x), mix(corner[2], corner[3], w.x), w.y);
}

// How the paper takes the paint: its tooth, its fibers and the clouds in the pulp.
static inline float3 marblingPulp(float2 p) {
    float tooth = marblingNoise(rot2(p, 0.5) / 2.3) + 0.8 * marblingNoise(rot2(p, 1.3) / 4.1 + 70.0) +
                  0.6 * marblingNoise(rot2(p, 2.4) / 8.7 + 31.0);
    // Threads that lie every which way: where a drawn out noise passes zero.
    float fibers = 0.0;
    for (int i = 0; i < 5; i++) {
        float2 q = rot2(p, 0.35 + 0.63 * float(i));
        q += 9.0 * float2(marblingNoise(q / 90.0 + 11.0 * float(i)), marblingNoise(q / 70.0 + 5.0));
        float n = marblingNoise(float2(q.x / 75.0, q.y / 11.0) + 37.0 * float(i));
        float fiber = 1.0 - smoothstep(0.0, 0.055, fabs(n));
        fibers = max(fibers, fiber * smoothstep(0.05, 0.4, marblingNoise(q / 60.0 + 3.0)));
    }
    float clouds = marblingNoise(p / 210.0) + 0.6 * marblingNoise(rot2(p, 0.8) / 74.0) +
                   0.4 * marblingNoise(rot2(p, 1.9) / 31.0);
    return float3(saturate(0.5 + 0.5 * tooth), fibers, saturate(0.5 + 0.6 * clouds));
}

// Once for a tile. Its last rows and columns go over into the first ones of the next.
kernel void marblingPaperKernel(texture2d<float, access::write> paper [[texture(0)]],
                                uint2 at [[thread_position_in_grid]]) {
    float2 p = float2(at) + 0.5, size = float2(paper.get_width(), paper.get_height());
    float2 next = smoothstep(size - 160.0, size, p);
    float3 pulp = marblingPulp(p);
    if (next.x > 0.0) { pulp = mix(pulp, marblingPulp(p - float2(size.x, 0.0)), next.x); }
    if (next.y > 0.0) {
        float3 below = marblingPulp(p - float2(0.0, size.y));
        if (next.x > 0.0) { below = mix(below, marblingPulp(p - size), next.x); }
        pulp = mix(pulp, below, next.y);
    }
    paper.write(float4(pulp, 1.0), at);
}

// ---- What one sees

// The place of a pixel on the water, which never stands quite still.
static inline MarblingTrail marblingBegins(float2 at, constant MarblingFrame& f, float pixel) {
    float2 moves = float2(sin(1.7 * at.y + f.drift) + sin(2.9 * at.x - 1.3 * f.drift + 1.0),
                          sin(1.9 * at.x + 1.1 * f.drift + 2.0) + sin(2.7 * at.y + 0.8 * f.drift + 4.0));
    MarblingTrail t;
    t.p = at + (0.012 + 0.012 * f.sway) * moves;
    t.dx = float2(pixel, 0.0);
    t.dy = float2(0.0, pixel);
    return t;
}

// The same place on the sheet, in texels.
static inline MarblingTrail marblingOnSheet(MarblingTrail t, constant MarblingFrame& f, float2 size) {
    float2 scale = 0.5 * size / f.covers;
    t.p = (t.p + f.covers) * scale;
    t.dx *= scale;
    t.dy *= scale;
    return t;
}

// Pixels from one knot of the net to the next, as in `MarblingVisualizer.mesh`.
constant float kMarblingMesh = 4.0;

// What a knot can say in place of where on the sheet it is, less the number of a paint in the first case.
constant float kMarblingAllOf = -100.0;
constant float kMarblingAlone = -1000.0;

// Whether a tine that is only a few pixels thick comes close to this place.
static inline bool marblingSplits(MarblingTrail t, constant MarblingOp& op) {
    float2 m = op.a.xy, n = float2(-m.y, m.x);
    float c, s = sincos(op.c.y * dot(t.p, m) + op.c.z, c);
    float2 way = n - op.c.x * op.c.y * c * m;
    float pixel = length(float2(dot(t.dx, way), dot(t.dy, way)));
    if (2.5 * pixel < kMarblingTine) { return false; }
    float off = fabs(marblingTine(dot(t.p, n) - op.c.w - op.c.x * s, op));
    if (op.d.x > 0.5) { off = min(off, 0.5 * op.b.x - off); }
    return off < kMarblingMesh * pixel;
}

// Where no edge is near, what has happened to one pixel has happened to the next one too, and hardly any
// differently. So it is only worked out for one in sixteen: the knots of a net over the picture. Each of
// them says where on the sheet its paint is, or which paint it is where a new drop covers everything around,
// or that an edge that isn't on the sheet is close by, and that the pixels have to go down the list alone.
static inline uint4 marblingKnot(float2 at, float2 resolution, constant MarblingFrame& f,
                                 constant MarblingOp* ops, float2 size) {
    float2 place = (at * kMarblingMesh / resolution * 2.0 - 1.0) * f.page;
    MarblingTrail t = marblingBegins(place, f, 2.0 * f.page.y / resolution.y);
    // Every pixel of a mesh is closer than this to one of its knots.
    const float close = 0.71 * kMarblingMesh + 1.0;
    float says = 0.0;
    for (int i = int(f.count) - 1; i >= int(f.live) && says == 0.0; i--) {
        constant MarblingOp& op = ops[i];
        int kind = int(op.a.w);
        MarblingSpot s;
        if (kind == kMarblingComb && marblingSplits(t, op)) {
            says = kMarblingAlone;
        } else if (marblingMeets(t, s, op, kind, close)) {
            says = kMarblingAlone;
            if (kind != kMarblingDrop || s.l > s.r) { break; }
            int ring = 0;
            while (ring < 4 && s.l < s.r * op.b[ring]) { ring++; }
            float gap = (ring > 0 ? s.r * op.b[ring - 1] : s.r) - s.l;
            if (ring < 4 && op.b[ring] > 0.0) { gap = min(gap, s.l - s.r * op.b[ring]); }
            if (gap > close * marblingLongest(t).z) { says = kMarblingAllOf - float(marblingRing(op, ring)); }
        }
    }
    if (any(fabs(t.p) > f.covers - 0.02)) { says = min(says, kMarblingAlone); }
    t = marblingOnSheet(t, f, size);
    if (says < 0.0) { t.p = says; }
    return uint4(as_type<uint2>(t.p), as_type<uint>(half2(t.dx)), as_type<uint>(half2(t.dy)));
}

kernel void marblingNetKernel(constant VizUniforms& u [[buffer(0)]],
                              constant MarblingFrame& f [[buffer(1)]],
                              constant MarblingOp* ops [[buffer(2)]],
                              texture2d<uint> sheet [[texture(0)]],
                              texture2d<uint, access::write> net [[texture(1)]],
                              uint2 at [[thread_position_in_grid]]) {
    float2 size = float2(sheet.get_width(), sheet.get_height());
    net.write(marblingKnot(float2(at), u.resolution, f, ops, size), at);
}

// The same for a place between four of them, from the lower left to the upper right. With half of how it goes
// on from each knot, their sum is right for everything that bends evenly.
static inline MarblingTrail marblingBetween(uint4 a, uint4 b, uint4 c, uint4 d, float2 place) {
    const uint4 knots[4] = {a, b, c, d};
    MarblingTrail t;
    t.p = t.dx = t.dy = 0.0;
    float says = 0.0;
    for (int i = 0; i < 4; i++) {
        float2 p = as_type<float2>(knots[i].xy);
        float2 off = place - float2(i & 1, i >> 1), weight = 1.0 - fabs(off);
        float2 dx = float2(as_type<half2>(knots[i].z)), dy = float2(as_type<half2>(knots[i].w));
        float share = weight.x * weight.y;
        t.p += share * (p + 0.5 * kMarblingMesh * (off.x * dx + off.y * dy));
        t.dx += share * dx;
        t.dy += share * dy;
        says = min(says, p.x);
    }
    if (says < 0.0) { t.p = says; }
    return t;
}

// Goes down the list as far as the sheet, adds the paint that lies in this pixel on the way there, and says
// how much of the pixel is left for the sheet.
static inline float marblingAlone(thread MarblingTrail& t, float pixel, constant MarblingFrame& f,
                                  constant MarblingOp* ops, constant float4* paints, float2 size,
                                  thread float3& color) {
    float open = 1.0;
    int live = int(f.live);
    for (int i = int(f.count) - 1; i >= -1; i--) {
        // Whatever comes from beyond the sheet goes on through the list.
        if (i == live - 1 && all(fabs(t.p) < f.covers - 1.5 * pixel)) {
            t = marblingOnSheet(t, f, size);
            return open;
        }
        if (i < 0) { break; }
        constant MarblingOp& op = ops[i];
        int kind = int(op.a.w);
        bool isDrop = kind == kMarblingDrop;
        if (isDrop) {
            // Seen from afar a drop hardly changes how wide a pixel is.
            float2 d = t.p - op.a.xy;
            float away = dot(d, d), square = op.a.z * op.a.z;
            if (away > 9.0 * square) {
                t.p = op.a.xy + d * sqrt(1.0 - square / away);
                continue;
            }
        }
        MarblingSpot s;
        if (!marblingMeets(t, s, op, kind, 0.5)) { continue; }
        float steep = max(length(s.slope(t)), 1e-9), sharp = 1.0 / steep;
        float cover = saturate(0.5 - (s.l - s.r) * sharp);
        if (cover > 0.0) {
            float3 here = paints[int(isDrop ? op.c.x : op.d.x)].rgb;
            if (isDrop) {
                for (int ring = 0; ring < 4 && op.b[ring] > 0.0; ring++) {
                    float within = saturate(0.5 - (s.l - s.r * op.b[ring]) * sharp);
                    if (within <= 0.0) { break; }
                    here = mix(here, paints[marblingRing(op, ring + 1)].rgb, within);
                }
            }
            color += open * cover * here;
            open *= 1.0 - cover;
            if (open < 0.004) { return 0.0; }
            if (isDrop) { t = marblingBeside(t, s, steep, cover); }
        }
        if (isDrop) { t = marblingPull(t, s); }
    }
    color += open * paints[0].rgb;
    return 0.0;
}

// The color of a pixel, before the paper.
static inline float3 marblingPainted(float2 uv, constant VizUniforms& u, constant MarblingFrame& f,
                                     constant MarblingOp* ops, constant float4* paints,
                                     device const uint2* closeUps, texture2d<uint> sheet,
                                     texture2d<uint> net) {
    float2 at = uv * u.resolution / kMarblingMesh;
    uint2 knot = uint2(at);
    MarblingTrail t = marblingBetween(net.read(knot), net.read(knot + uint2(1, 0)),
                                      net.read(knot + uint2(0, 1)), net.read(knot + 1), at - float2(knot));
    if (t.p.x < 0.0 && t.p.x > kMarblingAlone) { return paints[int(kMarblingAllOf - t.p.x + 0.5)].rgb; }
    float3 color = 0.0;
    float open = 1.0, pixel = 2.0 * f.page.y / u.resolution.y;
    float2 size = float2(sheet.get_width(), sheet.get_height());
    if (t.p.x < 0.0) {
        t = marblingBegins((uv * 2.0 - 1.0) * f.page, f, pixel);
        open = marblingAlone(t, pixel, f, ops, paints, size, color);
        if (open <= 0.0) { return color; }
    }
    return color + open * float3(marblingSheet(sheet, closeUps, paints, t));
}

fragment float4 marblingShowFragment(FSQuadOut in [[stage_in]],
                                     constant VizUniforms& u [[buffer(0)]],
                                     constant MarblingFrame& f [[buffer(1)]],
                                     constant MarblingOp* ops [[buffer(2)]],
                                     constant float4* paints [[buffer(3)]],
                                     device const uint2* closeUps [[buffer(4)]],
                                     texture2d<uint> sheet [[texture(0)]],
                                     texture2d<float> paper [[texture(1)]],
                                     texture2d<uint> net [[texture(2)]]) {
    constexpr sampler tiled(filter::linear, address::repeat);
    // The paints are mixed as the eye sees them and not as light. In light, a thin dark line that lies
    // between two rows of pixels is much paler than one on a row, and one that crosses them is a dotted line.
    float3 color = marblingPainted(in.uv, u, f, ops, paints, closeUps, sheet, net);
    color *= color;

    // In a small window the grain would be finer than a pixel.
    float grain = max(min(u.resolution.x, u.resolution.y) / 700.0, 1.0);
    float3 pulp = paper.sample(tiled, in.position.xy / (grain * 1024.0)).xyz;
    float much = u.p[kMarblingGrain];
    color *= 1.0 + much * (0.11 * (pulp.x - 0.5) + 0.10 * (pulp.z - 0.5));
    // Fibers take less of the paint.
    color *= 1.0 + much * 0.07 * pulp.y;
    float2 q = in.uv - 0.5;
    color *= 1.0 - 0.20 * dot(q, q);
    float3 shown = float3(mildRed(half3(encoded(color)), half3(color)));
    // The light first, and then the paint: `MarblingPaints` has it come out of the paper.
    return float4(saturate(2.5 * u.intro) * shown + dithered(in.position.xy), 1.0);
}
