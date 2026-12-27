// Murmuration: a hundred thousand birds steered by the average of their neighbours

struct Bird {
    float4 p;
    float4 v;
};

constant int3 MG = int3(72, 40, 28);

static float3 mB(constant U& u) {
    return float3(u.w / u.h * 1.05, 1.05, .9);
}

// Where the flock is drawn to
static float3 murC(float t) {
    return float3(sin(t * 1.3) * .46 + sin(t * .47) * .18, .06 + sin(t * 1.9 + 1) * .16, cos(t * 1.1) * .3);
}

kernel void murSeed(
    constant U& u [[buffer(0)]], device Bird* b [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    float a = rnd(id * 5u) * TAU, z = rnd(id * 5u + 1u) * 2 - 1, r = pow(rnd(id * 5u + 2u), .33) * .45;
    b[id].p = float4(
        sqrt(1 - z * z) * cos(a) * r * 1.6, sqrt(1 - z * z) * sin(a) * r * .8, z * r, rnd(id * 5u + 3u));
    b[id].v = float4(.006, 0, .002, 0);
}

kernel void murDep(constant U& u [[buffer(0)]], device const Bird* b [[buffer(2)]],
    device atomic_int* g [[buffer(3)]], uint id [[thread_position_in_grid]]) {
    float3 q = (b[id].p.xyz / mB(u) * .5 + .5) * float3(MG);
    int3 c = clamp(int3(q), int3(0), MG - 1);
    int o = ((c.z * MG.y + c.y) * MG.x + c.x) * 4;
    atomic_fetch_add_explicit(&g[o], int(b[id].v.x * 200000), memory_order_relaxed);
    atomic_fetch_add_explicit(&g[o + 1], int(b[id].v.y * 200000), memory_order_relaxed);
    atomic_fetch_add_explicit(&g[o + 2], int(b[id].v.z * 200000), memory_order_relaxed);
    atomic_fetch_add_explicit(&g[o + 3], 1, memory_order_relaxed);
}

kernel void murField(device const int* g [[buffer(2)]], texture3d<float, access::write> o [[texture(0)]],
    uint3 id [[thread_position_in_grid]]) {
    float4 s = 0;
    float w = 0;
    for (int z = -1; z <= 1; z++)
        for (int y = -1; y <= 1; y++)
            for (int x = -1; x <= 1; x++) {
                int3 c = int3(id) + int3(x, y, z);
                if (any(c < 0) || any(c >= MG))
                    continue;
                int q = ((c.z * MG.y + c.y) * MG.x + c.x) * 4;
                float k = (2 - abs(x)) * (2 - abs(y)) * (2 - abs(z));
                s += float4(g[q], g[q + 1], g[q + 2], g[q + 3]) * k;
                w += k;
            }
    o.write(float4(s.xyz / max(s.w, .01) / 200000, s.w / w), id);
}

kernel void murStep(constant U& u [[buffer(0)]], device Bird* b [[buffer(2)]],
    texture3d<float> f [[texture(0)]], uint id [[thread_position_in_grid]]) {
    float3 B = mB(u), p = b[id].p.xyz, v = b[id].v.xyz, uv = p / B * .5 + .5, e = 1.0 / float3(MG);
    float4 c = f.sample(lin, uv);
    float3 g = float3(f.sample(lin, uv + float3(e.x, 0, 0)).w - f.sample(lin, uv - float3(e.x, 0, 0)).w,
        f.sample(lin, uv + float3(0, e.y, 0)).w - f.sample(lin, uv - float3(0, e.y, 0)).w,
        f.sample(lin, uv + float3(0, 0, e.z)).w - f.sample(lin, uv - float3(0, 0, e.z)).w);
    g /= length(g) + 1.0;
    float t = u.beats * .16;
    float3 C = murC(t);
    float3 H = float3(sin(t * 1.3 + 2.4) * .8, .05 + sin(t * 1.9 + 3.2) * .3, cos(t * 1.1 + 2) * .35);
    float3 a = (c.xyz - v) * .16;
    a += g * (c.w < 40 ? .00060 : -.0012);
    a += (C - p) * float3(1, 1.9, 1.2) * .00115 * (.6 + b[id].p.w);
    float3 h = p - H;
    float R = length(h);
    a += h / max(R, .05) * .0026 * exp(-R * R * 14);
    float ring = u.sinceBeat * 1.5;
    float3 w = p - C;
    float Q = length(w);
    a += w / max(Q, .05) * .0019 * exp(-pow((Q - ring) * 9, 2)) * exp(-u.sinceBeat * 2) * (.2 + .8 * u.drum);
    float3 nq = p * 2.3 + u.beats * .05;
    a += (float3(vn3(nq), vn3(nq + 31), vn3(nq + 67)) - .5) * .0011;
    a.y -= (abs(p.y) > .75 ? sign(p.y) * .0009 : 0);
    v += a;
    float s = length(v), s1 = .0095 * (1 + .45 * u.energy + .35 * u.beat);
    v *= clamp(s, .0055, s1) / max(s, 1e-5);
    p += v * (.25 + 2.1 * u.beat);
    p = clamp(p, -B * .99, B * .99);
    b[id].p.xyz = p;
    b[id].v.xyz = v;
}

struct BV {
    float4 pos [[position]];
    float size [[point_size]];
    float a;
};

vertex BV murVS(uint i [[vertex_id]], constant U& u [[buffer(0)]], device const Bird* b [[buffer(2)]]) {
    float3 p = b[i].p.xyz;
    float f = 1.9 / (1.9 + p.z);
    BV o;
    o.pos = float4(p.x * f / (u.w / u.h), p.y * f, 0, 1);
    // Birds bank as the wave passes and show their whole wings, so it goes through the flock as a shadow.
    float t = u.beats * .16;
    float3 C = murC(t);
    float bank = exp(-pow((length(p - C) - u.sinceBeat * 1.5) * 5, 2)) * u.beat;
    float flap = .85 + .12 * sin(u.time * 22 + b[i].p.w * 40);
    o.size = clamp((1.0 + 2.6 * (f - .62)) * (flap + 1.7 * bank) * u.h / 1080 * 1.5, 1.0, 9.0);
    o.a = .30 + .5 * saturate(f - .7) + .5 * bank;
    return o;
}

fragment float4 murFS(BV in [[stage_in]], float2 c [[point_coord]]) {
    float2 d = c - .5;
    return float4(.030, .022, .045, in.a * smoothstep(.5, .32, length(d)));
}

fragment float4 murSky(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    float2 p = in.uv;
    float as = u.w / u.h;
    float3 c = ramp(
        1 - p.y, float3(1.0, .52, .20), float3(.93, .42, .36), float3(.42, .36, .56), float3(.10, .17, .36));
    c = pow(c, float3(1.55)) * .95;
    float cl = fbm(float2(p.x * as * 1.6 + u.time * .004, p.y * 7.5), 5);
    c = mix(c, float3(1.0, .56, .36) * .85, smoothstep(.50, .78, cl) * .55 * smoothstep(.0, .5, p.y));
    float2 s = float2((p.x - .68) * as, p.y - .80);
    c += float3(1.1, .55, .18) * (.018 / (dot(s, s) + .012)) * (.42 + .12 * u.beat * u.drum);
    float x = p.x * as;
    float tr = .868 + .024 * vn(float2(x * 7, 1)) - .030 * pow(vn(float2(x * 31, 2)), 2) -
               .012 * vn(float2(x * 110, 5));
    c = mix(c, float3(.020, .014, .030), smoothstep(-.0015, .0015, p.y - tr));
    return float4(c, 1);
}
