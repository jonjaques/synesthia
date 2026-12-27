// Event Horizon: light bent around a black hole, beats sent out through the disk

static float3 sky(float3 d, constant U& u) {
    float3 c = 0;
    for (int k = 0; k < 2; k++) {
        float3 q = d * (k == 0 ? 95 : 210);
        int3 i = int3(floor(q));
        float r = h3(i);
        if (r > .985) {
            float3 f = fract(q) - .5;
            float s = exp(-dot(f, f) * 26);
            c += s * (r - .985) * 160 * mix(float3(.6, .75, 1), float3(1, .8, .6), h3(i + 7));
        }
    }
    float m = fbm3(d * 2.1 + 3);
    float b = exp(-pow(dot(d, normalize(float3(.2, .9, .3))) * 2.6, 2));
    c += (float3(.055, .02, .11) * pow(m, 4) * 3 + float3(.01, .03, .07) * pow(m, 5) * 5) * (.15 + b * 1.6);
    return c;
}

static float3 heat(float t) {
    return float3(1, .0, .0) * smoothstep(0, .35, t) + float3(0, .42, .02) * smoothstep(.12, .65, t) +
           float3(0, .22, .08) * smoothstep(.45, 1.1, t) + float3(0, .05, .75) * smoothstep(.65, 1.7, t);
}

fragment float4 holeFS(V in [[stage_in]], constant U& u [[buffer(0)]], constant float* bands [[buffer(1)]]) {
    float2 q = (in.uv * 2 - 1) * float2(u.w / u.h, -1);
    float az = u.beats * .035 + .6, el = .13 + .05 * sin(u.beats * .05);
    float dist = 16.0 - 2.6 * u.drop + 5.0 * u.build;
    float3 ro = dist * float3(cos(az) * cos(el), sin(el), sin(az) * cos(el));
    float3 f = normalize(-ro), r = normalize(cross(f, float3(.12, 1, 0))), up = cross(r, f);
    q = rot(-.10) * q;
    float3 d = normalize(f * 2.1 + r * q.x + up * q.y), p = ro;
    float3 col = 0;
    float tr = 1;
    float3 L = cross(p, d);
    float hh = dot(L, L);
    float jit = h2(int2(in.pos.xy));
    p += d * jit * .15;
    bool gone = false;
    for (int i = 0; i < 150; i++) {
        float r2 = dot(p, p), R = sqrt(r2);
        if (R < 1.0) {
            gone = true;
            break;
        }
        if (R > 24 && dot(p, d) > 0)
            break;
        float st = clamp((R - .9) * .16, .03, 1.1);
        if (abs(p.y) < .5 && R < 14)
            st = min(st, .03 + abs(p.y) * .55 + .05 * R * .5);
        d += -1.5 * hh * p / (r2 * r2 * R) * st;
        float3 n = p + d * st;
        if (p.y * n.y < 0) {
            float3 h = mix(p, n, p.y / (p.y - n.y));
            float rr = length(h);
            if (rr > 2.55 && rr < 11.5) {
                float a = atan2(h.z, h.x), om = 2.6 * pow(rr, -1.5);
                float tw = a - om * u.beats * 1.7;
                float2 pc = float2(cos(tw), sin(tw));
                float tx = fbm3(float3(pc * rr * 1.25, rr * 2.6), 4),
                      fine = fbm3(float3(pc * rr * .8, rr * 11), 3);
                float edge = smoothstep(2.55, 3.1, rr) * smoothstep(11.5, 6.0, rr);
                float T = pow(3.0 / rr, .8);
                float bd = band(bands, (rr - 2.6) / 9 * .75);
                float ring = 0;
                for (int k = 0; k < 4; k++) {
                    float age = u.sinceBeat + k * 60 / u.bpm;
                    float c = 2.6 + age * 5.2;
                    ring += exp(-pow((rr - c) * 2.6, 2)) * exp(-age * 1.1);
                }
                // The disk goes dim before a Drop, so that the wave has something to come out of.
                ring *= u.strength;
                ring += 2.2 * exp(-pow((rr - 2.6 - u.sinceDrop * 3.4) * .9, 2)) * exp(-u.sinceDrop * .5);
                float dens = edge * (.02 + 2.6 * pow(tx, 3.0) + 1.3 * pow(fine, 3.0)) * (.45 + .9 * bd);
                float3 vel = normalize(float3(-h.z, 0, h.x)) * sqrt(.5 / (rr - 1));
                float b2 = dot(vel, vel);
                float dop = sqrt(1 - b2) / (1 + dot(vel, normalize(d)));
                dop *= sqrt(1 - 1 / rr);
                float3 e = heat(T * dop * .98 + ring * .16) * pow(dop, 3.4) *
                           (dens * 1.45 + ring * 1.7 * (.35 + u.drum) * (.2 + tx));
                float al = saturate(dens * .95 + ring * .25);
                col += tr * e * (.45 + .70 * u.energy) * (1 - .8 * u.build) * (1 + 1.1 * u.drop);
                tr *= 1 - al * .85;
            }
        }
        p = n;
        if (tr < .02)
            break;
    }
    if (!gone && tr > .02)
        col += tr * sky(normalize(d), u);
    return float4(col, 1);
}
