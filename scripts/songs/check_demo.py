"""check_demo.py <song.wav> <analysis.json> <readings.json> <truth.json>: whether the Demo Track is
heard as it was written.

`check-demo.sh` calls it. The analysis is of the whole song, which is what a Song Map is made of, and
has to be right within 5 ms. The Readings are what there is to go by when a song plays for the first
time. The Beat Clock has to find the beats in them, and both Drops have to be heard and nothing else.
"""

import json
import sys

sys.dont_write_bytecode = True

from first_play import Sound, listen
from judge import CLOSE, START, judge
from score import announce

EXACT = 0.005  # seconds that the analysis may be off
ENOUGH = 0.95  # what the plan asks of the clock on a test song


def differ(heard, true, by):
    """Every time that only one of the two has."""


    def alone(times, others, how):
        return [(time, how) for time in times if all(abs(time - other) > by for other in others)]

    return sorted(alone(heard, true, "heard, but not there") + alone(true, heard, "there, but not heard"))


if __name__ == "__main__":
    analysis, readings, truth = (json.load(open(path)) for path in sys.argv[2:5])
    wrong = []
    for name in ("beats", "bars"):
        heard = [time["value"] / time["timescale"] for time in analysis["rhythm"][name]]
        # The end of the file is where it begins again, and that beat is the first of the next round.
        heard = [time for time in heard if time < truth["length"] - EXACT]
        wrong += [f"{name}: {time:.3f} s is {how}" for time, how in differ(heard, truth[name], EXACT)]
        print(f"whole song: {len(heard)} {name} heard, {len(truth[name])} true")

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
