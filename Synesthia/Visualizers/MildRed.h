// For visualizers in which much of the picture comes and goes in any color, so also in red.
//
// Red flashes sooner than anything else. A pure one does it at a sixteenth of the brightest
// there is, where white takes a tenth, and red has only a fifth of white's brightness. So
// crags, waves and rings that nobody minds in green did flash in red. Taking the light or
// the contrast away until they don't leaves an eighth of them, and nothing to look at.
//
// But only a pure red does that, which for WCAG is one with 80% of its light in the red. So
// here is a red that stays just below. An average of such colors is below as well, and so
// this holds for any Palette, any cover and any slider, and nobody has to measure them all.

#pragma once

#include <metal_stdlib>
using namespace metal;

// `color` as it goes to the display, with the purity taken out if it is a pure red, and
// unchanged if it isn't. `light` is the same color before the tone curve, where a channel
// may still be below zero: it says which way this red leans. One that leans toward yellow
// gets green and turns orange, and one that leans toward blue turns pink.
//
// With a `strictness` below 1 more of the purity stays, and then none of the above is
// certain any more and has to be measured. At any strictness a color that has been through
// this stays as it is the next time.
static inline half3 mildRed(half3 color, half3 light, half strictness = 1.0h) {
    // The square is close enough to what a display makes of a number.
    half missing = 0.31h * strictness * color.r * color.r - dot(color.gb, color.gb);
    if (missing <= 0.0h) { return color; }
    half lean = (light.g - light.b) / max(light.r, 1e-3h);
    half2 way = normalize(mix(half2(0.15h, 1.0h), half2(1.0h, 0.15h), smoothstep(-0.35h, 0.15h, lean)));
    half there = dot(color.gb, way);
    return color + half3(0.0h, way * (sqrt(there * there + missing) - there));
}

// For `light`, a red that leans to neither side. It gets as much of both, so it stays a red
// and is only grayer. That is right for haze and for brick. A lamp looks dirty with it.
constant half3 kMildGray = half3(1.0h, 0.0h, 0.1h);
