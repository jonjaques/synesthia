// Spectrum Tunnel: a flight through rings of thick glass.

#include "Shared.h"

// What all rings have in common. Mirrored by `RingFlight.Frame`.
struct TunnelFrame {
    float count, now, stretch, lens;
    float rest, live, near, endX;
    float endY, reach, smear, spare;
    float4 end;
};
static_assert(sizeof(TunnelFrame) == 64, "has to match RingFlight.Frame");

// Mirrored by `RingFlight.Ring`.
struct TunnelRing {
    float4 color;  // and the light of the beats
    float4 other;  // and how much of it there is
    float centerX, centerY, depth, size;
    float turn, shape, shapeBefore, morph;
    float bass, middle, treble, hears;
    float thickness, turned, room, lit;
    float driftX, driftY, reach, blur;
};
static_assert(sizeof(TunnelRing) == 112, "has to match RingFlight.Ring");

// The outline of a ring at one place: how far from the middle it is and how that changes along the ring, half
// of its width, and how loud it is there now.
struct TunnelPoint {
    float radius;
    half slope, width, glow, spark, spareX, spareY;
};

// Around a ring. `TunnelVisualizer.points` has to be the same.
constant int kTunnelPoints = 256;
// `RingFlight.rays` has to be the same.
constant float kTunnelRays = 60.0;
// How deep the glass is for its width.
constant float kTunnelTall = 0.7;

// How many corners a shape has, how far they stick out, how pointed they are, and how much thicker the glass
// is in them than in the sides. A circle has one side that is thicker, or nobody would see it turn.
static inline float4 tunnelCorners(int shape) {
    switch (shape) {
        case 1: return float4(4.0, 0.085, 0.25, 0.12);
        case 2: return float4(1.0, 0.0, 0.0, 0.55);
        case 3: return float4(6.0, 0.036, 0.20, 0.12);
        case 4: return float4(5.0, 0.150, 0.10, 0.12);
        default: return float4(3.0, 0.125, 0.25, 0.12);
    }
}

// `at` counts to `kTunnelPoints`. The sound that the ring keeps bends all of it at once, the bass its corners
// and the middle its sides. With a band for every place the outline had a dent for each that was loud, and
// what was large and near looked broken.
static inline TunnelPoint tunnelPoint(constant VizUniforms& u, texture2d<float> past, float now,
                                      TunnelRing ring, float at) {
    TunnelPoint p = {};
    // On the way from one shape to another both of them count.
    for (int one = 0; one < 2; one++) {
        float share = one == 0 ? ring.morph : 1.0 - ring.morph;
        if (share <= 0.0) { continue; }
        float4 corners = tunnelCorners(int((one == 0 ? ring.shape : ring.shapeBefore) + 0.5));
        float around = 6.2831853 * (corners.x * at / float(kTunnelPoints) - ring.turn);
        float c = cos(around), s = sin(around);
        // 1 in a corner, 0 in the middle of a side, and smooth in both.
        float corner = 0.5 + 0.5 * c, side = 1.0 - corner;
        float bend = around + corners.z * s;
        // A star has long corners already, and with all of it on top the glass would fold over in them.
        float bass = 0.11 * (1.0 - 2.0 * corners.y) * ring.bass;
        float radius = 1.0 + corners.y * cos(bend) + bass * corner * corner
                     - 0.045 * ring.middle * side * side;
        float slope = -corners.y * sin(bend) * (1.0 + corners.z * c)
                    - 0.5 * s * (2.0 * bass * corner + 0.09 * ring.middle * side);
        p.radius += share * radius * ring.size;
        p.slope += share * slope * corners.x * ring.size;
        p.width += share * 0.075 * (1.0 + corners.w * c) * (1.0 + 0.5 * ring.bass);
        // The bass of now lights the corners, the middle the sides, and each ray has a band of the treble.
        float loud = heard(u, bandAgo(past, now, 0.06 + 0.50 * side, ring.hears), 1.5);
        p.glow += share * loud * loud * mix(2.3, 1.8, side);
        float high = bandAgo(past, now, 0.66 + 0.33 * smoothstep(0.3, 1.0, side), ring.hears);
        p.spark += share * heard(u, high, 1.5) * smoothstep(0.25, 0.4, side);
    }
    // The rays turn with the corners, and those are others now.
    p.spark *= fabs(2.0 * ring.morph - 1.0);
    p.width *= ring.thickness * ring.size;
    return p;
}

kernel void tunnelOutlines(constant VizUniforms& u [[buffer(0)]],
                           constant TunnelFrame& f [[buffer(3)]],
                           constant TunnelRing* rings [[buffer(4)]],
                           device TunnelPoint* points [[buffer(5)]],
                           texture2d<float> past [[texture(0)]],
                           uint2 at [[thread_position_in_grid]]) {
    points[at.y * kTunnelPoints + at.x] = tunnelPoint(u, past, f.now, rings[at.y], float(at.x));
}

// The lamps, as whoever stands inside the tunnel sees them, in white. Nothing is seen of them but in the
// glass. `soft` is how far a pixel reaches. With curves in place of the straight ramps they were half of what
// this picture cost.
//
// Long ones beside the rings, where the camera doesn't see them: they are what makes the edge of glass bright
// in front of a dark ground.
static inline half tunnelLamps(half3 d, half soft) {
    half steep = 1.0h / (0.08h + 2.0h * soft), aside = sqrt(saturate(1.0h - d.z * d.z));
    half2 lamps = half2(dot(d.xy, half2(-0.53h, 0.848h)), dot(d.xy, half2(0.94h, -0.34h)));
    half2 lit = saturate((lamps - half2(0.76h, 0.925h) * aside) * steep + 0.5h);
    half band = saturate((d.z - 0.06h) * steep + 0.5h) * saturate((0.56h - d.z) * steep + 0.5h);
    return band * (0.05h + dot(lit, half2(3.2h, 1.6h))) / (1.0h + 4.0h * soft);
}

// A soft box over the shoulder.
static inline half tunnelBox(half3 d, half soft) {
    half steep = 1.0h / (0.06h + 2.0h * soft), front = dot(d, half3(-0.4210h, 0.6615h, -0.6206h));
    half across = fabs(dot(d.xz, half2(0.8276h, -0.5614h)));
    half upright = fabs(dot(d, half3(0.3714h, 0.7499h, 0.5474h)));
    half2 inside = saturate((half2(0.37h, 0.175h) * front - half2(across, upright)) * steep + 0.5h);
    return 5.0h * inside.x * inside.y / (1.0h + 4.0h * soft);
}

// Between which circles around its middle a ring has its glass, squared. A ray that passes inside or outside
// of both needn't look up the outline, which is what costs the most. Near the middle the distance that
// `tunnelFragment` works out is wrong, and this also keeps rays there from finding glass. The other two are
// for rays that come through another ring. What those find is much further out of focus, and at the first two
// it ended as if somebody had cut it out.
kernel void tunnelCircles(constant TunnelRing* rings [[buffer(4)]],
                          device const TunnelPoint* points [[buffer(5)]],
                          device float4* circles [[buffer(6)]],
                          uint at [[thread_position_in_grid]]) {
    float2 most = float2(1e3, 0.0);
    for (int i = 0; i < kTunnelPoints; i++) {
        TunnelPoint p = points[at * kTunnelPoints + i];
        most = float2(min(most.x, p.radius - p.width), max(most.y, p.radius + p.width));
    }
    // What is out of focus is wider.
    float2 blur = 0.5 * rings[at].blur + float2(0.05, 0.30);
    float4 all = max(most.xyxy + blur.xxyy * float4(-1.0, 1.0, -1.0, 1.0), 0.0);
    circles[at] = all * all;
}

fragment float4 tunnelFragment(FSQuadOut in [[stage_in]],
                               constant VizUniforms& u [[buffer(0)]],
                               constant TunnelFrame& f [[buffer(3)]],
                               constant TunnelRing* rings [[buffer(4)]],
                               device const TunnelPoint* points [[buffer(5)]],
                               device const float4* circles [[buffer(6)]]) {
    const float index = 1.45, split = 0.035;
    float2 screen = (in.uv * 2.0 - 1.0) * float2(u.resolution.x / u.resolution.y, 1.0);
    // The ray: where it is at depth 0, and how far it goes aside on the way to depth 1. Red goes a little
    // less far than green in the glass, and blue a little further: `o2` and `v2` are that difference.
    float2 v = screen / (f.lens * float2(f.stretch, 1.0)), o = 0.0;
    float2 v2 = 0.0, o2 = 0.0;
    // How wide the pixel is, in the same way, and a little more than that: the glass is bright and the ground
    // black. What is behind curved glass is squeezed, and would shimmer.
    float footV = 2.7 / (u.resolution.y * f.lens), footO = 0.0;
    half3 light = 0.0h, through = 1.0h, haze = half3(0.010h, 0.002h, 0.012h);
    float bent = 0.0;

    int count = int(f.count), glasses = 0;
    for (int i = 0; i < count; i++) {
        constant TunnelRing& ring = rings[i];
        float2 p = o + v * ring.depth - float2(ring.centerX, ring.centerY);
        float r2 = dot(p, p);
        float2 circle = glasses == 0 ? circles[i].xy : circles[i].zw;
        if (r2 > circle.y || r2 < circle.x) {
            // Outside of all that follow, and on the way further out. What a bent ray finds reaches further.
            bool isOut = r2 > ring.reach * (glasses == 0 ? 1.0 : 1.5);
            if (isOut && dot(p, v - float2(ring.driftX, ring.driftY)) > 0.0) { break; }
            continue;
        }
        float r = sqrt(r2), place = atan2(p.y, p.x) / 6.2831853;
        float at = fract(place) * float(kTunnelPoints), w = fract(at);
        int first = int(at) % kTunnelPoints, second = (first + 1) % kTunnelPoints;
        TunnelPoint a = points[i * kTunnelPoints + first], b = points[i * kTunnelPoints + second];
        float radius = mix(a.radius, b.radius, w), slope = mix(float(a.slope), float(b.slope), w) / r;
        half3 now = mix(half3(a.width, a.glow, a.spark), half3(b.width, b.glow, b.spark), half(w));
        float width = now.x;
        half glow = now.y, spark = now.z;
        // Away from the line of the ring, and along it.
        float2 out = p / r;
        float slope2 = slope * slope, norm = 1.0 / sqrt(1.0 + slope2);
        float2 g = (out - slope * float2(-out.y, out.x)) * norm;
        // As thick across a steep place as anywhere else, but only up to a point: between two corners the
        // inner edge would get lumps.
        float even = 1.0 / sqrt(1.0 + slope2 / (1.0 + 3.0 * slope2));

        // What is close is out of focus. It is darker as well, or the picture would flash wherever a ring
        // goes past.
        float foot = (footO + footV * ring.depth) * even / norm + ring.blur;
        float near = (0.12 + 0.88 * smoothstep(0.6, 1.9, ring.depth / f.near));

        // The treble is light and no relief. As flutes that were cut into the glass it made a hose of it.
        half fine = smoothstep(0.35, 0.12, (foot - f.smear / ring.depth) * kTunnelRays / r);
        half ray = 0.5 + 0.5 * cos((place * kTunnelRays - ring.turned) * 6.2831853);
        ray = mix(0.3h, ray * ray * ray, fine);

        // Where the ray would pass through a flat ring, seen from the side: -1 at the inner edge, 1 at the
        // outer.
        float lean = dot(v, g) * kTunnelTall;
        float across = 1.0 / (width * sqrt(1.0 + lean * lean));
        float3 s3 = ((r - radius) * even + dot(o2 + v2 * ring.depth, g) * float3(-1.0, 0.0, 1.0)) * across;
        float blur = foot * across;
        half3 cover = half3(saturate((1.0 - fabs(s3)) / blur + 0.5) * min(1.0, 2.0 / blur) * ring.other.w);
        if (cover.r + cover.g + cover.b <= 0.0h) { continue; }
        bool isInside = cover.g > 0.97h;
        // Glass that is out of focus throws no sharp picture. The further it is, the straighter the ray goes
        // on. The line where the inside begins to mirror ran through the soft ring like a hair.
        float vague = smoothstep(0.12, 0.4, blur);
        float middle = s3.g;

        // Flat in the middle and round at the edges: s⁴ + h⁴ = 1. A round rod would bend everything out of
        // the tunnel.
        float edge = 1.0 - min(0.6 * blur, 0.4), s = clamp(s3.g, -edge, edge);
        float mirror = 0.04, turned = 0.0;
        half shine = 0.0h, leaves = 1.0h;
        float3 beyond = float3(v, 1.0);
        // Behind two rings of glass nobody sees what the third one mirrors, or that the light goes straight
        // on through it. Leaving that out saved a fifth of the time.
        if (glasses < 2) {
            float h2 = sqrt(1.0 - s * s * s * s), h = sqrt(h2);
            float steep = s * s * s / (h2 * h) * kTunnelTall;
            float3 D = normalize(float3(v, 1.0)), N = normalize(float3(g * steep, -1.0));
            float grazing = 1.0 - saturate(-dot(D, N)), grazing2 = grazing * grazing;
            mirror = 0.04 + 0.96 * grazing2 * grazing2 * grazing;
            // How far the glass turns within the pixel.
            turned = 3.0 * blur * s * s / (h2 * h2 * h2 * h) * kTunnelTall / (1.0 + steep * steep);
            turned = min(turned + footV, 1.0);
            half3 mirrored = half3(reflect(D, N));
            half soft = 2.0 * turned;
            shine = (tunnelLamps(mirrored, soft) + tunnelBox(mirrored, soft)) * half(mirror);
            if (isInside && vague < 1.0) {
                // Into the glass, and out of it on the other side.
                float3 inside = refract(D, N, 1.0 / index);
                float way = 2.0 * h * kTunnelTall / max(inside.z, 0.2);
                float sb = clamp(s + dot(inside.xy, g) * way, -0.998, 0.998);
                float hb2 = sqrt(1.0 - sb * sb * sb * sb), hb = sqrt(hb2);
                float steepBack = sb * sb * sb / (hb2 * hb) * kTunnelTall;
                float3 back = normalize(float3(g * steepBack, 1.0));
                // On this side the ray moves along by more than on the other.
                float again = 7.0 * blur * sb * sb / (hb2 * hb2 * hb2 * hb) * kTunnelTall;
                turned += min(again / (1.0 + steepBack * steepBack), 1.0);
                beyond = refract(inside, -back, index);
                // Where the glass begins to mirror all of it, nothing gets out on either side. Without that
                // there was a bright line as thin as a hair.
                float straight = dot(inside, back), free = 1.0 - index * index * (1.0 - straight * straight);
                if (free < 0.0) { beyond = reflect(inside, -back); }
                leaves = mix(smoothstep(0.0, 0.25 + turned, fabs(free)), 1.0, vague);
            }
        }

        float upper = smoothstep(-0.9, 0.9, dot(out, float2(0.6, 0.8)));
        half3 tone = half3(mix(ring.color.rgb, ring.other.rgb, upper));
        // A smear is as round as the ring itself, or it had the lines of both edges in it.
        s3 /= 1.0 + 0.5 * blur;
        half3 thin = half3(s3 * s3), thick = sqrt(sqrt(saturate(1.0h - thin * thin)));
        half3 clear = exp((tone - 1.02h) * 1.5h * thick);
        half beat = ring.color.w * ring.room, passes = 1.0 - mirror;
        half live = f.live * (glow + 3.6h * spark * ray);
        half rest = f.rest * (1.0h + 2.0h * half(ring.treble) * ray);
        // A smear loses nothing of its light, and it has streaks where the rays are.
        half fast = half(min(f.smear / ring.depth * across, 2.0f));
        half pulse = 0.42h * beat * (1.0h + fast * (0.2h + 1.2h * ray));
        half3 body = tone * (rest + live + pulse) * (0.75h - 0.35h * half3(s3)) * thick;
        body += tone * (1.0h - thick) * (3.0h * rest + 0.8h * beat + 2.0h * live);
        // The light at the end is on the inner side of the last rings.
        body += half3(f.end.rgb) * half(ring.lit) * smoothstep(0.3h, -1.0h, half3(s3));
        // What the glass mirrors is tinted, so that a blue ring has blue edges, and none is much brighter
        // than those. In white they would be the brightest thing in the picture, and flash wherever they
        // pass.
        half3 gloss = mix(tone / max3(tone.r, tone.g, tone.b), half3(1.0h), 0.25h);
        gloss *= min(1.0h, 0.45h / dot(gloss, half3(0.2126h, 0.7152h, 0.0722h)));
        light += through * cover * half(near) * (shine * gloss * saturate(1.5h - half(blur)) + passes * body);

        // A pixel that is half rim keeps its ray: bent half as far it would find something that isn't there,
        // and leave a dotted line.
        half sharp = smoothstep(0.97, 1.7, (1.0 - fabs(middle)) / blur + 0.5);
        through *= 1.0h - cover + (isInside ? cover * clear * passes * leaves * 0.94h * sharp : half3(0.0h));
        if (isInside && glasses++ < 2) {
            float ahead = max(beyond.z, 0.12);
            float2 next = mix(beyond.xy / ahead, v, vague);
            float2 here = o + v * ring.depth, apart = o2 + v2 * ring.depth;
            v2 += (next - v) * split / (index - 1.0);
            o2 = apart - v2 * ring.depth;
            v = next;
            o = here - v * ring.depth;
            footV += (index - 1.0) * turned / (ahead * ahead);
            footO = foot * norm / even - footV * ring.depth;
            bent = near * (1.0 - smoothstep(0.1, 0.6, turned)) * (1.0 - vague);
            // A ray that meets nothing behind the glass sees more of the glass. The gap between two rings was
            // a hard dark spot in it, like dirt.
            haze = 0.5h * half(near) * body;
        }
        if (max3(through.r, through.g, through.b) < 0.04h) { break; }
    }
    if (bent > 0.0) {
        half red = tunnelLamps(half3(normalize(float3(v - v2, 1.0))), footV);
        half blue = tunnelLamps(half3(normalize(float3(v + v2, 1.0))), footV);
        light += through * half(0.45 * bent) * half3(red, 0.5h * (red + blue), blue);
    }
    // The light at the end, as this ray finds it on the other side of all the glass, and its glow over the
    // last rings. It begins as a point and grows. When it came up at its full size it was a ball in there.
    float2 off = v - float2(f.endX, f.endY), seen = screen / (f.lens * float2(f.stretch, 1.0));
    float3 away = float3(length_squared(off - v2), length_squared(off), length_squared(off + v2));
    float w = f.end.w, r2 = f.reach * f.reach;
    float3 core = 1.0 / (1.0 + mix(400.0, 14.0, w) * away / r2);
    float halo = 1.0 / (1.0 + 0.5 * length_squared(seen - float2(f.endX, f.endY)) / r2);
    light += through * (haze + half3(min(20.0 * w, 8.0) * core * core));
    light += through * half3(f.end.rgb * w * w / (1.0 + mix(40.0, 1.5, w * w) * away / r2));
    light += half3(f.end.rgb * 0.8 * w * w * halo * halo);
    return float4(float3(light), 1.0);
}
