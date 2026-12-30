#!/usr/bin/env python3
"""Writes the Demo Track, `Synesthia/Resources/DemoLoop.m4a`, and what is true about it,
`SynesthiaTests/Songs/demo-truth.json`.

It is the first thing a new user and Apple's reviewer see and hear, and it needs no permission. Every sound
in it is worked out below from sines, saws and noise, so nobody else has a right to any of it.

64 bars at 126 BPM in A minor, two minutes and two seconds. It loops. Whatever still rings at the end is heard
at the beginning, and the last chord leads to the first. The hook comes four times: from far away in the intro,
in the open in the first Drop, slowly on an electric piano in the break, and in the second Drop over chords that
climb instead of falling. The kick and the bass stay out of both Builds, because a Drop is where the bass comes
back.

    make demo-track                                     # writes both, and the song's Song Map
    python3 scripts/make_demo_loop.py                   # without the map
    python3 scripts/make_demo_loop.py --stems <folder>  # every part by itself, as WAV, to mix or to look at

After a change to the music only the first will do. The app takes whatever map lies next to the song, and the
old one has the beats and Drops of the old song.

Every run gives the same samples and the same file, but for a bit that Apple's encoder sometimes gets different.
This script takes about a minute and wants nothing but the standard library. The map also wants uv.
"""

import argparse
import json
import math
import multiprocessing
import os
import random
import struct
import subprocess
import tempfile
import wave
from array import array
from functools import lru_cache

RATE = 44100
# A sixteenth at 126 BPM. Every beat and bar line falls on a whole sample, and so does the end of the loop.
STEP = 5250
BEAT = 4 * STEP
BAR = 4 * BEAT
# Every second sixteenth comes this many samples late.
SWING = 520

FORM = (
    ("intro", 4),
    ("verse", 8),
    ("build", 4),
    ("drop", 8),
    ("break", 8),
    ("build", 8),
    ("drop", 8),
    ("peak", 8),
    ("end", 8),
)
BARS = sum(bars for _, bars in FORM)
LENGTH = BARS * BAR
# The first bar of each.
INTRO, VERSE, BUILD_1, DROP_1, BREAK, BUILD_2, DROP_2, PEAK, END = (
    sum(bars for _, bars in FORM[:i]) for i in range(len(FORM))
)

# --- The music -----------------------------------------------------------------------------------

# From low to high. The bass has its own line. Most neighbors move by a step or two, but from E to Am everything
# climbs a fourth. That is how the last chord of the song leads into the first.
CHORDS = {
    "Am": "A3 C4 E4 G4",
    "G": "G3 B3 D4 G4",
    "F": "F3 A3 C4 E4",
    # Where the tune has an F, an E right under it would rub.
    "F9": "F3 A3 C4 G4",
    "Dm": "F3 A3 C4 D4",
    "Em": "E3 G3 B3 D4",
    "E": "E3 G#3 B3 D4",
    "Esus": "E3 A3 B3 D4",
    "C": "G3 C4 E4 G4",
    "Csus": "G3 C4 F4 G4",
    "C/E": "G3 C4 D4 G4",
}
ROOTS = {"Am": "A1", "G": "G1", "F": "F1", "F9": "F1", "Dm": "D2", "Em": "E1", "E": "E1", "Esus": "E1"}
ROOTS |= {"C": "C2", "Csus": "C2", "C/E": "E1"}

FALLING = "Am | G | F | Dm:8 E:8 | Am | G | F | Dm:8 E:8"
# One chord a bar unless there are more, which then say how many sixteenths they last.
HARMONY = (
    "Am | G | F | Dm:8 Em:8",  # intro
    "Am | Am | F | F | C/E | C/E | G | G",  # verse
    "Dm | Em | F9 | E",  # build
    FALLING,  # drop
    "F9 | C/E | Dm | Am | F9 | C/E | Dm | G",  # break
    "Dm | Dm | Em | Em | F9 | G | Esus | E",  # build
    "F | G | Am | Csus:6 C:10 | F | G | Am | Dm:8 E:8",  # drop
    FALLING,  # peak
    "F9 | F9 | Am | Am | Dm | Dm | Esus | E",  # end
)

# A note and how many sixteenths it lasts. "-" is a rest.
HOOK = """
    E5:3 A5:3 G5:2 E5:3 D5:3 E5:2 | D5:3 G5:3 E5:6 -:2 C5:2 | C5:3 A5:3 G5:2 E5:3 D5:3 C5:2 | D5:3 F5:3 E5:8 -:2 |
    E5:3 A5:3 G5:2 E5:3 D5:3 E5:2 | G5:3 B5:3 A5:6 -:2 G5:2 | A5:3 C6:3 B5:2 A5:3 G5:3 E5:2 | F5:3 E5:3 D5:2 E5:4 G#5:4
"""
# A second voice under it for the peak.
SECOND_VOICE = """
    C5:3 E5:3 E5:2 C5:3 A4:3 C5:2 | B4:3 D5:3 B4:6 -:2 A4:2 | A4:3 E5:3 E5:2 C5:3 A4:3 A4:2 | A4:3 D5:3 A4:2 B4:6 -:2 |
    C5:3 E5:3 E5:2 C5:3 A4:3 C5:2 | D5:3 G5:3 E5:6 -:2 E5:2 | E5:3 A5:3 G5:2 E5:3 E5:3 C5:2 | D5:3 C5:3 A4:2 B4:4 E5:4
"""
# Low and out of the way, and it already has the step up that the hook begins with.
VERSE_TUNE = """
    -:6 E4:2 A4:4 B4:2 C5:2 | B4:6 G4:6 -:4 | -:6 E4:2 A4:4 B4:2 C5:2 | E5:6 C5:6 -:4 |
    -:6 E4:2 G4:4 A4:2 B4:2 | C5:6 G4:6 -:4 | -:6 D5:2 B4:4 A4:2 G4:2 | A4:6 B4:6 -:4
"""
# That step over and over, higher with every chord and faster toward the end. The second time it takes twice as
# long and gets further.
FIRST_CLIMB = """
    D5:3 A5:3 F5:2 A4:3 D5:3 F5:2 | E5:3 B5:3 G5:2 B4:3 E5:3 G5:2 | F5:3 C6:3 A5:2 F5:3 C6:3 A5:2 |
    G#5:2 B5:2 G#5:2 B5:2 E5:1 G#5:1 B5:1 E5:1 -:4
"""
SECOND_CLIMB = """
    D5:3 A5:3 F5:2 A4:3 D5:3 F5:2 | D5:3 A5:3 F5:2 D5:3 A5:3 F5:2 |
    E5:3 B5:3 G5:2 B4:3 E5:3 G5:2 | E5:3 B5:3 G5:2 E5:3 B5:3 G5:2 |
    F5:3 C6:3 A5:2 F5:3 C6:3 A5:2 | G5:3 D6:3 B5:2 G5:3 D6:3 B5:2 | A5:2 B5:2 E6:2 B5:2 A5:2 B5:2 E6:2 B5:2 |
    G#5:1 B5:1 E6:1 B5:1 G#5:1 B5:1 E6:1 B5:1 G#5:1 B5:1 E6:1 B5:1 -:4
"""
# The hook at half its speed.
BREAK_TUNE = """
    E5:6 A5:6 G5:4 | E5:6 D5:6 E5:4 | F5:6 A5:6 G5:4 | E5:12 -:4 |
    C5:6 A5:6 G5:4 | G5:6 E5:6 D5:4 | F5:8 E5:4 D5:4 | B4:10 -:6
"""
# Only its question. The intro has the answer.
END_TUNE = """
    E5:3 A5:3 G5:6 -:4 | -:16 | E5:3 A5:3 G5:6 -:4 | -:16 | D5:3 A5:3 F5:6 -:4 | -:16 | E5:3 A5:3 B4:6 -:4 | -:16
"""

# A bar is sixteen characters. In the bass a number is that many steps of the scale above the root, so 7 is the
# octave, "-" holds the note and "." is silence. The kick has the beats, and the bass answers between them.
BASS = {
    "intro": "................ ................ ..0-......0-.... ..0-......0-4-6-",
    "verse": """
        ..0-..07..0-.... ..0-..07..0-4-7- ..0-..07..0-.... ..0-..07..00..4-
        ..0-..07..0-.... ..0-..07..0-5-7- ..0-..07..0-.... ..0-..07..4-....
    """,
    "drop": """
        0--0--7-..00--4- 0--0--0---0-4-6- 0--0--7-..00--4- 0--0--0-0--0--7-
        0--0--7-..00--4- 0--0--0---0-4-6- 0--0--7-..00--4- 0--0--7-0.......
    """,
    "peak": """
        0--0--7-..00-74- 0--0--0---7-4-6- 0--0--7-0.00--47 0--0--0-0--0-77-
        0--0--7-..00-74- 0--0--0---7-4-6- 0--0--7-0.00--47 0--0--7-0..0....
    """,
    "end": """
        ..0-..07..0-.... ..0-..07..0-4-7- ..0-..07..0-.... ..0-..07..00..4-
        ..0-..07..0-.... ..0-..07..0-4-7- ..0-......0-.... ..0-......0.....
    """,
}
# In the drums a number is how hard, and "-" is a bar without any. Bars repeat until the part is over.
DRUMS = {
    "intro": """
        kick   9...9...9...9...
        clap   -                -                ....8.......8... ....9.......9...
        snare  -                -                -                ..............24
        hat    ..5...5...5...5. ..5...5...5...5. ..6.3.6...6.3.64 ..6.3.6...6.3.64
        shaker -                -                4354335443543354 4354335443543354
        rim    -                ...6..6....6..4. ...6..6....6..4. ...6..6....6..4.
    """,
    "verse": """
        kick   9...9...9...9... 9...9...9...9... 9...9...9...9... 9...9...9...9..5
        kick   9...9...9...9... 9...9...9...9... 9...9...9...9... 9...9...9.......
        clap   ....9.......9...
        snare  .......2.2...... .......2......2. .......2.2...... .......2......2.
        snare  .......2.2...... .......2......2. .......2.2...... ........3.45.678
        hat    6.3764.36.3764.3 6.3764.36.3764.3 6.3764.36.3764.3 6.3764.36.3.6466
        open   ..............5. ..............5. ..............5. ..............5.
        open   ......5.......5. ......5.......5. ......5.......5. ......5.......5.
        shaker -                -                -                -
        shaker 4354335443543354 4354335443543354 4354335443543354 4354335443543354
        conga  .......5..4..... ...4......6.4...
        tumba  ..............7. .......4......7.
        rim    ...6..6....6..4.
    """,
    "drop": """
        kick   9...9...9...9... 9...9...9...9... 9...9...9...9... 9...9...9...9.6.
        kick   9...9...9...9... 9...9...9...9... 9...9...9...9... 9...9...9.......
        clap   ....9.......9... ....9.......9... ....9.......9... ....9.......9...
        clap   ....9.......9... ....9.......9... ....9.......9... ....9...........
        snare  .......3.2...... .......3..2...2. .......3.2...... .......3..2...2.
        snare  .......3.2...... .......3..2...2. .......3.2...... ..........57.789
        hat    6.3764.36.3764.3 6.3764.36.3764.3 6.3764.36.3764.3 6.3764.36.37....
        open   ..8...8...8...8. ..8...8...8...8. ..8...8...8...8. ..8...8...8.....
        shaker 4354335443543354
        conga  ..4....6..5..4.. ...5...4..6.5...
        tumba  .....5........7. ......5.......76
        tom    -                -                -                ............9999
    """,
    "break": """
        shaker -                4.3.4.3.4.3.4.3. 4.3.4.3.4.3.4.3. 4.3.4.3.4.3.4.3.
        shaker 5.4.5.4.5.4.5.4. 5.4.5.4.5.4.5.4. 5.4.5.4.5.4.5.4. 5.4.5.4.5.4.5.4.
        open   -                ..3...3...3...3. ..3...3...3...3. ..3...3...3...3.
        open   ..4...4...4...4. ..4...4...4...4. ..4...4...4...4. ..4...4...4...4.
    """,
    "peak": """
        kick   9...9...9...9... 9...9...9...9... 9...9...9...9... 9...9...9...9.66
        kick   9...9...9...9... 9...9...9...9... 9...9...9...9... 9...9...9..6....
        clap   ....9.......9... ....9.......9... ....9.......9... ....9.......9...
        clap   ....9.......9... ....9.......9... ....9.......9... ....9...........
        snare  .......3.2...... .......3..2...2. .......3.2...... .......3..2...2.
        snare  .......3.2...... .......3..2...2. .......3.2...... ........57.68899
        hat    6.3764.36.3764.3 6.3764.36.3764.3 6.3764.36.3764.3 6.3764.36.37....
        open   ..8...8...8...8. ..8...8...8...8. ..8...8...8...8. ..8...8...8.....
        ride   7.5.7.5.7.5.7.5.
        shaker 4354335443543354
        conga  ..4....6..5..4.. ...5...4..6.5...
        tumba  .....5........7. ......5.......76
        tom    -                -                -                ............9999
    """,
    "end": """
        kick   9...9...9...9... 9...9...9...9... 9...9...9...9... 9...9...9...9...
        kick   9...9...9...9... 9...9...9...9... 9...9...9...9... 9...9...9.......
        clap   ....9.......9... ....9.......9... ....9.......9... ....9.......9...
        clap   ....9.......9... ....9.......9... ....9.......9... ....9...........
        snare  .......2.2...... -                .......2.2...... -
        snare  .......2.2...... -                .......2.2...... ..........3.4567
        hat    6.3764.36.3764.3 6.3764.36.3764.3 6.3764.36.3764.3 6.3764.36.3764.3
        hat    ..6.3.6...6.3.64 ..6.3.6...6.3.64 ..6.3.6...6.3.64 ..6.3.6...6.3.64
        open   ......5.......5. ......5.......5. ......5.......5. ......5.......5.
        open   ......5.......5. ......5.......5. -                -
        shaker 4354335443543354 4354335443543354 4354335443543354 4354335443543354
        shaker 4354335443543354 4354335443543354 4354335443543354 -
        conga  .......5..4..... ...4......6.4... .......5..4..... ...4......6.4...
        conga  .......5..4..... ...4......6.4... -                -
        tumba  ..............7. .......4......7. ..............7. .......4......7.
        tumba  ..............7. .......4......7. -                -
        rim    ...6..6....6..4.
        tom    -                -                -                -
        tom    -                -                -                ............6666
    """,
}
# How hard the drums are played in each part.
FORCE = {"intro": 0.75, "verse": 0.82, "drop": 1, "break": 1, "peak": 1, "end": 0.82}

# --- Sounds --------------------------------------------------------------------------------------

NAMES = ("C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B")
TABLE = 2048


def frequency(note):
    name, octave = note[:-1], int(note[-1])
    return 440.0 * 2 ** ((NAMES.index(name) - 9) / 12 + octave - 4)


def fade(rate, n):
    """Falls to a third in `rate` seconds."""
    step = math.exp(-1 / (rate * RATE))
    value, out = 1.0, []
    for _ in range(n):
        out.append(value)
        value *= step
    return out


def times(a, b):
    return [x * y for x, y in zip(a, b)]


def mix(*parts):
    """Adds up (gain, sound) pairs of the same length."""
    out = [0.0] * len(parts[0][1])
    for gain, sound in parts:
        out = [x + gain * y for x, y in zip(out, sound)]
    return out


def edges(sound, attack, release):
    """Ramps at both ends, in seconds, so that nothing clicks."""
    a, r = max(1, int(attack * RATE)), max(1, int(release * RATE))
    for i in range(min(a, len(sound))):
        sound[i] *= i / a
    for i in range(min(r, len(sound))):
        sound[-1 - i] *= i / r
    return sound


def hiss(rng, n):
    return [rng.uniform(-1, 1) for _ in range(n)]


def sweep(x, cutoff, q=0.7, kind="low"):
    """A state variable filter (Andrew Simper's), 12 dB per octave. `cutoff` is in Hz, or a function of the
    seconds since the sound began."""
    out, one, two, k = [], 0.0, 0.0, 1 / q
    moving = callable(cutoff)
    for first in range(0, len(x), 32):
        if moving or first == 0:
            f = cutoff(first / RATE) if moving else cutoff
            g = math.tan(math.pi * min(f, 0.45 * RATE) / RATE)
            a = 1 / (1 + g * (g + k))
            b, c = g * a, g * g * a
        for v in x[first : first + 32]:
            v3 = v - two
            v1 = a * one + b * v3
            v2 = two + b * one + c * v3
            one, two = 2 * v1 - one, 2 * v2 - two
            out.append(v2 if kind == "low" else v1 if kind == "band" else v - k * v1 - v2)
    return out


@lru_cache(maxsize=None)
def saw_table(harmonics):
    """One period of a saw with so many harmonics, the last ones softened."""
    wave = [0.0] * TABLE
    sine = [math.sin(2 * math.pi * i / TABLE) for i in range(TABLE)]
    for h in range(1, harmonics + 1):
        x = h / (harmonics + 1)
        gain = 0.6 / h * math.sin(math.pi * x) / (math.pi * x)
        wave = [w + gain * sine[i * h % TABLE] for i, w in enumerate(wave)]
    return wave + wave[:1]


def saw(f, n, phase, cents=0.0, vibrato=0.0):
    """Vibrato is in cents too, and comes in after a fifth of a second."""
    f *= 2 ** (cents / 1200)
    table = saw_table(max(1, int(13000 / f)))
    p, out = phase * TABLE, []
    for first in range(0, n, 64):
        t = first / RATE
        bend = vibrato * min(1, max(0, t - 0.2) / 0.3) * math.sin(2 * math.pi * 5.2 * t)
        step = f * (1 + bend * 0.000578) * TABLE / RATE
        for _ in range(min(64, n - first)):
            i = int(p)
            out.append(table[i] + (table[i + 1] - table[i]) * (p - i))
            p += step
            if p >= TABLE:
                p -= TABLE
    return out


def sine(f, n):
    w = 2 * math.pi * f / RATE
    return [math.sin(w * i) for i in range(n)]


@lru_cache(maxsize=None)
def kick():
    n = int(0.36 * RATE)
    phase, body = 0.0, []
    for i in range(n):
        t = i / RATE
        phase += 2 * math.pi * (53 + 100 * math.exp(-t / 0.030) + 500 * math.exp(-t / 0.004)) / RATE
        body.append(math.tanh(1.7 * math.sin(phase)) * min(1, math.exp(-(t - 0.03) / 0.115)))
    # The click is what small speakers have left of it.
    click = sweep(times(hiss(random.Random(1), n), fade(0.004, n)), 2600, 0.8, "band")
    return edges(mix((1, body), (1.9, click)), 0.0003, 0.08)


@lru_cache(maxsize=None)
def clap(side):
    """Two sides with their own noise, so it is wide. Three hands, then the room."""
    n = int(0.28 * RATE)
    noise = hiss(random.Random(20 + side), n)
    shape = [0.0] * n
    for late, gain, rate in ((0, 0.9, 0.004), (0.010, 0.8, 0.004), (0.021, 1, 0.006), (0.024, 0.55, 0.06)):
        first = int(late * RATE)
        for i, v in enumerate(fade(rate, n - first)):
            shape[first + i] += gain * v
    return edges(sweep(sweep(times(noise, shape), 950, 0.9, "high"), 7500, 0.8), 0.0003, 0.05)


@lru_cache(maxsize=None)
def snare(variant=0):
    n = int(0.2 * RATE)
    noise = sweep(times(hiss(random.Random(30 + variant), n), fade(0.055, n)), 1800, kind="high")
    body = mix((1, sine(215, n)), (0.6, sine(342, n)))
    return edges(mix((0.55, noise), (0.35, times(body, fade(0.035, n)))), 0.0003, 0.05)


@lru_cache(maxsize=None)
def metal(seconds, ring, variant, low=7000):
    """Hats, the ride and the crash: noise and six squares that don't fit together."""
    n = int(seconds * RATE)
    rng = random.Random(40 + variant)
    out = hiss(rng, n)
    for f in (2 * 205.3, 2 * 304.4, 2 * 369.6, 2 * 522.7, 2 * 540.0, 2 * 800.0):
        step, p = f * rng.uniform(0.995, 1.005) / RATE, rng.random()
        out = [x + (0.28 if (p + step * i) % 1 < 0.5 else -0.28) for i, x in enumerate(out)]
    out = sweep(sweep(times(out, fade(ring, n)), low, 0.8, "high"), low * 0.8, kind="high")
    return edges(sweep(out, 12500), 0.0005, min(0.05, seconds / 4))


@lru_cache(maxsize=None)
def shaker(variant):
    n = int(0.09 * RATE)
    shape = [min(1, i / RATE / 0.016) * math.exp(-max(0, i / RATE - 0.016) / 0.022) for i in range(n)]
    return sweep(times(hiss(random.Random(60 + variant), n), shape), 6200, 1.3, "band")


@lru_cache(maxsize=None)
def drum(f, ring, bend=0.5, skin=0.12):
    """Congas and toms: a sine that falls onto its note, and the hand on the skin."""
    n = int(ring * 4 * RATE)
    phase, body = 0.0, []
    for i in range(n):
        phase += 2 * math.pi * f * (1 + bend * math.exp(-i / RATE / 0.018)) / RATE
        body.append(math.sin(phase))
    noise = sweep(times(hiss(random.Random(70 + int(f)), n), fade(0.006, n)), 2200, 0.8, "band")
    return edges(mix((1, times(body, fade(ring, n))), (skin * 6, noise)), 0.0005, ring)


@lru_cache(maxsize=None)
def rim():
    n = int(0.05 * RATE)
    body = mix((1, sine(1720, n)), (0.7, sine(2630, n)), (0.5, sine(520, n)))
    return edges(times(body, fade(0.007, n)), 0.0003, 0.02)


@lru_cache(maxsize=None)
def bass(f, steps, bright):
    """A sine for the weight and two saws for the bite. In the middle, both sides alike."""
    n = int(steps * STEP * 0.94)
    # Low roots don't come out of small speakers, so the saws have to carry the line there.
    bite = mix((0.6, saw(f, n, 0, -5)), (0.6, saw(f, n, 0.25, 6)), (0.35, saw(2 * f, n, 0.5)))
    bite = sweep(bite, lambda t: 140 + 1500 * bright * math.exp(-t / 0.085) + 320 * bright, 1.5)
    bite = sweep(bite, 110, kind="high")
    whole = [math.tanh(0.8 * a + 0.2 * b + 1.2 * c) for a, b, c in zip(sine(f, n), sine(2 * f, n), bite)]
    return edges(times(whole, [0.72 + 0.28 * v for v in fade(0.12, n)]), 0.004, 0.022)


def voices(notes, n, spread, seed):
    """Saws a little out of tune. One for each note is in the middle and the others are left or right, so that
    it is wide and nothing goes missing where both channels are mixed to one."""
    rng = random.Random(seed)
    middle = mix(*((0.5, saw(f, n, rng.random())) for f in notes))
    sides = []
    for side in (-1, 1):
        detuned = (0.3 * spread * side, -0.8 * spread * side)
        out = [(0.5, saw(f, n, rng.random(), cents)) for cents in detuned for f in notes]
        sides.append(mix((1, middle), *out))
    return sides


@lru_cache(maxsize=None)
def lead(f, steps, bright):
    n = int(steps * STEP * 0.97 + 0.05 * RATE)
    held = 9.0 if steps >= 4 else 0.0
    shape = [0.5 + 0.5 * v for v in fade(0.16, n)]
    middle = mix((0.55, saw(f, n, 0.13, 0, held)), (0.3, saw(f / 2, n, 0.37, 2, held)))
    sides = []
    for side in (-1, 1):
        out = mix((1, middle), (0.5, saw(f, n, 0.61 + side * 0.2, side * 9, held)))
        top = 700 + 5800 * bright
        out = sweep(out, lambda t: top + 6000 * bright * math.exp(-t / 0.13), 0.9)
        sides.append(edges(times(out, shape), 0.003, 0.06))
    return sides


@lru_cache(maxsize=None)
def octave(f, steps):
    """Nearly a sine, an octave above the hook. Soft in the first Drop, and fully there from bar 49."""
    n = int(steps * STEP * 0.9 + 0.05 * RATE)
    tone = mix((1, sine(2 * f, n)), (0.18, sine(4 * f, n)))
    return edges(times(tone, fade(0.22, n)), 0.004, 0.05)


@lru_cache(maxsize=None)
def keys(f, seconds, hard=1.0):
    """An electric piano in the way of the DX7: a sine bent by another, and a tine that is soon gone."""
    n = int(seconds * RATE)
    w = 2 * math.pi * f / RATE
    out = []
    for i in range(n):
        t = i / RATE
        bend = hard * (0.35 + 1.25 * math.exp(-t / 0.35))
        tine = 0.2 * hard * math.exp(-t / 0.06) * math.sin(w * i * 7 + 0.8 * math.sin(w * i))
        tone = math.sin(w * i + bend * math.sin(w * i)) + 0.25 * math.sin(2.003 * w * i)
        out.append((tone + tine) * math.exp(-t / 1.1))
    return edges(out, 0.002, 0.15)


@lru_cache(maxsize=None)
def glass(f):
    """Small and high, for the answers to the hook."""
    n = int(0.32 * RATE)
    parts = (1, 1, 0.075), (2.0, 0.35, 0.04), (3.01, 0.22, 0.025), (5.4, 0.1, 0.012)
    return edges(mix(*((g, times(sine(f * k, n), fade(ring, n))) for k, g, ring in parts)), 0.0015, 0.05)


@lru_cache(maxsize=None)
def pad(notes, steps, top, attack=0.08):
    """A chord of saws under a filter. It lasts a little longer than its bars, into the next one."""
    n = int(steps * STEP + 0.18 * RATE)
    return [edges(sweep(side, top, 0.6), attack, 0.24) for side in voices(notes, n, 11, len(notes) + steps)]


@lru_cache(maxsize=None)
def stab(notes, steps, bright):
    n = int(steps * STEP * 0.85 + 0.08 * RATE)
    sides = voices(notes, n, 14, 5)
    shape = fade(0.15, n)
    return [
        edges(times(sweep(side, lambda t: 500 + 5200 * bright * math.exp(-t / 0.09), 0.9), shape), 0.003, 0.06)
        for side in sides
    ]


@lru_cache(maxsize=None)
def choir(notes, steps):
    """The same saws through the mouth of somebody who sings "ah"."""
    n = int(steps * STEP + 0.3 * RATE)
    out = []
    for side in voices(notes, n, 16, 9):
        formants = ((0.16, 780, 6), (0.09, 1180, 8), (0.045, 2750, 10))
        out.append(edges(mix(*((g, sweep(side, f, q, "band")) for g, f, q in formants)), 0.2, 0.3))
    return out


def riser(steps, low, high, seed):
    """Noise that climbs, wide, and ends a beat before the Drop."""
    n, sides = int(steps * STEP), []
    for side in (0, 1):
        noise = hiss(random.Random(seed + side), n)
        climb = lambda t: low * (high / low) ** ((t * RATE / n) ** 1.3)
        out = sweep(noise, climb, 2.2, "band")
        sides.append(edges([v * (0.08 + 0.92 * (i / n) ** 2) for i, v in enumerate(out)], 0.05, 0.01))
    return sides


def faller(steps, seed):
    n, sides = int(steps * STEP), []
    for side in (0, 1):
        out = sweep(hiss(random.Random(seed + side), n), lambda t: 260 + 6500 * math.exp(-t / 0.7), 1.6, "band")
        sides.append(edges(times(out, fade(0.9, n)), 0.002, 0.3))
    return sides


# --- Rooms ---------------------------------------------------------------------------------------


class Part:
    """One track of the mix, two channels as long as the song. What is still ringing at the end goes on at
    the beginning, which is what makes the loop."""

    def __init__(self):
        self.sides = [array("d", bytes(8 * LENGTH)), array("d", bytes(8 * LENGTH))]

    def add(self, sound, first, gain=1.0, pan=0.0):
        """`sound` is one channel or two. `pan` goes from -1, left, to 1, right."""
        both = sound if len(sound) == 2 else (sound, sound)
        for channel, x, level in zip(self.sides, both, (min(1, 1 - pan), min(1, 1 + pan))):
            level *= gain
            done = 0
            while done < len(x):
                a = (first + done) % LENGTH
                piece = x[done : done + LENGTH - a]
                b = a + len(piece)
                channel[a:b] = array("d", [v + level * w for v, w in zip(channel[a:b], piece)])
                done += len(piece)

    def shape(self, gains):
        """Multiplies by a value for each sample."""
        self.sides = [array("d", [v * g for v, g in zip(side, gains)]) for side in self.sides]
        return self

    def filtered(self, cutoff, kind, q=0.7):
        """The filter has heard the end when it comes to the beginning."""
        before = RATE // 5
        self.sides = [
            array("d", sweep(side[-before:] + side, cutoff, q, kind)[before:]) for side in self.sides
        ]
        return self

    def brighter(self, above, gain):
        """More of everything over a frequency."""
        high = Part()
        high.sides = self.sides
        high.filtered(above, "high", 0.5)
        self.sides = [array("d", [v + gain * w for v, w in zip(a, b)]) for a, b in zip(self.sides, high.sides)]
        return self


def turned(channel, by):
    return channel[-by:] + channel[:-by]


def echo(part, steps, again):
    """Each repeat comes on the other side and is a little darker."""
    left, right = part.sides
    out = Part()
    for _ in range(5):
        left, right = (
            array("d", [again * (0.55 * a + 0.3 * b + 0.15 * c) for a, b, c in zip(x, turned(x, 1), turned(x, 2))])
            for x in (turned(right, steps * STEP), turned(left, steps * STEP))
        )
        out.sides = [array("d", [v + w for v, w in zip(a, b)]) for a, b in zip(out.sides, (left, right))]
    return out


def smeared(x, delay, g=0.62):
    """An allpass filter. It makes a small crowd of every click and leaves the tone alone."""
    out, waiting = [], [0.0] * delay
    for first in range(0, len(x), delay):
        piece = x[first : first + delay]
        heard = [w - g * v for v, w in zip(piece, waiting)]
        waiting = [v + g * y for v, y in zip(piece, heard)]
        out.extend(heard)
    return out


def room(part, seconds=1.9):
    """Twelve delay lines that feed each other. They get the last three seconds first, so the end of the song is
    still in the room when it begins again."""
    lengths = (1433, 1601, 1867, 2053, 2251, 2399, 2617, 2797, 3001, 3191, 3413, 3607)
    # It works in blocks, and none may be longer than a line, or the line would need samples that don't exist yet.
    size = min(lengths)
    lines = [array("d", bytes(8 * n)) for n in lengths]
    gains = [10 ** (-3 * n / RATE / seconds) for n in lengths]
    last = [0.0] * len(lines)
    before = 3 * RATE // size * size
    left, right = (side[-before:] + side for side in part.filtered(280, "high").sides)
    for delays in ((142, 151), (379, 353), (107, 113), (277, 293)):
        left, right = smeared(left, delays[0]), smeared(right, delays[1])
    out = [array("d"), array("d")]
    for first in range(0, len(left), size):
        fresh = left[first : first + size], right[first : first + size]
        count = len(fresh[0])
        heard = []
        for i, (line, gain) in enumerate(zip(lines, gains)):
            x = line[:count]
            shifted = array("d", [last[i]]) + x[:-1]
            last[i] = x[-1]
            heard.append([gain * (0.68 * a + 0.32 * b) for a, b in zip(x, shifted)])
        shared = [sum(values) / 6 for values in zip(*heard)]
        for i, x in enumerate(heard):
            sign = 0.5 if i % 4 < 2 else -0.5
            line = [v - s + sign * f for v, s, f in zip(x, shared, fresh[i % 2])]
            lines[i] = lines[i][count:] + array("d", line)
        for side in (0, 1):
            a, b, c, d, e, f = heard[side::2]
            out[side].extend([u - v + w - x + y - z for u, v, w, x, y, z in zip(a, b, c, d, e, f)])
    whole = Part()
    whole.sides = [side[before:] for side in out]
    return whole


# --- The score -----------------------------------------------------------------------------------


def at(bar, step=0.0):
    """The sample on which a step begins. What lies between two sixteenths swings along with them."""
    return int((16 * bar + step) * STEP + SWING * (1 - abs(step % 2 - 1)))


def seconds(bar, step=0):
    return (16 * bar + step) * STEP / RATE


def sections():
    """(name, first bar, number of bars) of each part."""
    first = 0
    for name, bars in FORM:
        yield name, first, bars
        first += bars


def tune(text):
    """(bar, step, how many sixteenths, frequency) of every note, bars counted from the first."""
    for bar, line in enumerate(text.split("|")):
        step = 0
        for word in line.split():
            note, length = word.split(":")
            if note != "-":
                yield bar, step, int(length), frequency(note)
            step += int(length)
        assert step == 16, f"{line.strip()} has {step} sixteenths"


def harmony():
    """[(chord, first step, how many sixteenths)] for every bar."""
    bars = []
    for line in " | ".join(HARMONY).split("|"):
        step, chords = 0, []
        for word in line.split():
            name, _, length = word.partition(":")
            chords.append((name, step, int(length or 16)))
            step += int(length or 16)
        assert step == 16, line
        bars.append(chords)
    assert len(bars) == BARS
    return bars


HARMONIES = harmony()


def chord_at(bar, step):
    return next(name for name, first, length in HARMONIES[bar] if first <= step < first + length)


def notes_of(chord, octaves=0):
    return tuple(frequency(note) * 2**octaves for note in CHORDS[chord].split())


def hits(wanted):
    """(bar, step, 0 to 1, name of the part) of every hit of one drum."""
    for name, first, bars in sections():
        lines = [line.split() for line in DRUMS.get(name, "").splitlines()]
        patterns = [bar for line in lines if line and line[0] == wanted for bar in line[1:]]
        for bar in range(bars if patterns else 0):
            pattern = patterns[bar % len(patterns)]
            assert len(pattern) in (1, 16), pattern
            for step, c in enumerate(pattern):
                if c.isdigit():
                    yield first + bar, step, int(c) / 9, name


def through_a_build(bar, step=0):
    """How far a Build has got, from 0 to 1, or None if this isn't one."""
    for name, first, bars in sections():
        if name == "build" and first <= bar < first + bars:
            return (bar - first + step / 16) / bars
    return None


def pumping():
    """How far everything steps aside for the kick, from 1, not at all, down to 0, for every sample. The Builds go
    on breathing without one, up to the silence at their end."""
    out = array("d", [1.0]) * LENGTH
    n = int(3.6 * STEP)
    curve = [1 - (1 - (i / n) ** 1.6) * min(1, i / 90) for i in range(n)]
    ghosts = [(b, step, 0.6) for b in range(BARS) if through_a_build(b) is not None for step in (0, 4, 8, 12)]
    ghosts = [ghost for ghost in ghosts if ghost[:2] not in ((DROP_1 - 1, 12), (DROP_2 - 1, 12))]
    for bar, step, loud in [hit[:3] for hit in hits("kick")] + ghosts:
        first = at(bar, step)
        ducked = [min(v, 1 - loud * (1 - c)) for v, c in zip(out[first : first + n], curve)]
        out[first : first + n] = array("d", ducked)
    return out


def play(part, drum, sound, gain, pan=0.0):
    for bar, step, loud, name in hits(drum):
        part.add(sound(bar, step), at(bar, step), gain * FORCE[name] * loud, pan)


def play_kick():
    part = Part()
    for bar, step, loud, name in hits("kick"):
        part.add(kick(), at(bar, step), loud**1.5 * (1 if FORCE[name] == 1 else 0.78))
    return part


def play_bass():
    part = Part()
    manner = {"intro": (0.35, 0.75), "verse": (0.55, 0.8), "drop": (0.9, 1), "peak": (1, 1), "end": (0.55, 0.85)}
    for part_name, first, bars in sections():
        patterns = BASS.get(part_name, "").split()
        assert len(patterns) in (0, bars) and all(len(pattern) == 16 for pattern in patterns)
        for bar, pattern in enumerate(patterns, first):
            bright, gain = manner[part_name]
            for step, c in enumerate(pattern):
                if c.isdigit():
                    after = pattern[step + 1 :]
                    name, octave = ROOTS[chord_at(bar, step)]
                    place = "CDEFGAB".index(name) + 7 * int(octave) + int(c)
                    f = frequency("CDEFGAB"[place % 7] + str(place // 7))
                    part.add(bass(f, 1 + len(after) - len(after.lstrip("-")), bright), at(bar, step), gain)
    # One long, soft note a bar in the break. Without it the break would sound and look like a Build.
    for bar in range(BREAK, BUILD_2):
        root = frequency(ROOTS[chord_at(bar, 0)])
        # Each goes on into the next one, or there would be a hole on every bar line, where there is no kick to
        # hide it. The Build has to begin without any.
        n = BAR + (int(0.1 * RATE) if bar < BUILD_2 - 1 else 0)
        part.add(edges(sine(root, n), 0.05, 0.12), at(bar), 0.3)
        part.add(edges(sweep(saw(root * 2, n, 0), 420), 0.05, 0.15), at(bar), 0.12)
    return part


def play_claps():
    part = Part()
    both = clap(0), clap(1)
    play(part, "clap", lambda bar, step: both, 0.8)
    play(part, "snare", lambda bar, step: snare(step % 3), 0.5, 0.15)
    # A roll gets faster and leaves the last beat of the Build to silence.
    for first, paces in ((BUILD_1, (4, 4, 2, 1)), (BUILD_2 + 2, (4, 4, 4, 2, 2, 1))):
        for bar, pace in enumerate(paces, first):
            last = bar == first + len(paces) - 1
            step = 0.0
            while step < (12 if last else 16):
                loud = 0.14 + 0.36 * through_a_build(bar, step) ** 1.5
                part.add(snare(int(step) % 3), at(bar, step), loud * (1 if step % 4 == 0 else 0.8))
                if step % 4 == 0:
                    part.add(both, at(bar, step), 0.5 * loud)
                step += 0.5 if last and step >= 8 else pace
        part.add(both, at(first + len(paces) - 1, 12), 0.6)
    return part


def play_cymbals():
    part = Part()
    play(part, "hat", lambda bar, step: metal(0.06, 0.022 if step % 4 == 0 else 0.016, step % 5), 0.5, 0.18)
    play(part, "open", lambda bar, step: metal(0.22, 0.075, 7 + step % 2, 6200), 0.42, -0.12)
    play(part, "shaker", lambda bar, step: shaker(step % 4), 0.55, -0.45)
    play(part, "ride", lambda bar, step: metal(0.45, 0.16, 11, 5200), 0.2, 0.4)
    for bar in range(BARS):
        far = through_a_build(bar)
        if far is not None and bar not in (DROP_1 - 1, DROP_2 - 1):
            for step in range(0, 16, 2 if far < 0.6 else 1):
                loud = 1 if step % 2 == 0 else 0.7
                part.add(metal(0.06, 0.016, step % 5), at(bar, step), 0.15 * loud, 0.18)
                part.add(shaker(step % 4), at(bar, step), 0.3 * loud, -0.45)
    crash = metal(2.4, 0.55, 20, 3600), metal(2.4, 0.55, 21, 3600)
    crashes = {INTRO: 0.15, VERSE: 0.22, BUILD_1: 0.15, DROP_1: 0.4, BREAK: 0.35, DROP_2: 0.45, PEAK: 0.38, END: 0.3}
    for bar, gain in crashes.items():
        part.add(crash, at(bar), gain)
    # One played backward leads into each part, and into the silence before each Drop.
    swell = [edges(metal(1.4, 0.4, 22 + side, 3000)[::-1], 0.2, 0.004) for side in (0, 1)]
    swells = {VERSE: 0.22, BUILD_1: 0.22, BREAK: 0.2, BUILD_2: 0.27, PEAK: 0.27, END: 0.22, BARS: 0.2}
    for bar, gain in swells.items():
        part.add(swell, at(bar) - len(swell[0]), gain)
    for bar in (DROP_1, DROP_2):
        part.add(swell, at(bar) - BEAT - len(swell[0]), 0.4)
    return part


def play_hands():
    """They ring long enough to be out of tune. The conga is an E and the tumba an A, or the G# of the E chord. The
    toms fall through the chord they lead out of."""
    toms = {"E": (247, 247, 208, 165), "C": (262, 262, 196, 165)}
    part = Part()
    play(part, "conga", lambda bar, step: drum(330, 0.07), 0.34, 0.5)
    play(part, "tumba", lambda bar, step: drum(208 if chord_at(bar, step) == "E" else 220, 0.1), 0.4, 0.3)
    play(part, "rim", lambda bar, step: rim(), 0.34, -0.5)
    play(part, "tom", lambda bar, step: drum(toms[chord_at(bar, step)][step - 12], 0.09, 0.7, 0.2), 0.5)
    return part


def play_chords():
    part = Part()
    for bar, chords in enumerate(HARMONIES):
        name = next(name for name, first, bars in sections() if first <= bar < first + bars)
        for chord, step, length in chords:
            notes, start = notes_of(chord), at(bar, step)
            if name == "intro":
                part.add(pad(notes, length, 700 + 350 * bar), start, 0.17)
            elif name == "verse":
                part.add(pad(notes, length, 900 if bar < VERSE + 4 else 1300), start, 0.15)
            elif name == "build":
                far = through_a_build(bar, step)
                held = 12 if bar in (DROP_1 - 1, DROP_2 - 1) else length
                part.add(pad(notes + notes_of(chord, 1)[1:3], held, 900 * 5.5**far), start, 0.12)
            elif name == "break":
                part.add(pad(notes, length, 1500, 0.15), start, 0.07)
                part.add(choir(notes[1:], length), start, 0.13 if bar < BREAK + 4 else 0.2)
            elif name == "end":
                # The last one is short, so that little of it is left when the song begins.
                held = 14 if bar == BARS - 1 else length
                part.add(pad(notes, held, 1400 - 90 * (bar - END)), start, 0.15)
            else:
                part.add(pad(notes, length, 8000, 0.012), start, 0.115)
                part.add(pad(tuple(2 * f for f in notes[1:]), length, 12000, 0.012), start, 0.115)
                if name == "peak":
                    part.add(choir(tuple(2 * f for f in notes[1:3]), length), start, 0.2)
        if name in ("drop", "peak"):
            # Between the notes of the hook, not on top of them.
            for step, loud in ((4, 1), (7, 0.67), (10, 0.89), (13, 0.67)):
                bright = 0.8 if bar < BREAK else 1
                part.add(stab(notes_of(chord_at(bar, step)), 2, bright), at(bar, step), 0.15 * loud)
    return part.filtered(210, "high").brighter(1600, 1.0)


def play_lead():
    part = Part()
    # The tune, its first bar, how many bars of it, how loud, and how bright in the beginning and at the end.
    for text, first, bars, gain, dull, bright in (
        (HOOK, INTRO, 4, 0.24, 0.12, 0.55),
        (FIRST_CLIMB, BUILD_1, 4, 0.2, 0.2, 0.8),
        (HOOK, DROP_1, 8, 0.42, 0.85, 0.85),
        (SECOND_CLIMB, BUILD_2, 8, 0.2, 0.1, 0.9),
        (HOOK, DROP_2, 8, 0.42, 0.92, 0.92),
        (HOOK, PEAK, 8, 0.42, 1, 1),
        (SECOND_VOICE, PEAK, 8, 0.2, 0.55, 0.55),
        (END_TUNE, END, 8, 0.26, 0.5, 0.1),
    ):
        for bar, step, length, f in tune(text):
            if bar < bars:
                value = dull + (bright - dull) * (bar + step / 16) / bars
                part.add(lead(f, length, round(value, 2)), at(first + bar, step), gain)
    for bar, step, length, f in tune(HOOK):
        part.add(octave(f, length), at(PEAK + bar, step), 0.12)
        if bar >= 4:
            part.add(octave(f, length), at(DROP_1 + bar, step), 0.05)
    return part.brighter(1700, 0.9)


def play_keys():
    """The electric piano has the tune in the verse and in the break."""
    part = Part()
    for bar, step, length, f in tune(VERSE_TUNE):
        part.add(keys(f, seconds(0, length) + 0.25, 0.8), at(VERSE + bar, step), 0.45, -0.1)
    for bar in range(VERSE, BUILD_1):
        for step, loud in ((3, 0.67), (11, 0.56)) if bar % 2 else ((6, 0.67),):
            for f in notes_of(chord_at(bar, step)):
                part.add(keys(f, 0.32, 1.1), at(bar, step), 0.16 * loud, 0.35)
    for bar, step, length, f in tune(BREAK_TUNE):
        part.add(keys(f, seconds(0, length) + 0.45, 0.9), at(BREAK + bar, step), 0.3, 0.05)
        if bar >= 4:
            part.add(keys(f * 2, seconds(0, length) + 0.25, 0.5), at(BREAK + bar, step), 0.1, -0.2)
    # Broken chords keep the time while the drums are away, first in quarters and then in eighths.
    for bar in range(BREAK, BUILD_2 + 4):
        notes = notes_of(chord_at(bar, 0)) + notes_of(chord_at(bar, 0), 1)[:2]
        for n, i in enumerate((0, 2, 1, 3, 2, 4, 3, 5) if bar % 2 == 0 else (0, 2, 3, 5, 4, 3, 2, 1)):
            if n % 2 == 0 or bar >= BREAK + 4:
                part.add(keys(notes[i], 0.9, 0.7), at(bar, 2 * n), (0.16, 0.11)[n % 2], (-0.5, 0.5)[n % 2])
    return part


def play_glass():
    """Answers where the hook takes a breath, and sixteenths where the music gathers."""
    part = Part()

    def run(bar, steps, gain, order=(0, 1, 2, 3, 2, 1)):
        for n, step in enumerate(steps):
            notes = notes_of(chord_at(bar, step), 2)[1:]
            f = (notes + (2 * notes[0],))[order[n % len(order)]]
            part.add(glass(f), at(bar, step), gain * (1 if step % 4 == 0 else 0.7), (-0.6, 0.6)[n % 2])

    for bar in range(VERSE + 4, BUILD_1):
        run(bar, (0, 3, 6, 10, 14), 0.1)
    for bar in range(BREAK + 1, BUILD_2, 2):
        run(bar, (6, 9, 12, 14), 0.11, (2, 3, 1, 0))
    for first, bars in ((BUILD_1, 4), (BUILD_2, 8)):
        for bar in range(first, first + bars):
            steps = range(0, 12 if bar == first + bars - 1 else 16, 1 if bar >= first + bars - 4 else 2)
            run(bar, steps, 0.05 + 0.1 * through_a_build(bar), (0, 1, 2, 3, 1, 2))
    for first in (DROP_1, DROP_2, PEAK):
        for bar in range(first, first + 8):
            if (bar - first) % 2 and bar - first < 7:
                run(bar, range(9, 16), 0.17, (0, 1, 2, 3, 2, 3, 1))
            elif first > DROP_1:
                run(bar, (1, 2, 4, 5, 7, 9, 10, 12, 13, 15), 0.08)
    for bar in range(END, BARS - 1):
        run(bar, (6, 9, 10, 12, 14), 0.12 if bar % 2 else 0.07)
    return part


def play_wind():
    """The noise that climbs toward the Drops and falls out of them."""
    part = Part()
    part.add(riser(4 * 16 - 4, 500, 7000, 80), at(BUILD_1), 0.24)
    part.add(riser(8 * 16 - 4, 300, 8500, 82), at(BUILD_2), 0.27)
    for bar, gain in ((DROP_1, 0.4), (BREAK, 0.4), (DROP_2, 0.45), (END, 0.35)):
        part.add(faller(32, 84), at(bar), gain)
    return part


# --- The mix -------------------------------------------------------------------------------------

# Every part, how loud it is, how far it steps aside for the kick, and how much of it goes to the room and to
# the echo.
MIX = (
    ("kick", play_kick, 0.50, 0, 0, 0),
    ("bass", play_bass, 0.48, 0.9, 0, 0),
    ("claps", play_claps, 0.85, 0, 0.12, 0),
    ("cymbals", play_cymbals, 0.55, 0.25, 0.02, 0),
    ("hands", play_hands, 0.50, 0.1, 0.08, 0),
    ("chords", play_chords, 1.05, 0.8, 0.08, 0),
    ("lead", play_lead, 0.86, 0.35, 0.20, 0.50),
    ("keys", play_keys, 0.36, 0.3, 0.30, 0.22),
    ("glass", play_glass, 1.05, 0.3, 0.22, 0.45),
    ("wind", play_wind, 0.45, 0.4, 0.10, 0),
)


def render(track):
    _, play_part, gain, aside, _, _ = track
    return play_part().shape([gain * (1 - aside * (1 - p)) for p in pumping()])


def master(sides, loud=0.95, ceiling=0.79):
    """Holds the peaks down without clipping them. Works out how far to turn down for every 64 samples, does it four
    milliseconds early and lets go in a tenth of a second. AAC adds up to 1 dB to a peak, so the ceiling is low."""
    size = 64
    needed = []
    for first in range(0, LENGTH, size):
        peak = max(max(max(piece), -min(piece)) for piece in (side[first : first + size] for side in sides))
        needed.append(min(1, ceiling / max(loud * peak, 1e-9)))
    count = len(needed)
    early = [min(needed[(i + k) % count] for k in range(4)) for i in range(count)]
    held, value = [], 1.0
    for i in range(-200, count):
        value = min(early[i], value + (1 - value) * 0.0145)
        held.append(value)
    held = held[200:]
    smooth = [loud * (held[i] + held[i - 1] + held[i - 2]) / 3 for i in range(count)]
    out = []
    for side in sides:
        channel = array("d")
        for i in range(count):
            a, b = smooth[i - 1], smooth[i]
            channel.extend([v * (a + (b - a) * n / size) for n, v in enumerate(side[i * size : (i + 1) * size])])
        out.append(channel)
    return out


def save(path, sides):
    dice = random.Random(90)
    frames = array("h", bytes(4 * LENGTH))
    for channel, side in enumerate(sides):
        # Noise of one bit in place of the pattern that rounding would leave in the quiet parts.
        rounded = (round(32767 * v + dice.random() - dice.random()) for v in side)
        frames[channel::2] = array("h", [max(-32768, min(32767, v)) for v in rounded])
    with wave.open(path, "wb") as file:
        file.setnchannels(2)
        file.setsampwidth(2)
        file.setframerate(RATE)
        file.writeframes(frames.tobytes())


def undated(path):
    """`afconvert` writes down when it ran, and git would see a new song every time."""
    with open(path, "rb") as file:
        data = bytearray(file.read())

    def look(first, end):
        while first < end:
            size, kind = struct.unpack_from(">I4s", data, first)
            if kind in (b"moov", b"trak", b"mdia"):
                look(first + 8, first + size)
            elif kind in (b"mvhd", b"tkhd", b"mdhd"):
                # After the size, the name, the version and the flags: when it was made and when it was changed.
                assert data[first + 8] == 0, "the dates are twice as long in version 1"
                data[first + 12 : first + 20] = bytes(8)
            first += size

    look(0, len(data))
    with open(path, "wb") as file:
        file.write(data)


def make(stems=None):
    with multiprocessing.Pool() as pool:
        parts = dict(zip((track[0] for track in MIX), pool.map(render, MIX, chunksize=1)))
    whole, wet, repeats = Part(), Part(), Part()
    for name, _, _, _, to_room, to_echo in MIX:
        whole.add(parts[name].sides, 0)
        wet.add(parts[name].sides, 0, to_room)
        repeats.add(parts[name].sides, 0, to_echo)
    parts["echo"] = echo(repeats, 3, 0.42)
    wet.add(parts["echo"].sides, 0, 0.25)
    parts["room"] = room(wet)
    # Those two step aside as well, or they would fill what the kick has cleared.
    gains = [0.5 + 0.5 * p for p in pumping()]
    for name in ("echo", "room"):
        whole.add(parts[name].shape(gains).sides, 0)
    sides = master(whole.sides)
    if stems:
        os.makedirs(stems, exist_ok=True)
        for name, part in parts.items():
            save(os.path.join(stems, f"{name}.wav"), part.sides)
        save(os.path.join(stems, "whole.wav"), sides)
    return sides


def truth():
    """Where everything is, in seconds. `kicks` has only those that fall on a beat."""
    return {
        "beats": [seconds(0, 4 * beat) for beat in range(4 * BARS)],
        "bars": [seconds(bar) for bar in range(BARS)],
        "drops": [seconds(first) for name, first, _ in sections() if name == "drop"],
        "sections": [{"name": name, "start": seconds(first)} for name, first, _ in sections()],
        "kicks": [seconds(bar, step) for bar, step, _, _ in hits("kick") if step % 4 == 0],
        "length": seconds(BARS),
    }


def main():
    parser = argparse.ArgumentParser(description="Writes the Demo Track and what is true about it.")
    parser.add_argument("--stems", metavar="FOLDER", help="also write every part by itself, as WAV")
    stems = parser.parse_args().stems
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    song = os.path.join(root, "Synesthia", "Resources", "DemoLoop.m4a")
    print(f"{BARS} bars at {60 * RATE / BEAT:g} BPM, {seconds(BARS):.1f} s. This takes about a minute.", flush=True)
    sides = make(stems)
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, "demo.wav")
        save(path, sides)
        encode = ["afconvert", "-f", "m4af", "-d", "aac", "-b", "128000", "-q", "127", path, song]
        subprocess.run(encode, check=True)
    undated(song)
    with open(os.path.join(root, "SynesthiaTests", "Songs", "demo-truth.json"), "w") as file:
        json.dump(truth(), file)
    print(f"wrote {os.path.relpath(song)}, {os.path.getsize(song) / 1e6:.1f} MB")


if __name__ == "__main__":
    main()
