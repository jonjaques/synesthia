// Kaleido: video feedback folded into a mandala

// The tip of the wedge that is folded. What isn't drawn to the right of it is never seen.
static float2 kalEye(constant U& u) {
    float at = leaps(u);
    return float2(.34 + .16 * sin(at * .07), .16 * cos(at * .09));
}

// A line at distance `d`, drawn along the whole way `s` that the picture moves in this frame. Drawn in one
// place, it would leave a comb of fine lines behind that flickers, and at 30 fps its gaps would be twice
// as wide.
static float swept(float d, float s, float width) {
    s = abs(s) < 1e-4 ? 1e-4 : s;
    return (atan(d / width) - atan((d - s) / width)) * width / s;
}

fragment float4 kalStep(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> prev [[texture(0)]], texture2d<float> wv [[texture(1)]]) {
    float as = u.w / u.h;
    float2 p = (in.uv * 2 - 1) * float2(as, 1);
    float r = length(p), a = atan2(p.y, p.x);
    float dirn = fmod(u.bar, 4.0) < 2 ? 1 : -1;
    // The mandala grows and turns in steps, one on every beat, and nearly stands between two of them.
    float go = .15 + 2.6 * u.beat;
    float2 q = p * (1 - .009 * go * (1 - .8 * u.build) + .004 * go * sin(r * 5 - u.beats * .8));
    q = rot(go * (dirn * (.006 + .012 * u.mid) + .006 * sin(r * 6 + u.beats * .4))) * q;
    q += .0035 * go * float2(sin(p.y * 7 + u.beats * .7), cos(p.x * 6 - u.beats * .6));
    float2 moved = p - q;
    float3 c = max(cubic(prev, (q / float2(as, 1)) * .5 + .5).rgb, 0);
    {
        float l0 = dot(c, float3(.333));
        const float ha = .035, hc = cos(ha), hs = sin(ha);
        float3 k3 = float3(.57735);
        c = c * hc + cross(k3, c) * hs + k3 * dot(k3, c) * (1 - hc);
        c = max(mix(float3(l0), c, 1.0045), 0);
    }
    float av = 0;
    for (int y = 0; y < 4; y++)
        for (int x = 0; x < 4; x++)
            av += dot(prev.sample(lin, (float2(x, y) + .5) / 4).rgb, float3(.0208));
    // The alpha channel carries the average brightness, smoothed over half a second. Used as it
    // comes, it jumps about, and so would the whole picture.
    float held = prev.sample(lin, float2(.5)).a;
    held += (av - held) * .03;
    // Calm parts draw little, so there it has to last longer.
    float calm = 1 - smoothstep(.25, .75, u.energy);
    c = max(c * mix(.968, .990, calm) * min(1.0, .945 + .0055 / (held + .02)) - mix(.0035, .0006, calm), 0);
    float s = wv.sample(wrp, float2(fract(a / TAU + .5) * .5 + .02, .25)).x;
    float R = .30 + .10 * sin(u.beats * TAU / 16) + s * .12;
    float3 col = 0;
    for (int m = 0; m < 5; m++) {
        float way = .26 + .30 * sin(u.beats * (.09 + .03 * m) + m * 1.3);
        float2 mc = kalEye(u) + (.06 + .17 * m) * float2(cos(way), sin(way));
        float mr = length(p - mc);
        float bm = band(bands, .06 + m * .17);
        float line = swept(mr - (.075 + .07 * bm), dot(moved, (p - mc) / mr), .0047);
        col += neon(m * .19 + u.beats * .025) * line * (.16 + .25 * bm);
    }
    col += neon(a / TAU * 2 + u.beats * .03) * swept(r - R, dot(moved, p / r), .0055) * (.11 + .37 * u.level);
    int k = int(floor((a / TAU + .5) * 24));
    float ba = band(bands, float(k % 12) / 12);
    float ca = ((k + .5) / 24 - .5) * TAU;
    float2 dp = p - (.52 + .34 * ba) * float2(cos(ca), sin(ca));
    dp -= moved * saturate(dot(dp, moved) / max(dot(moved, moved), 1e-8));
    col += neon(k / 24.0 + .5 + u.beats * .02) * exp(-dot(dp, dp) * 9000) * (ba * ba * .85)
        / (1 + 53 * length(moved));
    float spoke = (fract((a * 3 + u.beats * .25) / (TAU / 2) + .5) - .5) * TAU / 2;
    float turned = 3 * (p.x * moved.y - p.y * moved.x) / (r * r);
    float sp = swept(spoke, turned, .03) * smoothstep(.9, .1, r) * smoothstep(.03, .12, r);
    col += neon(.15 + u.bar * .13) * sp * u.beat * .12 * (.3 + .7 * u.drum);
    return float4(c + col * (.22 + 1.9 * u.beat), held);
}

fragment float4 kalShow(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> t [[texture(0)]]) {
    float as = u.w / u.h;
    float2 p = (in.uv * 2 - 1) * float2(as, 1);
    float r = length(p), a = atan2(p.y, p.x) + leaps(u) * .02;
    const float ns[4] = {6, 8, 5, 10};
    float n = ns[int(u.section) & 3];
    float seg = TAU / n;
    a = abs(fmod(a + TAU * 4, seg) - seg * .5);
    float zoom = .62 + .08 * sin(leaps(u) * .13);
    float2 off = kalEye(u);
    float3 c;
    for (int i = 0; i < 3; i++) {
        float2 q = r * (zoom + (i - 1) * .010) * float2(cos(a), sin(a)) + off;
        c[i] = t.sample(mir, (q / float2(as, 1)) * .5 + .5)[i];
    }
    float av = t.sample(lin, float2(.5)).a;
    c = pow(max(c, 0) * clamp(.085 / (av + .010), .30, 6.5), float3(1.7)) * 1.5;
    c *= (.62 + .28 * u.energy) * (1 + .55 * u.beat);
    // Squeeze what is too bright by its strongest channel, so that it keeps its color.
    c /= 1 + .55 * max3(c.r, c.g, c.b);
    // Never a fully saturated red: that has a flash limit of its own (see Flash.swift).
    c = mix(float3(dot(c, float3(.333))), c, .86);
    return float4(c, 1);
}
