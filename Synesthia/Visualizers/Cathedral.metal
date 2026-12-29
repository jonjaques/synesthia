// ---- Cathedral -----------------------------------------------------------
//
// A Gothic nave that goes on forever, and light that the music sends through its windows. The stone is
// triangles, which CathedralStone builds, and where the camera is comes from CathedralWalk. One frame is
//
//   1. what the windows play: how strong every note is in the glass, and in the light on the stone, up to
//      five beats after it was heard. A small table, because hundreds of thousands of pixels ask for it
//   2. the light behind the windows: a picture of the wall of the nave, 24 bays long, with the glass on it as
//      bright as the music makes it. Low notes are at its foot and high ones under the vault, and what one
//      hears now is next to the camera, what one heard before further ahead. Its mipmaps are the same light,
//      blurred. Another picture is that of the great rose, if there is one ahead
//   3. the air: how much light the dust between the camera and every place sends back, in 160 by 100 columns
//      of 64 slices. A place in the air looks along the sun of each row of windows to where that comes
//      through the wall
//   4. the church: stone, floor, glass and dust. Stone finds the sun in the same way. For the rest of the
//      light every corner knows how much of the windows it sees, which a kernel has worked out once with a
//      few hundred rays. The glass itself is small and may be quicker than the light in the
//      pictures. That falls on large things, which must not flash
//   5. HDRFinish.
//
// There are no shadow maps, because the only thing that could throw a shadow is the wall that the windows
// are in.

#include "Shared.h"

// Mirrored by CathedralWalk.Frame, which says what each of them means.
struct CathedralFrame {
    float4 eye;
    float4 right;
    float4 above;
    float4 ahead;
    float4 ringAt;
    float4 ringLight;
    float bay;
    float along;
    float now;
    float quick;
    float sun;
    float dark;
    float nightAt;
    float glow;
    float waveAt;
    float waveLight;
    float fan;
    float folds;
    float foldsBefore;
    float mood;
    float moodBefore;
    float moodAt;
    float drift;
    float twist;
    float roseAt;
    float exposure;
};
static_assert(sizeof(CathedralFrame) == 176, "CathedralFrame must stay identical to CathedralWalk.Frame");

// Mirrored by CathedralStone.Corner.
struct CathedralCorner {
    packed_float3 place;
    packed_float3 normal;
    packed_float2 cut;
    packed_float3 fold;
    float shade;
    float broad;
};
static_assert(sizeof(CathedralCorner) == 52, "CathedralCorner must stay identical to CathedralStone.Corner");

// What a corner sees of the windows, as shares of all that is in front of it: the lower, the middle and the
// upper ones on its own side of the nave and on the other, and how much of the rest is lit stone.
struct CathedralSight {
    half4 own;    // lower, middle, upper, stone
    half4 other;  // the same of the other side, and how open the place is
};

// Mirrored by CathedralVisualizer.Bays: from which bay on, and 1 for the right side of the nave or -1.
struct CathedralBays {
    uint first;
    float side;
};

constant int kCathedralLight = 0;
constant int kCathedralHaze = 1;
constant int kCathedralStone = 2;

// The church, in meters, as CathedralStone builds it. A test compares all of it.
constant float kBay = 6.0;
constant float kWide = 5.2;
constant float kWall = 1.5;
constant float kOuter = 11.2;
constant float kSpring = 20.0;
constant float kRise = 7.0;

// The arches between the piers: how high they begin, and half of their width.
constant float2 kArcade = float2(7.6, 2.14);

// The two windows of the gallery, from the middle of a bay.
constant float kPair = 1.28;

// The three rows of windows: where the glass is, half of its width, where it begins, where its head does, and
// how much higher that is than one with equal sides.
constant float3 kGlass = float3(12.1, 5.92, 6.05);
constant float3 kHalf = float3(1.6, 1.02, 2.2);
constant float3 kSill = float3(1.9, 13.0, 17.4);
constant float3 kHead = float3(6.5, 14.5, 20.4);
constant float3 kStretch = float3(1.0, 1.0, 1.32);
constant float3 kTop = float3(9.27, 16.27, 25.43);

// Which way the light of each row falls: for every meter toward the glass, so many up and so many ahead.
constant float3 kSlope = float3(0.72, 1.45, 1.30);
constant float3 kSlant = float3(0.35, 0.40, 0.45);

// The great rose: how high its middle is, its radius, and how far behind the piers' axis its glass. Its light
// comes down the nave toward the camera, and gets to the floor seven bays before it.
constant float kRoseHigh = 20.7;
constant float kRoseWide = 4.0;
constant float kRoseGlass = 0.15;
constant float2 kRoseSlope = float2(0.05, 0.42);  // to the side of the sun and up, for every meter toward it
constant float kRoseRoom = 1.15;                  // its picture is so much larger than it is
// How far the glass goes on under the molding around it. Between the two one could see the nave behind.
constant float kRoseEdge = 1.02;

// The light behind the windows is a texture of `kLightBays` bays by 28 meters, which begins behind the
// camera.
constant float kLightBays = 24.0;
constant float kLightBehind = 2.0;
constant float kLightHigh = 28.0;

// What it turns around, above the floor.
constant float kAxis = 9.0;

constant float kNear = 0.4;
constant float kAirNear = 2.0;
constant float kAirFar = 140.0;

// The bays after which the dust comes back, and those after which the windows do. `CathedralWalk.circle` is
// the second one, and a multiple of the first.
constant int kDustBays = 4;
constant int kCircle = 4080;

// How many bays the sound runs ahead in a beat, and the light of the beat with it. So far that a kick can be
// followed from arch to arch, and is five or six bays away when the next one comes.
constant float kPace = 5.0;

// So many beats are in the table of what the windows play. It is as wide as the spectrum.
constant float kBeats = 5.0;

// Between these two, in meters, the nave turns into the light that hangs at its far end.
constant float kFadeFrom = 88.0;
constant float kFadeTo = 126.0;

constexpr sampler cathedralSmooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
constexpr sampler cathedralTiles(filter::linear, mip_filter::linear, address::repeat, max_anisotropy(4));

// ---- Where things are

// The nave is a straight line in all that follows, and only bends on its way into the picture and back out of
// it. It turns around its middle first, and then lies on a circle: `above.w` and `ahead.w` say how much it
// curves to the side and up, as one over the radius.
static float3 cathedralBend(constant CathedralFrame& f, float3 p) {
    float c, s = sincos(f.twist * p.z, c);
    float2 q = float2(p.x, p.y - kAxis);
    q = float2(c * q.x - s * q.y, s * q.x + c * q.y) + float2(0.0, kAxis);
    float2 curve = float2(f.above.w, f.ahead.w);
    float k = max(length(curve), 1e-5);
    float2 toward = curve / k;
    float turn = k * p.z, in = dot(q, toward);
    float cosine, sine = sincos(turn, cosine);
    // The second is (1 - cos) / k, which would have no digits left on a nearly straight line.
    float half_ = sin(0.5 * turn);
    float moved = in * cosine + 2.0 * half_ * half_ / k;
    return float3(q + toward * (moved - in), sine / k - in * sine);
}

static float3 cathedralUnbend(constant CathedralFrame& f, float3 b) {
    float2 curve = float2(f.above.w, f.ahead.w);
    float k = max(length(curve), 1e-5);
    float2 toward = curve / k, q = b.xy;
    float in = dot(q, toward);
    float z = atan2(k * b.z, 1.0 - k * in) / k;
    float far = in * in + b.z * b.z;
    float was = (2.0 * in - k * far) / (1.0 + sqrt(max(1.0 - 2.0 * k * in + k * k * far, 0.0)));
    q += toward * (was - in) - float2(0.0, kAxis);
    float c, s = sincos(-f.twist * z, c);
    q = float2(c * q.x - s * q.y, s * q.x + c * q.y);
    return float3(q.x, q.y + kAxis, z);
}

static float4 cathedralProject(constant VizUniforms& u, constant CathedralFrame& f, float3 p) {
    float3 b = cathedralBend(f, p) - f.eye.xyz;
    float aspect = u.resolution.x / u.resolution.y;
    return float4(dot(b, f.right.xyz) * f.eye.w / aspect, dot(b, f.above.xyz) * f.eye.w, kNear,
                  dot(b, f.ahead.xyz));
}

// The other way around: the place in the nave that is so far ahead at a point of the picture, -1 to 1 both
// ways.
static float3 cathedralPlace(constant VizUniforms& u, constant CathedralFrame& f, float2 at, float depth) {
    float aspect = u.resolution.x / u.resolution.y;
    return cathedralUnbend(f, f.eye.xyz + depth * (f.ahead.xyz + f.right.xyz * (at.x * aspect / f.eye.w)
                                                   + f.above.xyz * (at.y / f.eye.w)));
}

// How far inside a pointed arch a point is. p.y counts from where the head begins.
static float cathedralArch(float2 p, float a) {
    p.x = fabs(p.x);
    return p.y < 0.0 ? a - p.x : 2.0 * a - length(float2(p.x + a, p.y));
}

// Along the nave from the middle of a bay.
static float cathedralInBay(constant CathedralFrame& f, float z) {
    return kBay * (fract(z / kBay + f.along) - 0.5);
}

// ---- Windows

static float cathedralLuminance(float3 color) { return dot(color, float3(0.2126, 0.7152, 0.0722)); }

// The luminance of the darkest glass there is. That of `Own` lets through as much.
constant float kDarkest = 0.15;

struct CathedralPane {
    float3 color;
    float open;   // how much of it isn't stone
    float stone;  // how far the next stone is, and less than 0 in it
};

// The colors of the glass. Every color of the Palette stands somewhere on the wall: the low notes at one end
// and the high ones at the other, and another Section begins somewhere else. `kind` is 0 for what is between
// the medallions, 1 for their petals, 2 for the jewel in the middle and 3 for the border.
static float3 cathedralGlassIn(constant VizUniforms& u, int row, int mood, int kind) {
    const float3 gold[4] = {float3(1.00, 0.34, 0.04), float3(0.95, 0.12, 0.03), float3(1.00, 0.62, 0.16),
                            float3(0.90, 0.46, 0.08)};
    const float3 rose[4] = {float3(0.40, 0.05, 0.66), float3(0.95, 0.07, 0.26), float3(1.00, 0.32, 0.36),
                            float3(0.66, 0.12, 0.70)};
    const float3 blue[4] = {float3(0.03, 0.13, 0.95), float3(0.04, 0.42, 0.95), float3(0.36, 0.70, 1.00),
                            float3(0.14, 0.26, 0.95)};
    const float3 teal[4] = {float3(0.02, 0.40, 0.42), float3(0.04, 0.60, 0.32), float3(0.55, 0.88, 0.42),
                            float3(0.06, 0.40, 0.62)};
    // Gold is never in the middle, because its light in the air of the nave would be brown.
    const int sets[3][3] = {{0, 1, 2}, {2, 3, 0}, {3, 2, 1}};
    int which = sets[mood][row];
    float3 own = which == 0 ? gold[kind] : which == 1 ? rose[kind] : which == 2 ? blue[kind] : teal[kind];
    float t = float3(0.04, 0.34, 0.60)[row] + 0.33 * float(mood) + float4(0.0, 0.09, 0.22, 0.05)[kind];
    float3 color = max(tint(u, t, own), 0.0);
    float light = cathedralLuminance(color);
    // Some Palettes are nearly black in one place, and a whole row of windows would be. What a deep blue
    // can't get from itself is white.
    color *= max(kDarkest / max(light, 0.1 * kDarkest), 1.0);
    color += max(kDarkest - cathedralLuminance(color), 0.0);
    // White and green glass would let through three times as much light as blue does, and every beat would be
    // three times as strong.
    return color / (1.0 + 3.0 * max(light - 0.25, 0.0));
}

// The same while a new Section goes by: `is` says how far this place has changed.
static float3 cathedralGlass(constant VizUniforms& u, constant CathedralFrame& f, float is, int row,
                             int kind) {
    float3 now = is > 0.0 ? cathedralGlassIn(u, row, int(f.mood + 0.5), kind) : 0.0;
    float3 before = is < 1.0 ? cathedralGlassIn(u, row, int(f.moodBefore + 0.5), kind) : 0.0;
    return mix(before, now, is);
}

// How far a place in a window has changed when the light of a new Section has come so far through all of it.
// Halfway between blue and orange is gray, so every pane changes at a moment of its own and quickly. Where
// they are too small to be told apart (`fine` is 0), the new light comes in at `from` 0 and goes on to 1.
static float cathedralTurnedAt(float is, uint name, float fine, float from) {
    return smoothstep(0.0, 0.2, 1.2 * is - mix(saturate(from), scatter(name ^ 0x2545f491u), fine));
}

// The glass of a window at a place in it: across from its middle, and up from where its head begins. All of
// it is one arch that is folded in the middle, so there are two in it with a round light over them, and again
// two in each of those. `size` is how much of the window a pixel covers, in meters.
static CathedralPane cathedralWindow(constant VizUniforms& u, constant CathedralFrame& f, int row, float2 p,
                                     float size, uint number, float is) {
    float a = kHalf[row], folds = mix(f.foldsBefore, f.folds, is);
    float bar = 0.055 * a + 0.02;
    float stone = cathedralArch(p, a);
    float2 q = p;
    bool isRound = false;
    uint name = number;
    float half_ = a;
    for (int fold = 0; fold < 3; fold++) {
        // Not where the next ones would be a few pixels wide, because many thin bars going by flicker.
        float grow = saturate(folds - float(fold)) * smoothstep(2.5, 5.0, 0.5 * half_ / size);
        if (grow <= 0.0) { break; }
        // It touches the arch above and both arches below.
        float eye = 0.5 * half_ - length(q - float2(0.0, 1.118 * half_));
        float2 side = float2(fabs(q.x) - 0.5 * half_, q.y);
        float part = cathedralArch(side, 0.5 * half_);
        float edge = max(eye, part) - bar * grow + (1.0 - grow) * 0.4 * half_;
        stone = min(stone, edge);
        name = name * 7u + (eye > part ? 3u : q.x > 0.0 ? 1u : 2u);
        if (eye > part) {
            q -= float2(0.0, 1.118 * half_);
            half_ *= 0.5;
            isRound = true;
            break;
        }
        q = side;
        half_ *= 0.5;
        bar *= 0.72;
    }

    // Its panes: a border, medallions with petals, pearls around them and a jewel in the middle, and what is
    // left between those, cut into small pieces.
    float2 cell = q / half_;
    int kind;         // 0 ground, 1 petal, 2 jewel, 3 border and pearls
    float lead;       // how far the next strip of lead is
    float strong = 1.0;
    if (isRound) {
        // A rose: a jewel, pearls, eight petals of four pieces each, and pearls again along the edge.
        float r = length(cell), turn = atan2(cell.y, cell.x) / 6.2831853 * 8.0;
        float leaf = 0.68 + 0.14 * cos(turn * 6.2831853);
        kind = r < 0.13 ? 2 : r < 0.24 || r > 0.88 ? 3 : r < leaf ? 1 : 0;
        lead = min(min(fabs(r - 0.13), fabs(r - 0.24)), min(fabs(r - leaf), fabs(r - 0.88)));
        float parts = kind == 3 ? (r > 0.5 ? 4.0 : 2.0) : kind == 1 ? 1.0 : 2.0;
        lead = min(lead, kind == 2 ? 1.0 : fabs(fract(parts * turn) - 0.5) * r * 0.785 / parts);
        uint piece = uint(floor(parts * turn + 0.5) + 64.0);
        if (kind == 1) {
            // A vein along every petal, and a bow across it.
            float vein = fract(turn + 0.5) - 0.5, bow = r - 0.47 - 0.10 * cos(turn * 6.2831853);
            lead = min(lead, min(fabs(vein) * r * 0.785, fabs(bow)));
            piece = piece * 4u + (vein > 0.0 ? 2u : 0u) + (bow > 0.0 ? 1u : 0u);
        }
        name = name * 13u + uint(kind) * 1709u + (r > 0.5 ? 1000u : 0u) + piece;
    } else {
        float story = floor(cell.y / 2.2);
        float2 c = float2(cell.x, cell.y - (story + 0.5) * 2.2);
        float r = length(c), turn = atan2(c.y, c.x) / 6.2831853 * 8.0;
        float2 d = float2(0.87, 1.10) - fabs(c);
        name = name * 13u + uint(int(story) + 64);
        if (d.x < 0.0) {
            kind = 3;
            strong = 0.8;
            lead = min(-d.x, fabs(fract(cell.y * 1.8) - 0.5) / 1.8);
            name = name * 11u + uint(int(floor(cell.y * 1.8 + 0.5)) + 4096);
        } else if (r < 0.80) {
            kind = r < 0.19 ? 2 : r < 0.60 ? 1 : r < 0.66 ? 0 : 3;
            lead = min(min(fabs(r - 0.19), fabs(r - 0.60)), min(fabs(r - 0.66), 0.80 - r));
            float part = kind == 1 ? turn : 3.0 * turn;
            float spoke = fabs(fract(part) - 0.5) * r;
            if (kind == 1) { lead = min(lead, min(0.78 * spoke, fabs(r - 0.42))); }
            if (kind == 3) { lead = min(lead, 0.26 * spoke); }
            name = name * 11u + uint(kind) * 977u + uint(floor(part + 0.5) + 32.0) + (r > 0.42 ? 400u : 0u);
        } else {
            // Small panes on a slant, and a quarter of a rosette in every corner.
            float corner = length(d);
            float2 slant = float2(c.x + c.y, c.x - c.y) * 2.6;
            float2 to = 0.5 - fabs(fract(slant) - 0.5);
            kind = corner < 0.27 ? 1 : 0;
            lead = min(min(d.x, r - 0.80), min(fabs(corner - 0.27), kind == 0 ? min(to.x, to.y) / 3.7 : 1.0));
            name = name * 11u + uint(kind) * 977u
                 + uint(int(floor(slant.x)) * 31 + int(floor(slant.y)) * 57 + 4096) * uint(kind == 0);
        }
    }

    // No two pieces of old glass let through the same, some are of another color, and it is brushed and
    // darker toward the lead.
    float one = scatter(name), two = scatter(name ^ 0x5bd1e995u);
    float fine = 1.0 - smoothstep(0.05 * half_, 0.25 * half_, size);
    float up = (p.y * kStretch[row] + kHead[row] - kSill[row]) / (kTop[row] - kSill[row]);
    is = cathedralTurnedAt(is, name, fine, up);
    float3 color = cathedralGlass(u, f, is, row, kind);
    if (kind != 2 && two > 0.84) {
        float3 foreign = cathedralGlass(u, f, is, two > 0.93 ? (row + 1) % 3 : row, kind == 0 ? 1 : 0);
        color = mix(color, foreign, 0.8 * fine);
    }
    float2 where = cell * float2(9.0, 5.0) + float2(float(name & 63u), float(name >> 26u));
    float brushed = 0.72 + 0.56 * vnoise(where);
    strong *= kind == 2 ? 1.6 : kind == 3 ? 1.1 : 1.0;
    strong *= (0.22 + 1.25 * one * one) * brushed * (0.35 + 0.85 * smoothstep(0.0, 0.10, lead));
    color *= mix(0.70, strong, fine);
    lead *= half_;

    float width = max(size, 1e-4);
    float leading = (1.0 - smoothstep(0.007, 0.007 + width, lead)) * min(1.0, 0.017 / width);
    CathedralPane pane;
    pane.open = smoothstep(-0.7 * width, 0.7 * width, stone);
    pane.stone = stone;
    pane.color = color * (1.0 - 0.9 * leading);
    return pane;
}

// The bay that is so many ahead of the camera's, as a number that never gets large.
static int cathedralBay(constant CathedralFrame& f, float bay) {
    int number = (int(floor(bay)) + int(f.bay)) % kCircle;
    return number < 0 ? number + kCircle : number;
}

static uint cathedralNumber(int bay, int row, int which) {
    return scramble(uint(bay) * 8u + uint(row * 2 + which));
}

// Whether a bay of one of the two upper rows is in the sun. Outside something stands before the church, so
// light comes down in shafts with dark air between them. It is the first or the second of every three, so
// never two in a row, or their shafts are one slab. And there are as many of them everywhere, or it would be
// darker for minutes in one part of the church than in another. `CathedralWalk.isSunny` is the same.
static bool cathedralIsSunny(int bay, int row) {
    int here = (bay + row) % kCircle;
    return here % 3 == int(cathedralNumber(here / 3, row, 0) >> 31u);
}

// How bright the light may be before it is seen as white, and what comes together there must not all add up.
static float cathedralFilled(constant VizUniforms& u, float all) {
    return 1.8 * (1.0 - exp(-all * u.p[kCathedralLight] / 1.8));
}

// The light of a Drop fills the nave from the camera on, and before one that is known ahead the windows go
// out from the far end.
static float cathedralWave(constant CathedralFrame& f, float ahead) {
    return 0.95 * f.waveLight * smoothstep(1.5, -0.5, ahead - f.waveAt);
}
static float cathedralNight(constant CathedralFrame& f, float ahead) {
    return 1.0 - 0.95 * smoothstep(-1.0, 1.0, ahead - f.nightAt);
}

// How loud a note was so many beats ago, for the light on stone and in the air. What falls on large things is
// slow to go out, or every eighth note of the treble would light up half of the picture.
static float cathedralLoud(constant VizUniforms& u, constant CathedralFrame& f, texture2d<float> past,
                           float pitch, float ago) {
    float loud = 0.0;
    for (int i = 0; i < 15; i++) {
        float step = 0.2 * float(i);
        loud = max(loud, bandAgo(past, f.now, pitch, ago + step) * exp(-0.35 * step));
    }
    // High notes are never as loud as low ones, but their windows are as large.
    loud = saturate(heard(u, loud) * mix(1.55, 2.4, pitch));
    // The windows in the aisles are a small part of the picture. There the bass gets less help.
    float day = (0.32 - 0.16 * f.glow) * mix(0.5, 1.0, saturate(2.0 * pitch));
    // In a quiet part and before a Drop the church is dark, but never so dark that there is no church.
    return (day + 2.05 * loud * sqrt(loud) * mix(0.12, 1.0, f.glow)) * (1.0 - 0.35 * f.dark);
}

// The light that every beat sends down the nave: a ring around it, on glass, stone and floor, that goes from
// arch to arch. It isn't in the picture of the light behind the windows. That is blurred over several bays
// for the air and for the soft light on the stone, and so all of the church got brighter at once.
static float cathedralRing(constant CathedralFrame& f, float ahead) {
    float4 off = (ahead - f.ringAt) / 0.7;
    return dot(f.ringLight, exp(-off * off));
}

// The same for the glass. It shows what is louder than it has been for the last four beats, because most of a
// song is loud all the time and the windows would only be lamps. The less there is to show, the more it glows
// by itself, so that in the dark there are always the windows.
static float cathedralStruck(constant VizUniforms& u, constant CathedralFrame& f, texture2d<float> past,
                             float pitch, float ago) {
    float usual = 0.0, loud = 0.0;
    for (int i = 0; i < 16; i++) { usual += bandAgo(past, f.now, pitch, ago + 0.25 * float(i)) / 16.0; }
    float gain = mix(1.0, 1.55, pitch);
    for (int i = 0; i < 8; i++) {
        float step = 0.18 * float(i), band = bandAgo(past, f.now, pitch, ago + step);
        float struck = smoothstep(0.92 * usual, usual + 0.22 / gain, band);
        loud = max(loud, (0.25 * band * gain + 0.90 * struck) * exp(-2.5 * step));
    }
    loud = heard(u, saturate(loud));
    return 0.62 - 0.42 * f.glow + 3.2 * loud * loud * mix(0.75, 1.0, f.glow);
}

fragment float4 cathedralPlayFragment(FSQuadOut in [[stage_in]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      constant CathedralFrame& f [[buffer(3)]],
                                      texture2d<float> past [[texture(0)]]) {
    float ago = (1.0 - in.uv.y) * kBeats;
    return float4(cathedralStruck(u, f, past, in.uv.x, ago), cathedralLoud(u, f, past, in.uv.x, ago), 0.0,
                  1.0);
}

// How bright the glass is at the height of a note, and so many bays ahead.
static float cathedralShine(constant VizUniforms& u, constant CathedralFrame& f, texture2d<float> play,
                            float pitch, float ago, float ahead) {
    float all = play.sample(cathedralSmooth, float2(pitch, ago / kBeats)).r + 2.2 * cathedralRing(f, ahead)
              + 1.3 * cathedralWave(f, ahead);
    return all * u.p[kCathedralLight];
}

// The light that comes through it, for stone and air. The music comes in next to the camera and runs on down
// the nave.
static float cathedralDaylight(constant VizUniforms& u, constant CathedralFrame& f, texture2d<float> play,
                               float pitch, float ahead) {
    float all = play.sample(cathedralSmooth, float2(pitch, max(ahead, 0.0) / kPace / kBeats)).g;
    return cathedralFilled(u, all + cathedralWave(f, ahead)) * cathedralNight(f, ahead);
}

// What goes by close to the camera crosses the same places of the picture several times a second, with bright
// glass and dark bars in turn. It may have any color, but it must not be bright to the eye, or it flickers.
// That goes by how many meters one patch of the picture has in it, so a wide window has more of it at its
// edges. When the camera hardly moves, a pane that is further away stays on the same patches as well, and
// flickers with every eighth note of the treble. The same goes for the patches of light on the stone.
static float3 cathedralHeld(constant VizUniforms& u, constant CathedralFrame& f, float3 color, float3 place) {
    float2 off = fabs(place.xy - f.eye.xy);
    float away = max(length(off), 1.0), aspect = u.resolution.x / u.resolution.y;
    float patch_ = mix(0.08, 0.05 * aspect, off.x / max(off.x + off.y, 0.1));
    float meters = place.z * place.z / (f.eye.w * away) * patch_;
    float still = 1.0 - smoothstep(1.0, 3.0, f.quick);
    float near = 1.0 - smoothstep(0.35, mix(1.3, 4.0, still), meters);
    return color / (1.0 + cathedralLuminance(color) / 0.08 * near * mix(1.0, 0.6, still));
}

// How far the light of a new Section has come through the window with this number. It runs down the nave, and
// in every window it takes a third of a second. `CathedralWalk.frontLength` is these two together.
constant float kTurnLate = 2.0;
constant float kTurnLong = 3.5;
static float cathedralTurned(constant CathedralFrame& f, uint number, float ahead) {
    return smoothstep(0.0, kTurnLong, f.moodAt - ahead - kTurnLate * scatter(number ^ 0x3c6ef372u));
}

// The row of windows at a height, and where in the window that is.
static bool cathedralFind(float3 at, thread int& row, thread float2& p, thread int& which) {
    // at: along the nave from the middle of the bay, and up
    row = at.y < 11.0 ? 0 : at.y < 16.9 ? 1 : 2;
    which = 0;
    float z = at.x;
    if (row == 1) {
        which = z > 0.0 ? 1 : 0;
        z = fabs(z) - kPair;
    }
    p = float2(z, (at.y - kHead[row]) / kStretch[row]);
    return at.y > kSill[row] && fabs(z) < kHalf[row] && at.y < kTop[row];
}

// Which note a height is. The kick is in the lowest seventh of the spectrum, and above it bass hardly comes
// and goes, so a window in the aisles has only that. The gallery goes from there to 2 kHz, and the rest is
// above.
constant float3 kLowest = float3(0.00, 0.35, 0.69);
constant float3 kHighest = float3(0.14, 0.65, 0.98);
static float cathedralPitch(int row, float y) {
    return mix(kLowest[row], kHighest[row], saturate((y - kSill[row]) / (kTop[row] - kSill[row])));
}

fragment float4 cathedralLightFragment(FSQuadOut in [[stage_in]],
                                       constant VizUniforms& u [[buffer(0)]],
                                       constant CathedralFrame& f [[buffer(3)]],
                                       texture2d<float> play [[texture(0)]]) {
    float z = in.uv.x * kLightBays - kLightBehind;  // in bays, from the one the camera is in
    float y = (1.0 - in.uv.y) * kLightHigh;
    float bay = floor(z);
    int row, which;
    float2 p;
    if (!cathedralFind(float3((z - bay - 0.5) * kBay, y, 0.0), row, p, which)) { return float4(0.0); }
    int name = cathedralBay(f, bay);
    uint number = cathedralNumber(name, row, which);
    float is = cathedralTurned(f, number, bay + 0.5 - f.along);
    CathedralPane pane = cathedralWindow(u, f, row, p, 0.06, number, is);
    float r = scatter(number ^ 0x9e3779b9u);
    float sky = row == 0 ? 0.35 + 0.95 * r : cathedralIsSunny(name, row) ? 2.1 + 0.4 * r : 0.05;
    float level = cathedralDaylight(u, f, play, cathedralPitch(row, y), z - f.along);
    return float4(pane.color * (1.45 * pane.open * level * sky), 1.0);
}

// ---- The great rose

// Its glass: petals around a jewel, twice as many around those, and a circle of light over each of them. The
// rings are the three rows of windows, bass in the middle and treble at the rim, and all around it are the
// last four beats: a hand goes around with the music, and every petal shows the sixteenth in which the hand
// was there, darker and darker until it comes again.
static CathedralPane cathedralRose(constant VizUniforms& u, constant CathedralFrame& f, float2 p, float size,
                                   thread float& pitch, thread float& ago) {
    float r = length(p), turn = fract(atan2(p.x, p.y) / 6.2831853);
    int row = r < 0.445 ? 0 : r < 0.785 ? 1 : 2;
    float count = row == 0 ? 8.0 : 16.0;
    // Those of the rim stand between the petals.
    float place = turn * count + (row == 2 ? 0.5 : 0.0), one = floor(place);
    float angle = (place - one - 0.5) * 6.2831853 / count, half_ = 3.14159265 / count;
    float2 q = r * float2(sin(angle), cos(angle));  // across the petal, and out along it
    float head = row == 0 ? 0.315 : row == 1 ? 0.665 : 0.888, bar = row == 0 ? 0.022 : 0.017;
    float round = row == 2 ? 0.092 : head * sin(half_) - bar;
    float stone = round - length(q - float2(0.0, head));
    if (row < 2 && q.y < head) {
        stone = min(q.y * sin(half_) - fabs(q.x) * cos(half_) - bar, q.y - (row == 0 ? 0.135 : 0.475));
    }
    float jewel = 0.105 - r;
    bool isJewel = jewel > -0.02;
    if (isJewel) { stone = jewel; }

    // Its panes: a border, a flower in the head, and what is under that cut across.
    float2 c = q - float2(0.0, head);
    float away = isJewel ? r : length(c), wide = isJewel ? 0.105 : round;
    float spin = isJewel ? turn * 12.0 : atan2(c.x, c.y) / 6.2831853 * 6.0;
    int kind;
    float lead;
    uint name = uint(one) * 31u + uint(row) * 577u + (isJewel ? 9001u : 0u);
    if (stone < 0.20 * wide) {
        kind = 3;
        lead = 0.20 * wide - stone;
        name = name * 7u + uint(floor((isJewel ? turn * 24.0 : q.y * 55.0)) + 64.0);
    } else if (away < 0.72 * wide) {
        kind = away < 0.24 * wide ? 2 : 1;
        lead = min(fabs(away - 0.24 * wide), 0.72 * wide - away);
        if (kind == 1) { lead = min(lead, fabs(fract(spin) - 0.5) * away); }
        name = name * 7u + uint(kind) * 131u + (kind == 1 ? uint(floor(spin + 0.5) + 16.0) : 0u);
    } else {
        kind = 0;
        float cut = fract(q.y * 26.0);
        lead = min(min(cut, 1.0 - cut) / 26.0, min(stone - 0.20 * wide, fabs(q.x)));
        name = name * 7u + uint(floor(q.y * 26.0)) * 2u + (q.x > 0.0 ? 1u : 0u);
    }
    float number = scatter(name ^ 0x7f4a7c15u);
    float strong = (0.45 + 0.75 * number) * (kind == 2 ? 1.7 : 1.0)
                 * (0.5 + 0.6 * smoothstep(0.0, 0.012, lead));
    float width = max(size, 1e-4), fine = 1.0 - smoothstep(0.01, 0.05, size);
    float leading = (1.0 - smoothstep(0.0022, 0.0022 + width, lead)) * min(1.0, 0.005 / width);
    CathedralPane pane;
    pane.stone = stone;
    pane.open = smoothstep(-0.7 * width, 0.7 * width, stone);
    float is = smoothstep(0.0, kTurnLong, f.moodAt - (f.roseAt - f.along));
    is = cathedralTurnedAt(is, name, fine, r);
    pane.color = cathedralGlass(u, f, is, row, kind) * mix(0.8, strong * (1.0 - 0.9 * leading), fine);
    float up = row == 0 ? (r - 0.1) / 0.34 : row == 1 ? (r - 0.47) / 0.31 : (r - 0.79) / 0.19;
    pitch = isJewel ? 0.02 : mix(kLowest[row], kHighest[row], saturate(up));
    // The middle of the petal, in quarters of a beat after the hand has been at the top.
    float sixteenths = (one + (row == 2 ? 0.0 : 0.5)) * 16.0 / count;
    ago = isJewel ? 0.0 : fract((f.now - 0.25 * sixteenths) / 4.0) * 4.0;
    return pane;
}

// The light that it throws, on what is large: that follows the music as slowly as the light of the other
// windows.
fragment float4 cathedralRoseLightFragment(FSQuadOut in [[stage_in]],
                                           constant VizUniforms& u [[buffer(0)]],
                                           constant CathedralFrame& f [[buffer(3)]],
                                           texture2d<float> play [[texture(0)]]) {
    float2 p = (in.uv * 2.0 - 1.0) * kRoseRoom;
    if (length(p) > 1.0) { return float4(0.0); }
    float pitch, ago;
    CathedralPane pane = cathedralRose(u, f, p, 0.02, pitch, ago);
    float ahead = f.roseAt - f.along;
    // It fills the air right in front of the camera, and a quiet part must not be brighter for that.
    float level = cathedralDaylight(u, f, play, pitch, ahead) * mix(0.45, 1.0, f.glow);
    return float4(pane.color * (1.6 * pane.open * level), 1.0);
}

// The sun as it comes through the rose and gets to a place before it.
static float3 cathedralRoseBeam(texture2d<float> rose, constant CathedralFrame& f, float3 p, float wide) {
    float away = (f.roseAt - f.along) * kBay + kRoseGlass - p.z;
    if (away <= 0.0 || away > 60.0) { return 0.0; }
    float2 q = p.xy + float2(kRoseSlope.x * f.sun, kRoseSlope.y) * away - float2(0.0, kRoseHigh);
    float blur = 0.04 + 0.012 * away + wide;
    if (dot(q, q) > (kRoseWide + 2.0 * blur) * (kRoseWide + 2.0 * blur)) { return 0.0; }
    float2 at = 0.5 + 0.5 * float2(q.x, -q.y) / (kRoseWide * kRoseRoom);
    return rose.sample(cathedralSmooth, at, level(log2(max(blur * 28.0, 1.0)))).rgb;
}

// ---- The light in the nave

static float3 cathedralLight(texture2d<float> light, constant CathedralFrame& f, float z, float y,
                             float lod) {
    float2 at = float2((z / kBay + f.along + kLightBehind) / kLightBays, y / kLightHigh);
    return light.sample(cathedralSmooth, at, level(lod)).rgb;
}

// How far the arches between the piers let light through, at a place in their plane.
static float cathedralArcade(constant CathedralFrame& f, float z, float y, float soft) {
    return smoothstep(-soft, soft, cathedralArch(float2(cathedralInBay(f, z), y - kArcade.x), kArcade.y));
}

// The sun as it comes through a row of windows on one side and gets to a place. `wide` is how much of the
// church the place stands for, in meters.
static float3 cathedralBeam(texture2d<float> light, constant CathedralFrame& f, int row, float side, float3 p,
                            float wide) {
    float x = p.x * side, away = kGlass[row] - x;
    float y = p.y + kSlope[row] * away, z = p.z + kSlant[row] * away;
    if (away <= 0.0) { return 0.0; }
    float blur = 0.05 + 0.022 * away + wide;
    if (y < kSill[row] - 2.0 * blur || y > kTop[row] + 2.0 * blur) { return 0.0; }
    float through = 1.0;
    if (row == 0 && x < kWide) {
        float way = kWide + 0.5 * kWall - x;
        through = cathedralArcade(f, p.z + kSlant[0] * way, p.y + kSlope[0] * way, 0.15 + 0.03 * way + wide);
    }
    if (x < -kWide) {
        float way = -kWide - x;
        through *= cathedralArcade(f, p.z + kSlant[row] * way, p.y + kSlope[row] * way,
                                   0.15 + 0.03 * way + wide);
    }
    return cathedralLight(light, f, z, y, log2(max(blur * 18.0, 1.0))) * through;
}

static float3 cathedralSun(int row, float side) { return normalize(float3(side, kSlope[row], kSlant[row])); }

// How bright the windows of one side are for the side that the sun is on.
static float cathedralGain(constant CathedralFrame& f, float side) {
    return 0.16 + 0.84 * saturate(0.5 + 0.5 * f.sun * side);
}

// ---- The stone

struct CathedralStoneOut {
    float4 position [[position]];
    float3 place;
    float2 cut;
    // At the edge of a narrow triangle the middle of a pixel can be far outside it, where these would be
    // negative.
    float3 normal [[centroid_perspective]];
    float3 soft [[centroid_perspective]];
    float shade [[centroid_perspective]];
    float broad;
};

// The light of a row of windows as it is in one part of the nave, without a pattern.
static float3 cathedralGlow(texture2d<float> light, constant CathedralFrame& f, int row, float z) {
    return cathedralLight(light, f, z, float3(5.6, 14.7, 21.4)[row], row == 1 ? 5.0 : 5.6);
}

vertex CathedralStoneOut cathedralStoneVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                              constant VizUniforms& u [[buffer(0)]],
                                              constant CathedralFrame& f [[buffer(3)]],
                                              constant CathedralCorner* corners [[buffer(4)]],
                                              constant CathedralSight* sights [[buffer(5)]],
                                              constant CathedralBays& bays [[buffer(6)]],
                                              texture2d<float> light [[texture(0)]]) {
    constant CathedralCorner& corner = corners[id];
    float side = bays.side, bay = float(bays.first + instance) - f.along;
    float3 p = float3(corner.place) + float3(corner.fold) * (1.0 - f.fan);
    p = float3(p.x * side, p.y, p.z + bay * kBay);
    CathedralStoneOut out;
    out.position = cathedralProject(u, f, p);
    out.place = p;
    out.normal = float3(corner.normal) * float3(side, 1.0, 1.0);
    out.cut = float2(corner.cut);
    out.shade = corner.shade;
    out.broad = corner.broad;
    CathedralSight sight = sights[id];
    float own = cathedralGain(f, side), other = cathedralGain(f, -side);
    float3 soft = 0.0, all = 0.0;
    for (int row = 0; row < 3; row++) {
        float3 glow = cathedralGlow(light, f, row, p.z);
        float seen = float(sight.own[row]) * own + float(sight.other[row]) * other;
        soft += glow * (row == 2 ? 1.7 : 1.0) * seen;
        all += glow;
    }
    float open = float(sight.other.w);
    out.soft = soft * float3(6.0) + all * (0.05 * float(sight.own.w) * open * open) + 0.003;
    // Light that has been around the church has lost most of its color.
    out.soft = mix(out.soft, float3(dot(out.soft, float3(0.30, 0.50, 0.20))) * float3(1.04, 1.0, 0.94), 0.45);
    out.shade *= 0.35 + 0.65 * open;
    return out;
}

// What the air between a place and the camera adds and what it leaves. Its columns are a dozen pixels wide,
// so they are read through a cubic B-spline, or the edge of a shaft would go in steps.
static float4 cathedralAir(texture3d<float> air, float2 uv, float depth) {
    float slice = log(max(depth, kAirNear) / kAirNear) / log(kAirFar / kAirNear);
    float2 size = float2(air.get_width(), air.get_height()), p = uv * size - 0.5, i = floor(p), t = p - i;
    float2 last = t * t * t / 6.0, first = (1.0 - t) * (1.0 - t) * (1.0 - t) / 6.0;
    float2 second = 2.0 / 3.0 - t * t + 3.0 * last;
    float2 left = first + second, right = 1.0 - left;
    float2 a = (i - 0.5 + second / left) / size, b = (i + 1.5 + last / right) / size;
    return left.y * (left.x * air.sample(cathedralSmooth, float3(a, slice), level(0.0))
                     + right.x * air.sample(cathedralSmooth, float3(b.x, a.y, slice), level(0.0)))
         + right.y * (left.x * air.sample(cathedralSmooth, float3(a.x, b.y, slice), level(0.0))
                      + right.x * air.sample(cathedralSmooth, float3(b, slice), level(0.0)));
}

// The light that hangs at the far end of the nave, and what is on its way there. Otherwise one could see
// where the stone stops as soon as the air is clear.
static float3 cathedralFarLight(texture2d<float> light, constant CathedralFrame& f) {
    return 0.07 * (cathedralGlow(light, f, 0, kFadeTo) + cathedralGlow(light, f, 1, kFadeTo)
                   + cathedralGlow(light, f, 2, kFadeTo));
}
static float3 cathedralFaded(float3 color, texture2d<float> light, constant CathedralFrame& f, float z) {
    return z < kFadeFrom ? color
                         : mix(color, cathedralFarLight(light, f), smoothstep(kFadeFrom, kFadeTo, z));
}

fragment float4 cathedralStoneFragment(CathedralStoneOut in [[stage_in]],
                                       constant VizUniforms& u [[buffer(0)]],
                                       constant CathedralFrame& f [[buffer(3)]],
                                       texture2d<float> light [[texture(0)]],
                                       texture2d<float> masonry [[texture(1)]],
                                       texture3d<float> air [[texture(2)]],
                                       texture2d<float> rose [[texture(3)]]) {
    float3 flat = in.normal / max(length(in.normal), 1e-3);
    float4 cut = masonry.sample(cathedralTiles, in.cut / 2.8);
    float tone = max(mix(0.44, cut.r, u.p[kCathedralStone]), 0.0);
    float3 stone = float3(0.50, 0.445, 0.37) * (0.40 + 1.1 * tone);
    // The joints and the marks of the chisel, along the two directions in which the pattern runs over the
    // surface.
    float3 dx = dfdx(in.place), dy = dfdy(in.place);
    float2 cx = dfdx(in.cut), cy = dfdy(in.cut);
    float3 px = cross(dy, flat), py = cross(flat, dx);
    float3 along = px * cx.x + py * cy.x, across = px * cx.y + py * cy.y;
    float unit = 1.0 / sqrt(max(max(dot(along, along), dot(across, across)), 1e-12));
    float2 slope = (cut.gb - 0.5) * 2.0 * u.p[kCathedralStone];
    float3 bump = -(along * slope.x + across * slope.y) * unit;
    float3 normal = flat + bump;
    normal /= max(length(normal), 1e-3);
    float3 from = normalize(float3(-0.5 * sign(in.place.x), 0.8, -0.3));
    float3 lit = in.soft * in.shade * max(1.0 + 1.1 * dot(bump, from), 0.0);
    // Within the thickness of the wall the sun would only draw dashes on the moldings.
    float deep = fabs(in.place.x) - kWide;
    float wide = 0.0015 / in.position.w + (deep > 0.02 && deep < kWall && in.place.y > kArcade.x ? 0.4 : 0.0);
    // And on an edge that is less than a pixel wide it would be a row of dots.
    float coarse = max(length(dx), length(dy));
    float sun = smoothstep(1.5, 4.0, in.broad / max(coarse, 1e-4));
    for (int row = 0; row < 3; row++) {
        for (float side = -1.0; side < 2.0; side += 2.0) {
            float3 way = cathedralSun(row, side);
            float toward = dot(normal, way);
            if (toward <= 0.0) { continue; }
            lit += cathedralBeam(light, f, row, side, in.place, wide)
                 * (sun * toward * 1.6 * cathedralGain(f, side));
        }
    }
    float3 way = normalize(float3(kRoseSlope.x * f.sun, kRoseSlope.y, 1.0));
    float toward = dot(normal, way);
    if (toward > 0.0) { lit += cathedralRoseBeam(rose, f, in.place, wide) * (sun * toward * 1.6); }
    lit *= 1.0 + 1.2 * cathedralRing(f, in.place.z / kBay);
    float3 color = cathedralHeld(u, f, max(stone * lit, 0.0), in.place);
    color = cathedralFaded(color, light, f, in.place.z);
    float2 uv = in.position.xy / u.resolution;
    float4 haze = cathedralAir(air, uv, 1.0 / in.position.w);
    return float4(color * haze.a + haze.rgb, 1.0);
}

// What a polished floor shows of the walls: the windows, seen through the arches or above them. It asks for
// them where the ray meets the wall, and the further that is, the more of the wall it takes at once.
static float3 cathedralMirror(texture2d<float> light, constant CathedralFrame& f, float3 p, float3 way,
                              float blur) {
    float3 sum = 0.0;
    float side = way.x >= 0.0 ? 1.0 : -1.0, run = max(fabs(way.x), 1e-3), x = p.x * side;
    for (int row = 0; row < 3; row++) {
        float t = (kGlass[row] - x) / run;
        float3 q = p + way * t;
        if (t <= 0.0 || q.y > kTop[row] + 2.0 || q.y < kSill[row] - 2.0) { continue; }
        float wide = 0.05 + blur * t;
        float through = 1.0;
        if (row == 0 && x < kWide) {
            float to = (kWide + 0.75 - x) / run;
            through = cathedralArcade(f, p.z + way.z * to, p.y + way.y * to, 0.1 + blur * to * 4.0);
        }
        sum += cathedralLight(light, f, q.z, q.y, log2(max(wide * 18.0, 1.0))) * through * exp(-0.012 * t);
    }
    // Straight ahead it meets a wall only far away, and to the left another one than to the right. All of
    // those windows would be a bright line down the middle of the floor.
    return sum * smoothstep(0.10, 0.35, run);
}

// The great rose stands in the floor as well, with an edge as soft as the rest of it. In a straight nave the
// ray would find it behind every bend, so this one runs through the bent one. It fades with the distance like
// the rose itself, and where the wall or the floor comes between the two.
static float3 cathedralMirrorRose(texture2d<float> rose, constant CathedralFrame& f, float3 p) {
    float to = (f.roseAt - f.along) * kBay + kRoseGlass, far = to - p.z;
    if (to > kFadeTo || far <= 0.0) { return 0.0; }
    float3 here = cathedralBend(f, p), up = normalize(cathedralBend(f, p + float3(0.0, 1.0, 0.0)) - here);
    float3 way = reflect(normalize(here - f.eye.xyz), up), q;
    float run = far;
    for (int i = 0; i < 2; i++) {
        q = cathedralUnbend(f, here + way * run);
        run *= clamp(far / max(q.z - p.z, 0.1), 0.5, 2.0);
    }
    q = cathedralUnbend(f, here + way * run);
    q.xy = (q.xy - float2(0.0, kRoseHigh)) / kRoseWide;
    float wide = 0.008 * run / kRoseWide, there = 1.0 - smoothstep(1.0 - wide, 1.05 + wide, length(q.xy));
    if (there <= 0.0) { return 0.0; }
    float3 middle = cathedralUnbend(f, here + way * (0.5 * run));
    there *= smoothstep(0.0, 1.0, min(kWide - fabs(middle.x), middle.y))
           * (1.0 - smoothstep(kFadeFrom, kFadeTo, to));
    float2 at = 0.5 + 0.5 * float2(q.x, -q.y) / kRoseRoom;
    float blur = log2(max(wide * 0.5 / kRoseRoom * float(rose.get_width()), 1.0));
    return 1.5 * there * rose.sample(cathedralSmooth, at, level(blur)).rgb;
}

// A pattern of two kinds of stone, as much of either as a pixel has in it.
static float cathedralChecker(float2 p, float2 dx, float2 dy) {
    float2 w = max(fabs(dx), fabs(dy)) + 0.002;
    float2 i = 2.0 * (fabs(fract((p - 0.5 * w) * 0.5) - 0.5) - fabs(fract((p + 0.5 * w) * 0.5) - 0.5)) / w;
    return 0.5 - 0.5 * i.x * i.y;
}

fragment float4 cathedralFloorFragment(CathedralStoneOut in [[stage_in]],
                                       constant VizUniforms& u [[buffer(0)]],
                                       constant CathedralFrame& f [[buffer(3)]],
                                       texture2d<float> light [[texture(0)]],
                                       texture2d<float> masonry [[texture(1)]],
                                       texture3d<float> air [[texture(2)]],
                                       texture2d<float> rose [[texture(3)]]) {
    float2 uv = in.position.xy / u.resolution;
    float depth = 1.0 / in.position.w;
    float2 plan = float2(in.place.x, in.cut.y);
    float2 dx = dfdx(in.place.xz), dy = dfdy(in.place.xz);
    // Slabs that lie across, in a frame between the piers.
    float2 d = float2(plan.x + plan.y, plan.x - plan.y) / 1.5;
    float2 ddx_ = float2(dx.x + dx.y, dx.x - dx.y) / 1.5, ddy_ = float2(dy.x + dy.y, dy.x - dy.y) / 1.5;
    float dark = cathedralChecker(d, ddx_, ddy_);
    float edge = fabs(plan.x) - 4.0, soft = 0.7 * (fabs(dx.x) + fabs(dy.x)) + 0.004;
    float frame = smoothstep(-soft, soft, edge);
    float line = smoothstep(-soft, soft, 0.12 - fabs(edge)) * min(1.0, 0.24 / soft);
    dark = mix(mix(dark, 0.25, frame), 1.0, line);
    float4 cut = masonry.sample(cathedralTiles, in.cut / 4.0);
    float3 stone = mix(float3(0.46, 0.41, 0.35), float3(0.13, 0.12, 0.125), dark) * (0.55 + 0.8 * cut.r);
    float3 lit = 0.0;
    for (int row = 0; row < 3; row++) {
        for (float side = -1.0; side < 2.0; side += 2.0) {
            float toward = cathedralSun(row, side).y;
            lit += cathedralBeam(light, f, row, side, in.place, 0.0)
                 * (toward * 2.2 * cathedralGain(f, side));
        }
    }
    lit += cathedralRoseBeam(rose, f, in.place, 0.0) * 0.9;
    lit = in.soft + cathedralHeld(u, f, lit * 0.4, in.place) / 0.4;
    lit *= 1.0 + 1.2 * cathedralRing(f, in.place.z / kBay);
    float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    float3 way = normalize(in.place - cathedralPlace(u, f, ndc, depth * 0.96));
    float3 up = way * float3(1.0, -1.0, 1.0);
    float shine = 0.05 + 0.80 * pow(saturate(1.0 - fabs(way.y)), 5.0);
    float3 mirror = cathedralMirror(light, f, in.place, up, 0.03);
    mirror += cathedralMirrorRose(rose, f, in.place);
    float3 color = stone * lit + mirror * shine * (0.7 + 0.6 * cut.r) * 0.9;
    color = cathedralFaded(color, light, f, in.place.z);
    float4 haze = cathedralAir(air, uv, depth);
    return float4(color * haze.a + haze.rgb, 1.0);
}

// ---- The glass

struct CathedralGlassOut {
    float4 position [[position]];
    float3 place;
    float2 at;        // in the window
    float row [[center_no_perspective]];
    float number [[center_no_perspective]];
};

vertex CathedralGlassOut cathedralGlassVertex(uint id [[vertex_id]], uint instance [[instance_id]],
                                              constant VizUniforms& u [[buffer(0)]],
                                              constant CathedralFrame& f [[buffer(3)]]) {
    uint window = instance & 7u;  // four on either side
    float side = window < 4u ? 1.0 : -1.0;
    uint which = window & 3u;
    int row = which == 0u ? 0 : which == 3u ? 2 : 1;
    float bay = float(instance >> 3u);
    float2 corner = float2(float(id & 1u), float(id >> 1u));
    float middle = 0.5 * kBay + (row == 1 ? (which == 1u ? -kPair : kPair) : 0.0);
    float z = (2.0 * corner.x - 1.0) * (kHalf[row] + 0.05);
    float y = mix(kSill[row] - 0.1, kTop[row] + 0.05, corner.y);
    CathedralGlassOut out;
    out.place = float3(side * kGlass[row], y, middle + z + (bay - f.along) * kBay);
    out.position = cathedralProject(u, f, out.place);
    out.at = float2(z, y);
    out.row = float(row);
    out.number = bay * 8.0 + float(row * 2) + (which == 2u ? 1.0 : 0.0);
    return out;
}

fragment float4 cathedralGlassFragment(CathedralGlassOut in [[stage_in]],
                                       constant VizUniforms& u [[buffer(0)]],
                                       constant CathedralFrame& f [[buffer(3)]],
                                       texture2d<float> play [[texture(0)]],
                                       texture3d<float> air [[texture(2)]],
                                       texture2d<float> light [[texture(1)]]) {
    int row = int(in.row + 0.5);
    float2 p = float2(in.at.x, (in.at.y - kHead[row]) / kStretch[row]);
    float size = max(length(dfdx(in.at)), length(dfdy(in.at)));
    uint window = uint(in.number + 0.5);
    float bay = float(window >> 3u);
    int which = int(window & 1u), name = cathedralBay(f, bay);
    uint number = cathedralNumber(name, row, which);
    float is = cathedralTurned(f, number, bay + 0.5 - f.along);
    CathedralPane pane = cathedralWindow(u, f, row, p, size, number, is);
    // Those that throw a shaft of light are the brighter ones.
    float r = scatter(number ^ 0x9e3779b9u);
    float sky = row == 0 ? 0.7 + 0.6 * r : (cathedralIsSunny(name, row) ? 1.1 : 0.65) + 0.2 * r;
    float ahead = in.place.z / kBay;
    float level = cathedralShine(u, f, play, cathedralPitch(row, in.at.y), max(ahead, 0.0) / kPace, ahead)
                * sky * cathedralNight(f, ahead);
    float3 color = cathedralHeld(u, f, pane.color * (pane.open * level), in.place);
    // As bright as a color can be without turning white. The glow around it says the rest.
    float most = max(max(color.r, color.g), max(color.b, 1e-3));
    color *= 2.0 * (1.0 - exp(-most / 2.0)) / most;
    // The bars are round, and what light there is in the nave falls on them from below.
    float round = saturate(-pane.stone / 0.07);
    float2 lean = normalize(float2(dfdx(pane.stone), dfdy(pane.stone)) + 1e-6);
    float3 dim = cathedralGlow(light, f, row, in.place.z);
    dim = mix(dim, float3(dot(dim, float3(0.3, 0.5, 0.2))), 0.5);
    color += (1.0 - pane.open) * dim * (0.10 + 0.10 * round + 0.10 * (1.0 - round) * lean.y);
    color = cathedralFaded(color, light, f, in.place.z);
    float2 uv = in.position.xy / u.resolution;
    float4 haze = cathedralAir(air, uv, 1.0 / in.position.w);
    return float4(color * haze.a + haze.rgb, 1.0);
}

struct CathedralRoseOut {
    float4 position [[position]];
    float3 place;
    float2 at;
};

vertex CathedralRoseOut cathedralRoseVertex(uint id [[vertex_id]],
                                            constant VizUniforms& u [[buffer(0)]],
                                            constant CathedralFrame& f [[buffer(3)]]) {
    CathedralRoseOut out;
    out.at = kRoseEdge * (float2(float(id & 1u), float(id >> 1u)) * 2.0 - 1.0);
    out.place = float3(out.at.x * kRoseWide, kRoseHigh + out.at.y * kRoseWide,
                       (f.roseAt - f.along) * kBay + kRoseGlass);
    out.position = cathedralProject(u, f, out.place);
    return out;
}

fragment float4 cathedralRoseFragment(CathedralRoseOut in [[stage_in]],
                                      constant VizUniforms& u [[buffer(0)]],
                                      constant CathedralFrame& f [[buffer(3)]],
                                      texture2d<float> play [[texture(0)]],
                                      texture2d<float> light [[texture(1)]],
                                      texture3d<float> air [[texture(2)]]) {
    if (length(in.at) > kRoseEdge) { discard_fragment(); }
    float size = max(length(dfdx(in.at)), length(dfdy(in.at))), pitch, ago;
    CathedralPane pane = cathedralRose(u, f, in.at, size, pitch, ago);
    // The hand only comes by once in four beats, and after it a petal gets darker until then. Before a Drop
    // that is known ahead, it is what is left at the end of the dark nave.
    float level = cathedralShine(u, f, play, pitch, ago, in.place.z / kBay) * mix(2.0, 0.9, ago / 4.0);
    float3 color = cathedralHeld(u, f, pane.color * (pane.open * level), in.place);
    float most = max(max(color.r, color.g), max(color.b, 1e-3));
    color *= 2.0 * (1.0 - exp(-most / 2.0)) / most;
    float3 dim = cathedralGlow(light, f, 1, in.place.z);
    color += (1.0 - pane.open) * dot(dim, float3(0.3, 0.5, 0.2))
           * (0.10 + 0.12 * saturate(-pane.stone / 0.02));
    color = cathedralFaded(color, light, f, in.place.z);
    float4 haze = cathedralAir(air, in.position.xy / u.resolution, 1.0 / in.position.w);
    return float4(color * haze.a + haze.rgb, 1.0);
}

// ---- The far end

// Behind everything else there is only air, and light in it.
vertex float4 cathedralEndVertex(uint id [[vertex_id]]) {
    float2 p = float2(float((id << 1u) & 2u), float(id & 2u));
    return float4(p * 2.0 - 1.0, 0.0, 1.0);
}

fragment float4 cathedralEndFragment(float4 position [[position]],
                                     constant VizUniforms& u [[buffer(0)]],
                                     constant CathedralFrame& f [[buffer(3)]],
                                     texture2d<float> light [[texture(1)]],
                                     texture3d<float> air [[texture(2)]]) {
    float4 haze = cathedralAir(air, position.xy / u.resolution, kAirFar);
    return float4(cathedralFarLight(light, f) * haze.a + haze.rgb, 1.0);
}

// ---- The dust

struct CathedralDustOut {
    float4 position [[position]];
    float2 at;
    float3 color [[center_no_perspective]];
};

// Grains of dust, which only show where light falls on them. They stand still in the nave but for a slow turn
// in the air, and those that the camera has passed come back far ahead of it.
vertex CathedralDustOut cathedralDustVertex(uint id [[vertex_id]], uint grain [[instance_id]],
                                            constant VizUniforms& u [[buffer(0)]],
                                            constant CathedralFrame& f [[buffer(3)]],
                                            texture2d<float> light [[texture(0)]],
                                            texture3d<float> air [[texture(2)]],
                                            texture2d<float> rose [[texture(3)]]) {
    uint n = grain * 4u;
    float4 r = float4(scatter(n), scatter(n + 1u), scatter(n + 2u), scatter(n + 3u));
    float4 spin = f.drift * 6.2831853 / 4096.0 * floor(60.0 + 140.0 * r.yzwx) + 6.2831853 * r.zwxy;
    float way = (fmod(f.bay, float(kDustBays)) + f.along) / float(kDustBays);
    float3 p = float3(4.9 * (2.0 * r.x - 1.0), 0.3 + 25.0 * r.y, fract(r.z - way) * float(kDustBays) * kBay);
    p += float3(0.30, 0.45, 0.30) * sin(spin.xyz) + 0.10 * cos(2.0 * spin.yzx);
    float4 position = cathedralProject(u, f, p);
    float depth = max(position.w, 0.1), tall = u.resolution.y;
    // As large as it is, but never less than a pixel and a bit.
    float real = 0.006 * (0.6 + 0.9 * r.w) * f.eye.w / depth * 0.5 * tall;
    float radius = clamp(real, 1.1, 0.004 * tall + 1.0);
    float3 look = normalize(p - float3(f.eye.x, f.eye.y, 0.0)), lit = 0.0;
    for (int row = 0; row < 3; row++) {
        for (float side = -1.0; side < 2.0; side += 2.0) {
            float phase = 0.35 + 1.3 * pow(saturate(0.5 + 0.5 * dot(look, cathedralSun(row, side))), 3.0);
            lit += cathedralBeam(light, f, row, side, p, 0.0) * (phase * cathedralGain(f, side));
        }
    }
    lit += cathedralRoseBeam(rose, f, p, 0.0);
    float2 uv = 0.5 + 0.5 * float2(position.x, -position.y) / depth;
    float seen = smoothstep(1.0, 3.0, position.w) * smoothstep(1.0, 0.75, p.z / (float(kDustBays) * kBay));
    CathedralDustOut out;
    out.at = float2(float(id & 1u), float(id >> 1u)) * 2.0 - 1.0;
    out.position = position;
    out.position.xy += out.at * radius * 2.0 / u.resolution * depth;
    out.color = lit * (seen * u.p[kCathedralHaze] * min(1.0, real * real / (radius * radius) + 0.15) * 5.0
                       * cathedralAir(air, uv, depth).a);
    return out;
}

fragment float4 cathedralDustFragment(CathedralDustOut in [[stage_in]]) {
    float r = dot(in.at, in.at);
    return float4(in.color * saturate(1.0 - r) * exp(-1.5 * r), 0.0);
}

// ---- The air

// Dust in the light. For every column of the picture it goes from the camera into the distance and adds up
// what the air has sent back so far, so whatever is drawn later only has to look up how far away it is.
kernel void cathedralAirKernel(uint2 at [[thread_position_in_grid]],
                               constant VizUniforms& u [[buffer(0)]],
                               constant CathedralFrame& f [[buffer(3)]],
                               texture2d<float> light [[texture(0)]],
                               texture3d<float, access::write> air [[texture(1)]],
                               texture2d<float> rose [[texture(3)]]) {
    float3 size = float3(air.get_width(), air.get_height(), air.get_depth());
    float2 uv = (float2(at) + 0.5) / size.xy;
    float2 ndc = float2(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0);
    float3 eye = cathedralPlace(u, f, ndc, 0.0);
    float4 sum = float4(0.0, 0.0, 0.0, 1.0);
    float before = 0.0;
    air.write(sum, uint3(at, 0));
    for (uint slice = 1; slice < uint(size.z); slice++) {
        // The middle of the texel is what a lookup for exactly this depth finds.
        float depth = kAirNear * pow(kAirFar / kAirNear, (float(slice) + 0.5) / size.z);
        float3 p = cathedralPlace(u, f, ndc, 0.5 * (before + depth));
        float step = depth - before;
        float wide = 0.5 * step * 0.35 + depth * 0.004;
        float3 way = normalize(p - eye);
        float3 glow = 0.0;
        if (p.y > 0.0) {
            for (int row = 0; row < 3; row++) {
                for (float side = -1.0; side < 2.0; side += 2.0) {
                    float toward = dot(way, cathedralSun(row, side));
                    float g = 0.55, phase = (1.0 - g * g) / pow(1.0 + g * g - 2.0 * g * toward, 1.5);
                    glow += cathedralBeam(light, f, row, side, p, wide) * (phase * cathedralGain(f, side));
                }
            }
            // Less than its due, because one looks right into it.
            glow += cathedralRoseBeam(rose, f, p, wide) * 0.9;
            glow += 0.05 * (cathedralGlow(light, f, 0, p.z) + cathedralGlow(light, f, 1, p.z)
                           + cathedralGlow(light, f, 2, p.z));
        }
        float thick = 0.010 * u.p[kCathedralHaze] * mix(0.55, 1.0, f.glow) * (1.0 - 0.4 * f.dark);
        float keeps = exp(-thick * step);
        sum.rgb += sum.a * (1.0 - keeps) * glow * 3.0;
        sum.a *= keeps;
        before = depth;
        air.write(sum, uint3(at, slice));
    }
}

// ---- Once

// How light the masonry is at a place, how high, and how deep a joint, for four by four meters of it.
static float3 cathedralCut(float2 p) {
    p = fract(p);
    float2 q = p * float2(4.0, 8.0);
    float course = floor(q.y);
    q.x += scatter(uint(course));
    float2 stone = floor(q), inside = q - stone;
    float number = scatter(int2(int(stone.x) & 3, int(stone.y)));
    float2 joint = min(inside, 1.0 - inside) * float2(1.0, 0.5);
    float to = min(joint.x, joint.y);
    float line = smoothstep(0.002, 0.012, to);
    float grain = 0.0, rough = 0.0, amplitude = 0.5;
    int period = 8;
    for (int i = 0; i < 7; i++) {
        float2 g = p * float(period), cell = floor(g), w = g - cell;
        w = w * w * (3.0 - 2.0 * w);
        int2 c = int2(cell), m = int2(period - 1);
        float a = scatter((c & m) + i * 101), b = scatter(((c + int2(1, 0)) & m) + i * 101);
        float d = scatter(((c + int2(0, 1)) & m) + i * 101), e = scatter(((c + 1) & m) + i * 101);
        float here = mix(mix(a, b, w.x), mix(d, e, w.x), w.y) - 0.5;
        grain += amplitude * here;
        if (i > 2) { rough += amplitude * here; }
        period *= 2;
        amplitude *= 0.66;
    }
    float tone = (0.44 + 0.30 * (number - 0.5) + 0.50 * grain) * mix(0.66, 1.0, line);
    // The edges of a stone are worn round.
    float height = 0.011 * smoothstep(0.0, 0.03, to) + 0.050 * rough + 0.004 * number;
    return float3(tone, height, line);
}

// The masonry: how light it is, its slope both ways and the joints.
kernel void cathedralMasonry(uint2 at [[thread_position_in_grid]],
                             texture2d<float, access::write> masonry [[texture(0)]]) {
    float size = float(masonry.get_width());
    float2 p = (float2(at) + 0.5) / size;
    float3 here = cathedralCut(p);
    float texel = 4.0 / size;
    float right = cathedralCut(p + float2(1.0 / size, 0.0)).y;
    float above = cathedralCut(p + float2(0.0, 1.0 / size)).y;
    float2 slope = (float2(right, above) - here.y) / texel;
    masonry.write(float4(saturate(here.x), saturate(0.5 + 0.5 * slope), here.z), at);
}

// What a corner sees of the windows. The rays meet a simpler church than the one that is drawn: walls with
// holes, round piers and the ceiling. Gives the row of windows, on the side that the ray goes to, or 3 for
// stone, and how far the ray gets.
static int cathedralSee(float3 p, float3 way, thread float& gone) {
    float side = way.x >= 0.0 ? 1.0 : -1.0;
    float x = p.x * side, run = max(fabs(way.x), 1e-4);
    float ground = way.y < 0.0 ? p.y / -way.y : 1e6;
    auto inBay = [](float z) { return z - kBay * floor(z / kBay) - 0.5 * kBay; };
    auto isIn = [&](int row, float3 q) {
        float z = inBay(q.z);
        if (row == 1) { z = fabs(z) - kPair; }
        float2 at = float2(z, (q.y - kHead[row]) / kStretch[row]);
        return q.y > kSill[row] && cathedralArch(at, kHalf[row]) > 0.0;
    };
    auto isArcade = [&](float3 q) {
        return cathedralArch(float2(inBay(q.z), q.y - kArcade.x), kArcade.y) > 0.0;
    };
    if (x < -kWide - 0.1) {
        gone = (-kWide - x) / run;
        if (gone > ground) { gone = ground; return 3; }
        if (!isArcade(p + way * gone)) { return 3; }
    }
    if (x < kWide) {
        float t = (kWide - x) / run;
        // The ceiling, in a few places on the way there.
        for (int i = 1; i <= 8; i++) {
            gone = t * float(i) / 8.0;
            float3 q = p + way * gone;
            float across = min(fabs(q.x) / kWide, fabs(inBay(q.z)) / (0.5 * kBay));
            float far = 1.0 + saturate(across);
            if (q.y > kSpring + kRise * sqrt(max(4.0 - far * far, 0.0)) / 1.7320508 + 0.15) { return 3; }
        }
        if (t > ground) { gone = ground; return 3; }
        float3 q = p + way * t;
        gone = t;
        if (q.y > 17.0) { return isIn(2, q) ? 2 : 3; }
        if (q.y > 12.3) { return isIn(1, q) ? 1 : 3; }
        if (!isArcade(q)) { return 3; }
    } else if (x < kWide + 1.0 && p.y > 12.3) {
        int row = p.y > 17.0 ? 2 : 1;
        gone = max(kGlass[row] - x, 0.0) / run;
        return isIn(row, p + way * gone) ? row : 3;
    }
    // Past the piers.
    float2 axis = float2(kWide + 0.5 * kWall, 0.0);
    float2 from = float2(x, p.z), dir = float2(way.x * side, way.z);
    axis.y = kBay * round((from.y + dir.y * (axis.x - from.x) / run) / kBay);
    float2 to = axis - from;
    float along = dot(to, dir) / dot(dir, dir);
    if (along > 0.0 && length(to) > 1.25 && length(to - dir * along) < 0.85
        && p.y + way.y * along < kArcade.x) {
        gone = along;
        return 3;
    }
    gone = ((x < kOuter ? kOuter : kGlass[0]) - x) / run;
    if (gone > ground) { gone = ground; return 3; }
    return isIn(0, p + way * gone) ? 0 : 3;
}

kernel void cathedralSightKernel(uint id [[thread_position_in_grid]],
                                 constant CathedralCorner* corners [[buffer(0)]],
                                 device CathedralSight* sights [[buffer(1)]]) {
    float3 normal = float3(corners[id].normal);
    float3 p = float3(corners[id].place) + normal * 0.06;
    // What stands before the wall has its back edges in it, and from there they would see the windows of the
    // aisle.
    if (fabs(p.x) > kWide && fabs(p.x) < kWide + 0.1) { p.x = sign(p.x) * (kWide - 0.001); }
    float3 side = normalize(cross(normal, fabs(normal.y) < 0.9 ? float3(0, 1, 0) : float3(1, 0, 0)));
    float3 up = cross(normal, side);
    float own[4] = {0, 0, 0, 0}, other[4] = {0, 0, 0, 0};
    float open = 0.0;
    const int rays = 256;
    for (int i = 0; i < rays; i++) {
        float r = sqrt((float(i) + 0.5) / float(rays)), turn = float(i) * 2.39996323;
        float3 way = side * (r * cos(turn)) + up * (r * sin(turn)) + normal * sqrt(max(1.0 - r * r, 0.0));
        float gone = 0.0;
        int seen = cathedralSee(p, way, gone);
        if (way.x >= 0.0) { own[seen] += 1.0; } else { other[seen] += 1.0; }
        open += seen < 3 ? 1.0 : saturate(gone / 2.5);
    }
    CathedralSight sight;
    sight.own = half4(own[0], own[1], own[2], own[3] + other[3]) / float(rays);
    sight.other = half4(other[0], other[1], other[2], open) / float(rays);
    sights[id] = sight;
}
