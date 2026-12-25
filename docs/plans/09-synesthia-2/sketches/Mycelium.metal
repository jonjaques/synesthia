// Mycelium: agents that follow their own trail (three colonies)

struct Agent {
    float2 p;
    float a;
    float s;
};

kernel void mycSeed(
    constant U& u [[buffer(0)]], device Agent* g [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    float r = sqrt(rnd(id * 3u)), th = rnd(id * 3u + 1u) * TAU;
    float sp = float(id % 3u);
    float2 c = float2(cos(sp * TAU / 3 + .5), sin(sp * TAU / 3 + .5)) * .13 * u.h;
    g[id].p = float2(u.w, u.h) * .5 + c + float2(cos(th), sin(th)) * r * u.h * .22;
    g[id].a = th + 1.6;
    g[id].s = sp;
}

kernel void mycStep(constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    device Agent* g [[buffer(2)]], device atomic_uint* dep [[buffer(3)]], texture2d<float> tr [[texture(0)]],
    uint id [[thread_position_in_grid]]) {
    float2 sz = float2(tr.get_width(), tr.get_height());
    Agent a = g[id];
    float k = sz.y / 1080;
    const float4 set[4] = {float4(.42, .62, 13, 1.25), float4(.85, .32, 26, 1.5), float4(1.25, .55, 17, 1.2),
        float4(.28, .22, 38, 2.1)}; // sense angle, turn, reach, stride
    float q = u.bar / 4 + u.barPhase / 4;
    int i = int(q);
    float4 s = mix(set[i & 3], set[(i + 1) & 3], smoothstep(.75, 1, fract(q)));
    int own = int(a.s);
    float3 w = float3(-.55);
    w[own] = 1;
    float here = dot(tr.sample(wrp, a.p / sz).rgb, float3(1));
    float reach = s.z * k * (.55 + min(here * .03, 1.3));
    float2 d0 = float2(cos(a.a), sin(a.a)), dl = float2(cos(a.a - s.x), sin(a.a - s.x)),
           dr = float2(cos(a.a + s.x), sin(a.a + s.x));
    float f = dot(tr.sample(wrp, (a.p + d0 * reach) / sz).rgb, w),
          l = dot(tr.sample(wrp, (a.p + dl * reach) / sz).rgb, w),
          r = dot(tr.sample(wrp, (a.p + dr * reach) / sz).rgb, w);
    float j = rnd(id * 7u + uint(u.frame) * 9781u);
    float turn = s.y * (.6 + .8 * j);
    if (f < l && f < r)
        a.a += j > .5 ? turn : -turn;
    else if (l > r)
        a.a -= turn;
    else if (r > l)
        a.a += turn;
    float2 c = a.p - sz * .5;
    float R = length(c);
    float front = (u.sinceBeat * 1.15 + .02) * sz.y;
    float hit = exp(-pow((R - front) / (.045 * sz.y), 2)) * exp(-u.sinceBeat * 2.2) * (.5 + .7 * u.drum);
    float2 out = c / max(R, 1.0);
    float2 v = d0 * s.w * k * (1 + .7 * u.energy) + out * hit * 5.5 * k * u.strength;
    // Drawn to the middle through a build, thrown out of it at the Drop
    v -= out * u.build * smoothstep(.10, .55, R / sz.y) * 3.0 * k;
    v += out * exp(-u.sinceDrop * 3.5) * exp(-R / sz.y * 1.6) * 15 * k;
    a.p = fmod(a.p + v + sz, sz);
    a.a += (j - .5) * (.12 + .5 * u.hat);
    g[id] = a;
    float lev = own == 0 ? u.bass : own == 1 ? u.mid : u.treble;
    uint2 px = min(uint2(a.p), uint2(sz) - 1);
    atomic_fetch_add_explicit(&dep[(px.y * uint(sz.x) + px.x) * 3 + own],
        uint(16 * (.55 + lev * 1.1 + hit * 7)), memory_order_relaxed);
}

kernel void mycBlur(constant U& u [[buffer(0)]], device atomic_uint* dep [[buffer(2)]],
    texture2d<float> src [[texture(0)]], texture2d<float, access::write> dst [[texture(1)]],
    uint2 id [[thread_position_in_grid]]) {
    float2 sz = float2(src.get_width(), src.get_height());
    float3 c = 0;
    for (int y = -1; y <= 1; y++)
        for (int x = -1; x <= 1; x++)
            c += src.sample(wrp, (float2(id) + .5 + float2(x, y)) / sz).rgb;
    float3 me = src.sample(wrp, (float2(id) + .5) / sz).rgb;
    uint o = (id.y * uint(sz.x) + id.x) * 3;
    float3 d;
    for (uint i = 0; i < 3; i++)
        d[i] = float(atomic_exchange_explicit(&dep[o + i], 0, memory_order_relaxed)) / 16;
    dst.write(float4((mix(me, c / 9, .62)) * .905 + d, 1), id);
}

fragment float4 mycShow(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> t [[texture(0)]]) {
    float2 p = 1 / float2(t.get_width(), t.get_height());
    float3 c = t.sample(lin, in.uv).rgb;
    const float3 g3 = float3(1);
    float dx = dot(t.sample(lin, in.uv + float2(p.x * 1.5, 0)).rgb -
                       t.sample(lin, in.uv - float2(p.x * 1.5, 0)).rgb,
              g3),
          dy = dot(t.sample(lin, in.uv + float2(0, p.y * 1.5)).rgb -
                       t.sample(lin, in.uv - float2(0, p.y * 1.5)).rgb,
              g3);
    float3 v = 1 - exp(-c * .042);
    float sum = dot(v, g3);
    float3 n = normalize(float3(-dx * .10, -dy * .10, 1));
    float3 ld = normalize(float3(-.5, -.7, .75));
    float diff = saturate(dot(n, ld)), sp = pow(saturate(dot(n, normalize(ld + float3(0, 0, 1)))), 40);
    float3 A = float3(1, .22, .05), B = float3(.03, .62, .95), C = float3(.72, .16, 1);
    float3 col = A * pow(v.r, 1.5) + B * pow(v.g, 1.5) + C * pow(v.b, 1.5);
    col *= .35 + 1.25 * diff;
    col += sp * .5 * smoothstep(.15, 1.0, sum) * (.4 + col);
    float2 q = in.uv - .5;
    col += float3(.010, .014, .028) * (1 - length(q));
    return float4(col * (.70 + .55 * u.energy + .6 * u.drop) * (1 + .4 * u.beat), 1);
}
