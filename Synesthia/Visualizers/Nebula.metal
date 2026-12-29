#include "Shared.h"

// Nebula: a cloud of gas and dust around a few young stars. NebulaVisualizer.swift explains the passes, and
// StarNursery.swift works out where everything is.

// Swirl goes through StarNursery.
constant int kNebulaDensity = 0;
constant int kNebulaGlow = 1;
constant int kNebulaStars = 3;

// The stars of the sky. The eight of the cloud come after them. NebulaVisualizer.field.
constant int kNebulaField = 7000;
// How many of them are a cluster around the brightest star of a part. NebulaVisualizer.young.
constant int kNebulaYoung = 40;

// The volumes: where they begin and end, half their height in pictures, and what StarNursery.lens is.
constant float kNebulaLens = 1.9;
constant float kNebulaNear = 0.9;
constant float kNebulaFar = 6.5;
constant float kNebulaDeep = 1.97712;  // log(far / near)
constant float kNebulaHigh = 1.25;

// How far things fall together in a Build: within which distance, and how much closer they get in the middle.
constant float kNebulaWell = 0.55;
constant float kNebulaDepth = 2.6;

// What StarNursery has worked out for this frame. Mirrored by its Frame, which says what each of them is.
struct NebulaFrame {
    float4 eye, right, up, ahead;
    float4 eyeBefore, rightBefore, upBefore, aheadBefore;
    float4 birth;      // and how far the front of the new part has got
    float4 inner;      // how much is blown clear, how fast that grows, how wide it was made, which site
    float4 outer;
    float4 fall;       // now, before, how dark it is behind the front, the glow of the place
    float4 shock;      // which star it is from, how far it has got, how wide and how bright it is
    float4 waveAt, waveWide, waveLight, waveFlash, waveFrom;
    float4 lowMiddle, highMiddle, glints;
    float frontSoft;
    float stir;
    float flow;
    float bass;
    float glow;
    float blaze;
    float swirl;
    float fresh;
    float turnX, turnY;
    float jitterX, jitterY;
    float dark;        // before the front
    float late;
};
static_assert(sizeof(NebulaFrame) == 400, "NebulaFrame must stay the same as StarNursery.Frame");

// One part of the cloud, for the kernels that make it. Mirrored by NebulaVisualizer.Part.
struct NebulaPart {
    float4 star;
    float wide;
    float site;
    float2 padding;
};

constexpr sampler nebulaTile(filter::linear, address::repeat);
constexpr sampler nebulaSmall(filter::linear, mip_filter::nearest, address::repeat);
constexpr sampler nebulaClamp(filter::linear, address::clamp_to_edge);

// ---- noise

// Perlin's, with a lattice that repeats
static float3 nebulaSlope(uint3 c, uint period, uint seed) {
    c %= period;
    uint h = scramble(c.x + period * (c.y + period * c.z) + seed * 65537u);
    return float3(h & 1023u, (h >> 10u) & 1023u, (h >> 20u) & 1023u) / 511.5 - 1.0;
}

static float nebulaPerlin(float3 p, uint period, uint seed) {
    float3 cell = floor(p), f = p - cell;
    uint3 c = uint3(cell);
    float3 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float sum[2];
    for (uint z = 0; z < 2; z++) {
        float a = dot(nebulaSlope(c + uint3(0, 0, z), period, seed), f - float3(0, 0, z));
        float b = dot(nebulaSlope(c + uint3(1, 0, z), period, seed), f - float3(1, 0, z));
        float d = dot(nebulaSlope(c + uint3(0, 1, z), period, seed), f - float3(0, 1, z));
        float e = dot(nebulaSlope(c + uint3(1, 1, z), period, seed), f - float3(1, 1, z));
        sum[z] = mix(mix(a, b, w.x), mix(d, e, w.x), w.y);
    }
    return mix(sum[0], sum[1], w.z);
}

// Lumps like those of a cumulus, ridges, and two that are only there to bend other things, all of it
// seamless. `grain` is the lumps alone.
kernel void nebulaNoise(texture3d<float, access::write> tile [[texture(0)]],
                        texture3d<float, access::write> grain [[texture(1)]],
                        constant uint& first [[buffer(0)]],
                        uint3 at [[thread_position_in_grid]]) {
    at.z += first;
    float3 p = (float3(at) + 0.5) / float(tile.get_width());
    float lumps = 0.0, ridges = 0.0, one = 0.0, two = 0.0, share = 0.5, held = 1.0;
    uint period = 4;
    for (uint i = 0; i < 5; i++) {
        float3 q = p * float(period);
        lumps += share * (1.0 - 2.2 * fabs(nebulaPerlin(q, period, i + 1u)));
        float ridge = 1.0 - 1.9 * fabs(nebulaPerlin(q, period, i + 11u));
        ridge = max(ridge, 0.0); ridge *= ridge;
        ridges += share * ridge * held;
        held = saturate(ridge * 1.6);
        one += share * nebulaPerlin(q, period, i + 21u);
        two += share * nebulaPerlin(q, period, i + 31u);
        share *= 0.5;
        period *= 2;
    }
    lumps = 0.5 + 1.1 * (lumps - 0.5);
    tile.write(saturate(float4(lumps, ridges * 1.25, 0.5 + 0.85 * one, 0.5 + 0.85 * two)), at);
    grain.write(saturate(lumps), at);
}

// ---- where a voxel is

// The volume is as the camera sees it: a voxel that is twice as far away is twice as large.
static float3 nebulaPlace(float3 uvw, float wide) {
    float z = kNebulaNear * exp(kNebulaDeep * uvw.z);
    float2 at = float2((uvw.x * 2.0 - 1.0) * wide, (1.0 - uvw.y * 2.0) * kNebulaHigh);
    return float3(at * z / kNebulaLens, z);
}

static float3 nebulaVoxel(float3 p, float wide) {
    float s = kNebulaLens / p.z;
    return float3(0.5 + 0.5 * p.x * s / wide, 0.5 - 0.5 * p.y * s / kNebulaHigh,
                  log(p.z / kNebulaNear) / kNebulaDeep);
}

// ---- the parts of the cloud

static float nebulaColumn(float3 p, float3 a, float3 b, float ra, float rb) {
    float3 along = b - a;
    float t = saturate(dot(p - a, along) / dot(along, along));
    return mix(ra, rb, t) - length(p - a - along * t);
}

static float nebulaJoin(float a, float b, float k) {
    float h = saturate(0.5 + 0.5 * (a - b) / k);
    return mix(b, a, h) + k * h * (1.0 - h);
}

// x: how far inside the dust `p` is. y: how much gas there is that glows. `StarNursery.sites` has the stars.
static float2 nebulaSolid(int site, float3 p, texture3d<float> tile, float3 star) {
    float3 warp = tile.sample(nebulaTile, p * 0.15 + 0.31 + 0.17 * float(site), level(0)).bar - float3(0.5);
    float3 q = p + 0.6 * warp;
    float lumps = tile.sample(nebulaTile, q * 0.30 + 0.23 * float(site), level(0)).r - 0.5;
    float fine = tile.sample(nebulaTile, q.zxy * 1.15 + 0.2, level(0)).r - 0.5;
    float ridge = tile.sample(nebulaTile, q.yzx * 0.36 + 0.7, level(0)).g;
    float ridge2 = tile.sample(nebulaTile, (p + 0.9 * warp).xzy * 0.75 + 0.1, level(0)).g;
    float h = -1.0, rough = 1.0;
    float gas = 0.10 + 1.1 * ridge * ridge + 0.55 * ridge2 * ridge2 + 0.5 * max(lumps, 0.0);
    // No horizon: dust far behind everything would be a flat patch.
    float sinks = 0.9 * max(q.z - 2.9, 0.0);
    if (site == 0) {
        // Three pillars that stand up toward the star
        h = nebulaColumn(q, float3(-1.35, -2.0, 2.3), float3(-0.62, 0.35, 2.25), 0.42, 0.13);
        float second = nebulaColumn(q, float3(-0.45, -2.1, 2.2), float3(-0.02, -0.12, 2.2), 0.28, 0.10);
        float third = nebulaColumn(q, float3(0.40, -2.2, 2.6), float3(0.50, -0.55, 2.5), 0.24, 0.09);
        h = nebulaJoin(nebulaJoin(h, second, 0.10), third, 0.10);
        h = nebulaJoin(h, -1.35 - q.y + 0.25 * sin(q.x * 1.3) - sinks, 0.3);
    } else if (site == 1) {
        // Cliffs that face us. If the hill went on toward us, a third of the picture would be its dark side.
        h = -0.74 + 0.34 * sin(q.x * 1.1 + 0.9) + 0.14 * sin(q.x * 2.7 + 0.4) - q.y
          + 0.12 * (min(q.z, 3.4) - 2.4) - max(2.4 - q.z, 0.0) - 1.2 * max(q.z - 3.6, 0.0)
          - 0.3 * max(fabs(q.x) - 2.0, 0.0);
    } else if (site == 2) {
        // A bowl that is open to us, and a tongue of dust in front of it
        h = length(float3(q.x + 0.1, q.y * 1.25, (q.z - 2.4) * 0.8)) - 1.25;
        h = min(h, q.z - 1.75 + 0.9 * lumps);
        h = max(h, nebulaColumn(q, float3(-1.9, 0.9, 2.0), float3(-0.45, 0.28, 2.1), 0.35, 0.10));
        // Far outside the picture it is thin again, for wide windows.
        float out = max(length(float2(q.x, 1.25 * q.y)) * 2.6 / q.z - 1.9, 0.0);
        h -= 2.2 * out;
        gas *= 1.0 + 2.5 * min(out, 1.0);
    } else if (site == 3) {
        // The shreds of shells that went off long ago: nothing but sheets of gas, seen from the edge
        float r = length(q - float3(-1.6, -1.5, 3.0)) - 0.5 * lumps;
        float one = r - 2.2, two = r - 2.75, three = r - 3.5;
        float fold = pow(ridge, 5.0) + 0.7 * pow(ridge2, 5.0), hair = pow(ridge2, 4.0);
        gas = 0.03 + (14.0 * fold + 0.3 * ridge) * exp(-one * one * 50.0)
            + 20.0 * hair * exp(-two * two * 70.0) + 16.0 * (hair + 0.4 * fold) * exp(-three * three * 40.0);
    } else if (site == 4) {
        // A ring that the stars in it have blown, dark globules on its inside
        float3 d = q - star;
        float r = length(float2(length(d.xy * float2(1.0, 1.08)), 0.55 * d.z));
        h = 0.62 * (r - 1.30);
        h = min(h, 1.1 - fabs(d.z));
        gas *= 0.03 + 1.7 * exp(-pow((r - 1.0) * 3.0, 2.0)) + 0.4 * smoothstep(1.0, 1.4, r);
        gas += 0.16 * exp(-2.0 * r * r);
        // Thin on our side, or it would be red in front of all of it
        gas *= mix(0.25, 1.0, smoothstep(-0.9, -0.2, d.z));
        float out = max(length(d.xy) * 2.7 / q.z - 1.7, 0.0);
        h -= 1.5 * out;
        gas *= 1.0 + 4.0 * min(out, 1.0);
        h = max(h, nebulaColumn(q, float3(1.05, -0.95, 2.3), float3(0.52, -0.34, 2.4), 0.16, 0.05));
        h = max(h, nebulaColumn(q, float3(-1.0, 0.9, 2.3), float3(-0.50, 0.42, 2.45), 0.14, 0.05));
    } else {
        // A bright curtain, and a head of dust that rises in front of it
        h = nebulaColumn(q, float3(-0.35, -1.9, 1.9), float3(-0.32, -0.05, 2.0), 0.36, 0.16);
        float brow = nebulaColumn(q, float3(-0.32, 0.0, 2.0), float3(0.10, 0.10, 2.0), 0.19, 0.10);
        h = nebulaJoin(h, brow, 0.14);
        h = nebulaJoin(h, -0.95 - q.y + 0.18 * sin(q.x * 1.9 + 1.0) - sinks, 0.25);
        float rays = tile.sample(nebulaTile, float3(q.x * 0.85, q.y * 0.10, q.z * 0.3), level(0)).g;
        gas = (0.25 + 1.5 * rays * rays + 0.4 * ridge) * exp(-pow((q.z - 3.7) * 1.1, 2.0));
        rough = 0.7;
    }
    h += rough * (0.40 * lumps + 0.15 * fine + 0.10 * (ridge - 0.4));
    return float2(h, 0.7 * gas);
}

kernel void nebulaShape(constant NebulaPart& f [[buffer(0)]], constant uint& first [[buffer(1)]],
                        texture3d<float, access::write> solid [[texture(0)]],
                        texture3d<float> tile [[texture(1)]],
                        uint3 at [[thread_position_in_grid]]) {
    at.z += first;
    float3 size = float3(solid.get_width(), solid.get_height(), solid.get_depth());
    float3 p = nebulaPlace((float3(at) + 0.5) / size, f.wide);
    solid.write(saturate(0.5 + 1.1 * nebulaSolid(int(f.site), p, tile, f.star.xyz).x), at);
}

// `close`: where everything has come closer, an edge would be too sharp for a pixel.
static float nebulaDust(float s, float close = 0.0) {
    return smoothstep(0.50, 0.57 + 0.25 * close, s);
}

// How much light there would be so far from a star without any dust
static float nebulaFall(float3 away) {
    float r2 = dot(away, away);
    return 1.15 / (0.20 + r2 * (1.0 + 0.12 * r2));
}

kernel void nebulaLight(constant NebulaPart& f [[buffer(0)]], constant uint& first [[buffer(1)]],
                        texture3d<float, access::write> world [[texture(0)]],
                        texture3d<float> solid [[texture(1)]],
                        texture3d<float> tile [[texture(2)]],
                        uint3 at [[thread_position_in_grid]]) {
    at.z += first;
    float3 size = float3(solid.get_width(), solid.get_height(), solid.get_depth());
    float3 p = nebulaPlace((float3(at) + 0.5) / size, f.wide);
    // Worked out a second time, because to keep it from the first one takes 8 MB.
    float2 gas = nebulaSolid(int(f.site), p, tile, f.star.xyz);
    float3 way = f.star.xyz - p;
    float far = length(way), reach = min(far, 2.2), thick = 0.0;
    float3 step = way / far * reach / 40.0, on = p + step * 0.7;
    for (int i = 0; i < 40; i++) {
        thick += nebulaDust(solid.sample(nebulaClamp, nebulaVoxel(on, f.wide), level(0)).r);
        on += step;
    }
    float seen = exp(-14.0 * thick * reach / 40.0);
    // Far out other stars light it a little, or a wide window would have black sides.
    seen += 0.6 * smoothstep(1.7, 3.0, length(p.xy - f.star.xy));
    world.write(float4(solid.read(at).r, saturate(seen), gas.y, saturate(-0.5 * gas.x)), at);
}

// ---- what is where

// While everything falls together: where what is at `p` was before. The middle gets a few times as dense and
// no more, so it stays a lump and doesn't turn into a point with rays around it, and it is wound up on the
// way.
static float3 nebulaDrawn(float3 away, float fallen, float rough) {
    float deep = fallen / (1.0 + dot(away, away) / (kNebulaWell * kNebulaWell));
    away.xy = rot2(away.xy, deep * (1.0 + 2.4 * rough));
    return away * (1.0 + kNebulaDepth * deep * (1.0 + 1.2 * rough));
}

static float3 nebulaSource(float3 p, constant NebulaFrame& f, float fallen, texture3d<float> grain) {
    float rough = grain.sample(nebulaTile, p * 0.55 + 0.19, level(0)).r - 0.5;
    return f.birth.xyz + nebulaDrawn(p - f.birth.xyz, fallen, rough);
}

// Wound around its star, and most of all close to it
static float3 nebulaWound(float3 p, float3 star, float swirl) {
    float3 away = p - star;
    away.xy = rot2(away.xy, swirl * exp(-0.9 * dot(away, away)));
    return star + away;
}

// What makes a front and the wall of a cavity uneven
static float nebulaRough(float3 p, texture3d<float> grain) {
    return grain.sample(nebulaTile, p * 0.34 + 0.37, level(0)).r - 0.5;
}

// How far `p` is outside the front of the new part. Without a front, far outside of it.
static float nebulaOutside(float3 p, constant NebulaFrame& f, texture3d<float> grain) {
    if (f.birth.w <= 0.0) { return 100.0; }
    float off = length(p - f.birth.xyz) - f.birth.w;
    // Only close to it, and without a step where that ends
    float near = saturate(2.5 * (0.9 - fabs(off)));
    return near <= 0.0 ? off : off + 0.8 * near * min(f.birth.w, 1.0) * nebulaRough(p, grain);
}

// How much there is of a star at `p`: those of the new part come with its front, and the others go.
static float nebulaThere(float3 p, bool isNew, constant NebulaFrame& f) {
    if (f.birth.w <= 0.0) { return isNew ? 0.0 : 1.0; }
    float inside = smoothstep(-0.1, 0.2, f.birth.w - length(p - f.birth.xyz));
    return isNew ? inside : 1.0 - inside;
}

// What the light of a star has made of the gas is drawn out away from it. `small` is how many texels of the
// grain a pixel is wide there, as a power of two: what is finer than a pixel would be loose dots.
static float nebulaStreaks(float3 p, float3 star, float flow, float small, texture3d<float> grain) {
    float3 away = p - star;
    float tight = log2(max(dot(away, away), 4e-4)) * -0.275 + 1.2;
    float3 q = away * exp2(tight) + float3(0.013, 0.021, -0.017) * flow;
    return grain.sample(nebulaSmall, q, level(small + tight)).r - 0.5;
}

// How far `p` is outside of what a star has blown clear. It is open to us, or what is in front would hide it.
// Close to its wall only, because nobody asks for more than that.
static float nebulaCleared(float3 away, float3 p, float room, texture3d<float> grain) {
    float r = length(away * float3(1.0, 1.0, away.z < 0.0 ? 0.45 : 1.0));
    if (r < 0.55 * room - 0.15) { return r - 0.7 * room; }
    if (r > 1.8 * room + 0.5) { return 0.6 * r - room; }
    return r * (1.0 + 0.8 * nebulaRough(p, grain)) - room;
}

static float3 nebulaRay(float2 ndc, constant NebulaFrame& f) {
    return f.ahead.xyz * f.eye.w + f.right.xyz * ndc.x * f.right.w + f.up.xyz * ndc.y * f.up.w;
}

static float3 nebulaPoint(float2 ndc, float z, constant NebulaFrame& f) {
    float3 ray = nebulaRay(ndc, f);
    return f.eye.xyz + ray * (z - f.eye.z) / ray.z;
}

// ---- the dust

struct NebulaDust {
    float edge;     // it begins at 0.5
    float dense;    // how much of it there is behind that, 0 to 1
    float seen;     // how much of the star's light gets here
    float streaks;
    float room;     // how far one can go from here without missing any
    float small;    // what `nebulaStreaks` takes
    float close;    // how much closer than before everything has got here, 0 to 1
    float3 at;      // in the volume, before it was moved
    float3 star;
};

static NebulaDust nebulaDustAt(float3 p, float outside, constant NebulaFrame& f, constant float4* stars,
                               float more, float small, texture3d<float> world,
                               texture3d<float> grain) {
    bool isInner = outside < 0.0;
    float4 part = isInner ? f.inner : f.outer;
    bool falls = !isInner && f.fall.x > 0.0;
    NebulaDust m;
    m.star = stars[0].xyz;
    m.at = falls ? nebulaSource(p, f, f.fall.x, grain) : p;
    if (f.swirl > 0.0) { m.at = nebulaWound(m.at, m.star, f.swirl); }
    float4 here = world.sample(nebulaClamp, nebulaVoxel(m.at, part.z), level(0));
    float edge = here.r + more, born = 10.0;
    m.dense = 1.0;
    m.small = small;
    m.close = 0.0;
    float room = max(0.8 * (max((0.5 - here.r) / 1.1, 2.0 * here.a) - 0.9 * more - 0.07), 0.0);
    if (falls) {
        float3 away = p - f.birth.xyz;
        m.close = f.fall.x / (1.0 + dot(away, away) / (kNebulaWell * kNebulaWell));
        float closer = 1.0 + (kNebulaDepth + 1.0) * m.close;
        room /= closer;
        m.small += log2(closer);
        // A Drop doesn't cut it to pieces. It is smoke that vanishes in the light.
        m.dense = 1.0 - m.close * smoothstep(0.0, 0.4, f.birth.w);
        // A dark lump of its own gathers there, and swallows what gets to it. That would be so small and so
        // close together that one ray would step across it, and the one next to it wouldn't.
        edge = mix(edge, 0.3, smoothstep(0.35, 0.70, m.close));
        born = length(away) - 0.46 * f.fall.x;
        if (born < 0.15) { born += (0.20 - 0.40 * nebulaRough(p * 2.6, grain)) * f.fall.x; }
        room = min(room, 0.7 * max(born - 0.10, 0.0));
    }
    m.seen = here.g;
    if (part.x > 0.0) {
        float off = nebulaCleared(p - m.star, p, part.x, grain);
        float open = smoothstep(-0.12, 0.02, off), wall = exp(-(off - 0.04) * (off - 0.04) * 160.0);
        edge = mix(0.15, edge + 0.07 * wall, open);
        m.seen = max(m.seen, 1.0 - smoothstep(-0.1, 0.2, off));
        room = off < -0.12 ? -0.7 * off : max(room - 0.06, 0.0);
    }
    if (f.birth.w > 0.0) {
        // Behind the front dust thickens, first where there is most of it, and ahead of it what is there
        // thins out in the same way. If either ended at the front, one would look at the face of a block.
        float wide = isInner ? f.fresh : 0.5 * f.fresh;
        float young = 1.0 - saturate(fabs(outside) / wide);
        young *= young;
        edge -= 0.75 * young;
        m.dense *= exp(-6.0 * young);
        if (!isInner) {
            // The shell of a Drop lights what it comes up to.
            float d = outside / 0.3;
            m.seen = max(m.seen, saturate(1.5 * f.shock.w) * exp(-d * d));
        }
        room = min(room, max(0.9 * fabs(outside), 0.15 * wide));
    }
    m.streaks = 0.0;
    if (edge > 0.42 || born < 0.10) {
        // Close enough for the finer grain to matter
        m.streaks = nebulaStreaks(m.at, m.star, f.flow, m.small, grain);
        edge += 0.23 * m.streaks * (1.0 - 0.7 * m.close);
        if (born < 0.10) {
            float lump = 0.5 - 2.5 * born + 0.62 * m.streaks * min(3.0 * f.fall.x, 1.0);
            edge = max(edge, lump) + 0.04 * f.fall.x * exp(-40.0 * (edge - lump) * (edge - lump));
        }
        room = 1.1 * max(0.5 - edge, 0.0);
    }
    m.edge = edge;
    m.room = room;
    return m;
}

// What is seen of the dust: light from its edges, light from the rest of it, how far away that is times how
// much there is of it, and how much of what is behind it all gets through
fragment float4 nebulaMarch(FSQuadOut in [[stage_in]], constant NebulaFrame& f [[buffer(0)]],
                            constant float4* stars [[buffer(1)]], constant float4& size [[buffer(2)]],
                            texture3d<float> inner [[texture(0)]], texture3d<float> outer [[texture(1)]],
                            texture3d<float> grain [[texture(2)]]) {
    // One of four pixels each time
    float2 at = floor(in.position.xy) * 2.0 + float2(f.turnX, f.turnY) + 0.5 + float2(f.jitterX, f.jitterY);
    float3 ray = nebulaRay(float2(at.x / size.x * 2.0 - 1.0, 1.0 - at.y / size.y * 2.0), f);
    ray /= ray.z;
    float slant = length(ray);
    float rims = 0.0, body = 0.0, through = 1.0, deep = 0.0;
    float z = kNebulaNear, last = z, before = 0.0, stride = 0.0;
    bool isIn = false;
    // It takes as many steps for the last tenth as for all the rest, so that counts as nothing.
    const float cut = 0.1;
    // Whoever skims along a lot of thin dust gives up at some point and sees what is behind it. With more
    // steps there are more crumbs in front of the gas, and on a Drop in the bowl they take the most time.
    for (int i = 0; i < 24 && z < kNebulaFar && through > cut; i++) {
        float3 p = f.eye.xyz + ray * (z - f.eye.z);
        float outside = nebulaOutside(p, f, grain), small = log2(z * float(grain.get_width()) / size.y);
        NebulaDust m = outside < 0.0 ? nebulaDustAt(p, outside, f, stars, size.z, small, inner, grain)
                                     : nebulaDustAt(p, outside, f, stars + 4, size.z, small, outer, grain);
        if (m.edge < (isIn ? 0.49 : 0.5)) {
            (last = z, before = m.edge, isIn = false);
            z += max(m.room / slant, m.edge > 0.45 ? 0.009 * z : 0.014 * z);
            continue;
        }
        if (!isIn) {
            // Back to where it begins. Everybody who looks this way finds the same place, so there is no
            // grain.
            isIn = true;
            stride = 0.011 * z;
            if (i > 0) { z = mix(last, z, saturate((0.5 - before) / (m.edge - before))) + 0.3 * stride; }
            continue;
        }
        float dust = nebulaDust(m.edge, m.close);
        // Darker where there is more of it on the side of the star
        float3 nearer = m.at + normalize(m.star - m.at) * 0.03;
        float rise = 0.20 * (nebulaStreaks(nearer, m.star, f.flow, m.small, grain) - m.streaks);
        float shade = exp(-4.0 * nebulaDust(m.edge + 1.6 * rise, m.close));
        float opaque = through * (1.0 - exp(-34.0 * dust * m.dense * stride * slant));
        float fall = nebulaFall(p - m.star);
        rims += opaque * m.seen * fall * shade;
        body += opaque * (0.035 * saturate(0.5 + 2.5 * m.streaks) + 0.16 * sqrt(m.seen) * fall);
        deep += opaque * z;
        through -= opaque;
        z += stride;
        stride *= 1.25;
    }
    return float4(rims, body, deep, max(through - cut, 0.0)) / (1.0 - cut);
}

// How far away the dust is that `nebulaMarch` has seen. That goes along with how much there is, because these
// pictures are mixed and filtered: halfway between an edge and the open sky there is still the edge, and not
// something in between that has neither.
static float nebulaFarOff(float4 dust) {
    return dust.w < 0.999 ? clamp(dust.z / (1.0 - dust.w), kNebulaNear, kNebulaFar) : kNebulaFar;
}

// ---- the last picture and this one

// Sharp between the texels: Catmull and Rom, in five looks.
static float4 nebulaSharp(texture2d<float> from, float2 uv, float2 size) {
    float2 at = uv * size, middle = floor(at - 0.5) + 0.5, t = at - middle;
    float2 w0 = t * (-0.5 + t * (1.0 - 0.5 * t)), w1 = 1.0 + t * t * (-2.5 + 1.5 * t);
    float2 w2 = t * (0.5 + t * (2.0 - 1.5 * t)), w3 = t * t * (-0.5 + 0.5 * t);
    float2 w12 = w1 + w2, p12 = (middle + w2 / w12) / size;
    float2 p0 = (middle - 1.0) / size, p3 = (middle + 2.0) / size;
    float4 c = from.sample(nebulaClamp, float2(p12.x, p0.y)) * w12.x * w0.y
             + from.sample(nebulaClamp, float2(p0.x, p12.y)) * w0.x * w12.y
             + from.sample(nebulaClamp, p12) * w12.x * w12.y
             + from.sample(nebulaClamp, float2(p3.x, p12.y)) * w3.x * w12.y
             + from.sample(nebulaClamp, float2(p12.x, p3.y)) * w12.x * w3.y;
    float all = w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y;
    return max(c / all, 0.0);
}

// Where `p` was in the last picture
static float2 nebulaBefore(float3 p, constant NebulaFrame& f) {
    float3 from = p - f.eyeBefore.xyz;
    float2 ndc = float2(dot(from, f.rightBefore.xyz) / f.rightBefore.w,
                        dot(from, f.upBefore.xyz) / f.upBefore.w)
               * f.eyeBefore.w / max(dot(from, f.aheadBefore.xyz), 0.01);
    return float2(0.5 + 0.5 * ndc.x, 0.5 - 0.5 * ndc.y);
}

// How new it is what is at `p`: 1 around the front, where dust comes and goes, and at the wall of a cavity
static float nebulaNews(float3 p, constant NebulaFrame& f, constant float4* stars, texture3d<float> grain) {
    float news = 0.0, outside = nebulaOutside(p, f, grain);
    if (f.birth.w > 0.0) {
        news = smoothstep(-f.fresh - 0.3, -f.fresh, outside)
             * (1.0 - smoothstep(0.5 * f.fresh, 0.5 * f.fresh + 0.1, outside));
    }
    bool isInner = outside < 0.0;
    float4 part = isInner ? f.inner : f.outer;
    if (part.y > 0.0) {
        float off = nebulaCleared(p - stars[isInner ? 0 : 4].xyz, p, part.x, grain);
        news = max(news, part.y * (1.0 - smoothstep(0.15, 0.4, off)));
    }
    return news;
}

fragment float4 nebulaResolve(FSQuadOut in [[stage_in]], constant NebulaFrame& f [[buffer(0)]],
                              constant float4* stars [[buffer(1)]], constant float4& size [[buffer(2)]],
                              texture2d<float> fresh [[texture(0)]], texture2d<float> past [[texture(1)]],
                              texture3d<float> grain [[texture(2)]]) {
    float2 at = floor(in.position.xy), turn = float2(f.turnX, f.turnY);
    float2 freshSize = float2(fresh.get_width(), fresh.get_height());
    float2 uvFresh = ((at - turn) * 0.5 + 0.5) / freshSize;
    bool isMine = all(fmod(at, 2.0) == turn);
    float4 now = fresh.sample(nebulaClamp, uvFresh);
    if (f.stir >= 1.0) { return now; }
    float2 ndc = float2((at.x + 0.5) / size.x * 2.0 - 1.0, 1.0 - (at.y + 0.5) / size.y * 2.0);
    float3 p = nebulaPoint(ndc, nebulaFarOff(now), f);
    bool isInner = f.birth.w > 0.0 && length(p - f.birth.xyz) < f.birth.w;
    float3 was = p;
    if (!isInner && f.fall.x != f.fall.y) {
        // What is here now was a little further out, or in. That is found in one step, because it is so
        // little.
        was += nebulaSource(p, f, f.fall.x, grain) - nebulaSource(p, f, f.fall.y, grain);
    }
    float2 uv = nebulaBefore(was, f);
    if (any(uv < 0.0) || any(uv > 1.0)) { return now; }
    float4 then = nebulaSharp(past, uv, float2(past.get_width(), past.get_height()));
    then.zw = past.sample(nebulaClamp, uv).zw;
    float share = isMine ? f.stir : 0.0, news = 0.0;
    if (f.birth.w > 0.0 || max(f.inner.y, f.outer.y) > 0.0) {
        // Something new, or something that is gone
        news = max(nebulaNews(p, f, stars, grain),
                   nebulaNews(nebulaPoint(ndc, nebulaFarOff(then), f), f, stars, grain));
    }
    // What is left of the last picture can't be far from everything that is seen around here now. Where it
    // is, all four pixels change and not only the one whose turn it is, or there would be a screen of dots.
    float4 sum = 0.0, squares = 0.0;
    for (int i = 0; i < 9; i++) {
        float2 d = float2(i % 3 - 1, i / 3 - 1);
        float4 next = fresh.sample(nebulaClamp, uvFresh + d / freshSize);
        float share = (2.0 - fabs(d.x)) * (2.0 - fabs(d.y)) / 16.0;
        sum += share * next;
        squares += share * next * next;
    }
    float4 room = sqrt(max(squares - sum * sum, 0.0)) * mix(2.2, 1.4, news) + 0.006;
    then = clamp(then, sum - room, sum + room);
    if (news > 0.01) {
        now = mix(now, sum, news);
        share = max(share, news);
    }
    return mix(then, now, share);
}

// ---- the picture

// What the three gases look like in one part of the cloud: sulfur at the edges of the dust, hydrogen in most
// of it and oxygen close to the stars, as the telescopes map them.
struct NebulaMix {
    float3 rims, pale, gas, hot;
    float3 ember;  // of the place where a star will be born
    float3 share;  // of the light that each of the three has
};

// In the order of StarNursery.sites
constant NebulaMix kNebulaOwn[6] = {
    { float3(1.00, 0.50, 0.17), float3(1.00, 0.84, 0.62), float3(0.66, 0.25, 0.11),
      float3(0.01, 0.30, 0.50), float3(0.0), float3(1.02, 0.52, 0.37) },
    { float3(1.00, 0.42, 0.14), float3(1.00, 0.80, 0.58), float3(0.76, 0.27, 0.16),
      float3(0.04, 0.26, 0.60), float3(0.0), float3(0.84, 0.44, 0.26) },
    { float3(1.00, 0.36, 0.26), float3(1.00, 0.78, 0.74), float3(0.72, 0.12, 0.22),
      float3(0.08, 0.30, 0.62), float3(0.0), float3(0.79, 0.84, 0.17) },
    { float3(1.00, 0.40, 0.16), float3(1.00, 0.84, 0.64), float3(0.84, 0.28, 0.13),
      float3(0.02, 0.44, 0.56), float3(0.0), float3(0.85, 0.62, 0.35) },
    { float3(1.00, 0.44, 0.20), float3(1.00, 0.84, 0.66), float3(0.74, 0.19, 0.17),
      float3(0.04, 0.42, 0.48), float3(0.0), float3(0.85, 0.66, 0.32) },
    { float3(1.00, 0.46, 0.22), float3(1.00, 0.80, 0.60), float3(0.76, 0.12, 0.16),
      float3(0.20, 0.24, 0.60), float3(0.0), float3(1.55, 1.55, 0.66) },
};

// Where in each Palette the colors of the rims, of the gas and of the hot gas are, and how far the next part
// goes on from there. Prism is good everywhere, and the four colors of a cover take turns. The others have
// stretches that are dark or gray.
constant float4 kNebulaPlaces[7] = {
    float4(0.05, 0.32, 0.62, 0.13), float4(0.94, 0.44, 0.07, 0.002), float4(0.03, 0.57, 0.86, 0.01),
    float4(0.10, 0.47, 0.62, 0.005), float4(0.00, 0.26, 0.12, 0.00), float4(0.0),
    float4(0.25, 0.00, 0.50, 0.25),
};

// The color of a Palette as that of a light: as bright as `light` if its hue can be, and with less gray in
// it. A pure blue has hardly any light that would show its shape, so none is quite pure.
static float3 nebulaTone(float t, float light, float top, constant VizUniforms& u) {
    float3 c = max(cosPalette(t, u), 0.0);
    float most = max(c.r, max(c.g, c.b));
    c = mix(c - 0.6 * min(c.r, min(c.g, c.b)), float3(most), 0.10);
    return c * min(light / max(dot(c, float3(0.2126, 0.7152, 0.0722)), 0.001),
                   top / max(max(c.r, max(c.g, c.b)), 0.001));
}

static NebulaMix nebulaMix(constant VizUniforms& u, int site) {
    NebulaMix m = kNebulaOwn[clamp(site, 0, 5)];
    // As much blue as green, or `mildRed` makes a yellow of it.
    m.ember = float3(0.90, 0.08, 0.13);
    if (!isOwn(u)) {
        float4 at = kNebulaPlaces[clamp(int(u.palette + 0.5), 0, 6)];
        at += at.w * float(site);
        m.rims = nebulaTone(at.x, 0.55, 1.0, u);
        m.pale = mix(m.rims, float3(max(m.rims.r, max(m.rims.g, m.rims.b))), 0.6);
        m.gas = nebulaTone(at.y, 0.25, 0.75, u);
        m.hot = nebulaTone(at.z, 0.27, 0.65, u);
        m.ember = m.gas * m.gas / max(max(m.gas.r, max(m.gas.g, m.gas.b)), 0.05);
    }
    return m;
}

// How loud the middle of the spectrum is at `x`, 0 to 1
static float nebulaMiddle(constant NebulaFrame& f, float x) {
    float at = saturate(x) * 7.0, i = min(floor(at), 6.0);
    int k = int(i);
    float a = k < 4 ? f.lowMiddle[k] : f.highMiddle[k - 4];
    float b = k < 3 ? f.lowMiddle[k + 1] : f.highMiddle[k - 3];
    return mix(a, b, smoothstep(0.0, 1.0, at - i));
}

// The band that a star of the cloud follows. StarNursery.glints has it for the gas around it.
static float nebulaOwnBand(constant float* bands, int star) {
    float x = 0.66 + 0.09 * float(star);
    return 0.5 * (bandAt(bands, x) + bandAt(bands, x + 0.045));
}

// How strong the light of the beats is at `p`. x: on its way out from the star, y: around the star, where it
// comes from. `blur` is how far `p` stands for, and `thin` how wide the front is, from 0 to 1.
static float2 nebulaWave(float3 p, constant NebulaFrame& f, constant float4* stars, float blur, float thin) {
    float2 wave = 0.0;
    for (int i = 0; i < 4; i++) {
        float away = length(p - stars[int(f.waveFrom[i])].xyz);
        float own = f.waveWide[i] * thin, wide = sqrt(own * own + blur * blur);
        float d = (away - f.waveAt[i]) / wide;
        wave += float2(f.waveLight[i] * own / wide * exp(-d * d),
                       f.waveFlash[i] * exp(-1.2 * away * away));
    }
    return wave;
}

// The eighth of the middle that `p` follows. They take turns around the star.
static float nebulaMiddleAt(float3 away, constant NebulaFrame& f) {
    float angle = atan2(away.y, away.x) / 6.2831853;
    return nebulaMiddle(f, 0.5 + 0.5 * sin(6.2831853 * (angle * 3.0 + length(away) * 0.45 + away.z * 0.3)));
}

static float nebulaLit(constant VizUniforms& u, constant NebulaFrame& f, float near) {
    return u.p[kNebulaGlow] * (0.34 + 0.74 * f.glow) * (1.0 + 0.8 * f.blaze * near);
}

// What a Build leaves of that light.
static float nebulaDim(bool isNew, constant NebulaFrame& f) {
    float dark = isNew ? f.fall.z : f.dark;
    return 1.0 - dark * (0.50 + 0.23 * dark);
}

// And what the last bars before a Drop that somebody knows of leave of the light of the star that is there
static float nebulaLast(bool isNew, constant NebulaFrame& f) { return isNew ? 1.0 : 1.0 - 0.72 * f.late; }

// The red light from the place where a star is born: deeper than its gas, and hotter in the middle
static float3 nebulaEmber(thread const NebulaMix& m, float heat) {
    return mix(m.ember, m.rims, saturate(heat));
}

// The light of the gas, as much of it as there is between us and every one of these places. It is soft, so a
// grid as coarse as that will do, and there is no grain in it. Nothing in here waits for the frames before:
// the beats and the bands are in it.
kernel void nebulaGas(constant VizUniforms& u [[buffer(0)]], constant NebulaFrame& f [[buffer(3)]],
                      constant float4* stars [[buffer(4)]], constant float4& size [[buffer(5)]],
                      texture3d<float, access::write> to [[texture(0)]],
                      texture3d<float> inner [[texture(1)]], texture3d<float> outer [[texture(2)]],
                      texture3d<float> grain [[texture(3)]], uint2 at [[thread_position_in_grid]]) {
    float2 ndc = (float2(at) + 0.5) / float2(to.get_width(), to.get_height()) * 2.0 - 1.0;
    float3 ray = nebulaRay(float2(ndc.x, -ndc.y), f);
    ray /= ray.z;
    float slant = length(ray);
    NebulaMix mixes[2] = { nebulaMix(u, int(f.inner.w)), nebulaMix(u, int(f.outer.w)) };
    float3 sum = 0.0;
    int count = int(to.get_depth());
    float grow = exp(kNebulaDeep / float(count)), z = kNebulaNear;
    for (int i = 0; i < count; i++) {
        float thick = z * (grow - 1.0), middle = z + 0.5 * thick;
        z += thick;
        float3 p = f.eye.xyz + ray * (middle - f.eye.z);
        float outside = nebulaOutside(p, f, grain);
        bool isInner = outside < 0.0;
        constant float4* own = isInner ? stars : stars + 4;
        float4 part = isInner ? f.inner : f.outer;
        float3 star = own[0].xyz, source = p;
        if (!isInner && f.fall.x > 0.0) { source = nebulaSource(p, f, f.fall.x, grain); }
        if (f.swirl > 0.0) { source = nebulaWound(source, star, f.swirl); }
        float3 voxel = nebulaVoxel(source, part.z);
        float4 here = isInner ? inner.sample(nebulaClamp, voxel, level(0))
                              : outer.sample(nebulaClamp, voxel, level(0));
        float edge = here.r + size.z, seen = here.g;
        float gas = saturate(1.3 * here.b - 0.12);
        gas *= gas;
        float3 away = p - star;
        if (part.x > 0.0) {
            float off = nebulaCleared(away, p, part.x, grain);
            float open = smoothstep(-0.12, 0.02, off), wall = exp(-(off - 0.04) * (off - 0.04) * 60.0);
            edge = mix(0.15, edge, open);
            gas = gas * (0.06 + 0.94 * open) + 0.11 * wall * smoothstep(0.0, 0.3, part.x);
            seen = max(seen, 1.0 - smoothstep(-0.1, 0.2, off));
        }
        if (f.birth.w > 0.0) {
            float d = outside / f.frontSoft;
            gas *= 1.0 - exp(-d * d);
            // Behind a shock it is thin at first.
            if (isInner) { gas *= 1.0 - 0.5 * f.shock.w * smoothstep(0.1, 0.5, length(away)); }
        }
        gas *= (1.0 - nebulaDust(edge)) * smoothstep(-0.1, 0.5, edge + 0.25 * seen) * size.w;
        // Oxygen close to the star, hydrogen further out, and not much of a stretch that has both, or it
        // would be gray.
        float burn = seen * nebulaFall(away), hot = burn * burn;
        hot *= hot;
        hot /= hot + 0.045;
        float cool = gas * (burn * (1.0 - hot) * (1.0 - 0.6 * hot) * 2.4 + 0.008);
        hot *= gas * burn * 2.0;
        NebulaMix m = mixes[isInner ? 0 : 1];
        float near = exp(-0.9 * dot(away, away)), lit = nebulaLit(u, f, near), loud = nebulaMiddleAt(away, f);
        float2 waves = nebulaWave(p, f, stars, 0.4 * thick, 1.0) / (1.0 + float2(2.0, 1.1) * burn);
        float wave = waves.x + waves.y;
        float3 light = m.gas * cool * m.share.y * (0.21 + 0.58 * f.bass + 0.66 * loud + 4.4 * wave)
                     + m.hot * hot * m.share.z * (0.20 + 1.05 * f.bass * near + 0.42 * loud + 3.9 * wave);
        // The smaller ones light what is close to them, each with its own band.
        float3 glint = 0.0;
        for (int k = 0; k < 3; k++) {
            float3 d = p - own[k + 1].xyz;
            glint[k] = exp(-4.0 * dot(d, d));
        }
        light += mix(m.hot, m.pale, 0.35) * dot(glint, f.glints.yzw) * (3.0 * cool + 2.0 * hot + 0.012);
        // Next to the star it is nearly white.
        light = mix(light, float3(dot(light, float3(0.4))), 0.55 * smoothstep(1.0, 4.5, burn));
        light *= lit * nebulaDim(isInner, f) * nebulaLast(isInner, f);
        if (f.fall.w > 0.0) {
            // Red light from the place where a star is born
            float3 q = p - f.birth.xyz;
            float q2 = dot(q, q);
            float glow = 0.25 / (0.03 + q2 * (1.0 + 3.0 * q2));
            light += nebulaEmber(mixes[1], 0.12 * glow) * f.fall.w * (0.02 + 2.0 * gas) * glow;
        }
        sum += light * thick * slant;
        to.write(float4(sum, 1.0), uint3(at, i));
    }
}

// Soft between its places: a cubic B-spline, in four looks
static float4 nebulaGasAt(texture3d<float> gas, float2 uv, float z) {
    float3 size = float3(gas.get_width(), gas.get_height(), gas.get_depth());
    float2 at = uv * size.xy - 0.5, base = floor(at), t = at - base;
    float2 t2 = t * t, t3 = t2 * t;
    float2 w1 = (3.0 * t3 - 6.0 * t2 + 4.0) / 6.0, w3 = t3 / 6.0;
    float2 g1 = w3 + (-3.0 * t3 + 3.0 * t2 + 3.0 * t + 1.0) / 6.0, g0 = 1.0 - g1;
    float2 a = (base - 0.5 + w1 / g0) / size.xy, b = (base + 1.5 + w3 / g1) / size.xy;
    float d = log(z / kNebulaNear) / kNebulaDeep - 0.5 / size.z;
    return g0.y * (g0.x * gas.sample(nebulaClamp, float3(a, d), level(0))
                   + g1.x * gas.sample(nebulaClamp, float3(b.x, a.y, d), level(0)))
         + g1.y * (g0.x * gas.sample(nebulaClamp, float3(a.x, b.y, d), level(0))
                   + g1.x * gas.sample(nebulaClamp, float3(b, d), level(0)));
}

// What a Drop sends out from its star: a thin shell of gas, sharp on its outside, brightest where one looks
// along it, torn into threads and nowhere round. Here and not in the grid, which is too coarse for anything
// this thin. x: its edge, y: its face.
static float2 nebulaShock(float3 ray, float4 g, constant NebulaFrame& f, constant float4* stars,
                          texture3d<float> tile) {
    float3 star = stars[int(f.shock.x)].xyz, to = star - f.eye.xyz;
    float along = dot(to, ray), beside = length(ray * along - to), far = f.shock.y;
    if (beside > far * 1.4 + 0.05) { return 0.0; }
    float3 side = (ray * along - to) / max(beside, 1e-3);
    // Its shape is looked up on a sphere that isn't any smaller than this, or it would have a corner at every
    // texel. Only the two smooth ones will do, because the lumps have creases.
    float3 on = star + side * max(far, 0.5);
    float4 torn = tile.sample(nebulaTile, on * 0.33 + 0.13, level(0)) - 0.5;
    float here = far * (1.0 + (0.50 * torn.b + 0.35 * torn.a) * smoothstep(0.0, 0.6, far));
    float x = beside / here, thin = f.shock.z, open = mix(g.w, 1.0, smoothstep(-0.05, 0.10, g.z - star.z));
    float inside = max(1.0 - x * x, 0.0);
    float edge = x < 1.0 ? pow(thin / (inside + thin), 1.2) : exp(-pow((x - 1.0) / (0.35 * thin), 2.0));
    // In places there is hardly any of it.
    float3 by = (star + side * max(beside, 0.35)) * 0.8 + 0.5 * torn.baa;
    float line = tile.sample(nebulaTile, by, level(0)).g;
    float some = smoothstep(-0.16, 0.16, torn.a + 0.5 * torn.b);
    float face = 0.0;
    if (x < 1.0) {
        for (int i = -1; i <= 1; i += 2) {
            float3 p = f.eye.xyz + ray * (along + float(i) * here * sqrt(inside));
            float vein = tile.sample(nebulaTile, p * 0.5 + 0.4 * torn.baa, level(0)).g;
            vein *= vein;
            face += vein * vein * g.w;
        }
        // The larger it is, the less of a line there may be around it.
        face *= smoothstep(0.0, 0.3 * saturate(far - 0.5), inside);
    }
    // As long as it is small it is only a glow. A thin line around that would be a ring.
    float isShell = smoothstep(0.28, 0.80, far) * (1.0 - smoothstep(0.9, 1.7, far));
    return float2(edge * open * (0.08 + 1.6 * line * line) * (0.25 + some) * isShell,
                  face * min(sqrt(thin / (inside + thin)), 0.7) * smoothstep(0.05, 0.4, far)
                      * mix(inside * inside, 1.0, smoothstep(0.25, 0.7, far))) * f.shock.w;
}

// What color all of it has in this frame. At the size of the dust: nothing in here is finer than that, and at
// that of the canvas it took a third of the frame.
fragment float4 nebulaColor(FSQuadOut in [[stage_in]], constant VizUniforms& u [[buffer(0)]],
                            constant NebulaFrame& f [[buffer(3)]], constant float4* stars [[buffer(4)]],
                            texture2d<float> seen [[texture(0)]], texture3d<float> gases [[texture(1)]],
                            texture3d<float> grain [[texture(2)]], texture3d<float> tile [[texture(3)]]) {
    float4 g = seen.read(uint2(in.position.xy));
    g.z = nebulaFarOff(g);
    float2 ndc = in.uv * 2.0 - 1.0, uv = float2(in.uv.x, 1.0 - in.uv.y);
    float3 c = 0.0;
    if (g.w < 0.98) {
        float3 p = nebulaPoint(ndc, g.z, f);
        float outside = nebulaOutside(p, f, grain);
        bool isInner = outside < 0.0;
        constant float4* own = isInner ? stars : stars + 4;
        NebulaMix m = nebulaMix(u, int(isInner ? f.inner.w : f.outer.w));
        float3 away = p - own[0].xyz;
        float lit = nebulaLit(u, f, exp(-0.9 * dot(away, away))) * nebulaDim(isInner, f)
                  * nebulaLast(isInner, f);
        // Edges are small, so they show best that light comes by. It is on one after the other. In a Build
        // everything around them is dark, and those of a part that is still coming get brighter anyway. There
        // they would flash with all of it. More Glow has made them bright already, so it doesn't count twice.
        float2 waves = nebulaWave(p, f, stars, 0.0, 0.5);
        float still = isInner ? mix(0.35, 1.0, smoothstep(0.8, 2.5, -outside)) : 1.0 - 0.75 * f.dark;
        float wave = 2.6 * still * waves.x / max(u.p[kNebulaGlow], 1.0) + 0.5 * waves.y;
        float loud = nebulaMiddleAt(away, f);
        float d = (length(p - stars[int(f.shock.x)].xyz) - f.shock.y) / (2.0 * f.shock.z);
        wave += 1.5 * f.shock.w * exp(-d * d);
        float2 e = g.xy * g.xy / (g.xy + float2(0.10, 0.16));
        float rims = e.x * (0.12 + 2.5 * loud + 9.0 * wave) * lit * m.share.x;
        float body = e.y * (0.46 + 0.58 * f.bass + 0.50 * loud) * lit * m.share.y;
        // The brighter an edge, the paler. Where it is dim, more than its red has to be left, or `mildRed`
        // makes olive of it.
        float3 dull = m.rims * float3(0.95, 0.80, 0.70) + float3(0.0, 0.03, 0.09);
        c = mix(dull, m.pale, rims / (rims + 0.5)) * rims + m.gas * body;
        if (f.fall.w > 0.0) {
            // What is in there shines through where the dust is thin, and most of all in the middle: a rim of
            // light around it would make a ball of it.
            float3 q = p - f.birth.xyz, ahead = normalize(nebulaRay(ndc, f)), to = f.birth.xyz - f.eye.xyz;
            // It comes from further in, so how rough the dust is there doesn't count for much.
            q -= 0.75 * dot(q, ahead) * ahead;
            float q2 = dot(q, q), vein = tile.sample(nebulaTile, (f.birth.xyz + q) * 0.7, level(0)).g;
            vein *= vein;
            float beside = dot(to, to) - dot(to, ahead) * dot(to, ahead);
            float glow = f.fall.w * (0.12 + 3.0 * vein * vein) / (1.0 + 30.0 * q2 + 300.0 * q2 * q2)
                       * (1.0 + 5.0 * f.late * exp(-25.0 * beside)) * mix(1.0, exp(-6.0 * beside), f.late);
            c += nebulaEmber(m, 0.5 * glow) * glow * (1.0 - g.w);
        }
    }
    float4 all = nebulaGasAt(gases, uv, kNebulaFar);
    float4 gas = all;
    if (g.w < 0.98) {
        float4 front = nebulaGasAt(gases, uv, g.z);
        gas = front + g.w * (all - front);
    }
    // The grid has no room for threads. So they are looked up where most of the light is.
    float3 middle = nebulaPoint(ndc, 3.0, f);
    float4 bend = tile.sample(nebulaTile, middle * 0.21 + float3(0.0, 0.0, 0.004) * f.flow, level(0)) - 0.5;
    float3 place = middle * 0.62 + 0.55 * bend.baa + float3(0.004, 0.006, 0.0) * f.flow;
    float2 threads = tile.sample(nebulaTile, place, level(0)).rg;
    gas.rgb *= max(0.45 + 1.9 * threads.g * threads.g + 1.3 * (threads.r - 0.5) + 0.8 * bend.r, 0.08);
    float much = dot(gas.rgb, float3(1.0));
    c += 0.9 * gas.rgb * much / (much + 0.22) / (1.0 + 0.4 * much);
    // The star itself, through what is in front of it
    float3 ray = normalize(nebulaRay(ndc, f));
    for (int part = 0; part < 2; part++) {
        float4 own = stars[4 * part];
        float3 to = own.xyz - f.eye.xyz;
        float along = dot(to, ray), r2 = dot(to, to) - along * along;
        float there = nebulaThere(own.xyz, part == 0, f);
        if (there <= 0.0) { continue; }
        float open = there * mix(g.w, 1.0, smoothstep(-0.05, 0.10, g.z - own.z));
        c += float3(0.80, 0.92, 1.0) * open * nebulaDim(part == 0, f) * nebulaLast(part == 0, f)
           * nebulaLit(u, f, 1.0) * 0.005
           / (0.004 + r2) * exp(-3.0 * r2);
    }
    if (f.shock.w > 0.0) {
        NebulaMix m = nebulaMix(u, int(f.shock.x < 4.0 ? f.inner.w : f.outer.w));
        // It is gas that has been swept up, so there is less of it where there is little. With a lot of Glow
        // it has no room to be brighter than the rest. Without either of these it would only flash.
        float some = min(0.2 + 1.2 * u.p[kNebulaDensity], 1.0);
        float2 shell = nebulaShock(ray, g, f, stars, tile) * nebulaLit(u, f, 0.0)
                     * some / max(0.8 * u.p[kNebulaGlow], 1.0);
        c += mix(m.rims, m.pale, saturate(shell.x)) * shell.x * 2.4 + m.hot * shell.y * 2.6;
        // And before that there is a flare. That is gas as well: where there is little of it or little light,
        // the sky is black again at once, and that was a flash.
        float flare = f.blaze * some * min(0.2 + 0.8 * u.p[kNebulaGlow], 1.0);
        float3 to = stars[int(f.shock.x)].xyz - f.eye.xyz;
        float along = dot(to, ray), beside = dot(to, to) - along * along;
        c += m.pale * flare * (1.0 - smoothstep(0.1, 0.9, f.shock.y)) * 0.06 / (0.03 + beside)
           * exp(-4.0 * beside) * mix(g.w, 1.0, smoothstep(-0.05, 0.10, g.z - stars[int(f.shock.x)].z));
    }
    c = max(mix(float3(dot(c, float3(0.2126, 0.7152, 0.0722))), c, 1.15), 0.0);
    return float4(c, 1.0);
}

fragment float4 nebulaShow(FSQuadOut in [[stage_in]], texture2d<float> colored [[texture(0)]]) {
    return nebulaSharp(colored, float2(in.uv.x, 1.0 - in.uv.y),
                       float2(colored.get_width(), colored.get_height()));
}

struct NebulaStar {
    float4 position [[position]];
    float2 at [[center_no_perspective]];     // in pixels from its middle
    float3 light [[center_no_perspective]];
    float3 halo [[center_no_perspective]];
    // How wide the core is, how much of the spikes there is and how far they reach, and how wide the halo is.
    // None of these can be [[flat]]: with that, the M6 leaves out stretches of strips.
    float4 shape [[center_no_perspective]];
};

vertex NebulaStar nebulaStarVertex(uint corner [[vertex_id]], uint id [[instance_id]],
                                   constant VizUniforms& u [[buffer(0)]], constant float* bands [[buffer(1)]],
                                   constant NebulaFrame& f [[buffer(3)]],
                                   constant float4* stars [[buffer(4)]],
                                   texture2d<float> seen [[texture(0)]]) {
    // The eight that light the cloud come last, and the first ones are the clusters around the brightest of
    // them. Both belong to a part of it and come with its front. The sky is behind all of them and stays.
    int own = int(id) - kNebulaField;
    int young = own < 0 && id < uint(2 * kNebulaYoung) ? int(id) / kNebulaYoung : -1;
    bool isSky = own < 0 && young < 0, isNew = own >= 0 ? own < 4 : young == 0;
    // Which one it is of its part, and not of all instances: when that part has arrived, it is drawn as the
    // other one, and nobody may change places then.
    uint which = own >= 0 ? kNebulaField + uint(own % 4) : young >= 0 ? id % uint(kNebulaYoung) : id;
    uint seed = which * 6u + (isSky ? 0u : 900001u * uint((isNew ? f.inner.w : f.outer.w) + 1.0));
    float a = scatter(seed + 1u), b = scatter(seed + 2u), c = scatter(seed + 3u), d = scatter(seed + 4u);
    float e = scatter(seed + 5u), g = scatter(seed + 6u);
    // Most are far behind it all, and some of them in it.
    float far = id % 5u == 0u ? mix(1.4, 6.0, e) : 9.0;
    float2 sky = (float2(a, b) * 2.0 - 1.0) * 1.12 * float2(f.right.w, f.up.w);
    float3 p = float3(sky * far / kNebulaLens, far);
    // Each is a little brighter than the next, so a handful stand out and thousands are dust. They like
    // company.
    float strength = min(0.028 * pow(c, -0.9), 12.0) * u.p[kNebulaStars];
    float crowd = 0.6 * vnoise(sky * 1.7 + 11.0) + 0.4 * vnoise(sky * 4.3 + 5.0);
    strength *= 0.25 + 1.5 * smoothstep(0.32, 0.68, crowd);
    if (!isSky) {
        float3 home = stars[own >= 0 ? own : 4 * young].xyz;
        if (own >= 0) {
            strength = 26.0 * stars[own].w * (own % 4 == 0 ? 1.0 : 4.0);
            p = home;
            d = 0.85;
        } else {
            float r = 0.05 + 0.50 * a * sqrt(a), angle = 6.2831853 * b;
            p = home + float3(r * cos(angle), r * sin(angle), 0.4 * r * (2.0 * e - 1.0));
            strength = min(0.35 * pow(c, -0.7), 5.0) * u.p[kNebulaStars];
            d = 0.55 + 0.45 * d;
        }
        strength *= nebulaThere(p, isNew, f);
    }
    float3 from = p - f.eye.xyz;
    float z = dot(from, f.ahead.xyz);
    float2 ndc = float2(dot(from, f.right.xyz) / f.right.w, dot(from, f.up.xyz) / f.up.w) * f.eye.w / z;
    float2 uv = float2(0.5 + 0.5 * ndc.x, 0.5 - 0.5 * ndc.y);
    float4 front = seen.sample(nebulaClamp, uv, level(0));
    // Wide, because how far away thin dust is changes a little with every frame.
    float through = mix(front.w * front.w, 1.0, smoothstep(-0.15, 0.25, nebulaFarOff(front) - p.z));
    float px = u.resolution.y / 1200.0;
    float band = heard(u, own >= 0 ? nebulaOwnBand(bands, own % 4) : bandAt(bands, 0.64 + 0.36 * g));
    // Also in silence they aren't quite still.
    if (own < 0) { strength *= 0.40 + 2.1 * band + 0.10 * sin(u.time * (0.9 + 1.7 * e) + 40.0 * g); }
    // They go out one after the other while everything falls together.
    strength *= through * (1.0 - smoothstep(0.0, 0.25, (isNew || isSky ? f.fall.z : f.dark) * 1.3 - e));
    // The brighter it is, the wider it glows. Most of them only are a point.
    float glow = own % 4 == 0 && own >= 0 ? 0.0 : 0.016 * smoothstep(0.5, 3.0, strength) * sqrt(strength);
    if (own >= 0) { glow *= 1.0 + 4.0 * band; }
    float wide = px * (2.0 + 3.4 * sqrt(strength));
    float core = max(0.60 * px, 0.60) * (1.0 + 0.5 * saturate(log2(max(strength, 0.01) * 20.0) * 0.12));
    if (own >= 0) { core *= 1.6; }
    float spikes = smoothstep(1.6, 6.0, strength);
    float size = max(core * 4.0 + spikes * 90.0 * px * sqrt(strength / 8.0), glow > 0.0 ? 2.8 * wide : 0.0);
    float2 at = float2(corner & 1u, corner >> 1u) * 2.0 - 1.0;
    NebulaStar out;
    out.at = at * size;
    out.position = float4(ndc + out.at * 2.0 / u.resolution, 0.0, 1.0);
    if (strength < 0.002) { out.position = float4(2.0, 2.0, 0.0, 1.0); }
    float3 warm = float3(1.0, 0.55, 0.28), white = float3(1.0, 0.93, 0.85), blue = float3(0.62, 0.78, 1.0);
    float3 color = mix(mix(warm, white, smoothstep(0.0, 0.55, d)), blue, smoothstep(0.55, 1.0, d));
    if (!isOwn(u)) {
        // The same photograph, developed in another way: their colors are a hint of those of the gas.
        float3 hue = max(cosPalette(0.32 + 0.3 * d, u), 0.0);
        color = mix(float3(1.0), hue / max(max(hue.r, max(hue.g, hue.b)), 0.05), 0.55);
    }
    // In a small window a star can't get smaller than a pixel, so it gets dimmer.
    float tiny = min(px, 1.0);
    out.light = color * min(strength, 30.0) * tiny;
    out.halo = color * glow;
    out.shape = float4(core, spikes, 11.0 * core * tiny, wide);
    return out;
}

fragment float4 nebulaStarFragment(NebulaStar in [[stage_in]]) {
    float2 p = in.at;
    float r2 = dot(p, p), w2 = in.shape.x * in.shape.x;
    float light = exp(-r2 / (2.0 * w2));
    if (in.shape.y > 0.0) {
        float2 q = rot2(p, 0.32);
        float2 across = fabs(q.yx), along = fabs(q);
        float2 arm = exp(-across * across / (1.6 * w2)) * exp(-along / in.shape.z);
        light += 0.10 * in.shape.y * (arm.x + arm.y) + 0.02 / (1.0 + r2 / (20.0 * w2));
    }
    return float4(in.light * light + in.halo * exp(-r2 / (2.0 * in.shape.w * in.shape.w)), 1.0);
}
