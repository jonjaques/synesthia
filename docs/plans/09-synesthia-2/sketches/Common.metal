// Shared by every sketch: the uniforms, noise, colors, bloom and tone mapping

#include <metal_stdlib>
using namespace metal;

struct U {
    float time, dt, w, h, beat, beatPhase, barPhase, bar, beatInBar, bpm, bass, mid, treble, level, flux,
        centroid;
    float energy, build, drop, section, vocal, drum, bassI, other, kick, hat, beats, secPhase, sinceBeat,
        toBeat, perBar, frame, sinceDrop, toDrop, sinceBar, strength;
};

struct V {
    float4 pos [[position]];
    float2 uv;
};

vertex V vsFull(uint i [[vertex_id]]) {
    float2 p = float2((i << 1) & 2, i & 2);
    V o;
    o.pos = float4(p * 2 - 1, 0, 1);
    o.uv = float2(p.x, 1 - p.y);
    return o;
}

constexpr sampler lin(filter::linear, address::clamp_to_edge);
constexpr sampler wrp(filter::linear, address::repeat);
constexpr sampler mir(filter::linear, address::mirrored_repeat);
#define TAU 6.28318530718f

// M. O'Neill's PCG, as Jarzynski and Olano use it for GPUs (jcgt.org/published/0009/03/02)
static uint pcg(uint v) {
    uint s = v * 747796405u + 2891336453u;
    uint w = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
    return (w >> 22u) ^ w;
}

static float rnd(uint v) {
    return float(pcg(v)) / 4294967295.0;
}

static float h2(int2 p) {
    return rnd(uint(p.x) * 1597334677u ^ uint(p.y) * 3812015801u);
}

static float h3(int3 p) {
    return rnd(uint(p.x) * 1597334677u ^ uint(p.y) * 3812015801u ^ uint(p.z) * 2798796415u);
}

// The beat count as something that leaps on every beat and all but rests until the next. Whatever moves
// by this moves with the music, and nothing has to flash. Without a clock it goes evenly.
static float leaps(constant U& u) {
    float rest = 1 - pow(1 - u.beatPhase, 5);
    return floor(u.beats) + mix(u.beatPhase, rest, .85 * min(1.0, 1.6 * u.strength));
}

// Which beat of its bar the count's beat n is, seen from the bar that is playing. 0 is the first. The number
// itself doesn't say, because the count began somewhere and bars begin where the music has them.
static float inBar(constant U& u, float n) {
    float k = n - floor(u.beats) + u.beatInBar;
    return k - u.perBar * floor((k + .01) / u.perBar);
}

static float vn(float2 p) {
    int2 i = int2(floor(p));
    float2 f = fract(p);
    f = f * f * (3 - 2 * f);
    return mix(mix(h2(i), h2(i + int2(1, 0)), f.x), mix(h2(i + int2(0, 1)), h2(i + int2(1, 1)), f.x), f.y);
}

static float vn3(float3 p) {
    int3 i = int3(floor(p));
    float3 f = fract(p);
    f = f * f * (3 - 2 * f);
    float a = mix(mix(h3(i), h3(i + int3(1, 0, 0)), f.x),
              mix(h3(i + int3(0, 1, 0)), h3(i + int3(1, 1, 0)), f.x), f.y),
          b = mix(mix(h3(i + int3(0, 0, 1)), h3(i + int3(1, 0, 1)), f.x),
              mix(h3(i + int3(0, 1, 1)), h3(i + int3(1, 1, 1)), f.x), f.y);
    return mix(a, b, f.z);
}

static float fbm(float2 p, int o = 5) {
    float a = .5, s = 0;
    float2x2 m = float2x2(.8, .6, -.6, .8);
    for (int i = 0; i < o; i++) {
        s += a * vn(p);
        p = m * p * 2.03 + 17.1;
        a *= .5;
    }
    return s;
}

static float fbm3(float3 p, int o = 4) {
    float a = .5, s = 0;
    for (int i = 0; i < o; i++) {
        s += a * vn3(p);
        p = p.yzx * 2.03 + 11.7;
        a *= .5;
    }
    return s;
}

static float2x2 rot(float a) {
    float c = cos(a), s = sin(a);
    return float2x2(c, s, -s, c);
}

static float3 ramp(float t, float3 a, float3 b, float3 c, float3 d) {
    t = saturate(t) * 3;
    return t < 1 ? mix(a, b, t) : t < 2 ? mix(b, c, t - 1) : mix(c, d, t - 2);
}

static float3 neon(float t) {
    t = fract(t) * 4;
    float3 c[5] = {float3(.02, .55, 1), float3(.45, .12, 1), float3(1, .06, .55), float3(1, .42, .06),
        float3(.02, .55, 1)};
    int i = int(t);
    return mix(c[i], c[i + 1], smoothstep(0, 1, fract(t)));
}

static float band(constant float* b, float t) {
    float x = saturate(t) * 63;
    int i = int(x);
    return mix(b[i], b[min(i + 1, 63)], fract(x));
}

fragment float4 fsDown(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> t [[texture(0)]]) {
    float2 p = 1 / float2(t.get_width(), t.get_height());
    float3 c = 0;
    for (int y = -1; y <= 1; y++)
        for (int x = -1; x <= 1; x++)
            c += min(t.sample(lin, in.uv + p * float2(x, y) * 1.4).rgb, 24) * (2 - abs(x)) * (2 - abs(y));
    return float4(c / 16, 1);
}

fragment float4 fsUp(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> lo [[texture(0)]], texture2d<float> hi [[texture(1)]]) {
    float2 p = 1 / float2(lo.get_width(), lo.get_height());
    float3 c = 0;
    for (int y = -1; y <= 1; y++)
        for (int x = -1; x <= 1; x++)
            c += lo.sample(lin, in.uv + p * float2(x, y)).rgb * (2 - abs(x)) * (2 - abs(y));
    return float4(hi.sample(lin, in.uv).rgb + c / 16, 1);
}

// K. Narkowicz's fit of the ACES film curve
static float3 aces(float3 x) {
    return saturate((x * (2.51 * x + .03)) / (x * (2.43 * x + .59) + .14));
}

fragment float4 fsPost(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> t [[texture(0)]], texture2d<float> b [[texture(1)]]) {
    float3 c = t.sample(lin, in.uv).rgb + b.sample(lin, in.uv).rgb * .045;
    float2 q = in.uv - .5;
    c *= 1 - dot(q, q) * .55;
    c = aces(c * .9);
    c += (h2(int2(in.pos.xy)) - .5) / 255;
    return float4(c, 1);
}

fragment float4 fsPostFlat(V in [[stage_in]], constant U& u [[buffer(0)]],
    constant float* bands [[buffer(1)]], texture2d<float> t [[texture(0)]]) {
    float3 c = t.sample(lin, in.uv).rgb;
    c += (h2(int2(in.pos.xy)) - .5) / 255;
    return float4(saturate(c), 1);
}

// Catmull-Rom with five bilinear reads instead of sixteen, after J. Jimenez
static float4 cubic(texture2d<float> t, float2 uv) {
    float2 s = float2(t.get_width(), t.get_height()), p = uv * s - .5, i = floor(p) + .5, f = fract(p);
    float2 w0 = f * (-.5 + f * (1 - .5 * f)), w1 = 1 + f * f * (-2.5 + 1.5 * f),
           w2 = f * (.5 + f * (2 - 1.5 * f)), w3 = f * f * (-.5 + .5 * f), w12 = w1 + w2;
    float2 a = (i - 1) / s, b = (i + w2 / w12) / s, c = (i + 2) / s;
    float4 r = t.sample(lin, float2(b.x, a.y)) * w12.x * w0.y +
               t.sample(lin, float2(a.x, b.y)) * w0.x * w12.y + t.sample(lin, b) * w12.x * w12.y +
               t.sample(lin, float2(c.x, b.y)) * w3.x * w12.y +
               t.sample(lin, float2(b.x, c.y)) * w12.x * w3.y;
    return r / (w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y);
}

kernel void zero(device uint* o [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    o[id] = 0;
}
