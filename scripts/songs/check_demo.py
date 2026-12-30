"""check_demo.py <song.wav> <song.songmap> <readings.json> <truth.json>: whether the Demo Track is heard
as it was written.

`demo-map.sh` calls it. The map is what the app would make of the whole song, and has to be right within
5 ms, with every beat, bar line, Section and Drop and none besides. The Readings are what there is to go by
when a song plays for the first time. The Beat Clock has to find the beats in them, and both Drops have to be
heard and nothing else.
"""

import json
import plistlib
import sys

sys.dont_write_bytecode = True

from first_play import Sound, listen
from judge import CLOSE, START, judge
from score import announce

EXACT = 0.005  # seconds that the map may be off
ENOUGH = 0.95  # what the clock has to reach on a test song, in both numbers


def differ(heard, true, by):
    """Every time that only one of the two has."""

    def alone(times, others, how):
        return [(time, how) for time in times if all(abs(time - other) > by for other in others)]

    return sorted(alone(heard, true, "heard, but not there") + alone(true, heard, "there, but not heard"))


if __name__ == "__main__":
    with open(sys.argv[2], "rb") as file:
        song_map = plistlib.load(file)
    readings, truth = (json.load(open(path)) for path in sys.argv[3:5])
    truth["sections"] = [section["start"] for section in truth["sections"]]
    wrong = []
    for name in ("beats", "bars", "sections", "drops"):
        heard, true = song_map[name], truth[name]
        wrong += [f"{name}: {time:.3f} s is {how}" for time, how in differ(heard, true, EXACT)]
        # Two of them at one time, such as the first beat of the next round at the end of this one.
        if len(heard) != len(true):
            wrong.append(f"{name}: {len(heard)} in the map, {len(true)} true")
        off = max((min(abs(time - other) for other in true) for time in heard), default=0)
        print(f"map: {len(heard)} {name}, {len(true)} true, off by {1000 * off:.2f} ms at most")
    if abs(song_map["length"] - truth["length"]) > 1e-6:
        wrong.append(f"the map is {song_map['length']:.4f} s long and the song {truth['length']:.4f} s")

    drops = [drop[0] for _, _, drop in listen(Sound(sys.argv[1]), readings) if drop]
    print("First Play: Drops at " + ", ".join(f"{drop:.2f} s" for drop in drops))
    wrong += [f"Drops: {time:.2f} s is {how}" for time, how in differ(drops, truth["drops"], CLOSE)]

    said, _, _, _ = announce(readings, truth["beats"][-1] + CLOSE)
    right, found, _ = judge([beat[0] for beat in said], truth["beats"])
    print(f"First Play: {right:.1%} of the announced beats are right, {found:.1%} found after {START} s")
    if min(right, found) < ENOUGH:
        wrong.append(f"the Beat Clock needs {ENOUGH:.0%} of both")

    if wrong:
        sys.exit("The Demo Track isn't heard as it was written.\n  " + "\n  ".join(wrong))
    print("The Demo Track is heard as it was written.")
