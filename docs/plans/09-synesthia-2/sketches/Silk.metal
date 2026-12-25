// Silk: a strange attractor drawn with millions of points

kernel void silkGo(
    constant U& u [[buffer(0)]], device atomic_uint* o [[buffer(2)]], uint id [[thread_position_in_grid]]) {
    const float4 set[6] = {float4(-1.4, 1.6, 1.0, .7), float4(1.7, 1.7, .6, 1.2),
        float4(-1.7, 1.3, -.1, -1.21), float4(1.5, -1.8, 1.6, .9), float4(-1.8, -2.0, -.5, -.9),
        float4(1.6, -.6, -1.2, 1.6)};
    // The middle of each figure, and half its height
    const float4 box[6] = {float4(.30, .06, -.06, 1.34), float4(.12, -.04, .09, 2.14),
        float4(-.03, -.24, .13, 1.95), float4(-.04, -.01, .09, 1.85), float4(-.14, .10, -.04, 1.79),
        float4(.02, .98, .42, 1.32)};
    float q = (u.bar + u.barPhase) / 4;
    int k = int(q) + 3 * int(u.section);  // a Drop begins a section and jumps to another figure
    bool nx = rnd(id * 13u + 5u) < smoothstep(.60, 1.0, fract(q));
    int figure = (k + (nx ? 1 : 0)) % 6;
    float4 c = set[figure];
    // Drawn together through a build, and let go at the Drop
    float size = (1 - .55 * u.build) * (1 + .22 * exp(-u.sinceDrop * 5)) * 1.55 / box[figure].w;
    c += .045 * sin(u.beats * TAU / float4(8, 12, 16, 10)) +
         float4(.05, -.04, .06, .05) * u.beat * u.drum * (.4 + .6 * u.energy);
    uint s = id * 2u + uint(u.frame) * 7919u;
    float2 p = float2(rnd(s), rnd(s + 1u)) * 2 - 1;
    uint W = uint(u.w), H = uint(u.h);
    float ca = cos(u.beats * .045), sa = sin(u.beats * .045);
    float z = 0;
    for (int i = 0; i < 28; i++) {
        float2 n = float2(sin(c.x * p.y) + c.z * cos(c.x * p.x), sin(c.y * p.x) + c.w * cos(c.y * p.y));
        float sp = length(n - p);
        z = mix(z, sin(p.x * 1.4) * cos(n.y * 1.1), .8);
        float2 pr = p;
        p = n;
        if (i < 8)
            continue;
        float3 w = (float3(p.x, p.y, z * 1.1) - box[figure].xyz) * size;
        w.xz = float2x2(ca, sa, -sa, ca) * w.xz;
        float f = 1 / (3.6 + w.z * .55);
        float2 x = float2(w.x, w.y) * f * 1.95;
        uint2 px = uint2((x.x * u.h / u.w * .5 + .5) * u.w, (x.y * .5 + .5) * u.h);
        if (px.x >= W || px.y >= H)
            continue;
        float3 col = neon(.62 + sp * .13 + atan2(pr.y, pr.x) * .06 + u.beats * .008);
        uint b = (px.y * W + px.x) * 3;
        for (uint j = 0; j < 3; j++)
            atomic_fetch_add_explicit(&o[b + j], uint(col[j] * 255), memory_order_relaxed);
    }
}

fragment float4 silkAcc(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> prev [[texture(0)]], device uint* o [[buffer(2)]]) {
    uint2 p = uint2(in.pos.xy);
    uint b = (p.y * uint(u.w) + p.x) * 3;
    float3 c = float3(o[b], o[b + 1], o[b + 2]) / 255;
    o[b] = 0;
    o[b + 1] = 0;
    o[b + 2] = 0;
    return float4(mix(prev.sample(lin, in.uv).rgb, c, .16), 1);
}

fragment float4 silkShow(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> t [[texture(0)]]) {
    float3 c = t.sample(lin, in.uv).rgb * (u.w * u.h / 2073600.0);
    float l = dot(c, float3(.33)) + 1e-5;
    float m = log(1 + l * 1.5) * .36;
    float3 col = c / l * m;
    col = mix(col, float3(m), smoothstep(1.1, 2.4, m) * .55);
    col *= (.62 + .45 * u.energy + .7 * u.drop) * (1.0 + .45 * u.beat);
    return float4(col * col * 1.35 + float3(.004, .005, .012), 1);
}
