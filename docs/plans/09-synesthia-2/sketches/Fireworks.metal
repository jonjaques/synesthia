// Fireworks: rockets leave early so the shell opens on the beat

struct Shell {
    float4 a;
    float4 b;
}; // x, y, seconds since it opened, seed | hue, size, kind, lift time

struct PV {
    float4 pos [[position]];
    float size [[point_size]];
    float3 col;
};

vertex PV fwVS(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]],
    device const Shell* sh [[buffer(2)]]) {
    Shell s = sh[iid];
    float as = u.w / u.h;
    uint sp = vid / 14u, tr = vid % 14u;
    float t = s.a.z - float(tr) * .024;
    PV o;
    o.size = 0;
    o.col = 0;
    o.pos = float4(9, 9, 0, 1);
    if (s.b.y <= 0)
        return o;
    uint sd = uint(s.a.w * 4096) * 977u + sp * 31u;
    if (s.a.z < 0) {
        if (sp > 26u)
            return o;
        float k = saturate(1 + (s.a.z - float(tr) * .010 - float(sp) * .012) / s.b.w);
        if (k <= 0)
            return o;
        float e = 1 - pow(1 - k, 2.0);
        float2 p = float2(
            s.a.x + (rnd(sd) - .5) * .006 * sp * .3 + sin(k * 9 + s.a.w * 9) * .004, mix(-.42, s.a.y, e));
        o.pos = float4(p.x / as, p.y, 0, 1);
        o.size = 2.6 * u.h / 1080;
        o.col = float3(1, .62, .25) * .55 * exp(-float(sp) * .16);
        return o;
    }
    if (t < 0)
        return o;
    float life = 1.35 + .9 * rnd(sd + 5u) + .5 * s.b.y;
    if (t > life)
        return o;
    float z = rnd(sd + 1u) * 2 - 1, a = rnd(sd + 2u) * TAU, q = sqrt(1 - z * z);
    float3 d = float3(q * cos(a), q * sin(a), z);
    float v = 1.0;
    int kind = int(s.b.z);
    if (kind == 1) {
        d = normalize(float3(cos(a), sin(a) * .35 + .1 * z, sin(a)));
    } else if (kind == 2) {
        v = .55 + .75 * float(sp % 3u) / 2;
    } else if (kind == 3) {
        d.xy = d.xy * .75;
        v = .8 + .3 * rnd(sd + 3u);
    }
    float dr = kind == 3 ? 1.5 : 2.35;
    v *= s.b.y * (.92 + .16 * rnd(sd + 4u));
    float g = kind == 3 ? .20 : .115;
    float x = (1 - exp(-dr * t)) / dr;
    float2 p = s.a.xy + d.xy * v * x * 2.2 - float2(0, g * (t - x) * (1 + .4 * t));
    float persp = 1 + d.z * .18 * x;
    p = s.a.xy + (p - s.a.xy) * persp;
    o.pos = float4(p.x / as, p.y, 0, 1);
    float L = t / life;
    float f = 1.3 * pow(1 - L, 3);
    float tw = kind == 2 && L > .45 ? 1 + .5 * sin(u.time * 30 + rnd(sd + 13u) * TAU) : 1;
    float3 hue = kind == 0   ? neon(s.b.x)
                 : kind == 1 ? float3(1, .18, .30)
                 : kind == 2 ? neon(s.b.x + float(sp % 3u) * .2)
                             : float3(1, .50, .12);
    hue = pow(hue, float3(1.35));
    float3 c = mix(float3(1, .86, .62) * 1.1, hue * 1.55, smoothstep(.0, .07, L));
    c = mix(c, kind == 3 ? float3(1, .55, .16) : hue * .8, smoothstep(.45, 1.0, L));
    o.col = c * f * tw * exp(-float(tr) * .17) * (kind == 3 ? .85 : 1.0);
    o.size = (5.6 - float(tr) * .22) * (u.h / 1080) * (1 + .5 * (1 - L) + .8 * exp(-t * 9));
    return o;
}

fragment float4 fwFS(PV in [[stage_in]], float2 pc [[point_coord]]) {
    float2 d = pc - .5;
    float r = dot(d, d) * 4;
    return float4(in.col * exp(-r * 3.2) * smoothstep(1, .7, r), 1);
}

fragment float4 fwSmoke(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> prev [[texture(0)]], texture2d<float> now [[texture(1)]]) {
    float2 w = (float2(fbm(in.uv * 5 + u.time * .06, 3), fbm(in.uv * 5 + 9 - u.time * .05, 3)) - .47) * .010;
    float2 e = 2.5 / float2(prev.get_width(), prev.get_height());
    float3 c = 0;
    for (int i = 0; i < 4; i++)
        c += prev.sample(lin, in.uv + w + float2(.0004, .0006) + e * float2(i & 1 ? 1 : -1, i & 2 ? 1 : -1))
                 .rgb;
    float3 n = 0;
    for (int i = 0; i < 8; i++)
        n += now.sample(lin, in.uv + e * 2.2 * float2(cos(i * .785), sin(i * .785))).rgb;
    return float4(c * .25 * .985 + n / 8 * .05, 1);
}

static float skyline(float x) {
    float a = h2(int2(floor(x * 26), 3)), b = h2(int2(floor(x * 11 + 5), 8)), c = h2(int2(floor(x * 47), 5));
    return max(max(.030 + .075 * a * a, .02 + .13 * pow(b, 5)), .02 + .035 * c) *
           (.75 + .5 * vn(float2(x * 2.2, 1)));
}

fragment float4 fwShow(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> now [[texture(0)]], texture2d<float> smoke [[texture(1)]],
    device const Shell* sh [[buffer(2)]]) {
    float as = u.w / u.h, hz = .745;
    float2 uv = in.uv;
    bool water = uv.y > hz;
    float dep = (uv.y - hz) / (1 - hz);
    if (water) {
        float k = 1 / (dep + .05);
        float2 rp = float2(vn(float2(uv.x * 60 * (.4 + dep), k * 7 + u.time * 1.6)),
                        vn(float2(uv.x * 22, k * 15 - u.time * 1.1))) -
                    .5;
        uv.y = hz - (uv.y - hz) * 1.55 + rp.y * .035 * (.25 + dep);
        uv.x += rp.x * .012 * (.3 + dep);
    }
    float3 c = mix(float3(.010, .012, .035), float3(.040, .022, .060), smoothstep(.0, hz, uv.y));
    float3 sm = smoke.sample(lin, uv).rgb;
    // The flash with which a shell opens lights the smoke, the houses and the water. It is what the eye
    // takes for the beat. The sparks alone get lost among those of the last shells.
    float2 at = float2((uv.x * 2 - 1) * as, 1 - uv.y * 2);
    float3 flash = 0;
    for (int i = 0; i < 48; i++) {
        float4 a = sh[i].a, b = sh[i].b;
        if (b.y <= 0 || a.z < 0 || a.z > .5)
            continue;
        float2 d = at - a.xy;
        flash += mix(float3(1, .86, .66), neon(b.x), .35) * b.y * exp(-a.z * 9) * exp(-dot(d, d) * 2.0);
    }
    c += flash * (.10 + .40 * fbm(uv * float2(7, 9) + u.time * .03, 4));
    c += sm * (.42 + .9 * fbm(uv * float2(7, 9) + u.time * .03, 4));
    c += now.sample(lin, uv).rgb;
    float x = uv.x * as;
    float sk = skyline(x), y = hz - uv.y;
    if (y < sk && y >= 0) {
        float3 b = float3(.006, .007, .014) + sm * .10 + flash * .10;
        float2 g = float2(x * 190, y * 210);
        float on = step(.80, h2(int2(floor(g)))) * step(.25, fract(g.x)) * step(.35, fract(g.y));
        b += on * mix(float3(1, .62, .25), float3(.6, .8, 1), step(.75, h2(int2(floor(g)) + 9))) * .16;
        c = b;
    }
    if (water) {
        c *= .50 * (1 - .45 * dep);
        c += float3(.004, .008, .016);
    }
    return float4(c, 1);
}
