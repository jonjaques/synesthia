// The land under the aurora: mountains in the snow, drawn once and then only lit.

#include "Shared.h"

// Mirrored by AuroraNight.Land.
struct AuroraPlace {
    float2 size;       // of the picture of the land, in heights of the canvas
    float horizon;     // above its lower edge
    float seed;
    float zoom;        // half the width of the view one height of the canvas is
    float away;        // to the mountains, in km
    float high;        // … and how high they get
    float shore;       // to the other side of the lake
    float4 peaks[4];   // where, how far, how high and how wide, in km
};
static_assert(sizeof(AuroraPlace) == 96, "AuroraPlace must stay like AuroraNight.Land");

// A slope at every corner of a grid, and what lies between them, with its own slope in y and z.
static float2 landSlope(int2 cell) {
    uint h = scramble(uint(cell.x) * 1597334677u ^ uint(cell.y) * 3812015801u);
    float a = float(h) * (6.2831853 / 4294967295.0);
    float c;
    float s = sincos(a, c);
    return float2(c, s);
}
static float landNoise(float2 p) {
    int2 i = int2(floor(p));
    float2 f = p - floor(p);
    float2 w = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float a = dot(landSlope(i), f), b = dot(landSlope(i + int2(1, 0)), f - float2(1.0, 0.0));
    float c = dot(landSlope(i + int2(0, 1)), f - float2(0.0, 1.0)), d = dot(landSlope(i + 1), f - 1.0);
    return 1.41 * mix(mix(a, b, w.x), mix(c, d, w.x), w.y);
}

// Ridges on ridges: F. K. Musgrave's ridged multifractal. Each octave only roughens what is high already.
static float landRidges(float2 p, int octaves) {
    float sum = 0.0, share = 0.5, weight = 1.0;
    const float2x2 turn = float2x2(0.80, 0.60, -0.60, 0.80);
    for (int i = 0; i < octaves; i++) {
        float n = 1.0 - fabs(landNoise(p));
        n *= n * weight;
        weight = saturate(n * 1.9);
        sum += n * share;
        share *= 0.47;
        p = turn * p * 2.03 + 17.1;
    }
    return sum;
}

static float landShore(float x, constant AuroraPlace& place) {
    float seed = place.seed * 11.3;
    return place.shore + 1.6 * landNoise(float2(x * 0.21, 3.0 + seed))
         + 0.35 * landNoise(float2(x * 1.3, seed));
}

static float landHeight(float2 p, constant AuroraPlace& place, int octaves) {
    float2 seed = float2(place.seed * 37.7, place.seed * 11.3);
    float2 bent = p + 0.7 * float2(landNoise(p * 0.27 + seed), landNoise(p * 0.27 - seed + 5.0));
    float shape = 0.0;
    for (int i = 0; i < 4; i++) {
        float4 peak = place.peaks[i];
        float2 off = (bent - peak.xy) / peak.w;
        shape = max(shape, peak.z * exp(-1.5 * (sqrt(dot(off, off) + 0.16) - 0.4)));
    }
    float range = place.high * smoothstep(place.shore, place.away, p.y)
                * (0.55 + 1.1 * landNoise(p * float2(0.17, 0.12) + seed));
    float rough = landRidges(bent * 0.40 + seed, octaves);
    float shore = landShore(p.x, place);
    // Foothills come first, and everything alpine behind them.
    float hills = 0.16 * (0.5 + landNoise(p * 0.45 - seed) + 0.35 * landNoise(p * 1.4 + seed));
    float inland = p.y - shore;
    float h = (max(range, 0.0) + shape) * (0.12 + 1.15 * rough) * smoothstep(0.6, 5.0, inland)
            + hills * smoothstep(0.0, 1.6, inland);
    // What would lie below the lake behind its shore is a frozen one.
    return inland > 0.0 ? max(h, 0.0) + 0.012 * min(inland * 4.0, 1.0) : -0.01;
}

constant float kLandNear = 0.8, kLandFar = 34.0;
constant float kLandEye = 0.03;
constant int kLandSteps = 3072;

static float landWay(float x, constant AuroraPlace& place, float across) {
    return ((x + 0.5) / across - 0.5) * place.size.x * place.zoom;
}

// How far away the land is in every pixel. A column at a time: whoever walks away from the camera sees a
// piece of land only if it is higher in the picture than all before it.
kernel void auroraLandFar(uint x [[thread_position_in_grid]],
                          constant AuroraPlace& place [[buffer(0)]],
                          constant uint& first [[buffer(1)]],
                          texture2d<float, access::write> far [[texture(0)]]) {
    x += first;
    float2 size = float2(far.get_width(), far.get_height());
    float way = landWay(float(x), place, size.x);
    int filled = 0, rows = int(size.y);
    float before = -1e3, zBefore = kLandNear;
    float pace = pow(kLandFar / kLandNear, 1.0 / float(kLandSteps)), z = kLandNear;
    for (int i = 0; i <= kLandSteps && filled < rows; i++, z *= pace) {
        float h = landHeight(float2(way * z, z), place, 9);
        // In rows from the lower edge.
        float y = ((max(h, 0.0) - kLandEye) / (z * place.zoom) + place.horizon) / place.size.y * size.y;
        while (filled < rows && float(filled) + 0.5 < y) {
            float share = saturate((float(filled) + 0.5 - before) / max(y - before, 1e-4));
            far.write(h < 0.0 ? 0.0 : mix(zBefore, z, share), uint2(x, uint(rows - 1 - filled)));
            filled++;
        }
        before = y;
        zBefore = z;
    }
    for (; filled < rows; filled++) { far.write(0.0, uint2(x, uint(rows - 1 - filled))); }
}

struct AuroraLand {
    float4 surface;  // which way it faces and how much light it gives back, see auroraLit
    float4 mask;     // whether there is any, the air before it, …
};

static AuroraLand landPacked(float3 normal, float albedo, float open, float haze, float cover) {
    AuroraLand out;
    float a = albedo * open;
    out.surface = float4(0.5 * (normal * a + 1.0), a) * cover;
    out.mask = float4(cover, haze * cover, 0.0, cover);
    return out;
}

// Trees come in sizes that go with how far away they stand. If each were as large as its own place says, the
// rows would run across the picture.
static int landTreeSize(float z) { return int(floor(log2(z) * 1.5)); }
static float landTreeHeight(int size, constant AuroraPlace& place) {
    return clamp(0.020 / (place.zoom * exp2(float(size) / 1.5)), 0.0030, 0.0085);
}

// How far away the land is where a tree stands in the picture, or 0 where there is none.
static float landTreeGround(float2 at, constant AuroraPlace& place, texture2d<float> far) {
    float2 size = float2(far.get_width(), far.get_height());
    float2 texel = float2(at.x / place.size.x + 0.5, 1.0 - (at.y + place.horizon) / place.size.y) * size;
    if (any(texel < 0.0) || any(texel >= size)) { return 0.0; }
    return far.read(uint2(texel)).x;
}

// How much of a wood there is at a place: on low and even land, and not in the glades. It is asked where a
// tree stands and not in every pixel, or the trees at the edge of a wood were cut off flat.
static float landForest(float2 p, constant AuroraPlace& place) {
    const float e = 0.03;
    float h = landHeight(p, place, 8);
    float2 slope = float2(landHeight(p + float2(e, 0.0), place, 8),
                          landHeight(p + float2(0.0, e), place, 8)) - h;
    float even = e / sqrt(e * e + dot(slope, slope));
    float rough = landNoise(p * 9.0);
    float glades = landNoise(p * float2(0.9, 0.7) + 3.0) + 0.6 * landNoise(p * float2(2.6, 1.7));
    return smoothstep(0.30, 0.12, h + 0.06 * rough) * smoothstep(0.62, 0.80, even)
         * smoothstep(0.006, 0.02, h) * smoothstep(0.30, -0.15, glades);
}

// What it looks like there.
kernel void auroraLandFace(uint2 texel [[thread_position_in_grid]],
                           constant AuroraPlace& place [[buffer(0)]],
                           constant uint& first [[buffer(1)]],
                           texture2d<float> far [[texture(0)]],
                           texture2d<float, access::write> surface [[texture(1)]],
                           texture2d<float, access::write> mask [[texture(2)]]) {
    texel.x += first;
    float2 size = float2(far.get_width(), far.get_height());
    float z = far.read(texel).x;
    if (z <= 0.0) {
        surface.write(float4(0.0), texel);
        mask.write(float4(0.0), texel);
        return;
    }
    float2 at = float2(((float(texel.x) + 0.5) / size.x - 0.5) * place.size.x,
                       (1.0 - (float(texel.y) + 0.5) / size.y) * place.size.y - place.horizon);
    float2 p = float2(at.x * place.zoom * z, z);
    float e = max(0.5 * place.zoom * place.size.x / size.x * z, 0.002);
    // The lake is as high as its shore, or that would be a cliff.
    float4 around = max(float4(landHeight(p - float2(e, 0.0), place, 11),
                               landHeight(p + float2(e, 0.0), place, 11),
                               landHeight(p - float2(0.0, e), place, 11),
                               landHeight(p + float2(0.0, e), place, 11)), 0.0);
    float3 normal = normalize(float3(around.x - around.y, 2.0 * e, around.z - around.w));
    // How much of the sky it sees: up to the horizon in a few directions.
    float open = 0.0, here = landHeight(p, place, 7);
    for (int i = 0; i < 5; i++) {
        float a = (float(i) + scatter(int2(texel))) * 1.2566;
        float2 to = float2(cos(a), sin(a));
        float steep = 0.0;
        for (int k = 0; k < 4; k++) {
            float d = 0.04 * exp2(float(k) * 1.6);
            steep = max(steep, (landHeight(p + to * d, place, 6) - here) / d);
        }
        open += 1.0 - steep / sqrt(1.0 + steep * steep);
    }
    open /= 5.0;
    float rough = landNoise(p * 9.0) * 0.5 + landNoise(p * 31.0) * 0.3 + landNoise(p * 83.0) * 0.2;
    float snow = smoothstep(0.42, 0.60, normal.y + 0.18 * rough);
    // The wind has left waves in it.
    float drifts = landNoise(p * float2(1.7, 5.0) + 9.0) + 0.7 * landNoise(p * float2(5.0, 14.0));
    float albedo = mix(0.13 + 0.08 * rough, 0.72 + 0.20 * drifts, snow);
    // Trees stand one behind the other in rows, and the snow lies on their tips. Those that reach up to here
    // can stand on land that is much closer, where they are larger.
    float covered = 0.0, tip = 0.0, dusted = 0.0;
    int size0 = landTreeSize(z);
    for (int closer = 2; closer >= 0 && covered == 0.0; closer--) {
        int large = size0 - closer;
        float tall = landTreeHeight(large, place);
        for (int k = 0; k < 7 && covered == 0.0; k++) {
            float row = floor(at.y / (0.20 * tall)) - float(6 - k);
            float wide = 0.55 * tall, first = scatter(uint(int(row) + 5000)) * 40.0 + 900.0;
            float across = at.x / wide + first;
            for (int side = 0; side < 2 && covered == 0.0; side++) {
                float cell = floor(across) + float(side);
                float2 lot = float2(scatter(int2(int(cell), int(row) + 700)),
                                    scatter(int2(int(cell) + 9000, int(row))));
                float high = 0.55 + 0.7 * lot.y * lot.y;
                float2 foot = float2(cell + 0.6 * (lot.y - 0.5), (row + 1.4 * lot.x) * 0.20 * tall);
                float up = (at.y - foot.y) / (tall * high);
                if (up <= 0.0 || up >= 1.0 || fabs(across - foot.x) >= 0.42 * (1.0 - up)) { continue; }
                foot.x = (foot.x - first) * wide;
                float there = landTreeGround(foot, place, far);
                if (there <= 0.0 || landTreeSize(there) != large) { continue; }
                float forest = landForest(float2(foot.x * place.zoom * there, there), place);
                if (scatter(int2(int(cell) + 311, int(row) + 9)) >= 0.62 * forest) { continue; }
                covered = 1.0;
                tip = up;
                dusted = scatter(int2(int(cell) + 77, int(row)));
                z = there;
            }
        }
    }
    albedo = mix(albedo, 0.03 + (0.05 + 0.35 * dusted * dusted) * tip * tip, covered);
    if (covered > 0.0) { normal = normalize(float3(0.0, 0.7, -0.7)); }
    AuroraLand land = landPacked(normal, albedo, open, 1.0 - exp(-z * 0.022), 1.0);
    float2 grain = float2(scatter(int2(texel)), scatter(int2(texel) + 4099)) - 0.5;
    surface.write(saturate(land.surface + grain.x / 255.0), texel);
    mask.write(saturate(land.mask + float4(0.0, grain.y / 255.0, 0.0, 0.0)), texel);
}

// ---- The firs that stand on this side of the lake

constant uint kFirWide = 384, kFirHigh = 1024;
constant int kFirWhorls = 44, kFirBranches = 11;

// Five of them side by side. For each pixel it looks through the branches that can reach it, and the one
// closest to the camera is what one sees.
kernel void auroraFirs(uint2 id [[thread_position_in_grid]],
                       constant uint& first [[buffer(1)]],
                       texture2d<float, access::write> surface [[texture(0)]],
                       texture2d<float, access::write> mask [[texture(1)]]) {
    id.x += first;
    uint which = id.x / kFirWide, tree = which * 1009u + 31u;
    // In heights of the tree, from its foot.
    float2 p = float2((float(id.x % kFirWide) + 0.5 - 0.5 * float(kFirWide)) / float(kFirHigh),
                      1.0 - (float(id.y) + 0.5) / float(kFirHigh));
    const float texel = 1.0 / float(kFirHigh);
    p.x -= 0.010 * sin(p.y * 5.0 + float(which) * 2.0);
    float2 q = p + float2(float(which) * 3.0, 0.0);
    // Needles and small twigs, most of which hang.
    float twigs = landNoise(q * float2(210.0, 80.0)) + 0.8 * landNoise(q * float2(420.0, 200.0));
    float lumps = landNoise(q * 70.0) + 0.6 * landNoise(q * 170.0 + 5.0);
    float3 normal = float3(0.0, 0.2, -1.0);
    float albedo = 0.05, open = 0.4, closest = -1.0;
    float cover = smoothstep(texel, -texel, fabs(p.x) - 0.009 * (1.0 - p.y) - 0.0012) * step(p.y, 0.985);
    float slim = 0.80 + 0.35 * scatter(tree + 7u);
    for (int k = 0; k < kFirWhorls; k++) {
        float at = (float(k) + 0.8 * scatter(tree + uint(k) * 31u)) / float(kFirWhorls);
        float high = 0.978 - 0.93 * pow(at, 0.92);
        float reach = slim * (0.012 + 0.165 * pow(1.0 - high, 0.78))
                    * (0.80 + 0.35 * scatter(tree + uint(k) * 57u));
        if (p.y > high + 0.25 * reach + 0.01 || p.y < high - 1.2 * reach - 0.02) { continue; }
        for (int b = 0; b < kFirBranches; b++) {
            uint seed = tree + uint(k) * 977u + uint(b) * 7919u;
            float4 dice = float4(scatter(seed), scatter(seed + 1u), scatter(seed + 2u), scatter(seed + 3u));
            float turn;
            float side = sincos((float(b) + 0.9 * dice.x) * 6.2831853 / float(kFirBranches), turn);
            float length = reach * (0.45 + 0.65 * dice.y);
            float2 foot = float2(0.0, high + 0.03 * (dice.w - 0.5) * (1.0 - high));
            // `side` of 1 is toward the camera.
            float2 tip = float2(turn * length, -length * (0.36 + 0.30 * dice.z) - 0.18 * length * side);
            float s = saturate(dot(p - foot, tip) / dot(tip, tip));
            // Down, and up again at its end.
            float bend = -0.15 * length * sin(3.14159 * s) * (0.4 + 0.6 * fabs(turn))
                       + 0.08 * length * s * s * s;
            float2 off = p - foot - tip * s - float2(0.0, bend);
            float along = s * length;
            float body = pow(sin(3.14159 * clamp(0.10 + 0.86 * s, 0.0, 1.0)), 0.7);
            float below = (0.008 + 0.25 * length) * body;
            float above = (0.0030 + 0.055 * length) * body;
            float wide = mix(0.30, 0.015, sqrt(fabs(turn))) * length * body;
            float d = fabs(off.x) - wide;
            float down = off.y > 0.0 ? off.y / above : -off.y / below;
            d = max(d, (down - 1.0) * (off.y > 0.0 ? above : below));
            d += (0.20 + 0.45 * saturate(down) * step(off.y, 0.0)) * (twigs + 0.15) * min(below, 0.011);
            float here = smoothstep(0.7 * texel, -0.7 * texel, d);
            float depth = side * along + 0.004 * dice.z;
            if (here < 0.5 || depth <= closest) { cover = max(cover, here); continue; }
            closest = depth;
            cover = 1.0;
            // It lies on top, in lumps, and what hangs below it is dark.
            float under = off.y < 0.0 ? down : 0.0;
            float snow = smoothstep(0.78, 0.42, under + 0.55 * lumps + 0.20 * twigs - 0.25 * (dice.w - 0.4))
                       * smoothstep(0.03, 0.22, s);
            // Where a branch comes toward the camera, its needles show between the lumps.
            snow *= mix(1.0, smoothstep(-0.20, 0.25, lumps - 0.5 * twigs), 0.35 + 0.55 * saturate(side));
            albedo = mix(0.030 + 0.05 * saturate(0.5 + twigs), 0.74, snow);
            open = (0.18 + 0.82 * s * s) * mix(0.45, 1.0, 0.5 + 0.5 * side) * (1.0 - 0.45 * under);
            normal = normalize(float3(0.8 * turn + 0.5 * lumps, 0.95 - 1.3 * under * under,
                                      -0.8 * side - 0.15));
        }
    }
    AuroraLand land = landPacked(normal, albedo, open, 0.0, cover);
    surface.write(saturate(land.surface), id);
    mask.write(float4(cover), id);
}

// ---- The Milky Way

static float landBell(float x) { return exp(-x * x); }

// Points of light, one in every other cell or so, as bright as real stars are: many faint ones for each that
// isn't.
static float landStars(float2 p, float density, uint seed) {
    int2 cell = int2(floor(p));
    float sum = 0.0;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            int2 at = cell + int2(x, y);
            uint n = scramble(uint(at.x + 4096) * 1597334677u ^ uint(at.y + 4096) * 3812015801u ^ seed);
            float2 off = float2(at) + float2(scatter(n), scatter(n + 1u)) - p;
            float bright = 0.10 * pow(scatter(n + 3u) + 0.004, -0.75);
            sum += step(scatter(n + 2u), density) * bright * exp(-dot(off, off) * 2.6);
        }
    }
    return sum;
}

// Along x it is as long as the texture, and across y its middle is in the middle. Red is the root of its
// light, and green how warm that is. It is made of its stars, over the faint light of those that nobody can
// tell apart.
kernel void auroraMilkyWay(uint2 id [[thread_position_in_grid]],
                           constant uint& first [[buffer(1)]],
                           texture2d<float, access::write> out [[texture(0)]]) {
    id.x += first;
    float2 size = float2(out.get_width(), out.get_height());
    float2 p = (float2(id) + 0.5) / size.y - float2(0.5 * size.x / size.y, 0.5);  // -0.5 to 0.5 across
    float2 bent = p + 0.05 * float2(landNoise(p * 3.1 + 4.0), landNoise(p * 3.1 - 8.0))
                + 0.012 * float2(landNoise(p * 13.0 + 7.0), landNoise(p * 13.0 - 3.0));
    float along = bent.x, across = bent.y + 0.035 * sin(p.x * 2.3 + 0.6);
    float bulge = landBell(along / 0.42), wide = 0.075 + 0.045 * bulge;
    float band = 0.72 * landBell(across / wide) + 0.28 * landBell(across / (2.1 * wide));
    // Clouds of stars, and the dust before them, which is longer than it is wide.
    float clouds = 0.0, dust = 0.0, share = 0.5;
    float2 a = bent * float2(3.4, 6.0) + 21.0, b = bent * float2(4.2, 11.0) + 31.0;
    for (int i = 0; i < 8; i++) {
        clouds += share * landNoise(a);
        dust += share * (1.0 - 2.0 * fabs(landNoise(b)));
        a = rot2(a, 0.8) * 2.05;
        b = rot2(b, 0.35) * 2.07;
        share *= 0.62;
    }
    // One dark lane goes all the way through it, and parts it where it is brightest.
    float lane = landBell((across - 0.010 - 0.030 * landNoise(float2(along * 3.0, 2.0)))
                          / (0.020 + 0.012 * bulge));
    float dark = smoothstep(0.20, 1.15, 0.95 * dust + 0.62 * lane - 0.35);
    float light = band * (0.30 + 0.85 * bulge) * max(0.62 + 0.95 * clouds, 0.0) * (1.0 - 0.85 * dark);
    float stars = landStars(p * size.y / 1.6, saturate(0.02 + 0.55 * light), 77u)
                + 0.9 * landStars(p * size.y / 2.3 + 300.0, saturate(0.02 + 0.25 * light), 1234u);
    float ends = smoothstep(0.5, 0.36, fabs(p.y)) * smoothstep(0.5, 0.36, fabs(p.x) / size.x * size.y);
    light = (0.30 * light + stars * (0.10 + 0.55 * light)) * ends;
    float warm = saturate(0.25 + 0.6 * bulge + 0.5 * dark - 0.3 * clouds);
    out.write(float4(sqrt(saturate(light)), warm, 0.0, 1.0), id);
}
