// Cymatics: sand on a vibrating plate. The bar picks the figure, the beat shakes it loose

static float3 plate(float2 p, int fig, constant U& u) {
    const float2 f[8] = {float2(4, 7.5), float2(6, 9), float2(5, 11), float2(3, 10), float2(8, 9.5),
        float2(6, 14), float2(7, 12), float2(5, 8)};
    // Four bars from a Drop on, the plate shows more symmetry than at any other time.
    float2 k = fig < 0 ? float2(12, 15) : f[fig & 7];
    int N = int(k.x);
    float w = k.y;
    float v = 0;
    float2 g = 0;
    for (int j = 0; j < N; j++) {
        float a = j * M_PI_F / N * (N & 1 ? 2.0 : 1.0);
        float2 d = float2(cos(a), sin(a));
        float ph = dot(p, d) * w;
        v += cos(ph);
        g -= sin(ph) * d * w;
    }
    return float3(v, g) / float(N) * 1.6;
}

static int figure(int bar, constant U& u) {
    int since = int(u.sinceDrop * u.bpm / 240);
    return since < 4 && int(u.bar) - bar <= since ? -1 : bar;
}

kernel void cymSeed(
    constant U& u [[buffer(0)]], device float2* g [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    g[id] = float2((rnd(id * 2u) * 2 - 1) * u.w / u.h, rnd(id * 2u + 1u) * 2 - 1) * 1.02;
}

kernel void cymStep(constant U& u [[buffer(0)]], device float2* g [[buffer(2)]],
    device atomic_uint* o [[buffer(3)]], uint id [[thread_position_in_grid]]) {
    float2 p = g[id];
    float as = u.w / u.h;
    int b = int(u.bar);
    float m = smoothstep(0, .35, u.sinceBar);
    float3 f = mix(plate(p, figure(b - 1, u), u), plate(p, figure(b, u), u), m);
    uint s = id * 3u + uint(u.frame) * 6151u;
    float2 r = float2(rnd(s), rnd(s + 1u)) * 2 - 1;
    float vib = .22 + .55 * u.level + 1.5 * u.beat * (.25 + .75 * u.drum);
    float A = abs(f.x);
    // Through a build the plate shakes until the lines blur. At the Drop it holds still at once.
    p += r * (.0009 + .017 * A * vib + .020 * u.build * u.build) - sign(f.x) * f.yz * A * .00105 * vib;
    if (abs(p.x) > as * 1.02 || abs(p.y) > 1.02)
        p = float2((rnd(s + 2u) * 2 - 1) * as, rnd(s + 3u) * 2 - 1);
    g[id] = p;
    int2 q = int2((p / float2(as, 1) * .5 + .5) * float2(u.w, u.h));
    if (q.x >= 0 && q.y >= 0 && q.x < int(u.w) && q.y < int(u.h))
        atomic_fetch_add_explicit(&o[q.y * int(u.w) + q.x], 1, memory_order_relaxed);
}

fragment float4 cymAcc(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> pv [[texture(0)]], device uint* o [[buffer(2)]]) {
    int2 p = int2(in.pos.xy);
    float s = 0;
    int W = int(u.w), H = int(u.h);
    for (int y = -1; y <= 1; y++)
        for (int x = -1; x <= 1; x++) {
            int2 q = clamp(p + int2(x, y), int2(0), int2(W - 1, H - 1));
            s += o[q.y * W + q.x] * (2 - abs(x)) * (2 - abs(y)) / 16.0;
        }
    return float4(mix(pv.sample(lin, in.uv).x, s, .45), 0, 0, 1);
}

fragment float4 cymShow(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> t [[texture(0)]], device uint* o [[buffer(2)]]) {
    uint2 ip = uint2(in.pos.xy);
    (void)ip;
    float2 e = 1.2 / float2(u.w, u.h);
    float as = u.w / u.h;
    float2 p = (in.uv * 2 - 1) * float2(as, 1);
    float k = 2073600.0 / (u.w * u.h);
    float h = t.sample(lin, in.uv).x / k;
    float dx = (t.sample(lin, in.uv + float2(e.x, 0)).x - t.sample(lin, in.uv - float2(e.x, 0)).x) / k,
          dy = (t.sample(lin, in.uv + float2(0, e.y)).x - t.sample(lin, in.uv - float2(0, e.y)).x) / k;
    float cov = 1 - exp(-h * 1.5);
    float3 n = normalize(float3(-dx * .75, -dy * .75, 1)), l = normalize(float3(-.55, -.6, .55));
    float df = saturate(dot(n, l));
    float3 sand = mix(float3(.80, .46, .16), float3(1, .80, .48), h2(int2(in.pos.xy))) * (.16 + 1.35 * df);
    float m = smoothstep(0, .35, u.sinceBar);
    float3 f = mix(plate(p, figure(int(u.bar) - 1, u), u), plate(p, figure(int(u.bar), u), u), m);
    float br = vn(float2(p.x * 3, p.y * 420)) * .5 + .5;
    float3 metal = float3(.012, .016, .026) * (.6 + .8 * br) +
                   float3(.05, .065, .09) * pow(saturate(1 - length(p - float2(-.7, -.6)) * .55), 3) * br;
    metal += neon(.02 + u.bar * .07) * f.x * f.x * (.030 + .20 * u.beat + .30 * u.drop) * (1 - u.build);
    return float4(mix(metal, sand, cov) * (.55 + .5 * u.energy) * (1 + .25 * u.beat), 1);
}
