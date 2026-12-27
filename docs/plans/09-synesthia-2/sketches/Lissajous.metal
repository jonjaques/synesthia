// Lissajous: left against right on an old oscilloscope

struct LV {
    float4 pos [[position]];
    float2 q;
    float i;
};

static float2 xyAt(device const float2* s, float t) {
    int i = clamp(int(t), 1, 4093);
    float f = t - i;
    float2 a = s[i - 1], b = s[i], c = s[i + 1], d = s[i + 2];
    float2 v = b + .5 * f * (c - a + f * (2 * a - 5 * b + 4 * c - d + f * (3 * (b - c) + d - a)));
    return float2(v.x - v.y, v.x + v.y) * .7071;
}

// A build closes the trace to a circle
static float2 trace(device const float2* s, float t, float g, constant U& u) {
    float2 p = float2(xyAt(s, t).x * 1.35 + xyAt(s, t - 60).y * .55, xyAt(s, t).y) * g;
    float round = .94 * smoothstep(0.0, .35, u.build), a = t * TAU / 190;
    return mix(p, float2(cos(a), sin(a)) * (.42 + .30 * length(p)), round);
}

vertex LV phoVS(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]],
    device const float2* s [[buffer(2)]]) {
    // The Drop doubles it: every second piece is drawn mirrored.
    uint copies = u.drop > .02 ? 2 : 1;
    float step = 760.0 / 6000 * copies, t0 = 4094 - 760 + (iid / copies) * step;
    float g = (1.05 + .9 * (1 - u.level)) * (.62 + .40 * u.energy + .30 * u.drop) * (1 + .7 * u.beat);
    float2 a = trace(s, t0, g, u), b = trace(s, t0 + step, g, u);
    if (iid % copies == 1) {
        a = -a.yx;
        b = -b.yx;
    }
    float2 d = b - a;
    float l = length(d);
    float2 n = l > 1e-5 ? d / l : float2(1, 0), m = float2(-n.y, n.x);
    float w = .0085;
    float2 c = float2((vid & 1) ? 1.0 : -1.0, (vid & 2) ? 1.0 : -1.0);
    float2 p = (c.x < 0 ? a : b) + n * c.x * w + m * c.y * w;
    LV o;
    o.pos = float4(p.x * u.h / u.w, p.y, 0, 1);
    o.q = c;
    o.i = .00012 * copies / (l + .0011) * (.35 + .65 * float(iid) / 6000);
    return o;
}

fragment float4 phoFS(LV in [[stage_in]]) {
    return float4(float3(in.i * exp(-in.q.y * in.q.y * 9) * smoothstep(1, .6, abs(in.q.x))), 1);
}

fragment float4 phoFade(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> t [[texture(0)]]) {
    float2 e = .7 / float2(t.get_width(), t.get_height());
    float a = t.sample(lin, in.uv).x * .7 +
              (t.sample(lin, in.uv + e).x + t.sample(lin, in.uv - e).x +
                  t.sample(lin, in.uv + float2(e.x, -e.y)).x + t.sample(lin, in.uv + float2(-e.x, e.y)).x) *
                  .075;
    return float4(float3(a * .93), 1);
}

fragment float4 phoShow(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> t [[texture(0)]]) {
    float as = u.w / u.h;
    float2 p = (in.uv * 2 - 1);
    float2 q = p * (1 + .035 * dot(p, p));
    float v = 0;
    if (all(abs(q) < 1.0))
        v = t.sample(lin, q * .5 + .5).x;
    // Green, amber, blue: another tube for every section
    const float3 tubes[3] = {float3(.10, 1.0, .46), float3(1.0, .56, .10), float3(.20, .62, 1.0)};
    float3 tube = tubes[int(u.section) % 3];
    float3 c = tube * v * 1.9 + mix(tube, float3(1), .75) * min(pow(v, 2.2) * .9, .6);
    float2 g = q * float2(as, 1) * 5;
    float2 f = abs(fract(g) - .5);
    float2 w = fwidth(g);
    float gr = max(smoothstep(w.x, 0.0, .5 - f.x), smoothstep(w.y, 0.0, .5 - f.y));
    float tick = 0;
    float2 g5 = q * float2(as, 1) * 25;
    float2 f5 = abs(fract(g5) - .5), w5 = fwidth(g5);
    tick = max(smoothstep(w5.x, 0.0, .5 - f5.x) * step(abs(q.y), .018),
        smoothstep(w5.y, 0.0, .5 - f5.y) * step(abs(q.x) * as, .018));
    c += (tube * .10 + .01) * (gr * .75 + tick);
    c += tube * .028 * exp(-dot(q, q) * 1.2) * (1 + 1.5 * u.beat * u.drum);
    c *= smoothstep(1.02, .92, max(abs(q.x), abs(q.y)));
    return float4(c, 1);
}
