// Rain: city lights through wet glass

fragment float4 rainCity(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    float as = u.w / u.h;
    float2 p = in.uv * float2(as, 1);
    float3 c = mix(float3(.012, .014, .040), float3(.055, .024, .050), in.uv.y);
    for (int L = 0; L < 3; L++) {
        float s = 4.2 + L * 2.4;
        float2 g = p * s + float2(L * 3.3 + u.time * .012 * (L + 1), L * 1.7);
        int2 b = int2(floor(g));
        for (int y = -1; y <= 1; y++)
            for (int x = -1; x <= 1; x++) {
                int2 id = b + int2(x, y);
                float r = h2(id + L * 57);
                float hy = (id.y + .5) / s;
                if (r > .60 * smoothstep(.05, .55, hy) + .06)
                    continue;
                float2 o = float2(h2(id + 11), h2(id + 23));
                float R = (.20 + .20 * h2(id + 31));
                float d = length(g - float2(id) - o) / R;
                float bd = band(bands, h2(id + 47) * .85);
                float I = smoothstep(1.0, .90, d) * (.55 + .45 * smoothstep(.55, 1.0, d));
                float hh = h2(id + 71);
                float3 col = hh < .38   ? float3(1, .48, .13)
                             : hh < .62 ? float3(1, .13, .16)
                             : hh < .82 ? float3(.16, .55, 1)
                                        : float3(.92, .22, .85);
                c +=
                    col * I * (.06 + 1.10 * bd * bd + .50 * u.beat * step(.45, hh)) * (.75 - L * .17) *
                    (.70 + .4 * u.energy + .5 * u.drop);
            }
    }
    return float4(c, 1);
}

// Water on glass is a height, and the glass bends light by its slope. So everything here answers
// one question: how thick is the water at this point? Lengths are in screen heights, y goes down.

static float dome(float2 p, float r) {
    return sqrt(max(r * r - dot(p, p), 0.0));
}

// Where a run of water is at height y, in lane k: it wanders the way the glass lets it.
static float wander(float y, float k) {
    return (vn(float2(y * 3.1, k * 7.3)) - .5) * .62 + (vn(float2(y * 11.7, k * 3.9 + 40)) - .5) * .16;
}

// (thickness, how much of the mist is wiped away)
static float2 water(float2 p, float t, float heavy) {
    float2 w = 0;
    // Beads that sit still, grow for a while and are gone
    for (int layer = 0; layer < 2; layer++) {
        float cell = layer == 0 ? .034 : .062;
        float2 g = p / cell + layer * 17.3;
        int2 id = int2(floor(g));
        float a = h2(id + layer * 101), b = h2(id + 53 + layer * 101), e = h2(id + 211);
        float age = fract(t * (.05 + .06 * a) + b);
        float r = cell * (.10 + .24 * e * e) * smoothstep(0, .5, age) * smoothstep(1.0, .96, age);
        float2 at = (fract(g) - .5 - (float2(a, b) - .5) * .5) * cell;
        if (e > .35)
            w = max(w, float2(dome(at, r), smoothstep(r, r * .7, length(at))));
    }
    // Runs: a drop that slides, sticks and slides again, and what it leaves behind
    for (int layer = 0; layer < 2; layer++) {
        float lane = layer == 0 ? .105 : .066;
        float k = floor(p.x / lane), seed = k + layer * 500;
        float a = rnd(uint(int(seed) + 9000)), b = rnd(uint(int(seed) + 19000));
        float way = t * (.10 + .13 * a) + b * 5;
        way -= .85 * sin(way * TAU * 3) / (TAU * 3);
        float trip = floor(way / 1.7), head = way - trip * 1.7 - .2;
        float lane2 = seed + trip * 31;
        if (rnd(uint(int(lane2) + 29000)) < .55 - .55 * heavy)
            continue;
        float x = p.x - (k + .5 + wander(p.y, lane2)) * lane, up = head - p.y;
        float r = lane * (.10 + .07 * b);
        float2 at = float2(x, p.y - head);
        // Heavier at the bottom than at the top
        at.x *= at.y < 0 ? 1 - at.y / r * .55 : 1;
        at.y *= at.y < 0 ? .62 : 1.05;
        w = max(w, float2(dome(at, r) * 1.25, smoothstep(r * 1.1, r * .8, length(at))));
        if (up > 0 && up < .75) {
            float left = 1 - up / .75, step = r * 1.9;
            float n = floor(p.y / step), size = rnd(uint(int(n) * 131 + int(lane2) + 40000));
            float2 bead = float2(x + (size - .5) * r * .5, p.y - (n + .5) * step);
            w = max(w, float2(dome(bead, r * .52 * size * left), 0));
            w.y = max(w.y, smoothstep(r * .85, r * .35, abs(x)) * left * left);
        }
    }
    return w;
}

fragment float4 rainShow(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> sharp [[texture(0)]], texture2d<float> soft [[texture(1)]]) {
    float as = u.w / u.h;
    float2 p = in.uv * float2(as, 1);
    float t = u.beats * .5;
    const float e = .0012;
    // Heavier rain in a build. On the Drop a gust clears the glass from the left, and it mists up again.
    float heavy = max(u.build, .5 * u.energy);
    float2 w = water(p, t, heavy);
    float2 slope =
        float2(water(p + float2(e, 0), t, heavy).x, water(p + float2(0, e), t, heavy).x) - w.x;
    float clear = smoothstep(.0, .35, u.sinceDrop * 3.5 - in.uv.x - .15 * vn(p * 9)) * smoothstep(0.0, .5, u.drop);
    slope *= 1 - clear;
    slope = clamp(slope / e, -3.0, 3.0);
    float wet = saturate(w.x * 300) * (1 - clear);
    // A drop is a lens that shows the street upside down, the mist only shows its lights
    float3 mist = soft.sample(lin, in.uv).rgb * 1.05 + float3(.010, .012, .018);
    float3 street = sharp.sample(mir, in.uv + slope * float2(.055 / as, .055)).rgb;
    float3 c = mix(mist, street * mix(1.0, 1.55, wet), max3(wet, w.y * .75, clear));
    float glint = saturate(dot(slope, float2(-.7, -.7)) * .55);
    c += pow(glint, 3) * .22 * wet;
    c *= 1 - .35 * wet * saturate(dot(slope, float2(.7, .7)) * .4);
    return float4(c, 1);
}
