// Night Drive: the road runs exactly one row a beat; the hills are the last seconds of spectrum

struct DV {
    float4 pos [[position]];
    float2 g;
    float3 w;
    float h;
    float ripple;
};

constant int DC = 88, DR = 110;

vertex DV driveVS(uint vid [[vertex_id]], uint iid [[instance_id]], constant U& u [[buffer(0)]],
    texture2d<float> hist [[texture(0)]]) {
    uint quad = vid / 6;
    const uint2 c6[6] = {uint2(0, 0), uint2(1, 0), uint2(0, 1), uint2(0, 1), uint2(1, 0), uint2(1, 1)};
    uint2 c = uint2(quad % DC, quad / DC) + c6[vid % 6];
    float s = u.beats, fr = fract(s);
    float x = (float(c.x) - DC / 2) * 1.0, z = (float(c.y) - fr) * 1.7;
    float row = float(c.y) + floor(s);
    float ax = abs(x);
    float lift = smoothstep(4.5, 22, ax);
    float age = max(0.0, (DR - z) / 2) * 0 + z / 2;
    float br = u.beats - age * .5;
    float v =
        hist.sample(wrp, float2((clamp((ax - 4) / 40, 0.0, 1.0) * 60 + .5) / 64, (floor(br * 16) + .5) / 512))
            .x;
    float ridge = vn(float2(x * .33 + 40, row * .27));
    float hh =
        lift * (pow(v, 1.7) * 11 * (.4 + .6 * ridge) + ridge * ridge * 6.5) * (1 + .10 * u.beat * u.drum);
    // A Drop sends a ripple down the road and through the hills.
    float ripple = exp(-pow((z - u.sinceDrop * 34) * .16, 2)) * exp(-u.sinceDrop * .9);
    hh += ripple * (.35 + 2.4 * lift);
    float3 w = float3(x, hh, z);
    float3 cam = float3(sin(u.beats * .05) * .6, 2.05, -1.2);
    float3 q = w - cam;
    q.yz = rot(.03) * q.yz;
    float f = 1.55;
    DV o;
    o.pos = float4(q.x * f / (u.w / u.h), q.y * f - q.z * .0, q.z * .999 - .05, q.z);
    o.pos.z = q.z * (200.0 / 199.9) - .1;
    o.g = float2(c.x, row);
    o.w = w;
    o.h = hh;
    o.ripple = ripple;
    return o;
}

fragment float4 driveFS(DV in [[stage_in]], constant U& u [[buffer(0)]]) {
    float2 fw = fwidth(in.g) + 1e-4, g = abs(fract(in.g + .5) - .5) / fw;
    float lx = exp(-g.x * g.x * .55), lz = exp(-g.y * g.y * .55);
    float row = floor(in.g.y + .5);
    bool barRow = inBar(u, row) < .5;
    float road = smoothstep(4.6, 3.9, abs(in.w.x));
    float t = saturate(in.h / 13);
    float3 c1 = mix(float3(.0, .75, 1), float3(1, .10, .72), saturate(t * 1.5 + .15)),
           c2 = mix(c1, float3(1, .72, .25), smoothstep(.55, 1.0, t));
    float near = exp(-in.w.z * .055);
    // Right in front of the camera a line covers a lot of the picture, so it is dimmed there.
    lz *= smoothstep(-1.0, 7.0, in.w.z);
    float3 fill = mix(float3(.010, .004, .030), float3(.055, .010, .085), t) +
                  road * float3(.55, .10, .22) * exp(-pow(in.w.x * .42, 2)) * .10 * (1 - near);
    float bw = barRow ? 2.0 : .9;
    float hot = exp(-pow((in.w.z - 5.0) * .40, 2)) * u.beat;
    float3 c = fill + c2 * (lx * (.42 + .55 * t) + lz * mix(.55, bw, road)) * (.8 + .6 * u.level) +
               road * lz * (barRow ? float3(1, .55, .9) : float3(.2, .9, 1)) * hot * 2.5;
    // Dark while the bass is away, bright when a lot goes on.
    c *= (.50 + .65 * u.energy) * (1 - .55 * u.build);
    c += (lx + lz) * in.ripple * float3(1, .75, .95) * 1.5;
    float fog = 1 - exp(-pow(in.w.z * .0125, 2.6));
    c = mix(c, float3(.42, .05, .34) * (.45 + .25 * u.level), fog);
    return float4(c, 1);
}

fragment float4 driveSky(
    V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    float as = u.w / u.h;
    float2 p = (in.uv * 2 - 1) * float2(as, -1);
    p.y -= .045;
    // Dusk, night, dawn: a new section is another hour.
    const float3 low[3] = {float3(.50, .06, .36), float3(.05, .15, .52), float3(.80, .27, .10)},
                 high[3] = {float3(.020, .008, .085), float3(.003, .010, .060), float3(.055, .030, .150)};
    int hour = int(u.section) % 3, last = (hour + 2) % 3;
    float turn = smoothstep(0, .07, u.secPhase);
    float3 c = mix(mix(low[last], low[hour], turn) * (.55 + .3 * u.level + .3 * u.energy),
        mix(high[last], high[hour], turn), smoothstep(-.05, .62, p.y));
    c = mix(c, float3(.004, .004, .025), smoothstep(.5, 1.1, p.y));
    // The sun sinks through a build and is back within a beat of the Drop.
    float2 s = p - float2(0, .33 - .60 * smoothstep(0, .9, u.build) +
                                 .10 * exp(-u.sinceDrop * 3) * sin(min(u.sinceDrop, 9.0) * 10));
    float R = .40 * (1 + .022 * u.beat * u.drum), d = length(s) - R;
    float yy = (s.y + R) / (2 * R);
    float cut =
        smoothstep(.0, .012, abs(fract(yy * 9 - u.beats * .125) - .5) - (.06 + .34 * saturate(.62 - yy)));
    cut = yy > .62
              ? 1
              : 1 - (1 - smoothstep(-.01, .01,
                             abs(fract(yy * 11 - u.beats * .25) - .5) - .5 * saturate((.64 - yy) * .95)));
    float3 sun = mix(float3(1, .05, .42), float3(1, .78, .20), smoothstep(.15, .95, yy));
    c = mix(c, sun * 1.75, smoothstep(.006, -.006, d) * saturate(cut));
    c += float3(1, .16, .42) * exp(-max(d, 0.0) * 6.5) * (.30 + .30 * u.beat * u.drum);
    float2 q = in.uv * float2(as, 1) * 130;
    int2 i = int2(floor(q));
    float r = h2(i);
    if (r > .986 && d > 0) {
        float2 f = fract(q) - .5;
        c += exp(-dot(f, f) * 30) * (r - .986) * 90 * smoothstep(.1, .6, p.y) *
             (.6 + .4 * sin(u.time * 3 + r * 900));
    }
    return float4(c, 1);
}
