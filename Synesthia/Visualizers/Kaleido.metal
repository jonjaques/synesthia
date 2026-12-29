// Kaleido: a mandala out of video feedback. Every frame is the last one, a little larger and with new light.
//
// Three passes and the finish:
//
//  1. kaleidoStepFragment: the picture one frame later. It takes the last one a little farther out and adds
//     what six figures leave in it. They are wavy lines around the middle that stay where they are, and the
//     picture goes past them.
//  2. Its mipmaps, a blit.
//  3. kaleidoShowFragment: folds it into a circle and gives it colors, a heart and the light on the spokes.
//  4. HDRFinish: glow, film curve, canvas.
//
// The picture isn't kept the way it looks. Its columns are the angle within half a fold and its rows the
// logarithm of the distance from the middle. To grow is to move along the rows there, and to turn is nothing
// at all, because only the last pass has to know. On the canvas both would mean another blur with every
// frame, and after a second nothing sharp would be left. It also has the same size whatever the canvas has.
//
// Its four channels are four lights and not three colors: the bass, the middle, the treble and what is around
// the heart. So another Palette is there at once, in what is old as well.
//
// KaleidoScope.swift says where the figures are and how far the picture grows, and KaleidoColors.swift which
// colors there are.

#include "Shared.h"

// Mirrored by KaleidoScope.Figure and KaleidoScope.Frame, which say what is in them.
struct KaleidoFigure {
    float radius, swing, waves, phase, ripple, ripples, line, fill;
};
static_assert(sizeof(KaleidoFigure) == 32, "KaleidoFigure must stay like KaleidoScope.Figure");

struct KaleidoFrame {
    float growth, way, stepBefore, stepNow, fade, farFade, ticks, leap, dissolve, isFresh;
    float bendA, bendB;
    float folds, foldsBefore, front, frontLight, blend, turn;
    float heart, spokes, shot, shotLight;
    float petalEnd;
};
static_assert(sizeof(KaleidoFrame) == 92, "KaleidoFrame must stay like KaleidoScope.Frame");

constant float kKaleidoFrom = 0.02;     // how far from the middle the first row is, in half heights
constant float kKaleidoSpan = 5.3471;   // the logarithm of how much farther the last one is, which is at 4.2
constant float kKaleidoLast = 0.9998;   // the middle of that row
constant float kKaleidoMost = 4.1;      // how far away the corners may be
// The bass, the middle, the treble, the corners, the edge of the canvas, and around the heart.
constant int kKaleidoFigures = 6;
constant int kKaleidoChannel[kKaleidoFigures] = { 0, 1, 2, 1, 1, 3 };
constant float kKaleidoWidth[kKaleidoFigures] = { 0.0045, 0.0065, 0.011, 0.004, 0.004, 0.018 };

// ---- The picture one frame later

// Catmull-Rom with five bilinear reads instead of sixteen, after Jorge Jimenez, "Filmic SMAA" (2016). With
// linear ones a line is gone after a second.
static float4 kaleidoCubic(texture2d<float> t, float2 uv) {
    constexpr sampler smp(filter::linear, s_address::mirrored_repeat, t_address::clamp_to_edge);
    float2 s = float2(t.get_width(), t.get_height()), p = uv * s - 0.5, i = floor(p) + 0.5, f = fract(p);
    float2 w0 = f * (-0.5 + f * (1.0 - 0.5 * f)), w1 = 1.0 + f * f * (-2.5 + 1.5 * f);
    float2 w2 = f * (0.5 + f * (2.0 - 1.5 * f)), w3 = f * f * (-0.5 + 0.5 * f), w12 = w1 + w2;
    float2 a = (i - 1.0) / s, b = (i + w2 / w12) / s, c = (i + 2.0) / s;
    float4 r = t.sample(smp, float2(b.x, a.y)) * w12.x * w0.y + t.sample(smp, float2(a.x, b.y)) * w0.x * w12.y
             + t.sample(smp, b) * w12.x * w12.y + t.sample(smp, float2(c.x, b.y)) * w3.x * w12.y
             + t.sample(smp, float2(b.x, c.y)) * w12.x * w3.y;
    return r / (w12.x * w0.y + w0.x * w12.y + w12.x * w12.y + w3.x * w12.y + w12.x * w3.y);
}

// How far a place is from a figure, more than 0 outside of it. `x` is the way through half a fold and `share`
// how much of the circle that is.
static float kaleidoAway(KaleidoFigure f, float x, float y, float share) {
    float bend = M_PI_F * f.waves * x + f.phase, fine = M_PI_F * f.ripples * x - f.phase;
    float up, upFine, along = sincos(bend, up), alongFine = sincos(fine, upFine);
    float line = f.radius + f.swing * (up + f.ripple * upFine);
    float slope = f.swing * M_PI_F / share * (f.waves * along + f.ripple * f.ripples * alongFine);
    return (y - line) / sqrt(1.0 + slope * slope);
}

// What is at a place after the picture has grown by `growth` and the figures have left their light in it.
// `steps` are the ring of petals a frame ago and now.
static float4 kaleidoGrown(constant KaleidoFrame& f, float2 uv, float growth, float way,
                           float2 steps, float ticks, constant KaleidoFigure* now,
                           constant KaleidoFigure* then, texture2d<float> before) {
    float share = M_PI_F / f.folds;
    float y = log(kKaleidoFrom) + uv.y * kKaleidoSpan;
    float2 from = float2(uv.x * share, y - growth);
    // It bends on the way, but nothing goes across a mirror. What does so comes out as boxes along it.
    from += way * float2(0.07 * sin(M_PI_F * uv.x) * sin(y * 5.0 - f.bendA),
                         0.027 * sin(uv.x * 6.2832 + y * 3.0 + f.bendB));
    float2 at = float2(from.x / share, (from.y - log(kKaleidoFrom)) / kKaleidoSpan);
    at.x = 1.0 - abs(1.0 - abs(at.x));
    // What falls in over the edge of the picture goes on like its last row and gets dark on the way, or there
    // would be a cut through every line that is there.
    bool isInside = f.isFresh < 0.5 && at.y > 0.0, isBeyond = at.y >= 1.0;
    float4 c = 0.0, beyond = 0.0;
    if (isInside) c = max(kaleidoCubic(before, float2(at.x, min(at.y, kKaleidoLast))), 0.0) * f.fade;
    c *= isBeyond ? exp(4.0 * growth) : mix(1.0, f.farFade, smoothstep(log(1.6), log(2.4), y));
    // Which part of the way it is until the next ring begins.
    float next = steps.y > 1.0 ? (1.0 - steps.x) / (steps.y - steps.x) : 1.0;
    for (int i = 0; i < kKaleidoFigures; i++) {
        if (now[i].line + now[i].fill <= 0.0) continue;
        // How far this place is from the line now, and how far what is here was from it a frame ago. With
        // both of them each line is drawn along the whole way that the picture has moved, so there are no
        // gaps in it however far that was, and it is the same at any frame rate.
        float width = kKaleidoWidth[i];
        float d = kaleidoAway(now[i], uv.x, y, share);
        if (isBeyond) {
            // If it is on the inner side of the figure already, it has gone across out there.
            beyond[kKaleidoChannel[i]] += (0.5 - atan(d / width) / M_PI_F) * 0.4 * now[i].fill;
            continue;
        }
        float e = kaleidoAway(then[i], at.x, from.y, share);
        bool isStill = abs(d - e) < 1e-3 * width;
        float path = isStill ? 1e-3 * width : d - e;
        float a = atan(d / width), b = atan(e / width);
        // How long it was at the line. Where it hasn't moved, the difference of two angles says nothing.
        float swept = isStill ? 1.0 / (1.0 + d * d / (width * width)) : (a - b) * width / path;
        // How much of it went across, and on which part of the step. That is what a petal is: bright where a
        // beat began and darker toward its end. It counts in one direction only, or a line that swings would
        // fill everything twice. What crosses before the next ring begins and what crosses after it are two
        // amounts. With one level for both of them there was a black hairline around every petal.
        float when = saturate(-e / path), forward = growth < 0.0 ? -1.0 : 1.0;
        float part = mix(steps.x, steps.y, min(when, next));
        float2 crossed = float2((next < 1.0 ? atan((e + path * next) / width) : a) - b, 0.0);
        float2 petal = float2(part, 0.0);
        if (next < 1.0) {
            crossed.y = a - b - crossed.x;
            petal.y = mix(steps.x, steps.y, max(when, next)) - 1.0;
        }
        petal = growth < 0.0 ? 1.0 - petal : petal;
        float filled = dot(max(crossed * forward, 0.0), mix(1.0, f.petalEnd, petal)) / M_PI_F;
        c[kKaleidoChannel[i]] += swept * now[i].line * ticks + filled * now[i].fill;
    }
    return max(c, beyond);
}

fragment float4 kaleidoStepFragment(FSQuadOut in [[stage_in]],
                                    constant KaleidoFrame& f [[buffer(3)]],
                                    constant KaleidoFigure* figures [[buffer(4)]],
                                    constant KaleidoFigure* figuresBefore [[buffer(5)]],
                                    texture2d<float> before [[texture(0)]]) {
    float2 uv = float2(in.uv.x, 1.0 - in.uv.y);
    float4 c = kaleidoGrown(f, uv, f.growth, f.way, float2(f.stepBefore, f.stepNow), f.ticks, figures,
                            figuresBefore, before);
    if (f.dissolve <= 0.0) return c;
    // With Reduce Motion nothing grows. The picture dissolves into the one that a whole step would make of
    // it.
    return mix(c, kaleidoGrown(f, uv, f.leap, 1.0, float2(0.0, 1.0), 0.0, figures, figures, before),
               f.dissolve);
}

// ---- What is on the canvas

// The light at a place of the unfolded circle, folded `folds` times. `colors` are those of KaleidoColors: the
// bass, the middle, the middle that has come far, the treble and the heart, each once as it is and once for
// where there is little of it.
static float3 kaleidoLight(texture2d<float> picture, constant float4* colors, float folds, float r,
                           float angle, float pixel) {
    constexpr sampler smp(filter::linear, mip_filter::linear, max_anisotropy(4), s_address::mirrored_repeat,
                          t_address::clamp_to_edge);
    float2 at = float2(angle * folds / M_PI_F, log(r / kKaleidoFrom) / kKaleidoSpan);
    // Only with eight folds are rows and columns equally far apart. One level for both leaves teeth on the
    // edges of the petals with four, and makes them soft with sixteen.
    float4 v = picture.sample(smp, at, gradient2d(float2(pixel * folds / (M_PI_F * r), 0.0),
                                                  float2(0.0, pixel / (kKaleidoSpan * r))));
    // What has come far is old and has faded, but a wide window has corners that are far away. The figure out
    // there is new and has less light to begin with, see `around` in KaleidoScope.swift.
    v *= pow(max(r / 1.2, 1.0), 0.4) * pow(max(r / 1.9, 1.0), 0.35);
    v = v * v;
    // Where there is little of a light it has another color, a darker and a cooler one, see `dim` in
    // KaleidoColors.swift.
    float4 lit = smoothstep(0.08, 0.7, v);
    float far = smoothstep(0.8, 1.4, r);
    float3 bass = mix(colors[1].rgb, colors[0].rgb, lit.x);
    float3 middle = mix(mix(colors[3].rgb, colors[2].rgb, lit.y),
                        mix(colors[5].rgb, colors[4].rgb, lit.y), far);
    middle -= 2.8 * far * (1.0 - far) * min3(middle.r, middle.g, middle.b);
    float3 treble = mix(colors[7].rgb, colors[6].rgb, lit.z);
    float3 heart = mix(colors[9].rgb, colors[8].rgb, lit.w);
    // Where two of them are on top of each other, it is mostly the color of the stronger one. The sum of gold
    // and blue is gray. With a much higher power the border between two dim ones is as hard as torn paper.
    float4 share = v * v * v + 1e-9;
    share /= share.x + share.y + share.z + share.w;
    return (bass * share.x + middle * share.y + treble * share.z + heart * share.w) * (v.x + v.y + v.z + v.w);
}

// The same with everything else that has folds and colors: what runs along the spokes, and the heart.
static float3 kaleidoLook(texture2d<float> picture, constant KaleidoFrame& f, constant float4* colors,
                          float folds, float r, float angle, float pixel) {
    float3 light = kaleidoLight(picture, colors, folds, r, angle, pixel), heart = colors[8].rgb;

    // The light of a beat runs out along the mirrors, ahead on every other one, and lights up the petals that
    // it passes.
    float at = angle * folds / M_PI_F, mirror = round(at), beside = abs(at - mirror) * M_PI_F / folds;
    float behind = f.shot - 0.35 * abs(fmod(mirror, 2.0)) - log(r);
    float trail = smoothstep(-0.03, 0.03, behind) * exp(-5.0 * behind);
    light *= 1.0 + 1.5 * f.shotLight * f.spokes * trail * exp(-beside * beside / 0.006);
    // Both of them get narrower toward the middle. Below a pixel they would be dashes there and not lines, so
    // they get dimmer instead.
    float2 width = float2(0.0063, 0.0045) * r, wide = max(width, 0.8 * pixel), away = beside * r / wide;
    float2 streak = exp(-away * away) * width / wide;
    light += (heart + 0.25) * f.shotLight * f.spokes * smoothstep(0.08, 0.2, r)
           * (0.9 * streak.x * exp(-behind * behind / 0.004) + 0.5 * streak.y * trail * trail);
    // Above 1 the Option draws the mirrors as well.
    if (f.spokes > 1.0) {
        float ray = beside * r / max(0.0016 + 0.0012 * r, 0.7 * pixel);
        light += (heart + 0.25) * 0.5 * (f.spokes - 1.0) * smoothstep(2.2, 0.3, r) * smoothstep(0.03, 0.12, r)
               * exp(-ray * ray);
    }

    float star = r * (1.0 - 0.3 * cos(angle * folds));
    return light + (colors[0].rgb + 0.35) * (0.5 + 1.6 * f.heart) * exp(-star * star / 0.0006);
}

fragment float4 kaleidoShowFragment(FSQuadOut in [[stage_in]],
                                    constant VizUniforms& u [[buffer(0)]],
                                    constant KaleidoFrame& f [[buffer(3)]],
                                    constant float4* colors [[buffer(4)]],
                                    constant float4* colorsBefore [[buffer(5)]],
                                    texture2d<float> picture [[texture(0)]]) {
    // A window more than four times as wide as it is high shows all of it smaller, because the picture ends
    // there.
    float aspect = u.resolution.x / u.resolution.y;
    float scale = min(kKaleidoMost / length(float2(aspect, 1.0)), 1.0), pixel = 2.0 * scale / u.resolution.y;
    float2 p = (in.uv * 2.0 - 1.0) * float2(aspect, 1.0) * scale;
    float r = max(length(p), 0.5 * pixel), angle = atan2(p.y, p.x) - f.turn;
    if (f.blend < 1.0) {
        // With Reduce Motion one picture turns into the other. The average of the two is gray halfway there,
        // because their colors are far apart. So each place has the one that is brighter there, and first the
        // new one comes up and then the old one goes.
        float3 old = kaleidoLook(picture, f, colorsBefore, f.foldsBefore, r, angle, pixel);
        float3 now = kaleidoLook(picture, f, colors, f.folds, r, angle, pixel);
        old *= 1.0 - smoothstep(0.25, 0.9, f.blend);
        now *= smoothstep(0.0, 0.6, f.blend);
        const float3 luma = float3(0.2126, 0.7152, 0.0722);
        float2 light = float2(dot(old, luma), dot(now, luma)); light = light * light + 1e-9;
        return float4(mix(old, now, light.y / (light.x + light.y)), 1.0);
    }
    // The folds and colors of a new Section spread from the middle, behind an edge that is folded itself.
    float edge = f.front * (1.0 + 0.09 * cos(angle * f.folds) - 0.03 * cos(angle * f.folds * 3.0));
    float soft = max(fwidth(edge - r), 0.5 * pixel), isNew = smoothstep(-soft, soft, edge - r);
    float3 light = 0.0;
    if (isNew > 0.0) { light = isNew * kaleidoLook(picture, f, colors, f.folds, r, angle, pixel); }
    if (isNew < 1.0) {
        light += (1.0 - isNew) * kaleidoLook(picture, f, colorsBefore, f.foldsBefore, r, angle, pixel);
    }
    // The light on the edge
    if (f.frontLight > 0.0) {
        float ring = exp(-abs(r - edge) / (0.004 + 0.008 * r));
        float echo = exp(-abs(r - 0.93 * edge) / (0.004 + 0.004 * r));
        light += (colors[8].rgb * 1.4 + 0.15) * f.frontLight * (ring + 0.5 * echo);
    }
    return float4(light, 1.0);
}
