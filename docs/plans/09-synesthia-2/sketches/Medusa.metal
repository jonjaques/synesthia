// Medusa: jellyfish that take one stroke every two beats, half of them on the odd ones

static float2 bell(float3 p, float ph, float R) {
    float sq = .5 - .5 * cos(TAU * ph);
    float w = R * (1.0 - .20 * sq * smoothstep(.3, -.5, p.y / R)), h = R * (.78 + .16 * sq);
    float r = length(p.xz);
    float a = atan2(p.z, p.x);
    float scal = 1 + .025 * cos(a * 16) * smoothstep(.2, -.25, p.y / R);
    float3 q = float3(p.x / (w * scal), p.y / h, p.z / (w * scal));
    float d = (length(q) - 1) * R * .62;
    float cut = -(p.y + .26 * R + .05 * R * cos(a * 16));
    return float2(max(abs(d) - .012 * R, cut), r);
}

static float3 jelly(float3 ro, float3 d, float3 c, float R, float ph, float hue, constant U& u, float seed) {
    float3 o = ro - c;
    float b = dot(o, d);
    float disc = b * b - dot(o + float3(0, 1.15 * R, 0), o + float3(0, 1.15 * R, 0));
    (void)disc;
    float3 m = o - d * b;
    if (length(m * float3(1, .42, 1) + float3(0, .42 * R, 0)) > 1.75 * R)
        return 0;
    float t = max(-b - 2.7 * R, 0.0), te = -b + 2.7 * R;
    float3 g = 0;
    float3 A = neon(hue), B = neon(hue + .22);
    for (int i = 0; i < 54 && t < te; i++) {
        float3 p = o + d * t;
        float2 be = bell(p, ph, R);
        float dd = abs(be.x);
        float inner = length(p * float3(1, 1.25, 1) - float3(0, .12 * R, 0)) - .30 * R;
        float a = atan2(p.z, p.x);
        float ribs = .5 + .5 * cos(a * 16);
        g += (A * (.55 + .75 * ribs) * .0105 / (dd * dd * 60 / (R * R) + .035) +
                 B * .014 / (max(inner, 0.0) * max(inner, 0.0) * 90 / (R * R) + .10)) *
             R;
        float td = 1e3;
        float y = -p.y / R;
        if (y > .0) {
            float lag = ph - y * .22;
            float sw = sin(TAU * lag) * .07 * y + sin(y * 2.1 + u.time * .7 + seed) * .06 * y;
            for (int k = 0; k < 2; k++) {
                float n = k == 0 ? 12 : 5;
                float rr = (k == 0 ? .86 : .22) * R * (1 - .10 * y);
                float an = (round(a / TAU * n) + 0) / n * TAU;
                float3 q = float3(cos(an) * rr, 0, sin(an) * rr);
                float2 dx = p.xz - q.xz -
                            float2(sw + .05 * sin(y * 5 + an * 3 + u.time), .04 * cos(y * 4 + an * 5)) * R *
                                (.5 + y * .5);
                float w = (k == 0 ? .010 : .050 * (1 + .35 * sin(y * 13 + an))) * R;
                float l = length(dx) - w;
                float fade = smoothstep(k == 0 ? 2.6 : 1.9, .6, y);
                g += (k == 0 ? A : B) * fade * .0048 / (max(l, 0.0) * max(l, 0.0) * 900 / (R * R) + .055) * R;
                td = min(td, l);
            }
        }
        t += clamp(min(dd, max(td, .02 * R)) * .75, .022 * R, .16 * R);
    }
    return g;
}

fragment float4 medusaFS(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    float as = u.w / u.h;
    float2 q = (in.uv * 2 - 1) * float2(as, -1);
    float3 ro = float3(0, 0, -5), d = normalize(float3(q, 2.0));
    float3 c = mix(float3(.002, .010, .028), float3(.010, .060, .105), smoothstep(-1.0, 1.0, q.y));
    float ray = fbm(float2(q.x * 2.2 - q.y * .55 + u.time * .02, u.time * .05), 4);
    // Light from above goes out in a build and floods the water on the Drop.
    c *= 1 - .6 * u.build;
    c += float3(.03, .12, .16) * pow(ray, 3) * smoothstep(-.9 - .8 * u.drop, 1.1, q.y) *
         (1.8 * (1 - .8 * u.build) + 5 * u.drop);
    const float4 pos[5] = {float4(-.55, .30, 0, .78), float4(1.75, -.05, 1.3, .62),
        float4(-2.35, -.35, 1.9, .55), float4(.75, 1.15, 2.7, .42), float4(-1.05, -1.25, 3.4, .40)};
    for (int i = 4; i >= 0; i--) {
        float off = i * .25;
        float bt = u.beats * (i == 0 ? .5 : .5) + off * 2;
        float ph = fract(bt);
        float e = ph < .32 ? pow(ph / .32, .7) * .5 : .5 + .5 * pow((ph - .32) / .68, .75);
        float lift = (floor(bt) + smoothstep(0, 1, saturate(ph * 1.7))) * .16;
        float3 p = pos[i].xyz;
        p.y = fmod(p.y + lift + 3 + i * .7, 5.6) - 2.6 - .7 * u.build * u.build + .35 * u.drop;
        p.x += .22 * sin(u.time * .19 + i * 2.1);
        float lev = i == 0 ? u.bass : band(bands, .15 + i * .17);
        c += jelly(ro, d, p, pos[i].w, e, .02 + i * .19 + u.bar * .008, u, i * 3.1) *
             (.24 + .95 * lev * lev + .45 * u.beat) * (.55 + .45 * u.energy) * (1 - .55 * u.build) *
             exp(-pos[i].z * .24);
    }
    float2 g = q * 16 + float2(u.time * .12, -u.time * .25);
    float sn = 0;
    for (int k = 0; k < 2; k++) {
        float2 z = g * (1 + k * .9) + k * 7.7;
        int2 id = int2(floor(z));
        float2 o = float2(h2(id), h2(id + 91)) - .5;
        sn += exp(-pow(length(fract(z) - .5 - o * .7) * (14 + k * 5), 2)) * h2(id + 33);
    }
    c += float3(.35, .75, .85) * sn * .10 * (.5 + u.treble);
    return float4(c, 1);
}
