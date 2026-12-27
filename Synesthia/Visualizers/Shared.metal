// The functions that don't belong to one visualizer: the fullscreen triangle that any
// of them can draw with, and the crossfade between two of them.

#include "Shared.h"

// The standard "fullscreen triangle" trick: one triangle big enough that the
// screen rectangle is entirely inside it (clipped at the edges). Cheaper and
// simpler than two triangles forming a quad, and the vertex positions are
// generated from the vertex index — no vertex buffer needed at all.
// uv comes out as 0...1 across the visible screen.
vertex FSQuadOut fullscreenVertex(uint vid [[vertex_id]]) {
    float2 pos[3] = { float2(-1.0, -1.0), float2(3.0, -1.0), float2(-1.0, 3.0) };
    FSQuadOut out;
    out.position = float4(pos[vid], 0.0, 1.0);
    out.uv = pos[vid] * 0.5 + 0.5;
    return out;
}

// ---------------------------------------------------------------- Crossfade
//
// From one visualizer to another. Both have drawn their picture into a texture
// (see Crossfade.swift), and one fullscreen triangle puts the canvas together.
//
// The new picture comes in behind a wide, soft wave that runs from the middle to
// the corners. The wave bends both pictures like a lens, red less than blue, and
// lights up what it passes. All the light in it is theirs, so between two dark
// pictures there is nothing to see. The old picture also grows as it goes, by up to
// a tenth. Behind the wave the new one is untouched, so the first frame and the
// last are exactly what the two visualizers draw on their own.
//
// The wave sets out fast and slows down, like one that a kick has launched. One that has
// to be over on a bar line does it the other way round, or the canvas would have changed
// long before the beat that it changes for.
//
// With Reduce Motion nothing moves, and the pictures dissolve in place.

// Mirrored by CrossfadeRenderer.Frame.
struct CrossfadeFrame {
    float2 reach;     // from the middle to the right and the top edge; a corner is at distance 1
    float progress;   // 0 → 1
    float isCalm;     // 1 with Reduce Motion
    float lands;      // 1 for a wave that is over on a bar line
    float padding;
};

constant float kCrossfadeWidth = 0.60;   // of the wave, in the same units as `reach`
constant float kCrossfadeLens = 0.055;   // how far it bends the picture at its crest

fragment half4 crossfadeFragment(FSQuadOut in [[stage_in]],
                                 constant CrossfadeFrame& frame [[buffer(0)]],
                                 texture2d<float> leaving [[texture(0)]],
                                 texture2d<float> arriving [[texture(1)]]) {
    constexpr sampler smp(filter::linear, address::clamp_to_edge);
    float t = frame.progress;
    float moving = 1.0 - frame.isCalm;
    float2 p = (in.uv * 2.0 - 1.0) * frame.reach;
    float r = length(p);

    // How much of the new picture there is here. A little noise keeps the front of the
    // wave from being a circle.
    float ragged = r + 0.16 * (vnoise(p * 3.0 + float2(7.0, 3.0 - 2.0 * t)) - 0.5) * smoothstep(0.0, 0.5, r);
    float sweep = mix(1.0 - pow(1.0 - t, 2.2), pow(t, 2.2), frame.lands);
    float front = mix(-kCrossfadeWidth - 0.08, 1.08, sweep);
    float arrived = mix(1.0 - smoothstep(front, front + kCrossfadeWidth, ragged),
                        smoothstep(0.0, 1.0, t), frame.isCalm);
    float crest = 4.0 * arrived * (1.0 - arrived) * moving;

    // Both pictures are carried along by the wave, the old one farther the longer
    // it lasts.
    float2 outward = p / max(r, 1e-3);
    float bend = kCrossfadeLens * crest * smoothstep(0.0, 0.12, r);
    float3 was, is;
    for (int c = 0; c < 3; c++) {
        float2 from = p - outward * bend * (0.88 + 0.12 * float(c));
        float2 old = from / (1.0 + 0.10 * t * t * moving) / frame.reach;
        float2 now = from / frame.reach;
        was[c] = leaving.sample(smp, float2(old.x, -old.y) * 0.5 + 0.5)[c];
        is[c] = arriving.sample(smp, float2(now.x, -now.y) * 0.5 + 0.5)[c];
    }

    // Highlights change over first: what is brighter in the new picture comes
    // through the old one early, and what is brighter in the old one lingers.
    // Mixed as light, because halfway between two encoded colors is a dip.
    float brighter = max3(is.r, is.g, is.b) - max3(was.r, was.g, was.b);
    float share = saturate(arrived + 0.9 * brighter * arrived * (1.0 - arrived) * 2.0);
    float3 light = mix(was * was, is * is, share) * (1.0 + 0.8 * crest * crest * (1.0 - t));
    float3 color = sqrt(light);

    // Two dark gradients on top of each other band where either alone doesn't.
    color += (hash21(in.position.xy) - 0.5) / 255.0 * 4.0 * t * (1.0 - t);
    return half4(half3(color), 1.0h);
}
