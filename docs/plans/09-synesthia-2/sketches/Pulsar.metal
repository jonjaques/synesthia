// Pulsar: the last eighteen beats as ridgelines. The lines stand still, the music moves through them

fragment float4 pulsarFS(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]],
    texture2d<float> hist [[texture(0)]]) {
    float as = u.w / u.h;
    float2 p = (in.uv * 2 - 1) * float2(as, -1);
    float3 c = 0;
    const int N = 74;
    float sc = u.beats * 4;
    float px = 2 / u.h;
    for (int i = 0; i < N; i++) {
        float a = float(i);
        float k = a / N;
        float per = 1 / (1 + k * 1.25);
        // The camera goes down to the lines through a build.
        float y0 = -.98 + 2.0 * (1 - per) * 1.62 * (1 - .75 * u.build);
        float x = p.x / (per * 1.42);
        if (abs(x) > 1.0)
            continue;
        float now = sc - i, row = floor(now), mixed = smoothstep(0, 1, fract(now));
        float ax = abs(x);
        float t = ax * 1.28;
        float env = pow(saturate(1 - pow(ax / .80, 2.4)), 1.5);
        float s = hist.sample(wrp, float2((clamp(t, 0.0, 1.0) * 60 + .5) / 64, (now * 4 + .5) / 512)).x;
        float n = mix(vn(float2(x * 34 + row * 7.1, row)), vn(float2(x * 34 + (row + 1) * 7.1, row + 1)), mixed);
        float n2 = mix(vn(float2(x * 95, row * 3.3)), vn(float2(x * 95, (row + 1) * 3.3)), mixed);
        float h = env * (pow(s, 1.9) * (.55 + .75 * n) * .66 + .045 * n2 * s) *
                      (1 + .22 * exp(-a * .35) * u.beat * u.drum) +
                  .010 * n;
        float y = y0 + h * per * 1.05;
        float d = p.y - y;
        float slope = 1;
        float w = px * (1.35 * per + .45) * slope;
        float edge = smoothstep(1, 0, saturate(1 - pow(ax, 8.0)) < .02 ? 1.0 : 0.0);
        (void)edge;
        if (d < w * 1.4) {
            float line = smoothstep(w * 1.4, w * .3, abs(d)) * smoothstep(1.0, .90, ax);
            float3 hue = mix(
                float3(.86, .92, 1.0), neon(.06 + .30 * h + u.beats * .004), smoothstep(.10, .55, h) * .85);
            // Light runs back through the lines on every beat.
            float wave = exp(-pow((a - u.sinceBeat * 150) * .035, 2)) * u.beat;
            c = hue * line * (.50 + 1.25 * smoothstep(.02, .5, h) + 1.0 * exp(-a * .9)) * (1 - .55 * k);
            c *= (.55 + .45 * u.energy) * (1 - .6 * u.build) + 1.1 * wave + .8 * u.drop;
            if (d < -w * .3 || line > .5)
                return float4(c * 1.15 + float3(.003, .004, .008), 1);
        }
    }
    return float4(c + float3(.003, .004, .008), 1);
}
