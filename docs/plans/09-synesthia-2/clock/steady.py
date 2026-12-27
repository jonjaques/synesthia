"""steady.py <song.wav> <bpm>: the beats of a steady song, from its sound alone, as JSON.

Looks for the tempo, within one BPM of the one given, and the phase on which kick (30 to 120 Hz)
and body (150 to 2,000 Hz) start most strongly over the whole song. On songs with known beats it
was at most 6 ms off. It has no use for a song whose tempo changes.
"""

import json
import sys
import wave

import numpy as np


def onsets(x, rate, low, high):
    hop, size = rate // 344, rate // 43
    padded = np.pad(x, (size // 2, size))
    frames = np.lib.stride_tricks.sliding_window_view(padded, size)[::hop] * np.hanning(size)
    band = (np.fft.rfftfreq(size, 1 / rate) >= low) & (np.fft.rfftfreq(size, 1 / rate) < high)
    level = np.log1p(200 * np.abs(np.fft.rfft(frames, axis=1))[:, band]).mean(axis=1)
    rise = np.maximum(np.diff(level, prepend=level[0]), 0)
    return rise / rise.std(), hop / rate


def grid(path, about):
    """(seconds per beat, time of the first one, length of the song)"""
    with wave.open(path) as song:
        rate, channels = song.getframerate(), song.getnchannels()
        x = np.frombuffer(song.readframes(song.getnframes()), "<i2").reshape(-1, channels).mean(axis=1) / 32768
    kick, step = onsets(x, rate, 30, 120)
    window = np.hanning(9) / np.hanning(9).sum()
    strength = np.convolve(kick + onsets(x, rate, 150, 2000)[0], window, "same")

    def score(bpm, phase):
        at = np.arange(phase, (len(strength) - 2) * step, 60 / bpm) / step
        i, part = at.astype(int), at % 1
        return ((1 - part) * strength[i] + part * strength[i + 1]).mean()

    best = max((score(b, p), b, p) for b in about + np.arange(-1, 1.01, 0.02) for p in np.arange(0, 60 / b, 0.005))
    _, bpm, phase = best
    best = max(
        (score(b, max(p, 0)), b, max(p, 0))
        for b in bpm + np.arange(-0.02, 0.021, 0.002)
        for p in phase + np.arange(-0.012, 0.012, 0.001)
    )
    return 60 / best[1], best[2], len(x) / rate


if __name__ == "__main__":
    period, first, end = grid(sys.argv[1], float(sys.argv[2]))
    json.dump({"beats": list(np.arange(first, end, period))}, sys.stdout)
