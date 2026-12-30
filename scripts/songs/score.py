"""score.py <readings.json> <truth.json>: how well the Beat Clock does on one song.

`analyze <song> 16 1` writes the readings. The truth comes from songs.py, which wrote its songs, or
from steady.py, which finds the beats of any steady song by its sound. It must not come from Music
Understanding, or this would only say that the framework agrees with itself.

Every beat the clock announces can count for one true beat, so both guessing too much and saying
too little cost something. The last line is what the limits in the README are about. The clock gets ten
seconds to start. From then on it has to find the beats, at the song's tempo or at half of it, which is
fine to look at. Half means every second beat, and the same ones all through the song. Both numbers go
by one way of counting, so a clock that changes its mind halfway loses.
"""

import json
import sys

sys.dont_write_bytecode = True

import numpy as np
from beat_clock import BeatClock
from judge import CLOSE, START, judge, pair

DELAY = 0.25  # from the end of the sound until a reading of it is ready


def announce(readings, end):
    """Every beat as (time, is a bar line, confidence), said before it comes, and when it began."""
    clock, said, began, due, used = BeatClock(), [], None, 0, 0

    def say(since, until):
        for n in range(int(np.ceil(clock.beat(since))), int(np.floor(clock.beat(min(until, end)))) + 1):
            on_bar_line = n % clock.beats_per_bar == clock.first_of_bar
            said.append((clock.when(n), on_bar_line, clock.confidence))

    since = 0
    for reading in readings:
        if reading["end"] < due - 0.01:
            continue
        now = reading["end"] + DELAY
        if clock.period:
            say(since, now)
        clock.read(reading["beats"], reading["bars"], reading["end"])
        due, since, used = clock.next_reading(reading["end"]), now, used + 1
        if clock.period and began is None:
            began = now
    if clock.period:
        say(since, end)
    return np.asarray(said), began, clock, used


if __name__ == "__main__":
    readings, truth = (json.load(open(path)) for path in sys.argv[1:3])
    beats = np.asarray(truth["beats"])
    said, began, clock, used = announce(readings, beats[-1] + 0.03)
    if began is None:
        sys.exit("The clock never started.")
    times, on_bar_line, sure = said[:, 0], said[:, 1] > 0, said[:, 2] == 1
    due = beats[beats >= times[0] - 0.05]
    right, off = pair(times, due, CLOSE)
    right = np.asarray(right)
    print(f"runs after {began:.1f} s, ends at {60 / clock.period:.1f} BPM" if clock.period else "stopped")
    print(f"beats within 35 ms: {right.mean():.0%} of {len(times)} announced, {right.sum() / len(due):.0%} of {len(due)} true")
    print(f"  off by {1000 * np.median(off):.1f} ms (median); {right[sure].mean():.1%} of {sure.sum()} right when it is sure")
    if "bars" in truth:
        bars = np.asarray(truth["bars"])
        bars = bars[bars >= times[0] - 0.05]
        right_bars, _ = pair(times[on_bar_line], bars, 0.07)
        print(
            f"bar lines: {np.mean(right_bars):.0%} of {len(right_bars)} announced, {sum(right_bars) / len(bars):.0%} of {len(bars)} true"
        )
    print(f"{used} of {len(readings)} readings used, {clock.grids - 1} changes of grid")
    right, found, half = judge(times, beats)
    print(f"announced and right {right:.1%}, found after {START} s {found:.1%}{', at half tempo' if half else ''}")
