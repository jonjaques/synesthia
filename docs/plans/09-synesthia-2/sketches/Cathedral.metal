// Cathedral: a nave through a folded space, a ring of light runs ahead on the beat

constant float naveHeight = -.10, naveRadius = .19;

// Three mirrors and a lens. Whatever sticks out of a box is reflected back into it, and whatever
// comes near the middle is pushed out through a sphere. `scale` is how much all that has
// magnified, so dividing by it turns a distance in the folded space back into a real one. After
// seven rounds a plain floor has become a building.
static float building(float3 p, thread float3& planes, thread float& middle) {
    const float3 box = float3(.930, .900, .930);
    const float bay = 2 * box.z;
    p.z = p.z - bay * floor(p.z / bay) - box.z;
    float scale = 1;
    planes = 1e3;
    middle = 1e3;
    for (int round = 0; round < 7; round++) {
        p = select(p, copysign(2 * box, p) - p, abs(p) > box);
        float away = dot(p, p), lens = max(1.03 / away, 1.0);
        p *= lens;
        scale *= lens;
        p.y -= .02;
        planes = min(planes, abs(p));
        middle = min(middle, away);
    }
    return .5 * abs(p.y - .30) / scale - .0006;
}

// The same with a tube cut out of it, for the camera to fly through.
static float cath(float3 p, thread float3& planes, thread float& middle) {
    float2 across = p.xy - float2(0, naveHeight);
    across.y *= across.y > 0 ? .62 : 1.25;
    return max(building(p, planes, middle), naveRadius - length(across));
}

fragment float4 cathFS(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    float as = u.w / u.h;
    float2 q = (in.uv * 2 - 1) * float2(as, -1);
    float3 ro = float3(.022 * sin(u.beats * .05), naveHeight + .012 * sin(u.beats * .07), leaps(u) * .060);
    float3 f = normalize(float3(.05 * sin(u.beats * .043), .05 + .04 * sin(u.beats * .061), 1)),
           r = normalize(cross(float3(0, 1, 0), f)), up = cross(f, r);
    q = rot(.06 * sin(u.beats * .031)) * q;
    float3 d = normalize(f * .95 + r * q.x + up * q.y);
    float t = .01 + .006 * h2(int2(in.pos.xy));
    float3 planes;
    float middle;
    int i = 0;
    float front = .45 + u.sinceBeat * 2.4;
    bool hit = false;
    for (; i < 140; i++) {
        float h = cath(ro + d * t, planes, middle);
        if (h < .0006 * t + .00012) {
            hit = true;
            break;
        }
        t += h * .90;
        if (t > 6)
            break;
    }
    float3 key = normalize(float3(.35, .75, -.55)),
           haze = mix(float3(.010, .008, .024), neon(.60 + u.bar * .02) * .050, .6) * (1 + .5 * u.level);
    float3 c = 0;
    if (hit) {
        float3 p = ro + d * t, ignored;
        float other;
        float2 e = float2(.0009 * max(t, .15), 0);
        float h0 = cath(p, planes, middle);
        float3 n = normalize(float3(cath(p + e.xyy, ignored, other), cath(p + e.yxy, ignored, other),
                                 cath(p + e.yyx, ignored, other)) -
                             h0);
        float ao = pow(saturate(1 - float(i) / 118), 2.4);
        float3 stone = mix(float3(.105, .086, .070), .13 * neon(.02 + planes.x * .5 + u.bar * .015) + .02,
            smoothstep(.0, .6, middle));
        float df = saturate(dot(n, key)), bk = saturate(dot(n, -d));
        float spc = pow(saturate(dot(reflect(d, n), key)), 24);
        c = stone * (df * 1.3 + bk * bk * .8 + .03) * ao + spc * .12 * ao * float3(1, .8, .6);
        // In a build the light goes out until only the windows are left. On the Drop they all shine.
        c *= (.60 + .55 * u.energy) * (1 - .85 * u.build) + .8 * u.drop;
        float window = smoothstep(.055, .0, planes.x) + smoothstep(.05, .0, planes.z) * .8;
        float bd = band(bands, fract(planes.y * 2.1));
        c += neon(.55 + planes.y * .8 + u.bar * .05) * window *
             (bd * bd * 1.2 + .25 * u.build + .8 * u.drop) * ao;
        c += neon(.05 + planes.x * .3 + u.bar * .03) * exp(-pow((t - front) * 6.5, 2)) * .60 *
             exp(-u.sinceBeat * 1.7) * u.strength * ao;
    }
    float fg = 1 - exp(-t * .55);
    c = mix(c, haze, fg);
    float2 aq = q - float2(0, .02);
    c += float3(1, .62, .30) * exp(-dot(aq, aq) * 9) * .055 * fg * (1 + u.level);
    return float4(c, 1);
}
