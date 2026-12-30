"""songs.py <folder>: four songs whose beats, bar lines and Drops are known, because this wrote them.

House at 128 BPM and drum and bass at 178, both with a build, a Drop, a break and a second Drop,
and a waltz at 140 that only has a break. A Drop is where the bass comes back. The right channel of
those is the left one, 5 ms later. So there is a fourth, at 124 BPM, in which every instrument has a place
of its own between left and right, for whatever draws the one against the other.

Next to every WAV goes a JSON with its true times, in seconds. The sounds are made of sines and noise
like those of the Demo Track, so nobody owns them.
"""

import json
import sys
import wave

import numpy as np

RATE = 44100
# Two bars each: A minor, F, C, G.
CHORDS = ((110.00, (220.00, 261.63, 329.63)), (87.31, (174.61, 220.00, 261.63)))
CHORDS += ((130.81, (261.63, 329.63, 392.00)), (98.00, (196.00, 246.94, 293.66)))

noise = np.random.default_rng(20260725)


def time(seconds):
    return np.arange(int(seconds * RATE)) / RATE


def highpass(x, times=1):
    for _ in range(times):
        x = np.diff(x, prepend=0) * 0.7
    return x


def kick():
    t = time(0.32)
    return np.sin(2 * np.pi * (45 * t + 115 / 38 * (1 - np.exp(-38 * t)))) * np.exp(-6.5 * t)


def snare():
    t = time(0.28)
    hiss = highpass(noise.uniform(-1, 1, len(t))) * np.exp(-17 * t)
    return 0.8 * hiss + 0.35 * np.sin(2 * np.pi * 190 * t) * np.exp(-24 * t)


def hat(decay=75):
    t = time(0.07)
    return highpass(noise.uniform(-1, 1, len(t)), 2) * np.exp(-decay * t)


def bass(frequency, seconds):
    t = time(seconds)
    tone = sum(np.sin(2 * np.pi * frequency * n * t) / n * np.exp(-7 * t * (n > 1)) for n in range(1, 6))
    return np.tanh(0.6 * tone) * np.minimum(1, t / 0.006) * (0.35 + 0.65 * np.exp(-4 * t))


def pad(chord, seconds):
    t = time(seconds)
    voices = [f * d * n for f in chord for d in (0.996, 1, 1.005) for n in (1, 2)]
    edges = np.minimum(1, np.minimum(t / 0.3, (seconds - t) / 0.3))
    return sum(np.sin(2 * np.pi * f * t) for f in voices) / len(voices) * edges


def pluck(frequency):
    t = time(0.22)
    tone = sum(np.sin(2 * np.pi * frequency * n * t) / n * np.exp(-6 * n * t) for n in (1, 2, 3, 5))
    return tone * np.minimum(1, t / 0.003) * np.exp(-13 * t) * 0.5


# Where kick and snare fall in a bar, in beats.
STYLES = {
    "house": (128, 4, (0, 1, 2, 3), (1, 3)),
    "drum-and-bass": (178, 4, (0, 2.5), (1, 3)),
    "waltz": (140, 3, (0,), (1, 2)),
    "stereo": (124, 4, (0, 1, 2, 3), (1, 3)),
}
# Parts and their length in bars.
SONGS = {
    "house": "intro 4 verse 8 build 8 drop 8 break 8 build 4 drop 8",
    "drum-and-bass": "intro 8 verse 8 build 8 drop 16 break 8 build 8 drop 8",
    "waltz": "intro 4 verse 16 verse 16 break 8 verse 12",
    "stereo": "intro 4 verse 8 build 4 drop 8 break 8",
}


def write(name, folder):
    bpm, per_bar, kicks, snares = STYLES[name]
    beat = 60 / bpm
    words = SONGS[name].split()
    parts = [part for part, bars in zip(words[::2], words[1::2]) for _ in range(int(bars))]
    start = 0.4  # so that nobody can guess that beats begin at zero
    wide = name == "stereo"
    if wide:
        # Its own noise, or that of the others would hang on whether this one came before them.
        noise.bit_generator.state = np.random.default_rng(20261227).bit_generator.state
    sound = np.zeros((2 if wide else 1, int((start + len(parts) * per_bar * beat + 1) * RATE)))
    pump = np.ones_like(sound[:1])  # the pad and the bass step aside for every kick

    def add(part, at, gain, into=sound, place=0):
        i = int(round((start + at * beat) * RATE))
        for side, track in enumerate(into):
            # From -1, which is on the left alone, to 1. In the middle it is as loud on both sides.
            share = min(1, 1 + place * (2 * side - 1)) if wide else 1
            track[i : i + len(part)] += gain * share * part[: len(track) - i]

    duck = -0.7 * np.exp(-time(beat * 0.9) / (beat * 0.25))
    tonal = np.zeros_like(sound)
    drops = []
    for bar, part in enumerate(parts):
        first = bar * per_bar
        root, chord = CHORDS[bar // 2 % 4]
        full = part == "drop"
        if part in ("verse", "drop") and parts[bar - 1] in ("build", "break"):
            drops.append(start + first * beat)
        loudness = {"break": 0.30, "build": 0.26}.get(part, 0.2)
        # The chord from left to right, a note in every place.
        for notes, place in [((f,), p) for f, p in zip(chord, (-1, 0, 1))] if wide else [(chord, 0)]:
            add(pad(notes, per_bar * beat), first, loudness / (2 if wide else 1), tonal, place)
        if part in ("verse", "drop"):
            for k in kicks:
                add(kick(), first + k, 0.95 if full else 0.8)
                add(duck, first + k, 1 if full else 0.6, pump)
            for s in snares:
                add(snare(), first + s, 0.55 if full else 0.4)
            for eighth in range(per_bar * 2):
                note = root / 2 if full else root
                add(bass(note, beat * 0.45), first + eighth / 2, 0.6 if full else 0.35, tonal)
        if part != "break":
            for step in range(per_bar * (4 if full else 2)):
                position = step / (4 if full else 2)
                add(hat(), first + position, 0.3 if position % 1 == 0 else 0.16, place=0.7 * (-1) ** step)
        if part in ("break", "drop") or bar % 8 >= 4:
            for eighth, degree in zip(range(per_bar * 2), (0, 1, 2, 1, 2, 0, 1, 2)):
                add(pluck(chord[degree] * 2), first + eighth / 2, 0.26, tonal, 0.8 * (-1) ** eighth)
        if part == "build":
            length = next(i for i, p in enumerate(parts[bar:]) if p != "build")
            faster = {1: 4, 2: 4, 3: 2, 4: 2}.get(length, 1)
            for step in range(per_bar * faster):
                add(snare(), first + step / faster, 0.16 + 0.03 * (8 - min(length, 8)))
    mix = sound + tonal * np.clip(pump, 0.2, 1)
    mix = np.tanh(1.5 * mix / np.abs(mix).max())
    left, right = mix if wide else (mix[0], np.concatenate([np.zeros(220), mix[0, :-220]]))
    frames = (32000 * np.stack([left, right], 1)).astype("<i2")
    with wave.open(f"{folder}/{name}.wav", "wb") as file:
        file.setnchannels(2)
        file.setsampwidth(2)
        file.setframerate(RATE)
        file.writeframes(frames.tobytes())
    beats = [start + i * beat for i in range(len(parts) * per_bar)]
    with open(f"{folder}/{name}-truth.json", "w") as file:
        json.dump({"beats": beats, "bars": beats[::per_bar], "drops": drops}, file)
    print(f"{name}: {bpm} BPM, {sound.shape[1] / RATE:.0f} s, Drops at {[round(d, 2) for d in drops]}")


if __name__ == "__main__":
    for name in SONGS:
        write(name, sys.argv[1])
