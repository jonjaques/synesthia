// Ferrofluid: a pool of black liquid, one crown of spikes per band

static float ferroH(float2 p, constant U& u, constant float* b) {
    float r = length(p);
    float pool = smoothstep(3.05, 2.35, r);
    float h = .34 * pool * (1 + .10 * u.kick);
    const float s = .36;
    float2 a = float2(1, 1.7320508) * s;
    float2 p1 = p + a * 50, p2 = p1 + a * .5;
    float2 q1 = fmod(p1, a) - a * .5, q2 = fmod(p2, a) - a * .5;
    for (int k = 0; k < 2; k++) {
        float2 q = k == 0 ? q1 : q2;
        float2 c = p - q;
        float cr = length(c);
        float drawn = smoothstep(0.0, .5, u.build);
        float env = smoothstep(2.55 - 1.5 * drawn, .3 - .2 * drawn, cr);
        float bd = band(b, .02 + cr / 2.5 * .62);
        float push = u.beat * (.35 + .65 * u.drum) * exp(-pow((cr - u.sinceBeat * 5.5) * 1.25, 2));
        float A = env * (.05 + 1.25 * bd * bd + .62 * push) * (.55 + .7 * u.energy);
        // A build draws the pool into one tall spike. The Drop lets it fall, and a wave runs to the rim.
        A += 1.7 * drawn * exp(-cr * cr * 14);
        A += 1.0 * u.drop * exp(-pow((cr - u.sinceDrop * 1.9) * 1.6, 2)) * smoothstep(2.6, 2.0, cr);
        float d = saturate(1 - length(q) / (s * .60));
        h += A * pow(d, 1.75) * 1.28;
    }
    return h;
}

static float3 studio(float3 d, constant U& u) {
    float3 c = float3(.012, .014, .020) + float3(.03, .035, .05) * saturate(d.y);
    float ph = u.beats * .06;
    float3 A = neon(.10 + ph * .08), B = neon(.55 + ph * .08);
    float2 q = d.xz / max(d.y + .25, .05);
    float top = smoothstep(.95, .35, abs(q.x * .9)) * smoothstep(.16, .04, abs(q.y + .75));
    c += top * float3(1.0, .97, .92) * 1.5 * step(0, d.y);
    float el = d.y;
    c +=
        mix(B, A, smoothstep(-1.0, 1.0, d.x)) * exp(-pow((el - .16) * 5.5, 2)) * (.34 + .5 * u.beat * u.drum);
    float2 w = float2(atan2(d.x, -d.z), d.y);
    float l1 = smoothstep(.30, .22, abs(w.x - 1.35)) * smoothstep(.55, .42, abs(w.y - .52));
    float l2 = smoothstep(.30, .22, abs(w.x + 1.45)) * smoothstep(.55, .42, abs(w.y - .50));
    float l3 = smoothstep(.75, .55, abs(abs(w.x) - 2.7)) * smoothstep(.13, .07, abs(w.y - .30));
    return c + A * l1 * (3.4 + 3 * u.beat) + B * l2 * (3.4 + 3 * u.beat) + mix(A, B, .5) * l3 * 2.0;
}

fragment float4 ferroFS(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    float2 q = (in.uv * 2 - 1) * float2(u.w / u.h, -1);
    float az = u.beats * .045;
    float3 ro = float3(sin(az) * 5.3, 2.55 - .25 * u.drop, cos(az) * 5.3), ta = float3(0, .50, 0);
    float3 f = normalize(ta - ro), r = normalize(cross(f, float3(0, 1, 0))), up = cross(r, f);
    float3 d = normalize(f * 2.05 + r * q.x + up * q.y);
    float t = max((ro.y - 2.3) / max(-d.y, .02), 1.2);
    float h = 0;
    bool hit = false;
    float3 p = ro;
    float pt = t;
    float3 back = mix(float3(.006, .007, .012),
        mix(neon(.55 + u.beats * .005), neon(.10 + u.beats * .005), in.uv.x) * .055 *
            (1 + 1.2 * u.beat * u.drum),
        exp(-pow((in.uv.y - .34) * 3.2, 2)));
    for (int i = 0; i < 110; i++) {
        p = ro + d * t;
        h = ferroH(p.xz, u, bands);
        float g = p.y - h;
        if (g < .0022 * t) {
            hit = true;
            break;
        }
        pt = t;
        t += clamp(g * .34, .004, .5);
        if (t > 16)
            break;
    }
    if (!hit && t > 15)
        return float4(back, 1);
    if (hit) {
        float a = pt, b = t;
        for (int i = 0; i < 5; i++) {
            float m = (a + b) * .5;
            float3 x = ro + d * m;
            if (x.y - ferroH(x.xz, u, bands) < 0)
                b = m;
            else
                a = m;
        }
        t = b;
        p = ro + d * t;
    }
    float R = length(p.xz);
    float2 e = float2(.0035 * max(1.0, t * .22), 0);
    float h0 = ferroH(p.xz, u, bands);
    float3 n = normalize(float3(h0 - ferroH(p.xz + e.xy, u, bands), e.x, h0 - ferroH(p.xz + e.yx, u, bands)));
    float3 rf = reflect(d, n);
    float3 loc =
        float3(dot(rf, normalize(float3(r.x, 0, r.z))), rf.y, -dot(rf, normalize(float3(f.x, 0, f.z))));
    float fr = .13 + .87 * pow(1 - saturate(dot(n, -d)), 5);
    float liquid = smoothstep(3.05, 2.9, R);
    float occ = saturate(.32 + (h0 - .30) * 1.1 + n.y * .28);
    float3 c = studio(loc, u) * fr * mix(.35, occ, liquid) * (liquid > .5 ? 2.5 : 1.0);
    float3 film = .5 + .5 * cos(TAU * (dot(n, -d) * 1.4 + float3(0, .33, .67) + u.beats * .02));
    c *= mix(float3(1), .55 + .9 * film, .30 * liquid);
    c += liquid * float3(.004, .005, .008);
    if (liquid < .5) {
        float3 tb = float3(.010, .011, .014) * (1 + .5 * vn(p.xz * float2(60, 3)));
        float gl = exp(-(R - 3) * 1.4);
        c = tb * exp(-R * .10) + c * .10 + back * .5 * smoothstep(3.0, 9.0, R) +
            neon(.3 + u.beats * .005) * gl * .035 * (.3 + u.beat * 2);
    }
    return float4(c * exp(-t * .02), 1);
}
