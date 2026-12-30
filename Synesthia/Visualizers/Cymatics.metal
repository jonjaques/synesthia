// Cymatics: sand on a dark plate that the music makes ring. The sand jumps on every beat and gathers where
// the plate stands still. SandFigure and SandPlate say how it rings, the kernels here move every grain, and
// the rest lights them.
//
// In all of it half the height of the picture is 1, y points up, and z toward the eye.

#include "Shared.h"

// Option slots, mirroring CymaticsVisualizer.Opt. Grains (0) and Symmetry (3) are read in Swift.
constant int kCymaticsShake = 1;
constant int kCymaticsPlate = 2;

// Mirrored by SandPlate.Frame, which says what is in it.
struct CymaticsFrame {
    float step, tick, known;
    float grain, coarse, width, swell;
    float fineness;
    float kick, share, spread, reach, stray;
    float shockFrom, shockTo, push;
    float lift, haze;
    float hop, dust, sparkle;
    float tremble, front, bass;
    float overtone;
    float swellAt, swellHeight;
};
static_assert(sizeof(CymaticsFrame) == 108, "CymaticsFrame must stay like SandPlate.Frame");

// Mirrored by SandLight.
struct CymaticsLight {
    float4 key, rim, keyColor, rimColor;
    float4 dark, warm, pale;
    float4 dustAbove, dustBelow, plateAbove, plateBelow;
};
static_assert(sizeof(CymaticsLight) == 176, "CymaticsLight must stay like SandLight");

// Mirrored by CymaticsVisualizer.Grain.
struct CymaticsGrain {
    packed_float2 place;  // from -1 to 1 over the plate
    packed_half2 drift;   // while it flies, in a second
    half height, climb;
};
static_assert(sizeof(CymaticsGrain) == 16, "CymaticsGrain must stay like CymaticsVisualizer.Grain");

constant int kCymaticsWaves = 80;        // SandFigure.waveCount
constant float kCymaticsOvertone = 2.6;  // how many times as fine it is
constant float kCymaticsMargin = 1.08;   // CymaticsVisualizer.margin: how much larger the plate is
constant float kCymaticsGravity = 7.0;
constant float kCymaticsPull = 12.0;     // how fast a grain gets to its line, in a second at a Speed of 1
constant float kCymaticsEye = 2.6;       // how far above the plate the eye is

constexpr sampler smooth(filter::linear, address::clamp_to_edge);

static float2 cymaticsSize(constant VizUniforms& u) {
    return float2(u.resolution.x / u.resolution.y, 1.0) * kCymaticsMargin;
}
static float2 cymaticsUV(float2 place) { return place * float2(0.5, -0.5) + 0.5; }

// Eight sorts of random numbers that a grain keeps.
static float cymaticsOwn(uint id, uint sort) { return scatter(id * 16u + sort); }

// One in eight is dust and not sand. Lycopodium powder is so light that the air carries it to where the plate
// moves most, as Faraday found in 1831.
static bool cymaticsIsDust(uint id) { return (id & 7u) == 7u; }

// ---- The figure

// How high the wave is, its slope over its wave number, and the overtone: the same wave, but finer, so it has
// as many folds. Drawn when there is another figure and not every frame.
fragment float4 cymaticsFieldFragment(FSQuadOut in [[stage_in]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      constant float4* waves [[buffer(3)]],
                                      constant CymaticsFrame& f [[buffer(4)]]) {
    float2 p = (in.uv * 2.0 - 1.0) * cymaticsSize(u);
    float4 sum = 0.0;
    for (int i = 0; i < kCymaticsWaves; i++) {
        float turn = dot(p, waves[i].xy);
        float c, fineC;
        float s = sincos(turn, c), fineS = sincos(turn * kCymaticsOvertone, fineC);
        float2 w = waves[i].zw;
        sum += float4(w.x * c + w.y * s, (w.y * c - w.x * s) * waves[i].xy, w.x * fineC + w.y * fineS);
    }
    return float4(sum.x, sum.yz / f.fineness, sum.w);
}

// ---- The sand

static float2 cymaticsAtMost(float2 v, float most) {
    float l = length(v);
    return l > most ? v * (most / l) : v;
}

// How far from the top of the wave a grain of dust has its seat.
static float cymaticsAside(uint id) { return sqrt(-2.0 * log(1.0 - 0.9995 * cymaticsOwn(id, 2))); }

// How many times as much a grain puts up with in a Build, where the lines swell to a haze. The middle is a
// wide field already, and nothing would be left of its rings, so it follows only toward the end.
static float cymaticsHaze(constant CymaticsFrame& f, float away) {
    float late = f.lift * f.lift * f.lift;
    return mix(1.0, f.haze, mix(smoothstep(0.15, 0.9, away), 1.0, 0.5 * late));
}

// A grain of sand stays where the plate is quiet enough for it: where the wave is lower than this. Where the
// wave is steep that is a thin line, and where it is nearly flat a wide field, as on a real plate. A few put
// up with more and lie about between the lines. Away from the middle all of them want it quieter, so the
// picture has a large thing in its middle and fine ones around it.
static float cymaticsEase(constant CymaticsFrame& f, uint id, float away) {
    float bell = cymaticsAside(id) * abs(cos(cymaticsOwn(id, 1) * 6.2831853));
    float patient = cymaticsOwn(id, 3) > 0.96 ? 3.0 : 1.0;
    return f.width * cymaticsHaze(f, away) * bell * patient * mix(1.25, 0.6, smoothstep(0.2, 1.3, away));
}

// Where it wants to go: a step of Newton's toward the nearest such place, and nowhere if it is there. So the
// sand lies still between two beats. Dust goes up the wave, to a seat of its own around the top of it.
static float2 cymaticsWay(float4 wave, constant CymaticsFrame& f, uint id, float away) {
    float2 slope = wave.yz;
    if (cymaticsIsDust(id)) {
        float angle = cymaticsOwn(id, 1) * 6.2831853;
        float far = cymaticsAside(id) * (0.30 + 0.16 * f.dust) / f.fineness;
        float2 seat = float2(cos(angle), sin(angle)) * far;
        float height = abs(wave.x) < 0.05 ? (wave.x < 0.0 ? -0.05 : 0.05) : wave.x;
        return cymaticsAtMost(2.0 * slope / (height * f.fineness), 1.6 / f.fineness) + seat;
    }
    float high = wave.x + f.overtone * wave.w, ease = cymaticsEase(f, id, away);
    float over = high - clamp(high, -ease, ease);
    return cymaticsAtMost(-over * slope / ((dot(slope, slope) + 0.02) * f.fineness), 1.3 / f.fineness);
}

// A place for a grain of sand at most `far` from here, or anywhere on the plate. Most of the ones that are
// quiet enough are in the wide fields. If each only went to the line next to it, a field would have no more
// sand than a line.
static float2 cymaticsFind(texture2d<float> field, constant VizUniforms& u, constant CymaticsFrame& f,
                           uint id, uint r, float2 from, float far) {
    float2 size = cymaticsSize(u), p = from;
    for (uint i = 0; i < 12; i++) {
        float2 to = float2(scatter(r + 2u * i), scatter(r + 2u * i + 1u)) * 2.0 - 1.0;
        p = far > 0.0 ? from + to * far : to * size;
        if (any(abs(p) > size)) continue;
        float4 wave = field.sample(smooth, cymaticsUV(p / size), level(0.0));
        if (abs(wave.x + f.overtone * wave.w) < max(cymaticsEase(f, id, length(p)), 0.3 * f.width)) break;
    }
    return clamp(p, -size, size);
}

// Nobody sees these. `cymaticsStep` puts a grain down when it is asked for the first time.
kernel void cymaticsSeed(device CymaticsGrain* grains [[buffer(1)]], uint id [[thread_position_in_grid]]) {
    grains[id] = {};
}

kernel void cymaticsStep(const device CymaticsGrain* before [[buffer(0)]],
                         device CymaticsGrain* after [[buffer(1)]],
                         constant VizUniforms& u [[buffer(2)]],
                         constant CymaticsFrame& f [[buffer(6)]],
                         texture2d<float> field [[texture(0)]],
                         uint id [[thread_position_in_grid]]) {
    CymaticsGrain g = before[id];
    float2 size = cymaticsSize(u);
    bool isDust = cymaticsIsDust(id);
    // Other numbers in every step.
    uint r = scramble(id * 16u + 11u) + uint(f.tick) * 64u;

    if (float(id) >= f.known) {
        // The first frame, or a larger window: there is more sand than there was. It gets a place in this
        // figure, or the one from whenever it was last needed would lie over it.
        float2 p = cymaticsFind(field, u, f, id, r + 16u, 0.0, 0.0);
        for (int i = 0; i < 12; i++) {
            float4 wave = field.sample(smooth, cymaticsUV(p / size), level(0.0));
            p = clamp(p + 0.6 * cymaticsWay(wave, f, id, length(p)), -size, size);
        }
        g = {};
        g.place = p / size;
        after[id] = g;
        return;
    }

    float2 place = g.place, drift = float2(g.drift), p = place * size;
    float height = g.height, climb = g.climb, dt = f.step;
    float own = cymaticsOwn(id, 4);
    float4 wave = field.sample(smooth, cymaticsUV(place), level(0.0));
    float away = length(p), up = 0.0;
    float2 way = cymaticsWay(wave, f, id, away);

    // Something throws it up: the blow, or for dust the treble.
    bool isThere = f.kick > 0.0 && away >= f.shockFrom && away < f.shockTo;
    // What is in the air doesn't feel the plate, but a Drop hits it as well.
    if (isThere && (height < 0.01 || f.lift > 0.001 || f.push > 0.0)
        && scatter(r) < (isDust ? 0.66 : 1.0) * f.share) {
        up = f.kick * (0.2 + 0.8 * scatter(r + 1u));
        float angle = scatter(r + 4u) * 6.2831853;
        float2 to = way * f.reach + float2(cos(angle), sin(angle)) * sqrt(scatter(r + 5u)) * f.spread;
        // Some fly far. If all went to the line next to them, there would soon be lines without sand.
        // Dust would otherwise end up on the hill in the middle, which every figure has.
        if (scatter(r + 2u) < f.stray)
            to = isDust ? (float2(scatter(r + 16u), scatter(r + 17u)) * 2.0 - 1.0) * 0.6
                        : cymaticsFind(field, u, f, id, r + 16u, p, 0.6) - p;
        climb = max(climb, 0.0) + up;
        // As fast as gets it there in the time that it flies, which for a low hop is less than a step. One
        // that floats doesn't come down, but loses its way within a quarter of a second.
        float flight = max(2.0 * climb / kCymaticsGravity, f.lift > 0.001 ? 0.25 : dt);
        drift = to / flight + p / (away + 0.05) * f.push;
    } else if (isDust && height <= 0.0 && scatter(r + 3u) < f.hop * dt) {
        // The more treble there is, the higher and farther.
        climb = (0.33 + 0.40 * f.dust) * (0.3 + 0.7 * scatter(r + 1u)) * u.p[kCymaticsShake];
        float angle = scatter(r + 4u) * 6.2831853;
        drift = float2(cos(angle), sin(angle)) * (0.03 + 0.06 * f.dust);
    }

    if (f.lift > 0.001) {
        // The plate shakes so hard that the sand stays up, highest where the wave is.
        float over = own * own * (0.10 + 0.22 * min(abs(wave.x), 1.6));
        float target = f.lift * (0.02 + 0.12 * f.lift * f.lift + over);
        climb += ((target - height) * 40.0 - 8.0 * climb) * dt;
        height = max(height + climb * dt, 0.0);
        float2 along = float2(-wave.z, wave.y) * (own > 0.5 ? 1.0 : -1.0);
        drift += (along * 0.02 * f.lift - drift) * (1.0 - exp(-4.0 * dt));
        float2 shiver = float2(scatter(r + 8u), scatter(r + 9u)) - 0.5;
        drift += shiver * (0.12 + 0.4 * f.tremble) * f.lift * sqrt(dt);
    } else if (height > 0.0 || climb > 0.0) {
        height += (climb - 0.5 * kCymaticsGravity * dt) * dt;
        climb -= kCymaticsGravity * dt;
        if (height <= 0.0) {
            height = 0.0;
            climb = climb < -0.8 ? -0.22 * climb : 0.0;
            drift *= climb > 0.0 ? 0.4 : 0.0;
        }
    } else {
        drift = 0.0;
    }

    // It is drawn to its line in the air as well, but not one that flies far.
    float held = f.lift > 0.001 ? 1.0 - 0.3 * f.lift
               : height > 0.0 ? 0.8 * smoothstep(1.3, 0.5, length(drift)) : 1.0;
    float pull = kCymaticsPull * sqrt(u.speed) * (0.35 + 1.3 * own);
    p += drift * dt + way * held * (1.0 - exp(-pull * dt));
    if (f.swell > 0.0 && !isDust) {
        // The lines get wider at once, and not with the next beat. Not up to the tops of the wave, where the
        // sand would come together from all sides.
        float rest = saturate(1.0 - abs(wave.x) / 0.8) * smoothstep(0.15, 0.9, away);
        p += wave.x * rest * f.swell * wave.yz / ((dot(wave.yz, wave.yz) + 0.05) * f.fineness);
    }
    place = p / size;
    if (any(abs(place) > 1.0)) {
        // Over the edge, and as much comes back elsewhere.
        place = isDust ? float2(scatter(r + 6u), scatter(r + 7u)) * 2.0 - 1.0
                       : cymaticsFind(field, u, f, id, r + 16u, 0.0, 0.0) / size;
        height = 0.0;
        climb = 0.0;
        drift = 0.0;
    }
    g.place = place;
    g.drift = half2(drift);
    g.height = half(height);
    g.climb = half(climb);
    after[id] = g;
}

static float cymaticsDiameter(constant CymaticsFrame& f, uint id) {
    float s = cymaticsOwn(id, 5);
    float d = f.grain * (0.62 + 0.55 * s + 0.55 * s * s * s * s * s * s);
    return cymaticsIsDust(id) ? 0.6 * d : d;
}

// ---- How much sand lies where, a third as wide and as tall as the picture

// Every other grain is enough for that, and none of those is dust. Of eight grains seven are sand, and four
// are drawn here.
constant float kCymaticsStandsFor = 7.0 / 4.0;

struct CymaticsSplat {
    float4 position [[position]];
    float size [[point_size]];
    half rests, flies;
};

vertex CymaticsSplat cymaticsSplatVertex(const device CymaticsGrain* grains [[buffer(0)]],
                                         constant VizUniforms& u [[buffer(1)]],
                                         constant CymaticsFrame& f [[buffer(2)]],
                                         constant float& rows [[buffer(3)]],
                                         constant CymaticsLight& l [[buffer(4)]],
                                         uint index [[vertex_id]]) {
    uint id = index * 2u;
    CymaticsGrain g = grains[id];
    float height = g.height, isUp = saturate(height * 40.0);
    // The shadow of one that flies lies beside it, and is softer the higher it is.
    float2 place = float2(g.place) - l.key.xy / l.key.z * height * 0.6 / cymaticsSize(u);
    float d = cymaticsDiameter(f, id) * rows * 0.5 / kCymaticsMargin;
    CymaticsSplat out;
    out.position = float4(place, 0.0, 1.0);
    out.size = max(d * 1.4, 2.0) * (1.0 + 14.0 * height);
    float weight = kCymaticsStandsFor * 2.0 * d * d / (out.size * out.size);
    out.rests = half(weight * (1.0 - isUp));
    out.flies = half(weight * isUp);
    return out;
}

fragment half4 cymaticsSplatFragment(CymaticsSplat in [[stage_in]], float2 at [[point_coord]]) {
    half2 q = half2(at * 2.0 - 1.0);
    half inside = saturate(1.0h - dot(q, q));
    return half4(in.rests * inside, in.flies * inside, 0.0h, 0.0h);
}

// Half of a blur, one way or the other. The splats are few, and they clump. With a slope taken from them as
// they are, every pile had ribs like something knitted. The grains are rough enough by themselves.
fragment float4 cymaticsSoftFragment(FSQuadOut in [[stage_in]],
                                     constant float2& along [[buffer(3)]],
                                     texture2d<float> sand [[texture(0)]]) {
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y), sum = 0.0;
    float total = 0.0;
    for (int i = -4; i <= 4; i++) {
        float share = exp(-0.5 * float(i * i) * 0.3);
        sum += share * sand.sample(smooth, uv + along * float(i)).xy;
        total += share;
    }
    return float4(sum / total, 0.0, 0.0);
}

// How high so many layers of grains are. In a haze the ones that float count as well.
static float cymaticsPile(float2 layers, float lift) {
    return 0.036 * (1.0 - exp(-0.20 * (layers.x + lift * layers.y)));
}

// The slope of the sand, how much of the light gets there, and how many layers there are. The grains take the
// first two for the whole pile, which is what makes a line of them look like a ridge and not like glitter.
fragment float4 cymaticsReliefFragment(FSQuadOut in [[stage_in]],
                                       constant VizUniforms& u [[buffer(0)]],
                                       constant CymaticsLight& l [[buffer(3)]],
                                       constant CymaticsFrame& f [[buffer(4)]],
                                       texture2d<float> sand [[texture(0)]],
                                       texture2d<float> soft [[texture(1)]]) {
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float2 texel = 1.2 / float2(sand.get_width(), sand.get_height());
    float2 perUnit = float2(0.5, -0.5) / cymaticsSize(u);
    float2 layers = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float share = float((2 - abs(x)) * (2 - abs(y))) / 16.0;
            layers += share * sand.sample(smooth, uv + texel * float2(x, y)).xy;
        }
    }
    const float e = 0.007;
    float2 ex = float2(e, 0.0) * perUnit, ey = float2(0.0, e) * perUnit;
    auto pile = [&](float2 at) { return cymaticsPile(soft.sample(smooth, at).xy, f.lift); };
    float2 slope = float2(pile(uv + ex) - pile(uv - ex), pile(uv + ey) - pile(uv - ey)) / (2.0 * e);
    // The swell that a beat sends outward. It is only there in its slope, so it has a bright side and a dark
    // one, and the picture as a whole gets no brighter.
    float2 p = (in.uv * 2.0 - 1.0) * cymaticsSize(u);
    float away = length(p) + 1e-4, behind = (away - f.swellAt) / 0.17;
    slope -= p / away * f.swellHeight * 2.0 * behind / 0.17 * exp(-behind * behind);
    // Toward the lamp, whether something higher is in the way.
    float2 to = normalize(l.key.xy) * perUnit;
    float rise = l.key.z / length(l.key.xy);
    float here = pile(uv), hidden = 0.0;
    for (int i = 1; i <= 9; i++) {
        float t = 0.0092 * float(i);
        hidden = max(hidden, pile(uv + to * t) - here - t * rise);
    }
    float lit = (1.0 - 0.85 * saturate(hidden / 0.006)) * mix(0.4, 1.0, exp(-1.2 * layers.y));
    return float4(slope, lit, layers.x + 0.35 * layers.y);
}

// ---- The picture

// How much of a lamp gets to p. They stand right beside the picture, so each has a side of it to itself, and
// in a wide window farther away. The nearest corner doesn't get all of it, or it flashes in a small window.
static float cymaticsReach(float4 lamp, float2 p, constant VizUniforms& u) {
    float far = 1.44 * max(u.resolution.x / u.resolution.y, 1.6);
    float3 way = lamp.xyz * far - float3(p, 0.0);
    float share = far * far / dot(way, way);
    return 2.2 * share / (1.2 + share);
}

struct CymaticsSprite {
    float4 position [[position]];
    float size [[point_size]];
    float across [[flat]];
    half radius [[flat]];
    half round [[flat]];
    half2 turn [[flat]];
    half2 slope [[flat]];
    half3 key [[flat]];
    half3 rim [[flat]];
    half3 glow [[flat]];
};

vertex CymaticsSprite cymaticsGrainVertex(const device CymaticsGrain* grains [[buffer(0)]],
                                          constant VizUniforms& u [[buffer(1)]],
                                          constant CymaticsFrame& f [[buffer(2)]],
                                          constant CymaticsLight& l [[buffer(4)]],
                                          texture2d<float> relief [[texture(0)]],
                                          texture2d<float> field [[texture(1)]],
                                          uint id [[vertex_id]]) {
    CymaticsGrain g = grains[id];
    float height = g.height;
    float2 uv = cymaticsUV(g.place);
    float4 land = relief.sample(smooth, uv, level(0.0));
    float layer = cymaticsOwn(id, 6), kind = cymaticsOwn(id, 8);
    // Coarse grains are more alike, or a small window flickers with them.
    float tone = mix(cymaticsOwn(id, 7), 0.5, 0.7 * f.coarse);

    CymaticsSprite out;
    if (height <= 0.0 && (1.0 - layer) * land.w > 2.4) {
        // Nobody sees it, so far down in the pile.
        out.position = float4(2.0, 2.0, 0.0, 1.0);
        out.size = 1.0;
        return out;
    }
    float near = kCymaticsEye / (kCymaticsEye - min(height, 1.0));
    float2 p = float2(g.place) * cymaticsSize(u) * near;
    float depth = 0.02 + 0.10 * layer * saturate(land.w * 0.2) + 0.8 * height / (height + 0.4);
    out.position = float4(p.x * u.resolution.y / u.resolution.x, p.y, depth, 1.0);
    float d = cymaticsDiameter(f, id) * near * u.resolution.y * 0.5;
    out.radius = half(0.5 * d);
    out.round = half(mix(0.62, 0.35, f.coarse));
    out.size = 0.834 * d + 1.0;  // as far as the corners in the fragment function get
    out.across = out.size;
    float c;
    float s = sincos(kind * 251.0, c);
    out.turn = half2(c, s);

    // Up in the air it has less of a slope and no shadow. In a haze it is brighter the higher it is.
    float flies = smoothstep(0.01, 0.10, height);
    float2 slope = land.xy * (1.0 - 0.6 * flies * (1.0 - f.lift));
    out.slope = half2(slope);
    // How much each lamp shines on the pile as a whole. A grain is round and catches a little of both
    // wherever it lies, and by that alone a pile would be a mixture of gold and blue from side to side.
    float3 up = normalize(float3(-slope * 2.6, 1.0));
    float2 onto = float2(dot(up, l.key.xyz), dot(up, l.rim.xyz));
    float lit = mix(land.z, 1.0, mix(0.6, 1.0, f.lift) * smoothstep(0.01, mix(0.10, 0.35, f.lift), height));
    if (cymaticsIsDust(id)) {
        float wave = field.sample(smooth, uv, level(0.0)).x;
        float3 dust = (wave > 0.0 ? l.dustAbove : l.dustBelow).rgb;
        // A hi-hat runs through every heap from the middle outward.
        float apart = cymaticsAside(id) - f.sparkle;
        float light = (0.25 + 0.75 * tone * tone) * (0.6 + 3.2 * exp(-5.0 * apart * apart));
        out.key = half3(dust * (0.03 + 1.1 * f.dust * light) * mix(0.4, 1.0, lit));
        out.rim = half3(dust * 0.15);
        out.glow = half3(dust * (0.01 + 0.55 * f.dust * light));
        return out;
    }
    float open = exp(-(1.0 - layer) * land.w * 0.55 * (1.0 - flies)) * mix(1.0, 0.7 + 2.2 * height, f.lift);
    float3 sand = mix(l.dark.rgb, l.warm.rgb, smoothstep(0.0, 0.55, tone));
    sand = mix(sand, l.pale.rgb, smoothstep(0.5, 1.0, tone)) * (kind > 0.92 ? mix(0.4, 0.9, f.coarse) : 1.0);
    // A few of them are quartz, and glint with the treble.
    float glint = kind < 0.03 ? 1.0 + 7.0 * f.dust : 1.0;
    out.key = half3(sand * l.keyColor.rgb * lit * open * glint
                    * mix(0.25, 1.35, smoothstep(0.05, 0.95, onto.x)) * cymaticsReach(l.key, p, u));
    // The second lamp shows its own color, because blue light on golden sand would be green.
    float3 grey = dot(sand, float3(0.3, 0.5, 0.2));
    out.rim = half3(mix(sand, grey, 0.45) * l.rimColor.rgb * open
                    * mix(0.12, 1.6, smoothstep(0.3, 0.9, onto.y)) * cymaticsReach(l.rim, p, u));
    out.glow = half3(sand * 0.022 * open);
    return out;
}

struct CymaticsCovered {
    half4 color [[color(0)]];
    uint mask [[sample_mask]];
};

// A stone with corners, lit from two sides. It says itself which of the four samples of a pixel it covers, so
// its edge is smooth without blending, and nothing has to be sorted.
fragment CymaticsCovered cymaticsGrainFragment(CymaticsSprite in [[stage_in]],
                                               constant CymaticsLight& l [[buffer(4)]],
                                               float2 at [[point_coord]]) {
    // Pixels from its middle, and there where the samples are: (-1, 3), (3, 1), (-3, -1) and (1, -3) eighths
    // of a pixel.
    half2 q = half2((at - 0.5) * in.across * float2(1.0, -1.0));
    half2 t = in.turn, a = half2(t.x * q.x - t.y * q.y, t.y * q.x + t.x * q.y);
    half2 e = t * 0.375h, o = t * 0.125h;
    half4 x = 1.2h * (a.x + half4(-o.x - e.y, e.x - o.y, -e.x + o.y, o.x + e.y));
    half4 y = 1.2h * (a.y + half4(-o.y + e.x, e.y + o.x, -e.y - o.x, o.y - e.x));
    half4 away = max(sqrt(x * x + y * y), 0.82h * (abs(x) + abs(y)));
    uint4 inside = select(uint4(0), uint4(1, 2, 4, 8), away < in.radius);
    uint mask = inside.x | inside.y | inside.z | inside.w;
    if (mask == 0) discard_fragment();

    half2 n = q / in.radius;
    half round = sqrt(max(1.0h - dot(n, n), 0.05h));
    half3 normal = normalize(half3(n * in.round - in.slope * 1.7h, round * 0.75h + 0.30h));
    half key = saturate(dot(normal, half3(l.key.xyz))), rim = saturate(dot(normal, half3(l.rim.xyz)));
    CymaticsCovered out;
    out.color = half4(in.key * key + in.rim * rim + in.glow, 1.0h);
    out.mask = mask;
    return out;
}

// The plate: spun metal, whose grooves draw a light out into two wedges.
fragment float4 cymaticsPlateFragment(FSQuadOut in [[stage_in]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      constant CymaticsFrame& f [[buffer(3)]],
                                      constant CymaticsLight& l [[buffer(4)]],
                                      texture2d<float> relief [[texture(0)]],
                                      texture2d<float> field [[texture(1)]]) {
    float2 p = (in.uv * 2.0 - 1.0) * float2(u.resolution.x / u.resolution.y, 1.0);
    float2 uv = cymaticsUV(p / cymaticsSize(u));
    float4 land = relief.sample(smooth, uv);
    float wave = field.sample(smooth, uv).x;
    float r = length(p) + 1e-4;
    float2 along = float2(-p.y, p.x) / r;
    // The lower half mirrors the upper one, or there would be a seam where the angle starts over.
    float turn = abs(atan2(p.y, p.x)) / 6.2831853;
    float line = r * u.resolution.y * 0.5;  // in pixels
    float groove = vnoise(float2(line / 2.4, turn * 14.0)) * 0.6
                 + vnoise(float2(line / 9.0, turn * 6.0 + 7.0)) * 0.4;

    float3 color = float3(0.004, 0.005, 0.007) * (0.6 + 0.8 * groove);
    float3 eye = normalize(float3(-p, kCymaticsEye));
    for (int i = 0; i < 2; i++) {
        float3 lamp = i == 0 ? l.key.xyz : l.rim.xyz;
        float3 h = normalize(normalize(float3(lamp.xy * 2.4 - p, 1.7)) + eye);
        float t = dot(h.xy, along) + (groove - 0.5) * 0.10;
        float shine = saturate(1.0 - t * t);
        shine = (pow(shine, 160.0) + 0.05 * pow(shine, 12.0)) * pow(saturate(h.z), 6.0);
        float3 its = i == 0 ? l.keyColor.rgb * l.warm.rgb * 0.16 : l.rimColor.rgb * 0.36;
        color += its * shine * groove * groove;
    }
    // It glows on the hills of the wave, the louder the bass the farther down, and stays dark around the
    // sand. A beat sends a ring from the top of every hill to its foot.
    float high = abs(wave), front = (high - f.front) / 0.42;
    float hill = max(high - (1.5 - 1.4 * f.bass), 0.0);
    float ember = f.bass * hill * hill * (0.042 + 0.016 * hill);
    ember /= 1.0 + 0.4 * ember;
    float glow = ember + exp(-front * front) * f.tremble * 0.10;
    float3 light = (wave > 0.0 ? l.plateAbove : l.plateBelow).rgb;
    // At its hottest it is lighter as well, or a wide hill would be one even color from edge to edge.
    light = (light + 0.3 * ember * (0.2 + light)) * u.p[kCymaticsPlate];
    color += light * glow * (0.75 + 0.5 * groove) * cymaticsReach(l.rim, p, u) * exp(-0.22 * r * r);
    // The shadow of the sand, and a dark seam under it.
    color *= mix(1.0, land.z, 0.8) * exp(-land.w * 0.35);
    // What shows between the grains of a thick layer is more sand, in the shade of what lies on it. Without
    // that a field would be a net of black gaps, which flicker when the sand jumps.
    float3 up = normalize(float3(-land.xy * 1.7, 0.8));
    float3 bed = mix(l.dark.rgb, l.warm.rgb, 0.5 * groove)
               * (l.keyColor.rgb * land.z * saturate(dot(up, l.key.xyz)) * cymaticsReach(l.key, p, u)
                  + l.rimColor.rgb * 0.3 * saturate(dot(up, l.rim.xyz)) * cymaticsReach(l.rim, p, u));
    float thick = smoothstep(mix(0.7, 0.2, f.coarse), mix(2.8, 1.6, f.coarse), land.w);
    color += bed * thick * mix(0.7, 0.85, f.coarse);
    return float4(color, 1.0);
}
