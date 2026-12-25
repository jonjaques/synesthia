// Laser Show: a new cue every bar, and on every beat a shot of light runs out along each beam

fragment float4 laserFS(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    float as = u.w / u.h;
    float2 q = (in.uv * 2 - 1) * float2(as, -1);
    float3 ro = float3(sin(u.beats * .04) * .8, 1.5, -10.5), f = normalize(float3(0, 2.55, 0) - ro),
           r = normalize(cross(float3(0, 1, 0), f)), up = cross(f, r);
    float3 d = normalize(f * 1.55 + r * q.x + up * q.y);
    int cue = int(u.bar) % 4;
    // A fan opens once per bar and stays open. The beat is the light that runs along its beams. Making all
    // of them brighter at once is what macOS's flash detector objects to.
    float op = (1 - exp(-u.sinceBar * 5)) * (1 - .85 * u.build);
    // They sweep on the beat too, as lasers in a club do.
    float sweep = leaps(u);
    float3 A = neon(.05 + u.bar * .17), B = neon(.42 + u.bar * .17);
    float3 c = 0;
    float E = .35 + .65 * u.energy;
    float wall = smoothstep(.0, .02, in.uv.y - .28) * smoothstep(.72, .70, in.uv.y);
    float2 g = float2((in.uv.x - .5) * 74, in.uv.y * 42);
    float bd = band(bands, abs(in.uv.x - .5) * 2.1);
    float lit = step((.70 - in.uv.y) / .42, bd * .95) * wall * smoothstep(.98, .8, abs(in.uv.x - .5) * 2);
    float2 lf = fract(g) - .5;
    c += mix(A, B, in.uv.x) * lit * exp(-dot(lf, lf) * 14) * .16 * (1 - u.build) * (.8 + .5 * u.beat);
    for (int s = 0; s < 9; s++) {
        bool top = s < 5;
        float3 S = top ? float3((s - 2) * 3.1, 5.6, 1.0) : float3((s - 6.5) * 4.0, .35, .6);
        int m = top ? 7 : 6;
        for (int j = 0; j < m; j++) {
            float k = j - (m - 1) * .5;
            float3 e;
            float on = 1;
            float sg = top ? -1 : 1;
            if (cue == 0) {
                float a = k * (.05 + .17 * op) + sin(sweep * TAU / 8 + s) * .35;
                e = float3(sin(a), sg * cos(a), -.35);
            } else if (cue == 1) {
                float3 F = float3(sin(sweep * TAU / 8) * 3, 2.4 + cos(sweep * TAU / 8), -4.5);
                e = F - S + float3(k * (.15 + .9 * op), k * .1, 0);
            } else if (cue == 2) {
                float a = sweep * TAU / 16 + (s * 7 + j) * TAU / 59;
                float R = 1.4 + 2.2 * op;
                e = float3(cos(a) * R, 1.9 + sin(a) * R, -9) - S * float3(1, .55, 1) * .9;
            } else {
                float a = k * .19 + (fmod(floor(u.beats) + s, 2.0) * 2 - 1) * .28;
                e = float3(sin(a), sg * cos(a), -.55);
                on = fmod(floor(u.beats) + s, 3.0) < 1.5 ? 1 : .06;
            }
            e = normalize(e);
            float3 n = cross(d, e);
            float nn = dot(n, n);
            float3 w = S - ro;
            float tr = dot(cross(w, e), n) / nn, tb = dot(cross(w, d), n) / nn;
            if (tr < .2 || tb < 0)
                continue;
            float ds = abs(dot(w, n)) / sqrt(nn);
            float hz = vn3((S + e * tb) * .55 + float3(u.time * .25, u.time * .1, 0));
            float px = tr * .0011;
            float I = exp(-pow(ds / (px + .008), 2)) * 1.5 + .010 / (1 + pow(ds / .05, 2)) +
                      .0009 / (.02 + ds * ds * .5);
            float shot = exp(-pow((tb - u.sinceBeat * 24) * .26, 2)) * u.strength;
            c += ((s + j) & 1 ? A : B) * I * (.25 + 1.2 * hz * hz) * exp(-tb * .055) * on * E *
                 (.42 + .40 * u.beat + 1.0 * shot);
        }
        float3 w = S - ro;
        float t = dot(w, d);
        float ds = length(w - d * t);
        c += (s & 1 ? A : B) * (.0035 / (ds * ds + .003)) * E * (.35 + .6 * u.beat);
    }
    float2 cr = float2(in.uv.x * as * 9, (1 - in.uv.y) * 9);
    float hd = 0;
    for (int L = 0; L < 3; L++) {
        float sc = 1 + L * .35;
        float x = cr.x * sc + L * 3.7;
        float id = floor(x);
        float fx = fract(x) - .5;
        float hh = (.55 + .45 * h2(int2(id, L)) +
                       .16 * abs(sin(u.beats * M_PI_F + h2(int2(id, L + 9)) * .6)) * u.drum) /
                       sc +
                   (2 - L) * .18;
        float2 hp = float2(fx, (cr.y - hh) * sc);
        float head = smoothstep(.235, .205, length(hp * float2(1, .82)));
        float sh = smoothstep(.02, -.02, hp.y + .24 + fx * fx * .9);
        float arm = h2(int2(id, L + 20)) > .62
                        ? smoothstep(.055, .035, abs(fx - .30 + hp.y * .10)) *
                              step(hp.y, .75 + .2 * sin(u.beats * M_PI_F)) * step(-.3, hp.y)
                        : 0;
        hd = max(hd, max(max(head, sh), arm));
    }
    float fog = exp(-(1 - in.uv.y) * 3.2) * fbm(in.uv * float2(6, 3) + u.time * .05, 4);
    c += mix(A, B, .5 + .5 * sin(in.uv.x * 6)) * fog * .13 * E;
    c = mix(c, c * .02 + mix(A, B, in.uv.x) * .006, hd);
    return float4(c, 1);
}
