// The room of Holidays: where the camera is and where everything stands, for the shaders that paint it
// (HearthRoom.metal) and for those that burn in it (Holidays.metal).
//
// Everything is in meters. The front of the fireplace is the plane z = 0, y goes up from the floor, and z
// comes toward the camera.

#pragma once

#include "Shared.h"

// The rectangle of the plane z = 0 that the canvas shows. The camera looks straight ahead and the picture is
// shifted instead, as with the lens of somebody who photographs houses, so whatever stands upright stays
// upright.
struct HearthView {
    float2 corner;
    float2 size;
};

constant float3 kHearthEye = float3(0.10, 0.86, 3.20);

static inline float3 hearthLook(constant HearthView& view, float2 uv) {
    return normalize(float3(view.corner + uv * view.size, 0.0) - kHearthEye);
}

// Where a point of the room is in the picture, 0...1 from the bottom left.
static inline float2 hearthPlace(constant HearthView& view, float3 p) {
    float2 at = kHearthEye.xy + (p.xy - kHearthEye.xy) * kHearthEye.z / (kHearthEye.z - p.z);
    return (at - view.corner) / view.size;
}

// ---- The fireplace

constant float kHearthFloor = 0.08;    // of the firebox, and the top of the slab in front of it
constant float kHearthWide = 0.56;     // half of the opening
constant float kHearthDeep = 0.45;
constant float kHearthFront = 0.09;    // how thick the front of the chimney is
constant float kHearthArch = 0.985;    // the radius of the arch, and how far below the floor its middle is
constant float kHearthArchFoot = -0.145;
constant float kHearthTop = 1.15;      // where the firebox narrows to the chimney

// Half the width of the firebox at a depth.
static inline float hearthHalf(float z) {
    return mix(kHearthWide + 0.01, 0.43, saturate((-kHearthFront - z) / (kHearthDeep - kHearthFront)));
}

// Below zero inside the opening.
static inline float hearthOpening(float2 p) {
    return max(fabs(p.x) - kHearthWide, length(p - float2(0.0, kHearthArchFoot)) - kHearthArch);
}

// Below zero in the air of the firebox and in front of it. Behind the front of the chimney it is wider and
// higher than the opening. No less than the way to the next wall, so rays can go by it.
static inline float hearthHole(float3 p) {
    float front = hearthOpening(p.xy);
    float in = -kHearthFront - p.z;
    float hole = front;
    if (in > 0.0) {
        float walls = max((fabs(p.x) - hearthHalf(p.z)) * 0.95, p.y - kHearthTop);
        hole = max(max(walls, -(front > 0.0 ? in : max(-front, in))), -p.z - kHearthDeep);
    }
    return max(hole, kHearthFloor - p.y);
}

// The bed of embers: how far a place is from its middle, 1 about where it ends, and how high it is heaped up
// there above the floor of the firebox. It begins right behind the irons, where one sees it.
static inline float hearthOut(float2 p) {
    float2 q = float2(p.x / 0.405, (p.y + 0.198) / 0.182);
    return dot(q, q);
}

static inline float hearthHeap(float2 p) {
    float in = saturate(1.10 - hearthOut(p));
    return 0.060 * in * (1.6 - 0.6 * in);
}

// Where the fire is, seen as one thing: the light of the room comes from here, and what mirrors it sees it
// here.
constant float kHearthFireAt = -0.22;
constant float3 kHearthLamps[3] = {float3(-0.25, 0.32, -0.20), float3(0.0, 0.38, -0.22),
                                   float3(0.25, 0.32, -0.20)};

// ---- The window

// The middle of the window on the right. The one on the left mirrors it.
constant float2 kHearthWindow = float2(1.52, 1.20);
constant float2 kHearthPanes = float2(0.42, 0.60);      // half of the glass
constant float kHearthWall = -0.35;

// ---- The candles on the mantel: where the wick is, and how thick each is

constant int kHearthCandles = 4;
constant float4 kHearthCandle[4] = {float4(-0.665, 1.262, 0.085, 0.031), float4(-0.560, 1.222, 0.125, 0.029),
                                    float4(-0.475, 1.180, 0.075, 0.027), float4(0.500, 1.240, 0.090, 0.030)};
constant float kHearthMantel = 1.13;   // its top

// ---- Noise
//
// Smooth values between whole places in space, 0...1, from integers, so they are as fine as one likes and the
// same everywhere.
static inline float hearthCell(int3 c) {
    return scatter(uint(c.x) * 1597334677u ^ uint(c.y) * 3812015801u ^ uint(c.z) * 2798796415u);
}

static inline float hearthNoise(float3 p) {
    int3 i = int3(floor(p));
    float3 f = fract(p);
    f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
    float4 low = float4(hearthCell(i), hearthCell(i + int3(1, 0, 0)), hearthCell(i + int3(0, 1, 0)),
                        hearthCell(i + int3(1, 1, 0)));
    float4 high = float4(hearthCell(i + int3(0, 0, 1)), hearthCell(i + int3(1, 0, 1)),
                         hearthCell(i + int3(0, 1, 1)), hearthCell(i + int3(1, 1, 1)));
    float4 v = mix(low, high, f.z);
    float2 w = mix(v.xz, v.yw, f.x);
    return mix(w.x, w.y, f.y);
}

static inline float hearthBox(float3 p, float3 half3_, float round) {
    float3 q = fabs(p) - half3_ + round;
    return length(max(q, 0.0)) + min(max3(q.x, q.y, q.z), 0.0) - round;
}

// How far along the line from a to b the nearest place to p is, 0...1.
static inline float hearthAlong(float3 p, float3 a, float3 b) {
    return saturate(dot(p - a, b - a) / dot(b - a, b - a));
}
