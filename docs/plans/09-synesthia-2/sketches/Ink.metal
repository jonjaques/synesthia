// Ink: a real fluid, pigment on wet paper. Kicks push, bars change the pigment

static float2 inkC(int i, constant U& u) {
    float a = i * TAU / 5 + u.beats * .11 + sin(u.beats * .17 + i) * .5;
    return .5 + float2(cos(a) * .27, sin(a) * .30) * (1 - .25 * u.build);
}

// The water surges on every beat and nearly rests between two of them
static float inkSurge(constant U& u) {
    return .35 + 1.9 * u.beat;
}

// One drop of pigment falls on every beat, a larger one on the first of a bar: its place and its size
static float3 inkDrop(constant U& u) {
    uint i = uint(u.beats) * 3u;
    float2 at = .5 + (float2(rnd(i), rnd(i + 1u)) - .5) * float2(.66, .60);
    float grown = 1 - exp(-u.sinceBeat * 16);
    return float3(at, (u.beatInBar < .5 ? .120 : .075) * (.55 + .45 * u.energy) * grown * u.strength);
}

static float4 inkQ(int i, constant U& u, constant float* b) {
    float e = band(b, .04 + i * .19);
    float2 c = inkC(i, u);
    float a = atan2(.5 - c.y, .5 - c.x) + sin(u.beats * .5 + i * 2.1) * 1.1;
    int k = (int(u.beats) + i) % 5;
    float hit = (k == 0 || k == 2) ? u.beat : 0;
    return float4(cos(a), sin(a), .25 * e * e + 1.9 * hit * (.35 + .65 * u.energy), hit);
}

kernel void inkForce(constant U& u [[buffer(0)]], constant float* b [[buffer(1)]],
    texture2d<float> v [[texture(0)]], texture2d<float, access::write> o [[texture(1)]],
    uint2 id [[thread_position_in_grid]]) {
    float2 sz = float2(v.get_width(), v.get_height()), uv = (float2(id) + .5) / sz, e = 1 / sz;
    float2 c = v.sample(lin, uv - v.sample(lin, uv).xy * e * inkSurge(u)).xy;
#define CU(q)                                                                                                \
    (v.sample(lin, (q) + float2(e.x, 0)).y - v.sample(lin, (q) - float2(e.x, 0)).y -                         \
        v.sample(lin, (q) + float2(0, e.y)).x + v.sample(lin, (q) - float2(0, e.y)).x)
    float w = CU(uv);
    float2 g = float2(abs(CU(uv + float2(e.x, 0))) - abs(CU(uv - float2(e.x, 0))),
        abs(CU(uv + float2(0, e.y))) - abs(CU(uv - float2(0, e.y))));
    g /= length(g) + 1e-4;
    c += float2(g.y, -g.x) * w * .055;
    c *= .9975;
    for (int i = 0; i < 5; i++) {
        float4 q = inkQ(i, u, b);
        float2 d = (uv - inkC(i, u)) * float2(u.w / u.h, 1);
        c += q.xy * q.z * .62 * exp(-dot(d, d) * 700);
        c += float2(-d.y, d.x) * q.w * 3.0 * exp(-dot(d, d) * 160);
    }
    // The drop pushes the water aside where it lands.
    float3 drop = inkDrop(u);
    float2 aside = (uv - drop.xy) * float2(u.w / u.h, 1);
    c += float2(-aside.y, aside.x) * 26 * exp(-dot(aside, aside) * 180) * exp(-u.sinceBeat * 12) *
         (int(u.beats) & 1 ? 1 : -1) * u.strength;
    float2 ed = smoothstep(0, .03, uv) * smoothstep(0, .03, 1 - uv);
    o.write(float4(c * ed.x * ed.y, 0, 0), id);
}

kernel void inkDiv(texture2d<float> v [[texture(0)]], texture2d<float, access::write> o [[texture(1)]],
    uint2 id [[thread_position_in_grid]]) {
    float2 e = 1 / float2(v.get_width(), v.get_height()), uv = (float2(id) + .5) * e;
    o.write(float4(.5 * (v.sample(lin, uv + float2(e.x, 0)).x - v.sample(lin, uv - float2(e.x, 0)).x +
                            v.sample(lin, uv + float2(0, e.y)).y - v.sample(lin, uv - float2(0, e.y)).y)),
        id);
}

kernel void inkJac(texture2d<float> p [[texture(0)]], texture2d<float> d [[texture(1)]],
    texture2d<float, access::write> o [[texture(2)]], uint2 id [[thread_position_in_grid]]) {
    float2 e = 1 / float2(p.get_width(), p.get_height()), uv = (float2(id) + .5) * e;
    o.write(float4((p.sample(lin, uv + float2(e.x, 0)).x + p.sample(lin, uv - float2(e.x, 0)).x +
                       p.sample(lin, uv + float2(0, e.y)).x + p.sample(lin, uv - float2(0, e.y)).x -
                       d.sample(lin, uv).x) *
                   .25),
        id);
}

kernel void inkGrad(texture2d<float> v [[texture(0)]], texture2d<float> p [[texture(1)]],
    texture2d<float, access::write> o [[texture(2)]], uint2 id [[thread_position_in_grid]]) {
    float2 e = 1 / float2(p.get_width(), p.get_height()), uv = (float2(id) + .5) * e;
    o.write(
        float4(v.sample(lin, uv).xy -
                   .5 * float2(p.sample(lin, uv + float2(e.x, 0)).x - p.sample(lin, uv - float2(e.x, 0)).x,
                            p.sample(lin, uv + float2(0, e.y)).x - p.sample(lin, uv - float2(0, e.y)).x),
            0, 0),
        id);
}

kernel void inkDye(constant U& u [[buffer(0)]], constant float* b [[buffer(1)]],
    texture2d<float> d [[texture(0)]], texture2d<float> v [[texture(1)]],
    texture2d<float, access::write> o [[texture(2)]], uint2 id [[thread_position_in_grid]]) {
    float2 sz = float2(d.get_width(), d.get_height()), uv = (float2(id) + .5) / sz,
           vs = float2(v.get_width(), v.get_height());
    float surge = inkSurge(u);
    float2 m = uv - .5 * surge * v.sample(lin, uv).xy / vs;
    float4 c = max(cubic(d, uv - surge * v.sample(lin, m).xy / vs), 0) * .9985;
    const float3 pig[6] = {float3(2.3, 1.45, .35), float3(.22, 2.2, 1.75), float3(.10, .75, 2.5),
        float3(2.2, .45, .75), float3(1.0, 2.2, .5), float3(.05, 1.5, 2.6)};
    for (int i = 0; i < 5; i++) {
        float4 q = inkQ(i, u, b);
        float2 x = (uv - inkC(i, u)) * float2(u.w / u.h, 1);
        float r = dot(x, x);
        c.rgb += pig[(i + int(u.bar / 2)) % 6] * (.050 * q.z * exp(-r * 2300) + .30 * q.w * exp(-r * 1100));
    }
    float3 drop = inkDrop(u);
    float away = length((uv - drop.xy) * float2(u.w / u.h, 1));
    c.rgb += pig[int(u.beats) % 6] * smoothstep(drop.z, drop.z * .75, away) * exp(-u.sinceBeat * 14) * .55;
    o.write(c, id);
}

fragment float4 inkShow(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> d [[texture(0)]]) {
    float2 e = 1.5 / float2(d.get_width(), d.get_height());
    float3 c = d.sample(lin, in.uv).rgb;
    float gx = dot(d.sample(lin, in.uv + float2(e.x, 0)).rgb - d.sample(lin, in.uv - float2(e.x, 0)).rgb,
              float3(1)),
          gy = dot(d.sample(lin, in.uv + float2(0, e.y)).rgb - d.sample(lin, in.uv - float2(0, e.y)).rgb,
              float3(1));
    float2 px = in.uv * float2(u.w / u.h, 1);
    float fib = fbm(px * float2(240, 190), 3) - .5, big = fbm(px * 5, 4) - .5;
    float3 paper = float3(.93, .905, .85) * (1 + fib * .055 + big * .05);
    float3 col = paper * exp(-c * (1.05 + fib * .5));
    float sp = saturate((-gx * .7 - gy * .7) * 1.6);
    col += sp * .11 * saturate(dot(c, float3(.4)));
    col *= 1 - saturate((gx + gy) * .5) * .10;
    float2 q = in.uv - .5;
    col *= 1 - dot(q, q) * .35;
    return float4(col, 1);
}
