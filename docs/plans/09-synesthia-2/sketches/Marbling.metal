// Marbling: ink dropped on water every beat, combed every bar. Exact inverse maps, no textures

struct Op {
    float4 a;
    float4 b;
};

static float4 marble(float2 p, device const Op* op, int n) {
    for (int i = n - 1; i >= 0; i--) {
        float4 a = op[i].a, b = op[i].b;
        float2 d = p - a.xy;
        if (b.x < .5) {
            float r2 = a.z * a.z, l = dot(d, d);
            if (l < r2)
                return float4(a.w, b.y, float(i), sqrt(l / max(r2, 1e-6)));
            p = a.xy + d * sqrt(1 - r2 / l);
        } else if (b.x < 1.5) {
            float2 m = b.zw;
            float q = abs(dot(d, float2(-m.y, m.x)));
            p -= m * a.z * exp(-q / a.w);
        } else {
            float l = length(d);
            p = a.xy + rot(-a.z * exp(-l / a.w)) * d;
        }
    }
    return float4(-1, 0, -1, 0);
}

static float3 pigment(float k, float fade, float3 paper) {
    const float3 c[7] = {float3(.055, .085, .26), float3(.93, .90, .83), float3(.72, .10, .055),
        float3(.93, .90, .83), float3(.80, .47, .09), float3(.035, .25, .26), float3(.93, .90, .83)};
    return k < 0 ? paper : mix(paper, c[int(k) % 7], fade);
}

fragment float4 marbleFS(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    device const Op* op [[buffer(2)]], device const int* cnt [[buffer(3)]]) {
    float as = u.w / u.h;
    float2 p = (in.uv * 2 - 1) * float2(as, 1);
    float e = 2 / u.h;
    float3 paper = float3(.93, .905, .845);
    int n = cnt[0];
    float4 m = marble(p, op, n);
    float fw = fwidth(m.x) + fwidth(m.z);
    float3 c = pigment(m.x, m.y, paper);
    if (fw > .01) {
        c = 0;
        for (int i = 0; i < 6; i++) {
            float2 o = (float2(fract(i * .618 + .1), (i + .5) / 6) - .5) * e * 1.25;
            float4 q = marble(p + o, op, n);
            c += pigment(q.x, q.y, paper);
        }
        c /= 6;
    }
    float2 px = in.uv * float2(as, 1);
    float fib = fbm(px * float2(260, 210), 3) - .5;
    c *= 1 + fib * .09;
    c *= 1 - .10 * smoothstep(.75, 1.0, m.w) * step(0, m.x);
    float2 q = in.uv - .5;
    return float4(c * (1 - dot(q, q) * .28), 1);
}
