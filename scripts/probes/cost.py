"""cost.py <folder of the built sketches> <cost.json>: what the seventeen cost on this Mac.

Runs each sketch by itself, right after the Drop of the house, at both sizes that visualizers.md
has numbers for, and three times. The lowest counts, because whatever else the Mac does only adds.
"""

import json
import re
import statistics
import subprocess
import sys
from pathlib import Path

# The M6 of the Mac mini that the plan was written on, in ms at 2880 x 1800, from the table in its
# visualizers.md. This script measured 1.03 times as much on the same Mac, in the median.
REFERENCE = {
    "night-drive": 0.8, "event-horizon": 1.8, "silk": 2.0, "cymatics": 2.4, "fireworks": 2.9,
    "mycelium": 4.3, "ink": 1.3, "ferrofluid": 10.3, "pulsar": 10.2, "kaleido": 2.5,
    "laser-show": 8.7, "medusa": 3.3, "marbling": 11.0, "murmuration": 1.2, "cathedral": 2.6,
    "lissajous": 0.9, "rain": 3.9,
}  # fmt: skip
SIZES = ((2880, 1800), (5120, 2880))
FRAME = 1000 / 60
# How much slower the GPU of an M1 is than the one of an M5, which is what the MacBook Air has.
# Geekbench's Metal score says 2.3 to 2.6.
M1 = 2.5
LIMIT = 3.0  # ms on the M6, the plan's limit until somebody has measured


def cost(folder, name, width, height):
    took = []
    for _ in range(3):
        run = subprocess.run(
            ["./sketches", name, "house.wav", "house-first.json", ".", str(width), str(height), "cost", "38.2"],
            cwd=folder, capture_output=True, text=True, check=True,
        )  # fmt: skip
        took.append(float(re.search(r"median ([\d.]+)", run.stdout)[1]))
    return min(took)


def main():
    folder, target = Path(sys.argv[1]), Path(sys.argv[2])
    chip = subprocess.run(
        ["sysctl", "-n", "machdep.cpu.brand_string"], capture_output=True, text=True, check=True
    ).stdout.strip()
    print(f"{chip}, GPU ms per frame\n{'':14}{'2880x1800':>10}{'5120x2880':>10}{'against M6':>11}")
    sketches = []
    for name, reference in REFERENCE.items():
        small, large = (cost(folder, name, *size) for size in SIZES)
        sketches.append({"name": name, "small": small, "large": large, "reference": reference})
        print(f"{name:14}{small:10.2f}{large:10.2f}{small / reference:10.2f}x", flush=True)

    slower = statistics.median(s["small"] / s["reference"] for s in sketches)
    # During a Crossfade two visualizers draw at once, and both have to fit into a frame at 60 Hz.
    room = FRAME / 2 / slower
    verdict = (
        f"This Mac takes {slower:.2f} times as long as the M6, so what costs {LIMIT:.0f} ms there costs "
        f"{LIMIT * slower:.1f} here. Two at once fit into a frame at 60 Hz up to {room:.1f} ms on the M6."
    )
    if "M5" in chip:
        verdict += (
            f" An M1 is about {M1} times slower than an M5, which leaves {room / M1:.1f}. So a visualizer may "
            f"cost {min(LIMIT, room / M1):.1f} ms on the M6."
        )
    else:
        verdict += " The limit is meant to come from the MacBook Air with its M5, not from this Mac."
    print(f"\n{verdict}")
    target.write_text(json.dumps({"chip": chip, "sketches": sketches, "verdict": verdict}, indent=1))
    print(f"Written to {target}")


main()
